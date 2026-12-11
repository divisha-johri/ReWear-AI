
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/clothing_item.dart';
import '../models/outfit_recommendation.dart';
import '../models/usage_prediction.dart';
import '../models/purchase_check_result.dart';

class ApiClient {
  // Change this URL when Member 2 provides the backend.
  static const String baseUrl = 'http://127.0.0.1:8000';

  final bool useMock;
  final String? authToken;
  final http.Client _client;

  ApiClient({
    this.useMock = true,
    this.authToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (authToken != null)
          'Authorization': 'Bearer $authToken',
      };

  // --------------------------------------------------
  // COMMON HTTP REQUEST
  // --------------------------------------------------

  Future<dynamic> _request(
    String method,
    String endpoint, {
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$baseUrl$endpoint');

    late http.Response response;

    switch (method) {
      case 'GET':
        response = await _client.get(
          uri,
          headers: _headers,
        );
        break;

      case 'POST':
        response = await _client.post(
          uri,
          headers: _headers,
          body: jsonEncode(body ?? {}),
        );
        break;

      case 'PUT':
        response = await _client.put(
          uri,
          headers: _headers,
          body: jsonEncode(body ?? {}),
        );
        break;

      case 'DELETE':
        response = await _client.delete(
          uri,
          headers: _headers,
        );
        break;

      default:
        throw Exception('Unsupported HTTP method: $method');
    }

    if (response.statusCode >= 200 &&
        response.statusCode < 300) {
      if (response.body.isEmpty) return {};
      return jsonDecode(response.body);
    }

    throw Exception(
      'API Error ${response.statusCode}: ${response.body}',
    );
  }

  // --------------------------------------------------
  // 1. GET WARDROBE
  // --------------------------------------------------

  Future<List<ClothingItem>> getWardrobe() async {
    if (useMock) {
      return [
        ClothingItem.fromJson({
          'id': 'mock_1',
          'name': 'White Shirt',
          'category': 'Tops',
          'imageUrl': '',
          'dominantHexCodes': [],
          'wearCount': 5,
          'purchasePrice': 799,
          'isUncertain': false,
        }),
        ClothingItem.fromJson({
          'id': 'mock_2',
          'name': 'Blue Jeans',
          'category': 'Bottoms',
          'imageUrl': '',
          'dominantHexCodes': [],
          'wearCount': 8,
          'purchasePrice': 1299,
          'isUncertain': false,
        }),
        ClothingItem.fromJson({
          'id': 'mock_3',
          'name': 'Black Dress',
          'category': 'Dresses',
          'imageUrl': '',
          'dominantHexCodes': [],
          'wearCount': 3,
          'purchasePrice': 1599,
          'isUncertain': false,
        }),
      ];
    }

    final data = await _request('GET', '/api/wardrobe');

    final List items = data is List
        ? data
        : (data['items'] as List? ?? []);

    return items
        .map((item) => ClothingItem.fromJson(
              Map<String, dynamic>.from(item),
            ))
        .toList();
  }

  // --------------------------------------------------
  // 2. ADD CLOTHING
  // --------------------------------------------------

  Future<ClothingItem> addClothing(
    ClothingItem item,
  ) async {
    if (useMock) {
      return item;
    }

    final data = await _request(
      'POST',
      '/api/wardrobe',
      body: item.toJson(),
    );

    return ClothingItem.fromJson(
      Map<String, dynamic>.from(data),
    );
  }

  // --------------------------------------------------
  // 3. GET OUTFIT RECOMMENDATIONS
  // --------------------------------------------------

  Future<List<OutfitRecommendation>> getRecommendations() async {
    if (useMock) {
      return [];
    }

    final data = await _request(
      'GET',
      '/api/recommendations',
    );

    final List items = data is List
        ? data
        : (data['recommendations'] as List? ?? []);

    return items
        .map((item) => OutfitRecommendation.fromJson(
              Map<String, dynamic>.from(item),
            ))
        .toList();
  }

  // --------------------------------------------------
  // 4. USAGE PREDICTION
  // --------------------------------------------------

  Future<UsagePrediction> getUsagePrediction() async {
    if (useMock) {
      return UsagePrediction.fromJson({
        'status': 'not_enough_data',
        'currentCPW': 160,
        'predictedCPW': 120,
        'totalWears': 5,
        'predictedWears': 7,
        'message': 'Log more wears to unlock forecast.',
      });
    }

    final data = await _request(
      'GET',
      '/api/usage-prediction',
    );

    return UsagePrediction.fromJson(
      Map<String, dynamic>.from(data),
    );
  }

  // --------------------------------------------------
  // 5. LOG DAILY WEAR
  // --------------------------------------------------

  Future<bool> logWear(String clothingId) async {
    if (useMock) {
      return true;
    }

    final data = await _request(
      'POST',
      '/api/wardrobe/$clothingId/wear',
    );

    if (data is Map && data['success'] != null) {
      return data['success'] == true;
    }

    return true;
  }

  // --------------------------------------------------
  // 6. PURCHASE CHECK
  // --------------------------------------------------

  Future<PurchaseCheckResult> checkPurchase({
    String? name,
    String? category,
    double? price,
    String? imageBase64,
  }) async {
    if (useMock) {
      return PurchaseCheckResult(
        redundancyScore: 35,
        verdict: 'Consider Buying',
        compatibilityScore: 85,
        explanation:
            'This is a mock result. Connect the AI purchase-check API for real analysis.',
        similarItems: ['White Shirt'],
        recommendation:
            'Compare this item with your existing wardrobe before purchasing.',
      );
    }

    final data = await _request(
      'POST',
      '/api/purchase-check',
      body: {
        if (name != null) 'name': name,
        if (category != null) 'category': category,
        if (price != null) 'price': price,
        if (imageBase64 != null) 'imageBase64': imageBase64,
      },
    );

    return PurchaseCheckResult(
      redundancyScore:
          (data['redundancyScore'] as num?)?.toDouble() ?? 0,
      verdict: data['verdict']?.toString() ?? 'No verdict',
      compatibilityScore:
          (data['compatibilityScore'] as num?)?.toDouble() ?? 0,
      explanation: data['explanation']?.toString() ?? '',
      similarItems: List<String>.from(
        data['similarItems'] ?? [],
      ),
      recommendation:
          data['recommendation']?.toString() ?? '',
    );
  }

  // --------------------------------------------------
  // 7. DELETE CLOTHING
  // --------------------------------------------------

  Future<bool> deleteClothing(String clothingId) async {
    if (useMock) {
      return true;
    }

    await _request(
      'DELETE',
      '/api/wardrobe/$clothingId',
    );

    return true;
  }

  // --------------------------------------------------
  // CLOSE HTTP CLIENT
  // --------------------------------------------------

  void dispose() {
    _client.close();
  }
}

