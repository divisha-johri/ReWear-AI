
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
    return PurchaseCheckResult(
      redundancyScore:
          (json['redundancy_score'] as num?)?.toDouble() ?? 0.0,
      verdict: (json['verdict'] ?? 'Unknown').toString(),
      compatibilityScore:
          (json['compatibility_score'] as num?)?.toDouble() ?? 0.0,
      explanation: (json['explanation'] ?? '').toString(),
      similarItems:
          (json['similar_items'] as List<dynamic>?)
                  ?.map((item) => item.toString())
                  .toList() ??
              [],
      recommendation:
          (json['recommendation'] ?? '').toString(),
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

