import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/user_profile.dart';
import 'api_client.dart';

/// Persists JWT authentication token and cached user profile in SharedPreferences.
class AuthSessionService {
  AuthSessionService._();

  static const String tokenKey = 'auth_access_token';
  static const String userKey = 'auth_user_profile';

  static Future<String?> loadToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(tokenKey);
    return (token != null && token.trim().isNotEmpty) ? token.trim() : null;
  }

  static Future<UserProfile?> loadCachedUser() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(userKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return UserProfile.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // Ignore malformed cache.
    }
    return null;
  }

  static Future<void> saveSession({
    required String token,
    required UserProfile user,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(tokenKey, token);
    await prefs.setString(userKey, jsonEncode(user.toJson()));
  }

  static Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(tokenKey);
    await prefs.remove(userKey);
  }

  /// Restores any saved JWT token onto [apiClient]. If the backend rejects the
  /// token with 401/403, the session is cleared; if offline, returns the cached user.
  static Future<UserProfile?> restoreSession(ApiClient apiClient) async {
    final token = await loadToken();
    if (token == null) {
      apiClient.setAuthToken(null);
      return null;
    }

    apiClient.setAuthToken(token);
    final cached = await loadCachedUser();

    try {
      final freshUser = await apiClient.getCurrentUser();
      await saveSession(token: token, user: freshUser);
      return freshUser;
    } on ApiException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403) {
        apiClient.setAuthToken(null);
        await clearSession();
        return null;
      }
      return cached;
    } catch (_) {
      return cached;
    }
  }

  /// Authenticates with `POST /auth/login` and fetches `GET /auth/me`.
  static Future<UserProfile> login({
    required ApiClient apiClient,
    required String email,
    required String password,
  }) async {
    final tokenResponse = await apiClient.login(
      email: email,
      password: password,
    );
    final user = await apiClient.getCurrentUser();
    await saveSession(token: tokenResponse.accessToken, user: user);
    return user;
  }

  /// Registers with `POST /auth/register`, then logs in to persist a JWT session.
  static Future<UserProfile> registerAndLogin({
    required ApiClient apiClient,
    required String email,
    required String password,
    String? fullName,
  }) async {
    await apiClient.register(
      email: email,
      password: password,
      fullName: fullName,
    );
    return login(
      apiClient: apiClient,
      email: email,
      password: password,
    );
  }

  static Future<void> logout(ApiClient apiClient) async {
    apiClient.setAuthToken(null);
    await clearSession();
  }
}
