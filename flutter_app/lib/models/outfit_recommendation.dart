import 'clothing_item.dart';

class OutfitRecommendation {
  final String id;
  final String title;
  final String occasion;
  final String description;
  final List<String> clothingItemIds;
  final double compatibilityScore;
  final String? imageUrl;
  final String status;
  final List<ClothingItem> items;

  const OutfitRecommendation({
    required this.id,
    required this.title,
    this.occasion = '',
    this.description = '',
    this.clothingItemIds = const [],
    this.compatibilityScore = 0.0,
    this.imageUrl,
    this.status = 'pending',
    this.items = const [],
  });

  factory OutfitRecommendation.fromJson(Map<String, dynamic> json) {
    final contextMap = json['context'] is Map
        ? Map<String, dynamic>.from(json['context'] as Map)
        : null;

    final rawItems = json['items'] as List<dynamic>?;
    final parsedItems = rawItems
            ?.whereType<Map>()
            .map((e) => ClothingItem.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const <ClothingItem>[];

    final rawItemIds =
        (json['clothing_item_ids'] ?? json['suggested_item_ids']) as List<dynamic>?;
    final itemIds = rawItemIds != null
        ? rawItemIds.map((item) => item.toString()).toList()
        : parsedItems.map((item) => item.id).where((id) => id.isNotEmpty).toList();

    final rawScore = json['compatibility_score'] ?? json['confidence_score'];
    final score = rawScore is num
        ? rawScore.toDouble()
        : double.tryParse(rawScore?.toString() ?? '') ?? 0.0;

    return OutfitRecommendation(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? json['name'] ?? 'Outfit').toString(),
      occasion: (json['occasion'] ?? contextMap?['occasion'] ?? '').toString(),
      description: (json['description'] ?? json['rationale'] ?? '').toString(),
      clothingItemIds: itemIds,
      compatibilityScore: score,
      imageUrl: json['image_url']?.toString(),
      status: (json['status'] ?? 'pending').toString(),
      items: parsedItems,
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
      'status': status,
      if (items.isNotEmpty) 'items': items.map((e) => e.toJson()).toList(),
    };
  }
}
