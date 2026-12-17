import 'clothing_item.dart';

/// Outfit recommendation record matching FastAPI's `RecommendationDetailRead`.
class OutfitRecommendation {
  final String id;
  final String? userId;
  final String? outfitId;
  final String recommendationType;
  final String title;
  final String? rationale;
  final Map<String, dynamic>? context;
  final String occasion;
  final String description;
  final List<String> clothingItemIds;
  final double? confidenceScore;
  final double compatibilityScore;
  final String status;
  final List<ClothingItem> items;
  final String? imageUrl;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const OutfitRecommendation({
    required this.id,
    this.userId,
    this.outfitId,
    this.recommendationType = 'outfit',
    required this.title,
    this.rationale,
    this.context,
    this.occasion = '',
    this.description = '',
    this.clothingItemIds = const [],
    this.confidenceScore,
    this.compatibilityScore = 0.0,
    this.status = 'pending',
    this.items = const [],
    this.imageUrl,
    this.createdAt,
    this.updatedAt,
  });

  List<String> get suggestedItemIds => clothingItemIds;

  String? get season => context?['season']?.toString();

  String? get weatherCondition => context?['weather_condition']?.toString();

  bool get isSaved => status == 'saved' || outfitId != null;

  bool get isDismissed => status == 'dismissed';

  bool get isAccepted => status == 'accepted';

  int get compatibilityPercent {
    final source =
        compatibilityScore > 0 ? compatibilityScore : (confidenceScore ?? 0.0);
    if (source <= 0) return 0;
    final scaled = source <= 1.0 ? source * 100.0 : source;
    return scaled.round().clamp(0, 100);
  }

  static double? _parseNullableDouble(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toDouble();
    return double.tryParse(raw.toString());
  }

  factory OutfitRecommendation.fromJson(Map<String, dynamic> json) {
    final rawContext = json['context'];
    final contextMap = rawContext is Map
        ? Map<String, dynamic>.from(rawContext)
        : null;

    final rawItems = json['items'];
    final parsedItems = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((entry) => ClothingItem.fromJson(Map<String, dynamic>.from(entry)))
            .toList()
        : const <ClothingItem>[];

    final rawIds = (json['suggested_item_ids'] ?? json['clothing_item_ids'])
        as List<dynamic>?;
    final parsedIds = rawIds != null
        ? rawIds.map((item) => item.toString()).toList()
        : parsedItems.map((item) => item.id).where((id) => id.isNotEmpty).toList();

    final parsedConfidence = _parseNullableDouble(json['confidence_score']);
    final parsedCompatibility = _parseNullableDouble(json['compatibility_score']);
    final rawScore = parsedCompatibility ?? parsedConfidence ?? 0.0;
    final scaledCompatibility =
        (rawScore > 0.0 && rawScore <= 1.0) ? rawScore * 100.0 : rawScore;

    final resolvedRationale = json['rationale']?.toString();
    final resolvedDescription =
        (json['description'] ?? resolvedRationale ?? '').toString();
    final resolvedOccasion =
        (json['occasion'] ?? contextMap?['occasion'] ?? '').toString();
    final firstItemImageUrl = parsedItems
        .map((item) => item.imageUrl)
        .firstWhere((url) => url.isNotEmpty, orElse: () => '');

    return OutfitRecommendation(
      id: (json['id'] ?? '').toString(),
      userId: json['user_id']?.toString(),
      outfitId: json['outfit_id']?.toString(),
      recommendationType:
          (json['recommendation_type'] ?? 'outfit').toString(),
      title: (json['title'] ?? json['name'] ?? 'Outfit').toString(),
      rationale: resolvedRationale,
      context: contextMap,
      occasion: resolvedOccasion,
      description: resolvedDescription,
      clothingItemIds: parsedIds,
      confidenceScore: parsedConfidence,
      compatibilityScore: scaledCompatibility,
      status: (json['status'] ?? 'pending').toString(),
      items: parsedItems,
      imageUrl: json['image_url']?.toString() ??
          (firstItemImageUrl.isNotEmpty ? firstItemImageUrl : null),
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      if (userId != null) 'user_id': userId,
      if (outfitId != null) 'outfit_id': outfitId,
      'recommendation_type': recommendationType,
      'title': title,
      if (rationale != null) 'rationale': rationale,
      if (context != null) 'context': context,
      'occasion': occasion,
      'description': description,
      'suggested_item_ids': clothingItemIds,
      'clothing_item_ids': clothingItemIds,
      if (confidenceScore != null) 'confidence_score': confidenceScore,
      'compatibility_score': compatibilityScore,
      'status': status,
      if (imageUrl != null) 'image_url': imageUrl,
      if (items.isNotEmpty) 'items': items.map((e) => e.toJson()).toList(),
      if (createdAt != null) 'created_at': createdAt!.toUtc().toIso8601String(),
      if (updatedAt != null) 'updated_at': updatedAt!.toUtc().toIso8601String(),
    };
  }
}

/// Paginated response matching FastAPI's `RecommendationListResponse`.
class RecommendationListResponse {
  final int total;
  final int skip;
  final int limit;
  final List<OutfitRecommendation> items;

  const RecommendationListResponse({
    required this.total,
    required this.skip,
    required this.limit,
    required this.items,
  });

  bool get hasMore => skip + items.length < total;

  factory RecommendationListResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] ?? json['recommendations']) as List<dynamic>?;
    final parsedItems = rawItems != null
        ? rawItems
            .whereType<Map>()
            .map(
              (entry) =>
                  OutfitRecommendation.fromJson(Map<String, dynamic>.from(entry)),
            )
            .toList()
        : const <OutfitRecommendation>[];

    final rawTotal = json['total'];
    final rawSkip = json['skip'];
    final rawLimit = json['limit'];

    return RecommendationListResponse(
      total: rawTotal is num
          ? rawTotal.toInt()
          : int.tryParse(rawTotal?.toString() ?? '') ?? parsedItems.length,
      skip: rawSkip is num
          ? rawSkip.toInt()
          : int.tryParse(rawSkip?.toString() ?? '') ?? 0,
      limit: rawLimit is num
          ? rawLimit.toInt()
          : int.tryParse(rawLimit?.toString() ?? '') ?? 20,
      items: parsedItems,
    );
  }
}

/// Response matching FastAPI's `RecommendationGenerationResponse` (`POST /recommendations/outfits`).
class RecommendationGenerationResponse {
  final String status;
  final String? detail;
  final int generatedCount;
  final List<OutfitRecommendation> recommendations;

  const RecommendationGenerationResponse({
    required this.status,
    this.detail,
    required this.generatedCount,
    required this.recommendations,
  });

  bool get isOk => status == 'ok';
  bool get isInsufficientData => status == 'insufficient_data';

  factory RecommendationGenerationResponse.fromJson(Map<String, dynamic> json) {
    final rawRecs = json['recommendations'] as List<dynamic>?;
    final parsedRecs = rawRecs != null
        ? rawRecs
            .whereType<Map>()
            .map(
              (entry) =>
                  OutfitRecommendation.fromJson(Map<String, dynamic>.from(entry)),
            )
            .toList()
        : const <OutfitRecommendation>[];

    final rawCount = json['generated_count'];

    return RecommendationGenerationResponse(
      status: (json['status'] ?? 'ok').toString(),
      detail: json['detail']?.toString(),
      generatedCount: rawCount is num
          ? rawCount.toInt()
          : int.tryParse(rawCount?.toString() ?? '') ?? parsedRecs.length,
      recommendations: parsedRecs,
    );
  }
}
