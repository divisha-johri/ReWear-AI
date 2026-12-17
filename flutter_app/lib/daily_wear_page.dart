// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'services/api_client.dart';
import 'services/local_wardrobe_storage.dart';
import 'services/offline_sync_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/garment_image.dart';
import 'widgets/ui_feedback.dart';

const Color _forest = AppColors.forest;
const Color _cream = AppColors.cream;
const Color _lightGreen = AppColors.lightGreen;

class DailyWearPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;

  const DailyWearPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
  });

  @override
  State<DailyWearPage> createState() => _DailyWearPageState();
}

class _DailyWearPageState extends State<DailyWearPage> {
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _clothes = [];
  Map<String, List<String>> _allDailyLogs = {};

  final Set<String> _loggingIds = <String>{};
  final Set<String> _wornToday = <String>{};

  String _searchQuery = '';
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadWardrobeAndTodayLog();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // Load the same wardrobe saved by main.dart plus daily history.
  Future<void> _loadWardrobeAndTodayLog() async {
    try {
      if (widget.isAuthenticated && widget.apiClient != null) {
        try {
          await OfflineSyncService.instance.syncAll(widget.apiClient!);
        } catch (e) {
          debugPrint('DailyWearPage sync skipped while offline: $e');
        }
      }

      final items = await LocalWardrobeStorage.loadWardrobe();
      final savedToday = await LocalWardrobeStorage.loadWornIdsForDate();
      final allLogs = await LocalWardrobeStorage.loadAllDailyLogs();

      if (!mounted) return;

      setState(() {
        _clothes = items;
        _allDailyLogs = allLogs;

        _wornToday
          ..clear()
          ..addAll(savedToday);

        _isLoading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _error = 'Could not load your saved wardrobe: $error';
        _isLoading = false;
      });
    }
  }

  // Mark a clothing item as worn.
  Future<void> _markAsWorn(Map<String, dynamic> item) async {
    final itemId = item['id']?.toString() ?? '';

    if (itemId.isEmpty ||
        _wornToday.contains(itemId) ||
        _loggingIds.contains(itemId)) {
      return;
    }

    setState(() {
      _loggingIds.add(itemId);
    });

    try {
      final result = await LocalWardrobeStorage.logItemsWornToday([itemId]);

      final exists = result.wardrobe.any(
        (clothing) => clothing['id']?.toString() == itemId,
      );
      if (!exists) {
        throw Exception(
          'This clothing item is no longer in your wardrobe.',
        );
      }

      if (widget.isAuthenticated &&
          widget.apiClient != null &&
          !OfflineSyncService.isTemporaryLocalId(itemId)) {
        try {
          await widget.apiClient!.createWearLog(clothingItemId: itemId);
        } catch (e) {
          debugPrint('Backend wear log failed, queueing offline: $e');
          if (OfflineSyncService.isTransientFailure(e) ||
              (e is ApiException && e.isUnauthorized) ||
              e is! ApiException) {
            await OfflineSyncService.instance.enqueueWearLogCreate(
              clothingItemId: itemId,
            );
          }
        }
      } else {
        await OfflineSyncService.instance.enqueueWearLogCreate(
          clothingItemId: itemId,
        );
      }

      final allLogs = await LocalWardrobeStorage.loadAllDailyLogs();

      if (!mounted) return;

      setState(() {
        _clothes = result.wardrobe;
        _allDailyLogs = allLogs;
        _wornToday
          ..clear()
          ..addAll(result.wornTodayIds);
      });

      AppFeedback.showSuccess(
        context,
        '${item['name'] ?? 'Item'} marked as worn!',
      );
    } catch (error) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not log wear: $error');
    } finally {
      if (mounted) {
        setState(() {
          _loggingIds.remove(itemId);
        });
      }
    }
  }

  String _dateKey(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  List<String> get _last7DayKeys {
    final today = DateTime.now();
    return List.generate(7, (index) {
      final d = DateTime(today.year, today.month, today.day)
          .subtract(Duration(days: index));
      return _dateKey(d);
    });
  }

  int get _weeklyTotalLogs {
    return _last7DayKeys.fold<int>(
      0,
      (sum, key) => sum + (_allDailyLogs[key]?.length ?? 0),
    );
  }

  int get _weeklyUniqueItems {
    final unique = <String>{};
    for (final key in _last7DayKeys) {
      unique.addAll(_allDailyLogs[key] ?? const []);
    }
    return unique.length;
  }

  String _itemNameForId(String id) {
    for (final item in _clothes) {
      if (item['id']?.toString() == id) {
        return item['name']?.toString() ?? 'Item';
      }
    }
    return 'Removed item';
  }

  String _formatHistoryDate(String key) {
    final todayKey = _dateKey(DateTime.now());
    final yesterdayKey = _dateKey(
      DateTime.now().subtract(const Duration(days: 1)),
    );
    if (key == todayKey) return 'Today ($key)';
    if (key == yesterdayKey) return 'Yesterday ($key)';
    return key;
  }

  Future<void> _retry() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    await _loadWardrobeAndTodayLog();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _cream,
      appBar: AppBar(
        title: const Text('Daily Wear Log'),
        actions: [
          IconButton(
            onPressed: _retry,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh log',
          ),
        ],
      ),
      body: ResponsiveBody(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const AppLoadingState(message: 'Loading your daily wear log...');
    }

    if (_error != null) {
      return AppErrorState(
        title: 'Unable to load wardrobe',
        message: _error!,
        onRetry: _retry,
      );
    }

    if (_clothes.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: AppEmptyState(
            icon: Icons.checkroom_outlined,
            title: 'Your wardrobe is empty',
            message:
                'Your wardrobe is empty. Add clothes in the Wardrobe tab first.',
          ),
        ),
      );
    }

    final normalizedQuery = _searchQuery.trim().toLowerCase();
    final filteredClothes = _clothes.where((item) {
      if (normalizedQuery.isEmpty) return true;
      final name = (item['name']?.toString() ?? '').toLowerCase();
      final category = (item['category']?.toString() ?? '').toLowerCase();
      return name.contains(normalizedQuery) || category.contains(normalizedQuery);
    }).toList();

    final historyDates = _allDailyLogs.entries
        .where((e) => e.value.isNotEmpty)
        .map((e) => e.key)
        .toList()
      ..sort((a, b) => b.compareTo(a));

    return RefreshIndicator(
      onRefresh: _loadWardrobeAndTodayLog,
      color: _forest,
      child: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [_forest, AppColors.forestDeep],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(22),
              boxShadow: [
                BoxShadow(
                  color: _forest.withValues(alpha: 0.18),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.eco_outlined,
                        color: _cream,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'What did you wear today?',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Tap garments below to build your reuse streak.',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _summaryPill(
                        '${_wornToday.length}',
                        'Logged Today',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _summaryPill(
                        '$_weeklyTotalLogs',
                        'Logs (7 Days)',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _summaryPill(
                        '$_weeklyUniqueItems',
                        'Unique (7 Days)',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          TextField(
            controller: _searchController,
            onChanged: (v) => setState(() => _searchQuery = v),
            decoration: InputDecoration(
              hintText: 'Filter garments by name or category...',
              prefixIcon: const Icon(Icons.search, color: _forest),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                      icon: const Icon(Icons.close),
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 18),

          AppSectionHeader(
            title: 'Your Wardrobe',
            subtitle: '${filteredClothes.length} item(s)',
          ),
          const SizedBox(height: 12),

          if (filteredClothes.isEmpty)
            const AppEmptyState(
              icon: Icons.search_off,
              title: 'No matching garments',
              message: 'Clear your filter to view all wardrobe items.',
            )
          else
            ...filteredClothes.map(_buildClothingTile),

          const SizedBox(height: 22),

          const AppSectionHeader(
            title: 'Daily Wear History',
            subtitle: 'Recent logged days',
          ),
          const SizedBox(height: 10),

          if (historyDates.isEmpty)
            const AppEmptyState(
              icon: Icons.calendar_today_outlined,
              title: 'No wear history recorded yet',
              message:
                  'Mark items above to start building your reuse history.',
            )
          else
            ...historyDates.take(7).map((dateKey) {
              final ids = _allDailyLogs[dateKey] ?? const [];
              final names = ids.map(_itemNameForId).join(', ');
              return EditorialCard(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: _lightGreen,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.calendar_today_outlined,
                        color: _forest,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _formatHistoryDate(dateKey),
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: _forest,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            names,
                            style: const TextStyle(
                              color: AppColors.mutedText,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.sand,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '${ids.length} item${ids.length == 1 ? '' : 's'}',
                        style: const TextStyle(
                          color: _forest,
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),

          const SizedBox(height: 12),
          const AppStatusBanner(
            kind: FeedbackKind.info,
            message:
                'Rewearing your existing clothes lowers cost-per-wear and helps curb unnecessary fashion waste.',
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _summaryPill(String value, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 19,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClothingTile(Map<String, dynamic> item) {
    final itemId = item['id']?.toString() ?? '';
    final isWorn = _wornToday.contains(itemId);
    final isLogging = _loggingIds.contains(itemId);
    final imageBase64 = item['imageBase64']?.toString() ?? '';
    final imageUrl =
        item['imageUrl']?.toString() ?? item['image_url']?.toString() ?? '';
    final wearCount = (item['wearCount'] as num?)?.toInt() ?? 0;

    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      borderColor: isWorn ? AppColors.sage.withValues(alpha: 0.6) : null,
      color: isWorn ? AppColors.successBg.withValues(alpha: 0.45) : Colors.white,
      child: Row(
        children: [
          GarmentImage(
            itemId: itemId,
            apiClient: widget.apiClient,
            imageBase64: imageBase64,
            imageUrl: imageUrl,
            width: 58,
            height: 58,
            borderRadius: 12,
            iconSize: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item['name']?.toString() ?? 'Unnamed item',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: _forest,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${item['category'] ?? 'Uncategorised'} • Worn $wearCount times',
                  style: const TextStyle(
                    color: AppColors.mutedText,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          isLogging
              ? const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18),
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: _forest,
                    ),
                  ),
                )
              : ElevatedButton(
                  onPressed: isWorn ? null : () => _markAsWorn(item),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(102, 42),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    backgroundColor: _forest,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppColors.lightGreen,
                    disabledForegroundColor: _forest,
                  ),
                  child: Text(isWorn ? 'Logged ✓' : 'Mark Worn'),
                ),
        ],
      ),
    );
  }
}
