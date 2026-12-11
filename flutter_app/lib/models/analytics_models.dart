import 'clothing_item.dart';

int _parseInt(dynamic value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

double _parseDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0.0;
}

/// Summary of an item's wear statistics from `GET /analytics/overview`.
class ItemWearSummary {
  final String id;
  final String name;
  final String category;
  final String? color;
  final int wearCount;
  final DateTime? lastWornAt;

  const ItemWearSummary({
    required this.id,
    required this.name,
    required this.category,
    this.color,
    required this.wearCount,
    this.lastWornAt,
  });

  factory ItemWearSummary.fromJson(Map<String, dynamic> json) {
    return ItemWearSummary(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      category: (json['category'] ?? '').toString(),
      color: json['color']?.toString(),
      wearCount: _parseInt(json['wear_count']),
      lastWornAt: json['last_worn_at'] != null
          ? DateTime.tryParse(json['last_worn_at'].toString())
          : null,
    );
  }
}

/// High-level summary returned by `GET /analytics/overview`.
class AnalyticsOverview {
  final int totalWardrobeItems;
  final int totalOutfits;
  final int totalWearLogs;
  final ItemWearSummary? mostWornItem;
  final ItemWearSummary? leastWornItem;

  const AnalyticsOverview({
    required this.totalWardrobeItems,
    required this.totalOutfits,
    required this.totalWearLogs,
    this.mostWornItem,
    this.leastWornItem,
  });

  factory AnalyticsOverview.fromJson(Map<String, dynamic> json) {
    final most = json['most_worn_item'];
    final least = json['least_worn_item'];
    return AnalyticsOverview(
      totalWardrobeItems: _parseInt(json['total_wardrobe_items']),
      totalOutfits: _parseInt(json['total_outfits']),
      totalWearLogs: _parseInt(json['total_wear_logs']),
      mostWornItem: most is Map
          ? ItemWearSummary.fromJson(Map<String, dynamic>.from(most))
          : null,
      leastWornItem: least is Map
          ? ItemWearSummary.fromJson(Map<String, dynamic>.from(least))
          : null,
    );
  }
}

/// Count bucket returned by `GET /analytics/wardrobe-distribution`.
class DistributionBucket {
  final String label;
  final int count;

  const DistributionBucket({
    required this.label,
    required this.count,
  });

  factory DistributionBucket.fromJson(Map<String, dynamic> json) {
    return DistributionBucket(
      label: (json['label'] ?? 'Unknown').toString(),
      count: _parseInt(json['count']),
    );
  }
}

/// Breakdown returned by `GET /analytics/wardrobe-distribution`.
class WardrobeDistribution {
  final int totalItems;
  final List<DistributionBucket> byCategory;
  final List<DistributionBucket> byColor;
  final List<DistributionBucket> bySeason;

  const WardrobeDistribution({
    required this.totalItems,
    required this.byCategory,
    required this.byColor,
    required this.bySeason,
  });

  factory WardrobeDistribution.fromJson(Map<String, dynamic> json) {
    List<DistributionBucket> parseList(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((item) =>
              DistributionBucket.fromJson(Map<String, dynamic>.from(item)))
          .toList();
    }

    return WardrobeDistribution(
      totalItems: _parseInt(json['total_items']),
      byCategory: parseList(json['by_category']),
      byColor: parseList(json['by_color']),
      bySeason: parseList(json['by_season']),
    );
  }
}

/// Monthly wear bucket returned inside `GET /analytics/wear-frequency`.
class MonthlyWearCount {
  final int year;
  final int month;
  final String period;
  final int wearCount;

  const MonthlyWearCount({
    required this.year,
    required this.month,
    required this.period,
    required this.wearCount,
  });

  factory MonthlyWearCount.fromJson(Map<String, dynamic> json) {
    return MonthlyWearCount(
      year: _parseInt(json['year']),
      month: _parseInt(json['month']),
      period: (json['period'] ?? '').toString(),
      wearCount: _parseInt(json['wear_count']),
    );
  }
}

/// Monthly wear frequency response from `GET /analytics/wear-frequency`.
class WearFrequency {
  final int? year;
  final int totalWears;
  final List<MonthlyWearCount> months;

  const WearFrequency({
    this.year,
    required this.totalWears,
    required this.months,
  });

  factory WearFrequency.fromJson(Map<String, dynamic> json) {
    final rawMonths = json['months'] as List<dynamic>?;
    return WearFrequency(
      year: json['year'] != null ? _parseInt(json['year']) : null,
      totalWears: _parseInt(json['total_wears']),
      months: rawMonths != null
          ? rawMonths
              .whereType<Map>()
              .map((entry) =>
                  MonthlyWearCount.fromJson(Map<String, dynamic>.from(entry)))
              .toList()
          : const [],
    );
  }
}

/// Paginated unused/stale items from `GET /analytics/unused-items`.
class UnusedItemsReport {
  final int total;
  final int skip;
  final int limit;
  final int? days;
  final List<ClothingItem> items;

  const UnusedItemsReport({
    required this.total,
    required this.skip,
    required this.limit,
    this.days,
    required this.items,
  });

  factory UnusedItemsReport.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>?;
    return UnusedItemsReport(
      total: _parseInt(json['total']),
      skip: _parseInt(json['skip']),
      limit: _parseInt(json['limit']),
      days: json['days'] != null ? _parseInt(json['days']) : null,
      items: rawItems != null
          ? rawItems
              .whereType<Map>()
              .map((entry) =>
                  ClothingItem.fromJson(Map<String, dynamic>.from(entry)))
              .toList()
          : const [],
    );
  }
}

/// Single outfit usage entry from `GET /analytics/outfit-usage`.
class OutfitUsageItem {
  final String outfitId;
  final String name;
  final String? occasion;
  final String? season;
  final bool isFavorite;
  final int wearCount;
  final DateTime? lastWornAt;

  const OutfitUsageItem({
    required this.outfitId,
    required this.name,
    this.occasion,
    this.season,
    required this.isFavorite,
    required this.wearCount,
    this.lastWornAt,
  });

  factory OutfitUsageItem.fromJson(Map<String, dynamic> json) {
    return OutfitUsageItem(
      outfitId: (json['outfit_id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      occasion: json['occasion']?.toString(),
      season: json['season']?.toString(),
      isFavorite: json['is_favorite'] == true,
      wearCount: _parseInt(json['wear_count']),
      lastWornAt: json['last_worn_at'] != null
          ? DateTime.tryParse(json['last_worn_at'].toString())
          : null,
    );
  }
}

/// Outfit usage response from `GET /analytics/outfit-usage`.
class OutfitUsageReport {
  final int totalOutfits;
  final List<OutfitUsageItem> outfits;

  const OutfitUsageReport({
    required this.totalOutfits,
    required this.outfits,
  });

  factory OutfitUsageReport.fromJson(Map<String, dynamic> json) {
    final rawOutfits = json['outfits'] as List<dynamic>?;
    return OutfitUsageReport(
      totalOutfits: _parseInt(json['total_outfits']),
      outfits: rawOutfits != null
          ? rawOutfits
              .whereType<Map>()
              .map((entry) =>
                  OutfitUsageItem.fromJson(Map<String, dynamic>.from(entry)))
              .toList()
          : const [],
    );
  }
}

/// Wardrobe utilization response from `GET /analytics/wardrobe-utilization`.
class WardrobeUtilization {
  final int totalItems;
  final int wornItems;
  final int unwornItems;
  final double utilizationPercentage;

  const WardrobeUtilization({
    required this.totalItems,
    required this.wornItems,
    required this.unwornItems,
    required this.utilizationPercentage,
  });

  factory WardrobeUtilization.fromJson(Map<String, dynamic> json) {
    return WardrobeUtilization(
      totalItems: _parseInt(json['total_items']),
      wornItems: _parseInt(json['worn_items']),
      unwornItems: _parseInt(json['unworn_items']),
      utilizationPercentage: _parseDouble(json['utilization_percentage']),
    );
  }
}
