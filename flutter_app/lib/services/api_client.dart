import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../core/api_config.dart';
import '../models/analytics_models.dart';
import '../models/clothing_item.dart';
import '../models/outfit.dart';
import '../models/outfit_recommendation.dart';
import '../models/purchase_check_result.dart';
import '../models/usage_prediction.dart';
import '../models/user_profile.dart';
import '../models/wear_log.dart';

/// Structured error thrown when a FastAPI request fails.
class ApiException implements Exception {
  final int statusCode;
  final String message;
  final String? responseBody;
  final bool isNetworkError;
  final bool isTimeout;

  const ApiException({
    required this.statusCode,
    required this.message,
    this.responseBody,
    this.isNetworkError = false,
    this.isTimeout = false,
  });

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// REST API client aligned with confirmed ReWear AI FastAPI backend routes.
class ApiClient {
  final String baseUrl;
  final http.Client _client;
  final Duration requestTimeout;
  final Duration uploadTimeout;

  /// Optional endpoint paths for pending ML routes. Leave `null` until
  /// backend routes are confirmed and mounted in `backend/app/main.py`.
  final String? recommendationsEndpoint;
  final String? usagePredictionEndpoint;
  final String? purchaseCheckEndpoint;

  bool useMock;
  String? authToken;
  void Function()? onUnauthorized;

  ApiClient({
    bool? useMock,
    this.authToken,
    String? baseUrl,
    http.Client? client,
    Duration? requestTimeout,
    Duration? uploadTimeout,
    this.recommendationsEndpoint,
    this.usagePredictionEndpoint,
    this.purchaseCheckEndpoint,
    this.onUnauthorized,
  }) : useMock = useMock ?? ApiConfig.defaultUseMock,
       baseUrl = _normalizeBaseUrl(baseUrl ?? ApiConfig.baseUrl),
       _client = client ?? http.Client(),
       requestTimeout = requestTimeout ?? ApiConfig.requestTimeout,
       uploadTimeout = uploadTimeout ?? ApiConfig.uploadTimeout;

  static String _normalizeBaseUrl(String raw) {
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  /// Toggle between mock mode and live FastAPI requests at runtime.
  void setUseMock(bool value) {
    useMock = value;
  }

  void setAuthToken(String? token) {
    authToken =
        (token != null && token.trim().isNotEmpty) ? token.trim() : null;
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (authToken != null && authToken!.isNotEmpty)
          'Authorization': 'Bearer $authToken',
      };

  Uri _buildUri(String endpoint, [Map<String, String>? queryParameters]) {
    final normalizedEndpoint =
        endpoint.startsWith('/') ? endpoint : '/$endpoint';
    final uri = Uri.parse('$baseUrl$normalizedEndpoint');
    if (queryParameters == null || queryParameters.isEmpty) {
      return uri;
    }
    return uri.replace(queryParameters: queryParameters);
  }

  String _extractErrorMessage(int statusCode, String body) {
    if (body.trim().isEmpty) return 'Request failed with status $statusCode';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['detail'] != null) {
        final detail = decoded['detail'];
        if (detail is String) return detail;
        if (detail is List && detail.isNotEmpty) {
          final first = detail.first;
          if (first is Map && first['msg'] != null) {
            return first['msg'].toString();
          }
        }
        return detail.toString();
      }
    } catch (_) {
      // Fall back to raw response text.
    }
    return body;
  }

  Future<dynamic> _request(
    String method,
    String endpoint, {
    Map<String, dynamic>? body,
    Map<String, String>? queryParameters,
  }) async {
    final uri = _buildUri(endpoint, queryParameters);
    late http.Response response;

    try {
      switch (method.toUpperCase()) {
        case 'GET':
          response = await _client
              .get(uri, headers: _headers)
              .timeout(requestTimeout);
          break;
        case 'POST':
          response = await _client
              .post(
                uri,
                headers: _headers,
                body: jsonEncode(body ?? const <String, dynamic>{}),
              )
              .timeout(requestTimeout);
          break;
        case 'PATCH':
          response = await _client
              .patch(
                uri,
                headers: _headers,
                body: jsonEncode(body ?? const <String, dynamic>{}),
              )
              .timeout(requestTimeout);
          break;
        case 'PUT':
          response = await _client
              .put(
                uri,
                headers: _headers,
                body: jsonEncode(body ?? const <String, dynamic>{}),
              )
              .timeout(requestTimeout);
          break;
        case 'DELETE':
          response = await _client
              .delete(uri, headers: _headers)
              .timeout(requestTimeout);
          break;
        default:
          throw UnsupportedError('Unsupported HTTP method: $method');
      }
    } on TimeoutException {
      throw ApiException(
        statusCode: 408,
        message: 'Request timed out after ${requestTimeout.inSeconds}s ($endpoint).',
        isNetworkError: true,
        isTimeout: true,
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Network error reaching $baseUrl: ${e.message}',
        isNetworkError: true,
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.trim().isEmpty) return <String, dynamic>{};
      try {
        return jsonDecode(response.body);
      } on FormatException catch (e) {
        throw ApiException(
          statusCode: response.statusCode,
          message: 'Invalid JSON response from server: ${e.message}',
          responseBody: response.body,
        );
      }
    }

    if (response.statusCode == 401 &&
        authToken != null &&
        !endpoint.startsWith('/auth/login') &&
        !endpoint.startsWith('/auth/register')) {
      onUnauthorized?.call();
    }

    throw ApiException(
      statusCode: response.statusCode,
      message: _extractErrorMessage(response.statusCode, response.body),
      responseBody: response.body,
    );
  }

  // --------------------------------------------------
  // 0. HEALTH CHECK (`GET /health`)
  // --------------------------------------------------

  Future<bool> checkHealth() async {
    if (useMock) return true;
    try {
      final data = await _request('GET', '/health');
      return data is Map && data['status'] == 'ok';
    } catch (_) {
      return false;
    }
  }

  // --------------------------------------------------
  // 1. AUTHENTICATION (`/auth/*`)
  // --------------------------------------------------

  Future<UserProfile> register({
    required String email,
    required String password,
    String? fullName,
  }) async {
    if (useMock) {
      return UserProfile(
        id: 'mock_user_1',
        email: email.trim().toLowerCase(),
        fullName: fullName?.trim(),
      );
    }

    final data = await _request(
      'POST',
      '/auth/register',
      body: {
        'email': email.trim().toLowerCase(),
        'password': password,
        if (fullName != null && fullName.trim().isNotEmpty)
          'full_name': fullName.trim(),
      },
    );

    return UserProfile.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<AuthToken> login({
    required String email,
    required String password,
  }) async {
    if (useMock) {
      const token = AuthToken(accessToken: 'mock_jwt_token');
      setAuthToken(token.accessToken);
      return token;
    }

    final data = await _request(
      'POST',
      '/auth/login',
      body: {
        'email': email.trim().toLowerCase(),
        'password': password,
      },
    );

    final token = AuthToken.fromJson(Map<String, dynamic>.from(data as Map));
    setAuthToken(token.accessToken);
    return token;
  }

  Future<UserProfile> getCurrentUser() async {
    if (useMock) {
      return const UserProfile(
        id: 'mock_user_1',
        email: 'member@rewear.ai',
        fullName: 'Fashion Lover',
      );
    }

    final data = await _request('GET', '/auth/me');
    return UserProfile.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<UserProfile> updateProfile({
    String? email,
    String? fullName,
    String? climateZone,
    String? genderPreference,
    Map<String, dynamic>? stylePreferences,
  }) async {
    if (useMock) {
      return UserProfile(
        id: 'mock_user_1',
        email: email ?? 'member@rewear.ai',
        fullName: fullName ?? 'Fashion Lover',
        climateZone: climateZone,
        genderPreference: genderPreference,
        stylePreferences: stylePreferences,
      );
    }

    final body = <String, dynamic>{
      if (email != null && email.trim().isNotEmpty)
        'email': email.trim().toLowerCase(),
      if (fullName != null) 'full_name': fullName.trim(),
      if (climateZone != null) 'climate_zone': climateZone.trim(),
      if (genderPreference != null && genderPreference.trim().isNotEmpty)
        'gender_preference': genderPreference.trim().toLowerCase(),
      if (stylePreferences != null) 'style_preferences': stylePreferences,
    };

    final data = await _request('PATCH', '/auth/me', body: body);
    return UserProfile.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<String> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (useMock) {
      return 'Password updated successfully';
    }
    final data = await _request(
      'POST',
      '/auth/change-password',
      body: {
        'current_password': currentPassword,
        'new_password': newPassword,
      },
    );
    if (data is Map && data['message'] != null) {
      return data['message'].toString();
    }
    return 'Password updated successfully';
  }

  // --------------------------------------------------
  // 2. WARDROBE (`/wardrobe/items`)
  // --------------------------------------------------

  Future<List<ClothingItem>> getWardrobe({
    String? category,
    String? color,
    String? season,
    bool includeArchived = false,
    int skip = 0,
    int limit = 100,
  }) async {
    if (useMock) {
      return [
        ClothingItem.fromJson({
          'id': 'mock_1',
          'name': 'White Shirt',
          'category': 'Tops',
          'image_url': '',
          'dominant_hex_codes': <String>[],
          'wear_count': 5,
          'purchase_price': 799,
          'is_uncertain': false,
        }),
        ClothingItem.fromJson({
          'id': 'mock_2',
          'name': 'Blue Jeans',
          'category': 'Bottoms',
          'image_url': '',
          'dominant_hex_codes': <String>[],
          'wear_count': 8,
          'purchase_price': 1299,
          'is_uncertain': false,
        }),
        ClothingItem.fromJson({
          'id': 'mock_3',
          'name': 'Black Dress',
          'category': 'Dresses',
          'image_url': '',
          'dominant_hex_codes': <String>[],
          'wear_count': 3,
          'purchase_price': 1599,
          'is_uncertain': false,
        }),
      ];
    }

    final query = <String, String>{
      'include_archived': includeArchived.toString(),
      'skip': skip.toString(),
      'limit': limit.toString(),
      if (category != null && category.trim().isNotEmpty)
        'category': category.trim(),
      if (color != null && color.trim().isNotEmpty) 'color': color.trim(),
      if (season != null && season.trim().isNotEmpty) 'season': season.trim(),
    };

    final data = await _request(
      'GET',
      '/wardrobe/items',
      queryParameters: query,
    );

    final List<dynamic> items = data is List
        ? data
        : (data is Map && data['items'] is List
            ? data['items'] as List<dynamic>
            : <dynamic>[]);

    return items
        .whereType<Map>()
        .map((item) => ClothingItem.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  Future<ClothingItem> getWardrobeItem(String itemId) async {
    if (useMock) {
      final list = await getWardrobe();
      return list.firstWhere(
        (item) => item.id == itemId,
        orElse: () => list.first,
      );
    }

    final data = await _request('GET', '/wardrobe/items/$itemId');
    return ClothingItem.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<ClothingItem> addClothing(ClothingItem item) async {
    if (useMock) {
      return item.id.isEmpty
          ? item.copyWith(id: 'mock_${DateTime.now().microsecondsSinceEpoch}')
          : item;
    }

    final data = await _request(
      'POST',
      '/wardrobe/items',
      body: item.toCreateJson(),
    );

    return ClothingItem.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<ClothingItem> updateClothing(
    String itemId,
    Map<String, dynamic> updates,
  ) async {
    if (useMock) {
      return ClothingItem.fromJson({'id': itemId, ...updates});
    }

    final data = await _request(
      'PATCH',
      '/wardrobe/items/$itemId',
      body: updates,
    );

    return ClothingItem.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<bool> deleteClothing(String clothingId) async {
    if (useMock) {
      return true;
    }

    await _request('DELETE', '/wardrobe/items/$clothingId');
    return true;
  }

  /// Detects JPEG, PNG, or WebP from magic bytes to satisfy FastAPI's
  /// strict MIME/signature check in `POST /wardrobe/items/{item_id}/image`.
  static (MediaType, String) detectImageMimeAndExtension(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return (MediaType('image', 'jpeg'), 'jpg');
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return (MediaType('image', 'png'), 'png');
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return (MediaType('image', 'webp'), 'webp');
    }
    return (MediaType('image', 'jpeg'), 'jpg');
  }

  Future<ClothingItem> uploadClothingImage(
    String itemId,
    Uint8List imageBytes, {
    String? filename,
  }) async {
    if (useMock) {
      return ClothingItem(
        id: itemId,
        name: 'Uploaded Item',
        category: 'Tops',
        imageUrl: 'local://mock/$itemId.jpg',
      );
    }

    final (mediaType, ext) = detectImageMimeAndExtension(imageBytes);
    final effectiveFilename =
        (filename != null && filename.trim().isNotEmpty)
            ? filename.trim()
            : 'garment.$ext';

    final request = http.MultipartRequest(
      'POST',
      _buildUri('/wardrobe/items/$itemId/image'),
    );
    if (authToken != null && authToken!.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $authToken';
    }
    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        imageBytes,
        filename: effectiveFilename,
        contentType: mediaType,
      ),
    );

    late http.Response response;
    try {
      final streamedResponse =
          await _client.send(request).timeout(uploadTimeout);
      response = await http.Response.fromStream(streamedResponse)
          .timeout(uploadTimeout);
    } on TimeoutException {
      throw ApiException(
        statusCode: 408,
        message: 'Image upload timed out after ${uploadTimeout.inSeconds}s.',
        isNetworkError: true,
        isTimeout: true,
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Network error uploading image: ${e.message}',
        isNetworkError: true,
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      return ClothingItem.fromJson(decoded);
    }

    if (response.statusCode == 401 && authToken != null) {
      onUnauthorized?.call();
    }

    throw ApiException(
      statusCode: response.statusCode,
      message: _extractErrorMessage(response.statusCode, response.body),
      responseBody: response.body,
    );
  }

  /// Calls `POST /wardrobe/analyze-preview` before item creation to extract
  /// garment category, confidence, dominant hex palette, and palette color names.
  Future<Map<String, dynamic>> analyzeWardrobePreview(
    Uint8List imageBytes, {
    String? filename,
    int colorClusters = 3,
    String? backbone,
  }) async {
    if (useMock) {
      return <String, dynamic>{
        'category': 'shirt',
        'predicted_category': 'shirt',
        'confidence': 0.88,
        'is_uncertain': false,
        'color': 'White',
        'color_palette_names': <String>['White', 'Beige'],
        'dominant_hex_codes': <String>['#F5F5F0', '#EDE4D5'],
      };
    }

    final (mediaType, ext) = detectImageMimeAndExtension(imageBytes);
    final effectiveFilename =
        (filename != null && filename.trim().isNotEmpty)
            ? filename.trim()
            : 'preview.$ext';

    final request = http.MultipartRequest(
      'POST',
      _buildUri('/wardrobe/analyze-preview', {
        'color_clusters': colorClusters.toString(),
        if (backbone != null && backbone.trim().isNotEmpty)
          'backbone': backbone.trim(),
      }),
    );
    if (authToken != null && authToken!.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $authToken';
    }
    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        imageBytes,
        filename: effectiveFilename,
        contentType: mediaType,
      ),
    );

    late http.Response response;
    try {
      final streamedResponse =
          await _client.send(request).timeout(uploadTimeout);
      response = await http.Response.fromStream(streamedResponse)
          .timeout(uploadTimeout);
    } on TimeoutException {
      throw ApiException(
        statusCode: 408,
        message: 'Vision preview timed out after ${uploadTimeout.inSeconds}s.',
        isNetworkError: true,
        isTimeout: true,
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Network error analyzing preview: ${e.message}',
        isNetworkError: true,
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = jsonDecode(response.body);
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    }

    if (response.statusCode == 401 && authToken != null) {
      onUnauthorized?.call();
    }

    throw ApiException(
      statusCode: response.statusCode,
      message: _extractErrorMessage(response.statusCode, response.body),
      responseBody: response.body,
    );
  }

  /// Runs `POST /wardrobe/items/{id}/analyze` on a persisted wardrobe item.
  Future<Map<String, dynamic>> analyzeClothingItem(
    String itemId, {
    bool applySuggestions = true,
    bool includeEmbedding = true,
    int colorClusters = 3,
    String? backbone,
  }) async {
    if (useMock) {
      return <String, dynamic>{
        'item_id': itemId,
        'applied': applySuggestions,
      };
    }

    final data = await _request(
      'POST',
      '/wardrobe/items/$itemId/analyze',
      body: {
        'apply_suggestions': applySuggestions,
        'include_embedding': includeEmbedding,
        'color_clusters': colorClusters,
        if (backbone != null && backbone.trim().isNotEmpty)
          'backbone': backbone.trim(),
      },
    );
    return data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
  }

  Future<Uint8List?> fetchClothingImageBytes(String itemId) async {
    final trimmedId = itemId.trim();
    if (useMock || trimmedId.isEmpty) {
      return null;
    }

    final uri = _buildUri('/wardrobe/items/$trimmedId/image');
    final headers = <String, String>{
      'Accept': 'image/*',
      if (authToken != null && authToken!.isNotEmpty)
        'Authorization': 'Bearer $authToken',
    };

    try {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(uploadTimeout);
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          response.bodyBytes.isNotEmpty) {
        return response.bodyBytes;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // --------------------------------------------------
  // 3. OUTFITS (`/outfits`)
  // --------------------------------------------------

  Future<List<OutfitModel>> getOutfits({
    String? occasion,
    String? season,
    bool? isFavorite,
    int skip = 0,
    int limit = 100,
  }) async {
    if (useMock) {
      return const [];
    }

    final query = <String, String>{
      'skip': skip.toString(),
      'limit': limit.toString(),
      if (occasion != null && occasion.trim().isNotEmpty)
        'occasion': occasion.trim(),
      if (season != null && season.trim().isNotEmpty) 'season': season.trim(),
      if (isFavorite != null) 'is_favorite': isFavorite.toString(),
    };

    final data = await _request('GET', '/outfits', queryParameters: query);
    if (data is! List) return const [];

    return data
        .whereType<Map>()
        .map((entry) => OutfitModel.fromJson(Map<String, dynamic>.from(entry)))
        .toList();
  }

  Future<OutfitModel> getOutfit(String outfitId) async {
    if (useMock) {
      return OutfitModel(id: outfitId, name: 'Mock Outfit');
    }
    final data = await _request('GET', '/outfits/$outfitId');
    return OutfitModel.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<OutfitModel> createOutfit({
    required String name,
    String? description,
    String? occasion,
    String? season,
    bool isFavorite = false,
    List<String> clothingItemIds = const [],
  }) async {
    if (useMock) {
      return OutfitModel(
        id: 'mock_outfit_${DateTime.now().millisecondsSinceEpoch}',
        name: name,
        description: description,
        occasion: occasion,
        season: season,
        isFavorite: isFavorite,
        items: [
          for (var i = 0; i < clothingItemIds.length; i++)
            OutfitItemDetail(clothingItemId: clothingItemIds[i], sortOrder: i),
        ],
      );
    }

    final data = await _request(
      'POST',
      '/outfits',
      body: {
        'name': name,
        if (description != null && description.isNotEmpty)
          'description': description,
        if (occasion != null && occasion.isNotEmpty) 'occasion': occasion,
        if (season != null && season.isNotEmpty) 'season': season,
        'is_favorite': isFavorite,
        'clothing_item_ids': clothingItemIds,
      },
    );

    return OutfitModel.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<OutfitModel> updateOutfit(
    String outfitId, {
    String? name,
    String? description,
    String? occasion,
    String? season,
    bool? isFavorite,
    List<String>? clothingItemIds,
  }) async {
    if (useMock) {
      return OutfitModel(
        id: outfitId,
        name: name ?? 'Outfit',
        description: description,
        occasion: occasion,
        season: season,
        isFavorite: isFavorite ?? false,
      );
    }

    final data = await _request(
      'PATCH',
      '/outfits/$outfitId',
      body: {
        'name': ?name,
        'description': ?description,
        'occasion': ?occasion,
        'season': ?season,
        'is_favorite': ?isFavorite,
        'clothing_item_ids': ?clothingItemIds,
      },
    );

    return OutfitModel.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<bool> deleteOutfit(String outfitId) async {
    if (useMock) return true;
    await _request('DELETE', '/outfits/$outfitId');
    return true;
  }

  // --------------------------------------------------
  // 4. WEAR LOGS (`/wear-logs`)
  // --------------------------------------------------

  Future<WearLogEntry> createWearLog({
    String? clothingItemId,
    String? outfitId,
    DateTime? wornAt,
    String? occasion,
    String? weatherCondition,
    double? temperatureC,
    String? notes,
  }) async {
    if (clothingItemId == null && outfitId == null) {
      throw ArgumentError(
        'Either clothingItemId or outfitId must be provided.',
      );
    }

    if (useMock) {
      return WearLogEntry(
        id: 'mock_log_${DateTime.now().millisecondsSinceEpoch}',
        clothingItemId: clothingItemId,
        outfitId: outfitId,
        wornAt: wornAt ?? DateTime.now(),
        occasion: occasion,
        weatherCondition: weatherCondition,
        temperatureC: temperatureC,
        notes: notes,
      );
    }

    final data = await _request(
      'POST',
      '/wear-logs',
      body: {
        'clothing_item_id': ?clothingItemId,
        'outfit_id': ?outfitId,
        if (wornAt != null) 'worn_at': wornAt.toUtc().toIso8601String(),
        'occasion': ?occasion,
        'weather_condition': ?weatherCondition,
        'temperature_c': ?temperatureC,
        'notes': ?notes,
      },
    );

    return WearLogEntry.fromJson(Map<String, dynamic>.from(data as Map));
  }

  /// Convenience wrapper preserving the existing `logWear(clothingId)` signature
  /// while targeting FastAPI's `POST /wear-logs` route.
  Future<bool> logWear(
    String clothingId, {
    String? outfitId,
    DateTime? wornAt,
    String? occasion,
    String? weatherCondition,
    double? temperatureC,
    String? notes,
  }) async {
    if (useMock) {
      return true;
    }

    await createWearLog(
      clothingItemId: clothingId,
      outfitId: outfitId,
      wornAt: wornAt,
      occasion: occasion,
      weatherCondition: weatherCondition,
      temperatureC: temperatureC,
      notes: notes,
    );
    return true;
  }

  Future<List<WearLogEntry>> getWearLogs({
    String? clothingItemId,
    String? outfitId,
    String? occasion,
    int skip = 0,
    int limit = 100,
  }) async {
    if (useMock) return const [];

    final query = <String, String>{
      'skip': skip.toString(),
      'limit': limit.toString(),
      if (clothingItemId != null && clothingItemId.isNotEmpty)
        'clothing_item_id': clothingItemId,
      if (outfitId != null && outfitId.isNotEmpty) 'outfit_id': outfitId,
      if (occasion != null && occasion.trim().isNotEmpty)
        'occasion': occasion.trim(),
    };

    final data = await _request('GET', '/wear-logs', queryParameters: query);
    if (data is! List) return const [];

    return data
        .whereType<Map>()
        .map((entry) => WearLogEntry.fromJson(Map<String, dynamic>.from(entry)))
        .toList();
  }

  Future<WearLogEntry> updateWearLog(
    String logId,
    Map<String, dynamic> updates,
  ) async {
    if (useMock) {
      return WearLogEntry(id: logId, wornAt: DateTime.now());
    }
    final data = await _request('PATCH', '/wear-logs/$logId', body: updates);
    return WearLogEntry.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<bool> deleteWearLog(String logId) async {
    if (useMock) return true;
    await _request('DELETE', '/wear-logs/$logId');
    return true;
  }

  // --------------------------------------------------
  // 5. ANALYTICS (`/analytics/*`)
  // --------------------------------------------------

  Future<AnalyticsOverview> getAnalyticsOverview({
    bool includeArchived = false,
  }) async {
    if (useMock) {
      return const AnalyticsOverview(
        totalWardrobeItems: 3,
        totalOutfits: 0,
        totalWearLogs: 16,
      );
    }

    final data = await _request(
      'GET',
      '/analytics/overview',
      queryParameters: {'include_archived': includeArchived.toString()},
    );
    return AnalyticsOverview.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<WardrobeDistribution> getWardrobeDistribution({
    bool includeArchived = false,
  }) async {
    if (useMock) {
      return const WardrobeDistribution(
        totalItems: 3,
        byCategory: [
          DistributionBucket(label: 'Tops', count: 1),
          DistributionBucket(label: 'Bottoms', count: 1),
          DistributionBucket(label: 'Dresses', count: 1),
        ],
        byColor: [],
        bySeason: [],
      );
    }

    final data = await _request(
      'GET',
      '/analytics/wardrobe-distribution',
      queryParameters: {'include_archived': includeArchived.toString()},
    );
    return WardrobeDistribution.fromJson(
      Map<String, dynamic>.from(data as Map),
    );
  }

  Future<WearFrequency> getWearFrequency({int? year}) async {
    if (useMock) {
      return WearFrequency(year: year, totalWears: 0, months: const []);
    }

    final data = await _request(
      'GET',
      '/analytics/wear-frequency',
      queryParameters: year != null ? {'year': year.toString()} : null,
    );
    return WearFrequency.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<UnusedItemsReport> getUnusedItems({
    int? days,
    bool includeNeverWorn = true,
    bool includeArchived = false,
    int skip = 0,
    int limit = 20,
  }) async {
    if (useMock) {
      return UnusedItemsReport(
        total: 0,
        skip: skip,
        limit: limit,
        days: days,
        items: const [],
      );
    }

    final query = <String, String>{
      if (days != null) 'days': days.toString(),
      'include_never_worn': includeNeverWorn.toString(),
      'include_archived': includeArchived.toString(),
      'skip': skip.toString(),
      'limit': limit.toString(),
    };

    final data = await _request(
      'GET',
      '/analytics/unused-items',
      queryParameters: query,
    );
    return UnusedItemsReport.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<OutfitUsageReport> getOutfitUsage({
    int skip = 0,
    int limit = 20,
  }) async {
    if (useMock) {
      return const OutfitUsageReport(totalOutfits: 0, outfits: []);
    }

    final data = await _request(
      'GET',
      '/analytics/outfit-usage',
      queryParameters: {
        'skip': skip.toString(),
        'limit': limit.toString(),
      },
    );
    return OutfitUsageReport.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<WardrobeUtilization> getWardrobeUtilization({
    bool includeArchived = false,
  }) async {
    if (useMock) {
      return const WardrobeUtilization(
        totalItems: 3,
        wornItems: 3,
        unwornItems: 0,
        utilizationPercentage: 100.0,
      );
    }

    final data = await _request(
      'GET',
      '/analytics/wardrobe-utilization',
      queryParameters: {'include_archived': includeArchived.toString()},
    );
    return WardrobeUtilization.fromJson(
      Map<String, dynamic>.from(data as Map),
    );
  }

  // --------------------------------------------------
  // 6. ML & VISION ENDPOINTS (`/recommendations`, `/usage-predictions`, `/purchase-checks`)
  // --------------------------------------------------

  /// Calls [recommendationsEndpoint] (e.g. `POST /recommendations/outfits` or
  /// `GET /recommendations`) when configured; otherwise returns `[]`.
  Future<List<OutfitRecommendation>> getRecommendations({
    String? occasion,
    String? season,
    String? weatherCondition,
    double? temperatureC,
    String? genderPreference,
    int topK = 5,
    bool fallbackOnMissingRoute = true,
  }) async {
    final endpoint = recommendationsEndpoint?.trim();
    if (useMock || endpoint == null || endpoint.isEmpty) {
      return [];
    }

    try {
      final normalizedPath =
          endpoint.startsWith('/') ? endpoint : '/$endpoint';
      final isListOnlyEndpoint = normalizedPath == '/recommendations';
      final data = isListOnlyEndpoint
          ? await _request('GET', normalizedPath)
          : await _request(
              'POST',
              normalizedPath,
              body: {
                if (occasion != null && occasion.trim().isNotEmpty)
                  'occasion': occasion.trim(),
                if (season != null && season.trim().isNotEmpty)
                  'season': season.trim(),
                if (weatherCondition != null &&
                    weatherCondition.trim().isNotEmpty)
                  'weather_condition': weatherCondition.trim(),
                if (genderPreference != null &&
                    genderPreference.trim().isNotEmpty)
                  'gender_preference': genderPreference.trim().toLowerCase(),
                'temperature_c': ?temperatureC,
                'top_k': topK,
              },
            );

      final List<dynamic> items = data is List
          ? data
          : (data is Map
              ? ((data['recommendations'] ?? data['items']) as List<dynamic>? ??
                  <dynamic>[])
              : <dynamic>[]);

      return items
          .whereType<Map>()
          .map(
            (item) =>
                OutfitRecommendation.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList();
    } on ApiException catch (e) {
      if (fallbackOnMissingRoute && e.statusCode == 404) {
        return [];
      }
      rethrow;
    }
  }

  /// Calls [usagePredictionEndpoint] (e.g. `POST /usage-predictions`) when
  /// configured and aggregates per-item 30-day wear forecasts.
  Future<UsagePrediction> getUsagePrediction({
    List<String>? clothingItemIds,
    String mode = 'ml',
    bool fallbackOnMissingRoute = false,
  }) async {
    UsagePrediction mockPrediction() => UsagePrediction.fromJson({
      'status': 'not_enough_data',
      'total_wears': 5,
      'predicted_wears': 7,
      'message': 'Log more wears to unlock forecast.',
    });

    final endpoint = usagePredictionEndpoint?.trim();
    if (useMock || endpoint == null || endpoint.isEmpty) {
      if (!useMock && !fallbackOnMissingRoute) {
        throw const ApiException(
          statusCode: 501,
          message: 'Usage prediction endpoint is pending backend implementation.',
        );
      }
      return mockPrediction();
    }

    try {
      final data = await _request(
        'POST',
        endpoint,
        body: {
          if (clothingItemIds != null && clothingItemIds.isNotEmpty)
            'clothing_item_ids': clothingItemIds,
          'mode': mode,
        },
      );
      return UsagePrediction.fromJson(Map<String, dynamic>.from(data as Map));
    } on ApiException catch (e) {
      if (fallbackOnMissingRoute && e.statusCode == 404) {
        return mockPrediction();
      }
      rethrow;
    }
  }

  /// Calls [purchaseCheckEndpoint] (`POST /purchase-checks`) as multipart
  /// form-data with binary image upload in field `file`.
  Future<PurchaseCheckResult> checkPurchase({
    String? name,
    String? category,
    double? price,
    Uint8List? imageBytes,
    String? imageBase64,
    String? filename,
    String? brand,
    String? occasion,
    String? season,
    String? weatherCondition,
    double? temperatureC,
    bool fallbackOnMissingRoute = false,
  }) async {
    PurchaseCheckResult mockResult() => const PurchaseCheckResult(
      redundancyScore: 35,
      verdict: 'Consider Buying',
      compatibilityScore: 72,
      explanation:
          'Offline demo estimate while signed out. Sign in for live ResNet-50 compatibility analysis.',
      similarItems: ['White Shirt'],
      recommendation:
          'Compare this item with your existing wardrobe before purchasing.',
    );

    final endpoint = purchaseCheckEndpoint?.trim();
    if (useMock || endpoint == null || endpoint.isEmpty) {
      if (!useMock && !fallbackOnMissingRoute) {
        throw const ApiException(
          statusCode: 501,
          message: 'Purchase check endpoint is pending backend implementation.',
        );
      }
      return mockResult();
    }

    Uint8List? resolvedBytes =
        (imageBytes != null && imageBytes.isNotEmpty) ? imageBytes : null;
    if (resolvedBytes == null &&
        imageBase64 != null &&
        imageBase64.trim().isNotEmpty) {
      final rawBase64 = imageBase64.contains(',')
          ? imageBase64.split(',').last.trim()
          : imageBase64.trim();
      resolvedBytes = base64Decode(rawBase64);
    }

    final request = http.MultipartRequest('POST', _buildUri(endpoint));
    if (authToken != null && authToken!.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $authToken';
    }

    request.fields['item_name'] =
        (name != null && name.trim().isNotEmpty)
            ? name.trim()
            : 'Prospective Item';
    if (category != null && category.trim().isNotEmpty) {
      request.fields['category'] = category.trim();
    }
    if (brand != null && brand.trim().isNotEmpty) {
      request.fields['brand'] = brand.trim();
    }
    if (price != null) {
      request.fields['price'] = price.toStringAsFixed(2);
    }
    if (occasion != null && occasion.trim().isNotEmpty) {
      request.fields['occasion'] = occasion.trim();
    }
    if (season != null && season.trim().isNotEmpty) {
      request.fields['season'] = season.trim();
    }
    if (weatherCondition != null && weatherCondition.trim().isNotEmpty) {
      request.fields['weather_condition'] = weatherCondition.trim();
    }
    if (temperatureC != null) {
      request.fields['temperature_c'] = temperatureC.toString();
    }

    if (resolvedBytes != null && resolvedBytes.isNotEmpty) {
      final (mediaType, ext) = detectImageMimeAndExtension(resolvedBytes);
      final effectiveFilename =
          (filename != null && filename.trim().isNotEmpty)
              ? filename.trim()
              : 'purchase_candidate.$ext';
      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          resolvedBytes,
          filename: effectiveFilename,
          contentType: mediaType,
        ),
      );
    }

    late http.Response response;
    try {
      final streamedResponse =
          await _client.send(request).timeout(uploadTimeout);
      response = await http.Response.fromStream(streamedResponse)
          .timeout(uploadTimeout);
    } on TimeoutException {
      throw ApiException(
        statusCode: 408,
        message: 'Purchase check timed out after ${uploadTimeout.inSeconds}s.',
        isNetworkError: true,
        isTimeout: true,
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Network error reaching $baseUrl: ${e.message}',
        isNetworkError: true,
      );
    }

    if (response.statusCode == 401 && authToken != null) {
      onUnauthorized?.call();
    }

    if (response.statusCode == 404 && fallbackOnMissingRoute) {
      return mockResult();
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        statusCode: response.statusCode,
        message: _extractErrorMessage(response.statusCode, response.body),
        responseBody: response.body,
      );
    }

    final dynamic data = response.body.trim().isEmpty
        ? <String, dynamic>{}
        : jsonDecode(response.body);
    final parsed = PurchaseCheckResult.fromJson(
      Map<String, dynamic>.from(data as Map),
    );

    // Backend PurchaseCheckRead stores normalized 0.0-1.0 scores, while UI
    // renders 0-100%. Scale 0.0-1.0 scores up cleanly when needed.
    final normalizedRedundancy =
        parsed.redundancyScore > 0 && parsed.redundancyScore <= 1.0
            ? parsed.redundancyScore * 100
            : parsed.redundancyScore;
    final normalizedCompatibility =
        parsed.compatibilityScore > 0 && parsed.compatibilityScore <= 1.0
            ? parsed.compatibilityScore * 100
            : parsed.compatibilityScore;

    return PurchaseCheckResult(
      redundancyScore: normalizedRedundancy,
      verdict: parsed.verdict,
      compatibilityScore: normalizedCompatibility,
      explanation: parsed.explanation,
      similarItems: parsed.similarItems,
      recommendation: parsed.recommendation,
      detectedCategory: parsed.detectedCategory,
      detectedColor: parsed.detectedColor,
      matchingOutfitCount: parsed.matchingOutfitCount,
    );
  }

  // --------------------------------------------------
  // CLOSE HTTP CLIENT
  // --------------------------------------------------

  void dispose() {
    _client.close();
  }
}
