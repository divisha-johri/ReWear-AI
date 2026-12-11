import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/models/purchase_check_result.dart';
import 'package:flutter_app/models/usage_prediction.dart';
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
      expect(backendItem.costPerWear, closeTo(312.625, 0.001));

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
        'current_cost_per_wear': 160,
        'predicted_cost_per_wear_30_days': 120,
        'total_wears': 5,
        'predicted_wears': 7,
        'message': 'Forecast ready',
      });
      expect(snake.currentCostPerWear, 160);
      expect(snake.predictedCostPerWear30Days, 120);
      expect(snake.totalWears, 5);
      expect(snake.predictedWears, 7);

      final legacy = UsagePrediction.fromJson({
        'status': 'not_enough_data',
        'currentCPW': 200,
        'predictedCPW': 150,
        'totalWears': 3,
        'predictedWears': 5,
      });
      expect(legacy.currentCostPerWear, 200);
      expect(legacy.predictedCostPerWear30Days, 150);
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

  group('ApiClient mock mode', () {
    test('getWardrobe and getUsagePrediction return populated values', () async {
      final client = ApiClient(useMock: true);
      addTearDown(client.dispose);

      final wardrobe = await client.getWardrobe();
      expect(wardrobe.length, 3);
      expect(wardrobe.first.wearCount, 5);
      expect(wardrobe.first.purchasePrice, 799);

      final prediction = await client.getUsagePrediction();
      expect(prediction.currentCostPerWear, 160);
      expect(prediction.predictedCostPerWear30Days, 120);
      expect(prediction.totalWears, 5);
      expect(prediction.predictedWears, 7);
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
