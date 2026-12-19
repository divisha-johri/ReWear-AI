import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/auth_page.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/user_profile.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/auth_session_service.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/services/private_image_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    AuthSessionService.setSecureStorageForTesting(null);
  });

  group('AuthSessionService', () {
    test('login persists token and user, restoreSession restores, logout clears', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'jwt_token_1',
              'token_type': 'bearer',
              'expires_in': 3600,
            }),
            200,
          );
        }
        if (request.url.path == '/auth/me') {
          return http.Response(
            jsonEncode({
              'id': 'u-1',
              'email': 'aria@rewear.ai',
              'full_name': 'Aria',
              'is_active': true,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(client: mockHttp);
      addTearDown(api.dispose);

      final user = await AuthSessionService.login(
        apiClient: api,
        email: 'aria@rewear.ai',
        password: 'password123',
      );
      expect(user.displayName, 'Aria');
      expect(await AuthSessionService.loadToken(), 'jwt_token_1');

      // Token must be stored in FlutterSecureStorage and absent from SharedPreferences.
      const secureStorage = FlutterSecureStorage();
      expect(
        await secureStorage.read(key: AuthSessionService.tokenKey),
        'jwt_token_1',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AuthSessionService.tokenKey), isNull);

      final restoredApi = ApiClient(client: mockHttp);
      addTearDown(restoredApi.dispose);
      final restoredUser = await AuthSessionService.restoreSession(restoredApi);
      expect(restoredUser?.email, 'aria@rewear.ai');
      expect(restoredApi.authToken, 'jwt_token_1');

      await AuthSessionService.logout(restoredApi);
      expect(restoredApi.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
      expect(await secureStorage.read(key: AuthSessionService.tokenKey), isNull);
    });

    test('migrates legacy SharedPreferences JWT to FlutterSecureStorage and deletes plaintext copy', () async {
      SharedPreferences.setMockInitialValues({
        AuthSessionService.tokenKey: '  legacy_plain_jwt_99  ',
        AuthSessionService.userKey: jsonEncode({
          'id': 'u-legacy',
          'email': 'legacy@rewear.ai',
        }),
      });
      FlutterSecureStorage.setMockInitialValues({});

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/me') {
          expect(
            request.headers['Authorization'],
            'Bearer legacy_plain_jwt_99',
          );
          return http.Response(
            jsonEncode({
              'id': 'u-legacy',
              'email': 'legacy@rewear.ai',
              'full_name': 'Legacy User',
              'is_active': true,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(client: mockHttp);
      addTearDown(api.dispose);

      final restored = await AuthSessionService.restoreSession(api);
      expect(restored?.email, 'legacy@rewear.ai');
      expect(api.authToken, 'legacy_plain_jwt_99');

      // Migrated into secure storage; plaintext key purged from SharedPreferences.
      const secureStorage = FlutterSecureStorage();
      expect(
        await secureStorage.read(key: AuthSessionService.tokenKey),
        'legacy_plain_jwt_99',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(AuthSessionService.tokenKey), isFalse);
    });

    test('clears stale plaintext token even when secure storage already holds a token', () async {
      SharedPreferences.setMockInitialValues({
        AuthSessionService.tokenKey: 'old_plaintext_token',
      });
      FlutterSecureStorage.setMockInitialValues({
        AuthSessionService.tokenKey: 'newer_secure_token',
      });

      final token = await AuthSessionService.loadToken();
      expect(token, 'newer_secure_token');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(AuthSessionService.tokenKey), isFalse);
      const secureStorage = FlutterSecureStorage();
      expect(
        await secureStorage.read(key: AuthSessionService.tokenKey),
        'newer_secure_token',
      );
    });

    test('handles secure storage PlatformException safely without falling back to plaintext', () async {
      final failingStorage = _FailingSecureStorage();
      AuthSessionService.setSecureStorageForTesting(failingStorage);

      SharedPreferences.setMockInitialValues({
        AuthSessionService.tokenKey: 'legacy_to_purge',
      });

      final token = await AuthSessionService.loadToken();
      expect(token, isNull);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(AuthSessionService.tokenKey), isFalse);
    });

    test('restoreSession clears expired token on 401', () async {
      await AuthSessionService.saveSession(
        token: 'expired_token',
        user: const UserProfile(id: 'u-1', email: 'aria@rewear.ai'),
      );

      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({'detail': 'Invalid or expired authentication token'}),
          401,
        );
      });

      final api = ApiClient(client: mockHttp);
      addTearDown(api.dispose);

      final restored = await AuthSessionService.restoreSession(api);
      expect(restored, isNull);
      expect(api.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
      const secureStorage = FlutterSecureStorage();
      expect(await secureStorage.read(key: AuthSessionService.tokenKey), isNull);
    });
  });

  group('AuthPage widget tests', () {
    testWidgets('validates email and signup password length and signs in via FastAPI', (tester) async {
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/auth/register') {
          return http.Response(
            jsonEncode({
              'id': 'u-2',
              'email': 'new@rewear.ai',
              'full_name': 'New Member',
              'is_active': true,
            }),
            201,
          );
        }
        if (request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'jwt_new_2',
              'token_type': 'bearer',
              'expires_in': 3600,
            }),
            200,
          );
        }
        if (request.url.path == '/auth/me') {
          return http.Response(
            jsonEncode({
              'id': 'u-2',
              'email': 'new@rewear.ai',
              'full_name': 'New Member',
              'is_active': true,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(client: mockHttp);
      addTearDown(api.dispose);

      UserProfile? returnedUser;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  returnedUser = await Navigator.push<UserProfile>(
                    context,
                    MaterialPageRoute<UserProfile>(
                      builder: (_) => AuthPage(
                        apiClient: api,
                        initialIsSignUp: true,
                      ),
                    ),
                  );
                },
                child: const Text('Open Auth'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Auth'));
      await tester.pumpAndSettle();

      // Trigger validation errors.
      final submitButton = find.widgetWithText(ElevatedButton, 'Create Account');
      await tester.enterText(find.byType(TextFormField).at(1), 'bad-email');
      await tester.enterText(find.byType(TextFormField).at(2), 'short');
      await tester.ensureVisible(submitButton);
      await tester.tap(submitButton);
      await tester.pump();

      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(
        find.text('Password must be at least 8 characters.'),
        findsOneWidget,
      );

      // Submit valid signup.
      await tester.enterText(find.byType(TextFormField).at(0), 'New Member');
      await tester.enterText(find.byType(TextFormField).at(1), 'new@rewear.ai');
      await tester.enterText(find.byType(TextFormField).at(2), 'password123');
      await tester.ensureVisible(submitButton);
      await tester.tap(submitButton);
      await tester.pumpAndSettle();

      expect(returnedUser?.email, 'new@rewear.ai');
      expect(returnedUser?.displayName, 'New Member');
      expect(await AuthSessionService.loadToken(), 'jwt_new_2');
    });
  });

  group('Account lifecycle, local data cleanup & ProfilePage dialogs', () {
    test('deleteAccount and logout clear tokens, private image cache, and local wardrobe data', () async {
      await AuthSessionService.saveSession(
        token: 'jwt_del_1',
        user: const UserProfile(id: 'u-del', email: 'del@rewear.ai'),
      );
      await LocalWardrobeStorage.saveWardrobe(
        [
          {'id': 'w-1', 'name': 'Shirt', 'category': 'Tops'},
        ],
        reusedItems: 3,
      );
      await LocalWardrobeStorage.saveFavoriteOutfits(['w-1']);
      await LocalWardrobeStorage.savePlannedOutfits([
        {'id': 'p-1', 'title': 'Work'},
      ]);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(LocalWardrobeStorage.dailyWearKey(), ['w-1']);
      PrivateImageCache.instance.put(
        'user_k',
        'w-1',
        Uint8List.fromList([1, 2, 3]),
      );

      final mockHttp = MockClient((request) async {
        if (request.method == 'DELETE' && request.url.path == '/auth/me') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['password'] != 'correctpass') {
            return http.Response(
              jsonEncode({'detail': 'Current password is incorrect'}),
              400,
            );
          }
          return http.Response('', 204);
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'jwt_del_1',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      // Failed deletion must keep token, cache, and local data intact.
      await expectLater(
        () => AuthSessionService.deleteAccount(
          apiClient: api,
          password: 'wrong',
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400)),
      );
      expect(api.authToken, 'jwt_del_1');
      expect(PrivateImageCache.instance.length, 1);
      expect((await LocalWardrobeStorage.loadWardrobe()), isNotEmpty);

      // Confirmed deletion clears everything cleanly.
      await AuthSessionService.deleteAccount(
        apiClient: api,
        password: 'correctpass',
      );
      expect(api.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
      expect(await AuthSessionService.loadCachedUser(), isNull);
      expect(PrivateImageCache.instance.length, 0);
      expect(await LocalWardrobeStorage.loadWardrobe(), isEmpty);
      expect(await LocalWardrobeStorage.loadFavoriteOutfits(), isEmpty);
      expect(await LocalWardrobeStorage.loadPlannedOutfits(), isEmpty);
      expect(await LocalWardrobeStorage.loadWornIdsForDate(), isEmpty);
      expect(await LocalWardrobeStorage.loadReusedItemsCount(), 0);
    });

    testWidgets('ProfilePage handles Edit Profile, Change Password, Delete Account, and 401 expiry', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await AuthSessionService.saveSession(
        token: 'jwt_prof',
        user: const UserProfile(
          id: 'u-1',
          email: 'aria@rewear.ai',
          fullName: 'Aria',
        ),
      );
      await LocalWardrobeStorage.saveWardrobe([
        {'id': 'i-1', 'name': 'Shirt', 'category': 'Tops'},
      ]);

      final mockHttp = MockClient((request) async {
        if (request.method == 'PATCH' && request.url.path == '/auth/me') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['email'] == 'dup@rewear.ai') {
            return http.Response(
              jsonEncode({'detail': 'Email is already registered'}),
              409,
            );
          }
          return http.Response(
            jsonEncode({
              'id': 'u-1',
              'email': body['email'],
              'full_name': body['full_name'],
              'climate_zone': body['climate_zone'],
              'style_preferences': body['style_preferences'],
              'is_active': true,
            }),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/auth/change-password') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['current_password'] == 'expired') {
            return http.Response(
              jsonEncode({'detail': 'Invalid or expired authentication token'}),
              401,
            );
          }
          return http.Response(
            jsonEncode({'message': 'Password updated successfully'}),
            200,
          );
        }
        if (request.method == 'DELETE' && request.url.path == '/auth/me') {
          return http.Response('', 204);
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'jwt_prof',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      UserProfile? latestUser = const UserProfile(
        id: 'u-1',
        email: 'aria@rewear.ai',
        fullName: 'Aria',
      );
      var deletedCalled = false;
      var expiredCalled = false;

      Widget buildSubject() => MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setHostState) => ProfilePage(
                  totalClothes: 1,
                  reusedItems: 0,
                  averageCostPerWear: 0,
                  currentUser: latestUser,
                  apiClient: api,
                  onProfileUpdated: (updated) {
                    setHostState(() => latestUser = updated);
                  },
                  onAccountDeleted: () async {
                    deletedCalled = true;
                    setHostState(() => latestUser = null);
                  },
                  onSessionExpired: () async {
                    expiredCalled = true;
                  },
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      // 1) Edit Profile handles 409 conflict inline, then succeeds on valid email.
      await tester.ensureVisible(find.text('Edit Profile'));
      await tester.tap(find.text('Edit Profile'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField).at(1), 'dup@rewear.ai');
      await tester.tap(find.text('Save Profile'));
      await tester.pumpAndSettle();
      expect(find.text('Email is already registered'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField).at(0), 'Aria Rao');
      await tester.enterText(find.byType(TextFormField).at(1), 'aria.rao@rewear.ai');
      await tester.enterText(find.byType(TextFormField).at(2), 'Tropical');
      await tester.tap(find.text('Save Profile'));
      await tester.pumpAndSettle();

      expect(latestUser?.fullName, 'Aria Rao');
      expect(latestUser?.climateZone, 'Tropical');
      expect(find.textContaining('Climate zone: Tropical'), findsOneWidget);

      // Dismiss SnackBar before next sheet.
      await tester.pump(const Duration(seconds: 5));

      // 2) Change Password validates mismatch then succeeds.
      await tester.ensureVisible(find.text('Change Password'));
      await tester.tap(find.text('Change Password'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField).at(0), 'oldPass123');
      await tester.enterText(find.byType(TextFormField).at(1), 'newPass456');
      await tester.enterText(find.byType(TextFormField).at(2), 'different');
      await tester.tap(find.text('Update Password'));
      await tester.pump();
      expect(find.text('Passwords do not match.'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField).at(2), 'newPass456');
      await tester.tap(find.text('Update Password'));
      await tester.pumpAndSettle();
      expect(find.text('Password updated successfully'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));

      // 3) Delete Account requires password + checkbox, deletes & clears local data.
      await tester.ensureVisible(find.text('Delete Account'));
      await tester.tap(find.text('Delete Account'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'newPass456');
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      await tester.tap(find.text('Confirm Delete'));
      await tester.pumpAndSettle();

      expect(deletedCalled, isTrue);
      expect(expiredCalled, isFalse);
      expect(await AuthSessionService.loadToken(), isNull);
      expect(await LocalWardrobeStorage.loadWardrobe(), isEmpty);

      // 4) Expired session (401) triggers session-expiry cleanup and callback.
      latestUser = const UserProfile(id: 'u-1', email: 'aria@rewear.ai');
      api.setAuthToken('jwt_prof');
      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Change Password'));
      await tester.tap(find.text('Change Password'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField).at(0), 'expired');
      await tester.enterText(find.byType(TextFormField).at(1), 'newPass789');
      await tester.enterText(find.byType(TextFormField).at(2), 'newPass789');
      await tester.tap(find.text('Update Password'));
      await tester.pumpAndSettle();

      expect(expiredCalled, isTrue);
      expect(api.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
      const secureStorage = FlutterSecureStorage();
      expect(await secureStorage.read(key: AuthSessionService.tokenKey), isNull);
    });

    test('deleteAccount clears gender preference, local state, private image cache, and token', () async {
      SharedPreferences.setMockInitialValues({
        LocalWardrobeStorage.wardrobeKey: jsonEncode([
          {'id': 'item-1', 'name': 'Shirt', 'category': 'shirt'},
        ]),
        LocalWardrobeStorage.genderPreferenceKey: 'female',
        LocalWardrobeStorage.lastAuthUserIdKey: 'u-del',
        LocalWardrobeStorage.offlineSyncQueueKey: jsonEncode([
          {
            'operation_id': 'op_1',
            'entity_type': 'wearLog',
            'action': 'create',
            'local_id': 'wl_1',
            'payload': {'clothing_item_id': 'item-1'},
            'created_at': DateTime.now().toUtc().toIso8601String(),
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          },
        ]),
      });

      await AuthSessionService.saveSession(
        token: 'jwt_del',
        user: const UserProfile(id: 'u-del', email: 'del@rewear.ai'),
      );
      PrivateImageCache.instance.put(
        'del::item-1::ref',
        'item-1',
        Uint8List.fromList([1, 2, 3, 4]),
      );
      expect(PrivateImageCache.instance.get('del::item-1::ref'), isNotNull);

      final mockHttp = MockClient((request) async {
        if (request.method == 'DELETE' && request.url.path == '/auth/me') {
          return http.Response('', 204);
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(authToken: 'jwt_del', client: mockHttp);
      addTearDown(api.dispose);

      // clearSession (session expiry) preserves gender pref, queue, and lastAuthUserId
      await AuthSessionService.clearSession();
      expect(await LocalWardrobeStorage.loadGenderPreference(), isNotNull);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'u-del');

      // Re-save session & cache image, then permanently delete account
      await AuthSessionService.saveSession(
        token: 'jwt_del',
        user: const UserProfile(id: 'u-del', email: 'del@rewear.ai'),
      );
      api.setAuthToken('jwt_del');
      PrivateImageCache.instance.put(
        'del::item-1::ref2',
        'item-1',
        Uint8List.fromList([5, 6, 7, 8]),
      );

      await AuthSessionService.deleteAccount(
        apiClient: api,
        password: 'CorrectPassword!1',
      );

      expect(api.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
      expect(await AuthSessionService.loadCachedUser(), isNull);
      expect(await LocalWardrobeStorage.loadGenderPreference(), isNull);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), isNull);
      expect(await LocalWardrobeStorage.loadWardrobe(), isEmpty);
      expect(PrivateImageCache.instance.get('del::item-1::ref2'), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(LocalWardrobeStorage.offlineSyncQueueKey), isFalse);
    });
  });
}

class _FailingSecureStorage extends FlutterSecureStorage {
  const _FailingSecureStorage();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: 'KEYSTORE_ERROR', message: 'Keystore read failed');
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(code: 'KEYSTORE_ERROR', message: 'Keystore write failed');
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {}
}
