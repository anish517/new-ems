import 'package:dio/dio.dart';
import 'package:ems_app/core/services/api_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/models/user_model.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/firebase_notification_service.dart';
import '../../../core/providers/session_provider.dart';
import '../../notifications/providers/notification_provider.dart';

// Auth state
class AuthState {
  final UserProfile? user;
  final bool isLoading;
  final String? error;

  const AuthState({this.user, this.isLoading = false, this.error});

  bool get isAuthenticated => user != null;

  AuthState copyWith({UserProfile? user, bool? isLoading, String? error}) =>
      AuthState(
        user: user ?? this.user,
        isLoading: isLoading ?? this.isLoading,
        error: error,
      );
}

class AuthNotifier extends StateNotifier<AuthState> {
  final AuthService _authService;
  final Ref _ref;

  AuthNotifier(this._authService, this._ref) : super(const AuthState()) {
    _checkAuth();
  }

  Future<void> _checkAuth() async {
    state = state.copyWith(isLoading: true);
    try {
      if (await _authService.isLoggedIn()) {
        try {
          final user = await _authService.fetchMe();
          state = AuthState(user: user);
          FirebaseNotificationService().registerDeviceToken();
        } on DioException catch (e) {
          final code = e.response?.statusCode;
          // On temporary offline/network errors, keep user signed in via cached profile
          if (code != 401 && code != 403) {
            final cached = await _authService.getCachedUser();
            if (cached != null) {
              state = AuthState(user: cached);
              return;
            }
          }
          state = const AuthState();
        }
      } else {
        state = const AuthState();
      }
    } catch (_) {
      final cached = await _authService.getCachedUser();
      if (cached != null && await _authService.isLoggedIn()) {
        state = AuthState(user: cached);
      } else {
        state = const AuthState();
      }
    }
  }

  Future<bool> login(
    String email,
    String password, {
    bool rememberMe = true,
    bool? enableBiometric,
  }) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final user = await _authService.login(
        email,
        password,
        rememberMe: rememberMe,
        enableBiometric: enableBiometric,
      );
      _ref.read(manualLogoutProvider.notifier).state = false;
      state = AuthState(user: user);
      // Reset notification badge and re-fetch for the newly logged-in user
      _ref.read(unreadCountProvider.notifier).state = 0;
      _ref.invalidate(notificationsProvider);
      FirebaseNotificationService().registerDeviceToken();
      return true;
    } catch (e) {
      final msg = ApiService.getErrorMessage(e);
      state = state.copyWith(
        isLoading: false,
        error: (msg.toLowerCase().contains('no active account') ||
                msg.toLowerCase().contains('credentials') ||
                msg.toLowerCase().contains('unauthorized'))
            ? 'Invalid email or password. Please try again.'
            : msg,
      );
      return false;
    }
  }

  Future<void> logout({bool manual = true}) async {
    _ref.read(manualLogoutProvider.notifier).state = manual;
    // Unregister FCM token BEFORE clearing auth tokens (needs auth header)
    await FirebaseNotificationService().unregisterDeviceToken();
    await _authService.logout();
    // Clear auth state first, then reset badge and cached notifications
    state = const AuthState();
    _ref.read(unreadCountProvider.notifier).state = 0;
    _ref.invalidate(notificationsProvider);
  }

  Future<void> refreshUser() async {
    try {
      final user = await _authService.fetchMe();
      state = AuthState(user: user);
    } catch (_) {}
  }
}

// Providers
final authServiceProvider = Provider((_) => AuthService());

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>(
  (ref) => AuthNotifier(ref.read(authServiceProvider), ref),
);

final currentUserProvider = Provider<UserProfile?>(
  (ref) => ref.watch(authProvider).user,
);
