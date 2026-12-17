import '../core/wardrobe_constants.dart';
import '../services/private_image_cache.dart';

/// Wardrobe item model compatible with both FastAPI (`ClothingItemRead`)
/// and local `SharedPreferences` storage.
class ClothingItem {
  final String id;
  final String? userId;
  final String name;
  final String category;
  final String? subcategory;
  final String? color;
  final String? brand;
  final String? size;
  final String? season;
  final String? material;
  final String imageUrl;
  final String imageBase64;
  final List<String> dominantHexCodes;
  final int wearCount;
  final double purchasePrice;
  final DateTime? purchaseDate;
  final DateTime? lastWornAt;
  final bool isArchived;
  final bool isUncertain;
  final Map<String, dynamic>? attributes;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const ClothingItem({
    required this.id,
    this.userId,
    required this.name,
    required this.category,
    this.subcategory,
    this.color,
    this.brand,
    this.size,
    this.season,
    this.material,
    this.imageUrl = '',
    this.imageBase64 = '',
    this.dominantHexCodes = const [],
    this.wearCount = 0,
    this.purchasePrice = 0,
    this.purchaseDate,
    this.lastWornAt,
    this.isArchived = false,
    this.isUncertain = false,
    this.attributes,
    this.createdAt,
    this.updatedAt,
  });

  double get costPerWear {
    if (wearCount <= 0) return purchasePrice;
    return purchasePrice / wearCount;
  }

  List<String> get colorPaletteNames {
    final raw = attributes?['color_palette_names'];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    if (color != null && color!.trim().isNotEmpty) {
      return [color!.trim()];
    }
    return const [];
  }

  List<String> get occasions {
    final raw = attributes?['occasions'];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const [];
  }

  // Convert JSON received from the backend or local storage into a ClothingItem.
  factory ClothingItem.fromJson(Map<String, dynamic> json) {
    final rawAttributes = json['attributes'];
    final attributesMap = rawAttributes is Map
        ? Map<String, dynamic>.from(rawAttributes)
        : null;

    final visionAnalysis = attributesMap?['vision_analysis'] is Map
        ? Map<String, dynamic>.from(attributesMap!['vision_analysis'] as Map)
        : null;
    final rawHexList =
        (json['dominant_hex_codes'] ??
                json['dominantHexCodes'] ??
                attributesMap?['dominant_hex_codes'] ??
                visionAnalysis?['dominant_hex_codes'])
            as List<dynamic>?;
    final singleHex = json['dominantHexCode']?.toString();
    final dominantHexCodes = rawHexList != null
        ? rawHexList.map((color) => color.toString()).toList()
        : (singleHex != null && singleHex.isNotEmpty
            ? <String>[singleHex]
            : <String>[]);

    final rawWearCount = json['wear_count'] ?? json['wearCount'];
    final wearCount = rawWearCount is num
        ? rawWearCount.toInt()
        : int.tryParse(rawWearCount?.toString() ?? '') ?? 0;

    final rawPrice =
        json['purchase_price'] ?? json['purchasePrice'] ?? json['price'];
    final purchasePrice = rawPrice is num
        ? rawPrice.toDouble()
        : double.tryParse(rawPrice?.toString() ?? '') ?? 0.0;

    final isUncertainFlag =
        json['is_uncertain'] ??
        json['isUncertain'] ??
        attributesMap?['is_uncertain'];

    return ClothingItem(
      id: (json['id'] ?? '').toString(),
      userId: json['user_id']?.toString(),
      name: (json['name'] ?? json['item_name'] ?? 'Unknown').toString(),
      category: (json['category'] ?? 'uncertain').toString(),
      subcategory: json['subcategory']?.toString(),
      color: json['color']?.toString(),
      brand: json['brand']?.toString(),
      size: json['size']?.toString(),
      season: json['season']?.toString(),
      material: json['material']?.toString(),
      imageUrl: (json['image_url'] ?? json['imageUrl'] ?? '').toString(),
      imageBase64: (json['image_base64'] ?? json['imageBase64'] ?? '').toString(),
      dominantHexCodes: dominantHexCodes,
      wearCount: wearCount,
      purchasePrice: purchasePrice,
      purchaseDate: json['purchase_date'] != null
          ? DateTime.tryParse(json['purchase_date'].toString())
          : null,
      lastWornAt: json['last_worn_at'] != null
          ? DateTime.tryParse(json['last_worn_at'].toString())
          : null,
      isArchived: json['is_archived'] == true || json['isArchived'] == true,
      isUncertain:
          isUncertainFlag == true ||
          (json['category']?.toString() ?? '') == 'uncertain',
      attributes: attributesMap,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }

  /// Payload for `POST /wardrobe/items` (`ClothingItemCreateRequest`).
  Map<String, dynamic> toCreateJson() {
    final mergedAttributes = <String, dynamic>{
      ...?attributes,
      if (dominantHexCodes.isNotEmpty) 'dominant_hex_codes': dominantHexCodes,
      if (isUncertain) 'is_uncertain': true,
    };
    final roundedPrice = double.parse(purchasePrice.toStringAsFixed(2));
    final normalizedCategory = normalizeToMvpCategory(category);
    final sanitizedImageUrl = imageUrl.trim().startsWith('local://')
        ? ''
        : imageUrl.trim();

    return {
      'name': name,
      'category': normalizedCategory,
      if (subcategory != null && subcategory!.isNotEmpty)
        'subcategory': subcategory,
      if (color != null && color!.isNotEmpty) 'color': color,
      if (brand != null && brand!.isNotEmpty) 'brand': brand,
      if (size != null && size!.isNotEmpty) 'size': size,
      if (season != null && season!.isNotEmpty) 'season': season,
      if (material != null && material!.isNotEmpty) 'material': material,
      if (sanitizedImageUrl.startsWith('http://') ||
          sanitizedImageUrl.startsWith('https://'))
        'image_url': sanitizedImageUrl,
      'purchase_price': roundedPrice,
      if (purchaseDate != null)
        'purchase_date': purchaseDate!.toIso8601String().split('T').first,
      'wear_count': wearCount,
      if (lastWornAt != null)
        'last_worn_at': lastWornAt!.toUtc().toIso8601String(),
      'is_archived': isArchived,
      if (mergedAttributes.isNotEmpty) 'attributes': mergedAttributes,
    };
  }

  /// Payload for `PATCH /wardrobe/items/{id}` (`ClothingItemUpdateRequest`).
  /// Excludes `local://` private storage URIs so backend URL validation never
  /// rejects legitimate detail/category edits.
  Map<String, dynamic> toUpdateJson() {
    final mergedAttributes = <String, dynamic>{
      ...?attributes,
      if (dominantHexCodes.isNotEmpty) 'dominant_hex_codes': dominantHexCodes,
      'is_uncertain': isUncertain,
    };
    final roundedPrice = double.parse(purchasePrice.toStringAsFixed(2));
    final normalizedCategory = normalizeToMvpCategory(category);
    final sanitizedImageUrl = imageUrl.trim().startsWith('local://')
        ? ''
        : imageUrl.trim();

    return {
      'name': name,
      'category': normalizedCategory,
      if (subcategory != null && subcategory!.isNotEmpty)
        'subcategory': subcategory,
      if (color != null && color!.isNotEmpty) 'color': color,
      if (brand != null && brand!.isNotEmpty) 'brand': brand,
      if (size != null && size!.isNotEmpty) 'size': size,
      if (season != null && season!.isNotEmpty) 'season': season,
      if (material != null && material!.isNotEmpty) 'material': material,
      if (sanitizedImageUrl.startsWith('http://') ||
          sanitizedImageUrl.startsWith('https://'))
        'image_url': sanitizedImageUrl,
      'purchase_price': roundedPrice,
      'is_archived': isArchived,
      if (mergedAttributes.isNotEmpty) 'attributes': mergedAttributes,
    };
  }

  // Convert ClothingItem into JSON for the backend or serialization.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      ...toCreateJson(),
      'dominant_hex_codes': dominantHexCodes,
      'is_uncertain': isUncertain,
    };
  }

  /// Converts to the local `SharedPreferences` map shape used by UI widgets.
  Map<String, dynamic> toLocalMap() {
    final safeImageUrl = PrivateImageCache.sanitizePrivateReference(
      itemId: id,
      reference: imageUrl,
    );
    return {
      'id': id,
      'name': name,
      'category': category,
      if (subcategory != null) 'subcategory': subcategory,
      if (color != null) 'color': color,
      if (brand != null) 'brand': brand,
      if (size != null) 'size': size,
      if (season != null) 'season': season,
      if (material != null) 'material': material,
      'price': purchasePrice,
      'purchase_price': purchasePrice,
      'wearCount': wearCount,
      'wear_count': wearCount,
      'imageUrl': safeImageUrl,
      'image_url': safeImageUrl,
      'imageBase64': imageBase64,
      'dominantHexCode':
          dominantHexCodes.isNotEmpty ? dominantHexCodes.first : '#E9DFCF',
      'dominant_hex_codes': dominantHexCodes,
      'isUncertain': isUncertain,
      'is_archived': isArchived,
      if (attributes != null) 'attributes': attributes,
    };
  }

  // Create an updated copy of an existing clothing item.
  ClothingItem copyWith({
    String? id,
    String? userId,
    String? name,
    String? category,
    String? subcategory,
    String? color,
    String? brand,
    String? size,
    String? season,
    String? material,
    String? imageUrl,
    String? imageBase64,
    List<String>? dominantHexCodes,
    int? wearCount,
    double? purchasePrice,
    DateTime? purchaseDate,
    DateTime? lastWornAt,
    bool? isArchived,
    bool? isUncertain,
    Map<String, dynamic>? attributes,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ClothingItem(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      category: category ?? this.category,
      subcategory: subcategory ?? this.subcategory,
      color: color ?? this.color,
      brand: brand ?? this.brand,
      size: size ?? this.size,
      season: season ?? this.season,
      material: material ?? this.material,
      imageUrl: imageUrl ?? this.imageUrl,
      imageBase64: imageBase64 ?? this.imageBase64,
      dominantHexCodes: dominantHexCodes ?? this.dominantHexCodes,
      wearCount: wearCount ?? this.wearCount,
      purchasePrice: purchasePrice ?? this.purchasePrice,
      purchaseDate: purchaseDate ?? this.purchaseDate,
      lastWornAt: lastWornAt ?? this.lastWornAt,
      isArchived: isArchived ?? this.isArchived,
      isUncertain: isUncertain ?? this.isUncertain,
      attributes: attributes ?? this.attributes,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
