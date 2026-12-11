import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const Color forest = Color(0xFF244C3A);
const Color cream = Color(0xFFFFF7EA);
const Color lightGreen = Color(0xFFE7EFE8);

enum DashboardPeriod {
  daily,
  weekly,
  monthly,
}

class SustainabilityDashboardPage extends StatefulWidget {
  const SustainabilityDashboardPage({super.key});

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

  @override
  void initState() {
    super.initState();
    _loadDashboard();
  }

  // Format date as YYYY-MM-DD.
  String _dateKey(DateTime date) {
    final year = date.year.toString();
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');

    return '$year-$month-$day';
  }

  // Load actual wardrobe and daily wear records.
  Future<void> _loadDashboard() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      final savedWardrobe = prefs.getString('wardrobe_clothes');

      final List<dynamic> decodedWardrobe =
          savedWardrobe == null
              ? <dynamic>[]
              : jsonDecode(savedWardrobe) as List<dynamic>;

      final wardrobe = decodedWardrobe.map((item) {
        return Map<String, dynamic>.from(item as Map);
      }).toList();

      final logs = <String, List<String>>{};

      for (final key in prefs.getKeys()) {
        if (key.startsWith('worn_items_')) {
          final date = key.substring('worn_items_'.length);

          final savedIds = prefs.getStringList(key);

          if (savedIds != null) {
            logs[date] = savedIds;
          }
        }
      }

      if (!mounted) return;

      setState(() {
        _wardrobe = wardrobe;
        _dailyLogs = logs;
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  // Get dates according to selected period.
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

  // Total wear logs in selected period.
  int get _periodWearLogs {
    return _periodDates.fold<int>(
      0,
      (total, date) {
        return total + (_dailyLogs[date]?.length ?? 0);
      },
    );
  }

  // Unique clothing items worn in selected period.
  Set<String> get _periodUniqueItems {
    final ids = <String>{};

    for (final date in _periodDates) {
      ids.addAll(_dailyLogs[date] ?? []);
    }

    return ids;
  }

  // Total lifetime wears from wardrobe.
  int get _totalLifetimeWears {
    return _wardrobe.fold<int>(
      0,
      (total, item) {
        return total +
            ((item['wearCount'] as num?)?.toInt() ?? 0);
      },
    );
  }

  // Total purchase value.
  double get _totalPurchaseValue {
    return _wardrobe.fold<double>(
      0,
      (total, item) {
        return total +
            ((item['price'] as num?)?.toDouble() ?? 0);
      },
    );
  }

  // Average cost per wear.
  double get _averageCostPerWear {
    if (_totalLifetimeWears == 0) return 0;

    return _totalPurchaseValue / _totalLifetimeWears;
  }

  // Wardrobe reuse percentage for selected period.
  double get _reusePercentage {
    if (_wardrobe.isEmpty) return 0;

    return (_periodUniqueItems.length /
            _wardrobe.length *
            100)
        .clamp(0, 100)
        .toDouble();
  }

  // Sort wardrobe by wear count.
  List<Map<String, dynamic>> get _sortedWardrobe {
    final items = _wardrobe
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    items.sort((a, b) {
      final aCount =
          (a['wearCount'] as num?)?.toInt() ?? 0;

      final bCount =
          (b['wearCount'] as num?)?.toInt() ?? 0;

      return bCount.compareTo(aCount);
    });

    return items;
  }

  Map<String, dynamic>? get _mostWorn {
    final items = _sortedWardrobe;

    if (items.isEmpty) return null;

    final count =
        (items.first['wearCount'] as num?)?.toInt() ?? 0;

    if (count == 0) return null;

    return items.first;
  }

  Map<String, dynamic>? get _leastWorn {
    final items = _sortedWardrobe;

    if (items.isEmpty) return null;

    return items.last;
  }

  // Daily activity chart values.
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

  // Category counts.
  Map<String, int> get _categoryCounts {
    final counts = <String, int>{};

    for (final item in _wardrobe) {
      final category =
          item['category']?.toString() ?? 'Other';

      counts[category] = (counts[category] ?? 0) + 1;
    }

    return counts;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: cream,
      appBar: AppBar(
        title: const Text(
          'Sustainability Analytics',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: forest,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            onPressed: _loadDashboard,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh dashboard',
          ),
        ],
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(
                color: forest,
              ),
            )
          : _error != null
              ? _buildError()
              : _buildDashboard(),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              Icons.error_outline,
              color: Colors.red,
              size: 45,
            ),
            const SizedBox(height: 12),
            const Text(
              'Could not load dashboard data',
            ),
            const SizedBox(height: 10),
            Text(
              _error!,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _loadDashboard,
              child: const Text('Try Again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDashboard() {
    return RefreshIndicator(
      onRefresh: _loadDashboard,
      color: forest,
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          _buildHeader(),

          const SizedBox(height: 20),

          _buildPeriodSelector(),

          const SizedBox(height: 20),

          _sectionTitle('$_selectedPeriodLabel Overview'),

          const SizedBox(height: 12),

          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 1.4,
            children: [
              _metricCard(
                Icons.checkroom,
                '$_periodWearLogs',
                'Wear Logs',
              ),
              _metricCard(
                Icons.recycling,
                '${_periodUniqueItems.length}',
                'Unique Items Reused',
              ),
              _metricCard(
                Icons.percent,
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

          const SizedBox(height: 25),

          _sectionTitle('Wear Activity'),

          const SizedBox(height: 6),

          Text(
            'Clothing items logged each day during $_selectedPeriodLabel.',
            style: const TextStyle(
              color: Colors.grey,
              fontSize: 12,
            ),
          ),

          const SizedBox(height: 14),

          _buildActivityChart(),

          const SizedBox(height: 25),

          _sectionTitle('Wardrobe Insights'),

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

          const SizedBox(height: 25),

          _sectionTitle('Smart Sustainability Insights'),

          const SizedBox(height: 12),

          _buildSmartInsights(),

          const SizedBox(height: 25),


          _sectionTitle('Category Breakdown'),

          const SizedBox(height: 12),

          _buildCategoryBreakdown(),

          const SizedBox(height: 25),

          _sectionTitle('Sustainability Impact'),

          const SizedBox(height: 12),

          _buildImpactCard(),

          const SizedBox(height: 25),

          _sectionTitle('Complete Wardrobe Summary'),

          const SizedBox(height: 12),

          _buildWardrobeSummary(),

          const SizedBox(height: 25),

          const Text(
            'ReWear AI • Wear more. Waste less.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.grey,
              fontSize: 12,
              fontStyle: FontStyle.italic,
            ),
          ),

          const SizedBox(height: 20),
        ],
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
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: forest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.eco,
            color: Colors.white,
            size: 35,
          ),
          SizedBox(height: 12),
          Text(
            'Your Fashion Footprint',
            style: TextStyle(
              color: Colors.white,
              fontSize: 23,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 7),
          Text(
            'Track your clothing habits, reuse more and make informed fashion choices.',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeriodSelector() {
    return Wrap(
      spacing: 8,
      children: [
        _periodChip(
          'Today',
          DashboardPeriod.daily,
        ),
        _periodChip(
          '7 Days',
          DashboardPeriod.weekly,
        ),
        _periodChip(
          '30 Days',
          DashboardPeriod.monthly,
        ),
      ],
    );
  }

  Widget _periodChip(
    String label,
    DashboardPeriod period,
  ) {
    return ChoiceChip(
      label: Text(label),
      selected: _selectedPeriod == period,
      selectedColor: lightGreen,
      labelStyle: TextStyle(
        color: _selectedPeriod == period
            ? forest
            : Colors.black87,
        fontWeight: FontWeight.w600,
      ),
      onSelected: (_) {
        setState(() {
          _selectedPeriod = period;
        });
      },
    );
  }

  Widget _metricCard(
    IconData icon,
    String value,
    String label,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            color: forest,
            size: 25,
          ),
          const SizedBox(height: 9),
          Text(
            value,
            style: const TextStyle(
              color: forest,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.grey,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        color: forest,
        fontWeight: FontWeight.bold,
        fontSize: 19,
      ),
    );
  }

  Widget _buildActivityChart() {
    final values = _chartValues;

    final maxValue = values.fold<int>(
      0,
      (maximum, value) =>
          value > maximum ? value : maximum,
    );

    if (maxValue == 0) {
      return Container(
        padding: const EdgeInsets.all(25),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Column(
          children: [
            Icon(
              Icons.bar_chart,
              size: 42,
              color: forest,
            ),
            SizedBox(height: 8),
            Text(
              'No wear activity recorded yet.',
              style: TextStyle(color: Colors.grey),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: SizedBox(
        height: 190,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: List.generate(values.length, (index) {
            final value = values[index];

            final barHeight = value == 0
                ? 3.0
                : 110.0 * value / maxValue;

            final date = _periodDates[index];

            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 2,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      '$value',
                      style: const TextStyle(
                        fontSize: 10,
                        color: forest,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: barHeight,
                      decoration: BoxDecoration(
                        color: forest,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      _periodDateLabel(date),
                      style: const TextStyle(
                        fontSize: 9,
                        color: Colors.grey,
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

    final wearCount =
        (item?['wearCount'] as num?)?.toInt() ?? 0;

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: lightGreen,
            child: Icon(
              icon,
              color: forest,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: forest,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item == null
                      ? emptyMessage
                      : '$name • $wearCount wears',
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 12,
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

    if (counts.isEmpty) {
      return _emptyCard(
        'Your wardrobe is empty. Add clothes to see your breakdown.',
      );
    }

    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: counts.entries.map((entry) {
          final percentage =
              entry.value / _wardrobe.length;

          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment:
                      MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      entry.key,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text('${entry.value} items'),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: percentage,
                  minHeight: 9,
                  borderRadius: BorderRadius.circular(10),
                  backgroundColor: Colors.grey.shade200,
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
        borderRadius: BorderRadius.circular(16),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.eco_outlined,
            color: forest,
            size: 35,
          ),
          SizedBox(height: 12),
          Text(
            'Reuse is a sustainable choice',
            style: TextStyle(
              color: forest,
              fontWeight: FontWeight.bold,
              fontSize: 17,
            ),
          ),
          SizedBox(height: 8),
          Text(
            'Keep using the clothes you already own. Your reuse activity helps build your sustainability record.',
            style: TextStyle(
              color: Colors.black87,
              fontSize: 13,
            ),
          ),
          SizedBox(height: 12),
          Text(
            'CO₂ savings will be displayed once verified environmental impact factors are integrated.',
            style: TextStyle(
              color: Colors.black54,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWardrobeSummary() {
    final totalItems = _wardrobe.length;

    final unwornItems = _wardrobe.where((item) {
      return ((item['wearCount'] as num?)?.toInt() ?? 0) == 0;
    }).length;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          _summaryRow(
            'Total clothing items',
            '$totalItems',
          ),
          const Divider(),
          _summaryRow(
            'Total lifetime wears',
            '$_totalLifetimeWears',
          ),
          const Divider(),
          _summaryRow(
            'Never-worn items',
            '$unwornItems',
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

  Widget _summaryRow(
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: forest,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(String message) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        message,
        style: const TextStyle(
          color: Colors.black54,
        ),
      ),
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
    insights.add({
      'title': 'Unused clothing alert',
      'message':
          '${neverWorn.length} items have never been worn. Try styling them before buying anything new.',
      'icon': 'unused',
    });
  }

  if (lowWorn.isNotEmpty) {
    insights.add({
      'title': 'Give clothes another chance',
      'message':
          '${lowWorn.length} items have only been worn once or twice. Include them in your next outfit.',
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

  return Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      children: insights.map((insight) {
        IconData icon;

        switch (insight['icon']) {
          case 'unused':
            icon = Icons.notifications_active_outlined;
            break;
          case 'reuse':
            icon = Icons.recycling;
            break;
          default:
            icon = Icons.eco_outlined;
        }

        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: forest, size: 25),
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
                    const SizedBox(height: 5),
                    Text(insight['message']!),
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

} // End of _SustainabilityDashboardPageState
