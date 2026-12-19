import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'services/api_client.dart';
import 'services/local_wardrobe_storage.dart';
import 'services/offline_sync_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'theme/app_typography.dart';
import 'widgets/garment_image.dart';
import 'widgets/rewear_components.dart';
import 'widgets/ui_feedback.dart';

class DailyWearPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final int syncVersion;
  final FutureOr<void> Function()? onWearLogged;
  final Future<void> Function()? onSessionExpired;

  const DailyWearPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
    this.syncVersion = 0,
    this.onWearLogged,
    this.onSessionExpired,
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
  void didUpdateWidget(covariant DailyWearPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.syncVersion != oldWidget.syncVersion ||
        widget.isAuthenticated != oldWidget.isAuthenticated) {
      _loadWardrobeAndTodayLog();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadWardrobeAndTodayLog() async {
    try {
      var items = await LocalWardrobeStorage.loadWardrobe();

      if (widget.isAuthenticated && widget.apiClient != null) {
        try {
          final report = await OfflineSyncService.instance.syncAll(
            widget.apiClient!,
            onUnauthorized: widget.onSessionExpired,
          );
          items = await LocalWardrobeStorage.loadWardrobe();
          if (!report.pausedDueToAuth) {
            final remoteItems = await widget.apiClient!.getWardrobe(limit: 100);
            items = await OfflineSyncService.instance.mergeRemoteWardrobe(
              remoteItems,
              items,
            );
            await LocalWardrobeStorage.saveWardrobe(items);

            final wearLogs = await widget.apiClient!.getWearLogs(limit: 200);
            await LocalWardrobeStorage.syncDailyLogsFromWearLogs(
              wearLogs,
              wardrobeItems: items,
            );
          }
        } on ApiException catch (e) {
          if (e.isUnauthorized) {
            await widget.onSessionExpired?.call();
          } else {
            debugPrint('DailyWearPage remote load skipped while offline: $e');
          }
        } catch (e) {
          debugPrint('DailyWearPage sync skipped while offline: $e');
        }
      }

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
          if (e is ApiException && e.isUnauthorized) {
            await widget.onSessionExpired?.call();
          }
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

      await widget.onWearLogged?.call();

      if (!mounted) return;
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
    return SafeSplashScope(
      child: Scaffold(
        backgroundColor: AppColors.warmIvory,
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
      ),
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
      color: AppColors.deepForest,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        children: [
          EditorialCard(
            padding: const EdgeInsets.all(20),
            borderRadius: 22,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.sageSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.calendar_today_outlined,
                        color: AppColors.deepForest,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'What did you wear today?',
                            style: AppTypography.sectionHeading(
                              color: AppColors.charcoal,
                              fontSize: 22,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Tap garments below to log what you wore today.',
                            style: AppTypography.body(
                              color: AppColors.mutedText,
                              fontSize: 13,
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
                      child: HeroMetricPill(
                        lightSurface: true,
                        value: '${_wornToday.length}',
                        label: 'Logged Today',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: HeroMetricPill(
                        lightSurface: true,
                        value: '$_weeklyTotalLogs',
                        label: 'Logs (7 Days)',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: HeroMetricPill(
                        lightSurface: true,
                        value: '$_weeklyUniqueItems',
                        label: 'Unique (7 Days)',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          LuxurySearchBar(
            controller: _searchController,
            hintText: 'Filter garments by name or category...',
            onChanged: (v) => setState(() => _searchQuery = v),
          ),
          const SizedBox(height: 20),

          AppSectionHeader(
            kicker: 'Today\'s Selection',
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

          const SizedBox(height: 24),

          const AppSectionHeader(
            kicker: 'Timeline',
            title: 'Daily Wear History',
            subtitle: 'Recent logged days',
          ),
          const SizedBox(height: 12),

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
                  vertical: 13,
                ),
                borderRadius: 16,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.sageSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.calendar_today_outlined,
                        color: AppColors.deepForest,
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
                            style: AppTypography.cardTitle(
                              color: AppColors.charcoal,
                              fontSize: 14.5,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            names,
                            style: AppTypography.body(
                              color: AppColors.mutedText,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    EditorialPillBadge(
                      label: '${ids.length} item${ids.length == 1 ? '' : 's'}',
                      backgroundColor: AppColors.warmIvory,
                      foregroundColor: AppColors.charcoal,
                      borderColor: AppColors.border,
                    ),
                  ],
                ),
              );
            }),

          const SizedBox(height: 12),
          const AppStatusBanner(
            kind: FeedbackKind.info,
            message:
                'Track your daily outfits to see your most-worn and least-worn wardrobe pieces.',
          ),
          const SizedBox(height: 16),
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
      borderRadius: 18,
      borderColor: isWorn ? AppColors.sageBorder : AppColors.border,
      color: isWorn ? AppColors.sageSoft : AppColors.white,
      child: Row(
        children: [
          GarmentImage(
            itemId: itemId,
            apiClient: widget.apiClient,
            imageBase64: imageBase64,
            imageUrl: imageUrl,
            width: 58,
            height: 64,
            borderRadius: 13,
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
                  style: AppTypography.cardTitle(
                    color: AppColors.charcoal,
                    fontSize: 15.5,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${item['category'] ?? 'Uncategorised'} • Worn $wearCount times',
                  style: AppTypography.body(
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
                      color: AppColors.deepForest,
                    ),
                  ),
                )
              : ElevatedButton(
                  onPressed: isWorn ? null : () => _markAsWorn(item),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(106, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    backgroundColor: AppColors.deepForest,
                    foregroundColor: AppColors.white,
                    disabledBackgroundColor: AppColors.softBeige,
                    disabledForegroundColor: AppColors.deepForest,
                  ),
                  child: Text(isWorn ? 'Logged ✓' : 'Mark Worn'),
                ),
        ],
      ),
    );
  }
}
