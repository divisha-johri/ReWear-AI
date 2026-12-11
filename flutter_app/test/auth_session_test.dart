import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/auth_page.dart';
import 'package:flutter_app/models/user_profile.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/auth_session_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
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

      final api = ApiClient(useMock: false, client: mockHttp);
      addTearDown(api.dispose);

      final user = await AuthSessionService.login(
        apiClient: api,
        email: 'aria@rewear.ai',
        password: 'password123',
      );
      expect(user.displayName, 'Aria');
      expect(await AuthSessionService.loadToken(), 'jwt_token_1');

      final restoredApi = ApiClient(useMock: false, client: mockHttp);
      addTearDown(restoredApi.dispose);
      final restoredUser = await AuthSessionService.restoreSession(restoredApi);
      expect(restoredUser?.email, 'aria@rewear.ai');
      expect(restoredApi.authToken, 'jwt_token_1');

      await AuthSessionService.logout(restoredApi);
      expect(restoredApi.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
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

      final api = ApiClient(useMock: false, client: mockHttp);
      addTearDown(api.dispose);

      final restored = await AuthSessionService.restoreSession(api);
      expect(restored, isNull);
      expect(api.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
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

      final api = ApiClient(useMock: false, client: mockHttp);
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
}
