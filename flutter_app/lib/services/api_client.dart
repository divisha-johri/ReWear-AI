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
import '../models/wardrobe_vision_models.dart';
import '../models/wear_log.dart';
import 'private_image_cache.dart';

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

  bool get isUnauthorized => statusCode == 401 || statusCode == 403;
  bool get isNotFound => statusCode == 404;
  bool get isValidationError => statusCode == 422;
  bool get isRateLimited => statusCode == 429;
  bool get isServiceUnavailable => statusCode == 503;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// REST API client aligned with confirmed ReWear AI FastAPI backend routes.
class ApiClient {
  final String baseUrl;
  final http.Client _client;
  final Duration requestTimeout;
  final Duration uploadTimeout;

  /// Optional endpoint path overrides. `/recommendations` and
  /// `/usage-predictions` default to the live FastAPI routes;
  /// `purchaseCheckEndpoint` remains `null` unless configured for `/purchase-checks`.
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
    final normalized =
        (token != null && token.trim().isNotEmpty) ? token.trim() : null;
    if (normalized != authToken) {
      PrivateImageCache.instance.clear();
    }
    authToken = normalized;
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
          final messages = detail
              .whereType<Map>()
              .map((entry) => entry['msg']?.toString())
              .whereType<String>()
              .where((msg) => msg.trim().isNotEmpty)
              .toList();
          if (messages.isNotEmpty) return messages.join('; ');
        }
        return detail.toString();
      }
      if (decoded is Map && decoded['error'] != null) {
        return decoded['error'].toString();
      }
    } catch (_) {
      // Fall back to raw response text.
    }
    return body;
  }

  Map<String, dynamic> _requireMap(dynamic data, {String context = 'server response'}) {
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    throw ApiException(
      statusCode: 500,
      message: 'Unexpected $context format from server.',
    );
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
              .delete(
                uri,
                headers: _headers,
                body: body != null ? jsonEncode(body) : null,
              )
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

    if (response.statusCode == 401 && authToken != null) {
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

  /// Partially updates the authenticated user's profile via `PATCH /auth/me`.
  Future<UserProfile> updateCurrentUser(UserProfileUpdateRequest payload) async {
    final jsonPayload = payload.toJson();
    if (useMock) {
      return UserProfile(
        id: 'mock_user_1',
        email: (jsonPayload['email'] ?? 'member@rewear.ai').toString(),
        fullName: jsonPayload.containsKey('full_name')
            ? jsonPayload['full_name']?.toString()
            : 'Fashion Lover',
        climateZone: jsonPayload['climate_zone']?.toString(),
        stylePreferences: jsonPayload['style_preferences'] is Map
            ? Map<String, dynamic>.from(jsonPayload['style_preferences'] as Map)
            : null,
      );
    }

    final data = await _request(
      'PATCH',
      '/auth/me',
      body: jsonPayload,
    );
    return UserProfile.fromJson(
      _requireMap(data, context: 'user profile update'),
    );
  }

  /// Convenience profile updater supporting direct field arguments including `gender_preference`.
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
      'style_preferences': ?stylePreferences,
    };

    final data = await _request('PATCH', '/auth/me', body: body);
    return UserProfile.fromJson(
      _requireMap(data, context: 'user profile update'),
    );
  }

  /// Changes the authenticated user's password via `POST /auth/change-password`.
  Future<PasswordChangeResponse> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (useMock) {
      if (newPassword == currentPassword) {
        throw const ApiException(
          statusCode: 400,
          message: 'New password must be different from the current password',
        );
      }
      return const PasswordChangeResponse(
        message: 'Password updated successfully',
      );
    }

    final data = await _request(
      'POST',
      '/auth/change-password',
      body: ChangePasswordRequest(
        currentPassword: currentPassword,
        newPassword: newPassword,
      ).toJson(),
    );
    return PasswordChangeResponse.fromJson(
      _requireMap(data, context: 'password change'),
    );
  }

  /// Permanently deletes the authenticated user's account via `DELETE /auth/me`.
  Future<void> deleteCurrentUser({
    required String password,
    bool confirm = true,
  }) async {
    if (useMock) {
      setAuthToken(null);
      PrivateImageCache.instance.clear();
      return;
    }

    await _request(
      'DELETE',
      '/auth/me',
      body: AccountDeleteRequest(
        password: password,
        confirm: confirm,
      ).toJson(),
    );
    setAuthToken(null);
    PrivateImageCache.instance.clear();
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

    if (updates.containsKey('image_url')) {
      PrivateImageCache.instance.evictItem(itemId);
    }

    return ClothingItem.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<bool> deleteClothing(String clothingId) async {
    if (useMock) {
      return true;
    }

    await _request('DELETE', '/wardrobe/items/$clothingId');
    PrivateImageCache.instance.evictItem(clothingId);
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
      PrivateImageCache.instance.evictItem(itemId);
      return ClothingItem.fromJson(decoded);
    }

    if (response.statusCode == 401 && authToken != null) {
      onUnauthorized?.call();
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

  /// Retrieves private binary image bytes from an authenticated endpoint.
  Future<Uint8List> _getPrivateImageBytes(String endpoint) async {
    final uri = _buildUri(endpoint);
    final headers = <String, String>{
      'Accept': 'image/jpeg,image/png,image/webp,image/*',
      if (authToken != null && authToken!.isNotEmpty)
        'Authorization': 'Bearer $authToken',
    };

    late http.Response response;
    try {
      response = await _client.get(uri, headers: headers).timeout(requestTimeout);
    } on TimeoutException {
      throw ApiException(
        statusCode: 408,
        message: 'Image request timed out after ${requestTimeout.inSeconds}s.',
        isNetworkError: true,
        isTimeout: true,
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Network error fetching image: ${e.message}',
        isNetworkError: true,
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final contentType = (response.headers['content-type'] ?? '').toLowerCase();
      if (contentType.contains('application/json') ||
          contentType.contains('text/html')) {
        throw const ApiException(
          statusCode: 500,
          message: 'Server returned non-image content for image.',
        );
      }
      if (response.bodyBytes.isEmpty) {
        throw const ApiException(
          statusCode: 404,
          message: 'Stored image is empty.',
        );
      }
      return response.bodyBytes;
    }

    if (response.statusCode == 401 && authToken != null) {
      onUnauthorized?.call();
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

    if (response.statusCode == 401 && authToken != null) {
      onUnauthorized?.call();
    }

    throw ApiException(
      statusCode: response.statusCode,
      message: _extractErrorMessage(response.statusCode, response.body),
      responseBody: response.body,
    );
  }

  /// Retrieves private image bytes via `GET /wardrobe/items/{item_id}/image`
  /// using the authenticated user's bearer token.
  Future<Uint8List> getWardrobeItemImage(String itemId) async {
    if (useMock) {
      throw const ApiException(
        statusCode: 404,
        message: 'No private remote image available in mock mode.',
      );
    }

    final trimmedId = itemId.trim();
    if (trimmedId.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Clothing item id is required.',
      );
    }

    return _getPrivateImageBytes('/wardrobe/items/$trimmedId/image');
  }

  /// Safe nullable convenience wrapper around `getWardrobeItemImage`.
  Future<Uint8List?> fetchClothingImageBytes(String itemId) async {
    final trimmedId = itemId.trim();
    if (useMock || trimmedId.isEmpty) {
      return null;
    }
    try {
      return await _getPrivateImageBytes('/wardrobe/items/$trimmedId/image');
    } catch (_) {
      return null;
    }
  }

  /// Checks whether a visual embedding exists for an owned clothing item
  /// via `GET /wardrobe/items/{item_id}/embedding`.
  Future<ClothingItemEmbeddingStatus> getWardrobeItemEmbeddingStatus(
    String itemId,
  ) async {
    if (useMock) {
      return ClothingItemEmbeddingStatus(
        itemId: itemId,
        exists: false,
        modelVersion: 'resnet50-imagenet-v1',
      );
    }

    final trimmedId = itemId.trim();
    if (trimmedId.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Clothing item id is required.',
      );
    }

    final data = await _request(
      'GET',
      '/wardrobe/items/$trimmedId/embedding',
    );
    return ClothingItemEmbeddingStatus.fromJson(
      _requireMap(data, context: 'embedding status'),
    );
  }

  /// Analyzes a clothing item's privately stored image via
  /// `POST /wardrobe/items/{item_id}/analyze`.
  Future<WardrobeImageAnalysisResult> analyzeWardrobeItem(
    String itemId, {
    WardrobeImageAnalyzeRequest options = const WardrobeImageAnalyzeRequest(),
  }) async {
    if (useMock) {
      return WardrobeImageAnalysisResult(
        itemId: itemId,
        category: 'Tops',
        predictedCategory: 't-shirt',
        confidence: 0.88,
        isUncertain: false,
        backbone: options.backbone ?? 'resnet50',
        hasTrainedHead: false,
        topPredictions: const [
          VisionTopPrediction(category: 't-shirt', confidence: 0.88),
        ],
        color: 'white',
        colorPaletteNames: const ['white', 'beige'],
        dominantHexCodes: const ['#FFFFFF', '#E9DFCF'],
        applied: options.applySuggestions,
        embeddingPersisted: false,
      );
    }

    final trimmedId = itemId.trim();
    if (trimmedId.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Clothing item id is required.',
      );
    }

    final data = await _request(
      'POST',
      '/wardrobe/items/$trimmedId/analyze',
      body: options.toJson(),
    );
    return WardrobeImageAnalysisResult.fromJson(
      _requireMap(data, context: 'wardrobe image analysis'),
    );
  }

  /// Raw-map variant for `POST /wardrobe/items/{id}/analyze` used after upload.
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
  // --------------------------------------------------
  // 6. RECOMMENDATIONS (`/recommendations`) & USAGE PREDICTIONS (`/usage-predictions`)
  // --------------------------------------------------

  String get _resolvedRecommendationsBase {
    final custom = recommendationsEndpoint?.trim();
    if (custom == null || custom.isEmpty) return '/recommendations';
    final normalized = custom.startsWith('/') ? custom : '/$custom';
    final stripped = normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    if (stripped.endsWith('/outfits')) {
      return stripped.substring(0, stripped.length - '/outfits'.length);
    }
    return stripped;
  }

  String get _resolvedUsagePredictionsBase {
    final custom = usagePredictionEndpoint?.trim();
    if (custom == null || custom.isEmpty) return '/usage-predictions';
    final normalized = custom.startsWith('/') ? custom : '/$custom';
    return normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  /// Generates and persists top-K outfit recommendations via `POST /recommendations/outfits`.
  Future<RecommendationGenerationResponse> generateOutfitRecommendations({
    String? occasion = 'casual',
    String? season,
    String? weatherCondition,
    double? temperatureC,
    String? genderPreference,
    int topK = 3,
  }) async {
    final clampedTopK = topK.clamp(1, 10);
    if (useMock) {
      return RecommendationGenerationResponse(
        status: 'ok',
        generatedCount: 1,
        recommendations: [
          OutfitRecommendation(
            id: 'mock_rec_1',
            title: '${(occasion ?? 'Casual').trim().isEmpty ? 'Casual' : occasion!.trim()} Outfit #1',
            occasion: occasion ?? 'casual',
            rationale: 'Simulated recommendation using mock wardrobe items.',
            description: 'Simulated recommendation using mock wardrobe items.',
            clothingItemIds: const ['mock_1', 'mock_2'],
            confidenceScore: 0.86,
            compatibilityScore: 86.0,
            status: 'pending',
          ),
        ],
      );
    }

    final data = await _request(
      'POST',
      '$_resolvedRecommendationsBase/outfits',
      body: {
        if (occasion != null && occasion.trim().isNotEmpty)
          'occasion': occasion.trim(),
        if (season != null && season.trim().isNotEmpty) 'season': season.trim(),
        if (weatherCondition != null && weatherCondition.trim().isNotEmpty)
          'weather_condition': weatherCondition.trim(),
        if (genderPreference != null && genderPreference.trim().isNotEmpty)
          'gender_preference': genderPreference.trim().toLowerCase(),
        'temperature_c': ?temperatureC,
        'top_k': clampedTopK,
      },
    );

    return RecommendationGenerationResponse.fromJson(
      _requireMap(data, context: 'recommendation generation'),
    );
  }

  /// Returns a paginated list of persisted recommendations via `GET /recommendations`.
  Future<RecommendationListResponse> getRecommendationsPage({
    String? status,
    String? recommendationType,
    String? genderPreference,
    String? occasion,
    String? weather,
    int skip = 0,
    int limit = 20,
  }) async {
    final safeSkip = skip < 0 ? 0 : skip;
    final safeLimit = limit.clamp(1, 100);

    if (useMock) {
      return RecommendationListResponse(
        total: 0,
        skip: safeSkip,
        limit: safeLimit,
        items: const [],
      );
    }

    final query = <String, String>{
      'skip': safeSkip.toString(),
      'limit': safeLimit.toString(),
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
      if (recommendationType != null && recommendationType.trim().isNotEmpty)
        'recommendation_type': recommendationType.trim(),
      if (genderPreference != null && genderPreference.trim().isNotEmpty)
        'gender_preference': genderPreference.trim(),
      if (occasion != null && occasion.trim().isNotEmpty && occasion != 'All')
        'occasion': occasion.trim(),
      if (weather != null &&
          weather.trim().isNotEmpty &&
          weather != 'Any weather')
        'weather': weather.trim(),
    };

    final data = await _request(
      'GET',
      _resolvedRecommendationsBase,
      queryParameters: query,
    );

    if (data is List) {
      final parsed = data
          .whereType<Map>()
          .map(
            (item) =>
                OutfitRecommendation.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList();
      return RecommendationListResponse(
        total: parsed.length,
        skip: safeSkip,
        limit: safeLimit,
        items: parsed,
      );
    }

    return RecommendationListResponse.fromJson(
      _requireMap(data, context: 'recommendation list'),
    );
  }

  /// Lists or generates recommendations depending on configured endpoint.
  Future<List<OutfitRecommendation>> getRecommendations({
    String? status,
    String? recommendationType,
    String? genderPreference,
    String? occasion,
    String? season,
    String? weather,
    String? weatherCondition,
    double? temperatureC,
    int topK = 5,
    bool? fallbackOnMissingRoute,
    int skip = 0,
    int limit = 20,
  }) async {
    final customEndpoint = recommendationsEndpoint?.trim();
    final effectiveFallback =
        fallbackOnMissingRoute ?? (customEndpoint == null || customEndpoint.isEmpty);

    if (useMock) return const [];

    if ((customEndpoint == null || customEndpoint.isEmpty) && effectiveFallback) {
      return const [];
    }

    final effectiveWeather = weatherCondition ?? weather;
    try {
      if (customEndpoint != null &&
          customEndpoint.endsWith('/outfits')) {
        final generated = await generateOutfitRecommendations(
          occasion: occasion,
          season: season,
          weatherCondition: effectiveWeather,
          temperatureC: temperatureC,
          genderPreference: genderPreference,
          topK: topK,
        );
        return generated.recommendations;
      }

      final page = await getRecommendationsPage(
        status: status,
        recommendationType: recommendationType,
        genderPreference: genderPreference,
        occasion: occasion,
        weather: effectiveWeather,
        skip: skip,
        limit: limit,
      );
      return page.items;
    } on ApiException catch (e) {
      if (effectiveFallback &&
          (e.statusCode == 404 || e.statusCode == 501)) {
        return const [];
      }
      rethrow;
    }
  }

  /// Retrieves a single recommendation via `GET /recommendations/{recommendation_id}`.
  Future<OutfitRecommendation> getRecommendation(String recommendationId) async {
    if (useMock) {
      return OutfitRecommendation(
        id: recommendationId,
        title: 'Mock Outfit Recommendation',
      );
    }

    final data = await _request(
      'GET',
      '$_resolvedRecommendationsBase/$recommendationId',
    );
    return OutfitRecommendation.fromJson(
      _requireMap(data, context: 'recommendation'),
    );
  }

  /// Accepts or dismisses a recommendation via `PATCH /recommendations/{recommendation_id}`.
  Future<OutfitRecommendation> updateRecommendationStatus(
    String recommendationId,
    String status,
  ) async {
    if (useMock) {
      return OutfitRecommendation(
        id: recommendationId,
        title: 'Mock Outfit Recommendation',
        status: status,
      );
    }

    final data = await _request(
      'PATCH',
      '$_resolvedRecommendationsBase/$recommendationId',
      body: {'status': status},
    );
    return OutfitRecommendation.fromJson(
      _requireMap(data, context: 'recommendation update'),
    );
  }

  /// Materializes a recommendation into a persisted outfit via
  /// `POST /recommendations/{recommendation_id}/save-outfit`.
  Future<OutfitModel> saveRecommendationAsOutfit(
    String recommendationId, {
    String? name,
    String? description,
    String? occasion,
    String? season,
    bool isFavorite = false,
  }) async {
    if (useMock) {
      return OutfitModel(
        id: 'mock_outfit_${DateTime.now().millisecondsSinceEpoch}',
        name: name ?? 'Recommended Outfit',
        description: description,
        occasion: occasion,
        season: season,
        isFavorite: isFavorite,
      );
    }

    final data = await _request(
      'POST',
      '$_resolvedRecommendationsBase/$recommendationId/save-outfit',
      body: {
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        if (description != null && description.trim().isNotEmpty)
          'description': description.trim(),
        if (occasion != null && occasion.trim().isNotEmpty)
          'occasion': occasion.trim(),
        if (season != null && season.trim().isNotEmpty) 'season': season.trim(),
        'is_favorite': isFavorite,
      },
    );
    return OutfitModel.fromJson(
      _requireMap(data, context: 'saved outfit'),
    );
  }

  /// Deletes a persisted recommendation via `DELETE /recommendations/{recommendation_id}`.
  Future<bool> deleteRecommendation(String recommendationId) async {
    if (useMock) return true;
    await _request('DELETE', '$_resolvedRecommendationsBase/$recommendationId');
    return true;
  }

  /// Generates and persists 30-day usage predictions via `POST /usage-predictions`.
  Future<UsagePredictionGenerationResponse> generateUsagePredictions({
    List<String>? clothingItemIds,
    String mode = 'ml',
    DateTime? cutoffTime,
  }) async {
    final normalizedMode = mode == 'baseline' ? 'baseline' : 'ml';
    if (useMock) {
      return UsagePredictionGenerationResponse(
        status: 'not_enough_data',
        detail: 'Log more wears to unlock forecast.',
        mode: normalizedMode,
        modelSource: 'mock',
        userTotalLogs: 5,
        forecastedCount: 0,
        notEnoughDataCount: 0,
      );
    }

    final data = await _request(
      'POST',
      _resolvedUsagePredictionsBase,
      body: {
        if (clothingItemIds != null && clothingItemIds.isNotEmpty)
          'clothing_item_ids': clothingItemIds,
        'mode': normalizedMode,
        if (cutoffTime != null)
          'cutoff_time': cutoffTime.toUtc().toIso8601String(),
      },
    );

    return UsagePredictionGenerationResponse.fromJson(
      _requireMap(data, context: 'usage prediction generation'),
    );
  }

  /// Lists persisted usage predictions via `GET /usage-predictions`.
  Future<UsagePredictionListResponse> getUsagePredictions({
    String? clothingItemId,
    String? utilizationTier,
    String? mode,
    double? minConfidence,
    bool latestOnly = false,
    int skip = 0,
    int limit = 20,
  }) async {
    final safeSkip = skip < 0 ? 0 : skip;
    final safeLimit = limit.clamp(1, 100);

    if (useMock) {
      return UsagePredictionListResponse(
        total: 1,
        skip: safeSkip,
        limit: safeLimit,
        items: [
          UsagePrediction.fromJson({
            'status': 'not_enough_data',
            'current_cost_per_wear': 160,
            'predicted_cost_per_wear_30_days': 120,
            'total_wears': 5,
            'predicted_wears': 7,
            'message': 'Log more wears to unlock forecast.',
          }),
        ],
      );
    }

    final query = <String, String>{
      'skip': safeSkip.toString(),
      'limit': safeLimit.toString(),
      'latest_only': latestOnly.toString(),
      if (clothingItemId != null && clothingItemId.trim().isNotEmpty)
        'clothing_item_id': clothingItemId.trim(),
      if (utilizationTier != null && utilizationTier.trim().isNotEmpty)
        'utilization_tier': utilizationTier.trim(),
      if (mode != null && mode.trim().isNotEmpty) 'mode': mode.trim(),
      if (minConfidence != null)
        'min_confidence': minConfidence.clamp(0.0, 1.0).toString(),
    };

    final data = await _request(
      'GET',
      _resolvedUsagePredictionsBase,
      queryParameters: query,
    );

    if (data is List) {
      final parsed = data
          .whereType<Map>()
          .map(
            (item) => UsagePrediction.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList();
      return UsagePredictionListResponse(
        total: parsed.length,
        skip: safeSkip,
        limit: safeLimit,
        items: parsed,
      );
    }

    return UsagePredictionListResponse.fromJson(
      _requireMap(data, context: 'usage prediction list'),
    );
  }

  /// Retrieves a single usage prediction via `GET /usage-predictions/{prediction_id}`.
  Future<UsagePrediction> getUsagePredictionById(String predictionId) async {
    if (useMock) {
      return UsagePrediction.fromJson({
        'id': predictionId,
        'status': 'not_enough_data',
        'current_cost_per_wear': 160,
        'predicted_cost_per_wear_30_days': 120,
        'total_wears': 5,
        'predicted_wears': 7,
        'message': 'Log more wears to unlock forecast.',
      });
    }

    final data = await _request(
      'GET',
      '$_resolvedUsagePredictionsBase/$predictionId',
    );
    return UsagePrediction.fromJson(
      _requireMap(data, context: 'usage prediction'),
    );
  }

  /// Deletes a persisted usage prediction via `DELETE /usage-predictions/{prediction_id}`.
  Future<bool> deleteUsagePrediction(String predictionId) async {
    if (useMock) return true;
    await _request('DELETE', '$_resolvedUsagePredictionsBase/$predictionId');
    return true;
  }

  /// Fetches the latest usage forecast summary and itemized predictions from
  /// `GET /usage-predictions` in a single request.
  Future<(UsagePrediction, List<UsagePrediction>)> getUsagePredictionWithItems({
    bool latestOnly = true,
    bool generateIfEmpty = false,
    String mode = 'ml',
  }) async {
    if (useMock) {
      final mock = UsagePrediction.fromJson({
        'status': 'not_enough_data',
        'current_cost_per_wear': 160,
        'predicted_cost_per_wear_30_days': 120,
        'total_wears': 5,
        'predicted_wears': 7,
        'message': 'Log more wears to unlock forecast.',
      });
      return (mock, <UsagePrediction>[mock]);
    }

    final data = await _request(
      'GET',
      _resolvedUsagePredictionsBase,
      queryParameters: {
        'latest_only': latestOnly.toString(),
        'skip': '0',
        'limit': '100',
      },
    );

    final map = _requireMap(data, context: 'usage prediction');

    // Support paginated `UsagePredictionListResponse` (`GET /usage-predictions`).
    if (map['items'] is List) {
      final listResp = UsagePredictionListResponse.fromJson(map);
      if (listResp.items.isEmpty && generateIfEmpty) {
        final generated = await generateUsagePredictions(mode: mode);
        return (generated.toSummaryPrediction(), generated.predictions);
      }
      return (listResp.toSummaryPrediction(), listResp.items);
    }

    // Support `UsagePredictionGenerationResponse` shape if returned.
    if (map['predictions'] is List) {
      final genResp = UsagePredictionGenerationResponse.fromJson(map);
      return (genResp.toSummaryPrediction(), genResp.predictions);
    }

    // Fallback for single-item `UsagePredictionDetailRead` or flat summary JSON.
    final single = UsagePrediction.fromJson(map);
    return (single, const <UsagePrediction>[]);
  }

  /// Fetches 30-day usage predictions. When [usagePredictionEndpoint] is
  /// configured (or [clothingItemIds] is supplied) and [generateIfEmpty] is
  /// omitted, calls `POST $_resolvedUsagePredictionsBase` directly; otherwise
  /// fetches latest persisted records via [getUsagePredictionWithItems].
  Future<UsagePrediction> getUsagePrediction({
    bool latestOnly = true,
    bool? generateIfEmpty,
    List<String>? clothingItemIds,
    String mode = 'ml',
    bool fallbackOnMissingRoute = false,
  }) async {
    UsagePrediction mockPrediction() => UsagePrediction.fromJson({
      'status': 'not_enough_data',
      'current_cost_per_wear': 160,
      'predicted_cost_per_wear_30_days': 120,
      'total_wears': 5,
      'predicted_wears': 7,
      'message': 'Log more wears to unlock forecast.',
    });

    if (useMock) return mockPrediction();

    final hasCustomEndpoint =
        usagePredictionEndpoint != null &&
        usagePredictionEndpoint!.trim().isNotEmpty;
    if ((hasCustomEndpoint && generateIfEmpty == null) ||
        (clothingItemIds != null && clothingItemIds.isNotEmpty)) {
      try {
        final data = await _request(
          'POST',
          _resolvedUsagePredictionsBase,
          body: {
            if (clothingItemIds != null && clothingItemIds.isNotEmpty)
              'clothing_item_ids': clothingItemIds,
            'mode': mode,
          },
        );
        return UsagePrediction.fromJson(
          _requireMap(data, context: 'usage prediction'),
        );
      } on ApiException catch (e) {
        if (fallbackOnMissingRoute && e.statusCode == 404) {
          return mockPrediction();
        }
        rethrow;
      }
    }

    final (summary, _) = await getUsagePredictionWithItems(
      latestOnly: latestOnly,
      generateIfEmpty: generateIfEmpty ?? false,
      mode: mode,
    );
    return summary;
  }

  // --------------------------------------------------
  // 7. PURCHASE CHECKS (`/purchase-checks`)
  // --------------------------------------------------

  String get _resolvedPurchaseChecksBase {
    final custom = purchaseCheckEndpoint?.trim();
    if (custom == null || custom.isEmpty) return '/purchase-checks';
    final normalized = custom.startsWith('/') ? custom : '/$custom';
    return normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  Future<PurchaseCheckResult> _sendMultipartPurchaseCheck({
    Uint8List? imageBytes,
    String? filename,
    String? itemName,
    String? category,
    String? brand,
    double? price,
    String? occasion,
    String? season,
    String? weatherCondition,
    double? temperatureC,
    double? similarityThreshold,
    int? colorClusters,
    String? backbone,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      _buildUri(_resolvedPurchaseChecksBase),
    );
    if (authToken != null && authToken!.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $authToken';
    }

    final cleanName = itemName?.trim();
    request.fields['item_name'] =
        (cleanName != null && cleanName.isNotEmpty)
            ? cleanName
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
    if (similarityThreshold != null) {
      request.fields['similarity_threshold'] = similarityThreshold.toString();
    }
    if (colorClusters != null) {
      request.fields['color_clusters'] = colorClusters.toString();
    }
    if (backbone != null && backbone.trim().isNotEmpty) {
      request.fields['backbone'] = backbone.trim();
    }

    if (imageBytes != null && imageBytes.isNotEmpty) {
      final (mediaType, ext) = detectImageMimeAndExtension(imageBytes);
      final effectiveFilename =
          (filename != null && filename.trim().isNotEmpty)
              ? filename.trim()
              : 'candidate.$ext';
      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          imageBytes,
          filename: effectiveFilename,
          contentType: mediaType,
        ),
      );
    }

    late http.Response response;
    try {
      final streamed = await _client.send(request).timeout(uploadTimeout);
      response = await http.Response.fromStream(streamed).timeout(uploadTimeout);
    } on TimeoutException {
      throw ApiException(
        statusCode: 408,
        message: 'Purchase analysis timed out after ${uploadTimeout.inSeconds}s.',
        isNetworkError: true,
        isTimeout: true,
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        statusCode: 0,
        message: 'Network error analyzing purchase: ${e.message}',
        isNetworkError: true,
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      final decoded = jsonDecode(response.body);
      return PurchaseCheckResult.fromJson(
        _requireMap(decoded, context: 'purchase check analysis'),
      ).withNormalizedPercentages();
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

  /// Analyzes a prospective garment image via multipart `POST /purchase-checks`.
  Future<PurchaseCheckResult> analyzePurchase({
    required Uint8List imageBytes,
    String? filename,
    String? itemName,
    String? category,
    String? brand,
    double? price,
    String? occasion,
    String? season,
    String? weatherCondition,
    double? temperatureC,
    double? similarityThreshold,
    int? colorClusters,
    String? backbone,
  }) async {
    if (useMock) {
      return PurchaseCheckResult(
        id: 'mock_pc_${DateTime.now().millisecondsSinceEpoch}',
        itemName: itemName ?? 'Prospective Item',
        category: category ?? 'Tops',
        price: price,
        redundancyScore: 35,
        verdict: 'Consider Buying',
        compatibilityScore: 85,
        compatibilityScoreOrNull: 85,
        explanation:
            'This is a mock result. Connect the AI purchase-check API for real analysis.',
        similarItems: const ['White Shirt'],
        recommendation:
            'Compare this item with your existing wardrobe before purchasing.',
      );
    }

    if (imageBytes.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Uploaded image file is empty.',
      );
    }

    return _sendMultipartPurchaseCheck(
      imageBytes: imageBytes,
      filename: filename,
      itemName: itemName,
      category: category,
      brand: brand,
      price: price,
      occasion: occasion,
      season: season,
      weatherCondition: weatherCondition,
      temperatureC: temperatureC,
      similarityThreshold: similarityThreshold,
      colorClusters: colorClusters,
      backbone: backbone,
    );
  }

  /// Submits a prospective purchase check using multipart `POST /purchase-checks`
  /// directly (used by PurchaseCheckPage even when `purchaseCheckEndpoint` is unset).
  Future<PurchaseCheckResult> submitPurchaseCheck({
    String? name,
    String? category,
    String? brand,
    double? price,
    String? occasion,
    String? season,
    String? weatherCondition,
    double? temperatureC,
    Uint8List? imageBytes,
    String? imageBase64,
    String? filename,
  }) async {
    if (useMock) {
      return const PurchaseCheckResult(
        redundancyScore: 35,
        verdict: 'Consider Buying',
        compatibilityScore: 85,
        compatibilityScoreOrNull: 85,
        explanation:
            'This is a mock result. Connect the AI purchase-check API for real analysis.',
        similarItems: ['White Shirt'],
        recommendation:
            'Compare this item with your existing wardrobe before purchasing.',
      );
    }

    Uint8List? resolvedBytes = imageBytes;
    if ((resolvedBytes == null || resolvedBytes.isEmpty) &&
        imageBase64 != null &&
        imageBase64.trim().isNotEmpty) {
      final raw = imageBase64.contains(',')
          ? imageBase64.split(',').last
          : imageBase64.trim();
      try {
        resolvedBytes = base64Decode(raw);
      } on FormatException {
        throw const ApiException(
          statusCode: 400,
          message: 'Invalid garment image encoding.',
        );
      }
    }

    return _sendMultipartPurchaseCheck(
      imageBytes: resolvedBytes,
      filename: filename,
      itemName: name,
      category: category,
      brand: brand,
      price: price,
      occasion: occasion,
      season: season,
      weatherCondition: weatherCondition,
      temperatureC: temperatureC,
    );
  }

  /// Calls [purchaseCheckEndpoint] (`POST /purchase-checks`) as multipart
  /// form-data with binary image upload in field `file`.
  Future<PurchaseCheckResult> checkPurchase({
    String? name,
    String? category,
    String? brand,
    double? price,
    String? occasion,
    String? season,
    String? weatherCondition,
    double? temperatureC,
    Uint8List? imageBytes,
    String? imageBase64,
    String? filename,
    bool fallbackOnMissingRoute = false,
  }) async {
    PurchaseCheckResult mockResult() => const PurchaseCheckResult(
      redundancyScore: 35,
      verdict: 'Consider Buying',
      compatibilityScore: 85,
      compatibilityScoreOrNull: 85,
      explanation:
          'This is a mock result. Connect the AI purchase-check API for real analysis.',
      similarItems: ['White Shirt'],
      recommendation:
          'Compare this item with your existing wardrobe before purchasing.',
    );

    final endpoint = purchaseCheckEndpoint?.trim();
    if (useMock) {
      return mockResult();
    }
    if (endpoint == null || endpoint.isEmpty) {
      if (fallbackOnMissingRoute) {
        return mockResult();
      }
      throw const ApiException(
        statusCode: 501,
        message: 'Purchase check endpoint is pending backend implementation.',
      );
    }

    try {
      return await submitPurchaseCheck(
        name: name,
        category: category,
        brand: brand,
        price: price,
        occasion: occasion,
        season: season,
        weatherCondition: weatherCondition,
        temperatureC: temperatureC,
        imageBytes: imageBytes,
        imageBase64: imageBase64,
        filename: filename,
      );
    } on ApiException catch (e) {
      if (e.statusCode == 404 && fallbackOnMissingRoute) {
        return mockResult();
      }
      rethrow;
    }
  }

  /// Lists persisted purchase checks via `GET /purchase-checks`.
  Future<PurchaseCheckListResponse> getPurchaseChecks({
    String? verdict,
    int skip = 0,
    int limit = 20,
  }) async {
    final safeSkip = skip < 0 ? 0 : skip;
    final safeLimit = limit.clamp(1, 100);

    if (useMock) {
      return PurchaseCheckListResponse(
        total: 0,
        skip: safeSkip,
        limit: safeLimit,
        items: const [],
      );
    }

    final query = <String, String>{
      'skip': safeSkip.toString(),
      'limit': safeLimit.toString(),
      if (verdict != null && verdict.trim().isNotEmpty) 'verdict': verdict.trim(),
    };

    final data = await _request(
      'GET',
      _resolvedPurchaseChecksBase,
      queryParameters: query,
    );

    return PurchaseCheckListResponse.fromJson(
      _requireMap(data, context: 'purchase check list'),
    );
  }

  /// Retrieves a single persisted purchase check via `GET /purchase-checks/{check_id}`.
  Future<PurchaseCheckResult> getPurchaseCheck(String checkId) async {
    if (useMock) {
      return PurchaseCheckResult(
        id: checkId,
        itemName: 'Mock Item',
        redundancyScore: 35,
        verdict: 'unique',
        compatibilityScore: 85,
        compatibilityScoreOrNull: 85,
      );
    }

    final data = await _request(
      'GET',
      '$_resolvedPurchaseChecksBase/$checkId',
    );
    return PurchaseCheckResult.fromJson(
      _requireMap(data, context: 'purchase check detail'),
    ).withNormalizedPercentages();
  }

  /// Retrieves private candidate image bytes via `GET /purchase-checks/{check_id}/image`.
  Future<Uint8List> getPurchaseCheckImage(String checkId) async {
    if (useMock) {
      throw const ApiException(
        statusCode: 404,
        message: 'No private remote image available in mock mode.',
      );
    }

    final trimmedId = checkId.trim();
    if (trimmedId.isEmpty) {
      throw const ApiException(
        statusCode: 400,
        message: 'Purchase check id is required.',
      );
    }

    return _getPrivateImageBytes('$_resolvedPurchaseChecksBase/$trimmedId/image');
  }

  /// Deletes a persisted purchase check via `DELETE /purchase-checks/{check_id}`.
  Future<bool> deletePurchaseCheck(String checkId) async {
    if (useMock) return true;
    await _request('DELETE', '$_resolvedPurchaseChecksBase/$checkId');
    PrivateImageCache.instance.evictItem('pc:$checkId');
    return true;
  }

  // --------------------------------------------------
  // CLOSE HTTP CLIENT
  // --------------------------------------------------

  void dispose() {
    _client.close();
  }
}
