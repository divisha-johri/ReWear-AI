import '../services/private_image_cache.dart';
import 'clothing_item.dart';

/// Purchase-check evaluation result compatible with FastAPI's
/// `PurchaseCheckDetailRead`, `PurchaseCheckAnalyzeResponse`, and offline fallbacks.
class PurchaseCheckResult {
  final String? id;
  final String? userId;
  final String? itemName;
  final String? category;
  final String? color;
  final String? brand;
  final double? price;
  final String? imageUrl;
  final double redundancyScore;
  final String verdict;
  final double compatibilityScore;
  final double? compatibilityScoreOrNull;
  final String explanation;
  final List<String> similarItems;
  final List<String> matchingItemIds;
  final List<ClothingItem> matchingItems;
  final String recommendation;
  final Map<String, dynamic>? classification;
  final Map<String, dynamic>? colors;
  final String? detectedCategory;
  final String? detectedColor;
  final List<Map<String, dynamic>> topMatchingOutfits;
  final int matchingOutfitCount;
  final List<Map<String, dynamic>> similarityMatches;
  final int comparedEmbeddingsCount;
  final int totalActiveWardrobeItems;
  final int missingEmbeddingsCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const PurchaseCheckResult({
    this.id,
    this.userId,
    this.itemName,
    this.category,
    this.color,
    this.brand,
    this.price,
    this.imageUrl,
    required this.redundancyScore,
    required this.verdict,
    required this.compatibilityScore,
    this.compatibilityScoreOrNull,
    this.explanation = '',
    this.similarItems = const [],
    this.matchingItemIds = const [],
    this.matchingItems = const [],
    this.recommendation = '',
    this.classification,
    this.colors,
    this.detectedCategory,
    this.detectedColor,
    this.topMatchingOutfits = const [],
    this.matchingOutfitCount = 0,
    this.similarityMatches = const [],
    this.comparedEmbeddingsCount = 0,
    this.totalActiveWardrobeItems = 0,
    this.missingEmbeddingsCount = 0,
    this.createdAt,
    this.updatedAt,
  });

  bool get hasCompatibilityScore => compatibilityScoreOrNull != null;

  String get formattedVerdict {
    switch (verdict.trim().toLowerCase()) {
      case 'redundant':
        return 'Redundant';
      case 'unique':
        return 'Unique Addition';
      case 'consider_buying':
        return 'Consider Buying';
      default:
        return verdict.trim().isEmpty ? 'Unknown' : verdict;
    }
  }

  /// Scales unit-interval (`0.0-1.0`) scores returned by FastAPI to `0-100%`
  /// for UI rendering while preserving explicit null compatibility scores.
  PurchaseCheckResult withNormalizedPercentages() {
    final normalizedRedundancy =
        redundancyScore > 0 && redundancyScore <= 1.0
            ? redundancyScore * 100
            : redundancyScore;
    final rawCompat = compatibilityScoreOrNull;
    final normalizedCompatOrNull = rawCompat == null
        ? null
        : (rawCompat > 0 && rawCompat <= 1.0 ? rawCompat * 100 : rawCompat);

    return PurchaseCheckResult(
      id: id,
      userId: userId,
      itemName: itemName,
      category: category,
      color: color,
      brand: brand,
      price: price,
      imageUrl: imageUrl,
      redundancyScore: normalizedRedundancy,
      verdict: verdict,
      compatibilityScore: normalizedCompatOrNull ?? 0.0,
      compatibilityScoreOrNull: normalizedCompatOrNull,
      explanation: explanation,
      similarItems: similarItems,
      matchingItemIds: matchingItemIds,
      matchingItems: matchingItems,
      recommendation: recommendation,
      classification: classification,
      colors: colors,
      detectedCategory: detectedCategory,
      detectedColor: detectedColor,
      topMatchingOutfits: topMatchingOutfits,
      matchingOutfitCount: matchingOutfitCount,
      similarityMatches: similarityMatches,
      comparedEmbeddingsCount: comparedEmbeddingsCount,
      totalActiveWardrobeItems: totalActiveWardrobeItems,
      missingEmbeddingsCount: missingEmbeddingsCount,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  static double? _parseNullableDouble(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toDouble();
    return double.tryParse(raw.toString());
  }

  static int _parseInt(dynamic raw, [int fallback = 0]) {
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? fallback;
  }

  factory PurchaseCheckResult.fromJson(
    Map<String, dynamic> json,
  ) {
    final parsedId = json['id']?.toString();
    final rawImageUrl = json['image_url']?.toString();
    final sanitizedImageUrl = (rawImageUrl != null && rawImageUrl.isNotEmpty)
        ? (parsedId != null && parsedId.isNotEmpty
            ? PrivateImageCache.sanitizePrivateReference(
                itemId: 'pc_$parsedId',
                reference: rawImageUrl,
              )
            : rawImageUrl)
        : null;

    final rawRedundancy =
        json['redundancy_score'] ?? json['redundancyScore'];
    final parsedRedundancy = _parseNullableDouble(rawRedundancy) ?? 0.0;

    final rawCompatibility =
        json['compatibility_score'] ?? json['compatibilityScore'];
    final parsedCompatOrNull = _parseNullableDouble(rawCompatibility);

    final rawMatchingItems = json['matching_items'] as List<dynamic>?;
    final parsedMatchingItems = rawMatchingItems != null
        ? rawMatchingItems
            .whereType<Map>()
            .map((e) => ClothingItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <ClothingItem>[];

    final rawMatchingIds = json['matching_item_ids'] as List<dynamic>?;
    final parsedMatchingIds = rawMatchingIds != null
        ? rawMatchingIds.map((e) => e.toString()).toList()
        : parsedMatchingItems.map((e) => e.id).where((e) => e.isNotEmpty).toList();

    final rawLegacySimilar =
        (json['similar_items'] ?? json['similarItems']) as List<dynamic>?;
    final resolvedSimilar = rawLegacySimilar != null
        ? rawLegacySimilar.map((e) => e.toString()).toList()
        : (parsedMatchingItems.isNotEmpty
            ? parsedMatchingItems
                .map((e) => '${e.name} (${e.category})')
                .toList()
            : parsedMatchingIds);

    final rawClassification = json['classification'];
    final classificationMap = rawClassification is Map
        ? Map<String, dynamic>.from(rawClassification)
        : null;
    final rawColors = json['colors'];
    final colorsMap =
        rawColors is Map ? Map<String, dynamic>.from(rawColors) : null;

    final detectedCategory =
        (json['category'] ?? classificationMap?['category'])?.toString();
    final detectedColor =
        (json['color'] ?? colorsMap?['primary_color'])?.toString();

    final verdict = (json['verdict'] ?? 'Unknown').toString();
    final matchingOutfitCount = _parseInt(json['matching_outfit_count']);

    final explicitRec = (json['recommendation'] ?? '').toString().trim();
    final synthesizedRec = explicitRec.isNotEmpty
        ? explicitRec
        : (parsedId != null
            ? (verdict.toLowerCase() == 'redundant'
                ? 'You already own ${resolvedSimilar.isEmpty ? 'similar item(s)' : '${resolvedSimilar.length} similar item(s)'}. Consider skipping this purchase to avoid duplicate wear.'
                : (matchingOutfitCount > 0
                    ? 'Unique addition! Pairs with $matchingOutfitCount outfit combination(s) in your wardrobe.'
                    : 'Unique wardrobe addition with low visual overlap against your saved items.'))
            : '');

    List<Map<String, dynamic>> parseMapList(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    return PurchaseCheckResult(
      id: parsedId,
      userId: json['user_id']?.toString(),
      itemName: json['item_name']?.toString(),
      category: json['category']?.toString(),
      color: json['color']?.toString(),
      brand: json['brand']?.toString(),
      price: _parseNullableDouble(json['price']),
      imageUrl: sanitizedImageUrl,
      redundancyScore: parsedRedundancy,
      verdict: verdict,
      compatibilityScore: parsedCompatOrNull ?? 0.0,
      compatibilityScoreOrNull: parsedCompatOrNull,
      explanation:
          (json['explanation'] ?? json['analysis_summary'] ?? '').toString(),
      similarItems: resolvedSimilar,
      matchingItemIds: parsedMatchingIds,
      matchingItems: parsedMatchingItems,
      recommendation: synthesizedRec,
      classification: classificationMap,
      colors: colorsMap,
      detectedCategory: detectedCategory,
      detectedColor: detectedColor,
      topMatchingOutfits: parseMapList(json['top_matching_outfits']),
      matchingOutfitCount: matchingOutfitCount,
      similarityMatches: parseMapList(json['similarity_matches']),
      comparedEmbeddingsCount: _parseInt(json['compared_embeddings_count']),
      totalActiveWardrobeItems: _parseInt(json['total_active_wardrobe_items']),
      missingEmbeddingsCount: _parseInt(json['missing_embeddings_count']),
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
      if (id != null) 'id': id,
      if (userId != null) 'user_id': userId,
      if (itemName != null) 'item_name': itemName,
      if (category != null) 'category': category,
      if (color != null) 'color': color,
      if (brand != null) 'brand': brand,
      if (price != null) 'price': price,
      if (imageUrl != null) 'image_url': imageUrl,
      'redundancy_score': redundancyScore,
      'verdict': verdict,
      'compatibility_score': compatibilityScoreOrNull ?? compatibilityScore,
      'explanation': explanation,
      'analysis_summary': explanation,
      'similar_items': similarItems,
      'matching_item_ids': matchingItemIds,
      'recommendation': recommendation,
      if (detectedCategory != null) 'category': detectedCategory,
      if (detectedColor != null) 'color': detectedColor,
      'matching_outfit_count': matchingOutfitCount,
    };
  }
}

/// Paginated response matching FastAPI's `PurchaseCheckListResponse` (`GET /purchase-checks`).
class PurchaseCheckListResponse {
  final int total;
  final int skip;
  final int limit;
  final List<PurchaseCheckResult> items;

  const PurchaseCheckListResponse({
    required this.total,
    required this.skip,
    required this.limit,
    required this.items,
  });

  bool get hasMore => skip + items.length < total;

  factory PurchaseCheckListResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>?;
    final parsedItems = rawItems != null
        ? rawItems
            .whereType<Map>()
            .map(
              (entry) => PurchaseCheckResult.fromJson(
                Map<String, dynamic>.from(entry),
              ).withNormalizedPercentages(),
            )
            .toList()
        : const <PurchaseCheckResult>[];

    final rawTotal = json['total'];
    final rawSkip = json['skip'];
    final rawLimit = json['limit'];

    return PurchaseCheckListResponse(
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
