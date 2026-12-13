class ItemUsageForecast {
  final String clothingItemId;
  final String itemName;
  final String? category;
  final double? predictedWears;
  final double? predictedCostPerWear;
  final String? utilizationTier;
  final double? confidenceScore;
  final String status;
  final String message;
  final int currentWearCount;
  final double purchasePrice;

  const ItemUsageForecast({
    required this.clothingItemId,
    required this.itemName,
    this.category,
    this.predictedWears,
    this.predictedCostPerWear,
    this.utilizationTier,
    this.confidenceScore,
    this.status = 'ok',
    this.message = '',
    this.currentWearCount = 0,
    this.purchasePrice = 0.0,
  });

  bool get isForecasted =>
      status != 'not_enough_data' && predictedWears != null;
}

class UsagePrediction {
  final String status;
  final double currentCostPerWear;
  final double predictedCostPerWear30Days;
  final int totalWears;
  final int predictedWears;
  final String message;
  final List<ItemUsageForecast> itemForecasts;
  final int insufficientDataCount;

  const UsagePrediction({
    required this.status,
    this.currentCostPerWear = 0.0,
    this.predictedCostPerWear30Days = 0.0,
    this.totalWears = 0,
    this.predictedWears = 0,
    this.message = '',
    this.itemForecasts = const [],
    this.insufficientDataCount = 0,
  });

  bool get hasEnoughData => status != 'not_enough_data';

  String get displayMessage {
    if (status == 'not_enough_data') {
      return message.isNotEmpty
          ? message
          : 'Log more wears to unlock forecast';
    }

    return message.isNotEmpty
        ? message
        : 'Your 30-day usage forecast is ready.';
  }

  static double? _parseNullableDouble(dynamic raw) {
    if (raw == null || raw is bool) return null;
    if (raw is num) return raw.toDouble();
    return double.tryParse(raw.toString());
  }

  static int _parseInt(dynamic raw) {
    if (raw == null || raw is bool) return 0;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString()) ?? 0;
  }

  factory UsagePrediction.fromJson(Map<String, dynamic> json) {
    final rawList = (json['predictions'] ?? json['items']) as List<dynamic>?;
    final rawInsufficient = json['insufficient_data_items'] as List<dynamic>?;

    if (rawList != null || rawInsufficient != null) {
      final allForecasts = <ItemUsageForecast>[];

      for (final entry in rawList ?? const <dynamic>[]) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final clothingItem = map['clothing_item'] is Map
            ? Map<String, dynamic>.from(map['clothing_item'] as Map)
            : null;
        final factors = map['factors'] is Map
            ? Map<String, dynamic>.from(map['factors'] as Map)
            : null;

        final predictedWears = _parseNullableDouble(
          map['predicted_wears'] ?? map['predicted_30d_wears'],
        );
        final predictedCpw = _parseNullableDouble(
          map['predicted_cost_per_wear'] ?? map['cpw_inr'],
        );
        final entryStatus = (map['status'] ?? '').toString().trim();
        final resolvedStatus =
            (entryStatus == 'not_enough_data' || predictedWears == null)
                ? 'not_enough_data'
                : 'ok';

        final rawItemWears =
            clothingItem?['wear_count'] ?? factors?['observed_logs'];
        final rawItemPrice = clothingItem?['purchase_price'];

        allForecasts.add(
          ItemUsageForecast(
            clothingItemId: (map['clothing_item_id'] ?? '').toString(),
            itemName: (clothingItem?['name'] ??
                    map['name'] ??
                    'Wardrobe Item')
                .toString(),
            category: clothingItem?['category']?.toString(),
            predictedWears: predictedWears,
            predictedCostPerWear: predictedCpw,
            utilizationTier: map['utilization_tier']?.toString(),
            confidenceScore: _parseNullableDouble(map['confidence_score']),
            status: resolvedStatus,
            message: (factors?['message'] ?? map['message'] ?? '').toString(),
            currentWearCount: _parseInt(rawItemWears),
            purchasePrice: _parseNullableDouble(rawItemPrice) ?? 0.0,
          ),
        );
      }

      for (final entry in rawInsufficient ?? const <dynamic>[]) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        allForecasts.add(
          ItemUsageForecast(
            clothingItemId: (map['clothing_item_id'] ?? '').toString(),
            itemName: (map['name'] ?? 'Wardrobe Item').toString(),
            category: map['category']?.toString(),
            predictedWears: null,
            predictedCostPerWear: null,
            status: 'not_enough_data',
            message: (map['message'] ?? 'Log more wears to unlock forecast')
                .toString(),
            currentWearCount: _parseInt(map['observed_logs']),
          ),
        );
      }

      final forecasted =
          allForecasts.where((f) => f.isForecasted).toList(growable: false);
      final insufficientCount =
          (json['not_enough_data_count'] as num?)?.toInt() ??
              allForecasts.where((f) => !f.isForecasted).length;

      final userTotalLogs = _parseInt(json['user_total_logs']);
      final summedWearCount = allForecasts.fold<int>(
        0,
        (sum, item) => sum + item.currentWearCount,
      );
      final totalWears = userTotalLogs > 0 ? userTotalLogs : summedWearCount;

      final forecastedPurchaseValue = forecasted.fold<double>(
        0.0,
        (sum, item) => sum + item.purchasePrice,
      );
      final forecastedCurrentWears = forecasted.fold<int>(
        0,
        (sum, item) => sum + item.currentWearCount,
      );
      final currentCpw = (forecastedPurchaseValue > 0 && forecastedCurrentWears > 0)
          ? forecastedPurchaseValue / forecastedCurrentWears
          : 0.0;

      final topStatus = (json['status'] ?? '').toString().trim();
      final isInsufficient = forecasted.isEmpty ||
          topStatus == 'insufficient_data' ||
          topStatus == 'not_enough_data';

      if (isInsufficient) {
        final detailMsg =
            (json['detail'] ?? json['message'] ?? '').toString().trim();
        return UsagePrediction(
          status: 'not_enough_data',
          currentCostPerWear: currentCpw,
          predictedCostPerWear30Days: 0.0,
          totalWears: totalWears,
          predictedWears: 0,
          message: detailMsg.isNotEmpty
              ? detailMsg
              : 'Log more wears to unlock forecast',
          itemForecasts: allForecasts,
          insufficientDataCount: insufficientCount,
        );
      }

      final totalPredictedWears = forecasted.fold<double>(
        0.0,
        (sum, item) => sum + (item.predictedWears ?? 0.0),
      );
      final cpwValues = forecasted
          .map((item) => item.predictedCostPerWear)
          .whereType<double>()
          .toList();
      final avgPredictedCpw = cpwValues.isNotEmpty
          ? cpwValues.reduce((a, b) => a + b) / cpwValues.length
          : 0.0;

      final detailMsg = (json['detail'] ?? json['message'] ?? '').toString().trim();
      final resolvedMsg = detailMsg.isNotEmpty
          ? detailMsg
          : '30-day forecast ready for ${forecasted.length} item(s)'
              '${insufficientCount > 0 ? ' ($insufficientCount need more wears)' : ''}.';

      return UsagePrediction(
        status: 'ready',
        currentCostPerWear: currentCpw,
        predictedCostPerWear30Days: avgPredictedCpw,
        totalWears: totalWears,
        predictedWears: totalPredictedWears.round(),
        message: resolvedMsg,
        itemForecasts: allForecasts,
        insufficientDataCount: insufficientCount,
      );
    }

    final rawCurrentCpw =
        json['current_cost_per_wear'] ??
        json['currentCPW'] ??
        json['currentCostPerWear'];
    final rawPredictedCpw =
        json['predicted_cost_per_wear_30_days'] ??
        json['predicted_cost_per_wear'] ??
        json['predictedCPW'] ??
        json['predictedCostPerWear30Days'];
    final rawTotalWears = json['total_wears'] ?? json['totalWears'];
    final rawPredictedWears = json['predicted_wears'] ?? json['predictedWears'];

    final parsedPredictedWears = rawPredictedWears is num
        ? rawPredictedWears.toInt()
        : int.tryParse(rawPredictedWears?.toString() ?? '');
    final rawStatus = (json['status'] ?? 'not_enough_data').toString();
    final resolvedStatus =
        (parsedPredictedWears == null && rawStatus != 'ready')
            ? 'not_enough_data'
            : rawStatus;

    return UsagePrediction(
      status: resolvedStatus,
      currentCostPerWear: _parseNullableDouble(rawCurrentCpw) ?? 0.0,
      predictedCostPerWear30Days: _parseNullableDouble(rawPredictedCpw) ?? 0.0,
      totalWears: _parseInt(rawTotalWears),
      predictedWears: parsedPredictedWears ?? 0,
      message: (json['message'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'status': status,
      'current_cost_per_wear': currentCostPerWear,
      'predicted_cost_per_wear_30_days': predictedCostPerWear30Days,
      'total_wears': totalWears,
      'predicted_wears': predictedWears,
      'message': message,
    };
  }
}
