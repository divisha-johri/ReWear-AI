import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/models/user_profile.dart';
import 'package:flutter_app/models/wardrobe_vision_models.dart';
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
        if (request.method == 'GET' && request.url.path == '/recommendations') {
          return http.Response(
            jsonEncode({'total': 0, 'skip': 0, 'limit': 20, 'items': []}),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/purchase-checks') {
          return http.Response(
            jsonEncode({'detail': 'Image file is required'}),
            422,
          );
        }
        return http.Response('{"detail": "Not Found"}', 404);
      });

      final api = ApiClient(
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

      // Live /recommendations returns [] when backend returns empty list, and
      // checkPurchase sends real multipart POST /purchase-checks (propagating
      // validation errors instead of fabricating a mock score).
      final recs = await api.getRecommendations();
      expect(recs, isEmpty);
      await expectLater(
        () => api.checkPurchase(name: 'Test Tee'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 422)),
      );
    });

    test('ApiClient handles timeouts and network exceptions cleanly', () async {
      final slowClient = MockClient((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        return http.Response('{}', 200);
      });

      final api = ApiClient(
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

    test('analyzePurchase rejects empty image bytes cleanly before HTTP call', () async {
      var httpCalled = false;
      final mockHttp = MockClient((request) async {
        httpCalled = true;
        return http.Response('{}', 400);
      });

      final api = ApiClient(
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await expectLater(
        () => api.analyzePurchase(
          imageBytes: Uint8List(0),
          itemName: 'Jacket',
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400)),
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

    test('POST /recommendations/outfits, GET /recommendations, and actions match FastAPI contract', () async {
      final calls = <String>[];
      Map<String, dynamic>? capturedGenerateBody;

      final mockHttp = MockClient((request) async {
        calls.add(
          '${request.method} ${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}',
        );

        if (request.method == 'POST' && request.url.path == '/recommendations/outfits') {
          capturedGenerateBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'detail': null,
              'generated_count': 1,
              'recommendations': [
                {
                  'id': 'rec-uuid-1',
                  'user_id': 'u-1',
                  'outfit_id': null,
                  'recommendation_type': 'outfit',
                  'title': 'Work Outfit #1',
                  'rationale': 'Recommended for work wear featuring Crisp Shirt, Chinos (score 0.91).',
                  'context': {
                    'occasion': 'work',
                    'season': 'spring',
                    'weather_condition': 'mild',
                    'temperature_c': 22.5,
                  },
                  'suggested_item_ids': ['item-1', 'item-2'],
                  'confidence_score': 0.91,
                  'status': 'pending',
                  'created_at': '2026-12-12T10:00:00Z',
                  'updated_at': '2026-12-12T10:00:00Z',
                  'items': [
                    {
                      'id': 'item-1',
                      'user_id': 'u-1',
                      'name': 'Crisp Shirt',
                      'category': 'Tops',
                      'wear_count': 2,
                      'purchase_price': '1200.00',
                      'is_archived': false,
                      'created_at': '2026-12-10T10:00:00Z',
                      'updated_at': '2026-12-10T10:00:00Z',
                    },
                    {
                      'id': 'item-2',
                      'user_id': 'u-1',
                      'name': 'Chinos',
                      'category': 'Bottoms',
                      'wear_count': 3,
                      'purchase_price': '1800.00',
                      'is_archived': false,
                      'created_at': '2026-12-10T10:00:00Z',
                      'updated_at': '2026-12-10T10:00:00Z',
                    },
                  ],
                },
              ],
            }),
            200,
          );
        }

        if (request.method == 'GET' && request.url.path == '/recommendations') {
          return http.Response(
            jsonEncode({
              'total': 3,
              'skip': 1,
              'limit': 1,
              'items': [
                {
                  'id': 'rec-uuid-2',
                  'user_id': 'u-1',
                  'recommendation_type': 'outfit',
                  'title': 'Casual Outfit #2',
                  'rationale': 'Low wear count combo.',
                  'suggested_item_ids': ['item-1'],
                  'confidence_score': 0.78,
                  'status': 'pending',
                  'items': [],
                },
              ],
            }),
            200,
          );
        }

        if (request.method == 'PATCH' && request.url.path == '/recommendations/rec-uuid-1') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'id': 'rec-uuid-1',
              'user_id': 'u-1',
              'recommendation_type': 'outfit',
              'title': 'Work Outfit #1',
              'suggested_item_ids': ['item-1', 'item-2'],
              'confidence_score': 0.91,
              'status': body['status'],
              'items': [],
            }),
            200,
          );
        }

        if (request.method == 'POST' && request.url.path == '/recommendations/rec-uuid-1/save-outfit') {
          return http.Response(
            jsonEncode({
              'id': 'outfit-saved-1',
              'user_id': 'u-1',
              'name': 'Saved Work Look',
              'occasion': 'work',
              'is_favorite': true,
              'items': [
                {'id': 'oi-1', 'clothing_item_id': 'item-1', 'sort_order': 0},
                {'id': 'oi-2', 'clothing_item_id': 'item-2', 'sort_order': 1},
              ],
            }),
            201,
          );
        }

        if (request.method == 'DELETE' && request.url.path == '/recommendations/rec-uuid-2') {
          return http.Response('', 204);
        }

        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final gen = await api.generateOutfitRecommendations(
        occasion: 'work',
        season: 'spring',
        weatherCondition: 'mild',
        temperatureC: 22.5,
        topK: 4,
      );
      expect(gen.isOk, isTrue);
      expect(gen.generatedCount, 1);
      expect(gen.recommendations.first.title, 'Work Outfit #1');
      expect(gen.recommendations.first.occasion, 'work');
      expect(gen.recommendations.first.season, 'spring');
      expect(gen.recommendations.first.confidenceScore, closeTo(0.91, 0.001));
      expect(gen.recommendations.first.clothingItemIds, ['item-1', 'item-2']);
      expect(gen.recommendations.first.items.length, 2);
      expect(capturedGenerateBody, {
        'occasion': 'work',
        'season': 'spring',
        'weather_condition': 'mild',
        'temperature_c': 22.5,
        'top_k': 4,
      });

      final page = await api.getRecommendationsPage(
        status: 'pending',
        recommendationType: 'outfit',
        skip: 1,
        limit: 1,
      );
      expect(page.total, 3);
      expect(page.skip, 1);
      expect(page.limit, 1);
      expect(page.hasMore, isTrue);
      expect(page.items.first.id, 'rec-uuid-2');

      final updated = await api.updateRecommendationStatus('rec-uuid-1', 'accepted');
      expect(updated.isAccepted, isTrue);

      final savedOutfit = await api.saveRecommendationAsOutfit(
        'rec-uuid-1',
        name: 'Saved Work Look',
        isFavorite: true,
      );
      expect(savedOutfit.id, 'outfit-saved-1');
      expect(savedOutfit.clothingItemIds, ['item-1', 'item-2']);

      expect(await api.deleteRecommendation('rec-uuid-2'), isTrue);

      expect(calls, [
        'POST /recommendations/outfits',
        'GET /recommendations?skip=1&limit=1&status=pending&recommendation_type=outfit',
        'PATCH /recommendations/rec-uuid-1',
        'POST /recommendations/rec-uuid-1/save-outfit',
        'DELETE /recommendations/rec-uuid-2',
      ]);
    });

    test('POST /usage-predictions and GET /usage-predictions match FastAPI contract and pagination', () async {
      final calls = <String>[];
      Map<String, dynamic>? capturedPostBody;

      final mockHttp = MockClient((request) async {
        calls.add(
          '${request.method} ${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}',
        );

        if (request.method == 'POST' && request.url.path == '/usage-predictions') {
          capturedPostBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'detail': null,
              'mode': 'ml',
              'model_source': 'random_forest_v1',
              'user_total_logs': 18,
              'user_span_days': 45.0,
              'forecasted_count': 1,
              'not_enough_data_count': 1,
              'predictions': [
                {
                  'id': 'pred-1',
                  'user_id': 'u-1',
                  'clothing_item_id': 'item-1',
                  'prediction_horizon_days': 30,
                  'predicted_wears': 4.6,
                  'predicted_cost_per_wear': '188.24',
                  'utilization_tier': 'balanced',
                  'confidence_score': 0.82,
                  'factors': {
                    'mode': 'ml',
                    'model_source': 'random_forest_v1',
                    'observed_logs': 6,
                    'message': 'Steady 30-day rotation expected.',
                  },
                  'predicted_at': '2026-12-12T10:00:00Z',
                  'created_at': '2026-12-12T10:00:00Z',
                  'updated_at': '2026-12-12T10:00:00Z',
                  'clothing_item': {
                    'id': 'item-1',
                    'user_id': 'u-1',
                    'name': 'Oxford Shirt',
                    'category': 'Tops',
                    'purchase_price': '1200.00',
                    'wear_count': 6,
                    'is_archived': false,
                    'created_at': '2026-12-01T10:00:00Z',
                    'updated_at': '2026-12-10T10:00:00Z',
                  },
                },
              ],
              'insufficient_data_items': [
                {
                  'clothing_item_id': 'item-2',
                  'name': 'New Coat',
                  'category': 'Outerwear',
                  'status': 'not_enough_data',
                  'message': 'Need at least 2 logs.',
                  'observed_logs': 0,
                  'log_span_days': 0.0,
                },
              ],
            }),
            200,
          );
        }

        if (request.method == 'GET' && request.url.path == '/usage-predictions') {
          return http.Response(
            jsonEncode({
              'total': 5,
              'skip': 0,
              'limit': 10,
              'items': [
                {
                  'id': 'pred-1',
                  'user_id': 'u-1',
                  'clothing_item_id': 'item-1',
                  'prediction_horizon_days': 30,
                  'predicted_wears': 4.6,
                  'predicted_cost_per_wear': '188.24',
                  'utilization_tier': 'balanced',
                  'confidence_score': 0.82,
                  'factors': {
                    'mode': 'ml',
                    'observed_logs': 6,
                    'message': 'Steady 30-day rotation expected.',
                  },
                  'clothing_item': {
                    'id': 'item-1',
                    'user_id': 'u-1',
                    'name': 'Oxford Shirt',
                    'category': 'Tops',
                    'purchase_price': '1200.00',
                    'wear_count': 6,
                  },
                },
              ],
            }),
            200,
          );
        }

        if (request.method == 'GET' && request.url.path == '/usage-predictions/pred-1') {
          return http.Response(
            jsonEncode({
              'id': 'pred-1',
              'user_id': 'u-1',
              'clothing_item_id': 'item-1',
              'prediction_horizon_days': 30,
              'predicted_wears': 4.6,
              'predicted_cost_per_wear': '188.24',
              'utilization_tier': 'balanced',
              'confidence_score': 0.82,
            }),
            200,
          );
        }

        if (request.method == 'DELETE' && request.url.path == '/usage-predictions/pred-1') {
          return http.Response('', 204);
        }

        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final gen = await api.generateUsagePredictions(
        clothingItemIds: ['item-1', 'item-2'],
        mode: 'ml',
      );
      expect(gen.isOk, isTrue);
      expect(gen.forecastedCount, 1);
      expect(gen.notEnoughDataCount, 1);
      expect(gen.predictions.first.predictedWearsExact, closeTo(4.6, 0.001));
      expect(gen.predictions.first.predictedWears, 5);
      expect(gen.predictions.first.predictedCostPerWear30Days, closeTo(188.24, 0.001));
      expect(gen.predictions.first.currentCostPerWear, closeTo(200.0, 0.001));
      expect(gen.insufficientDataItems.first.name, 'New Coat');
      expect(capturedPostBody, {
        'clothing_item_ids': ['item-1', 'item-2'],
        'mode': 'ml',
      });

      final page = await api.getUsagePredictions(
        utilizationTier: 'balanced',
        mode: 'ml',
        minConfidence: 0.7,
        latestOnly: true,
        skip: 0,
        limit: 10,
      );
      expect(page.total, 5);
      expect(page.hasMore, isTrue);
      expect(page.items.first.utilizationTier, 'balanced');

      final summary = page.toSummaryPrediction();
      expect(summary.hasEnoughData, isTrue);
      expect(summary.predictedCostPerWear30Days, closeTo(188.24, 0.001));
      expect(summary.totalWears, 6);

      final single = await api.getUsagePredictionById('pred-1');
      expect(single.id, 'pred-1');
      expect(single.hasEnoughData, isTrue);

      expect(await api.deleteUsagePrediction('pred-1'), isTrue);

      expect(calls, [
        'POST /usage-predictions',
        'GET /usage-predictions?skip=0&limit=10&latest_only=true&utilization_tier=balanced&mode=ml&min_confidence=0.7',
        'GET /usage-predictions/pred-1',
        'DELETE /usage-predictions/pred-1',
      ]);
    });

    test('recommendations and usage predictions propagate 503 and 429 errors without mock fallback', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/recommendations/outfits') {
          return http.Response(
            jsonEncode({
              'detail': 'ML features are disabled. Set ML_ENABLED=true to enable ML inference.',
            }),
            503,
          );
        }
        if (request.url.path == '/usage-predictions') {
          return http.Response(
            jsonEncode({'error': 'Rate limit exceeded: 20 per 1 minute'}),
            429,
          );
        }
        return http.Response('{"detail": "Not Found"}', 404);
      });

      final api = ApiClient(
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await expectLater(
        () => api.generateOutfitRecommendations(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => e.isServiceUnavailable, 'isServiceUnavailable', isTrue)
              .having((e) => e.message, 'message', contains('ML_ENABLED=true')),
        ),
      );

      await expectLater(
        () => api.getUsagePrediction(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having((e) => e.message, 'message', contains('Rate limit exceeded')),
        ),
      );

      await expectLater(
        () => api.getRecommendations(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.isNotFound, 'isNotFound', isTrue),
        ),
      );

      // Verify normalized context query parameters on GET /recommendations.
      Uri? capturedRecUri;
      final filterMockHttp = MockClient((request) async {
        capturedRecUri = request.url;
        return http.Response(
          jsonEncode({'total': 0, 'skip': 0, 'limit': 20, 'items': []}),
          200,
        );
      });
      final filterApi = ApiClient(authToken: 'tok', client: filterMockHttp);
      addTearDown(filterApi.dispose);

      await filterApi.getRecommendationsPage(
        genderPreference: 'female',
        occasion: 'Ethnic',
        weather: 'Cold',
      );
      expect(capturedRecUri?.queryParameters['gender_preference'], 'female');
      expect(capturedRecUri?.queryParameters['occasion'], 'ethnic');
      expect(capturedRecUri?.queryParameters['weather_condition'], 'cool');
      expect(capturedRecUri?.queryParameters.containsKey('weather'), isFalse);

      await filterApi.getRecommendationsPage(
        genderPreference: 'all',
        occasion: 'All',
        weather: 'Any weather',
      );
      expect(capturedRecUri?.queryParameters.containsKey('gender_preference'), isFalse);
      expect(capturedRecUri?.queryParameters.containsKey('occasion'), isFalse);
      expect(capturedRecUri?.queryParameters.containsKey('weather_condition'), isFalse);
    });

    test('GET /wardrobe/items/{id}/image sends Authorization header and handles 401/404 errors', () async {
      final authHeaders = <String?>[];
      final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01]);

      final mockHttp = MockClient((request) async {
        authHeaders.add(request.headers['Authorization']);
        if (request.method == 'GET' &&
            request.url.path == '/wardrobe/items/item-42/image') {
          if (request.headers['Authorization'] == 'Bearer secret-jwt-token') {
            return http.Response.bytes(
              pngBytes,
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          return http.Response(
            jsonEncode({'detail': 'Not authenticated'}),
            401,
          );
        }
        return http.Response(
          jsonEncode({'detail': 'Stored image not found'}),
          404,
        );
      });

      final api = ApiClient(
        authToken: 'secret-jwt-token',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final bytes = await api.getWardrobeItemImage('item-42');
      expect(bytes, pngBytes);
      expect(authHeaders.last, 'Bearer secret-jwt-token');

      await expectLater(
        () => api.getWardrobeItemImage('missing-item'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => e.message, 'message', 'Stored image not found'),
        ),
      );

      api.setAuthToken(null);
      await expectLater(
        () => api.getWardrobeItemImage('item-42'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue),
        ),
      );
      expect(authHeaders.last, isNull);
    });

    test('ClothingItem sanitizes server-managed local:// refs on serialization', () {
      final item = ClothingItem.fromJson({
        'id': 'item-uuid-9',
        'name': 'Linen Blazer',
        'category': 'Outerwear',
        'image_url': 'local://users/secret-user-id/items/item-uuid-9/photo.jpg',
        'wear_count': 2,
        'purchase_price': '2400.00',
      });

      final createPayload = item.toCreateJson();
      expect(createPayload.containsKey('image_url'), isFalse);

      final localMap = item.toLocalMap();
      expect(localMap['image_url'], startsWith('local://private/item-uuid-9/'));
      expect(localMap['image_url'], isNot(contains('secret-user-id')));
      expect(localMap['image_url'], isNot(contains('photo.jpg')));
    });

    test('POST /purchase-checks multipart upload, GET list/detail/image, and DELETE match FastAPI contract', () async {
      final calls = <String>[];
      String? capturedContentType;
      String? capturedMultipartBody;
      String? capturedImageAuth;
      final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01]);

      final mockHttp = MockClient.streaming((request, bodyStream) async {
        calls.add(
          '${request.method} ${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}',
        );
        final bodyBytes = await bodyStream.toBytes();
        final bodyText = utf8.decode(bodyBytes, allowMalformed: true);

        if (request.method == 'POST' && request.url.path == '/purchase-checks') {
          capturedContentType = request.headers['content-type'];
          capturedMultipartBody = bodyText;
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'id': 'pc-uuid-1',
                  'user_id': 'u-1',
                  'item_name': 'Olive Overshirt',
                  'category': 'Outerwear',
                  'color': 'olive',
                  'brand': 'ReWear',
                  'price': '2499.00',
                  'image_url': 'local://users/u-1/purchase_checks/pc-uuid-1/cand.png',
                  'verdict': 'unique',
                  'compatibility_score': null,
                  'redundancy_score': 0.24,
                  'analysis_summary': 'Visual check verdict: unique.',
                  'matching_item_ids': ['item-1'],
                  'matching_items': [
                    {
                      'id': 'item-1',
                      'user_id': 'u-1',
                      'name': 'Navy Chinos',
                      'category': 'Bottoms',
                      'wear_count': 4,
                      'purchase_price': '1500.00',
                    },
                  ],
                  'compared_embeddings_count': 2,
                  'total_active_wardrobe_items': 3,
                  'missing_embeddings_count': 1,
                }),
              ),
            ),
            201,
          );
        }

        if (request.method == 'GET' && request.url.path == '/purchase-checks') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'total': 3,
                  'skip': 1,
                  'limit': 1,
                  'items': [
                    {
                      'id': 'pc-uuid-2',
                      'user_id': 'u-1',
                      'item_name': 'White Tee',
                      'category': 'Tops',
                      'verdict': 'redundant',
                      'redundancy_score': 0.88,
                      'compatibility_score': 0.72,
                      'image_url': 'local://users/u-1/purchase_checks/pc-uuid-2/t.png',
                      'matching_item_ids': ['item-2'],
                      'matching_items': [],
                    },
                  ],
                }),
              ),
            ),
            200,
          );
        }

        if (request.method == 'GET' && request.url.path == '/purchase-checks/pc-uuid-1') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'id': 'pc-uuid-1',
                  'user_id': 'u-1',
                  'item_name': 'Olive Overshirt',
                  'category': 'Outerwear',
                  'verdict': 'unique',
                  'redundancy_score': 0.24,
                  'compatibility_score': 0.91,
                  'image_url': 'local://users/u-1/purchase_checks/pc-uuid-1/cand.png',
                  'matching_item_ids': [],
                  'matching_items': [],
                }),
              ),
            ),
            200,
          );
        }

        if (request.method == 'GET' && request.url.path == '/purchase-checks/pc-uuid-1/image') {
          capturedImageAuth = request.headers['Authorization'];
          return http.StreamedResponse(
            Stream.value(pngBytes),
            200,
            headers: {'content-type': 'image/png'},
          );
        }

        if (request.method == 'DELETE' && request.url.path == '/purchase-checks/pc-uuid-1') {
          return http.StreamedResponse(const Stream.empty(), 204);
        }

        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 404);
      });

      final api = ApiClient(
        authToken: 'pc-jwt',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final analyzed = await api.analyzePurchase(
        imageBytes: pngBytes,
        filename: 'overshirt.png',
        itemName: 'Olive Overshirt',
        category: 'Outerwear',
        brand: 'ReWear',
        price: 2499.0,
        occasion: 'work',
        season: 'winter',
        weatherCondition: 'cool',
        temperatureC: 16.5,
        similarityThreshold: 0.85,
        colorClusters: 4,
        backbone: 'resnet50',
      );

      expect(capturedContentType, contains('multipart/form-data'));
      expect(capturedMultipartBody, contains('name="file"'));
      expect(capturedMultipartBody, contains('filename="overshirt.png"'));
      expect(capturedMultipartBody, contains('name="item_name"'));
      expect(capturedMultipartBody, contains('Olive Overshirt'));
      expect(capturedMultipartBody, contains('name="similarity_threshold"'));
      expect(capturedMultipartBody, isNot(contains('image_base64')));

      expect(analyzed.id, 'pc-uuid-1');
      expect(analyzed.verdict, 'unique');
      expect(analyzed.hasCompatibilityScore, isFalse);
      expect(analyzed.redundancyScore, closeTo(24.0, 0.01));
      expect(analyzed.matchingItems.first.name, 'Navy Chinos');
      expect(analyzed.similarItems, ['Navy Chinos (Bottoms)']);
      expect(analyzed.comparedEmbeddingsCount, 2);
      expect(analyzed.missingEmbeddingsCount, 1);
      expect(analyzed.imageUrl, startsWith('local://private/pc_pc-uuid-1/'));

      final listResp = await api.getPurchaseChecks(verdict: 'redundant', skip: 1, limit: 1);
      expect(listResp.total, 3);
      expect(listResp.hasMore, isTrue);
      expect(listResp.items.first.id, 'pc-uuid-2');
      expect(listResp.items.first.redundancyScore, closeTo(88.0, 0.01));

      final detail = await api.getPurchaseCheck('pc-uuid-1');
      expect(detail.compatibilityScore, closeTo(91.0, 0.01));
      expect(detail.hasCompatibilityScore, isTrue);

      final image = await api.getPurchaseCheckImage('pc-uuid-1');
      expect(image, pngBytes);
      expect(capturedImageAuth, 'Bearer pc-jwt');

      expect(await api.deletePurchaseCheck('pc-uuid-1'), isTrue);

      expect(calls, [
        'POST /purchase-checks',
        'GET /purchase-checks?skip=1&limit=1&verdict=redundant',
        'GET /purchase-checks/pc-uuid-1',
        'GET /purchase-checks/pc-uuid-1/image',
        'DELETE /purchase-checks/pc-uuid-1',
      ]);
    });

    test('PATCH /auth/me, POST /auth/change-password, and DELETE /auth/me match FastAPI contract', () async {
      final calls = <String>[];
      Map<String, dynamic>? capturedPatchBody;
      Map<String, dynamic>? capturedPasswordBody;
      Map<String, dynamic>? capturedDeleteBody;

      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        final decoded = request.body.isNotEmpty
            ? jsonDecode(request.body) as Map<String, dynamic>
            : <String, dynamic>{};

        if (request.method == 'PATCH' && request.url.path == '/auth/me') {
          capturedPatchBody = decoded;
          if (decoded['email'] == 'taken@rewear.ai') {
            return http.Response(
              jsonEncode({'detail': 'Email is already registered'}),
              409,
            );
          }
          return http.Response(
            jsonEncode({
              'id': 'u-1',
              'email': decoded['email'] ?? 'aria@rewear.ai',
              'full_name': decoded['full_name'],
              'climate_zone': decoded['climate_zone'],
              'style_preferences': decoded['style_preferences'],
              'is_active': true,
              'created_at': '2026-12-10T10:00:00Z',
              'updated_at': '2026-12-12T10:00:00Z',
            }),
            200,
          );
        }

        if (request.method == 'POST' && request.url.path == '/auth/change-password') {
          capturedPasswordBody = decoded;
          if (decoded['current_password'] != 'oldPass123') {
            return http.Response(
              jsonEncode({'detail': 'Current password is incorrect'}),
              400,
            );
          }
          return http.Response(
            jsonEncode({'message': 'Password updated successfully'}),
            200,
          );
        }

        if (request.method == 'DELETE' && request.url.path == '/auth/me') {
          capturedDeleteBody = decoded;
          if (decoded['password'] != 'newPass456' || decoded['confirm'] != true) {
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
        authToken: 'account-jwt',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final updated = await api.updateCurrentUser(
        const UserProfileUpdateRequest(
          email: '  Aria.Updated@Rewear.ai ',
          fullName: 'Aria Kapoor',
          includeFullName: true,
          climateZone: 'Temperate',
          includeClimateZone: true,
          stylePreferences: {'styles': ['Minimal', 'Linen']},
          includeStylePreferences: true,
        ),
      );
      expect(updated.email, 'aria.updated@rewear.ai');
      expect(updated.fullName, 'Aria Kapoor');
      expect(updated.climateZone, 'Temperate');
      expect(updated.stylePreferences?['styles'], ['Minimal', 'Linen']);
      expect(capturedPatchBody?.containsKey('is_active'), isFalse);

      await expectLater(
        () => api.updateCurrentUser(
          const UserProfileUpdateRequest(email: 'taken@rewear.ai'),
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.message, 'message', 'Email is already registered'),
        ),
      );

      final pwRes = await api.changePassword(
        currentPassword: 'oldPass123',
        newPassword: 'newPass456',
      );
      expect(pwRes.message, 'Password updated successfully');
      expect(capturedPasswordBody, {
        'current_password': 'oldPass123',
        'new_password': 'newPass456',
      });

      await expectLater(
        () => api.deleteCurrentUser(password: 'wrong-pass'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400)),
      );
      expect(api.authToken, 'account-jwt');

      await api.deleteCurrentUser(password: 'newPass456', confirm: true);
      expect(capturedDeleteBody, {'password': 'newPass456', 'confirm': true});
      expect(api.authToken, isNull);

      expect(calls, [
        'PATCH /auth/me',
        'PATCH /auth/me',
        'POST /auth/change-password',
        'DELETE /auth/me',
        'DELETE /auth/me',
      ]);
    });

    test('POST /wardrobe/items/{id}/analyze and GET /wardrobe/items/{id}/embedding match FastAPI contract', () async {
      final calls = <String>[];
      Map<String, dynamic>? capturedAnalyzeBody;
      var embeddingExists = false;

      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');

        if (request.method == 'GET' &&
            request.url.path == '/wardrobe/items/item-1/embedding') {
          return http.Response(
            jsonEncode({
              'item_id': 'item-1',
              'exists': embeddingExists,
              'model_version': 'resnet50-imagenet-v1',
              'embedding_dim': embeddingExists ? 2048 : null,
              'extracted_at': embeddingExists ? '2026-12-13T10:00:00Z' : null,
            }),
            200,
          );
        }

        if (request.method == 'POST' &&
            request.url.path == '/wardrobe/items/item-1/analyze') {
          capturedAnalyzeBody = jsonDecode(request.body) as Map<String, dynamic>;
          embeddingExists = true;
          return http.Response(
            jsonEncode({
              'item_id': 'item-1',
              'category': 'Tops',
              'predicted_category': 't-shirt',
              'confidence': 0.93,
              'is_uncertain': false,
              'backbone': 'resnet50',
              'has_trained_head': true,
              'top_predictions': [
                {'category': 't-shirt', 'confidence': 0.93},
              ],
              'color': 'navy',
              'color_palette_names': ['navy', 'white'],
              'dominant_hex_codes': ['#1F3A5F', '#FFFFFF'],
              'applied': true,
              'embedding_persisted': true,
              'embedding_record': {
                'id': 'emb-1',
                'user_id': 'u-1',
                'clothing_item_id': 'item-1',
                'model_name': 'resnet50',
                'model_version': 'resnet50-imagenet-v1',
                'embedding_dim': 2048,
                'source_image_ref': 'local://users/u-1/items/item-1/pic.png',
                'extracted_at': '2026-12-13T10:00:00Z',
                'created_at': '2026-12-13T10:00:00Z',
                'updated_at': '2026-12-13T10:00:00Z',
              },
              'item': {
                'id': 'item-1',
                'user_id': 'u-1',
                'name': 'Navy Tee',
                'category': 'Tops',
                'color': 'navy',
                'wear_count': 2,
                'purchase_price': '799.00',
                'is_archived': false,
              },
            }),
            200,
          );
        }

        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'vision-jwt',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final initialStatus = await api.getWardrobeItemEmbeddingStatus('item-1');
      expect(initialStatus.exists, isFalse);
      expect(initialStatus.modelVersion, 'resnet50-imagenet-v1');
      expect(initialStatus.embeddingDim, isNull);

      final analysis = await api.analyzeWardrobeItem(
        'item-1',
        options: const WardrobeImageAnalyzeRequest(
          applySuggestions: true,
          includeEmbedding: true,
          colorClusters: 3,
          backbone: 'resnet50',
        ),
      );
      expect(capturedAnalyzeBody, {
        'apply_suggestions': true,
        'include_embedding': true,
        'color_clusters': 3,
        'backbone': 'resnet50',
      });
      expect(analysis.category, 'Tops');
      expect(analysis.confidence, closeTo(0.93, 0.001));
      expect(analysis.embeddingPersisted, isTrue);
      expect(analysis.embeddingRecord?.embeddingDim, 2048);
      expect(analysis.embeddingRecord?.sourceImageRef, startsWith('local://private/item-1/'));
      expect(analysis.item?.color, 'navy');

      final updatedStatus = await api.getWardrobeItemEmbeddingStatus('item-1');
      expect(updatedStatus.exists, isTrue);
      expect(updatedStatus.embeddingDim, 2048);
      expect(updatedStatus.extractedAt, isNotNull);

      expect(calls, [
        'GET /wardrobe/items/item-1/embedding',
        'POST /wardrobe/items/item-1/analyze',
        'GET /wardrobe/items/item-1/embedding',
      ]);
    });

    test('wardrobe analyze and embedding endpoints propagate 401, 403, 404, 422, 429, and 503 errors', () async {
      var nextStatus = 401;
      final mockHttp = MockClient((request) async {
        final message = switch (nextStatus) {
          401 => {'detail': 'Not authenticated'},
          403 => {'detail': 'Inactive user account'},
          404 => {'detail': 'Clothing item image not found'},
          422 => {
            'detail': [
              {'msg': 'Input should be less than or equal to 5'},
            ],
          },
          429 => {'error': 'Rate limit exceeded: 20 per 1 minute'},
          _ => {'detail': 'Vision features are disabled. Set VISION_ENABLED=true.'},
        };
        return http.Response(jsonEncode(message), nextStatus);
      });

      final api = ApiClient(
        authToken: 'vision-jwt',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      for (final code in [401, 403, 404, 422, 429, 503]) {
        nextStatus = code;
        await expectLater(
          () => api.analyzeWardrobeItem('item-1'),
          throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', code)),
        );
      }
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

      final apiMl = ApiClient(
        authToken: 'tok-live',
        baseUrl: 'http://127.0.0.1:8000',
        recommendationsEndpoint: '/recommendations/outfits',
        usagePredictionEndpoint: '/usage-predictions',
        purchaseCheckEndpoint: '/purchase-checks',
        client: mockHttp,
      );
      addTearDown(apiMl.dispose);

      final recs = await apiMl.getRecommendations(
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

      final prediction = await apiMl.getUsagePrediction();
      expect(prediction.hasEnoughData, isTrue);
      expect(prediction.totalWears, 10);
      expect(prediction.predictedWears, 8);
      expect(prediction.itemForecasts.length, 3);
      expect(prediction.insufficientDataCount, 1);
      expect(jsonDecode(usageBody!)['mode'], 'ml');

      final purchase = await apiMl.checkPurchase(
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

      final fetchedImage = await apiMl.fetchClothingImageBytes('item-1');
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

    test('detectImageMimeAndExtension validates magic bytes and rejects non-image payloads with 415', () {
      final jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00]);
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00,
      ]);
      final webpBytes = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00,
        0x57, 0x45, 0x42, 0x50,
      ]);

      final (jpegType, jpegExt) = ApiClient.detectImageMimeAndExtension(jpegBytes);
      expect(jpegType.mimeType, 'image/jpeg');
      expect(jpegExt, 'jpg');

      final (pngType, pngExt) = ApiClient.detectImageMimeAndExtension(pngBytes);
      expect(pngType.mimeType, 'image/png');
      expect(pngExt, 'png');

      final (webpType, webpExt) = ApiClient.detectImageMimeAndExtension(webpBytes);
      expect(webpType.mimeType, 'image/webp');
      expect(webpExt, 'webp');

      for (final invalidBytes in <Uint8List>[
        Uint8List.fromList(utf8.encode('not an image')),
        Uint8List.fromList(utf8.encode('GIF89a...')),
        Uint8List.fromList([0xFF, 0xD8]),
      ]) {
        expect(
          () => ApiClient.detectImageMimeAndExtension(invalidBytes),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 415),
          ),
        );
      }
    });

    test('onUnauthorized fires at most once per 401 and skips login, register, and unauthenticated calls', () async {
      var unauthorizedCalls = 0;
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01,
      ]);

      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({'detail': 'Unauthorized'}),
          401,
        );
      });

      final api = ApiClient(
        authToken: 'stale-jwt',
        client: mockHttp,
        onUnauthorized: () => unauthorizedCalls++,
      );
      addTearDown(api.dispose);

      // 1) Normal authenticated JSON request -> fires exactly ONCE (not twice).
      await expectLater(
        () => api.getWardrobe(),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(unauthorizedCalls, 1);

      // 2) /auth/login & /auth/register never trigger onUnauthorized even with stale token.
      await expectLater(
        () => api.login(email: 'a@rewear.ai', password: 'wrong'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      await expectLater(
        () => api.register(email: 'a@rewear.ai', password: 'password123'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(unauthorizedCalls, 1);

      // 3) Null or whitespace-only token never triggers onUnauthorized.
      api.setAuthToken(null);
      await expectLater(
        () => api.getWardrobe(),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      api.setAuthToken('   ');
      await expectLater(
        () => api.getWardrobeItemImage('item-1'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(unauthorizedCalls, 1);

      // 4) Authenticated binary/multipart paths each fire once.
      api.setAuthToken('valid-jwt');
      await expectLater(
        () => api.getWardrobeItemImage('item-1'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(unauthorizedCalls, 2);

      await expectLater(
        () => api.uploadClothingImage('item-1', pngBytes),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(unauthorizedCalls, 3);

      // 5) Insufficient-permission 403 does not trigger session expiry, whereas
      // FastAPI's inactive-account 403 is flagged as unauthorized/inactive.
      const permissionForbidden = ApiException(
        statusCode: 403,
        message: 'Insufficient permissions',
      );
      expect(permissionForbidden.isForbidden, isTrue);
      expect(permissionForbidden.isInactiveAccount, isFalse);
      expect(permissionForbidden.isUnauthorized, isFalse);

      const inactiveAccountForbidden = ApiException(
        statusCode: 403,
        message: 'Inactive user account',
      );
      expect(inactiveAccountForbidden.isForbidden, isTrue);
      expect(inactiveAccountForbidden.isInactiveAccount, isTrue);
      expect(inactiveAccountForbidden.isUnauthorized, isTrue);
    });
  });
}
