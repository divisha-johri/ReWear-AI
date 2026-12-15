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

      // Pending ML routes throw 501 unless fallbackOnMissingRoute is true.
      final recs = await api.getRecommendations();
      expect(recs, isEmpty);
      await expectLater(
        () => api.checkPurchase(name: 'Test Tee'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 501)),
      );
      final check = await api.checkPurchase(
        name: 'Test Tee',
        fallbackOnMissingRoute: true,
      );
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

    test('configured ML endpoints integrate with FastAPI schemas and multipart upload', () async {
      final calls = <String>[];
      String? recBody;
      String? usageBody;
      String? purchaseContentType;
      Uint8List? purchaseBodyBytes;
      String? imageAuthHeader;

      final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01]);

      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');

        if (request.method == 'POST' && request.url.path == '/recommendations/outfits') {
          recBody = request.body;
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'generated_count': 1,
              'recommendations': [
                {
                  'id': 'rec-1',
                  'title': 'Casual Outfit #1',
                  'rationale': 'Recommended for casual wear.',
                  'confidence_score': 0.89,
                  'suggested_item_ids': ['item-1', 'item-2'],
                  'context': {'occasion': 'casual', 'weather_condition': 'hot'},
                },
              ],
            }),
            200,
          );
        }

        if (request.method == 'POST' && request.url.path == '/usage-predictions') {
          usageBody = request.body;
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'mode': 'ml',
              'model_source': 'ml',
              'user_total_logs': 10,
              'forecasted_count': 2,
              'not_enough_data_count': 1,
              'predictions': [
                {
                  'clothing_item_id': 'item-1',
                  'predicted_wears': 4.4,
                  'predicted_cost_per_wear': '150.00',
                  'utilization_tier': 'balanced',
                  'confidence_score': 0.82,
                  'clothing_item': {
                    'id': 'item-1',
                    'name': 'White Shirt',
                    'category': 'Tops',
                    'purchase_price': '1200.00',
                    'wear_count': 6,
                  },
                },
                {
                  'clothing_item_id': 'item-2',
                  'predicted_wears': 3.6,
                  'predicted_cost_per_wear': '250.00',
                  'utilization_tier': 'underused',
                  'confidence_score': 0.74,
                  'clothing_item': {
                    'id': 'item-2',
                    'name': 'Blue Jeans',
                    'category': 'Bottoms',
                    'purchase_price': '1800.00',
                    'wear_count': 4,
                  },
                },
              ],
              'insufficient_data_items': [
                {
                  'clothing_item_id': 'item-3',
                  'name': 'New Blazer',
                  'category': 'Outerwear',
                  'status': 'not_enough_data',
                  'message': 'Not enough data yet',
                  'observed_logs': 1,
                  'log_span_days': 0.0,
                },
              ],
            }),
            200,
          );
        }

        if (request.method == 'POST' && request.url.path == '/purchase-checks') {
          purchaseContentType = request.headers['content-type'];
          purchaseBodyBytes = request.bodyBytes;
          return http.Response(
            jsonEncode({
              'id': 'chk-1',
              'item_name': 'Olive Overshirt',
              'category': 'jacket',
              'verdict': 'unique',
              'compatibility_score': 0.84,
              'redundancy_score': 0.18,
              'analysis_summary': 'Low overlap with existing wardrobe.',
              'matching_item_ids': ['item-1'],
              'matching_items': [
                {'id': 'item-1', 'name': 'White Shirt', 'category': 'shirt'},
              ],
              'matching_outfit_count': 3,
            }),
            201,
          );
        }

        if (request.method == 'GET' && request.url.path == '/wardrobe/items/item-1/image') {
          imageAuthHeader = request.headers['Authorization'];
          return http.Response.bytes(
            pngBytes,
            200,
            headers: {'content-type': 'image/png'},
          );
        }

        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok-live',
        baseUrl: 'http://127.0.0.1:8000',
        recommendationsEndpoint: '/recommendations/outfits',
        usagePredictionEndpoint: '/usage-predictions',
        purchaseCheckEndpoint: '/purchase-checks',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final recs = await api.getRecommendations(
        occasion: 'casual',
        season: 'Summer',
        weatherCondition: 'hot',
      );
      expect(recs.length, 1);
      expect(recs.first.id, 'rec-1');
      expect(recs.first.clothingItemIds, ['item-1', 'item-2']);
      expect(recs.first.description, 'Recommended for casual wear.');
      expect(recs.first.compatibilityScore, closeTo(89.0, 0.01));
      expect(recs.first.occasion, 'casual');
      expect(jsonDecode(recBody!)['occasion'], 'casual');
      expect(jsonDecode(recBody!)['weather_condition'], 'hot');

      final prediction = await api.getUsagePrediction();
      expect(prediction.hasEnoughData, isTrue);
      expect(prediction.totalWears, 10);
      expect(prediction.predictedWears, 8);
      expect(prediction.itemForecasts.length, 3);
      expect(prediction.insufficientDataCount, 1);
      expect(jsonDecode(usageBody!)['mode'], 'ml');

      final purchase = await api.checkPurchase(
        name: 'Olive Overshirt',
        category: 'Outerwear',
        price: 2499,
        imageBytes: pngBytes,
        filename: 'overshirt.png',
        occasion: 'casual',
      );
      expect(purchaseContentType, contains('multipart/form-data'));
      expect(purchaseBodyBytes, isNotNull);
      expect(purchaseBodyBytes!.length, greaterThan(pngBytes.length));
      final purchaseBodyLatin1 = latin1.decode(purchaseBodyBytes!);
      expect(
        purchaseBodyLatin1.toLowerCase(),
        contains('content-disposition: form-data; name="file"; filename="overshirt.png"'),
      );
      expect(purchaseBodyLatin1, contains(latin1.decode(pngBytes)));
      expect(purchaseBodyLatin1, contains('Olive Overshirt'));
      expect(purchase.verdict, 'unique');
      expect(purchase.compatibilityScore, closeTo(84.0, 0.01));
      expect(purchase.redundancyScore, closeTo(18.0, 0.01));
      expect(purchase.similarItems, ['White Shirt (shirt)']);
      expect(purchase.matchingOutfitCount, 3);

      final fetchedImage = await api.fetchClothingImageBytes('item-1');
      expect(fetchedImage, pngBytes);
      expect(imageAuthHeader, 'Bearer tok-live');

      expect(calls, [
        'POST /recommendations/outfits',
        'POST /usage-predictions',
        'POST /purchase-checks',
        'GET /wardrobe/items/item-1/image',
      ]);
    });

    test('getUsagePrediction preserves not_enough_data when backend returns insufficient history', () async {
      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'status': 'insufficient_data',
            'detail': 'Insufficient wear history to generate forecasts yet.',
            'mode': 'ml',
            'model_source': 'ml',
            'user_total_logs': 2,
            'forecasted_count': 0,
            'not_enough_data_count': 1,
            'predictions': [],
            'insufficient_data_items': [
              {
                'clothing_item_id': 'item-1',
                'name': 'White Tee',
                'status': 'not_enough_data',
                'message': 'Need at least 3 logs',
                'observed_logs': 2,
              },
            ],
          }),
          200,
        );
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        usagePredictionEndpoint: '/usage-predictions',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final prediction = await api.getUsagePrediction();
      expect(prediction.hasEnoughData, isFalse);
      expect(prediction.status, 'not_enough_data');
      expect(prediction.predictedWears, 0);
      expect(prediction.itemForecasts.length, 1);
      expect(prediction.itemForecasts.first.isForecasted, isFalse);
    });
  });
}
