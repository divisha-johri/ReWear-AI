
class PurchaseCheckResult {
  final double redundancyScore;
  final String verdict;
  final double compatibilityScore;
  final String explanation;
  final List<String> similarItems;
  final String recommendation;
  final String? detectedCategory;
  final String? detectedColor;
  final int matchingOutfitCount;

  const PurchaseCheckResult({
    required this.redundancyScore,
    required this.verdict,
    required this.compatibilityScore,
    this.explanation = '',
    this.similarItems = const [],
    this.recommendation = '',
    this.detectedCategory,
    this.detectedColor,
    this.matchingOutfitCount = 0,
  });

  factory PurchaseCheckResult.fromJson(
    Map<String, dynamic> json,
  ) {
    final rawRedundancy =
        json['redundancy_score'] ?? json['redundancyScore'];
    final rawCompatibility =
        json['compatibility_score'] ?? json['compatibilityScore'];

    final rawExplicitSimilar =
        (json['similar_items'] ?? json['similarItems']) as List<dynamic>?;
    final rawMatchingItems = json['matching_items'] as List<dynamic>?;
    final rawMatchingIds = json['matching_item_ids'] as List<dynamic>?;

    final List<String> resolvedSimilar;
    if (rawExplicitSimilar != null) {
      resolvedSimilar = rawExplicitSimilar.map((item) => item.toString()).toList();
    } else if (rawMatchingItems != null && rawMatchingItems.isNotEmpty) {
      resolvedSimilar = rawMatchingItems.whereType<Map>().map((item) {
        final name = (item['name'] ?? 'Wardrobe item').toString();
        final category = (item['category'] ?? '').toString();
        return category.isNotEmpty ? '$name ($category)' : name;
      }).toList();
    } else {
      resolvedSimilar =
          rawMatchingIds?.map((item) => item.toString()).toList() ?? const [];
    }

    final verdict = (json['verdict'] ?? 'Unknown').toString();
    final matchingOutfitCount =
        (json['matching_outfit_count'] as num?)?.toInt() ?? 0;

    final classification = json['classification'] is Map
        ? Map<String, dynamic>.from(json['classification'] as Map)
        : null;
    final colors = json['colors'] is Map
        ? Map<String, dynamic>.from(json['colors'] as Map)
        : null;
    final detectedCategory =
        (json['category'] ?? classification?['category'])?.toString();
    final detectedColor =
        (json['color'] ?? colors?['primary_color'])?.toString();

    final explicitRec = (json['recommendation'] ?? '').toString().trim();
    final synthesizedRec = explicitRec.isNotEmpty
        ? explicitRec
        : (verdict.toLowerCase() == 'redundant'
            ? 'You already own ${resolvedSimilar.isEmpty ? 'similar item(s)' : '${resolvedSimilar.length} similar item(s)'}. Consider skipping this purchase to avoid duplicate wear.'
            : (matchingOutfitCount > 0
                ? 'Unique addition! Pairs with $matchingOutfitCount outfit combination(s) in your wardrobe.'
                : 'Unique wardrobe addition with low visual overlap against your saved items.'));

    final rawRedundancyParsed = rawRedundancy is num
        ? rawRedundancy.toDouble()
        : double.tryParse(rawRedundancy?.toString() ?? '') ?? 0.0;
    final rawCompatibilityParsed = rawCompatibility is num
        ? rawCompatibility.toDouble()
        : double.tryParse(rawCompatibility?.toString() ?? '') ?? 0.0;

    final scaledRedundancy =
        rawRedundancyParsed > 0 && rawRedundancyParsed <= 1.0
            ? rawRedundancyParsed * 100.0
            : rawRedundancyParsed;
    final scaledCompatibility =
        rawCompatibilityParsed > 0 && rawCompatibilityParsed <= 1.0
            ? rawCompatibilityParsed * 100.0
            : rawCompatibilityParsed;

    return PurchaseCheckResult(
      redundancyScore: scaledRedundancy.clamp(0.0, 100.0),
      verdict: verdict,
      compatibilityScore: scaledCompatibility.clamp(0.0, 100.0),
      explanation:
          (json['explanation'] ?? json['analysis_summary'] ?? '').toString(),
      similarItems: resolvedSimilar,
      recommendation: synthesizedRec,
      detectedCategory: detectedCategory,
      detectedColor: detectedColor,
      matchingOutfitCount: matchingOutfitCount,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'redundancy_score': redundancyScore,
      'verdict': verdict,
      'compatibility_score': compatibilityScore,
      'explanation': explanation,
      'similar_items': similarItems,
      'recommendation': recommendation,
      if (detectedCategory != null) 'category': detectedCategory,
      if (detectedColor != null) 'color': detectedColor,
      'matching_outfit_count': matchingOutfitCount,
    };
  }
}

