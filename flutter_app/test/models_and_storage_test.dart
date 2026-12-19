import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/core/wardrobe_constants.dart';
import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/models/purchase_check_result.dart';
import 'package:flutter_app/models/usage_prediction.dart';
import 'package:flutter_app/models/user_profile.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Model JSON parsing', () {
    test('ClothingItem.fromJson supports snake_case, camelCase, and local keys', () {
      final backendItem = ClothingItem.fromJson({
        'id': 'item-1',
        'name': 'Linen Shirt',
        'category': 'Tops',
        'image_url': 'https://example.com/shirt.jpg',
        'dominant_hex_codes': ['#FFFFFF', '#D9D9D9'],
        'wear_count': 4,
        'purchase_price': '1250.50',
        'is_uncertain': false,
      });

      expect(backendItem.id, 'item-1');
      expect(backendItem.wearCount, 4);
      expect(backendItem.purchasePrice, 1250.50);
      expect(backendItem.dominantHexCodes, ['#FFFFFF', '#D9D9D9']);

      final localItem = ClothingItem.fromJson({
        'id': 'local-1',
        'name': 'Denim Jacket',
        'category': 'Outerwear',
        'price': 2400,
        'wearCount': 2,
        'dominantHexCode': '#1F3A5F',
      });

      expect(localItem.purchasePrice, 2400.0);
      expect(localItem.wearCount, 2);
      expect(localItem.dominantHexCodes, ['#1F3A5F']);
    });

    test('UsagePrediction.fromJson parses snake_case and legacy camelCase keys', () {
      final snake = UsagePrediction.fromJson({
        'status': 'ready',
        'total_wears': 5,
        'predicted_wears': 7,
        'message': 'Forecast ready',
      });
      expect(snake.totalWears, 5);
      expect(snake.predictedWears, 7);

      final legacy = UsagePrediction.fromJson({
        'status': 'not_enough_data',
        'totalWears': 3,
        'predictedWears': 5,
      });
      expect(legacy.totalWears, 3);
      expect(legacy.predictedWears, 5);
    });

    test('PurchaseCheckResult.fromJson supports snake_case and backend aliases', () {
      final result = PurchaseCheckResult.fromJson({
        'redundancy_score': 42,
        'verdict': 'Unique',
        'compatibility_score': 88,
        'analysis_summary': 'Matches 4 existing bottoms.',
        'matching_item_ids': ['item-a', 'item-b'],
        'recommendation': 'Good addition.',
      });

      expect(result.redundancyScore, 42);
      expect(result.compatibilityScore, 88);
      expect(result.explanation, 'Matches 4 existing bottoms.');
      expect(result.similarItems, ['item-a', 'item-b']);
    });
  });

  group('ApiClient live payload parsing', () {
    test('getWardrobe and getUsagePrediction parse live API responses', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/wardrobe/items') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 'item-1',
                  'name': 'White Shirt',
                  'category': 'shirt',
                  'wear_count': 5,
                  'purchase_price': 799,
                },
                {
                  'id': 'item-2',
                  'name': 'Blue Jeans',
                  'category': 'jeans',
                  'wear_count': 8,
                  'purchase_price': 1299,
                },
                {
                  'id': 'item-3',
                  'name': 'Black Dress',
                  'category': 'dress',
                  'wear_count': 3,
                  'purchase_price': 1599,
                },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/usage-predictions') {
          return http.Response(
            jsonEncode({
              'total': 1,
              'skip': 0,
              'limit': 100,
              'items': [
                {
                  'id': 'pred-1',
                  'status': 'ready',
                  'current_cost_per_wear': 160,
                  'predicted_cost_per_wear_30_days': 120,
                  'total_wears': 5,
                  'predicted_wears': 7,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final client = ApiClient(
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(client.dispose);

      final wardrobe = await client.getWardrobe();
      expect(wardrobe.length, 3);
      expect(wardrobe.first.wearCount, 5);
      expect(wardrobe.first.purchasePrice, 799);

      final prediction = await client.getUsagePrediction();
      expect(prediction.totalWears, 5);
      expect(prediction.predictedWears, 7);
    });

    test('ClothingItem.toUpdateJson omits local:// image_url and normalizes category', () {
      final item = ClothingItem.fromJson({
        'id': 'item-patch-1',
        'name': 'Blue Jeans',
        'category': 'Bottoms',
        'image_url': 'local://users/u1/items/item-patch-1/abc.jpg',
        'dominant_hex_codes': ['#1F3A5F'],
        'attributes': {
          'occasions': ['college', 'casual'],
        },
      });
      final patchPayload = item.toUpdateJson();
      expect(patchPayload.containsKey('image_url'), isFalse);
      expect(patchPayload['category'], 'trousers');
      expect(patchPayload['attributes']['occasions'], ['college', 'casual']);

      final user = UserProfile.fromJson({
        'id': 'u1',
        'email': 'u@example.com',
        'style_preferences': {'gender_preference': 'male'},
      });
      expect(user.genderPreference, 'male');
      expect(
        validateOutfitSlotCompatibility(['dress', 'trousers']),
        isNotNull,
      );
      expect(
        validateOutfitSlotCompatibility(['shirt', 'jeans', 'jacket']),
        isNull,
      );
    });
  });

  group('LocalWardrobeStorage', () {
    test('logItemsWornToday increments wearCount, daily log, and reused_items once per day', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'item-1',
            'name': 'White Shirt',
            'category': 'Tops',
            'price': 800,
            'wearCount': 1,
          },
          {
            'id': 'item-2',
            'name': 'Blue Jeans',
            'category': 'Bottoms',
            'price': 1200,
            'wearCount': 0,
          },
        ]),
      );

      final date = DateTime(2026, 12, 11);
      final first = await LocalWardrobeStorage.logItemsWornToday(
        ['item-1', 'item-2'],
        date: date,
      );

      expect(first.newlyLoggedCount, 2);
      expect(first.reusedItemsCount, 2);
      expect(first.wornTodayIds, ['item-1', 'item-2']);
      expect(first.wardrobe[0]['wearCount'], 2);
      expect(first.wardrobe[1]['wearCount'], 1);

      // Duplicate wear on same day should be ignored.
      final duplicate = await LocalWardrobeStorage.logItemsWornToday(
        ['item-1'],
        date: date,
      );
      expect(duplicate.newlyLoggedCount, 0);
      expect(duplicate.reusedItemsCount, 2);
      expect(duplicate.wardrobe[0]['wearCount'], 2);
    });
  });
}
