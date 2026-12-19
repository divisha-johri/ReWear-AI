import 'clothing_item.dart';

/// Per-item 30-day usage forecast entry returned inside `POST /usage-predictions`.
class ItemUsageForecast {
  final String clothingItemId;
  final String itemName;
  final String? category;
  final double? predictedWears;
  final String? utilizationTier;
  final double? confidenceScore;
  final String status;
  final String message;
  final int currentWearCount;

  const ItemUsageForecast({
    required this.clothingItemId,
    required this.itemName,
    this.category,
    this.predictedWears,
    this.utilizationTier,
    this.confidenceScore,
    this.status = 'ok',
    this.message = '',
    this.currentWearCount = 0,
  });

  bool get isForecasted =>
      status != 'not_enough_data' && predictedWears != null;
}

/// Usage prediction record compatible with FastAPI's `UsagePredictionDetailRead`,
/// batch `UsagePredictionGenerateResponse`, and summary forecast cards.
class UsagePrediction {
  final String? id;
  final String? userId;
  final String? clothingItemId;
  final int predictionHorizonDays;
  final String status;
  final double currentCostPerWear;
  final double predictedCostPerWear30Days;
  final int totalWears;
  final int predictedWears;
  final double predictedWearsExact;
  final String? utilizationTier;
  final double? confidenceScore;
  final Map<String, dynamic>? factors;
  final ClothingItem? clothingItem;
  final String message;
  final DateTime? predictedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final List<ItemUsageForecast> itemForecasts;
  final int insufficientDataCount;

  const UsagePrediction({
    this.id,
    this.userId,
    this.clothingItemId,
    this.predictionHorizonDays = 30,
    required this.status,
    this.currentCostPerWear = 0.0,
    this.predictedCostPerWear30Days = 0.0,
    this.totalWears = 0,
    this.predictedWears = 0,
    double? predictedWearsExact,
    this.utilizationTier,
    this.confidenceScore,
    this.factors,
    this.clothingItem,
    this.message = '',
    this.predictedAt,
    this.createdAt,
    this.updatedAt,
    this.itemForecasts = const [],
    this.insufficientDataCount = 0,
  }) : predictedWearsExact = predictedWearsExact ?? predictedWears * 1.0;

  bool get hasEnoughData =>
      status != 'not_enough_data' && status != 'insufficient_data';

  String? get mode => factors?['mode']?.toString();

  String? get modelSource => factors?['model_source']?.toString();

  int? get observedLogs =>
      _parseNullableInt(factors?['observed_logs']);

  String get displayMessage {
    if (!hasEnoughData) {
      return message.isNotEmpty
          ? message
          : 'Log more wears to unlock forecast';
    }

    return message.isNotEmpty
        ? message
        : 'Your $predictionHorizonDays-day usage forecast is ready.';
  }

  static double? _parseNullableDouble(dynamic raw) {
    if (raw == null || raw is bool) return null;
    if (raw is num) return raw.toDouble();
    return double.tryParse(raw.toString());
  }

  static int? _parseNullableInt(dynamic raw) {
    if (raw == null || raw is bool) return null;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString());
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
        final entryStatus = (map['status'] ?? '').toString().trim();
        final resolvedStatus =
            (entryStatus == 'not_enough_data' || predictedWears == null)
                ? 'not_enough_data'
                : 'ok';

        final rawItemWears =
            clothingItem?['wear_count'] ?? factors?['observed_logs'];

        allForecasts.add(
          ItemUsageForecast(
            clothingItemId: (map['clothing_item_id'] ?? '').toString(),
            itemName: (clothingItem?['name'] ??
                    map['name'] ??
                    'Wardrobe Item')
                .toString(),
            category: clothingItem?['category']?.toString(),
            predictedWears: predictedWears,
            utilizationTier: map['utilization_tier']?.toString(),
            confidenceScore: _parseNullableDouble(map['confidence_score']),
            status: resolvedStatus,
            message: (factors?['message'] ?? map['message'] ?? '').toString(),
            currentWearCount: _parseInt(rawItemWears),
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

      final topStatus = (json['status'] ?? '').toString().trim();
      final isInsufficient = forecasted.isEmpty ||
          topStatus == 'insufficient_data' ||
          topStatus == 'not_enough_data';

      if (isInsufficient) {
        final detailMsg =
            (json['detail'] ?? json['message'] ?? '').toString().trim();
        return UsagePrediction(
          status: 'not_enough_data',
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

      final detailMsg = (json['detail'] ?? json['message'] ?? '').toString().trim();
      final resolvedMsg = detailMsg.isNotEmpty
          ? detailMsg
          : '30-day forecast ready for ${forecasted.length} item(s)'
              '${insufficientCount > 0 ? ' ($insufficientCount need more wears)' : ''}.';

      return UsagePrediction(
        status: 'ready',
        totalWears: totalWears,
        predictedWears: totalPredictedWears.round(),
        predictedWearsExact: totalPredictedWears,
        message: resolvedMsg,
        itemForecasts: allForecasts,
        insufficientDataCount: insufficientCount,
      );
    }

    final rawFactors = json['factors'];
    final factorsMap = rawFactors is Map
        ? Map<String, dynamic>.from(rawFactors)
        : null;

    final rawClothingItem = json['clothing_item'];
    final parsedClothingItem = rawClothingItem is Map
        ? ClothingItem.fromJson(Map<String, dynamic>.from(rawClothingItem))
        : null;

    final rawCurrentCpw =
        json['current_cost_per_wear'] ??
        json['currentCPW'] ??
        json['currentCostPerWear'];
    final parsedCurrentCpw = _parseNullableDouble(rawCurrentCpw) ??
        (parsedClothingItem != null ? parsedClothingItem.costPerWear : 0.0);

    final rawPredictedCpw =
        json['predicted_cost_per_wear_30_days'] ??
        json['predicted_cost_per_wear'] ??
        json['predictedCPW'] ??
        json['predictedCostPerWear30Days'];
    final parsedPredictedCpw = _parseNullableDouble(rawPredictedCpw) ?? 0.0;

    final parsedTotalWears = _parseNullableInt(
          json['total_wears'] ??
              json['totalWears'] ??
              factorsMap?['observed_logs'] ??
              factorsMap?['user_total_logs'],
        ) ??
        parsedClothingItem?.wearCount ??
        0;

    final parsedPredictedWearsExact = _parseNullableDouble(
          json['predicted_wears'] ?? json['predictedWears'],
        ) ??
        0.0;

    final bool looksLikeDetailRecord =
        json['id'] != null ||
        json['clothing_item_id'] != null ||
        json['predicted_wears'] != null;
    final resolvedStatus = (json['status'] ??
            (looksLikeDetailRecord ? 'ok' : 'not_enough_data'))
        .toString();

    final resolvedMessage =
        (json['message'] ?? factorsMap?['message'] ?? '').toString();

    return UsagePrediction(
      id: json['id']?.toString(),
      userId: json['user_id']?.toString(),
      clothingItemId: json['clothing_item_id']?.toString(),
      predictionHorizonDays:
          _parseNullableInt(json['prediction_horizon_days']) ?? 30,
      status: resolvedStatus,
      currentCostPerWear: parsedCurrentCpw,
      predictedCostPerWear30Days: parsedPredictedCpw,
      totalWears: parsedTotalWears,
      predictedWears: parsedPredictedWearsExact.round(),
      predictedWearsExact: parsedPredictedWearsExact,
      utilizationTier: json['utilization_tier']?.toString(),
      confidenceScore: _parseNullableDouble(json['confidence_score']),
      factors: factorsMap,
      clothingItem: parsedClothingItem,
      message: resolvedMessage,
      predictedAt: json['predicted_at'] != null
          ? DateTime.tryParse(json['predicted_at'].toString())
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      if (userId != null) 'user_id': userId,
      if (clothingItemId != null) 'clothing_item_id': clothingItemId,
      'prediction_horizon_days': predictionHorizonDays,
      'status': status,
      'total_wears': totalWears,
      'predicted_wears': predictedWearsExact,
      if (utilizationTier != null) 'utilization_tier': utilizationTier,
      if (confidenceScore != null) 'confidence_score': confidenceScore,
      if (factors != null) 'factors': factors,
      'message': message,
    };
  }
}

/// Summary for an item excluded from forecasting due to insufficient wear history.
class UsagePredictionInsufficientItem {
  final String clothingItemId;
  final String name;
  final String? category;
  final String status;
  final String message;
  final int observedLogs;
  final double logSpanDays;

  const UsagePredictionInsufficientItem({
    required this.clothingItemId,
    required this.name,
    this.category,
    this.status = 'not_enough_data',
    required this.message,
    required this.observedLogs,
    required this.logSpanDays,
  });

  factory UsagePredictionInsufficientItem.fromJson(Map<String, dynamic> json) {
    final rawLogs = json['observed_logs'];
    final rawSpan = json['log_span_days'];
    return UsagePredictionInsufficientItem(
      clothingItemId: (json['clothing_item_id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      category: json['category']?.toString(),
      status: (json['status'] ?? 'not_enough_data').toString(),
      message: (json['message'] ?? 'Not enough data yet').toString(),
      observedLogs: rawLogs is num
          ? rawLogs.toInt()
          : int.tryParse(rawLogs?.toString() ?? '') ?? 0,
      logSpanDays: rawSpan is num
          ? rawSpan.toDouble()
          : double.tryParse(rawSpan?.toString() ?? '') ?? 0.0,
    );
  }
}

/// Response matching FastAPI's `UsagePredictionGenerationResponse` (`POST /usage-predictions`).
class UsagePredictionGenerationResponse {
  final String status;
  final String? detail;
  final String mode;
  final String modelSource;
  final int userTotalLogs;
  final double userSpanDays;
  final int forecastedCount;
  final int notEnoughDataCount;
  final List<UsagePrediction> predictions;
  final List<UsagePredictionInsufficientItem> insufficientDataItems;

  const UsagePredictionGenerationResponse({
    required this.status,
    this.detail,
    this.mode = 'ml',
    this.modelSource = 'ml',
    this.userTotalLogs = 0,
    this.userSpanDays = 0.0,
    this.forecastedCount = 0,
    this.notEnoughDataCount = 0,
    this.predictions = const [],
    this.insufficientDataItems = const [],
  });

  bool get isOk => status == 'ok';
  bool get isInsufficientData => status == 'insufficient_data';

  List<ItemUsageForecast> _buildItemForecasts() {
    return [
      ...predictions.map(
        (pred) => ItemUsageForecast(
          clothingItemId: pred.clothingItemId ?? '',
          itemName: pred.clothingItem?.name ?? 'Wardrobe Item',
          category: pred.clothingItem?.category,
          predictedWears: pred.predictedWearsExact,
          utilizationTier: pred.utilizationTier,
          confidenceScore: pred.confidenceScore,
          status: pred.hasEnoughData ? 'ok' : 'not_enough_data',
          message: pred.message,
          currentWearCount: pred.totalWears,
        ),
      ),
      ...insufficientDataItems.map(
        (item) => ItemUsageForecast(
          clothingItemId: item.clothingItemId,
          itemName: item.name.isNotEmpty ? item.name : 'Wardrobe Item',
          category: item.category,
          predictedWears: null,
          status: 'not_enough_data',
          message: item.message,
          currentWearCount: item.observedLogs,
        ),
      ),
    ];
  }

  /// Aggregates item-level predictions into a wardrobe-level summary card.
  UsagePrediction toSummaryPrediction() {
    final allForecasts = _buildItemForecasts();
    if (predictions.isEmpty || isInsufficientData) {
      final fallbackMsg = (detail != null && detail!.trim().isNotEmpty)
          ? detail!
          : (insufficientDataItems.isNotEmpty
              ? insufficientDataItems.first.message
              : 'Log more wears to unlock forecast');
      return UsagePrediction(
        status: 'not_enough_data',
        totalWears: userTotalLogs,
        predictedWears: 0,
        message: fallbackMsg,
        itemForecasts: allForecasts,
        insufficientDataCount: notEnoughDataCount,
      );
    }

    return _summarizeUsagePredictions(
      predictions,
      userTotalLogs: userTotalLogs,
      itemForecasts: allForecasts,
      insufficientDataCount: notEnoughDataCount,
      summaryMessage: detail?.trim().isNotEmpty == true
          ? detail!
          : (predictions.length == 1 && predictions.first.message.isNotEmpty
              ? predictions.first.message
              : '30-day forecast ready for ${predictions.length} item(s) (${mode.toUpperCase()}).'),
    );
  }

  factory UsagePredictionGenerationResponse.fromJson(Map<String, dynamic> json) {
    final rawPredictions = json['predictions'] as List<dynamic>?;
    final parsedPredictions = rawPredictions != null
        ? rawPredictions
            .whereType<Map>()
            .map(
              (entry) =>
                  UsagePrediction.fromJson(Map<String, dynamic>.from(entry)),
            )
            .toList()
        : const <UsagePrediction>[];

    final rawInsufficient = json['insufficient_data_items'] as List<dynamic>?;
    final parsedInsufficient = rawInsufficient != null
        ? rawInsufficient
            .whereType<Map>()
            .map(
              (entry) => UsagePredictionInsufficientItem.fromJson(
                Map<String, dynamic>.from(entry),
              ),
            )
            .toList()
        : const <UsagePredictionInsufficientItem>[];

    int asInt(dynamic val, [int fallback = 0]) {
      if (val is num) return val.toInt();
      return int.tryParse(val?.toString() ?? '') ?? fallback;
    }

    double asDouble(dynamic val, [double fallback = 0.0]) {
      if (val is num) return val.toDouble();
      return double.tryParse(val?.toString() ?? '') ?? fallback;
    }

    return UsagePredictionGenerationResponse(
      status: (json['status'] ?? 'ok').toString(),
      detail: json['detail']?.toString(),
      mode: (json['mode'] ?? 'ml').toString(),
      modelSource: (json['model_source'] ?? 'ml').toString(),
      userTotalLogs: asInt(json['user_total_logs']),
      userSpanDays: asDouble(json['user_span_days']),
      forecastedCount: asInt(json['forecasted_count'], parsedPredictions.length),
      notEnoughDataCount: asInt(
        json['not_enough_data_count'],
        parsedInsufficient.length,
      ),
      predictions: parsedPredictions,
      insufficientDataItems: parsedInsufficient,
    );
  }
}

/// Paginated response matching FastAPI's `UsagePredictionListResponse` (`GET /usage-predictions`).
class UsagePredictionListResponse {
  final int total;
  final int skip;
  final int limit;
  final List<UsagePrediction> items;

  const UsagePredictionListResponse({
    required this.total,
    required this.skip,
    required this.limit,
    required this.items,
  });

  bool get hasMore => skip + items.length < total;

  UsagePrediction toSummaryPrediction() {
    if (items.isEmpty) {
      return const UsagePrediction(
        status: 'not_enough_data',
        message: 'Generate a forecast or log more wears to unlock predictions.',
      );
    }
    return _summarizeUsagePredictions(
      items,
      summaryMessage: items.length == 1 && items.first.message.isNotEmpty
          ? items.first.message
          : 'Loaded latest 30-day usage forecast for ${items.length} item(s).',
    );
  }

  factory UsagePredictionListResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>?;
    final parsedItems = rawItems != null
        ? rawItems
            .whereType<Map>()
            .map(
              (entry) =>
                  UsagePrediction.fromJson(Map<String, dynamic>.from(entry)),
            )
            .toList()
        : const <UsagePrediction>[];

    final rawTotal = json['total'];
    final rawSkip = json['skip'];
    final rawLimit = json['limit'];

    return UsagePredictionListResponse(
      total: rawTotal is num
          ? rawTotal.toInt()
          : int.tryParse(rawTotal?.toString() ?? '') ?? parsedItems.length,
      skip: rawSkip is num
          ? rawSkip.toInt()
          : int.tryParse(rawSkip?.toString() ?? '') ?? 0,
      limit: rawLimit is num
          ? rawLimit.toInt()
          : int.tryParse(rawLimit?.toString() ?? '') ?? 20,
      items: parsedItems,
    );
  }
}

UsagePrediction _summarizeUsagePredictions(
  List<UsagePrediction> predictions, {
  int? userTotalLogs,
  List<ItemUsageForecast> itemForecasts = const [],
  int insufficientDataCount = 0,
  required String summaryMessage,
}) {
  if (predictions.length == 1) {
    final only = predictions.first;
    return UsagePrediction(
      id: only.id,
      userId: only.userId,
      clothingItemId: only.clothingItemId,
      predictionHorizonDays: only.predictionHorizonDays,
      status: only.hasEnoughData ? 'ok' : only.status,
      currentCostPerWear: only.currentCostPerWear,
      predictedCostPerWear30Days: only.predictedCostPerWear30Days,
      totalWears: userTotalLogs != null && userTotalLogs > only.totalWears
          ? userTotalLogs
          : only.totalWears,
      predictedWears: only.predictedWearsExact.round(),
      predictedWearsExact: only.predictedWearsExact,
      utilizationTier: only.utilizationTier,
      confidenceScore: only.confidenceScore,
      factors: only.factors,
      clothingItem: only.clothingItem,
      message: only.message.isNotEmpty ? only.message : summaryMessage,
      predictedAt: only.predictedAt,
      createdAt: only.createdAt,
      updatedAt: only.updatedAt,
      itemForecasts: itemForecasts.isNotEmpty ? itemForecasts : only.itemForecasts,
      insufficientDataCount: insufficientDataCount > 0
          ? insufficientDataCount
          : only.insufficientDataCount,
    );
  }

  final totalPredictedWearsExact = predictions.fold<double>(
    0.0,
    (sum, item) => sum + item.predictedWearsExact,
  );
  final currentCpws = predictions
      .map((p) => p.currentCostPerWear)
      .where((v) => v > 0)
      .toList();
  final predictedCpws = predictions
      .map((p) => p.predictedCostPerWear30Days)
      .where((v) => v > 0)
      .toList();

  final avgCurrentCpw = currentCpws.isEmpty
      ? 0.0
      : currentCpws.reduce((a, b) => a + b) / currentCpws.length;
  final avgPredictedCpw = predictedCpws.isEmpty
      ? 0.0
      : predictedCpws.reduce((a, b) => a + b) / predictedCpws.length;

  final summedItemWears = predictions.fold<int>(
    0,
    (sum, item) => sum + item.totalWears,
  );

  return UsagePrediction(
    status: 'ok',
    currentCostPerWear: avgCurrentCpw,
    predictedCostPerWear30Days: avgPredictedCpw,
    totalWears: userTotalLogs ?? summedItemWears,
    predictedWears: totalPredictedWearsExact.round(),
    predictedWearsExact: totalPredictedWearsExact,
    message: summaryMessage,
    itemForecasts: itemForecasts,
    insufficientDataCount: insufficientDataCount,
  );
}
