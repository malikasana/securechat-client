import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';

class HmacHandler {
  late List<int> _sessionKey;
  int _counter = 0;

  HmacHandler() {
    _generateSessionKey();
  }

  void _generateSessionKey() {
    final random = Random.secure();
    _sessionKey = List.generate(32, (_) => random.nextInt(256));
  }

  String generateToken(String letter) {
    final payload = '$letter:$_counter';
    final hmac = Hmac(sha256, _sessionKey);
    final digest = hmac.convert(utf8.encode(payload));
    _counter++;
    return digest.toString();
  }

  int get currentCounter => _counter;

  void resetSession() {
    _generateSessionKey();
    _counter = 0;
  }
}