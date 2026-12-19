// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/wardrobe_constants.dart';
import '../models/outfit_recommendation.dart';
import '../models/style_preference.dart';
import '../services/api_client.dart';
import '../services/local_wardrobe_storage.dart';
import '../services/offline_sync_service.dart';
import '../services/outfit_recommendation_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../virtual_try_on_page.dart';
import '../widgets/garment_image.dart';
import '../widgets/outfit_visual_preview.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';
import 'gender_selection_page.dart';

class DiscoverPage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final Future<void> Function(
    List<String> itemIds, {
    String? occasion,
    String? weatherCondition,
  }) onReused;
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final StyleGenderPreference? genderPreference;
  final Future<void> Function(StyleGenderPreference preference)?
      onGenderSelected;
  final String? userName;
  final VoidCallback? onLookbookWearLogged;
  final Future<void> Function()? onSessionExpired;

  const DiscoverPage({
    super.key,
    required this.clothes,
    required this.onReused,
    this.apiClient,
    this.isAuthenticated = false,
    this.genderPreference,
    this.onGenderSelected,
    this.userName,
    this.onLookbookWearLogged,
    this.onSessionExpired,
  });

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  String selectedOccasion = 'Casual';
  String selectedWeather = 'Any weather';
  bool _exploreAllStyles = false;
  StyleGenderPreference? _styleBrowseOverride;

  StyleGenderPreference? _localGenderPreference;
  bool _loadingGender = true;

  List<CuratedOutfitLook> _topRecommendations = [];
  bool _loadingRecommendations = false;
  bool _usedBackendApi = false;
  String? _topRecommendationsError;

  List<OutfitRecommendation> _remoteRecommendations = [];
  bool _loadingRemoteRecommendations = false;
  bool _generatingRecommendations = false;
  String? _recommendationsError;

  final Set<String> _favourites = {};
  final Map<String, String> _favouriteBackendIds = {};
  final Set<String> _wornLookbooksToday = {};
  final Set<String> _wornItemsToday = {};
  List<Map<String, dynamic>> _plannedOutfits = [];
  bool _loadingFavourites = true;

  StyleGenderPreference? get _effectiveGender =>
      widget.genderPreference ?? _localGenderPreference;

  @override
  void initState() {
    super.initState();
    _initializeDiscover();
  }

  @override
  void didUpdateWidget(covariant DiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isAuthenticated != oldWidget.isAuthenticated) {
      _loadOutfitsAndFavourites();
    }
    if (widget.genderPreference != oldWidget.genderPreference) {
      if (widget.genderPreference != null) {
        _localGenderPreference = widget.genderPreference;
        _loadingGender = false;
      }
      _refreshTopRecommendations();
    } else if (widget.clothes != oldWidget.clothes) {
      _refreshTopRecommendations();
    }
  }

  Future<void> _initializeDiscover() async {
    if (widget.genderPreference != null) {
      _localGenderPreference = widget.genderPreference;
      _loadingGender = false;
    } else {
      try {
        final savedPref = await LocalWardrobeStorage.loadGenderPreference();
        if (mounted) {
          setState(() {
            _localGenderPreference = savedPref;
            _loadingGender = false;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() => _loadingGender = false);
        }
      }
    }

    await Future.wait([
      _loadOutfitsAndFavourites(),
      _loadTodayWearState(),
    ]);

    if (_effectiveGender != null) {
      await _refreshTopRecommendations();
    }
  }

  Future<void> _loadTodayWearState() async {
    try {
      final wornLookbooks =
          await LocalWardrobeStorage.loadWornLookbooksForDate();
      final wornItems = await LocalWardrobeStorage.loadWornIdsForDate();
      if (!mounted) return;
      setState(() {
        _wornLookbooksToday
          ..clear()
          ..addAll(wornLookbooks);
        _wornItemsToday
          ..clear()
          ..addAll(wornItems);
      });
    } catch (_) {
      // Ignore storage read errors in constrained contexts.
    }
  }

  Future<void> _handleOnboardingContinue(
    StyleGenderPreference preference,
  ) async {
    await LocalWardrobeStorage.saveGenderPreference(preference);
    await widget.onGenderSelected?.call(preference);
    if (!mounted) return;
    setState(() {
      _localGenderPreference = preference;
      _loadingGender = false;
      _exploreAllStyles = false;
      _styleBrowseOverride = null;
    });
    await _refreshTopRecommendations();
  }

  Future<void> _openEditPreference() async {
    final updated = await Navigator.push<StyleGenderPreference>(
      context,
      AppPageRoute<StyleGenderPreference>(
        builder: (_) => GenderSelectionPage(
          initialSelection: _effectiveGender,
          isEditing: true,
        ),
      ),
    );
    if (updated != null && mounted) {
      await _handleOnboardingContinue(updated);
      if (mounted) {
        AppFeedback.showSuccess(
          context,
          'Style preference updated to ${updated.label}.',
        );
      }
    }
  }

  Future<void> _refreshTopRecommendations() async {
    final pref = _effectiveGender;
    if (pref == null) return;

    if (mounted) {
      setState(() {
        _loadingRecommendations = true;
        _topRecommendationsError = null;
      });
    }

    final result = await OutfitRecommendationService.fetchTopRecommendations(
      userPreference: pref,
      styleOverride: _styleBrowseOverride,
      exploreAllStyles: _exploreAllStyles,
      occasion: selectedOccasion,
      weather: selectedWeather,
      wardrobe: widget.clothes,
      apiClient: widget.apiClient,
      isAuthenticated: widget.isAuthenticated,
      onSessionExpired: widget.onSessionExpired,
    );

    if (!mounted) return;
    setState(() {
      _topRecommendations = result.topLooks;
      _usedBackendApi = result.usedBackendApi;
      _topRecommendationsError = result.errorMessage;
      _loadingRecommendations = false;
    });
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
          await OfflineSyncService.instance.syncAll(
            widget.apiClient!,
            onUnauthorized: widget.onSessionExpired,
          );
          planned = await LocalWardrobeStorage.loadPlannedOutfits();
          final remoteOutfits = await widget.apiClient!.getOutfits();
          _favouriteBackendIds.clear();
          for (final o in remoteOutfits) {
            if (o.isFavorite && o.clothingItemIds.isNotEmpty) {
              final idsKey = (List<String>.from(o.clothingItemIds)..sort())
                  .join('|');
              _favouriteBackendIds[idsKey] = o.id;
              saved.add(idsKey);
            }
          }
          planned = await OfflineSyncService.instance.mergeRemoteOutfits(
            remoteOutfits,
            planned,
          );
          await LocalWardrobeStorage.savePlannedOutfits(planned);
        } on ApiException catch (e) {
          if (e.isUnauthorized) {
            await widget.onSessionExpired?.call();
          } else {
            debugPrint('Remote outfits load failed, using local cache: $e');
          }
        } catch (e) {
          debugPrint('Remote outfits load failed, using local cache: $e');
        }
        await _loadRemoteRecommendations();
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

  Future<void> _loadRemoteRecommendations() async {
    if (!widget.isAuthenticated || widget.apiClient == null) return;
    if (mounted) {
      setState(() {
        _loadingRemoteRecommendations = true;
        _recommendationsError = null;
      });
    }
    try {
      final page = await widget.apiClient!.getRecommendationsPage(limit: 20);
      if (!mounted) return;
      setState(() {
        _remoteRecommendations =
            page.items.where((rec) => !rec.isDismissed).toList();
        _loadingRemoteRecommendations = false;
      });
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
      if (!mounted) return;
      setState(() {
        _loadingRemoteRecommendations = false;
        _recommendationsError = e.statusCode == 404 ? null : e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRemoteRecommendations = false;
        _recommendationsError = e.toString();
      });
    }
  }

  Future<void> _generateRemoteRecommendations() async {
    if (!widget.isAuthenticated ||
        widget.apiClient == null ||
        _generatingRecommendations) {
      return;
    }

    setState(() {
      _generatingRecommendations = true;
      _recommendationsError = null;
    });

    try {
      final normalizedWeather = normalizeWeatherConditionForBackend(
        selectedWeather,
      );
      final weatherParam =
          normalizedWeather.isEmpty ? null : normalizedWeather;
      final occasionParam = selectedOccasion == 'All'
          ? 'casual'
          : selectedOccasion.toLowerCase();
      final seasonParam = selectedWeather == 'Any weather'
          ? null
          : normalizeSeasonForBackend(selectedWeather);
      final targetStyle = _exploreAllStyles
          ? StyleGenderPreference.preferNotToSay
          : (_styleBrowseOverride ?? _effectiveGender);
      final response = await widget.apiClient!.generateOutfitRecommendations(
        occasion: occasionParam,
        season: seasonParam,
        weatherCondition: weatherParam,
        genderPreference: targetStyle?.apiValue,
        topK: 3,
      );
      if (!mounted) return;
      setState(() {
        if (response.recommendations.isNotEmpty) {
          final existingIds =
              response.recommendations.map((rec) => rec.id).toSet();
          _remoteRecommendations = [
            ...response.recommendations,
            ..._remoteRecommendations.where((r) => !existingIds.contains(r.id)),
          ];
        }
        _generatingRecommendations = false;
      });

      if (response.isOk && response.recommendations.isNotEmpty) {
        await _refreshTopRecommendations();
        if (!mounted) return;
        AppFeedback.showSuccess(
          context,
          'Generated ${response.generatedCount} AI outfit recommendation(s).',
        );
      } else {
        AppFeedback.showInfo(
          context,
          response.detail ??
              'Add more compatible wardrobe pieces to generate AI outfits.',
        );
      }
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
      if (!mounted) return;
      setState(() {
        _generatingRecommendations = false;
        _recommendationsError = e.message;
      });
      AppFeedback.showError(context, e.message);
    } catch (e) {
      if (!mounted) return;
      final message = e.toString();
      setState(() {
        _generatingRecommendations = false;
        _recommendationsError = message;
      });
      AppFeedback.showError(context, message);
    }
  }

  Future<void> _saveRecommendationAsOutfit(OutfitRecommendation rec) async {
    if (widget.apiClient == null) return;
    try {
      final saved = await widget.apiClient!.saveRecommendationAsOutfit(rec.id);
      if (!mounted) return;
      final savedMap = <String, dynamic>{
        'id': saved.id,
        'title': saved.name,
        'occasion': saved.occasion ?? 'Casual',
        'season': saved.season ?? 'All-Season',
        'isFavorite': saved.isFavorite,
        'itemIds': saved.clothingItemIds,
      };
      final updatedPlanned = [
        savedMap,
        ..._plannedOutfits.where((o) => o['id']?.toString() != saved.id),
      ];
      await LocalWardrobeStorage.savePlannedOutfits(updatedPlanned);
      if (!mounted) return;
      setState(() {
        _plannedOutfits = updatedPlanned;
        _remoteRecommendations = _remoteRecommendations.map((entry) {
          if (entry.id != rec.id) return entry;
          return OutfitRecommendation(
            id: entry.id,
            userId: entry.userId,
            outfitId: saved.id,
            recommendationType: entry.recommendationType,
            title: entry.title,
            rationale: entry.rationale,
            context: entry.context,
            occasion: entry.occasion,
            description: entry.description,
            clothingItemIds: entry.clothingItemIds,
            confidenceScore: entry.confidenceScore,
            compatibilityScore: entry.compatibilityScore,
            status: 'saved',
            items: entry.items,
            imageUrl: entry.imageUrl,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
          );
        }).toList();
      });
      AppFeedback.showSuccess(context, 'Saved "${saved.name}" to Planned Outfits.');
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
      if (!mounted) return;
      AppFeedback.showError(context, e.message);
    } catch (e) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not save outfit.');
    }
  }

  Future<void> _dismissRecommendation(OutfitRecommendation rec) async {
    if (widget.apiClient == null) return;
    try {
      await widget.apiClient!.updateRecommendationStatus(rec.id, 'dismissed');
      if (!mounted) return;
      setState(() {
        _remoteRecommendations.removeWhere((entry) => entry.id == rec.id);
      });
      AppFeedback.showInfo(context, 'Dismissed recommendation.');
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
      if (!mounted) return;
      AppFeedback.showError(context, e.message);
    } catch (e) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not dismiss recommendation.');
    }
  }

  List<Map<String, dynamic>> _resolveItemsForRecommendation(
    OutfitRecommendation rec,
  ) {
    if (rec.items.isNotEmpty) {
      return rec.items.map((item) => item.toLocalMap()).toList();
    }
    return widget.clothes
        .where((c) => rec.clothingItemIds.contains(c['id']?.toString()))
        .toList();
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

      if (plannedOutfitId != null) {
        final idx = _plannedOutfits.indexWhere(
          (entry) => entry['id']?.toString() == plannedOutfitId,
        );
        if (idx != -1) {
          _plannedOutfits[idx] = {
            ..._plannedOutfits[idx],
            'isFavorite': willBeFavourite,
          };
          await LocalWardrobeStorage.savePlannedOutfits(_plannedOutfits);
        }
      }

      if (widget.isAuthenticated && widget.apiClient != null) {
        final allItemIds = items
            .map((e) => e['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toList();
        final serverItemIds = allItemIds
            .where((id) => !OfflineSyncService.isTemporaryLocalId(id))
            .toList();
        final existingBackendId =
            plannedOutfitId ?? _favouriteBackendIds[key];

        if (!willBeFavourite &&
            existingBackendId != null &&
            !OfflineSyncService.isTemporaryLocalId(existingBackendId)) {
          try {
            if (plannedOutfitId == null) {
              await widget.apiClient!.deleteOutfit(existingBackendId);
              _favouriteBackendIds.remove(key);
            } else {
              await widget.apiClient!.updateOutfit(
                existingBackendId,
                isFavorite: false,
              );
            }
          } catch (e) {
            if (e is ApiException && e.isUnauthorized) {
              await widget.onSessionExpired?.call();
            }
            if (OfflineSyncService.isTransientFailure(e) ||
                (e is ApiException && e.isUnauthorized) ||
                e is! ApiException) {
              if (plannedOutfitId == null) {
                await OfflineSyncService.instance.enqueueOutfitDelete(
                  existingBackendId,
                );
                _favouriteBackendIds.remove(key);
              } else {
                await OfflineSyncService.instance.enqueueOutfitUpdate(
                  existingBackendId,
                  {'is_favorite': false},
                );
              }
            } else {
              rethrow;
            }
          }
        } else if (existingBackendId != null &&
            !OfflineSyncService.isTemporaryLocalId(existingBackendId)) {
          try {
            await widget.apiClient!.updateOutfit(
              existingBackendId,
              isFavorite: willBeFavourite,
            );
          } catch (e) {
            if (e is ApiException && e.isUnauthorized) {
              await widget.onSessionExpired?.call();
            }
            if (OfflineSyncService.isTransientFailure(e) ||
                (e is ApiException && e.isUnauthorized) ||
                e is! ApiException) {
              await OfflineSyncService.instance.enqueueOutfitUpdate(
                existingBackendId,
                {'is_favorite': willBeFavourite},
              );
            } else {
              rethrow;
            }
          }
        } else if (plannedOutfitId != null) {
          await OfflineSyncService.instance.enqueueOutfitUpdate(
            plannedOutfitId,
            {'is_favorite': willBeFavourite},
          );
        } else if (willBeFavourite && allItemIds.isNotEmpty) {
          if (serverItemIds.length == allItemIds.length) {
            try {
              final created = await widget.apiClient!.createOutfit(
                name: title ?? '$selectedOccasion Look',
                occasion: selectedOccasion,
                isFavorite: true,
                clothingItemIds: serverItemIds,
              );
              _favouriteBackendIds[key] = created.id;
            } catch (e) {
              if (e is ApiException && e.isUnauthorized) {
                await widget.onSessionExpired?.call();
              }
              if (OfflineSyncService.isTransientFailure(e) ||
                  (e is ApiException && e.isUnauthorized) ||
                  e is! ApiException) {
                await OfflineSyncService.instance.enqueueOutfitCreate(
                  localId: 'local_fav_${DateTime.now().microsecondsSinceEpoch}',
                  name: title ?? '$selectedOccasion Look',
                  occasion: selectedOccasion,
                  isFavorite: true,
                  clothingItemIds: allItemIds,
                );
              } else {
                rethrow;
              }
            }
          } else {
            await OfflineSyncService.instance.enqueueOutfitCreate(
              localId: 'local_fav_${DateTime.now().microsecondsSinceEpoch}',
              name: title ?? '$selectedOccasion Look',
              occasion: selectedOccasion,
              isFavorite: true,
              clothingItemIds: allItemIds,
            );
          }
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

  bool _matchesGender(Map<String, dynamic> item) {
    final activeStyle = _exploreAllStyles
        ? null
        : (_styleBrowseOverride ?? _effectiveGender);
    if (activeStyle != StyleGenderPreference.male) return true;
    final mvpCat = normalizeToMvpCategory(item['category']?.toString());
    if (mvpCat == 'dress' || mvpCat == 'skirt') {
      final attrs = item['attributes'] is Map
          ? Map<String, dynamic>.from(item['attributes'] as Map)
          : null;
      return attrs?['unisex_opt_in'] == true;
    }
    return true;
  }

  bool _matchesOccasionTag(Map<String, dynamic> item) {
    if (selectedOccasion == 'All') return true;
    final attrs = item['attributes'] is Map
        ? Map<String, dynamic>.from(item['attributes'] as Map)
        : null;
    final raw = attrs?['occasions'];
    if (raw is! List || raw.isEmpty) return false;
    final target = selectedOccasion.toLowerCase();
    return raw.any((entry) => entry.toString().trim().toLowerCase() == target);
  }

  bool _matchesWeather(Map<String, dynamic> item) {
    if (selectedWeather == 'Any weather') return true;
    final season = normalizeSeasonForBackend(item['season']?.toString());
    final slot = resolveOutfitSlot(item['category']?.toString());

    switch (selectedWeather) {
      case 'Hot':
        return season.isEmpty ||
            season == 'summer' ||
            season == 'all_season' ||
            season == 'spring';
      case 'Cold':
        return season.isEmpty ||
            season == 'winter' ||
            season == 'fall' ||
            season == 'all_season' ||
            slot == 'outerwear';
      case 'Rainy':
        return season.isEmpty ||
            season == 'rainy' ||
            season == 'all_season' ||
            slot == 'outerwear';
      default:
        return true;
    }
  }

  List<Map<String, dynamic>> _generateOutfits() {
    int wearCount(Map<String, dynamic> item) {
      final value = item['wearCount'] ?? item['wear_count'];
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '0') ?? 0;
    }

    final genderPool = widget.clothes.where(_matchesGender).toList();
    final weatherPool = genderPool.where(_matchesWeather).toList();
    final usedWeatherFilter =
        selectedWeather != 'Any weather' && weatherPool.isNotEmpty;
    final weatherFiltered = usedWeatherFilter ? weatherPool : genderPool;

    final occasionMatches = weatherFiltered.where(_matchesOccasionTag).toList();
    final usedOccasionFilter =
        selectedOccasion != 'All' && occasionMatches.isNotEmpty;
    final sourcePool = usedOccasionFilter ? occasionMatches : weatherFiltered;

    final tops = sourcePool
        .where((item) => resolveOutfitSlot(item['category']?.toString()) == 'top')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final bottoms = sourcePool
        .where(
          (item) => resolveOutfitSlot(item['category']?.toString()) == 'bottom',
        )
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final dresses = sourcePool
        .where(
          (item) => resolveOutfitSlot(item['category']?.toString()) == 'dress',
        )
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final outerwearList =
        (selectedWeather == 'Cold' || selectedWeather == 'Rainy')
            ? (sourcePool
                .where(
                  (item) =>
                      resolveOutfitSlot(item['category']?.toString()) ==
                      'outerwear',
                )
                .toList()
              ..sort((a, b) => wearCount(a).compareTo(wearCount(b))))
            : <Map<String, dynamic>>[];

    final outfits = <Map<String, dynamic>>[];
    final weatherNote = usedWeatherFilter
        ? ' and suited for $selectedWeather weather'
        : '';

    final effectiveTitle = selectedOccasion == 'All'
        ? 'Curated'
        : selectedOccasion;

    for (final dress in dresses) {
      final w = wearCount(dress);
      outfits.add({
        'title': '$effectiveTitle Dress Look',
        'items': [dress],
        'totalWear': w,
        'reason':
            'Rule-based match: standalone dress with $w recorded wear(s) for $effectiveTitle$weatherNote.',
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
          'title': '$effectiveTitle Combination',
          'items': items,
          'totalWear': totalWear,
          'reason':
              'Rule-based match: prioritizes least-worn pieces ($totalWear combined wears) for $effectiveTitle$weatherNote.',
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
          apiClient: widget.apiClient,
          initialOccasion: selectedOccasion == 'All' ? 'Casual' : selectedOccasion,
          onSave: (title, occasion, season, selectedIds) async {
            var savedEntry = <String, dynamic>{
              'id': 'local_${DateTime.now().microsecondsSinceEpoch}',
              'title': title,
              'occasion': occasion,
              'season': season,
              'isFavorite': false,
              'itemIds': selectedIds,
            };

            var syncedRemotely = false;
            if (widget.isAuthenticated && widget.apiClient != null) {
              final remoteIds = selectedIds
                  .where((id) => !OfflineSyncService.isTemporaryLocalId(id))
                  .toList();
              if (remoteIds.isNotEmpty && remoteIds.length == selectedIds.length) {
                try {
                  final created = await widget.apiClient!.createOutfit(
                    name: title,
                    occasion: occasion,
                    season: season,
                    clothingItemIds: remoteIds,
                  );
                  savedEntry['id'] = created.id;
                  syncedRemotely = true;
                } on ApiException catch (e) {
                  if (e.isUnauthorized) {
                    await widget.onSessionExpired?.call();
                  }
                  debugPrint('Backend outfit create failed, queueing offline: $e');
                } catch (e) {
                  debugPrint('Backend outfit create failed, queueing offline: $e');
                }
              }
            }

            if (!syncedRemotely) {
              await OfflineSyncService.instance.enqueueOutfitCreate(
                localId: savedEntry['id'].toString(),
                name: title,
                occasion: occasion,
                season: season,
                clothingItemIds: selectedIds,
              );
              savedEntry['pendingSync'] = true;
            }

            final updated = [savedEntry, ..._plannedOutfits];
            await LocalWardrobeStorage.savePlannedOutfits(updated);
            if (!mounted) return;
            setState(() => _plannedOutfits = updated);
            AppFeedback.showSuccess(
              context,
              syncedRemotely
                  ? 'Planned outfit saved!'
                  : 'Planned outfit saved offline. Will sync when online.',
            );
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
        !OfflineSyncService.isTemporaryLocalId(id)) {
      try {
        await widget.apiClient!.deleteOutfit(id);
      } catch (e) {
        debugPrint('Backend outfit delete failed, queueing offline: $e');
        if (e is ApiException && e.isUnauthorized) {
          await widget.onSessionExpired?.call();
        }
        if (OfflineSyncService.isTransientFailure(e) ||
            (e is ApiException && e.isUnauthorized) ||
            (e is ApiException && !e.isNotFound) ||
            e is! ApiException) {
          await OfflineSyncService.instance.enqueueOutfitDelete(id);
        }
      }
    } else if (id.isNotEmpty) {
      await OfflineSyncService.instance.enqueueOutfitDelete(id);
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
      occasion: selectedOccasion == 'All' ? 'Casual' : selectedOccasion,
      weatherCondition: selectedWeather,
    );

    if (!mounted) return;
    setState(() {
      _wornItemsToday.addAll(itemIds);
    });

    AppFeedback.showSuccess(context, 'Outfit marked as reused!');
  }

  bool _isLookWornToday(CuratedOutfitLook look) {
    if (_wornLookbooksToday.contains(look.id)) return true;
    final matchedIds = look.matchedWardrobeItems
        .map((e) => e['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();
    return matchedIds.isNotEmpty &&
        matchedIds.every((id) => _wornItemsToday.contains(id));
  }

  Future<void> _markCuratedLookWornToday(CuratedOutfitLook look) async {
    final matchedIds = look.matchedWardrobeItems
        .map((e) => e['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();

    if (matchedIds.isNotEmpty) {
      final wornToday = await LocalWardrobeStorage.loadWornIdsForDate();
      final hasNew = matchedIds.any((id) => !wornToday.contains(id));
      if (!hasNew) {
        if (!mounted) return;
        setState(() => _wornItemsToday.addAll(matchedIds));
        AppFeedback.showWarning(
          context,
          'All matching wardrobe items in "${look.title}" are already logged today!',
        );
        return;
      }

      await widget.onReused(
        matchedIds,
        occasion: look.occasion,
        weatherCondition: selectedWeather,
      );
      await LocalWardrobeStorage.logLookbookOutfitWornToday(look.id);
      if (!mounted) return;
      setState(() {
        _wornItemsToday.addAll(matchedIds);
        _wornLookbooksToday.add(look.id);
      });
      AppFeedback.showSuccess(
        context,
        'Logged "${look.title}" as worn today!',
      );
      return;
    }

    final newlyLogged = await LocalWardrobeStorage.logLookbookOutfitWornToday(
      look.id,
    );
    if (!mounted) return;
    if (!newlyLogged) {
      setState(() => _wornLookbooksToday.add(look.id));
      AppFeedback.showWarning(
        context,
        '"${look.title}" is already logged for today!',
      );
      return;
    }
    setState(() => _wornLookbooksToday.add(look.id));
    widget.onLookbookWearLogged?.call();
    AppFeedback.showSuccess(
      context,
      'Logged "${look.title}" as worn today!',
    );
  }

  @override
  Widget build(BuildContext context) {
    final pref = _effectiveGender;

    final Widget activeView;
    if (_loadingGender && pref == null) {
      activeView = const KeyedSubtree(
        key: ValueKey('discover_loading'),
        child: AppLoadingState(message: 'Loading your style preferences...'),
      );
    } else if (pref == null) {
      activeView = KeyedSubtree(
        key: const ValueKey('discover_gender_onboarding'),
        child: GenderSelectionView(
          onContinue: _handleOnboardingContinue,
        ),
      );
    } else {
      activeView = KeyedSubtree(
        key: const ValueKey('discover_personalized_feed'),
        child: _buildPersonalizedDiscover(pref),
      );
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 320),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.025),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: activeView,
    );
  }

  Widget _buildPersonalizedDiscover(StyleGenderPreference pref) {
    final outfits = _generateOutfits();
    final occasionOptions = OutfitRecommendationService.occasionFiltersFor(pref);
    final greetingName = (widget.userName?.trim().isNotEmpty ?? false)
        ? widget.userName!.trim()
        : 'Fashion Lover';

    return SafeSplashScope(
      child: ResponsiveBody(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // LUXURY EDITORIAL STYLIST HERO WITH PERSONALIZED GREETING
            EditorialCard(
              padding: const EdgeInsets.all(20),
              borderRadius: 22,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: AppColors.sageSoft,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.sageBorder),
                        ),
                        child: const Icon(
                          Icons.auto_awesome,
                          size: 22,
                          color: AppColors.deepForest,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Hello, $greetingName',
                              style: AppTypography.label(
                                color: AppColors.olive,
                                fontSize: 12,
                                letterSpacing: 0.4,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Discover Your Style',
                              style: AppTypography.mainHeading(
                                color: AppColors.charcoal,
                                fontSize: 28,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              'Tailored around your ${pref.editLabel.toLowerCase()} — explore any style freely.',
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
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      EditorialPillBadge(
                        icon: pref.icon,
                        label: pref.editLabel,
                        backgroundColor: AppColors.deepForest,
                        foregroundColor: AppColors.white,
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: _openEditPreference,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.warmIvory,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.tune_rounded,
                                size: 13.5,
                                color: AppColors.deepForest,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Change Preference',
                                style: AppTypography.label(
                                  color: AppColors.charcoal,
                                  fontSize: 11,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // STYLE FEED, OCCASION & WEATHER FILTERS
            EditorialCard(
              padding: const EdgeInsets.all(18),
              borderRadius: 20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Style feed',
                    style: AppTypography.cardTitle(
                      color: AppColors.charcoal,
                      fontSize: 15.5,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Defaulted to your preference — switch anytime to explore all styles',
                    style: AppTypography.body(
                      color: AppColors.mutedText,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _styleFeedChip(
                        label: 'For You',
                        selected:
                            !_exploreAllStyles && _styleBrowseOverride == null,
                        onTap: () {
                          setState(() {
                            _exploreAllStyles = false;
                            _styleBrowseOverride = null;
                          });
                          _refreshTopRecommendations();
                        },
                      ),
                      _styleFeedChip(
                        label: 'All Styles',
                        selected: _exploreAllStyles,
                        onTap: () {
                          setState(() {
                            _exploreAllStyles = true;
                            _styleBrowseOverride = null;
                          });
                          _refreshTopRecommendations();
                        },
                      ),
                      _styleFeedChip(
                        label: 'Male',
                        selected: !_exploreAllStyles &&
                            _styleBrowseOverride == StyleGenderPreference.male,
                        onTap: () {
                          setState(() {
                            _exploreAllStyles = false;
                            _styleBrowseOverride = StyleGenderPreference.male;
                          });
                          _refreshTopRecommendations();
                        },
                      ),
                      _styleFeedChip(
                        label: 'Female',
                        selected: !_exploreAllStyles &&
                            _styleBrowseOverride ==
                                StyleGenderPreference.female,
                        onTap: () {
                          setState(() {
                            _exploreAllStyles = false;
                            _styleBrowseOverride = StyleGenderPreference.female;
                          });
                          _refreshTopRecommendations();
                        },
                      ),
                      _styleFeedChip(
                        label: 'Unisex',
                        selected: !_exploreAllStyles &&
                            _styleBrowseOverride ==
                                StyleGenderPreference.preferNotToSay,
                        onTap: () {
                          setState(() {
                            _exploreAllStyles = false;
                            _styleBrowseOverride =
                                StyleGenderPreference.preferNotToSay;
                          });
                          _refreshTopRecommendations();
                        },
                      ),
                    ],
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(),
                  ),
                  Text(
                    'Choose an occasion',
                    style: AppTypography.cardTitle(
                      color: AppColors.charcoal,
                      fontSize: 15.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: occasionOptions.map((value) {
                      final isSelected = selectedOccasion == value;
                      return ChoiceChip(
                        label: Text(value),
                        selected: isSelected,
                        selectedColor: AppColors.deepForest,
                        backgroundColor: AppColors.white,
                        side: BorderSide(
                          color: isSelected
                              ? AppColors.deepForest
                              : AppColors.border,
                        ),
                        labelStyle: AppTypography.body(
                          color:
                              isSelected ? AppColors.white : AppColors.charcoal,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.w500,
                          fontSize: 13,
                        ),
                        onSelected: (_) {
                          setState(() => selectedOccasion = value);
                          _refreshTopRecommendations();
                        },
                      );
                    }).toList(),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Divider(),
                  ),
                  Text(
                    'Weather preference',
                    style: AppTypography.cardTitle(
                      color: AppColors.charcoal,
                      fontSize: 15.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: OutfitRecommendationService.allWeatherFilters
                        .map((value) {
                      final isSelected = selectedWeather == value;
                      return ChoiceChip(
                        label: Text(value),
                        selected: isSelected,
                        selectedColor: AppColors.softBeige,
                        backgroundColor: AppColors.white,
                        side: BorderSide(
                          color: isSelected
                              ? AppColors.deepForest
                              : AppColors.border,
                        ),
                        labelStyle: AppTypography.body(
                          color: isSelected
                              ? AppColors.deepForest
                              : AppColors.charcoal,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.w500,
                          fontSize: 13,
                        ),
                        onSelected: (_) {
                          setState(() => selectedWeather = value);
                          _refreshTopRecommendations();
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            AppStatusBanner(
              kind: widget.isAuthenticated && _topRecommendationsError != null
                  ? FeedbackKind.warning
                  : FeedbackKind.info,
              message: widget.isAuthenticated
                  ? (_topRecommendationsError != null
                      ? 'Could not load backend recommendations: $_topRecommendationsError'
                      : (_usedBackendApi && _topRecommendations.isNotEmpty
                          ? 'Showing personalized backend recommendations for ${pref.label} (${selectedOccasion == 'All' ? 'all occasions' : selectedOccasion}, $selectedWeather).'
                          : 'No saved backend recommendations match ${selectedOccasion == 'All' ? 'all occasions' : selectedOccasion} ($selectedWeather) yet. Tap "Generate AI Looks" below to create new outfits.'))
                  : 'Offline style guide active for ${_exploreAllStyles ? 'all styles' : (_styleBrowseOverride ?? pref).editLabel}. Sign in to generate and sync backend AI recommendations.',
            ),
            const SizedBox(height: 22),

            // TOP 3 PERSONALIZED OUTFIT RECOMMENDATIONS
            AppSectionHeader(
              kicker: _exploreAllStyles
                  ? 'All Styles Lookbook'
                  : (_styleBrowseOverride ?? pref).editLabel,
              title: 'Top 3 Outfit Recommendations',
              subtitle:
                  'Ranked for $selectedOccasion • $selectedWeather${widget.clothes.isNotEmpty ? ' • matched with your closet where available' : ''}',
              trailing: EditorialPillBadge(
                label: widget.isAuthenticated
                    ? (_topRecommendationsError != null
                        ? 'Sync Error'
                        : 'Backend API')
                    : 'Offline Guide',
                backgroundColor: widget.isAuthenticated
                    ? (_topRecommendationsError != null
                        ? AppColors.dangerBg
                        : AppColors.sageSoft)
                    : AppColors.warmBeige,
                foregroundColor: widget.isAuthenticated &&
                        _topRecommendationsError != null
                    ? AppColors.danger
                    : AppColors.forestDeep,
              ),
            ),
            const SizedBox(height: 12),

            if (_loadingRecommendations)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: CircularProgressIndicator(color: AppColors.forest),
                ),
              )
            else if (widget.isAuthenticated && _topRecommendationsError != null)
              AppErrorState(
                title: 'Recommendations unavailable',
                message: _topRecommendationsError!,
                onRetry: _refreshTopRecommendations,
              )
            else if (widget.isAuthenticated && _topRecommendations.isEmpty)
              AppEmptyState(
                icon: Icons.auto_awesome_outlined,
                title: 'No matching recommendations yet',
                message:
                    'Generate personalized AI outfits for ${selectedOccasion == 'All' ? 'all occasions' : selectedOccasion} ($selectedWeather) from your wardrobe.',
                actionLabel: _generatingRecommendations
                    ? 'Generating...'
                    : 'Generate AI Looks',
                onAction: _generatingRecommendations
                    ? null
                    : _generateRemoteRecommendations,
              )
            else
              ..._topRecommendations.asMap().entries.map((entry) {
                return _buildTopRecommendationCard(
                  rank: entry.key + 1,
                  look: entry.value,
                );
              }),

            const SizedBox(height: 22),

            if (widget.isAuthenticated && widget.apiClient != null) ...[
              AppSectionHeader(
                kicker: 'Backend AI',
                title: 'AI Outfit Recommendations',
                subtitle: 'Synced with ReWear backend recommender',
                trailing: TextButton.icon(
                  onPressed: _generatingRecommendations
                      ? null
                      : _generateRemoteRecommendations,
                  icon: _generatingRecommendations
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.deepForest,
                          ),
                        )
                      : const Icon(Icons.auto_awesome, size: 17),
                  label: const Text('Generate AI Looks'),
                ),
              ),
              const SizedBox(height: 10),
              if (_loadingRemoteRecommendations)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: CircularProgressIndicator(
                      color: AppColors.deepForest,
                    ),
                  ),
                )
              else if (_recommendationsError != null &&
                  _remoteRecommendations.isEmpty)
                AppStatusBanner(
                  kind: FeedbackKind.warning,
                  message: _recommendationsError!,
                )
              else if (_remoteRecommendations.isEmpty)
                const AppStatusBanner(
                  kind: FeedbackKind.info,
                  message:
                      'Tap "Generate AI Looks" to get personalized recommendations from the backend.',
                )
              else
                ..._remoteRecommendations.map((rec) {
                  final resolvedItems = _resolveItemsForRecommendation(rec);
                  return EditorialCard(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                rec.title,
                                style: const TextStyle(
                                  color: AppColors.deepForest,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            if (rec.confidenceScore != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.warmBeige,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  '${(rec.confidenceScore! * 100).round()}%',
                                  style: const TextStyle(
                                    color: AppColors.deepForest,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ...resolvedItems.map(_buildClothingRow),
                        if (rec.description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          AppStatusBanner(
                            kind: FeedbackKind.info,
                            message: rec.description,
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: rec.isSaved
                                    ? null
                                    : () => _saveRecommendationAsOutfit(rec),
                                icon: Icon(
                                  rec.isSaved
                                      ? Icons.bookmark_added
                                      : Icons.bookmark_add_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  rec.isSaved ? 'Saved' : 'Save Outfit',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              onPressed: () => _dismissRecommendation(rec),
                              tooltip: 'Dismiss recommendation',
                              icon: const Icon(
                                Icons.close,
                                color: AppColors.mutedText,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              const SizedBox(height: 22),
            ],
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
                          builder: (context) => VirtualTryOnPage(
                            apiClient: widget.apiClient,
                            isAuthenticated: widget.isAuthenticated,
                            onSessionExpired: widget.onSessionExpired,
                          ),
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

  Widget _styleFeedChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      selectedColor: AppColors.sageSoft,
      backgroundColor: AppColors.white,
      side: BorderSide(
        color: selected ? AppColors.forest : AppColors.border,
        width: selected ? 1.4 : 1,
      ),
      labelStyle: TextStyle(
        color: selected ? AppColors.forestDeep : AppColors.charcoal,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      onSelected: (_) => onTap(),
    );
  }

  Widget _buildTopRecommendationCard({
    required int rank,
    required CuratedOutfitLook look,
  }) {
    final wornToday = _isLookWornToday(look);

    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      borderRadius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              EditorialPillBadge(
                label: '#$rank ${rank == 1 ? 'Top Pick' : 'Pick'}',
                backgroundColor: AppColors.deepForest,
                foregroundColor: AppColors.white,
              ),
              EditorialPillBadge(
                label: look.styleBadgeLabel,
                backgroundColor: AppColors.sageSoft,
                foregroundColor: AppColors.deepForest,
                borderColor: AppColors.sageBorder,
              ),
              EditorialPillBadge(
                label: look.occasion,
                backgroundColor: AppColors.warmIvory,
                foregroundColor: AppColors.charcoal,
                borderColor: AppColors.border,
              ),
              if (look.compatibilityPercent != null)
                EditorialPillBadge(
                  label: '${look.compatibilityPercent}% Match',
                  backgroundColor: AppColors.sageSoft,
                  foregroundColor: AppColors.deepForest,
                  borderColor: AppColors.sageBorder,
                ),
            ],
          ),
          const SizedBox(height: 12),
          OutfitVisualPreview(
            look: look,
            apiClient: widget.apiClient,
          ),
          const SizedBox(height: 14),
          Text(
            look.title,
            style: AppTypography.sectionHeading(
              color: AppColors.charcoal,
              fontSize: 20,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            look.description,
            style: AppTypography.body(
              color: AppColors.mutedText,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: look.pieces.map((piece) {
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: AppColors.warmIvory,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                child: Text(
                  piece.name,
                  style: AppTypography.label(
                    color: AppColors.charcoal,
                    fontSize: 11.5,
                    letterSpacing: 0.1,
                  ),
                ),
              );
            }).toList(),
          ),
          if (look.matchedWardrobeItems.isNotEmpty) ...[
            const SizedBox(height: 10),
            AppStatusBanner(
              kind: FeedbackKind.success,
              message:
                  'Matched ${look.matchedWardrobeItems.length} item(s) from your wardrobe: ${look.matchedWardrobeItems.map((e) => e['name'] ?? 'Item').join(', ')}.',
            ),
          ] else ...[
            const SizedBox(height: 10),
            Text(
              look.sourceLabel,
              style: AppTypography.editorialAccent(
                color: AppColors.olive,
                fontSize: 13.5,
              ),
            ),
          ],
          const SizedBox(height: 14),
          LuxuryPressScale(
            onTap: () => _markCuratedLookWornToday(look),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () => _markCuratedLookWornToday(look),
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      wornToday ? AppColors.sageSoft : AppColors.deepForest,
                  foregroundColor:
                      wornToday ? AppColors.deepForest : AppColors.white,
                ),
                icon: Icon(
                  wornToday
                      ? Icons.check_circle_outline
                      : Icons.checkroom_outlined,
                  size: 18,
                ),
                label: Text(wornToday ? 'Worn Today ✓' : 'Wore This Today'),
              ),
            ),
          ),
        ],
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
                        itemId: item['id']?.toString(),
                        apiClient: widget.apiClient,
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
            itemId: item['id']?.toString(),
            apiClient: widget.apiClient,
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
  final ApiClient? apiClient;
  final String initialOccasion;
  final Future<void> Function(
    String title,
    String occasion,
    String season,
    List<String> selectedIds,
  ) onSave;

  const _OutfitPlannerSheet({
    required this.clothes,
    this.apiClient,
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
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _occasion = widget.initialOccasion;
  }

  String? _currentSlotConflict() {
    final selectedCategories = widget.clothes
        .where((item) => _selectedIds.contains(item['id']?.toString() ?? ''))
        .map((item) => item['category']?.toString());
    return validateOutfitSlotCompatibility(selectedCategories);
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
                    items: OutfitRecommendationService.allOccasionFilters
                        .where((o) => o != 'All')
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
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              AppStatusBanner(
                kind: FeedbackKind.warning,
                message: _validationError!,
              ),
            ],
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
                        itemId: item['id']?.toString(),
                        apiClient: widget.apiClient,
                        imageBase64: item['imageBase64']?.toString() ?? '',
                        imageUrl: item['imageUrl']?.toString() ??
                            item['image_url']?.toString() ??
                            '',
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
                      subtitle: Text(
                        categoryDisplayLabel(item['category']?.toString()),
                      ),
                      onChanged: id.isEmpty
                          ? null
                          : (val) {
                              setState(() {
                                if (val == true) {
                                  _selectedIds.add(id);
                                } else {
                                  _selectedIds.remove(id);
                                }
                                _validationError = _currentSlotConflict();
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
                onPressed: _saving || _validationError != null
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
                        final conflict = _currentSlotConflict();
                        if (conflict != null) {
                          setState(() => _validationError = conflict);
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
