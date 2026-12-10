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

class AuthService {
  final ApiService _api = ApiService();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  /// Login with email + password, store JWT tokens
  Future<UserProfile> login(
    String email,
    String password, {
    bool rememberMe = true,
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

    return fetchMe();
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

  /// Save or clear Remember Me credentials in OS-encrypted secure storage
  Future<void> saveRememberedCredentials({
    required bool rememberMe,
    required String email,
    required String password,
  }) async {
    await _storage.write(
      key: AppConstants.rememberMeKey,
      value: rememberMe ? 'true' : 'false',
    );
    if (rememberMe) {
      await _storage.write(key: AppConstants.savedEmailKey, value: email);
      await _storage.write(key: AppConstants.savedPasswordKey, value: password);
    } else {
      await _storage.delete(key: AppConstants.savedEmailKey);
      await _storage.delete(key: AppConstants.savedPasswordKey);
    }
  }

  /// Load saved Remember Me state and credentials (defaults to rememberMe=true)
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
      final password =
          await _storage.read(key: AppConstants.savedPasswordKey) ?? '';
      return RememberedCredentials(
        rememberMe: true,
        email: email,
        password: password,
      );
    } catch (_) {
      return const RememberedCredentials(
        rememberMe: true,
        email: '',
        password: '',
      );
    }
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

  /// Logout — clear active auth session tokens (preserves Remember Me credentials)
  Future<void> logout() async {
    await _api.logout();
  }
}




