import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/services/api_client.dart';

void main() {
  group('ApiClient FastAPI contract tests', () {
    test('auth login, register, and me hit /auth/* and attach Bearer token', () async {
      final calls = <String>[];
      String? capturedAuthHeader;

      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        capturedAuthHeader = request.headers['Authorization'];

        if (request.url.path == '/auth/register') {
          return http.Response(
            jsonEncode({
              'id': 'user-uuid-1',
              'email': 'test@example.com',
              'full_name': 'Test User',
              'is_active': true,
              'created_at': '2026-12-11T10:00:00Z',
              'updated_at': '2026-12-11T10:00:00Z',
            }),
            201,
          );
        }
        if (request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'jwt_abc_123',
              'token_type': 'bearer',
              'expires_in': 3600,
            }),
            200,
          );
        }
        if (request.url.path == '/auth/me') {
          return http.Response(
            jsonEncode({
              'id': 'user-uuid-1',
              'email': 'test@example.com',
              'full_name': 'Test User',
              'is_active': true,
              'created_at': '2026-12-11T10:00:00Z',
              'updated_at': '2026-12-11T10:00:00Z',
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final user = await api.register(
        email: 'Test@Example.com',
        password: 'password123',
        fullName: 'Test User',
      );
      expect(user.email, 'test@example.com');

      final token = await api.login(
        email: 'Test@Example.com',
        password: 'password123',
      );
      expect(token.accessToken, 'jwt_abc_123');
      expect(api.authToken, 'jwt_abc_123');

      final me = await api.getCurrentUser();
      expect(me.displayName, 'Test User');
      expect(capturedAuthHeader, 'Bearer jwt_abc_123');
      expect(calls, [
        'POST /auth/register',
        'POST /auth/login',
        'GET /auth/me',
      ]);
    });

    test('wardrobe CRUD and multipart image upload hit /wardrobe/items*', () async {
      final calls = <String>[];
      String? capturedUploadContentType;

      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}');

        if (request.method == 'GET' && request.url.path == '/wardrobe/items') {
          return http.Response(
            jsonEncode([
              {
                'id': 'item-1',
                'name': 'Olive Jacket',
                'category': 'Outerwear',
                'color': 'olive',
                'season': 'winter',
                'purchase_price': '2499.00',
                'wear_count': 3,
                'is_archived': false,
              },
            ]),
            200,
          );
        }

        if (request.method == 'POST' && request.url.path == '/wardrobe/items') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'id': 'item-new',
              ...body,
            }),
            201,
          );
        }

        if (request.method == 'PATCH' && request.url.path == '/wardrobe/items/item-new') {
          return http.Response(
            jsonEncode({
              'id': 'item-new',
              'name': 'Updated Shirt',
              'category': 'Tops',
              'wear_count': 0,
              'purchase_price': '999.00',
            }),
            200,
          );
        }

        if (request.method == 'POST' && request.url.path == '/wardrobe/items/item-new/image') {
          capturedUploadContentType = request.headers['content-type'];
          return http.Response(
            jsonEncode({
              'id': 'item-new',
              'name': 'Updated Shirt',
              'category': 'Tops',
              'image_url': 'local://users/u/items/item-new/pic.png',
              'wear_count': 0,
              'purchase_price': '999.00',
            }),
            200,
          );
        }

        if (request.method == 'DELETE' && request.url.path == '/wardrobe/items/item-new') {
          return http.Response('', 204);
        }

        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final items = await api.getWardrobe(category: 'Outerwear', season: 'winter');
      expect(items.length, 1);
      expect(items.first.purchasePrice, 2499.0);
      expect(items.first.color, 'olive');

      final created = await api.addClothing(
        const ClothingItem(
          id: '',
          name: 'White Shirt',
          category: 'Tops',
          purchasePrice: 999,
        ),
      );
      expect(created.id, 'item-new');

      final updated = await api.updateClothing('item-new', {'name': 'Updated Shirt'});
      expect(updated.name, 'Updated Shirt');

      final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]);
      final uploaded = await api.uploadClothingImage('item-new', pngBytes);
      expect(uploaded.imageUrl, 'local://users/u/items/item-new/pic.png');
      expect(capturedUploadContentType, contains('multipart/form-data'));

      final deleted = await api.deleteClothing('item-new');
      expect(deleted, isTrue);

      expect(calls, [
        'GET /wardrobe/items?include_archived=false&skip=0&limit=100&category=Outerwear&season=winter',
        'POST /wardrobe/items',
        'PATCH /wardrobe/items/item-new',
        'POST /wardrobe/items/item-new/image',
        'DELETE /wardrobe/items/item-new',
      ]);
    });

    test('outfits, wear-logs, and analytics endpoints parse responses accurately', () async {
      final mockHttp = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/outfits') {
          return http.Response(
            jsonEncode({
              'id': 'outfit-1',
              'user_id': 'u-1',
              'name': 'Campus Casual',
              'occasion': 'College',
              'is_favorite': true,
              'items': [
                {'id': 'oi-1', 'clothing_item_id': 'item-1', 'sort_order': 0},
              ],
            }),
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/wear-logs') {
          return http.Response(
            jsonEncode({
              'id': 'log-1',
              'user_id': 'u-1',
              'clothing_item_id': 'item-1',
              'worn_at': '2026-12-11T10:00:00Z',
              'occasion': 'Casual',
            }),
            201,
          );
        }
        if (request.method == 'GET' && request.url.path == '/analytics/overview') {
          return http.Response(
            jsonEncode({
              'total_wardrobe_items': 10,
              'total_outfits': 4,
              'total_wear_logs': 25,
              'most_worn_item': {
                'id': 'item-1',
                'name': 'White Shirt',
                'category': 'Tops',
                'wear_count': 9,
              },
            }),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/analytics/wardrobe-utilization') {
          return http.Response(
            jsonEncode({
              'total_items': 10,
              'worn_items': 7,
              'unworn_items': 3,
              'utilization_percentage': 70.0,
            }),
            200,
          );
        }
        return http.Response('{"detail": "Not Found"}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final outfit = await api.createOutfit(
        name: 'Campus Casual',
        occasion: 'College',
        isFavorite: true,
        clothingItemIds: ['item-1'],
      );
      expect(outfit.id, 'outfit-1');
      expect(outfit.isFavorite, isTrue);
      expect(outfit.clothingItemIds, ['item-1']);

      final logged = await api.logWear('item-1', occasion: 'Casual');
      expect(logged, isTrue);

      final overview = await api.getAnalyticsOverview();
      expect(overview.totalWardrobeItems, 10);
      expect(overview.mostWornItem?.name, 'White Shirt');

      final util = await api.getWardrobeUtilization();
      expect(util.utilizationPercentage, 70.0);

      // Pending ML routes do not call unconfirmed URLs and fall back safely.
      final recs = await api.getRecommendations();
      expect(recs, isEmpty);
      final check = await api.checkPurchase(name: 'Test Tee');
      expect(check.verdict, 'Consider Buying');

      // Straightforward runtime switch between live and mock modes.
      api.setUseMock(true);
      expect(await api.checkHealth(), isTrue);
      api.setUseMock(false);
    });

    test('ApiClient handles timeouts and network exceptions cleanly', () async {
      final slowClient = MockClient((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        return http.Response('{}', 200);
      });

      final api = ApiClient(
        useMock: false,
        baseUrl: 'http://127.0.0.1:8000',
        requestTimeout: const Duration(milliseconds: 10),
        client: slowClient,
      );
      addTearDown(api.dispose);

      await expectLater(
        () => api.getWardrobe(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isTimeout, 'isTimeout', isTrue)
              .having((e) => e.isNetworkError, 'isNetworkError', isTrue)
              .having((e) => e.statusCode, 'statusCode', 408),
        ),
      );
    });

    test('pending ML routes throw 501 when fallbackOnMissingRoute is false', () async {
      var httpCalled = false;
      final mockHttp = MockClient((request) async {
        httpCalled = true;
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await expectLater(
        () => api.checkPurchase(
          name: 'Jacket',
          fallbackOnMissingRoute: false,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 501)),
      );
      expect(httpCalled, isFalse);
    });

    test('ApiException extracts FastAPI detail messages', () async {
      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({'detail': 'Invalid email or password'}),
          401,
        );
      });

      final api = ApiClient(
        useMock: false,
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      expect(
        () => api.login(email: 'a@b.com', password: 'wrong'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.message, 'message', 'Invalid email or password'),
        ),
      );
    });
  });
}
