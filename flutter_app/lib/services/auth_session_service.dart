import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/user_profile.dart';
import 'api_client.dart';
import 'local_wardrobe_storage.dart';
import 'offline_sync_service.dart';
import 'private_image_cache.dart';

/// Persists JWT authentication tokens in platform-encrypted
/// [FlutterSecureStorage] and non-sensitive cached profile metadata in
/// [SharedPreferences], migrating any legacy plaintext tokens on first read.
class AuthSessionService {
  AuthSessionService._();

  static const String tokenKey = 'auth_access_token';
  static const String userKey = 'auth_user_profile';

  static const FlutterSecureStorage _defaultStorage = FlutterSecureStorage();
  static FlutterSecureStorage _secureStorage = _defaultStorage;

  static void setSecureStorageForTesting(FlutterSecureStorage? storage) {
    _secureStorage = storage ?? _defaultStorage;
  }

  static Future<String?> _readSecureToken() async {
    try {
      final token = await _secureStorage.read(key: tokenKey);
      return (token != null && token.trim().isNotEmpty) ? token.trim() : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      await _deleteSecureToken();
      return null;
    }
  }

  static Future<bool> _writeSecureToken(String token) async {
    try {
      await _secureStorage.write(key: tokenKey, value: token);
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> _deleteSecureToken() async {
    try {
      await _secureStorage.delete(key: tokenKey);
    } on MissingPluginException {
      // Ignore in widget tests that do not register secure storage platform channels.
    } on PlatformException {
      // Ignore keystore deletion errors during cleanup.
    }
  }

  /// Loads the JWT token from secure storage, safely migrating any legacy
  /// plaintext token from [SharedPreferences] without logging or exposing it.
  static Future<String?> loadToken() async {
    final secureToken = await _readSecureToken();
    final prefs = await SharedPreferences.getInstance();
    final legacyToken = prefs.getString(tokenKey)?.trim();

    if (secureToken != null && secureToken.isNotEmpty) {
      if (prefs.containsKey(tokenKey)) {
        await prefs.remove(tokenKey);
      }
      return secureToken;
    }

    if (legacyToken != null && legacyToken.isNotEmpty) {
      final migrated = await _writeSecureToken(legacyToken);
      if (migrated) {
        await prefs.remove(tokenKey);
        return legacyToken;
      }
      // Do not leave plaintext token behind if secure write failed.
      await prefs.remove(tokenKey);
    }

    return null;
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

  /// Persists the JWT token in [FlutterSecureStorage] and profile metadata in
  /// [SharedPreferences], ensuring no token remains in plaintext storage.
  static Future<void> saveSession({
    required String token,
    required UserProfile user,
  }) async {
    final cleanedToken = token.trim();
    if (cleanedToken.isNotEmpty) {
      await _writeSecureToken(cleanedToken);
    }
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(tokenKey)) {
      await prefs.remove(tokenKey);
    }
    await prefs.setString(userKey, jsonEncode(user.toJson()));
  }

  /// Clears stored JWT token from secure storage, removes any legacy/profile
  /// entries from [SharedPreferences], and purges private image cache.
  static Future<void> clearSession() async {
    PrivateImageCache.instance.clear();
    await _deleteSecureToken();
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
      if (e.isUnauthorized) {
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

  /// Updates the signed-in user's profile (`PATCH /auth/me`) and syncs cache.
  static Future<UserProfile> updateProfile({
    required ApiClient apiClient,
    required UserProfileUpdateRequest update,
  }) async {
    try {
      final updated = await apiClient.updateCurrentUser(update);
      final token = apiClient.authToken ?? await loadToken();
      if (token != null && token.isNotEmpty) {
        await saveSession(token: token, user: updated);
      }
      return updated;
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        apiClient.setAuthToken(null);
        await clearSession();
      }
      rethrow;
    }
  }

  /// Changes the signed-in user's password (`POST /auth/change-password`).
  static Future<PasswordChangeResponse> changePassword({
    required ApiClient apiClient,
    required String currentPassword,
    required String newPassword,
  }) async {
    try {
      return await apiClient.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        apiClient.setAuthToken(null);
        await clearSession();
      }
      rethrow;
    }
  }

  /// Permanently deletes the signed-in account (`DELETE /auth/me`) and clears
  /// tokens, private image cache, and all user-specific local state including
  /// gender preferences.
  static Future<void> deleteAccount({
    required ApiClient apiClient,
    required String password,
  }) async {
    try {
      await apiClient.deleteCurrentUser(password: password, confirm: true);
      apiClient.setAuthToken(null);
      PrivateImageCache.instance.clear();
      await clearSession();
      await LocalWardrobeStorage.clearAllUserState();
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        apiClient.setAuthToken(null);
        await clearSession();
      }
      rethrow;
    }
  }

  /// Signs out cleanly by clearing auth tokens, private image cache, and
  /// cached session state while preserving pending offline mutations alongside
  /// their original authenticated user ID.
  static Future<void> logout(
    ApiClient apiClient, {
    String? ownerUserId,
  }) async {
    final cleanedOwner = ownerUserId?.trim();
    final existingOwnerId =
        (cleanedOwner != null && cleanedOwner.isNotEmpty)
            ? cleanedOwner
            : ((await loadCachedUser())?.id ??
                await LocalWardrobeStorage.loadLastAuthenticatedUserId());
    final hasQueuedOps =
        (await OfflineSyncService.instance.loadQueue()).isNotEmpty;

    apiClient.setAuthToken(null);
    PrivateImageCache.instance.clear();
    await clearSession();
    await LocalWardrobeStorage.clearAllLocalData(
      preserveOfflineQueue: hasQueuedOps,
    );
    if (hasQueuedOps &&
        existingOwnerId != null &&
        existingOwnerId.isNotEmpty) {
      await LocalWardrobeStorage.saveLastAuthenticatedUserId(existingOwnerId);
    }
  }
}
