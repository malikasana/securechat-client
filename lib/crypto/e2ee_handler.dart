import 'package:cryptography/cryptography.dart';

class E2EEHandler {
  final _algorithm = X25519();
  final _cipher = Xchacha20.poly1305Aead();

  // Generate a keypair for a user
  Future<SimpleKeyPair> generateKeyPair() async {
    return await _algorithm.newKeyPair();
  }

  // Extract public key from keypair
  Future<SimplePublicKey> getPublicKey(SimpleKeyPair keyPair) async {
    return await keyPair.extractPublicKey();
  }

  // Encrypt message — sender uses their private key + recipient public key
  Future<String> encrypt(
    String message,
    SimpleKeyPair senderKeyPair,
    SimplePublicKey recipientPublicKey,
  ) async {
    // Derive shared secret
    final sharedSecret = await _algorithm.sharedSecretKey(
      keyPair: senderKeyPair,
      remotePublicKey: recipientPublicKey,
    );

    // Use shared secret to encrypt
    final secretBox = await _cipher.encryptString(
      message,
      secretKey: sharedSecret,
    );

    // Return as hex string — this is what server sees
    final combined = [
      ...secretBox.nonce,
      ...secretBox.mac.bytes,
      ...secretBox.cipherText,
    ];
    return combined.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  // Decrypt message — recipient uses their private key + sender public key
  Future<String> decrypt(
    String encryptedHex,
    SimpleKeyPair recipientKeyPair,
    SimplePublicKey senderPublicKey,
  ) async {
    // Convert hex back to bytes
    final bytes = List<int>.generate(
      encryptedHex.length ~/ 2,
      (i) => int.parse(encryptedHex.substring(i * 2, i * 2 + 2), radix: 16),
    );

    // Split nonce (24 bytes) + mac (16 bytes) + ciphertext
    final nonce = bytes.sublist(0, 24);
    final mac = bytes.sublist(24, 40);
    final cipherText = bytes.sublist(40);

    // Derive same shared secret
    final sharedSecret = await _algorithm.sharedSecretKey(
      keyPair: recipientKeyPair,
      remotePublicKey: senderPublicKey,
    );

    // Decrypt
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(mac),
    );

    return await _cipher.decryptString(
      secretBox,
      secretKey: sharedSecret,
    );
  }
}