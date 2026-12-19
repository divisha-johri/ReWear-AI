// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/wardrobe_constants.dart';
import '../daily_wear_page.dart';
import '../models/user_profile.dart';
import '../services/api_client.dart';
import '../services/local_wardrobe_storage.dart';
import '../sustainability_dashboard_page.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../virtual_try_on_page.dart';
import '../widgets/garment_image.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';
import 'purchase_check_page.dart';

class HomePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final int reusedItems;
  final List<String>? todayWearIds;
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final VoidCallback? onOpenAuth;
  final VoidCallback? onOpenProfile;
  final VoidCallback onManageWardrobe;
  final VoidCallback onDiscover;
  final VoidCallback? onOpenDailyWear;
  final VoidCallback? onOpenPurchaseCheck;
  final Future<void> Function()? onSessionExpired;
  final Future<void> Function() onRefreshWardrobe;

  const HomePage({
    super.key,
    required this.clothes,
    required this.reusedItems,
    this.todayWearIds,
    this.currentUser,
    this.apiClient,
    this.onOpenAuth,
    this.onOpenProfile,
    required this.onManageWardrobe,
    required this.onDiscover,
    this.onOpenDailyWear,
    this.onOpenPurchaseCheck,
    this.onSessionExpired,
    required this.onRefreshWardrobe,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<String> _todayWearIds = [];
  bool _loadingToday = true;

  @override
  void initState() {
    super.initState();
    if (widget.todayWearIds != null) {
      _todayWearIds = List<String>.from(widget.todayWearIds!);
      _loadingToday = false;
    } else {
      _loadTodayWearLog();
    }
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.todayWearIds != null &&
        widget.todayWearIds != oldWidget.todayWearIds) {
      _todayWearIds = List<String>.from(widget.todayWearIds!);
      _loadingToday = false;
    }
  }

  Future<void> _loadTodayWearLog() async {
    try {
      final ids = await LocalWardrobeStorage.loadWornIdsForDate();
      if (!mounted) return;
      setState(() {
        _todayWearIds = ids;
        _loadingToday = false;
      });
    } catch (e) {
      debugPrint('Could not load today\'s wear log: $e');
      if (!mounted) return;
      setState(() => _loadingToday = false);
    }
  }

  Future<void> _openDailyWearPage() async {
    if (widget.onOpenDailyWear != null) {
      widget.onOpenDailyWear!();
      return;
    }
    await Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => DailyWearPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
          onSessionExpired: widget.onSessionExpired,
        ),
      ),
    );
    await widget.onRefreshWardrobe();
    await _loadTodayWearLog();
  }

  void _openPurchaseCheck() {
    if (widget.onOpenPurchaseCheck != null) {
      widget.onOpenPurchaseCheck!();
      return;
    }
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => PurchaseCheckPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
          onSessionExpired: widget.onSessionExpired,
        ),
      ),
    );
  }

  void _openVirtualTryOn() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => VirtualTryOnPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
          onSessionExpired: widget.onSessionExpired,
        ),
      ),
    );
  }

  void _openWardrobeAnalytics() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => WardrobeAnalyticsPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
          onSessionExpired: widget.onSessionExpired,
        ),
      ),
    );
  }

  Map<String, int> _buildCategoryBreakdown(List<Map<String, dynamic>> items) {
    final counts = <String, int>{
      for (final bucket in clothingCategories) bucket: 0,
    };
    for (final item in items) {
      final bucket = categoryFilterBucket(item['category']?.toString());
      counts[bucket] = (counts[bucket] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, dynamic>? _leastWornGarment(List<Map<String, dynamic>> items) {
    if (items.isEmpty) return null;
    final sorted = List<Map<String, dynamic>>.from(items)
      ..sort((a, b) {
        final aCount = (a['wearCount'] as num?)?.toInt() ?? 0;
        final bCount = (b['wearCount'] as num?)?.toInt() ?? 0;
        return aCount.compareTo(bCount);
      });
    return sorted.first;
  }

  String _smartRewearPreviewText(List<Map<String, dynamic>> items) {
    final topPick = _leastWornGarment(items);
    if (topPick == null) {
      return 'Add clothes to unlock curated outfit picks from your own closet.';
    }
    final name = topPick['name']?.toString() ?? 'Item';
    final count = (topPick['wearCount'] as num?)?.toInt() ?? 0;
    return 'Least-worn pick: $name ($count wears). Tap to see outfit ideas & favourites.';
  }

  @override
  Widget build(BuildContext context) {
    final clothes = widget.clothes;
    final totalWears = clothes.fold<int>(
      0,
      (sum, item) => sum + ((item['wearCount'] as num?)?.toInt() ?? 0),
    );
    final wornCount = clothes.where((item) {
      return ((item['wearCount'] as num?)?.toInt() ?? 0) >= 1;
    }).length;
    final wardrobeUsedPct =
        clothes.isEmpty ? 0.0 : (wornCount / clothes.length) * 100;
    final uniqueTodayIds = _todayWearIds.toSet();
    final uniqueItemsWornToday = uniqueTodayIds.length;
    final todayItems = clothes
        .where((item) => uniqueTodayIds.contains(item['id']?.toString()))
        .toList();
    final leastWorn = _leastWornGarment(clothes);

    return ResponsiveBody(
      child: RefreshIndicator(
        onRefresh: widget.onRefreshWardrobe,
        color: AppColors.deepForest,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // LUXURY EDITORIAL HEADER BAR
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: AppColors.deepForest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.checkroom_outlined,
                            color: AppColors.warmIvory,
                            size: 19,
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'REWEAR',
                                style: AppTypography.sectionHeading(
                                  color: AppColors.charcoal,
                                  fontSize: 20,
                                ).copyWith(letterSpacing: 2.8, height: 1.05),
                              ),
                              Text(
                                'AI Wardrobe Atelier',
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.editorialAccent(
                                  color: AppColors.olive,
                                  fontSize: 13.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _headerActionPill(
                    icon: widget.currentUser == null
                        ? Icons.person_outline
                        : Icons.verified_user_outlined,
                    label: widget.currentUser == null ? 'Sign In' : 'Synced',
                    onTap: widget.onOpenAuth,
                  ),
                  if (widget.onOpenProfile != null) ...[
                    const SizedBox(width: 8),
                    _headerActionPill(
                      icon: Icons.tune_rounded,
                      label: 'Profile',
                      onTap: widget.onOpenProfile,
                      accent: true,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 24),

              // PERSONALIZED EDITORIAL HEADLINE
              Text(
                widget.currentUser == null
                    ? 'Hello, Fashion Lover'
                    : 'Hello, ${widget.currentUser!.displayName}',
                style: AppTypography.label(
                  color: AppColors.olive,
                  fontSize: 12,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Your wardrobe, reimagined.',
                style: AppTypography.mainHeading(
                  color: AppColors.charcoal,
                  fontSize: 32,
                ),
              ),
              const SizedBox(height: 18),

              // EDITORIAL HERO CARD WITH STUDIO FASHION IMAGERY
              EditorialCard(
                padding: const EdgeInsets.all(16),
                borderRadius: 22,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const EditorialPhotoCard(
                      assetPath: 'assets/images/hero_editorial.jpg',
                      height: 164,
                      borderRadius: 16,
                      overlayBadge: EditorialPillBadge(
                        icon: Icons.auto_awesome,
                        label: 'CURATED CAPSULE',
                        backgroundColor: AppColors.white,
                        foregroundColor: AppColors.deepForest,
                        borderColor: AppColors.border,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      "Today's Wardrobe Summary",
                      style: AppTypography.sectionHeading(
                        color: AppColors.charcoal,
                        fontSize: 22,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Track daily outfits and keep your favorite pieces in rotation.',
                      style: AppTypography.body(
                        color: AppColors.mutedText,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_loadingToday)
                      const Padding(
                        padding: EdgeInsets.all(14),
                        child: Center(
                          child: CircularProgressIndicator(
                            color: AppColors.deepForest,
                          ),
                        ),
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: HeroMetricPill(
                              lightSurface: true,
                              icon: Icons.checkroom_outlined,
                              value: uniqueItemsWornToday.toString(),
                              label: 'Items Worn Today',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: HeroMetricPill(
                              lightSurface: true,
                              icon: Icons.calendar_today_outlined,
                              value: _todayWearIds.length.toString(),
                              label: 'Wear Logs Today',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: HeroMetricPill(
                              lightSurface: true,
                              icon: Icons.pie_chart_outline,
                              value: '${wardrobeUsedPct.toStringAsFixed(0)}%',
                              label: 'Wardrobe Used',
                            ),
                          ),
                        ],
                      ),

                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.warmIvory,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: todayItems.isEmpty
                          ? Row(
                              children: [
                                const Icon(
                                  Icons.wb_sunny_outlined,
                                  color: AppColors.olive,
                                  size: 18,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'Today\'s Edit: No garments logged yet today.',
                                    style: AppTypography.body(
                                      color: AppColors.charcoal,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                SizedBox(
                                  height: 36,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: todayItems.take(3).map((item) {
                                      return Padding(
                                        padding:
                                            const EdgeInsets.only(right: 6),
                                        child: GarmentImage(
                                          itemId: item['id']?.toString(),
                                          apiClient: widget.apiClient,
                                          imageBase64:
                                              item['imageBase64']?.toString() ??
                                                  '',
                                          imageUrl:
                                              item['imageUrl']?.toString() ??
                                                  item['image_url']
                                                      ?.toString() ??
                                                  '',
                                          width: 34,
                                          height: 34,
                                          borderRadius: 9,
                                          iconSize: 16,
                                        ),
                                      );
                                    }).toList(),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Today\'s Edit: ${todayItems.map((e) => e['name'] ?? 'Item').take(2).join(', ')}'
                                    '${todayItems.length > 2 ? ' +${todayItems.length - 2}' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.cardTitle(
                                      color: AppColors.charcoal,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 16),
                    LuxuryPrimaryButton(
                      icon: Icons.checkroom_outlined,
                      label: "Log Today's Wear",
                      onPressed: () => _openDailyWearPage(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),

              // RECOMMENDED OUTFIT SPOTLIGHT
              EditorialCard(
                color: AppColors.white,
                borderColor: AppColors.sageBorder,
                padding: const EdgeInsets.all(18),
                borderRadius: 20,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const EditorialPillBadge(
                          label: 'SMART REWEAR',
                          icon: Icons.auto_awesome,
                          backgroundColor: AppColors.sageSoft,
                          foregroundColor: AppColors.deepForest,
                          borderColor: AppColors.sageBorder,
                        ),
                        if (leastWorn != null)
                          EditorialPillBadge(
                            label:
                                '${(leastWorn['wearCount'] as num?)?.toInt() ?? 0} wears',
                            backgroundColor: AppColors.warmIvory,
                            foregroundColor: AppColors.charcoal,
                            borderColor: AppColors.border,
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (leastWorn != null) ...[
                          GarmentImage(
                            itemId: leastWorn['id']?.toString(),
                            apiClient: widget.apiClient,
                            imageBase64:
                                leastWorn['imageBase64']?.toString() ?? '',
                            imageUrl: leastWorn['imageUrl']?.toString() ??
                                leastWorn['image_url']?.toString() ??
                                '',
                            width: 68,
                            height: 80,
                            borderRadius: 14,
                            iconSize: 26,
                          ),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Recommended Styling Pick',
                                style: AppTypography.sectionHeading(
                                  color: AppColors.charcoal,
                                  fontSize: 20,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _smartRewearPreviewText(clothes),
                                style: AppTypography.body(
                                  color: AppColors.mutedText,
                                  fontSize: 13.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    LuxuryPrimaryButton(
                      label: 'Explore outfits →',
                      onPressed: widget.onDiscover,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 26),

              // QUICK-ACCESS STUDIO TOOLS
              const AppSectionHeader(
                kicker: 'Studio Tools',
                title: 'Quick Tools',
                subtitle: 'Check purchases, preview fits, or log today\'s look',
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _quickActionTile(
                      icon: Icons.shopping_bag_outlined,
                      label: 'Purchase\nCheck',
                      onTap: _openPurchaseCheck,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _quickActionTile(
                      icon: Icons.accessibility_new_rounded,
                      label: 'Virtual\nTry-On',
                      onTap: _openVirtualTryOn,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _quickActionTile(
                      icon: Icons.calendar_today_outlined,
                      label: 'Daily\nWear Log',
                      onTap: () => _openDailyWearPage(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 26),

              // CLOSET METRICS
              const AppSectionHeader(
                kicker: 'Closet Metrics',
                title: 'Your wardrobe at a glance',
                subtitle:
                    'Live summary of your clothing collection and wear activity.',
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cols = constraints.maxWidth >= 680 ? 4 : 2;
                  return GridView.count(
                    crossAxisCount: cols,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: cols == 4 ? 1.25 : 1.38,
                    children: [
                      StatMetricTile(
                        icon: Icons.checkroom_outlined,
                        value: clothes.length.toString(),
                        label: 'Clothing Items',
                      ),
                      StatMetricTile(
                        icon: Icons.calendar_today_outlined,
                        value: widget.reusedItems.toString(),
                        label: 'Wear Logs',
                        accentSage: true,
                      ),
                      StatMetricTile(
                        icon: Icons.repeat_rounded,
                        value: totalWears.toString(),
                        label: 'Total Wears',
                      ),
                      StatMetricTile(
                        icon: Icons.verified_outlined,
                        value: wornCount.toString(),
                        label: 'Items Worn',
                        accentSage: true,
                      ),
                    ],
                  );
                },
              ),
              if (clothes.isNotEmpty) ...[
                const SizedBox(height: 12),
                EditorialCard(
                  padding: const EdgeInsets.all(15),
                  borderRadius: 18,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              'Active Closet Rotation',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.cardTitle(
                                color: AppColors.charcoal,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '$wornCount of ${clothes.length} worn',
                            style: AppTypography.label(
                              color: AppColors.olive,
                              fontSize: 12,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: (wardrobeUsedPct / 100).clamp(0.0, 1.0),
                          minHeight: 7,
                          backgroundColor: AppColors.softBeige,
                          color: AppColors.deepForest,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _buildCategoryBreakdown(clothes)
                            .entries
                            .where((e) => e.value > 0)
                            .map((entry) {
                          return EditorialPillBadge(
                            label: '${entry.key}: ${entry.value}',
                            backgroundColor: AppColors.warmIvory,
                            foregroundColor: AppColors.charcoal,
                            borderColor: AppColors.border,
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),

              LuxurySecondaryButton(
                icon: Icons.checkroom_outlined,
                label: 'Manage My Wardrobe',
                onPressed: widget.onManageWardrobe,
              ),
              const SizedBox(height: 10),
              LuxuryPrimaryButton(
                icon: Icons.analytics_outlined,
                label: 'Wardrobe Analytics',
                onPressed: _openWardrobeAnalytics,
              ),
              const SizedBox(height: 28),

              // RECENTLY ADDED PIECES
              if (clothes.isNotEmpty) ...[
                AppSectionHeader(
                  kicker: 'Latest Pieces',
                  title: 'Recently added',
                  trailing: TextButton(
                    onPressed: widget.onManageWardrobe,
                    child: const Text('View all →'),
                  ),
                ),
                const SizedBox(height: 12),
                ...clothes.reversed.take(3).map((item) {
                  final wearCount = (item['wearCount'] as num?)?.toInt() ?? 0;
                  final price = (item['price'] as num?)?.toDouble() ?? 0;
                  final season = item['season']?.toString() ?? '';
                  final hex =
                      item['dominantHexCode']?.toString() ?? '#E7DED0';

                  return EditorialCard(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    borderRadius: 18,
                    child: Row(
                      children: [
                        GarmentImage(
                          itemId: item['id']?.toString(),
                          apiClient: widget.apiClient,
                          imageBase64: item['imageBase64']?.toString() ?? '',
                          imageUrl: item['imageUrl']?.toString() ??
                              item['image_url']?.toString() ??
                              '',
                          width: 58,
                          height: 66,
                          borderRadius: 13,
                          iconSize: 22,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['name']?.toString() ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.cardTitle(
                                  color: AppColors.charcoal,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: colorFromHexSafe(hex),
                                      shape: BoxShape.circle,
                                      border:
                                          Border.all(color: AppColors.border),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      '${categoryDisplayLabel(item['category']?.toString())} • $wearCount wears',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.body(
                                        color: AppColors.mutedText,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (price > 0)
                          EditorialPillBadge(
                            label: '₹${price.toStringAsFixed(0)}',
                            backgroundColor: AppColors.warmIvory,
                            foregroundColor: AppColors.charcoal,
                            borderColor: AppColors.border,
                          )
                        else if (season.isNotEmpty)
                          EditorialPillBadge(
                            label: season,
                            backgroundColor: AppColors.warmIvory,
                            foregroundColor: AppColors.charcoal,
                            borderColor: AppColors.border,
                          ),
                      ],
                    ),
                  );
                }),
              ] else
                AppEmptyState(
                  icon: Icons.checkroom_outlined,
                  title: 'Start your digital wardrobe',
                  message:
                      'Add garments to your digital closet to track wears and unlock curated outfit combinations.',
                  actionLabel: 'Add Clothes',
                  onAction: widget.onManageWardrobe,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _headerActionPill({
    required IconData icon,
    required String label,
    VoidCallback? onTap,
    bool accent = false,
  }) {
    return Material(
      color: accent ? AppColors.sageSoft : AppColors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: accent ? AppColors.sageBorder : AppColors.border,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: AppColors.deepForest, size: 15.5),
              const SizedBox(width: 5),
              Text(
                label,
                style: AppTypography.label(
                  color: AppColors.charcoal,
                  fontSize: 11.5,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickActionTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return LuxuryPressScale(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.border),
          boxShadow: const [
            BoxShadow(
              color: AppColors.shadowSoft,
              blurRadius: 14,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.warmIvory,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Icon(icon, color: AppColors.deepForest, size: 21),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: AppTypography.cardTitle(
                      color: AppColors.charcoal,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
