class ClothingItem {
  final String id;
  final String name;
  final String category;
  final String imageUrl;
  final List<String> dominantHexCodes;
  final int wearCount;
  final double purchasePrice;
  final bool isUncertain;

  const ClothingItem({
    required this.id,
    required this.name,
    required this.category,
    this.imageUrl = '',
    this.dominantHexCodes = const [],
    this.wearCount = 0,
    this.purchasePrice = 0,
    this.isUncertain = false,
  });

  // Calculate cost per wear in rupees.
  double get costPerWear {
    if (wearCount <= 0) return purchasePrice;
    return purchasePrice / wearCount;
  }

  // Convert JSON received from the backend into a ClothingItem.
  factory ClothingItem.fromJson(Map<String, dynamic> json) {
    return ClothingItem(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? json['item_name'] ?? 'Unknown').toString(),
      category: (json['category'] ?? 'uncertain').toString(),
      imageUrl: (json['image_url'] ?? json['imageUrl'] ?? '').toString(),

      dominantHexCodes:
          (json['dominant_hex_codes'] as List<dynamic>?)
              ?.map((color) => color.toString())
              .toList() ??
          [],

      wearCount: (json['wear_count'] as num?)?.toInt() ?? 0,

      purchasePrice: (json['purchase_price'] as num?)?.toDouble() ?? 0.0,

      isUncertain:
          json['is_uncertain'] == true || json['category'] == 'uncertain',
    );
  }

  // Convert ClothingItem into JSON for the backend.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'category': category,
      'image_url': imageUrl,
      'dominant_hex_codes': dominantHexCodes,
      'wear_count': wearCount,
      'purchase_price': purchasePrice,
      'is_uncertain': isUncertain,
    };
  }

  // Create an updated copy of an existing clothing item.
  ClothingItem copyWith({
    String? id,
    String? name,
    String? category,
    String? imageUrl,
    List<String>? dominantHexCodes,
    int? wearCount,
    double? purchasePrice,
    bool? isUncertain,
  }) {
    return ClothingItem(
      id: id ?? this.id,
      name: name ?? this.name,
      category: category ?? this.category,
      imageUrl: imageUrl ?? this.imageUrl,
      dominantHexCodes: dominantHexCodes ?? this.dominantHexCodes,
      wearCount: wearCount ?? this.wearCount,
      purchasePrice: purchasePrice ?? this.purchasePrice,
      isUncertain: isUncertain ?? this.isUncertain,
    );
  }
}
