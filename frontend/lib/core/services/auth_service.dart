import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../constants/app_constants.dart';
import '../services/api_service.dart';
import '../../features/auth/models/user_model.dart';

class RememberedCredentials {
  final bool rememberMe;
  final String email;
  final String password;

  const RememberedCredentials({
    required this.rememberMe,
    required this.email,
    required this.password,
  });
}

class BiometricCredentials {
  final bool enabled;
  final String email;
  final String password;

  const BiometricCredentials({
    required this.enabled,
    required this.email,
    required this.password,
  });

  bool get hasCredentials =>
      enabled && email.isNotEmpty && password.isNotEmpty;
}

class AuthService {
  final ApiService _api = ApiService();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  /// Login with email + password, store JWT tokens and independent preferences
  Future<UserProfile> login(
    String email,
    String password, {
    bool rememberMe = true,
    bool? enableBiometric,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanPassword = password.trim();

    final response = await _api.post(AppConstants.tokenEndpoint, data: {
      'email': cleanEmail,
      'password': cleanPassword,
    });
    final access = response.data['access'] as String;
    final refresh = response.data['refresh'] as String;

    await _storage.write(key: AppConstants.accessTokenKey, value: access);
    await _storage.write(key: AppConstants.refreshTokenKey, value: refresh);
    await saveRememberedCredentials(
      rememberMe: rememberMe,
      email: cleanEmail,
      password: cleanPassword,
    );

    if (enableBiometric != null) {
      await saveBiometricCredentials(
        enabled: enableBiometric,
        email: cleanEmail,
        password: cleanPassword,
      );
    }

    return fetchMe();
  }

  /// Persist Keep Me Signed In flag and saved email hint (without touching biometric vault)
  Future<void> saveRememberedCredentials({
    required bool rememberMe,
    required String email,
    required String password,
  }) async {
    await _storage.write(
      key: AppConstants.rememberMeKey,
      value: rememberMe ? 'true' : 'false',
    );
    if (rememberMe && email.isNotEmpty) {
      await _storage.write(key: AppConstants.savedEmailKey, value: email);
      await _storage.delete(key: AppConstants.savedPasswordKey);
    } else if (!rememberMe) {
      await _storage.delete(key: AppConstants.savedEmailKey);
      await _storage.delete(key: AppConstants.savedPasswordKey);
    }
  }

  /// Load Keep Me Signed In preference and saved email hint
  Future<RememberedCredentials> loadRememberedCredentials() async {
    try {
      final rawRemember = await _storage.read(key: AppConstants.rememberMeKey);
      final rememberMe = rawRemember != 'false';
      if (!rememberMe) {
        return const RememberedCredentials(
          rememberMe: false,
          email: '',
          password: '',
        );
      }
      final email = await _storage.read(key: AppConstants.savedEmailKey) ?? '';
      return RememberedCredentials(
        rememberMe: true,
        email: email,
        password: '',
      );
    } catch (_) {
      return const RememberedCredentials(
        rememberMe: true,
        email: '',
        password: '',
      );
    }
  }

  /// Save or clear independent Biometric Login credentials in OS-encrypted secure storage
  Future<void> saveBiometricCredentials({
    required bool enabled,
    required String email,
    required String password,
  }) async {
    await _storage.write(
      key: AppConstants.biometricEnabledKey,
      value: enabled ? 'true' : 'false',
    );
    if (enabled && email.isNotEmpty && password.isNotEmpty) {
      await _storage.write(key: AppConstants.biometricEmailKey, value: email);
      await _storage.write(
          key: AppConstants.biometricPasswordKey, value: password);
    } else {
      await _storage.delete(key: AppConstants.biometricEmailKey);
      await _storage.delete(key: AppConstants.biometricPasswordKey);
    }
  }

  /// Clear all saved biometric credentials and mark biometric login disabled
  Future<void> clearBiometricCredentials() async {
    await _storage.write(key: AppConstants.biometricEnabledKey, value: 'false');
    await _storage.delete(key: AppConstants.biometricEmailKey);
    await _storage.delete(key: AppConstants.biometricPasswordKey);
  }

  /// Update stored biometric password if the user updates their password on this device
  Future<void> updateBiometricPasswordIfMatching(
      String email, String newPassword) async {
    try {
      final creds = await loadBiometricCredentials();
      if (creds.enabled &&
          creds.email.toLowerCase() == email.trim().toLowerCase()) {
        await saveBiometricCredentials(
          enabled: true,
          email: creds.email,
          password: newPassword.trim(),
        );
      }
    } catch (_) {}
  }

  /// Load independent Biometric Login state and credentials (migrating legacy storage if present)
  Future<BiometricCredentials> loadBiometricCredentials() async {
    try {
      final rawEnabled =
          await _storage.read(key: AppConstants.biometricEnabledKey);
      if (rawEnabled == null) {
        // One-time seamless migration from legacy Remember Me storage if previously saved
        final legacyEmail =
            await _storage.read(key: AppConstants.savedEmailKey) ?? '';
        final legacyPwd =
            await _storage.read(key: AppConstants.savedPasswordKey) ?? '';
        if (legacyEmail.isNotEmpty && legacyPwd.isNotEmpty) {
          await saveBiometricCredentials(
            enabled: true,
            email: legacyEmail,
            password: legacyPwd,
          );
          await _storage.delete(key: AppConstants.savedPasswordKey);
          return BiometricCredentials(
            enabled: true,
            email: legacyEmail,
            password: legacyPwd,
          );
        }
        return const BiometricCredentials(
            enabled: true, email: '', password: '');
      }

      if (rawEnabled == 'false') {
        return const BiometricCredentials(
            enabled: false, email: '', password: '');
      }

      final email =
          await _storage.read(key: AppConstants.biometricEmailKey) ?? '';
      final password =
          await _storage.read(key: AppConstants.biometricPasswordKey) ?? '';
      return BiometricCredentials(
        enabled: true,
        email: email,
        password: password,
      );
    } catch (_) {
      return const BiometricCredentials(
          enabled: false, email: '', password: '');
    }
  }

  /// Fetch current user profile + role and cache it for offline startup resilience
  Future<UserProfile> fetchMe() async {
    final response = await _api.get(AppConstants.meEndpoint);
    final profile = UserProfile.fromJson(response.data);
    try {
      await _storage.write(
        key: AppConstants.userDataKey,
        value: jsonEncode(profile.toJson()),
      );
    } catch (_) {}
    return profile;
  }

  /// Load last cached user profile (used when starting app offline with valid tokens)
  Future<UserProfile?> getCachedUser() async {
    try {
      final raw = await _storage.read(key: AppConstants.userDataKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return UserProfile.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  /// Check if user has active or refreshable JWT tokens stored
  Future<bool> isLoggedIn() async {
    final access = await _storage.read(key: AppConstants.accessTokenKey);
    if (access != null && access.isNotEmpty) return true;
    final refresh = await _storage.read(key: AppConstants.refreshTokenKey);
    return refresh != null && refresh.isNotEmpty;
  }

  /// Whether user opted to stay signed in (defaults to true)
  Future<bool> isRememberMeEnabled() async {
    try {
      final raw = await _storage.read(key: AppConstants.rememberMeKey);
      return raw != 'false';
    } catch (_) {
      return true;
    }
  }

  /// Logout — clear active auth session tokens (preserves Remember Me & Biometric preferences)
  Future<void> logout() async {
    await _api.logout();
  }
}




