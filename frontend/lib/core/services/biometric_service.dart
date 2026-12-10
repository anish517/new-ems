import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:local_auth/local_auth.dart';

class BiometricService {
  static final BiometricService _instance = BiometricService._internal();
  factory BiometricService() => _instance;
  BiometricService._internal();

  final LocalAuthentication _auth = LocalAuthentication();

  /// Returns true on Android/iOS when the device supports biometrics and has at
  /// least one biometric (fingerprint / face) enrolled. Always false on Web.
  Future<bool> isAvailable() async {
    if (kIsWeb) return false;
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) return false;
      final canCheck = await _auth.canCheckBiometrics;
      if (!canCheck) return false;
      final enrolled = await _auth.getAvailableBiometrics();
      return enrolled.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Returns a user-friendly label such as 'Face ID', 'Fingerprint', or 'Biometrics'.
  Future<String> getBiometricLabel() async {
    if (kIsWeb) return 'Biometrics';
    try {
      final enrolled = await _auth.getAvailableBiometrics();
      final hasFace = enrolled.contains(BiometricType.face);
      final hasFingerprint = enrolled.contains(BiometricType.fingerprint);
      if (hasFace && !hasFingerprint) return 'Face ID';
      if (hasFingerprint && !hasFace) return 'Fingerprint';
      if (hasFace && hasFingerprint) return 'Fingerprint / Face ID';
      return 'Biometrics';
    } catch (_) {
      return 'Biometrics';
    }
  }

  /// Triggers the native OS biometric prompt. Returns true only on verified match.
  Future<bool> authenticate({
    String reason = 'Verify your identity to sign in to OmWay EMS',
  }) async {
    if (kIsWeb) return false;
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );
    } catch (_) {
      return false;
    }
  }
}
