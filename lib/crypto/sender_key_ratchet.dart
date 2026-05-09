import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart' hide Hmac;
import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';

// Sender Key — each member has one per group channel
// Others hold copies to decrypt that member's messages
// Key rotates per message — forward secrecy guaranteed

Uint8List _hmac(List<int> key, List<int> data) {
  return Uint8List.fromList(
    crypto_pkg.Hmac(crypto_pkg.sha256, key).convert(data).bytes
  );
}

class SenderKeyState {
  final String memberId;
  final String channelId;
  Uint8List chainKey;
  int iteration;

  SenderKeyState({
    required this.memberId,
    required this.channelId,
    required this.chainKey,
    this.iteration = 0,
  });

  Map<String, dynamic> toJson() => {
    'member_id': memberId,
    'channel_id': channelId,
    'chain_key': base64.encode(chainKey),
    'iteration': iteration,
  };

  factory SenderKeyState.fromJson(Map<String, dynamic> json) => SenderKeyState(
    memberId: json['member_id'] as String,
    channelId: json['channel_id'] as String,
    chainKey: base64.decode(json['chain_key'] as String),
    iteration: json['iteration'] as int? ?? 0,
  );
}

class SenderKeyMessage {
  final String memberId;
  final int iteration;
  final String encryptedContent; // hex

  SenderKeyMessage({
    required this.memberId,
    required this.iteration,
    required this.encryptedContent,
  });

  Map<String, dynamic> toJson() => {
    'mid': memberId,
    'i': iteration,
    'ct': encryptedContent,
  };

  factory SenderKeyMessage.fromJson(Map<String, dynamic> json) =>
      SenderKeyMessage(
        memberId: json['mid'] as String,
        iteration: json['i'] as int,
        encryptedContent: json['ct'] as String,
      );

  String encode() => base64.encode(utf8.encode(jsonEncode(toJson())));

  factory SenderKeyMessage.decode(String encoded) =>
      SenderKeyMessage.fromJson(
          jsonDecode(utf8.decode(base64.decode(encoded))));
}

// Distribution blob — what you send to a new member
// Contains your current sender key state encrypted with their public key
class SenderKeyDistribution {
  final String memberId;   // who this is from
  final String channelId;
  final Uint8List chainKey;
  final int iteration;

  SenderKeyDistribution({
    required this.memberId,
    required this.channelId,
    required this.chainKey,
    required this.iteration,
  });

  Map<String, dynamic> toJson() => {
    'member_id': memberId,
    'channel_id': channelId,
    'chain_key': base64.encode(chainKey),
    'iteration': iteration,
  };

  factory SenderKeyDistribution.fromJson(Map<String, dynamic> json) =>
      SenderKeyDistribution(
        memberId: json['member_id'] as String,
        channelId: json['channel_id'] as String,
        chainKey: base64.decode(json['chain_key'] as String),
        iteration: json['iteration'] as int? ?? 0,
      );

  String encode() => base64.encode(utf8.encode(jsonEncode(toJson())));

  factory SenderKeyDistribution.decode(String encoded) =>
      SenderKeyDistribution.fromJson(
          jsonDecode(utf8.decode(base64.decode(encoded))));
}

class SenderKeyRatchet {
  static final _cipher = Xchacha20.poly1305Aead();
  static final _x25519 = X25519();

  // Generate a new sender key for yourself in a group channel
  static Future<SenderKeyState> generateSenderKey({
    required String memberId,
    required String channelId,
  }) async {
    // Random 32-byte chain key
    final keyPair = await _x25519.newKeyPair();
    final privBytes = await keyPair.extractPrivateKeyBytes();
    final chainKey = Uint8List.fromList(privBytes.sublist(0, 32));
    return SenderKeyState(
      memberId: memberId,
      channelId: channelId,
      chainKey: chainKey,
      iteration: 0,
    );
  }

  // Encrypt a group message using your sender key
  static Future<String> encrypt(
      SenderKeyState state, String plaintext) async {
    final messageKey = _deriveMessageKey(state.chainKey, state.iteration);
    final secretKey = SecretKey(messageKey);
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

    final msg = SenderKeyMessage(
      memberId: state.memberId,
      iteration: state.iteration,
      encryptedContent: encryptedHex,
    );

    // Advance chain
    state.chainKey = _advanceChainKey(state.chainKey);
    state.iteration++;

    return msg.encode();
  }

  // Decrypt a group message using stored sender key for that member
  static Future<String> decrypt(
      SenderKeyState state, String encoded) async {
    final msg = SenderKeyMessage.decode(encoded);

    // Derive message key at the right iteration
    // If sender is ahead, advance our chain to catch up
    Uint8List currentKey = state.chainKey;
    int currentIter = state.iteration;

    if (msg.iteration < currentIter) {
      // Message is from before our current state — can't decrypt
      // This shouldn't happen in normal flow
      throw Exception(
          'Message iteration ${msg.iteration} behind current $currentIter');
    }

    // Advance chain to reach message iteration
    while (currentIter < msg.iteration) {
      currentKey = _advanceChainKey(currentKey);
      currentIter++;
    }

    final messageKey = _deriveMessageKey(currentKey, currentIter);

    // Update state to next position
    state.chainKey = _advanceChainKey(currentKey);
    state.iteration = currentIter + 1;

    return _decryptWithKey(msg.encryptedContent, messageKey);
  }

  // Create a distribution blob to send to a new member
  // Encrypted with recipient's curve25519 public key
  static Future<String> createDistribution({
    required SenderKeyState state,
    required SimpleKeyPair ourKeyPair,
    required SimplePublicKey recipientPublicKey,
  }) async {
    final dist = SenderKeyDistribution(
      memberId: state.memberId,
      channelId: state.channelId,
      chainKey: state.chainKey,
      iteration: state.iteration,
    );

    // Encrypt distribution with shared secret
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ourKeyPair,
      remotePublicKey: recipientPublicKey,
    );
    final secretKey = sharedSecret;
    final plaintext = dist.encode();
    final secretBox = await _cipher.encryptString(
      plaintext,
      secretKey: secretKey,
    );
    final combined = [
      ...secretBox.nonce,
      ...secretBox.mac.bytes,
      ...secretBox.cipherText,
    ];
    return combined
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  // Process a received distribution blob
  static Future<SenderKeyState> processDistribution({
    required String encryptedBlob,
    required SimpleKeyPair ourKeyPair,
    required SimplePublicKey senderPublicKey,
  }) async {
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ourKeyPair,
      remotePublicKey: senderPublicKey,
    );

    final bytes = List<int>.generate(
      encryptedBlob.length ~/ 2,
      (i) => int.parse(
          encryptedBlob.substring(i * 2, i * 2 + 2), radix: 16),
    );
    final nonce = bytes.sublist(0, 24);
    final mac = bytes.sublist(24, 40);
    final cipherText = bytes.sublist(40);

    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(mac));
    final plaintext = await _cipher.decryptString(
        secretBox, secretKey: sharedSecret);

    final dist = SenderKeyDistribution.decode(plaintext);
    return SenderKeyState(
      memberId: dist.memberId,
      channelId: dist.channelId,
      chainKey: dist.chainKey,
      iteration: dist.iteration,
    );
  }

  static Uint8List _deriveMessageKey(Uint8List chainKey, int iteration) {
    final iterBytes = Uint8List(4)
      ..buffer.asByteData().setInt32(0, iteration, Endian.big);
    return _hmac(chainKey, [...iterBytes, 0x01]);
  }

  static Uint8List _advanceChainKey(Uint8List chainKey) {
    return _hmac(chainKey, [0x02]);
  }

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

// Storage for sender key states
class SenderKeyStorage {
  static const _prefix = 'skey_';

  static String _key(String serverId, String channelId, String memberId) =>
      '$_prefix${serverId}_${channelId}_$memberId';

  static Future<void> save(
      String serverId, String channelId, SenderKeyState state) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key(serverId, channelId, state.memberId),
        jsonEncode(state.toJson()));
    debugPrint('[SKEY] saved: ${state.memberId} in $channelId');
  }

  static Future<SenderKeyState?> load(
      String serverId, String channelId, String memberId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(serverId, channelId, memberId));
    if (raw == null) return null;
    return SenderKeyState.fromJson(jsonDecode(raw));
  }

  static Future<void> deleteAll(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys()
        .where((k) => k.startsWith('${_prefix}${serverId}_'))
        .toList();
    for (final k in keys) await prefs.remove(k);
    debugPrint('[SKEY] deleted all for server $serverId');
  }
}