import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/local_wardrobe_storage.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../virtual_try_on_page.dart';
import '../widgets/garment_image.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';

class DiscoverPage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final Future<void> Function(
    List<String> itemIds, {
    String? occasion,
    String? weatherCondition,
  }) onReused;
  final ApiClient? apiClient;
  final bool isAuthenticated;

  const DiscoverPage({
    super.key,
    required this.clothes,
    required this.onReused,
    this.apiClient,
    this.isAuthenticated = false,
  });

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  String selectedOccasion = 'Casual';
  String selectedWeather = 'Any weather';

  final Set<String> _favourites = {};
  List<Map<String, dynamic>> _plannedOutfits = [];
  bool _loadingFavourites = true;

  @override
  void initState() {
    super.initState();
    _loadOutfitsAndFavourites();
  }

  @override
  void didUpdateWidget(covariant DiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isAuthenticated != oldWidget.isAuthenticated) {
      _loadOutfitsAndFavourites();
    }
  }

  String _outfitKey(List<Map<String, dynamic>> items) {
    final names = items.map((item) {
      return item['id']?.toString() ??
          item['name']?.toString() ??
          'unknown';
    }).toList();
    names.sort();
    return names.join('|');
  }

  Future<void> _loadOutfitsAndFavourites() async {
    try {
      final saved = await LocalWardrobeStorage.loadFavoriteOutfits();
      var planned = await LocalWardrobeStorage.loadPlannedOutfits();

      if (widget.isAuthenticated && widget.apiClient != null) {
        try {
          final remoteOutfits = await widget.apiClient!.getOutfits();
          if (remoteOutfits.isNotEmpty) {
            planned = remoteOutfits.map((o) {
              return <String, dynamic>{
                'id': o.id,
                'title': o.name,
                'occasion': o.occasion ?? 'Casual',
                'season': o.season ?? 'All-Season',
                'isFavorite': o.isFavorite,
                'itemIds': o.clothingItemIds,
              };
            }).toList();
            await LocalWardrobeStorage.savePlannedOutfits(planned);
          }
        } catch (e) {
          debugPrint('Remote outfits load failed, using local cache: $e');
        }
      }

      if (!mounted) return;

      setState(() {
        _favourites
          ..clear()
          ..addAll(saved);
        _plannedOutfits = planned;
        _loadingFavourites = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingFavourites = false;
        });
      }
    }
  }

  Future<void> _toggleFavourite(
    List<Map<String, dynamic>> items, {
    String? title,
    String? plannedOutfitId,
  }) async {
    final key = _outfitKey(items);
    final willBeFavourite = !_favourites.contains(key);

    setState(() {
      if (willBeFavourite) {
        _favourites.add(key);
      } else {
        _favourites.remove(key);
      }
    });

    try {
      await LocalWardrobeStorage.saveFavoriteOutfits(_favourites.toList());

      if (widget.isAuthenticated && widget.apiClient != null) {
        final itemIds = items
            .map((e) => e['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty && !id.startsWith('wardrobe_'))
            .toList();
        if (plannedOutfitId != null && !plannedOutfitId.startsWith('local_')) {
          await widget.apiClient!.updateOutfit(
            plannedOutfitId,
            isFavorite: willBeFavourite,
          );
        } else if (willBeFavourite && itemIds.isNotEmpty) {
          await widget.apiClient!.createOutfit(
            name: title ?? '$selectedOccasion Look',
            occasion: selectedOccasion,
            isFavorite: true,
            clothingItemIds: itemIds,
          );
        }
      }

      if (!mounted) return;

      AppFeedback.showSuccess(
        context,
        willBeFavourite
            ? 'Outfit added to favourites!'
            : 'Outfit removed from favourites.',
      );
    } catch (_) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not save favourite outfit.');
    }
  }

  bool _matchesWeather(Map<String, dynamic> item) {
    if (selectedWeather == 'Any weather') return true;
    final season = (item['season']?.toString() ?? '').toLowerCase();
    final category = (item['category']?.toString() ?? '').toLowerCase();

    switch (selectedWeather) {
      case 'Hot':
        return season.isEmpty ||
            season == 'summer' ||
            season == 'all-season' ||
            season == 'spring';
      case 'Cold':
        return season.isEmpty ||
            season == 'winter' ||
            season == 'fall' ||
            season == 'all-season' ||
            category == 'outerwear';
      case 'Rainy':
        return season.isEmpty ||
            season == 'rainy' ||
            season == 'all-season' ||
            category == 'outerwear';
      default:
        return true;
    }
  }

  List<Map<String, dynamic>> _generateOutfits() {
    int wearCount(Map<String, dynamic> item) {
      final value = item['wearCount'];
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '0') ?? 0;
    }

    final weatherPool = widget.clothes.where(_matchesWeather).toList();
    final usedWeatherFilter =
        selectedWeather != 'Any weather' && weatherPool.isNotEmpty;
    final sourcePool = usedWeatherFilter ? weatherPool : widget.clothes;

    final tops = sourcePool
        .where((item) => item['category'] == 'Tops')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final bottoms = sourcePool
        .where((item) => item['category'] == 'Bottoms')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final dresses = sourcePool
        .where((item) => item['category'] == 'Dresses')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final outerwearList =
        (selectedWeather == 'Cold' || selectedWeather == 'Rainy')
            ? (sourcePool
                .where((item) => item['category'] == 'Outerwear')
                .toList()
              ..sort((a, b) => wearCount(a).compareTo(wearCount(b))))
            : <Map<String, dynamic>>[];

    final outfits = <Map<String, dynamic>>[];
    final weatherNote = usedWeatherFilter
        ? ' and suited for $selectedWeather weather'
        : '';

    for (final dress in dresses) {
      final w = wearCount(dress);
      outfits.add({
        'title': '$selectedOccasion Dress Look',
        'items': [dress],
        'totalWear': w,
        'reason':
            'Rule-based match: standalone dress with $w recorded wear(s) for $selectedOccasion$weatherNote.',
      });
    }

    for (final top in tops) {
      for (final bottom in bottoms) {
        final topId = top['id']?.toString() ?? '';
        final bottomId = bottom['id']?.toString() ?? '';
        if (topId.isNotEmpty && topId == bottomId) continue;

        final items = <Map<String, dynamic>>[top, bottom];
        if (outerwearList.isNotEmpty) {
          final outer = outerwearList.first;
          final outerId = outer['id']?.toString() ?? '';
          if (outerId != topId && outerId != bottomId) {
            items.add(outer);
          }
        }
        final totalWear =
            items.fold<int>(0, (sum, item) => sum + wearCount(item));
        outfits.add({
          'title': '$selectedOccasion Combination',
          'items': items,
          'totalWear': totalWear,
          'reason':
              'Rule-based match: prioritizes least-worn pieces ($totalWear combined wears) for $selectedOccasion$weatherNote.',
        });
      }
    }

    outfits.sort((a, b) {
      return (a['totalWear'] as int).compareTo(b['totalWear'] as int);
    });

    return outfits.take(8).toList();
  }

  Future<void> _openOutfitPlannerSheet() async {
    if (widget.clothes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Add clothes in Wardrobe before planning an outfit.'),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (_) => SafeSplashScope(
        child: _OutfitPlannerSheet(
        clothes: widget.clothes,
        initialOccasion: selectedOccasion,
        onSave: (title, occasion, season, selectedIds) async {
          var savedEntry = <String, dynamic>{
            'id': 'local_${DateTime.now().microsecondsSinceEpoch}',
            'title': title,
            'occasion': occasion,
            'season': season,
            'isFavorite': false,
            'itemIds': selectedIds,
          };

          if (widget.isAuthenticated && widget.apiClient != null) {
            final remoteIds = selectedIds
                .where((id) => !id.startsWith('wardrobe_'))
                .toList();
            if (remoteIds.isNotEmpty) {
              try {
                final created = await widget.apiClient!.createOutfit(
                  name: title,
                  occasion: occasion,
                  season: season,
                  clothingItemIds: remoteIds,
                );
                savedEntry['id'] = created.id;
              } catch (e) {
                debugPrint('Backend outfit create failed, saved locally: $e');
              }
            }
          }

          final updated = [savedEntry, ..._plannedOutfits];
          await LocalWardrobeStorage.savePlannedOutfits(updated);
          if (!mounted) return;
          setState(() => _plannedOutfits = updated);
          AppFeedback.showSuccess(context, 'Planned outfit saved!');
        },
        ),
      ),
    );
  }

  Future<void> _deletePlannedOutfit(int index) async {
    if (index < 0 || index >= _plannedOutfits.length) return;
    final outfitTitle =
        _plannedOutfits[index]['title']?.toString() ?? 'Planned Outfit';
    final confirmed = await AppConfirmDialog.show(
      context,
      title: 'Delete planned outfit?',
      message: 'Remove "$outfitTitle" from your planned outfits?',
      confirmLabel: 'Delete',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    final id = _plannedOutfits[index]['id']?.toString() ?? '';
    final updated = List<Map<String, dynamic>>.from(_plannedOutfits)
      ..removeAt(index);
    setState(() => _plannedOutfits = updated);
    await LocalWardrobeStorage.savePlannedOutfits(updated);

    if (widget.isAuthenticated &&
        widget.apiClient != null &&
        id.isNotEmpty &&
        !id.startsWith('local_')) {
      try {
        await widget.apiClient!.deleteOutfit(id);
      } catch (e) {
        debugPrint('Backend outfit delete failed: $e');
      }
    }

    if (mounted) {
      AppFeedback.showSuccess(context, 'Deleted "$outfitTitle".');
    }
  }

  Future<void> _markOutfitWorn(List<Map<String, dynamic>> items) async {
    final itemIds = items
        .map((item) => item['id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList();

    if (itemIds.isEmpty) {
      if (!mounted) return;
      AppFeedback.showWarning(
        context,
        'No wardrobe items found for this outfit.',
      );
      return;
    }

    final wornToday = await LocalWardrobeStorage.loadWornIdsForDate();
    final hasNewItems = itemIds.any((id) => !wornToday.contains(id));

    if (!hasNewItems) {
      if (!mounted) return;
      AppFeedback.showWarning(
        context,
        'All items in this outfit are already logged today!',
      );
      return;
    }

    await widget.onReused(
      itemIds,
      occasion: selectedOccasion,
      weatherCondition: selectedWeather,
    );

    if (!mounted) return;

    AppFeedback.showSuccess(context, 'Outfit marked as reused!');
  }

  @override
  Widget build(BuildContext context) {
    final outfits = _generateOutfits();

    return SafeSplashScope(
      child: ResponsiveBody(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // EDITORIAL STYLIST HERO
            EditorialHeroBanner(
              backgroundColor: AppColors.forestDeep,
              padding: const EdgeInsets.all(20),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: AppColors.white.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.auto_awesome,
                      size: 24,
                      color: AppColors.sage,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const EditorialPillBadge(
                          label: 'LOOKBOOK CURATOR',
                          backgroundColor: AppColors.forest,
                          foregroundColor: AppColors.sage,
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Discover Your Style',
                          style: TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w700,
                            color: AppColors.cream,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Find fresh ways to wear what you already own.',
                          style: TextStyle(
                            color: AppColors.cream.withValues(alpha: 0.78),
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // OCCASION & WEATHER STYLING PREFERENCES
            EditorialCard(
              padding: const EdgeInsets.all(16),
              borderRadius: 20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Choose an occasion',
                    style: TextStyle(
                      color: AppColors.forestDeep,
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      'Casual',
                      'College',
                      'Party',
                      'Work',
                    ].map((value) {
                      final isSelected = selectedOccasion == value;
                      return ChoiceChip(
                        label: Text(value),
                        selected: isSelected,
                        selectedColor: AppColors.forest,
                        backgroundColor: AppColors.white,
                        side: BorderSide(
                          color:
                              isSelected ? AppColors.forest : AppColors.border,
                        ),
                        labelStyle: TextStyle(
                          color: isSelected
                              ? AppColors.cream
                              : AppColors.charcoal,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.w500,
                        ),
                        onSelected: (_) {
                          setState(() => selectedOccasion = value);
                        },
                      );
                    }).toList(),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(),
                  ),
                  const Text(
                    'Weather preference',
                    style: TextStyle(
                      color: AppColors.forestDeep,
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      'Any weather',
                      'Hot',
                      'Cold',
                      'Rainy',
                    ].map((value) {
                      final isSelected = selectedWeather == value;
                      return ChoiceChip(
                        label: Text(value),
                        selected: isSelected,
                        selectedColor: AppColors.warmBeige,
                        backgroundColor: AppColors.white,
                        side: BorderSide(
                          color: isSelected
                              ? AppColors.forest
                              : AppColors.border,
                        ),
                        labelStyle: TextStyle(
                          color: isSelected
                              ? AppColors.forestDeep
                              : AppColors.charcoal,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                        ),
                        onSelected: (_) {
                          setState(() => selectedWeather = value);
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            AppStatusBanner(
              kind: FeedbackKind.info,
              message: selectedWeather == 'Any weather'
                  ? 'Showing outfit ideas for any weather.'
                  : 'Selected weather: $selectedWeather. Choose clothing appropriate for these conditions.',
            ),
            const SizedBox(height: 22),

            AppSectionHeader(
              kicker: 'Curated For You',
              title: 'Rule-Based Smart Rewear',
              subtitle: 'Ranks valid outfits by lowest total wear count',
              trailing: EditorialPillBadge(
                label: '${outfits.length} looks',
                backgroundColor: AppColors.warmBeige,
                foregroundColor: AppColors.forestDeep,
              ),
            ),
            const SizedBox(height: 12),

            if (widget.clothes.isEmpty)
              _emptyCloset()
            else if (outfits.isEmpty)
              _noOutfits()
            else
              ...outfits.map((outfit) {
                final items =
                    List<Map<String, dynamic>>.from(outfit['items'] as List);
                final key = _outfitKey(items);
                return _buildOutfitCard(
                  title: outfit['title'] as String,
                  items: items,
                  reason: outfit['reason']?.toString(),
                  isFavourite: _favourites.contains(key),
                );
              }),

            const SizedBox(height: 22),

            AppSectionHeader(
              kicker: 'Capsule Planner',
              title: 'Your Planned Outfits',
              subtitle: 'Combine wardrobe items for upcoming days',
              trailing: TextButton.icon(
                onPressed: _openOutfitPlannerSheet,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Plan Outfit'),
              ),
            ),
            const SizedBox(height: 10),

            _buildPlannedOutfitsSection(),

            const SizedBox(height: 22),

            const AppSectionHeader(
              kicker: 'Saved Looks',
              title: 'Your Favourite Outfits',
              subtitle: 'Saved combinations ready for quick reuse',
            ),
            const SizedBox(height: 10),

            _buildFavouriteSection(outfits),

            const SizedBox(height: 22),

            EditorialCard(
              color: AppColors.sageSoft,
              borderColor: AppColors.sageBorder,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.accessibility_new_rounded,
                        color: AppColors.forestDeep,
                        size: 20,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Preview Fit Digitally',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.forestDeep,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Stage your photo alongside garments from your wardrobe before styling.',
                    style: TextStyle(color: AppColors.mutedText, fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  ElevatedButton.icon(
                    onPressed: () {
                      Navigator.push(
                        context,
                        AppPageRoute<void>(
                          builder: (context) => const VirtualTryOnPage(),
                        ),
                      );
                    },
                    icon: const Icon(Icons.accessibility_new_rounded, size: 18),
                    label: const Text('Virtual Try-On'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildPlannedOutfitsSection() {
    if (_plannedOutfits.isEmpty) {
      return const AppEmptyState(
        icon: Icons.event_note_outlined,
        title: 'No planned outfits yet',
        message:
            'Tap "Plan Outfit" to combine garments from your wardrobe for upcoming days.',
      );
    }

    return Column(
      children: _plannedOutfits.asMap().entries.map((entry) {
        final index = entry.key;
        final planned = entry.value;
        final itemIds = List<String>.from(planned['itemIds'] as List? ?? []);
        final resolvedItems = widget.clothes
            .where((c) => itemIds.contains(c['id']?.toString()))
            .toList();
        final key = _outfitKey(resolvedItems);

        return _buildOutfitCard(
          title:
              '${planned['title'] ?? 'Planned Outfit'} • ${planned['occasion'] ?? 'Casual'}',
          items: resolvedItems,
          isFavourite:
              planned['isFavorite'] == true || _favourites.contains(key),
          onDelete: () => _deletePlannedOutfit(index),
          plannedOutfitId: planned['id']?.toString(),
        );
      }).toList(),
    );
  }

  Widget _buildOutfitCard({
    required String title,
    required List<Map<String, dynamic>> items,
    required bool isFavourite,
    String? reason,
    VoidCallback? onDelete,
    String? plannedOutfitId,
  }) {
    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      borderRadius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: AppColors.forestDeep,
                    fontWeight: FontWeight.w700,
                    fontSize: 16.5,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => _toggleFavourite(
                  items,
                  title: title,
                  plannedOutfitId: plannedOutfitId,
                ),
                icon: Icon(
                  isFavourite ? Icons.favorite : Icons.favorite_border,
                  color: isFavourite ? AppColors.danger : AppColors.mutedText,
                ),
                tooltip: isFavourite ? 'Remove favourite' : 'Save favourite',
              ),
              if (onDelete != null)
                IconButton(
                  onPressed: onDelete,
                  icon: const Icon(
                    Icons.delete_outline,
                    color: AppColors.danger,
                    size: 20,
                  ),
                  tooltip: 'Delete outfit',
                ),
            ],
          ),
          if (items.length > 1) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 76,
              child: Row(
                children: items.take(3).toList().asMap().entries.map((entry) {
                  final idx = entry.key;
                  final item = entry.value;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: idx < items.take(3).length - 1 ? 8 : 0,
                      ),
                      child: GarmentImage(
                        imageBase64: item['imageBase64']?.toString() ?? '',
                        imageUrl: item['imageUrl']?.toString() ??
                            item['image_url']?.toString() ??
                            '',
                        height: 76,
                        borderRadius: 12,
                        iconSize: 26,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          ...items.map(_buildClothingRow),
          if (reason != null && reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            AppStatusBanner(
              kind: FeedbackKind.info,
              message: reason,
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => _markOutfitWorn(items),
              icon: const Icon(Icons.checkroom_outlined, size: 18),
              label: const Text('Mark Outfit as Worn'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClothingRow(Map<String, dynamic> item) {
    final name = item['name']?.toString() ?? 'Clothing item';
    final category = item['category']?.toString() ?? 'Other';
    final wearCount = (item['wearCount'] as num?)?.toInt() ?? 0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          GarmentImage(
            imageBase64: item['imageBase64']?.toString() ?? '',
            imageUrl: item['imageUrl']?.toString() ??
                item['image_url']?.toString() ??
                '',
            width: 50,
            height: 50,
            borderRadius: 11,
            iconSize: 22,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.charcoal,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$category • $wearCount wears',
                  style: const TextStyle(
                    color: AppColors.mutedText,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const Icon(
            Icons.check_circle_outline,
            color: AppColors.forest,
            size: 18,
          ),
        ],
      ),
    );
  }

  Widget _buildFavouriteSection(List<Map<String, dynamic>> outfits) {
    if (_loadingFavourites) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: CircularProgressIndicator(color: AppColors.forest),
        ),
      );
    }

    final seenKeys = <String>{};
    final favourites = <Map<String, dynamic>>[];

    for (final outfit in outfits) {
      final items = List<Map<String, dynamic>>.from(outfit['items'] as List);
      final key = _outfitKey(items);
      if (_favourites.contains(key) && seenKeys.add(key)) {
        favourites.add(outfit);
      }
    }

    for (final planned in _plannedOutfits) {
      final itemIds = List<String>.from(planned['itemIds'] as List? ?? []);
      final resolvedItems = widget.clothes
          .where((c) => itemIds.contains(c['id']?.toString()))
          .toList();
      if (resolvedItems.isEmpty) continue;
      final key = _outfitKey(resolvedItems);
      final isFav = planned['isFavorite'] == true || _favourites.contains(key);
      if (isFav && seenKeys.add(key)) {
        favourites.add({
          'title': planned['title']?.toString() ?? 'Planned Outfit',
          'items': resolvedItems,
          'plannedOutfitId': planned['id']?.toString(),
        });
      }
    }

    if (favourites.isEmpty) {
      return const AppEmptyState(
        icon: Icons.favorite_border,
        title: 'No favourite outfits yet.',
        message: 'Tap the heart on an outfit to save it here for quick reuse.',
      );
    }

    return Column(
      children: favourites.map((outfit) {
        final items =
            List<Map<String, dynamic>>.from(outfit['items'] as List);

        return _buildOutfitCard(
          title: outfit['title'] as String,
          items: items,
          isFavourite: true,
          plannedOutfitId: outfit['plannedOutfitId']?.toString(),
        );
      }).toList(),
    );
  }

  Widget _emptyCloset() {
    return const AppEmptyState(
      icon: Icons.checkroom_outlined,
      title: 'Your closet is empty!',
      message: 'Add clothing items in Wardrobe to discover outfit ideas.',
    );
  }

  Widget _noOutfits() {
    return const AppEmptyState(
      icon: Icons.style_outlined,
      title: 'Not enough matching clothes',
      message:
          'Add a top and a bottom, or a dress, to create outfit combinations.',
    );
  }
}

class _OutfitPlannerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final String initialOccasion;
  final Future<void> Function(
    String title,
    String occasion,
    String season,
    List<String> selectedIds,
  ) onSave;

  const _OutfitPlannerSheet({
    required this.clothes,
    required this.initialOccasion,
    required this.onSave,
  });

  @override
  State<_OutfitPlannerSheet> createState() => _OutfitPlannerSheetState();
}

class _OutfitPlannerSheetState extends State<_OutfitPlannerSheet> {
  final TextEditingController _nameController = TextEditingController();
  final Set<String> _selectedIds = <String>{};
  late String _occasion;
  String _season = 'All-Season';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _occasion = widget.initialOccasion;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 14,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'Plan Custom Outfit',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: AppColors.forestDeep,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Outfit name',
                hintText: 'e.g. Friday Campus Look',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _occasion,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Occasion',
                    ),
                    items: ['Casual', 'College', 'Party', 'Work']
                        .map((o) => DropdownMenuItem(value: o, child: Text(o)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _occasion = v);
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _season,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Season',
                    ),
                    items: ['All-Season', 'Summer', 'Winter', 'Rainy']
                        .map(
                          (s) => DropdownMenuItem(
                            value: s,
                            child: Text(s, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _season = v);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            const Text(
              'Select clothing items',
              style: TextStyle(
                color: AppColors.forestDeep,
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: Material(
                color: AppColors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: AppColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: widget.clothes.length,
                  separatorBuilder: (_, _) => const Divider(),
                  itemBuilder: (context, idx) {
                    final item = widget.clothes[idx];
                    final id = item['id']?.toString() ?? '';
                    final checked = _selectedIds.contains(id);
                    return CheckboxListTile(
                      dense: true,
                      value: checked,
                      activeColor: AppColors.forest,
                      secondary: GarmentImage(
                        imageBase64: item['imageBase64']?.toString() ?? '',
                        imageUrl: item['imageUrl']?.toString() ?? '',
                        width: 40,
                        height: 40,
                        borderRadius: 9,
                        iconSize: 18,
                      ),
                      title: Text(
                        item['name']?.toString() ?? 'Item',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.charcoal,
                        ),
                      ),
                      subtitle: Text(item['category']?.toString() ?? ''),
                      onChanged: id.isEmpty
                          ? null
                          : (val) {
                              setState(() {
                                if (val == true) {
                                  _selectedIds.add(id);
                                } else {
                                  _selectedIds.remove(id);
                                }
                              });
                            },
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving
                    ? null
                    : () async {
                        final title = _nameController.text.trim();
                        if (title.isEmpty || _selectedIds.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Enter an outfit name and select at least one item.',
                              ),
                            ),
                          );
                          return;
                        }
                        setState(() => _saving = true);
                        await widget.onSave(
                          title,
                          _occasion,
                          _season,
                          _selectedIds.toList(),
                        );
                        if (context.mounted) {
                          Navigator.pop(context);
                        }
                      },
                child: const Text('Save Planned Outfit'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
