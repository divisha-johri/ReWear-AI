
class PurchaseCheckResult {
  final double redundancyScore;
  final String verdict;
  final double compatibilityScore;
  final String explanation;
  final List<String> similarItems;
  final String recommendation;

  const PurchaseCheckResult({
    required this.redundancyScore,
    required this.verdict,
    required this.compatibilityScore,
    this.explanation = '',
    this.similarItems = const [],
    this.recommendation = '',
  });

  factory PurchaseCheckResult.fromJson(
    Map<String, dynamic> json,
  ) {
    final rawRedundancy =
        json['redundancy_score'] ?? json['redundancyScore'];
    final rawCompatibility =
        json['compatibility_score'] ?? json['compatibilityScore'];
    final rawSimilar =
        (json['similar_items'] ??
                json['similarItems'] ??
                json['matching_item_ids'])
            as List<dynamic>?;

    return PurchaseCheckResult(
      redundancyScore: rawRedundancy is num
          ? rawRedundancy.toDouble()
          : double.tryParse(rawRedundancy?.toString() ?? '') ?? 0.0,
      verdict: (json['verdict'] ?? 'Unknown').toString(),
      compatibilityScore: rawCompatibility is num
          ? rawCompatibility.toDouble()
          : double.tryParse(rawCompatibility?.toString() ?? '') ?? 0.0,
      explanation:
          (json['explanation'] ?? json['analysis_summary'] ?? '').toString(),
      similarItems:
          rawSimilar?.map((item) => item.toString()).toList() ?? const [],
      recommendation: (json['recommendation'] ?? '').toString(),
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
    };
  }
}

