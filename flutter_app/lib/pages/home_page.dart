import 'package:flutter/material.dart';

import '../daily_wear_page.dart';
import '../models/user_profile.dart';
import '../services/api_client.dart';
import '../services/local_wardrobe_storage.dart';
import '../sustainability_dashboard_page.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../virtual_try_on_page.dart';
import '../widgets/garment_image.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';
import 'purchase_check_page.dart';

class HomePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final int reusedItems;
  final double averageCostPerWear;
  final List<String>? todayWearIds;
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final VoidCallback? onOpenAuth;
  final VoidCallback onManageWardrobe;
  final VoidCallback onDiscover;
  final Future<void> Function() onRefreshWardrobe;

  const HomePage({
    super.key,
    required this.clothes,
    required this.reusedItems,
    required this.averageCostPerWear,
    this.todayWearIds,
    this.currentUser,
    this.apiClient,
    this.onOpenAuth,
    required this.onManageWardrobe,
    required this.onDiscover,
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
    await Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => DailyWearPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
        ),
      ),
    );
    await widget.onRefreshWardrobe();
    await _loadTodayWearLog();
  }

  void _openPurchaseCheck() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => PurchaseCheckPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
        ),
      ),
    );
  }

  void _openVirtualTryOn() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => const VirtualTryOnPage(),
      ),
    );
  }

  void _openSustainabilityDashboard() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => SustainabilityDashboardPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
        ),
      ),
    );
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
    final uniqueItemsReusedToday = uniqueTodayIds.length;
    final todayItems = clothes
        .where((item) => uniqueTodayIds.contains(item['id']?.toString()))
        .toList();
    final leastWorn = _leastWornGarment(clothes);

    return ResponsiveBody(
      child: RefreshIndicator(
        onRefresh: widget.onRefreshWardrobe,
        color: AppColors.forest,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // TOP BRAND BAR
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: AppColors.forestDeep,
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: const Icon(
                            Icons.eco_outlined,
                            color: AppColors.cream,
                            size: 19,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'REWEAR',
                                style: TextStyle(
                                  color: AppColors.forestDeep,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 20,
                                  letterSpacing: 2.4,
                                  height: 1.05,
                                ),
                              ),
                              SizedBox(height: 1),
                              Text(
                                'STYLE MEETS SUSTAINABILITY',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.mutedText,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 1.0,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Material(
                    color: AppColors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                      side: const BorderSide(color: AppColors.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: widget.onOpenAuth,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: widget.currentUser == null
                                    ? AppColors.sage
                                    : AppColors.forest,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Text(
                              widget.currentUser == null ? 'Sign In' : 'Synced',
                              style: const TextStyle(
                                color: AppColors.forestDeep,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),

              // PERSONALIZED WELCOME HEADER
              Text(
                widget.currentUser == null
                    ? 'Hello, Fashion Lover'
                    : 'Hello, ${widget.currentUser!.displayName}',
                style: const TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.1,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Your wardrobe, reimagined.',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: AppColors.forestDeep,
                  height: 1.15,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 18),

              // SUSTAINABILITY IMPACT + DAILY OUTFIT SUMMARY HERO CARD
              EditorialHeroBanner(
                backgroundColor: AppColors.forestDeep,
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: AppColors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            Icons.eco_outlined,
                            color: AppColors.sage,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Your Sustainability Impact',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.cream,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Small daily rewear choices build a mindful closet.',
                                style: TextStyle(
                                  color: AppColors.cream.withValues(alpha: 0.76),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    if (_loadingToday)
                      const Padding(
                        padding: EdgeInsets.all(14),
                        child: Center(
                          child: CircularProgressIndicator(
                            color: AppColors.cream,
                          ),
                        ),
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: HeroMetricPill(
                              icon: Icons.recycling_outlined,
                              value: uniqueItemsReusedToday.toString(),
                              label: 'Items Reused Today',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: HeroMetricPill(
                              icon: Icons.checkroom_outlined,
                              value: _todayWearIds.length.toString(),
                              label: 'Wear Logs Today',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: HeroMetricPill(
                              icon: Icons.pie_chart_outline,
                              value: '${wardrobeUsedPct.toStringAsFixed(0)}%',
                              label: 'Wardrobe Used',
                            ),
                          ),
                        ],
                      ),

                    // DAILY OUTFIT SUMMARY STRIP
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AppColors.sage.withValues(alpha: 0.22),
                        ),
                      ),
                      child: todayItems.isEmpty
                          ? Row(
                              children: [
                                Icon(
                                  Icons.wb_sunny_outlined,
                                  color: AppColors.sage,
                                  size: 18,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'Today\'s Edit: No garments logged yet today.',
                                    style: TextStyle(
                                      color:
                                          AppColors.cream.withValues(alpha: 0.9),
                                      fontSize: 12.5,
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
                                    style: const TextStyle(
                                      color: AppColors.cream,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: _openDailyWearPage,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.warmBeige,
                          foregroundColor: AppColors.forestDeep,
                        ),
                        icon: const Icon(Icons.checkroom_outlined, size: 19),
                        label: const Text("Log Today's Wear"),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Wear what you own before buying something new.',
                      style: TextStyle(
                        color: AppColors.sage.withValues(alpha: 0.95),
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),

              // RECOMMENDED OUTFIT SPOTLIGHT
              EditorialCard(
                color: AppColors.sageSoft,
                borderColor: AppColors.sageBorder,
                padding: const EdgeInsets.all(18),
                borderRadius: 22,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const EditorialPillBadge(
                          label: 'SMART REWEAR',
                          icon: Icons.auto_awesome,
                          backgroundColor: AppColors.forest,
                          foregroundColor: AppColors.cream,
                        ),
                        if (leastWorn != null)
                          EditorialPillBadge(
                            label:
                                '${(leastWorn['wearCount'] as num?)?.toInt() ?? 0} wears',
                            backgroundColor: AppColors.white,
                            foregroundColor: AppColors.forestDeep,
                            borderColor: AppColors.sageBorder,
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (leastWorn != null) ...[
                          GarmentImage(
                            imageBase64:
                                leastWorn['imageBase64']?.toString() ?? '',
                            imageUrl: leastWorn['imageUrl']?.toString() ??
                                leastWorn['image_url']?.toString() ??
                                '',
                            width: 64,
                            height: 76,
                            borderRadius: 14,
                            iconSize: 26,
                            placeholderColor: AppColors.white,
                          ),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Recommended Styling Pick',
                                style: TextStyle(
                                  color: AppColors.forestDeep,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _smartRewearPreviewText(clothes),
                                style: const TextStyle(
                                  color: AppColors.charcoal,
                                  fontSize: 13,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: widget.onDiscover,
                        child: const Text('Explore outfits →'),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // QUICK-ACCESS ACTIONS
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
                      onTap: _openDailyWearPage,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 26),

              // WARDROBE STATISTICS
              const AppSectionHeader(
                kicker: 'Closet Metrics',
                title: 'Your wardrobe at a glance',
                subtitle:
                    'Estimated cost per wear from recorded prices and wears.',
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
                    childAspectRatio: cols == 4 ? 1.25 : 1.42,
                    children: [
                      StatMetricTile(
                        icon: Icons.checkroom_outlined,
                        value: clothes.length.toString(),
                        label: 'Clothing Items',
                      ),
                      StatMetricTile(
                        icon: Icons.recycling_outlined,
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
                        icon: Icons.currency_rupee,
                        value: '₹${widget.averageCostPerWear.toStringAsFixed(0)}',
                        label: 'Average CPW',
                        accentSage: true,
                      ),
                    ],
                  );
                },
              ),
              if (clothes.isNotEmpty) ...[
                const SizedBox(height: 12),
                EditorialCard(
                  color: AppColors.white,
                  padding: const EdgeInsets.all(14),
                  borderRadius: 16,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Expanded(
                            child: Text(
                              'Active Closet Rotation',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.forestDeep,
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '$wornCount of ${clothes.length} worn',
                            style: const TextStyle(
                              color: AppColors.mutedText,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: (wardrobeUsedPct / 100).clamp(0.0, 1.0),
                          minHeight: 7,
                          backgroundColor: AppColors.warmBeige,
                          color: AppColors.forest,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: widget.onManageWardrobe,
                      icon: const Icon(Icons.checkroom_outlined, size: 18),
                      label: const Text('Manage My Wardrobe'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _openSustainabilityDashboard,
                  icon: const Icon(Icons.analytics_outlined, size: 19),
                  label: const Text('Sustainability Dashboard'),
                ),
              ),
              const SizedBox(height: 26),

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
                const SizedBox(height: 10),
                ...clothes.reversed.take(3).map((item) {
                  final wearCount = (item['wearCount'] as num?)?.toInt() ?? 0;
                  final price = (item['price'] as num?)?.toDouble() ?? 0;
                  final cpw = wearCount == 0 ? price : price / wearCount;
                  final hex =
                      item['dominantHexCode']?.toString() ?? '#EDE4D5';

                  return EditorialCard(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    borderRadius: 18,
                    child: Row(
                      children: [
                        GarmentImage(
                          imageBase64: item['imageBase64']?.toString() ?? '',
                          imageUrl: item['imageUrl']?.toString() ??
                              item['image_url']?.toString() ??
                              '',
                          width: 56,
                          height: 64,
                          borderRadius: 12,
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
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.charcoal,
                                  fontSize: 14.5,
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
                                      '${item['category'] ?? ''} • $wearCount wears',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.mutedText,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        EditorialPillBadge(
                          label: 'CPW ₹${cpw.toStringAsFixed(0)}',
                          backgroundColor: AppColors.warmBeige,
                          foregroundColor: AppColors.forestDeep,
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
                      'Add a few garments you already own to track cost-per-wear and unlock curated outfit combinations.',
                  actionLabel: 'Add Clothes',
                  onAction: widget.onManageWardrobe,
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
    return Material(
      color: AppColors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 15),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.sageSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: AppColors.forest, size: 21),
              ),
              const SizedBox(height: 9),
              Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppColors.charcoal,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  height: 1.25,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
