// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'core/wardrobe_constants.dart';
import 'models/analytics_models.dart';
import 'models/usage_prediction.dart';
import 'services/api_client.dart';
import 'services/local_wardrobe_storage.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/garment_image.dart';
import 'widgets/rewear_components.dart';
import 'widgets/ui_feedback.dart';

enum DashboardPeriod {
  daily,
  weekly,
  monthly,
}

typedef SustainabilityDashboardPage = WardrobeAnalyticsPage;

class WardrobeAnalyticsPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final Future<void> Function()? onSessionExpired;

  const WardrobeAnalyticsPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
    this.onSessionExpired,
  });

  @override
  State<WardrobeAnalyticsPage> createState() => _WardrobeAnalyticsPageState();
}

class _WardrobeAnalyticsPageState extends State<WardrobeAnalyticsPage> {
  bool _isLoading = true;
  String? _error;

  DashboardPeriod _selectedPeriod = DashboardPeriod.weekly;

  List<Map<String, dynamic>> _wardrobe = [];
  Map<String, List<String>> _dailyLogs = {};

  AnalyticsOverview? _remoteOverview;
  WardrobeUtilization? _remoteUtilization;
  WardrobeDistribution? _remoteDistribution;
  WearFrequency? _remoteWearFrequency;
  UnusedItemsReport? _remoteUnusedItems;
  UsagePrediction? _usagePrediction;
  List<UsagePrediction> _remotePredictions = const [];
  String? _forecastError;
  bool _generatingForecast = false;
  String _forecastMode = 'ml';
  final Set<String> _deletingPredictionIds = <String>{};

  bool get _hasLiveApi =>
      widget.isAuthenticated && widget.apiClient != null;

  @override
  void initState() {
    super.initState();
    _loadDashboard();
  }

  String _dateKey(DateTime date) {
    final year = date.year.toString();
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  Future<void> _loadDashboard({bool showFeedback = false}) async {
    try {
      var wardrobe = await LocalWardrobeStorage.loadWardrobe();
      final logs = await LocalWardrobeStorage.loadAllDailyLogs();

      AnalyticsOverview? overview;
      WardrobeUtilization? utilization;
      WardrobeDistribution? distribution;
      WearFrequency? wearFrequency;
      UnusedItemsReport? unusedItems;
      UsagePrediction? prediction;
      var remotePredictions = const <UsagePrediction>[];
      String? forecastError;
      String? analyticsError;
      var unauthorizedDetected = false;

      if (_hasLiveApi) {
        final api = widget.apiClient!;

        Future<T?> fetchOptional<T>(
          Future<T> Function() loader, {
          void Function(String msg)? onNonAuthError,
        }) async {
          try {
            return await loader();
          } on ApiException catch (e) {
            if (e.isUnauthorized) {
              unauthorizedDetected = true;
            }
            onNonAuthError?.call(e.message);
            return null;
          } catch (e) {
            onNonAuthError?.call(e.toString());
            return null;
          }
        }

        String? overviewError;
        String? utilizationError;

        final results = await Future.wait<dynamic>([
          fetchOptional<AnalyticsOverview>(
            api.getAnalyticsOverview,
            onNonAuthError: (msg) => overviewError = msg,
          ),
          fetchOptional<WardrobeUtilization>(
            api.getWardrobeUtilization,
            onNonAuthError: (msg) => utilizationError = msg,
          ),
          fetchOptional<WardrobeDistribution>(api.getWardrobeDistribution),
          fetchOptional<WearFrequency>(api.getWearFrequency),
          fetchOptional<UnusedItemsReport>(() => api.getUnusedItems(limit: 50)),
          fetchOptional<List<Map<String, dynamic>>>(() async {
            final remote = await api.getWardrobe(limit: 100);
            return remote.map((item) => item.toLocalMap()).toList();
          }),
        ]);

        overview = results[0] as AnalyticsOverview?;
        utilization = results[1] as WardrobeUtilization?;
        distribution = results[2] as WardrobeDistribution?;
        wearFrequency = results[3] as WearFrequency?;
        unusedItems = results[4] as UnusedItemsReport?;
        final remoteWardrobe = results[5] as List<Map<String, dynamic>>?;
        if (remoteWardrobe != null && remoteWardrobe.isNotEmpty) {
          wardrobe = remoteWardrobe;
        }

        if (unauthorizedDetected) {
          await widget.onSessionExpired?.call();
          if (!mounted) return;
          setState(() {
            _error = 'Your session has expired. Please sign in again.';
            _isLoading = false;
          });
          return;
        }

        if (overview == null && utilization == null) {
          analyticsError = overviewError ??
              utilizationError ??
              'Could not load analytics from backend.';
        }

        try {
          final (summary, items) = await api.getUsagePredictionWithItems(
            latestOnly: true,
          );
          prediction = summary;
          remotePredictions = items;
        } on ApiException catch (e) {
          if (e.isUnauthorized) {
            await widget.onSessionExpired?.call();
            if (!mounted) return;
            setState(() {
              _error = e.message;
              _isLoading = false;
            });
            return;
          }
          forecastError = e.message;
          debugPrint('Remote usage prediction unavailable: $e');
        } catch (e) {
          forecastError = e.toString();
          debugPrint('Remote usage prediction unavailable: $e');
        }
      }

      if (!mounted) return;

      setState(() {
        _wardrobe = wardrobe;
        _dailyLogs = logs;
        _remoteOverview = overview;
        _remoteUtilization = utilization;
        _remoteDistribution = distribution;
        _remoteWearFrequency = wearFrequency;
        _remoteUnusedItems = unusedItems;
        _usagePrediction = prediction;
        _remotePredictions = remotePredictions;
        _forecastError = forecastError;
        _isLoading = false;
        _error = analyticsError;
      });

      if (showFeedback && analyticsError == null) {
        AppFeedback.showSuccess(context, 'Analytics refreshed.');
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  Future<void> _generateRemoteForecast() async {
    if (widget.apiClient == null || _generatingForecast) return;
    setState(() {
      _generatingForecast = true;
      _forecastError = null;
    });
    try {
      final generated = await widget.apiClient!.generateUsagePredictions(
        mode: _forecastMode,
      );
      if (!mounted) return;
      setState(() {
        _usagePrediction = generated.toSummaryPrediction();
        _remotePredictions = generated.predictions;
        _generatingForecast = false;
      });
      if (generated.isOk) {
        AppFeedback.showSuccess(
          context,
          'Generated ${generated.forecastedCount} usage forecast(s) ($_forecastMode mode).',
        );
      } else {
        AppFeedback.showInfo(
          context,
          generated.detail ?? 'Not enough wear history to forecast yet.',
        );
      }
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
      if (!mounted) return;
      setState(() {
        _forecastError = e.message;
        _generatingForecast = false;
      });
      AppFeedback.showError(context, e.message);
    } catch (e) {
      if (!mounted) return;
      final message = e.toString();
      setState(() {
        _forecastError = message;
        _generatingForecast = false;
      });
      AppFeedback.showError(context, message);
    }
  }

  Future<void> _deletePrediction(UsagePrediction prediction) async {
    final predId = prediction.id;
    if (predId == null ||
        predId.isEmpty ||
        widget.apiClient == null ||
        _deletingPredictionIds.contains(predId)) {
      return;
    }
    setState(() {
      _deletingPredictionIds.add(predId);
    });
    try {
      await widget.apiClient!.deleteUsagePrediction(predId);
      if (!mounted) return;
      setState(() {
        _deletingPredictionIds.remove(predId);
        _remotePredictions = _remotePredictions
            .where((entry) => entry.id != predId)
            .toList();
      });
      AppFeedback.showSuccess(context, 'Deleted usage prediction.');
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
      if (!mounted) return;
      setState(() {
        _deletingPredictionIds.remove(predId);
      });
      AppFeedback.showError(context, e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _deletingPredictionIds.remove(predId);
      });
      AppFeedback.showError(context, 'Could not delete usage prediction.');
    }
  }

  List<String> get _periodDates {
    final today = DateTime.now();

    final numberOfDays = switch (_selectedPeriod) {
      DashboardPeriod.daily => 1,
      DashboardPeriod.weekly => 7,
      DashboardPeriod.monthly => 30,
    };

    return List.generate(numberOfDays, (index) {
      final date = DateTime(
        today.year,
        today.month,
        today.day,
      ).subtract(
        Duration(days: numberOfDays - index - 1),
      );

      return _dateKey(date);
    });
  }

  int get _periodWearLogs {
    return _periodDates.fold<int>(
      0,
      (total, date) => total + (_dailyLogs[date]?.length ?? 0),
    );
  }

  Set<String> get _periodUniqueItems {
    final ids = <String>{};
    for (final date in _periodDates) {
      ids.addAll(_dailyLogs[date] ?? []);
    }
    return ids;
  }

  int get _totalLifetimeWears {
    return _wardrobe.fold<int>(
      0,
      (total, item) => total + ((item['wearCount'] as num?)?.toInt() ?? 0),
    );
  }

  double get _totalPurchaseValue {
    return _wardrobe.fold<double>(
      0,
      (total, item) =>
          total +
          ((item['price'] as num?)?.toDouble() ??
              (item['purchase_price'] as num?)?.toDouble() ??
              0),
    );
  }

  double get _utilizationPercentage {
    if (_wardrobe.isEmpty) return 0;
    return (_periodUniqueItems.length / _wardrobe.length * 100)
        .clamp(0, 100)
        .toDouble();
  }

  List<Map<String, dynamic>> get _sortedWardrobe {
    final items = _wardrobe
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    items.sort((a, b) {
      final aCount = (a['wearCount'] as num?)?.toInt() ?? 0;
      final bCount = (b['wearCount'] as num?)?.toInt() ?? 0;
      return bCount.compareTo(aCount);
    });

    return items;
  }

  Map<String, dynamic>? get _mostWorn {
    final items = _sortedWardrobe;
    if (items.isEmpty) return null;
    final count = (items.first['wearCount'] as num?)?.toInt() ?? 0;
    if (count == 0) return null;
    return items.first;
  }

  Map<String, dynamic>? get _leastWorn {
    final items = _sortedWardrobe;
    if (items.isEmpty) return null;
    return items.last;
  }

  List<int> get _chartValues {
    return _periodDates.map((date) {
      return _dailyLogs[date]?.length ?? 0;
    }).toList();
  }

  String _periodDateLabel(String date) {
    final parsed = DateTime.tryParse(date);
    if (parsed == null) return date;
    return '${parsed.day}/${parsed.month}';
  }

  Map<String, int> get _categoryCounts {
    final counts = <String, int>{};
    for (final item in _wardrobe) {
      final category = item['category']?.toString() ?? 'Other';
      counts[category] = (counts[category] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, int> get _categoryWearCounts {
    final wears = <String, int>{};
    for (final item in _wardrobe) {
      final category = item['category']?.toString() ?? 'Other';
      final count = (item['wearCount'] as num?)?.toInt() ?? 0;
      wears[category] = (wears[category] ?? 0) + count;
    }
    return wears;
  }

  Map<String, dynamic>? _resolveInsightItem(
    ItemWearSummary? summary,
    Map<String, dynamic>? localFallback,
  ) {
    if (_remoteOverview == null) {
      return localFallback;
    }
    if (summary == null) return null;
    final match = _wardrobe.cast<Map<String, dynamic>?>().firstWhere(
          (w) => w?['id']?.toString() == summary.id,
          orElse: () => null,
        );
    return {
      ...?match,
      'id': summary.id,
      'name': summary.name,
      'category': summary.category,
      if (summary.color != null) 'color': summary.color,
      'wearCount': summary.wearCount,
    };
  }

  Map<String, dynamic>? get _resolvedMostWorn =>
      _resolveInsightItem(_remoteOverview?.mostWornItem, _mostWorn);

  Map<String, dynamic>? get _resolvedLeastWorn =>
      _resolveInsightItem(_remoteOverview?.leastWornItem, _leastWorn);

  @override
  Widget build(BuildContext context) {
    return SafeSplashScope(
      child: Scaffold(
        backgroundColor: AppColors.cream,
        appBar: AppBar(
          title: const Text('Wardrobe Analytics'),
          actions: [
            IconButton(
              onPressed: () => _loadDashboard(showFeedback: true),
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh analytics',
            ),
          ],
        ),
        body: _isLoading
            ? const AppLoadingState(
                message: 'Calculating wardrobe analytics...',
              )
            : _error != null
                ? AppErrorState(
                    title: 'Could not load analytics data',
                    message: _error!,
                    onRetry: _loadDashboard,
                  )
                : ResponsiveBody(child: _buildDashboard()),
      ),
    );
  }

  Widget _buildDashboard() {
    return RefreshIndicator(
      onRefresh: () => _loadDashboard(showFeedback: true),
      color: AppColors.forest,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 680;
          final totalWearLogs =
              _remoteOverview?.totalWearLogs ?? _periodWearLogs;
          final uniqueWornItems =
              _remoteUtilization?.wornItems ?? _periodUniqueItems.length;
          final utilizationPercent = _remoteUtilization?.utilizationPercentage ??
              _utilizationPercentage;
          final totalClosetItems = _remoteOverview?.totalWardrobeItems ??
              _remoteUtilization?.totalItems ??
              _wardrobe.length;
          return ListView(
            padding: const EdgeInsets.all(18),
            children: [
              _buildHeader(),
              if (!_hasLiveApi) ...[
                const SizedBox(height: 18),
                _buildPeriodSelector(),
              ],
              const SizedBox(height: 18),
              AppSectionHeader(
                kicker: 'Performance',
                title: _remoteOverview != null
                    ? 'Cloud Wardrobe Overview'
                    : '$_selectedPeriodLabel Overview',
                subtitle: _remoteOverview != null
                    ? 'Synced with ReWear Cloud analytics'
                    : 'Computed from your saved local wardrobe & wear history',
              ),
              const SizedBox(height: 12),
              GridView.count(
                crossAxisCount: isWide ? 4 : 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: isWide ? 1.25 : 1.38,
                children: [
                  StatMetricTile(
                    icon: Icons.checkroom_outlined,
                    value: '$totalWearLogs',
                    label: _remoteOverview != null
                        ? 'Total Wear Logs'
                        : 'Wear Logs',
                  ),
                  StatMetricTile(
                    icon: Icons.repeat_rounded,
                    value: '$uniqueWornItems',
                    label: 'Unique Items Worn',
                    accentSage: true,
                  ),
                  StatMetricTile(
                    icon: Icons.pie_chart_outline,
                    value: '${utilizationPercent.toStringAsFixed(1)}%',
                    label: 'Wardrobe Utilization',
                  ),
                  StatMetricTile(
                    icon: Icons.inventory_2_outlined,
                    value: '$totalClosetItems',
                    label: 'Total Closet Items',
                    accentSage: true,
                  ),
                ],
              ),
              const SizedBox(height: 22),
              AppSectionHeader(
                kicker: 'Cadence',
                title: 'Wear Activity',
                subtitle: _remoteWearFrequency != null
                    ? 'Monthly wear logs synced with ReWear Cloud (${_remoteWearFrequency!.totalWears} total)'
                    : 'Clothing items logged each day during $_selectedPeriodLabel.',
              ),
              const SizedBox(height: 12),
              _buildActivityChart(),
              const SizedBox(height: 22),
              const AppSectionHeader(
                kicker: 'Rotation',
                title: 'Wardrobe Insights',
                subtitle: 'Your highest and lowest rotation pieces',
              ),
              const SizedBox(height: 12),
              _buildWardrobeInsight(
                icon: Icons.trending_up,
                title: 'Most Worn Item',
                item: _resolvedMostWorn,
                emptyMessage: 'No wear history available yet.',
              ),
              const SizedBox(height: 10),
              _buildWardrobeInsight(
                icon: Icons.hourglass_empty,
                title: 'Least Worn Item',
                item: _resolvedLeastWorn,
                emptyMessage: 'Add clothing to see this insight.',
              ),
              const SizedBox(height: 22),
              const AppSectionHeader(
                kicker: 'Recommendations',
                title: 'Closet Rotation Insights',
                subtitle: 'Actionable styling nudges & unworn alerts',
              ),
              const SizedBox(height: 12),
              _buildRotationInsights(),
              const SizedBox(height: 18),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppSectionHeader(
                    title: '30-Day Usage Forecast',
                    subtitle: 'Projected 30-day wear count from wear history',
                  ),
                  const SizedBox(height: 8),
                  if (!_hasLiveApi)
                    const AppStatusBanner(
                      kind: FeedbackKind.info,
                      message:
                          'Sign in to generate ML or baseline 30-day wear forecasts from your backend wear history.',
                    )
                  else if (_forecastError != null && _usagePrediction == null)
                    AppStatusBanner(
                      kind: FeedbackKind.warning,
                      message: _forecastError!,
                    )
                  else if (_usagePrediction != null)
                    _buildForecastCard(_usagePrediction!)
                  else
                    _emptyCard(
                      'Generate a 30-day forecast to inspect projected wears.',
                    ),
                ],
              ),
              const SizedBox(height: 22),
              const AppSectionHeader(
                kicker: 'Closet Mix',
                title: 'Category Breakdown',
                subtitle: 'Distribution and wears per garment category',
              ),
              const SizedBox(height: 12),
              _buildCategoryBreakdown(),
              const SizedBox(height: 22),
              const AppSectionHeader(title: 'Complete Wardrobe Summary'),
              const SizedBox(height: 12),
              _buildWardrobeSummary(),
              const SizedBox(height: 22),
              const Text(
                'ReWear AI • Smart Wardrobe Studio',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                ),
              ),
              const SizedBox(height: 20),
            ],
          );
        },
      ),
    );
  }

  String get _selectedPeriodLabel {
    switch (_selectedPeriod) {
      case DashboardPeriod.daily:
        return 'Today';
      case DashboardPeriod.weekly:
        return 'Last 7 Days';
      case DashboardPeriod.monthly:
        return 'Last 30 Days';
    }
  }

  Widget _buildHeader() {
    return EditorialHeroBanner(
      backgroundColor: AppColors.forestDeep,
      padding: const EdgeInsets.all(22),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.analytics_outlined,
              color: AppColors.sage,
              size: 26,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Your Wardrobe Insights',
                  style: TextStyle(
                    color: AppColors.cream,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Track wear frequency, rotation balance, and wardrobe utilization in one view.',
                  style: TextStyle(
                    color: AppColors.cream.withValues(alpha: 0.78),
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),
                EditorialPillBadge(
                  label: _remoteOverview != null
                      ? 'Cloud Analytics Active'
                      : 'Local Analytics Snapshot',
                  backgroundColor: AppColors.forest,
                  foregroundColor: AppColors.sage,
                  borderColor: AppColors.sage.withValues(alpha: 0.3),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodSelector() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _periodChip('Today', DashboardPeriod.daily),
        _periodChip('7 Days', DashboardPeriod.weekly),
        _periodChip('30 Days', DashboardPeriod.monthly),
      ],
    );
  }

  Widget _periodChip(String label, DashboardPeriod period) {
    final selected = _selectedPeriod == period;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      selectedColor: AppColors.forest,
      backgroundColor: AppColors.white,
      side: BorderSide(
        color: selected ? AppColors.forest : AppColors.border,
      ),
      labelStyle: TextStyle(
        color: selected ? AppColors.cream : AppColors.charcoal,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
      onSelected: (_) {
        setState(() {
          _selectedPeriod = period;
        });
      },
    );
  }

  Widget _buildActivityChart() {
    if (_remoteWearFrequency != null &&
        _remoteWearFrequency!.months.isNotEmpty) {
      final months = _remoteWearFrequency!.months;
      final maxValue = months.fold<int>(
        0,
        (maximum, m) => m.wearCount > maximum ? m.wearCount : maximum,
      );
      if (maxValue == 0) {
        return const AppEmptyState(
          icon: Icons.bar_chart_rounded,
          title: 'No wear activity recorded yet.',
          message: 'Log items in Daily Wear or Discover to see your chart grow.',
        );
      }
      return EditorialCard(
        padding: const EdgeInsets.all(16),
        child: SizedBox(
          height: 195,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(months.length, (index) {
              final bucket = months[index];
              final value = bucket.wearCount;
              final barHeight = value == 0 ? 4.0 : 115.0 * value / maxValue;
              final isLatest = index == months.length - 1;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        '$value',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight:
                              isLatest ? FontWeight.w700 : FontWeight.w500,
                          color: value > 0
                              ? AppColors.forestDeep
                              : AppColors.mutedText,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Container(
                        height: barHeight,
                        decoration: BoxDecoration(
                          color: value == 0
                              ? AppColors.warmBeige
                              : (isLatest ? AppColors.forest : AppColors.sage),
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        bucket.period.isNotEmpty
                            ? bucket.period
                            : '${bucket.month}/${bucket.year}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9,
                          color: AppColors.mutedText,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
      );
    }

    final values = _chartValues;
    final maxValue = values.fold<int>(
      0,
      (maximum, value) => value > maximum ? value : maximum,
    );

    if (maxValue == 0) {
      return const AppEmptyState(
        icon: Icons.bar_chart_rounded,
        title: 'No wear activity recorded yet.',
        message: 'Log items in Daily Wear or Discover to see your chart grow.',
      );
    }

    return EditorialCard(
      padding: const EdgeInsets.all(16),
      child: SizedBox(
        height: 195,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: List.generate(values.length, (index) {
            final value = values[index];
            final barHeight = value == 0 ? 4.0 : 115.0 * value / maxValue;
            final date = _periodDates[index];
            final isLatest = index == values.length - 1;

            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      '$value',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight:
                            isLatest ? FontWeight.w700 : FontWeight.w500,
                        color: value > 0
                            ? AppColors.forestDeep
                            : AppColors.mutedText,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: barHeight,
                      decoration: BoxDecoration(
                        color: value == 0
                            ? AppColors.warmBeige
                            : (isLatest ? AppColors.forest : AppColors.sage),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      _periodDateLabel(date),
                      style: const TextStyle(
                        fontSize: 9,
                        color: AppColors.mutedText,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ),
      ),
    );
  }

  Widget _buildWardrobeInsight({
    required IconData icon,
    required String title,
    required Map<String, dynamic>? item,
    required String emptyMessage,
  }) {
    final name = item?['name']?.toString() ?? '';
    final wearCount = (item?['wearCount'] as num?)?.toInt() ?? 0;

    return EditorialCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 18,
      child: Row(
        children: [
          if (item != null)
            GarmentImage(
              itemId: item['id']?.toString(),
              apiClient: widget.apiClient,
              imageBase64: item['imageBase64']?.toString() ?? '',
              imageUrl: item['imageUrl']?.toString() ??
                  item['image_url']?.toString() ??
                  '',
              width: 48,
              height: 48,
              borderRadius: 12,
              iconSize: 20,
            )
          else
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: AppColors.sageSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: AppColors.forest, size: 22),
            ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.forestDeep,
                    fontSize: 14.5,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  item == null ? emptyMessage : '$name • $wearCount wears',
                  style: const TextStyle(
                    color: AppColors.mutedText,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          Icon(icon, color: AppColors.forest, size: 19),
        ],
      ),
    );
  }

  Widget _buildCategoryBreakdown() {
    final remoteBuckets = _remoteDistribution?.byCategory;
    if (remoteBuckets != null && remoteBuckets.isNotEmpty) {
      final totalRemote = _remoteDistribution!.totalItems > 0
          ? _remoteDistribution!.totalItems
          : remoteBuckets.fold<int>(0, (sum, b) => sum + b.count);
      return EditorialCard(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: remoteBuckets.map((bucket) {
            final percentage =
                totalRemote == 0 ? 0.0 : bucket.count / totalRemote;
            return Padding(
              padding: const EdgeInsets.only(bottom: 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          categoryDisplayLabel(bucket.label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.charcoal,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${bucket.count} items',
                        style: const TextStyle(
                          color: AppColors.mutedText,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: LinearProgressIndicator(
                      value: percentage,
                      minHeight: 8,
                      backgroundColor: AppColors.warmBeige,
                      color: AppColors.forest,
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
      );
    }

    final counts = _categoryCounts;
    final wears = _categoryWearCounts;

    if (counts.isEmpty) {
      return _emptyCard(
        'Your wardrobe is empty. Add clothes to see your breakdown.',
      );
    }

    return EditorialCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        children: counts.entries.map((entry) {
          final percentage = entry.value / _wardrobe.length;
          final categoryWears = wears[entry.key] ?? 0;

          return Padding(
            padding: const EdgeInsets.only(bottom: 15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      entry.key,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.charcoal,
                      ),
                    ),
                    Text(
                      '${entry.value} items • $categoryWears wears',
                      style: const TextStyle(
                        color: AppColors.mutedText,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: LinearProgressIndicator(
                    value: percentage,
                    minHeight: 8,
                    backgroundColor: AppColors.warmBeige,
                    color: AppColors.forest,
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildWardrobeSummary() {
    final totalItems = _remoteOverview?.totalWardrobeItems ?? _wardrobe.length;
    final lifetimeWears =
        _remoteOverview?.totalWearLogs ?? _totalLifetimeWears;

    final unwornItems = _remoteUtilization?.unwornItems ??
        _wardrobe.where((item) {
          return ((item['wearCount'] as num?)?.toInt() ?? 0) == 0;
        }).length;

    final utilizationPercent = _remoteUtilization?.utilizationPercentage ??
        (totalItems == 0
            ? 0.0
            : ((totalItems - unwornItems) / totalItems * 100)
                .clamp(0.0, 100.0));

    return EditorialCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          _summaryRow('Total clothing items', '$totalItems'),
          const Divider(),
          _summaryRow('Total lifetime wears', '$lifetimeWears'),
          const Divider(),
          _summaryRow('Never-worn items', '$unwornItems'),
          const Divider(),
          _summaryRow(
            'Wardrobe utilization',
            '${utilizationPercent.toStringAsFixed(1)}%',
          ),
          const Divider(),
          _summaryRow(
            'Total wardrobe value',
            '₹${_totalPurchaseValue.toStringAsFixed(2)}',
          ),
        ],
      ),
    );
  }

  Widget _buildForecastCard(UsagePrediction prediction) {
    return EditorialCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.sageSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.auto_graph,
                  color: AppColors.forest,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  prediction.displayMessage,
                  style: const TextStyle(
                    color: AppColors.forestDeep,
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _summaryRow(
            'Current recorded wears',
            '${prediction.totalWears}',
          ),
          const Divider(),
          _summaryRow(
            'Predicted wears (30 days)',
            '${prediction.predictedWears}',
          ),
          if (_remotePredictions.isNotEmpty) ...[
            const Divider(),
            Text(
              'Tracked items (${_remotePredictions.length})',
              style: const TextStyle(
                color: AppColors.deepForest,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            ..._remotePredictions.map((itemPred) {
              final itemName = itemPred.clothingItem?.name ?? 'Wardrobe Item';
              final tier = itemPred.utilizationTier;
              final modeTag = itemPred.mode;
              final predId = itemPred.id;
              final isDeleting =
                  predId != null && _deletingPredictionIds.contains(predId);
              final labelParts = [
                itemName,
                if (tier != null && tier.isNotEmpty) tier,
                if (modeTag != null && modeTag.isNotEmpty) modeTag.toUpperCase(),
              ];
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        labelParts.join(' • '),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.mutedText,
                        ),
                      ),
                    ),
                    Text(
                      '${itemPred.predictedWearsExact.toStringAsFixed(1)} wears',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.deepForest,
                      ),
                    ),
                    if (widget.isAuthenticated &&
                        widget.apiClient != null &&
                        predId != null &&
                        predId.isNotEmpty)
                      IconButton(
                        onPressed: isDeleting
                            ? null
                            : () => _deletePrediction(itemPred),
                        icon: isDeleting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: AppColors.danger,
                                ),
                              )
                            : const Icon(
                                Icons.delete_outline,
                                size: 17,
                                color: AppColors.danger,
                              ),
                        tooltip: 'Delete prediction',
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
              );
            }),
          ],
          if (prediction.itemForecasts
              .any((f) => !f.isForecasted)) ...[
            const Divider(),
            Text(
              'Items needing more wear logs',
              style: const TextStyle(
                color: AppColors.deepForest,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            ...prediction.itemForecasts
                .where((f) => !f.isForecasted)
                .map((item) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.itemName,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.mutedText,
                        ),
                      ),
                    ),
                    Text(
                      '${item.currentWearCount} logged • Needs more wears',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.warning,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (widget.isAuthenticated && widget.apiClient != null) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('ML'),
                        selected: _forecastMode == 'ml',
                        onSelected: _generatingForecast
                            ? null
                            : (_) => setState(() => _forecastMode = 'ml'),
                      ),
                      ChoiceChip(
                        label: const Text('Baseline'),
                        selected: _forecastMode == 'baseline',
                        onSelected: _generatingForecast
                            ? null
                            : (_) => setState(() => _forecastMode = 'baseline'),
                      ),
                    ],
                  ),
                  TextButton.icon(
                    onPressed:
                        _generatingForecast ? null : _generateRemoteForecast,
                    icon: _generatingForecast
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.deepForest,
                            ),
                          )
                        : const Icon(Icons.auto_graph, size: 17),
                    label: const Text('Refresh Forecast'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 13, color: AppColors.mutedText),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: AppColors.forestDeep,
              fontWeight: FontWeight.w700,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(String message) {
    return AppEmptyState(
      icon: Icons.analytics_outlined,
      title: 'No data yet',
      message: message,
    );
  }

  Widget _buildRotationInsights() {
    final totalItems = _remoteUtilization?.totalItems ??
        _remoteOverview?.totalWardrobeItems ??
        _wardrobe.length;
    if (totalItems == 0) {
      return _emptyCard('Add clothes to receive wardrobe insights.');
    }

    final insights = <Map<String, String>>[];

    if (_remoteUnusedItems != null) {
      final unusedCount = _remoteUnusedItems!.total;
      if (unusedCount > 0) {
        final previewNames = _remoteUnusedItems!.items
            .take(3)
            .map((e) => e.name)
            .join(', ');
        final extra =
            unusedCount > 3 ? ' (+${unusedCount - 3} more)' : '';
        insights.add({
          'title': 'Unused clothing alert',
          'message': previewNames.isNotEmpty
              ? '$unusedCount item(s) have not been worn recently ($previewNames$extra). Try styling them in your next outfit.'
              : '$unusedCount item(s) have not been worn recently. Try styling them in your next outfit.',
          'icon': 'unused',
        });
      }
      final wornItems = _remoteUtilization?.wornItems ?? (totalItems - unusedCount).clamp(0, totalItems);
      final utilizationPct = _remoteUtilization?.utilizationPercentage ??
          ((wornItems / totalItems) * 100);
      insights.add({
        'title': 'Wardrobe utilization',
        'message':
            'You have worn $wornItems out of $totalItems items (${utilizationPct.toStringAsFixed(1)}%).',
        'icon': 'score',
      });
    } else {
      final neverWorn = _wardrobe.where((item) {
        return ((item['wearCount'] as num?)?.toInt() ?? 0) == 0;
      }).toList();

      final lowWorn = _wardrobe.where((item) {
        final count = (item['wearCount'] as num?)?.toInt() ?? 0;
        return count > 0 && count <= 2;
      }).toList();

      if (neverWorn.isNotEmpty) {
        final previewNames = neverWorn
            .take(3)
            .map((e) => e['name']?.toString() ?? 'Item')
            .join(', ');
        final extra =
            neverWorn.length > 3 ? ' (+${neverWorn.length - 3} more)' : '';
        insights.add({
          'title': 'Unused clothing alert',
          'message':
              '${neverWorn.length} item(s) have never been worn ($previewNames$extra). Try styling them in your next outfit.',
          'icon': 'unused',
        });
      }

      if (lowWorn.isNotEmpty) {
        final lowNames = lowWorn
            .take(2)
            .map((e) => e['name']?.toString() ?? 'Item')
            .join(', ');
        insights.add({
          'title': 'Low-rotation suggestion',
          'message':
              '${lowWorn.length} item(s) have only 1–2 wears ($lowNames). Include them in your next Discover outfit.',
          'icon': 'rotation',
        });
      }

      final usedItems = _remoteUtilization?.wornItems ??
          (totalItems - neverWorn.length).clamp(0, totalItems);
      final utilisation = _remoteUtilization?.utilizationPercentage ??
          (usedItems / totalItems) * 100;

      insights.add({
        'title': 'Wardrobe utilization',
        'message':
            'You have worn $usedItems out of $totalItems items (${utilisation.toStringAsFixed(1)}%).',
        'icon': 'score',
      });
    }

    return EditorialCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: insights.asMap().entries.map((entry) {
          final insight = entry.value;
          final isLast = entry.key == insights.length - 1;
          final (IconData icon, Color tint) = switch (insight['icon']) {
            'unused' => (
                Icons.notifications_active_outlined,
                AppColors.warning,
              ),
            'rotation' => (Icons.auto_awesome, AppColors.forest),
            _ => (Icons.pie_chart_outline, AppColors.forest),
          };

          return Padding(
            padding: EdgeInsets.only(bottom: isLast ? 0 : 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: insight['icon'] == 'unused'
                        ? AppColors.warningBg
                        : AppColors.sageSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: tint, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        insight['title']!,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.forestDeep,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        insight['message']!,
                        style: const TextStyle(
                          color: AppColors.charcoal,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }
}
