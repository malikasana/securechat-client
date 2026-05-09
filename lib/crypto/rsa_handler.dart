import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';
import 'package:pointycastle/pointycastle.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/key_generators/rsa_key_generator.dart';
import 'package:pointycastle/random/fortuna_random.dart';
import 'package:pointycastle/signers/rsa_signer.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/asn1/asn1_parser.dart';
import 'package:pointycastle/asn1/primitives/asn1_sequence.dart';
import 'package:pointycastle/asn1/primitives/asn1_integer.dart';
import 'package:pointycastle/asn1/primitives/asn1_bit_string.dart';
import 'package:pointycastle/asn1/primitives/asn1_null.dart';
import 'package:pointycastle/asn1/primitives/asn1_object_identifier.dart';

class RsaHandler {
  static AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey> generateKeyPair() {
    final keyGen = RSAKeyGenerator();
    final secureRandom = FortunaRandom();
    final seeds = List<int>.generate(32, (_) => Random.secure().nextInt(256));
    secureRandom.seed(KeyParameter(Uint8List.fromList(seeds)));
    keyGen.init(ParametersWithRandom(
      RSAKeyGeneratorParameters(BigInt.parse('65537'), 2048, 64),
      secureRandom,
    ));
    final pair = keyGen.generateKeyPair();
    return AsymmetricKeyPair<RSAPublicKey, RSAPrivateKey>(
      pair.publicKey as RSAPublicKey,
      pair.privateKey as RSAPrivateKey,
    );
  }

  // Export public key as PEM — server uses forge.pki.publicKeyFromPem()
  static String publicKeyToString(RSAPublicKey publicKey) {
    final algorithmSeq = ASN1Sequence();
    algorithmSeq.add(ASN1ObjectIdentifier.fromName('rsaEncryption'));
    algorithmSeq.add(ASN1Null());

    final publicKeySeq = ASN1Sequence();
    publicKeySeq.add(ASN1Integer(publicKey.modulus!));
    publicKeySeq.add(ASN1Integer(publicKey.exponent!));
    final publicKeySeqBitString = ASN1BitString(
        stringValues: Uint8List.fromList(publicKeySeq.encode()));

    final topLevelSeq = ASN1Sequence();
    topLevelSeq.add(algorithmSeq);
    topLevelSeq.add(publicKeySeqBitString);

    // Encode as PEM with proper header/footer
    final base64Str = base64.encode(topLevelSeq.encode());
    final chunked = base64Str.replaceAllMapped(
        RegExp(r'.{1,64}'), (m) => '${m.group(0)}\n');
    return '-----BEGIN PUBLIC KEY-----\n${chunked}-----END PUBLIC KEY-----';
  }

  // Export private key as base64 — stored locally only, never sent to server
  static String privateKeyToString(RSAPrivateKey privateKey) {
    final seq = ASN1Sequence();
    seq.add(ASN1Integer(BigInt.zero));
    seq.add(ASN1Integer(privateKey.modulus!));
    seq.add(ASN1Integer(privateKey.publicExponent!));
    seq.add(ASN1Integer(privateKey.privateExponent!));
    seq.add(ASN1Integer(privateKey.p!));
    seq.add(ASN1Integer(privateKey.q!));
    seq.add(ASN1Integer(
        privateKey.privateExponent! % (privateKey.p! - BigInt.one)));
    seq.add(ASN1Integer(
        privateKey.privateExponent! % (privateKey.q! - BigInt.one)));
    seq.add(ASN1Integer(privateKey.q!.modInverse(privateKey.p!)));
    return base64.encode(seq.encode());
  }

  static RSAPrivateKey privateKeyFromString(String keyStr) {
    final asn1Parser = ASN1Parser(base64.decode(keyStr));
    final seq = asn1Parser.nextObject() as ASN1Sequence;
    return RSAPrivateKey(
      (seq.elements![1] as ASN1Integer).integer!,
      (seq.elements![3] as ASN1Integer).integer!,
      (seq.elements![4] as ASN1Integer).integer!,
      (seq.elements![5] as ASN1Integer).integer!,
    );
  }

  // Sign payload — SHA256 with PKCS1v15
  // Payload = member_id + timestamp_ms (direct concatenation)
  static String sign(String payload, String privateKeyStr) {
    final privateKey = privateKeyFromString(privateKeyStr);

    // SHA256 digest OID for PKCS1 — matches node-forge SHA256
    final signer = RSASigner(SHA256Digest(), '0609608648016503040201');
    signer.init(true, PrivateKeyParameter<RSAPrivateKey>(privateKey));

    final bytes = Uint8List.fromList(utf8.encode(payload));
    final signature = signer.generateSignature(bytes) as RSASignature;
    return base64.encode(signature.bytes);
  }

  static Map<String, String> buildAuthHeaders(
      String memberId, String privateKeyStr) {
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    // Payload = member_id + timestamp_ms direct concat — matches server
    final payload = memberId + timestamp;
    final signature = sign(payload, privateKeyStr);
    return {
      'x-member-id': memberId,
      'x-signature': signature,
      'x-timestamp': timestamp,
      'Content-Type': 'application/json',
    };
  }
}