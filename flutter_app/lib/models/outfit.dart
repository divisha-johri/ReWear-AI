import 'clothing_item.dart';

/// Clothing item assignment inside an outfit request or response.
class OutfitItemDetail {
  final String? id;
  final String? userId;
  final String? outfitId;
  final String clothingItemId;
  final String? role;
  final int sortOrder;
  final DateTime? createdAt;
  final ClothingItem? clothingItem;

  const OutfitItemDetail({
    this.id,
    this.userId,
    this.outfitId,
    required this.clothingItemId,
    this.role,
    this.sortOrder = 0,
    this.createdAt,
    this.clothingItem,
  });

  factory OutfitItemDetail.fromJson(Map<String, dynamic> json) {
    final rawSort = json['sort_order'];
    final rawClothing = json['clothing_item'];
    return OutfitItemDetail(
      id: json['id']?.toString(),
      userId: json['user_id']?.toString(),
      outfitId: json['outfit_id']?.toString(),
      clothingItemId: (json['clothing_item_id'] ?? '').toString(),
      role: json['role']?.toString(),
      sortOrder: rawSort is num
          ? rawSort.toInt()
          : int.tryParse(rawSort?.toString() ?? '') ?? 0,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      clothingItem: rawClothing is Map
          ? ClothingItem.fromJson(Map<String, dynamic>.from(rawClothing))
          : null,
    );
  }

  Map<String, dynamic> toAssignmentJson() {
    return {
      'clothing_item_id': clothingItemId,
      if (role != null) 'role': role,
      'sort_order': sortOrder,
    };
  }
}

/// Outfit detail record matching FastAPI's `OutfitDetailRead` schema.
class OutfitModel {
  final String id;
  final String userId;
  final String name;
  final String? description;
  final String? occasion;
  final String? season;
  final bool isFavorite;
  final List<OutfitItemDetail> items;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const OutfitModel({
    required this.id,
    this.userId = '',
    required this.name,
    this.description,
    this.occasion,
    this.season,
    this.isFavorite = false,
    this.items = const [],
    this.createdAt,
    this.updatedAt,
  });

  List<String> get clothingItemIds =>
      items.map((entry) => entry.clothingItemId).toList();

  factory OutfitModel.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] ?? json['outfit_items']) as List<dynamic>?;
    return OutfitModel(
      id: (json['id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      name: (json['name'] ?? json['title'] ?? 'Outfit').toString(),
      description: json['description']?.toString(),
      occasion: json['occasion']?.toString(),
      season: json['season']?.toString(),
      isFavorite: json['is_favorite'] == true || json['is_favourite'] == true,
      items: rawItems != null
          ? rawItems
              .whereType<Map>()
              .map((entry) => OutfitItemDetail.fromJson(
                    Map<String, dynamic>.from(entry),
                  ))
              .toList()
          : const [],
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }

  Map<String, dynamic> toCreateJson() {
    return {
      'name': name,
      if (description != null && description!.isNotEmpty)
        'description': description,
      if (occasion != null && occasion!.isNotEmpty) 'occasion': occasion,
      if (season != null && season!.isNotEmpty) 'season': season,
      'is_favorite': isFavorite,
      'items': items.map((entry) => entry.toAssignmentJson()).toList(),
    };
  }
}
