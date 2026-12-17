// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'models/analytics_models.dart';
import 'models/usage_prediction.dart';
import 'services/api_client.dart';
import 'services/local_wardrobe_storage.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/ui_feedback.dart';

const Color forest = AppColors.forest;
const Color cream = AppColors.cream;
const Color lightGreen = AppColors.lightGreen;

enum DashboardPeriod {
  daily,
  weekly,
  monthly,
}

class SustainabilityDashboardPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;

  const SustainabilityDashboardPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
  });

  @override
  State<SustainabilityDashboardPage> createState() =>
      _SustainabilityDashboardPageState();
}

class _SustainabilityDashboardPageState
    extends State<SustainabilityDashboardPage> {
  bool _isLoading = true;
  String? _error;

  DashboardPeriod _selectedPeriod = DashboardPeriod.weekly;

  List<Map<String, dynamic>> _wardrobe = [];
  Map<String, List<String>> _dailyLogs = {};

  AnalyticsOverview? _remoteOverview;
  WardrobeUtilization? _remoteUtilization;
  UsagePrediction? _usagePrediction;
  List<UsagePrediction> _remotePredictions = const [];
  String? _forecastError;
  bool _generatingForecast = false;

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
      final wardrobe = await LocalWardrobeStorage.loadWardrobe();
      final logs = await LocalWardrobeStorage.loadAllDailyLogs();

      AnalyticsOverview? overview;
      WardrobeUtilization? utilization;
      UsagePrediction? prediction;
      var remotePredictions = const <UsagePrediction>[];
      String? forecastError;

      final hasLiveApi =
          widget.isAuthenticated &&
          widget.apiClient != null &&
          !widget.apiClient!.useMock;

      if (widget.isAuthenticated && widget.apiClient != null) {
        try {
          final analyticsResults = await Future.wait([
            widget.apiClient!.getAnalyticsOverview(),
            widget.apiClient!.getWardrobeUtilization(),
          ]);
          overview = analyticsResults[0] as AnalyticsOverview;
          utilization = analyticsResults[1] as WardrobeUtilization;
        } catch (e) {
          debugPrint('Remote analytics unavailable, using local data: $e');
        }

        try {
          final (summary, items) =
              await widget.apiClient!.getUsagePredictionWithItems(
            latestOnly: true,
          );
          prediction = summary;
          if (!widget.apiClient!.useMock) {
            remotePredictions = items;
          }
        } catch (e) {
          if (hasLiveApi) {
            forecastError = e is ApiException ? e.message : e.toString();
          }
          debugPrint('Remote usage prediction unavailable: $e');
        }
      } else if (widget.apiClient != null && widget.apiClient!.useMock) {
        try {
          prediction = await widget.apiClient!.getUsagePrediction();
        } catch (_) {
          // Ignore optional mock forecast error.
        }
      }

      if (!hasLiveApi && prediction == null && wardrobe.isNotEmpty) {
        final lifetimeWears = wardrobe.fold<int>(
          0,
          (total, item) =>
              total + ((item['wearCount'] as num?)?.toInt() ?? 0),
        );
        final totalCost = wardrobe.fold<double>(
          0,
          (total, item) =>
              total +
              ((item['price'] as num?)?.toDouble() ??
                  (item['purchase_price'] as num?)?.toDouble() ??
                  0),
        );
        final currentCpw =
            lifetimeWears == 0 ? 0.0 : totalCost / lifetimeWears;
        prediction = UsagePrediction(
          status: lifetimeWears >= 5 ? 'ready' : 'not_enough_data',
          currentCostPerWear: currentCpw,
          predictedCostPerWear30Days: lifetimeWears == 0
              ? 0.0
              : totalCost / (lifetimeWears + wardrobe.length),
          totalWears: lifetimeWears,
          predictedWears: lifetimeWears + wardrobe.length,
          message: lifetimeWears >= 5
              ? 'Estimated from your recorded local wear history.'
              : 'Log more wears to unlock forecast',
        );
      }

      if (!mounted) return;

      setState(() {
        _wardrobe = wardrobe;
        _dailyLogs = logs;
        _remoteOverview = overview;
        _remoteUtilization = utilization;
        _usagePrediction = prediction;
        _remotePredictions = remotePredictions;
        _forecastError = forecastError;
        _isLoading = false;
        _error = null;
      });

      if (showFeedback) {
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
      final generated = await widget.apiClient!.generateUsagePredictions();
      if (!mounted) return;
      setState(() {
        _usagePrediction = generated.toSummaryPrediction();
        _remotePredictions = generated.predictions;
        _generatingForecast = false;
      });
      if (generated.isOk) {
        AppFeedback.showSuccess(
          context,
          'Generated ${generated.forecastedCount} usage forecast(s).',
        );
      } else {
        AppFeedback.showInfo(
          context,
          generated.detail ?? 'Not enough wear history to forecast yet.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      final message = e is ApiException ? e.message : e.toString();
      setState(() {
        _forecastError = message;
        _generatingForecast = false;
      });
      AppFeedback.showError(context, message);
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

  double get _averageCostPerWear {
    if (_totalLifetimeWears == 0) return 0;
    return _totalPurchaseValue / _totalLifetimeWears;
  }

  double get _reusePercentage {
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: cream,
      appBar: AppBar(
        title: const Text('Sustainability Analytics'),
        actions: [
          IconButton(
            onPressed: () => _loadDashboard(showFeedback: true),
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh dashboard',
          ),
        ],
      ),
      body: _isLoading
          ? const AppLoadingState(message: 'Calculating sustainability metrics...')
          : _error != null
              ? AppErrorState(
                  title: 'Could not load dashboard data',
                  message: _error!,
                  onRetry: _loadDashboard,
                )
              : ResponsiveBody(child: _buildDashboard()),
    );
  }

  Widget _buildDashboard() {
    return RefreshIndicator(
      onRefresh: () => _loadDashboard(showFeedback: true),
      color: forest,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 680;
          return ListView(
            padding: const EdgeInsets.all(18),
            children: [
              _buildHeader(),
              const SizedBox(height: 18),
              _buildPeriodSelector(),
              const SizedBox(height: 18),
              AppSectionHeader(
                title: '$_selectedPeriodLabel Overview',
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
                childAspectRatio: isWide ? 1.25 : 1.35,
                children: [
                  _metricCard(
                    Icons.checkroom_outlined,
                    '$_periodWearLogs',
                    'Wear Logs',
                  ),
                  _metricCard(
                    Icons.recycling_outlined,
                    '${_periodUniqueItems.length}',
                    'Unique Items Reused',
                  ),
                  _metricCard(
                    Icons.pie_chart_outline,
                    '${_reusePercentage.toStringAsFixed(1)}%',
                    'Wardrobe Reuse',
                  ),
                  _metricCard(
                    Icons.currency_rupee,
                    '₹${_averageCostPerWear.toStringAsFixed(2)}',
                    'Average Cost Per Wear',
                  ),
                ],
              ),
              const SizedBox(height: 24),
              AppSectionHeader(
                title: 'Wear Activity',
                subtitle:
                    'Clothing items logged each day during $_selectedPeriodLabel.',
              ),
              const SizedBox(height: 12),
              _buildActivityChart(),
              const SizedBox(height: 24),
              const AppSectionHeader(
                title: 'Wardrobe Insights',
                subtitle: 'Your highest and lowest rotation pieces',
              ),
              const SizedBox(height: 12),
              _buildWardrobeInsight(
                icon: Icons.trending_up,
                title: 'Most Worn Item',
                item: _mostWorn,
                emptyMessage: 'No wear history available yet.',
              ),
              const SizedBox(height: 10),
              _buildWardrobeInsight(
                icon: Icons.hourglass_empty,
                title: 'Least Worn Item',
                item: _leastWorn,
                emptyMessage: 'Add clothing to see this insight.',
              ),
              const SizedBox(height: 24),
              const AppSectionHeader(
                title: 'Smart Sustainability Insights',
                subtitle: 'Actionable wardrobe nudges & unused alerts',
              ),
              const SizedBox(height: 12),
              _buildSmartInsights(),
              if (_usagePrediction != null || _forecastError != null) ...[
                const SizedBox(height: 24),
                const AppSectionHeader(
                  title: '30-Day Usage Forecast',
                  subtitle: 'Projected wear and cost-per-wear trajectory',
                ),
                const SizedBox(height: 12),
                if (_forecastError != null && _usagePrediction == null)
                  AppStatusBanner(
                    kind: FeedbackKind.warning,
                    message: _forecastError!,
                  )
                else if (_usagePrediction != null)
                  _buildForecastCard(_usagePrediction!),
              ],
              const SizedBox(height: 24),
              const AppSectionHeader(
                title: 'Category Breakdown',
                subtitle: 'Distribution and wears per garment category',
              ),
              const SizedBox(height: 12),
              _buildCategoryBreakdown(),
              const SizedBox(height: 24),
              const AppSectionHeader(title: 'Sustainability Impact'),
              const SizedBox(height: 12),
              _buildImpactCard(),
              const SizedBox(height: 24),
              const AppSectionHeader(title: 'Complete Wardrobe Summary'),
              const SizedBox(height: 12),
              _buildWardrobeSummary(),
              const SizedBox(height: 24),
              const Text(
                'ReWear AI • Wear more. Waste less.',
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
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [forest, AppColors.forestDeep],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: forest.withValues(alpha: 0.2),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.eco_outlined, color: cream, size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Your Fashion Footprint',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Track wear frequency, cost per wear, and wardrobe utilization in one view.',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _remoteOverview != null
                        ? 'Cloud Analytics Active'
                        : 'Local Analytics Snapshot',
                    style: const TextStyle(
                      color: cream,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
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
      selectedColor: AppColors.beige,
      backgroundColor: Colors.white,
      labelStyle: TextStyle(
        color: selected ? forest : AppColors.ink,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      onSelected: (_) {
        setState(() {
          _selectedPeriod = period;
        });
      },
    );
  }

  Widget _metricCard(IconData icon, String value, String label) {
    return EditorialCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: forest, size: 20),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: const TextStyle(
                    color: forest,
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActivityChart() {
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
                            isLatest ? FontWeight.bold : FontWeight.w500,
                        color: value > 0 ? forest : AppColors.mutedText,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: barHeight,
                      decoration: BoxDecoration(
                        color: value == 0
                            ? AppColors.sand
                            : (isLatest ? forest : AppColors.sage),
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
      padding: const EdgeInsets.all(15),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: forest, size: 22),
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
                    color: forest,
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
        ],
      ),
    );
  }

  Widget _buildCategoryBreakdown() {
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
                        color: AppColors.ink,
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
                LinearProgressIndicator(
                  value: percentage,
                  minHeight: 9,
                  borderRadius: BorderRadius.circular(10),
                  backgroundColor: AppColors.sand,
                  color: forest,
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildImpactCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: lightGreen,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.sage.withValues(alpha: 0.35)),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.eco_outlined, color: forest, size: 28),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Reuse is a sustainable choice',
                  style: TextStyle(
                    color: forest,
                    fontWeight: FontWeight.bold,
                    fontSize: 17,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 10),
          Text(
            'Keep using the clothes you already own. Your reuse activity builds a clearer picture of cost-per-wear and wardrobe balance.',
            style: TextStyle(color: AppColors.ink, fontSize: 13.5, height: 1.4),
          ),
          SizedBox(height: 10),
          Text(
            'CO₂ savings will be displayed once verified environmental impact factors are integrated.',
            style: TextStyle(color: AppColors.mutedText, fontSize: 12),
          ),
        ],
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
            'Total purchase value',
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
                  color: lightGreen,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.auto_graph, color: forest, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  prediction.displayMessage,
                  style: const TextStyle(
                    color: forest,
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _summaryRow(
            'Predicted wears (30 days)',
            '${prediction.predictedWears}',
          ),
          const Divider(),
          _summaryRow(
            'Current vs predicted CPW',
            '₹${prediction.currentCostPerWear.toStringAsFixed(0)} → '
                '₹${prediction.predictedCostPerWear30Days.toStringAsFixed(0)}',
          ),
          if (_remotePredictions.isNotEmpty) ...[
            const Divider(),
            Text(
              'Tracked items (${_remotePredictions.length})',
              style: const TextStyle(
                color: forest,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            ..._remotePredictions.take(3).map((itemPred) {
              final itemName = itemPred.clothingItem?.name ?? 'Wardrobe Item';
              final tier = itemPred.utilizationTier;
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tier != null && tier.isNotEmpty
                            ? '$itemName • $tier'
                            : itemName,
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
                        color: forest,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (widget.isAuthenticated && widget.apiClient != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _generatingForecast ? null : _generateRemoteForecast,
                icon: _generatingForecast
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: forest,
                        ),
                      )
                    : const Icon(Icons.auto_graph, size: 17),
                label: const Text('Refresh Forecast'),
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
              color: forest,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(String message) {
    return AppEmptyState(
      icon: Icons.eco_outlined,
      title: 'No data yet',
      message: message,
    );
  }

  Widget _buildSmartInsights() {
    if (_wardrobe.isEmpty) {
      return _emptyCard('Add clothes to receive sustainability insights.');
    }

    final neverWorn = _wardrobe.where((item) {
      return ((item['wearCount'] as num?)?.toInt() ?? 0) == 0;
    }).toList();

    final lowWorn = _wardrobe.where((item) {
      final count = (item['wearCount'] as num?)?.toInt() ?? 0;
      return count > 0 && count <= 2;
    }).toList();

    final insights = <Map<String, String>>[];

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
            '${neverWorn.length} item(s) have never been worn ($previewNames$extra). Try styling them before buying anything new.',
        'icon': 'unused',
      });
    }

    if (lowWorn.isNotEmpty) {
      final lowNames = lowWorn
          .take(2)
          .map((e) => e['name']?.toString() ?? 'Item')
          .join(', ');
      insights.add({
        'title': 'Smart rewear suggestion',
        'message':
            '${lowWorn.length} item(s) have only 1–2 wears ($lowNames). Include them in your next Discover outfit.',
        'icon': 'reuse',
      });
    }

    final totalItems = _wardrobe.length;
    final usedItems = totalItems - neverWorn.length;
    final utilisation = (usedItems / totalItems) * 100;

    insights.add({
      'title': 'Wardrobe utilisation',
      'message':
          'You have used $usedItems out of $totalItems items (${utilisation.toStringAsFixed(1)}%).',
      'icon': 'score',
    });

    return EditorialCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: insights.asMap().entries.map((entry) {
          final insight = entry.value;
          final isLast = entry.key == insights.length - 1;
          final (IconData icon, Color tint) = switch (insight['icon']) {
            'unused' => (Icons.notifications_active_outlined, AppColors.warning),
            'reuse' => (Icons.recycling, forest),
            _ => (Icons.eco_outlined, forest),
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
                        : lightGreen,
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
                          fontWeight: FontWeight.bold,
                          color: forest,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        insight['message']!,
                        style: const TextStyle(
                          color: AppColors.ink,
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
