import 'package:flutter/services.dart';

class SecurityService {
  static const _channel = MethodChannel('com.securechat/security');

  static Future<void> clearClipboard() async {
    try {
      await _channel.invokeMethod('clearClipboard');
    } catch (e) {
      // Silent fail
    }
  }

  static Future<int> checkAccessibilityServices() async {
    try {
      final count = await _channel.invokeMethod<int>(
          'checkAccessibilityServices');
      return count ?? 0;
    } catch (e) {
      return 0;
    }
  }
}