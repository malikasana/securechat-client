import 'package:local_auth/local_auth.dart';
import 'storage_service.dart';

class AuthService {
  static final _auth = LocalAuthentication();

  static Future<bool> isBiometricAvailable() async {
    try {
      final canCheck = await _auth.canCheckBiometrics;
      final isSupported = await _auth.isDeviceSupported();
      if (!canCheck || !isSupported) return false;
      final available = await _auth.getAvailableBiometrics();
      return available.isNotEmpty;
    } catch (e) {
      return false;
    }
  }

  static Future<bool> authenticateWithBiometric() async {
    try {
      final available = await isBiometricAvailable();
      if (!available) return false;
      return await _auth.authenticate(
        localizedReason: 'Authenticate to open SecureChat',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
          sensitiveTransaction: true,
        ),
      );
    } catch (e) {
      return false;
    }
  }

  static Future<bool> verifyPin(String inputPin) async {
    return await StorageService.verifyPin(inputPin);
  }

  static Future<bool> hasAnyAuth() async {
    final hasPin = await StorageService.hasPin();
    final hasBio = await isBiometricAvailable();
    return hasPin || hasBio;
  }
}