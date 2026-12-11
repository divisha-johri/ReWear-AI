/// Wear log entry matching FastAPI's `WearLogRead` and `WearLogCreateRequest`.
class WearLogEntry {
  final String id;
  final String userId;
  final String? clothingItemId;
  final String? outfitId;
  final DateTime wornAt;
  final String? occasion;
  final String? weatherCondition;
  final double? temperatureC;
  final String? notes;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const WearLogEntry({
    required this.id,
    this.userId = '',
    this.clothingItemId,
    this.outfitId,
    required this.wornAt,
    this.occasion,
    this.weatherCondition,
    this.temperatureC,
    this.notes,
    this.createdAt,
    this.updatedAt,
  });

  factory WearLogEntry.fromJson(Map<String, dynamic> json) {
    final rawTemp = json['temperature_c'];
    return WearLogEntry(
      id: (json['id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      clothingItemId: json['clothing_item_id']?.toString(),
      outfitId: json['outfit_id']?.toString(),
      wornAt: DateTime.tryParse((json['worn_at'] ?? '').toString()) ??
          DateTime.now(),
      occasion: json['occasion']?.toString(),
      weatherCondition: json['weather_condition']?.toString(),
      temperatureC: rawTemp is num
          ? rawTemp.toDouble()
          : double.tryParse(rawTemp?.toString() ?? ''),
      notes: json['notes']?.toString(),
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
      if (clothingItemId != null) 'clothing_item_id': clothingItemId,
      if (outfitId != null) 'outfit_id': outfitId,
      'worn_at': wornAt.toUtc().toIso8601String(),
      if (occasion != null && occasion!.isNotEmpty) 'occasion': occasion,
      if (weatherCondition != null && weatherCondition!.isNotEmpty)
        'weather_condition': weatherCondition,
      if (temperatureC != null) 'temperature_c': temperatureC,
      if (notes != null && notes!.isNotEmpty) 'notes': notes,
    };
  }
}
