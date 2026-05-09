import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart' hide Hmac;
import 'package:crypto/crypto.dart' as crypto_pkg;

// Double Ratchet implementation
// Provides Perfect Forward Secrecy per message
// Based on Signal Protocol's Double Ratchet Algorithm

Uint8List _hmac(List<int> key, List<int> data) {
  return Uint8List.fromList(
    crypto_pkg.Hmac(crypto_pkg.sha256, key).convert(data).bytes
  );
}

class RatchetState {
  // Our current DH ratchet keypair
  SimpleKeyPair? dhRatchetKeyPair;
  // Their current DH ratchet public key
  SimplePublicKey? dhRemotePublicKey;

  // Root key — updated on each DH ratchet step
  Uint8List rootKey;

  // Sending chain key
  Uint8List? sendChainKey;
  // Receiving chain key
  Uint8List? recvChainKey;

  // Message counters
  int sendCount = 0;
  int recvCount = 0;
  int prevSendCount = 0;

  // Skipped message keys — for out-of-order messages
  // Key: "count:pubKeyHex", Value: message key bytes
  Map<String, Uint8List> skippedMessageKeys = {};

  RatchetState({required this.rootKey});

  Map<String, dynamic> toJson() => {
    'root_key': base64.encode(rootKey),
    'send_chain_key': sendChainKey != null ? base64.encode(sendChainKey!) : null,
    'recv_chain_key': recvChainKey != null ? base64.encode(recvChainKey!) : null,
    'send_count': sendCount,
    'recv_count': recvCount,
    'prev_send_count': prevSendCount,
    'skipped_keys': skippedMessageKeys.map(
        (k, v) => MapEntry(k, base64.encode(v))),
  };

  factory RatchetState.fromJson(Map<String, dynamic> json) {
    final state = RatchetState(
      rootKey: base64.decode(json['root_key'] as String),
    );
    state.sendChainKey = json['send_chain_key'] != null
        ? base64.decode(json['send_chain_key'] as String)
        : null;
    state.recvChainKey = json['recv_chain_key'] != null
        ? base64.decode(json['recv_chain_key'] as String)
        : null;
    state.sendCount = json['send_count'] as int? ?? 0;
    state.recvCount = json['recv_count'] as int? ?? 0;
    state.prevSendCount = json['prev_send_count'] as int? ?? 0;
    state.skippedMessageKeys = (json['skipped_keys'] as Map<String, dynamic>? ?? {})
        .map((k, v) => MapEntry(k, base64.decode(v as String)));
    return state;
  }
}

class RatchetMessage {
  final String dhPublicKeyHex; // sender's current ratchet public key
  final int messageCount;
  final int prevChainCount;
  final String encryptedContent; // hex encoded ciphertext

  RatchetMessage({
    required this.dhPublicKeyHex,
    required this.messageCount,
    required this.prevChainCount,
    required this.encryptedContent,
  });

  Map<String, dynamic> toJson() => {
    'dh': dhPublicKeyHex,
    'n': messageCount,
    'pn': prevChainCount,
    'ct': encryptedContent,
  };

  factory RatchetMessage.fromJson(Map<String, dynamic> json) => RatchetMessage(
    dhPublicKeyHex: json['dh'] as String,
    messageCount: json['n'] as int,
    prevChainCount: json['pn'] as int,
    encryptedContent: json['ct'] as String,
  );

  String encode() => base64.encode(utf8.encode(jsonEncode(toJson())));

  factory RatchetMessage.decode(String encoded) =>
      RatchetMessage.fromJson(
          jsonDecode(utf8.decode(base64.decode(encoded))));
}

class DoubleRatchet {
  static final _x25519 = X25519();
  static final _cipher = Xchacha20.poly1305Aead();

  // Initialize ratchet as the SENDER (Alice)
  // Called after initial X25519 key exchange
  static Future<RatchetState> initSender({
    required SimpleKeyPair ourIdentityKeyPair,
    required SimplePublicKey theirIdentityPublicKey,
  }) async {
    // Derive initial root key from static X25519 shared secret
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ourIdentityKeyPair,
      remotePublicKey: theirIdentityPublicKey,
    );
    final rootKeyBytes = Uint8List.fromList(
        await sharedSecret.extractBytes());

    final state = RatchetState(rootKey: rootKeyBytes);

    // Generate initial DH ratchet keypair
    state.dhRatchetKeyPair = await _x25519.newKeyPair();
    state.dhRemotePublicKey = theirIdentityPublicKey;

    // Perform first DH ratchet to get sending chain
    await _dhRatchetStep(state, theirIdentityPublicKey);

    return state;
  }

  // Initialize ratchet as the RECEIVER (Bob)
  static Future<RatchetState> initReceiver({
    required SimpleKeyPair ourIdentityKeyPair,
    required SimplePublicKey theirIdentityPublicKey,
  }) async {
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ourIdentityKeyPair,
      remotePublicKey: theirIdentityPublicKey,
    );
    final rootKeyBytes = Uint8List.fromList(
        await sharedSecret.extractBytes());

    final state = RatchetState(rootKey: rootKeyBytes);
    state.dhRatchetKeyPair = await _x25519.newKeyPair();
    state.dhRemotePublicKey = theirIdentityPublicKey;

    // Receiver starts with recv chain — no send chain yet
    await _dhRatchetStepReceiver(state, theirIdentityPublicKey);

    return state;
  }

  // Encrypt a message — advances sending chain
  static Future<String> encrypt(
      RatchetState state, String plaintext) async {
    // Get current DH ratchet public key to include in message
    final dhPubKey = await state.dhRatchetKeyPair!.extractPublicKey();
    final dhPubKeyHex = dhPubKey.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

    // Advance sending chain to get message key
    final messageKey = _advanceChain(state.sendChainKey!);
    state.sendChainKey = messageKey.nextChainKey;
    final currentCount = state.sendCount;
    state.sendCount++;

    // Encrypt with message key
    final secretKey = SecretKey(messageKey.messageKey);
    final secretBox = await _cipher.encryptString(
      plaintext,
      secretKey: secretKey,
    );

    final combined = [
      ...secretBox.nonce,
      ...secretBox.mac.bytes,
      ...secretBox.cipherText,
    ];
    final encryptedHex = combined
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

    final msg = RatchetMessage(
      dhPublicKeyHex: dhPubKeyHex,
      messageCount: currentCount,
      prevChainCount: state.prevSendCount,
      encryptedContent: encryptedHex,
    );

    return msg.encode();
  }

  // Decrypt a message — may advance DH ratchet if new key seen
  static Future<String> decrypt(
      RatchetState state, String encoded) async {
    final msg = RatchetMessage.decode(encoded);

    // Check if this is a skipped message key
    final skipKey = '${msg.messageCount}:${msg.dhPublicKeyHex}';
    if (state.skippedMessageKeys.containsKey(skipKey)) {
      final msgKey = state.skippedMessageKeys.remove(skipKey)!;
      return _decryptWithKey(msg.encryptedContent, msgKey);
    }

    // Check if DH ratchet key has changed
    final currentRemoteKeyHex = state.dhRemotePublicKey != null
        ? state.dhRemotePublicKey!.bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join()
        : '';

    if (msg.dhPublicKeyHex != currentRemoteKeyHex) {
      // New DH ratchet key — skip old messages, advance ratchet
      await _skipMessageKeys(state, msg.prevChainCount);

      // Perform DH ratchet step
      final newRemotePubKeyBytes = List<int>.generate(
        msg.dhPublicKeyHex.length ~/ 2,
        (i) => int.parse(
            msg.dhPublicKeyHex.substring(i * 2, i * 2 + 2), radix: 16),
      );
      final newRemotePublicKey = SimplePublicKey(
        newRemotePubKeyBytes,
        type: KeyPairType.x25519,
      );

      state.prevSendCount = state.sendCount;
      state.sendCount = 0;
      state.recvCount = 0;
      state.dhRemotePublicKey = newRemotePublicKey;

      await _dhRatchetStep(state, newRemotePublicKey);

      // Generate new DH keypair for next ratchet
      state.dhRatchetKeyPair = await _x25519.newKeyPair();
      await _dhRatchetStepSend(state, newRemotePublicKey);
    }

    await _skipMessageKeys(state, msg.messageCount);

    // Advance recv chain to get message key
    final messageKey = _advanceChain(state.recvChainKey!);
    state.recvChainKey = messageKey.nextChainKey;
    state.recvCount++;

    return _decryptWithKey(msg.encryptedContent, messageKey.messageKey);
  }

  // Store skipped message keys for out-of-order delivery
  static Future<void> _skipMessageKeys(
      RatchetState state, int until) async {
    if (state.recvChainKey == null) return;
    while (state.recvCount < until) {
      final mk = _advanceChain(state.recvChainKey!);
      state.recvChainKey = mk.nextChainKey;
      // Key: "count:remoteDHKeyHex"
      final remoteKeyHex = state.dhRemotePublicKey?.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join() ?? '';
      state.skippedMessageKeys['${state.recvCount}:$remoteKeyHex'] =
          mk.messageKey;
      state.recvCount++;
      if (state.recvCount > 1000) break; // safety limit
    }
  }

  // DH ratchet step — derives new root key and recv chain key
  static Future<void> _dhRatchetStep(
      RatchetState state, SimplePublicKey remotePublicKey) async {
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: state.dhRatchetKeyPair!,
      remotePublicKey: remotePublicKey,
    );
    final dhOutput = Uint8List.fromList(await sharedSecret.extractBytes());
    final derived = _kdf(state.rootKey, dhOutput);
    state.rootKey = derived.sublist(0, 32);
    state.recvChainKey = derived.sublist(32, 64);
  }

  static Future<void> _dhRatchetStepReceiver(
      RatchetState state, SimplePublicKey remotePublicKey) async {
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: state.dhRatchetKeyPair!,
      remotePublicKey: remotePublicKey,
    );
    final dhOutput = Uint8List.fromList(await sharedSecret.extractBytes());
    final derived = _kdf(state.rootKey, dhOutput);
    state.rootKey = derived.sublist(0, 32);
    state.recvChainKey = derived.sublist(32, 64);
  }

  static Future<void> _dhRatchetStepSend(
      RatchetState state, SimplePublicKey remotePublicKey) async {
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: state.dhRatchetKeyPair!,
      remotePublicKey: remotePublicKey,
    );
    final dhOutput = Uint8List.fromList(await sharedSecret.extractBytes());
    final derived = _kdf(state.rootKey, dhOutput);
    state.rootKey = derived.sublist(0, 32);
    state.sendChainKey = derived.sublist(32, 64);
  }

  // KDF — HKDF-like using HMAC-SHA256
  static Uint8List _kdf(Uint8List rootKey, Uint8List input) {
    final prk = _hmac(rootKey, input);
    final okm1 = _hmac(prk, [0x01]);
    final okm2 = _hmac(prk, [...okm1, 0x02]);
    return Uint8List.fromList([...okm1, ...okm2]);
  }

  // Advance symmetric chain — returns message key and next chain key
  static ({Uint8List messageKey, Uint8List nextChainKey}) _advanceChain(
      Uint8List chainKey) {
    final messageKey = _hmac(chainKey, [0x01]);
    final nextChainKey = _hmac(chainKey, [0x02]);
    return (messageKey: messageKey, nextChainKey: nextChainKey);
  }

  // Decrypt with a raw message key
  static Future<String> _decryptWithKey(
      String encryptedHex, Uint8List messageKey) async {
    final bytes = List<int>.generate(
      encryptedHex.length ~/ 2,
      (i) => int.parse(
          encryptedHex.substring(i * 2, i * 2 + 2), radix: 16),
    );
    final nonce = bytes.sublist(0, 24);
    final mac = bytes.sublist(24, 40);
    final cipherText = bytes.sublist(40);

    final secretKey = SecretKey(messageKey);
    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(mac));

    return await _cipher.decryptString(secretBox, secretKey: secretKey);
  }
}