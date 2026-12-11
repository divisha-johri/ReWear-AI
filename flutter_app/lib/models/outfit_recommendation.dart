class OutfitRecommendation {
  final String id;
  final String title;
  final String occasion;
  final String description;
  final List<String> clothingItemIds;
  final double compatibilityScore;
  final String? imageUrl;

  const OutfitRecommendation({
    required this.id,
    required this.title,
    this.occasion = '',
    this.description = '',
    this.clothingItemIds = const [],
    this.compatibilityScore = 0.0,
    this.imageUrl,
  });

  factory OutfitRecommendation.fromJson(Map<String, dynamic> json) {
    return OutfitRecommendation(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? json['name'] ?? 'Outfit').toString(),
      occasion: (json['occasion'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      clothingItemIds:
          (json['clothing_item_ids'] as List<dynamic>?)
              ?.map((item) => item.toString())
              .toList() ??
          [],
      compatibilityScore:
          (json['compatibility_score'] as num?)?.toDouble() ?? 0.0,
      imageUrl: json['image_url']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'occasion': occasion,
      'description': description,
      'clothing_item_ids': clothingItemIds,
      'compatibility_score': compatibilityScore,
      'image_url': imageUrl,
    };
  }
}
