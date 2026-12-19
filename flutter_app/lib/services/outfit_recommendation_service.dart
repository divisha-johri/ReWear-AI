// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/wardrobe_constants.dart';
import '../models/outfit_recommendation.dart';
import '../models/style_preference.dart';
import 'api_client.dart';

/// Visual piece representation inside a curated outfit recommendation card.
class OutfitPieceVisual {
  final String name;
  final String category;
  final Color swatchColor;
  final IconData icon;

  const OutfitPieceVisual({
    required this.name,
    required this.category,
    required this.swatchColor,
    required this.icon,
  });
}

/// Complete recommendation entry displayed in Discover's Top 3 section.
class CuratedOutfitLook {
  final String id;
  final String title;
  final String description;
  final String occasion;
  final List<String> weatherTags;
  final StyleGenderPreference genderCategory;
  final List<OutfitPieceVisual> pieces;
  final List<Map<String, dynamic>> matchedWardrobeItems;
  final String? remoteImageUrl;
  final String? assetImagePath;
  final bool isMockData;
  final String sourceLabel;
  final int? compatibilityPercent;

  const CuratedOutfitLook({
    required this.id,
    required this.title,
    required this.description,
    required this.occasion,
    required this.weatherTags,
    required this.genderCategory,
    required this.pieces,
    this.matchedWardrobeItems = const [],
    this.remoteImageUrl,
    this.assetImagePath,
    this.isMockData = true,
    this.sourceLabel = 'Offline Style Guide',
    this.compatibilityPercent,
  });

  String get styleBadgeLabel {
    switch (genderCategory) {
      case StyleGenderPreference.male:
        return "Men's Style";
      case StyleGenderPreference.female:
        return "Women's Style";
      case StyleGenderPreference.preferNotToSay:
        return 'Unisex Style';
    }
  }
}

class RecommendationFetchResult {
  final List<CuratedOutfitLook> topLooks;
  final bool usedBackendApi;
  final String? errorMessage;
  final bool sessionExpired;

  const RecommendationFetchResult({
    required this.topLooks,
    required this.usedBackendApi,
    this.errorMessage,
    this.sessionExpired = false,
  });
}

/// Provides gender-aware outfit recommendations with live backend API calls
/// when authenticated and an offline style-guide fallback for signed-out use.
class OutfitRecommendationService {
  OutfitRecommendationService._();

  static const List<String> allOccasionFilters = [
    'All',
    'Casual',
    'College',
    'Work',
    'Party',
    'Date',
    'Ethnic',
    'Formal',
    'Traditional',
    'Streetwear',
    'Western',
  ];

  static const List<String> allWeatherFilters = [
    'Any weather',
    'Hot',
    'Cold',
    'Rainy',
  ];

  /// Returns ordered occasion chips prioritizing styles aligned with [preference]
  /// while keeping every occasion accessible.
  static List<String> occasionFiltersFor(StyleGenderPreference preference) {
    final ordered = <String>['All', ...preference.preferredOccasions];
    for (final occ in allOccasionFilters) {
      if (!ordered.contains(occ)) {
        ordered.add(occ);
      }
    }
    return ordered;
  }

  /// Fetches Top 3 recommendations from `GET /recommendations` when authenticated;
  /// returns an error result (never fake mock outfits) if the backend request fails,
  /// and uses the offline style guide only when signed out.
  static Future<RecommendationFetchResult> fetchTopRecommendations({
    required StyleGenderPreference userPreference,
    StyleGenderPreference? styleOverride,
    bool exploreAllStyles = false,
    required String occasion,
    required String weather,
    required List<Map<String, dynamic>> wardrobe,
    ApiClient? apiClient,
    bool isAuthenticated = false,
    Future<void> Function()? onSessionExpired,
  }) async {
    final effectiveStyle = exploreAllStyles
        ? null
        : (styleOverride ?? userPreference);

    if (apiClient != null && isAuthenticated) {
      try {
        // Always use read-only GET /recommendations during passive loads and
        // filter changes so browsing never creates duplicate DB records.
        final page = await apiClient.getRecommendationsPage(
          genderPreference: effectiveStyle?.apiValue,
          occasion: occasion,
          weatherCondition: weather,
        );
        final remote = page.items.where((rec) {
          return _matchesPersistedContext(
            rec,
            occasion: occasion,
            weather: weather,
            effectiveStyle: effectiveStyle,
            exploreAllStyles: exploreAllStyles,
          );
        }).toList();
        final mapped = remote.take(3).map((rec) {
          return _fromApiRecommendation(
            rec,
            effectiveStyle ?? userPreference,
            wardrobe,
          );
        }).toList();
        return RecommendationFetchResult(
          topLooks: mapped,
          usedBackendApi: true,
        );
      } on ApiException catch (e) {
        if (e.isUnauthorized) {
          await onSessionExpired?.call();
        }
        return RecommendationFetchResult(
          topLooks: const [],
          usedBackendApi: false,
          errorMessage: e.message,
          sessionExpired: e.isUnauthorized,
        );
      } catch (e) {
        return RecommendationFetchResult(
          topLooks: const [],
          usedBackendApi: false,
          errorMessage: e.toString(),
        );
      }
    }

    final fallback = _rankMockLookbook(
      userPreference: userPreference,
      styleOverride: styleOverride,
      exploreAllStyles: exploreAllStyles,
      occasion: occasion,
      weather: weather,
      wardrobe: wardrobe,
    );

    return RecommendationFetchResult(
      topLooks: fallback,
      usedBackendApi: false,
    );
  }

  static bool _matchesPersistedContext(
    OutfitRecommendation rec, {
    required String occasion,
    required String weather,
    required StyleGenderPreference? effectiveStyle,
    required bool exploreAllStyles,
  }) {
    if (rec.isDismissed) return false;

    if (occasion != 'All' && rec.occasion.trim().isNotEmpty) {
      if (rec.occasion.trim().toLowerCase() != occasion.trim().toLowerCase()) {
        return false;
      }
    }

    if (weather != 'Any weather') {
      final rawWeather = rec.weatherCondition?.trim() ?? '';
      if (rawWeather.isNotEmpty) {
        final recWeather = normalizeWeatherConditionForBackend(rawWeather);
        final reqWeather = normalizeWeatherConditionForBackend(weather);
        if (recWeather != reqWeather &&
            rawWeather.toLowerCase() != weather.trim().toLowerCase()) {
          return false;
        }
      }
    }

    if (!exploreAllStyles && effectiveStyle != null) {
      final rawGender = rec.context?['gender_preference']?.toString().trim().toLowerCase();
      if (rawGender != null && rawGender.isNotEmpty) {
        if (rawGender != effectiveStyle.apiValue &&
            !(effectiveStyle == StyleGenderPreference.preferNotToSay &&
                rawGender == 'unisex')) {
          return false;
        }
      }
    }

    return true;
  }

  static CuratedOutfitLook _fromApiRecommendation(
    OutfitRecommendation rec,
    StyleGenderPreference style,
    List<Map<String, dynamic>> wardrobe,
  ) {
    final matched = <Map<String, dynamic>>[];
    if (rec.items.isNotEmpty) {
      for (final apiItem in rec.items) {
        final localMatch = wardrobe.cast<Map<String, dynamic>?>().firstWhere(
              (w) => w?['id']?.toString() == apiItem.id,
              orElse: () => null,
            );
        matched.add(localMatch ?? apiItem.toLocalMap());
      }
    } else {
      matched.addAll(
        wardrobe
            .where((item) => rec.clothingItemIds.contains(item['id']?.toString()))
            .toList(),
      );
    }

    return CuratedOutfitLook(
      id: rec.id.isNotEmpty ? rec.id : 'api_${rec.title.hashCode}',
      title: rec.title,
      description: rec.description.isNotEmpty
          ? rec.description
          : 'Personalized recommendation from the ReWear backend service.',
      occasion: rec.occasion.isNotEmpty ? rec.occasion : 'Casual',
      weatherTags: const ['Any weather'],
      genderCategory: style,
      compatibilityPercent: rec.compatibilityPercent,
      pieces: matched.isNotEmpty
          ? matched.take(4).map((item) {
              return OutfitPieceVisual(
                name: item['name']?.toString() ?? 'Garment',
                category: categoryDisplayLabel(item['category']?.toString()),
                swatchColor: _colorFromName(item['color']?.toString()),
                icon: _iconForCategory(item['category']?.toString()),
              );
            }).toList()
          : const [
              OutfitPieceVisual(
                name: 'Curated Top',
                category: 'Tops',
                swatchColor: Color(0xFF244C3A),
                icon: Icons.checkroom_outlined,
              ),
              OutfitPieceVisual(
                name: 'Tailored Bottom',
                category: 'Bottoms',
                swatchColor: Color(0xFFEDE4D5),
                icon: Icons.straighten_outlined,
              ),
            ],
      matchedWardrobeItems: matched,
      remoteImageUrl: rec.imageUrl,
      isMockData: false,
      sourceLabel: 'Backend AI Recommender',
    );
  }

  static List<CuratedOutfitLook> _rankMockLookbook({
    required StyleGenderPreference userPreference,
    StyleGenderPreference? styleOverride,
    required bool exploreAllStyles,
    required String occasion,
    required String weather,
    required List<Map<String, dynamic>> wardrobe,
  }) {
    final targetStyle = styleOverride ?? userPreference;
    final scored = <(int score, CuratedOutfitLook look)>[];

    for (final look in _mockCatalog) {
      if (!exploreAllStyles &&
          targetStyle == StyleGenderPreference.male &&
          look.pieces.any(
            (p) => resolveOutfitSlot(p.category) == 'dress' ||
                normalizeToMvpCategory(p.category) == 'skirt',
          )) {
        continue;
      }

      var score = 0;

      if (exploreAllStyles) {
        if (look.genderCategory == userPreference) {
          score += 18;
        } else {
          score += 10;
        }
      } else {
        if (look.genderCategory == targetStyle) {
          score += 60;
        } else if (look.genderCategory ==
            StyleGenderPreference.preferNotToSay) {
          score += 20;
        } else {
          score -= 40;
        }
      }

      if (occasion == 'All') {
        score += 12;
      } else if (look.occasion.toLowerCase() == occasion.toLowerCase()) {
        score += 80;
      } else if (_isRelatedOccasion(look.occasion, occasion)) {
        score += 30;
      } else {
        score -= 25;
      }

      if (weather == 'Any weather' ||
          look.weatherTags.contains(weather) ||
          look.weatherTags.contains('Any weather')) {
        score += 20;
      }

      final matched = _matchWardrobeItems(look, wardrobe);
      if (matched.isNotEmpty) {
        score += 12 + matched.length * 4;
      }

      scored.add((
        score,
        CuratedOutfitLook(
          id: look.id,
          title: look.title,
          description: look.description,
          occasion: look.occasion,
          weatherTags: look.weatherTags,
          genderCategory: look.genderCategory,
          pieces: look.pieces,
          matchedWardrobeItems: matched,
          assetImagePath: look.assetImagePath ?? _defaultAssetFor(look),
          isMockData: true,
          sourceLabel: matched.isNotEmpty
              ? 'Offline Style Guide • Closet Match'
              : 'Offline Style Guide',
        ),
      ));
    }

    scored.sort((a, b) => b.$1.compareTo(a.$1));

    // Ensure Top 3 includes diverse looks without repeating identical IDs.
    final result = <CuratedOutfitLook>[];
    final seenOccasions = <String>{};

    // First pass: prefer highest-scored unique looks; when occasion == 'All', diversify occasions.
    for (final entry in scored) {
      if (result.length >= 3) break;
      final look = entry.$2;
      if (occasion == 'All' &&
          seenOccasions.contains(look.occasion) &&
          scored.where((e) => !seenOccasions.contains(e.$2.occasion)).isNotEmpty) {
        continue;
      }
      result.add(look);
      seenOccasions.add(look.occasion);
    }

    for (final entry in scored) {
      if (result.length >= 3) break;
      if (!result.any((r) => r.id == entry.$2.id)) {
        result.add(entry.$2);
      }
    }

    return result;
  }

  static bool _isRelatedOccasion(String a, String b) {
    final la = a.toLowerCase();
    final lb = b.toLowerCase();
    if ((la == 'formal' && lb == 'work') || (la == 'work' && lb == 'formal')) {
      return true;
    }
    if ((la == 'casual' && lb == 'college') ||
        (la == 'college' && lb == 'casual')) {
      return true;
    }
    if ((la == 'traditional' && lb == 'ethnic') ||
        (la == 'ethnic' && lb == 'traditional')) {
      return true;
    }
    if ((la == 'streetwear' && lb == 'college') ||
        (la == 'college' && lb == 'streetwear')) {
      return true;
    }
    if ((la == 'party' && lb == 'date') ||
        (la == 'date' && lb == 'party') ||
        (la == 'casual' && lb == 'date') ||
        (la == 'date' && lb == 'casual')) {
      return true;
    }
    return false;
  }

  static List<Map<String, dynamic>> _matchWardrobeItems(
    CuratedOutfitLook look,
    List<Map<String, dynamic>> wardrobe,
  ) {
    if (wardrobe.isEmpty) return const [];
    final matched = <Map<String, dynamic>>[];
    final usedIds = <String>{};

    for (final piece in look.pieces) {
      final pieceBucket = categoryFilterBucket(piece.category);
      final candidate = wardrobe.where((item) {
        final id = item['id']?.toString() ?? '';
        if (usedIds.contains(id)) return false;
        return categoryFilterBucket(item['category']?.toString()) ==
            pieceBucket;
      }).toList()
        ..sort((a, b) {
          final aw = (a['wearCount'] as num?)?.toInt() ?? 0;
          final bw = (b['wearCount'] as num?)?.toInt() ?? 0;
          return aw.compareTo(bw);
        });

      if (candidate.isNotEmpty) {
        final pick = candidate.first;
        final id = pick['id']?.toString() ?? '';
        if (id.isNotEmpty) usedIds.add(id);
        matched.add(pick);
      }
    }

    return matched;
  }

  static String _defaultAssetFor(CuratedOutfitLook look) {
    final occ = look.occasion.toLowerCase();
    switch (look.genderCategory) {
      case StyleGenderPreference.male:
        if (occ == 'formal' || occ == 'streetwear' || occ == 'party') {
          return 'assets/images/look_male_tailored.jpg';
        }
        return 'assets/images/look_male_casual.jpg';
      case StyleGenderPreference.female:
        if (occ == 'traditional' || occ == 'ethnic') {
          return 'assets/images/look_female_ethnic.jpg';
        }
        return 'assets/images/look_female_editorial.jpg';
      case StyleGenderPreference.preferNotToSay:
        return 'assets/images/look_unisex_capsule.jpg';
    }
  }

  static Color _colorFromName(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'beige':
        return const Color(0xFFEDE4D5);
      case 'black':
        return const Color(0xFF1F1F1F);
      case 'white':
        return const Color(0xFFF6F4EF);
      case 'navy':
        return const Color(0xFF1F3A5F);
      case 'blue':
        return const Color(0xFF3B6E8C);
      case 'olive':
        return const Color(0xFF4F6D4A);
      case 'green':
        return const Color(0xFF244C3A);
      case 'red':
        return const Color(0xFF9E3B42);
      case 'brown':
        return const Color(0xFF7C5338);
      case 'grey':
      case 'gray':
        return const Color(0xFF7A7D7A);
      default:
        return const Color(0xFFA8BFA5);
    }
  }

  static IconData _iconForCategory(String? category) {
    switch (categoryFilterBucket(category).toLowerCase()) {
      case 'tops':
        return Icons.checkroom_outlined;
      case 'bottoms':
        return Icons.straighten_outlined;
      case 'dresses':
        return Icons.woman_2_outlined;
      case 'outerwear':
        return Icons.layers_outlined;
      case 'shoes':
        return Icons.ice_skating_outlined;
      case 'accessories':
        return Icons.watch_outlined;
      default:
        return Icons.style_outlined;
    }
  }

  static const List<CuratedOutfitLook> _mockCatalog = [
    // ---------------- MALE ----------------
    CuratedOutfitLook(
      id: 'male_casual_linen',
      title: 'Relaxed Linen Weekend',
      description:
          'Breathable sage linen shirt paired with sand chinos and clean leather loafers for effortless daytime comfort.',
      occasion: 'Casual',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Sage Linen Shirt',
          category: 'Tops',
          swatchColor: Color(0xFF6B8568),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Sand Tailored Chinos',
          category: 'Bottoms',
          swatchColor: Color(0xFFDCCBB1),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Tan Loafers',
          category: 'Shoes',
          swatchColor: Color(0xFF8C5E3C),
          icon: Icons.directions_walk_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'male_casual_denim',
      title: 'Crisp Tee & Indigo Denim',
      description:
          'Heavyweight ivory crewneck layered under an olive overshirt with straight-fit indigo denim.',
      occasion: 'College',
      weatherTags: ['Cold', 'Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Olive Overshirt',
          category: 'Outerwear',
          swatchColor: Color(0xFF4F6D4A),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Ivory Crewneck Tee',
          category: 'Tops',
          swatchColor: Color(0xFFF3ECE0),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Indigo Straight Jeans',
          category: 'Bottoms',
          swatchColor: Color(0xFF273E5C),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'male_formal_suit',
      title: 'Tailored Forest & Charcoal Edit',
      description:
          'Sharp charcoal wool trousers, crisp white poplin shirt, and a structured forest blazer for meetings or formal events.',
      occasion: 'Formal',
      weatherTags: ['Cold', 'Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Forest Structured Blazer',
          category: 'Outerwear',
          swatchColor: Color(0xFF244C3A),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'White Poplin Shirt',
          category: 'Tops',
          swatchColor: Color(0xFFF7F5F0),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Charcoal Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFF2E3230),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'male_work_oxford',
      title: 'Oxford Shirt & Pleated Trousers',
      description:
          'Smart-casual workday uniform combining a sky oxford button-down with beige pleated trousers and minimal watch.',
      occasion: 'Work',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Sky Oxford Shirt',
          category: 'Tops',
          swatchColor: Color(0xFF7FA3B8),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Beige Pleated Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFFE5D7C0),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Espresso Derby Shoes',
          category: 'Shoes',
          swatchColor: Color(0xFF5A3D2B),
          icon: Icons.directions_walk_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'male_traditional_kurta',
      title: 'Ivory Cotton Kurta & Churidar',
      description:
          'Classic handspun ivory kurta accented with an olive Nehru jacket and handcrafted mojari footwear.',
      occasion: 'Traditional',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Olive Nehru Jacket',
          category: 'Outerwear',
          swatchColor: Color(0xFF3E5A44),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Ivory Handspun Kurta',
          category: 'Tops',
          swatchColor: Color(0xFFF6EFE2),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Cream Churidar Pants',
          category: 'Bottoms',
          swatchColor: Color(0xFFEAE0CE),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'male_streetwear_cargo',
      title: 'Utility Jacket & Relaxed Cargos',
      description:
          'Street-ready cropped utility jacket over a boxy charcoal tee with olive cargo pants and retro sneakers.',
      occasion: 'Streetwear',
      weatherTags: ['Cold', 'Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Sand Utility Jacket',
          category: 'Outerwear',
          swatchColor: Color(0xFFCBBBA0),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Boxy Charcoal Tee',
          category: 'Tops',
          swatchColor: Color(0xFF313533),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Olive Cargo Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFF4F5D46),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'male_party_evening',
      title: 'Midnight Textured Shirt & Blazer',
      description:
          'Evening-ready deep espresso textured shirt with a tailored black blazer and slim tapered trousers.',
      occasion: 'Party',
      weatherTags: ['Cold', 'Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.male,
      pieces: [
        OutfitPieceVisual(
          name: 'Midnight Tailored Blazer',
          category: 'Outerwear',
          swatchColor: Color(0xFF1D2421),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Textured Silk Shirt',
          category: 'Tops',
          swatchColor: Color(0xFF6B4C3B),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Slim Black Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFF232524),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),

    // ---------------- FEMALE ----------------
    CuratedOutfitLook(
      id: 'female_casual_coord',
      title: 'Breezy Sage Linen Co-Ord',
      description:
          'Relaxed sage linen camp shirt paired with matching wide-leg linen trousers and woven flats.',
      occasion: 'Casual',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Sage Linen Shirt',
          category: 'Tops',
          swatchColor: Color(0xFFA8BFA5),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Wide-Leg Linen Pants',
          category: 'Bottoms',
          swatchColor: Color(0xFF93AB90),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Woven Cream Mules',
          category: 'Shoes',
          swatchColor: Color(0xFFEBE0CC),
          icon: Icons.directions_walk_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'female_formal_blazer',
      title: 'Structured Blazer & Silk Shell',
      description:
          'Refined forest-green tailored blazer layered over a cream silk camisole and high-waisted beige trousers.',
      occasion: 'Formal',
      weatherTags: ['Cold', 'Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Forest Tailored Blazer',
          category: 'Outerwear',
          swatchColor: Color(0xFF244C3A),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Cream Silk Camisole',
          category: 'Tops',
          swatchColor: Color(0xFFFFF7EA),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Beige Tapered Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFFDFD1BA),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'female_traditional_saree',
      title: 'Handloom Cotton Saree Edit',
      description:
          'Earthy beige & sage handloom cotton saree styled with a deep-green blouse and classic oxidized silver studs.',
      occasion: 'Traditional',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Handloom Cotton Drape',
          category: 'Dresses',
          swatchColor: Color(0xFFEADCC5),
          icon: Icons.woman_2_outlined,
        ),
        OutfitPieceVisual(
          name: 'Deep Forest Blouse',
          category: 'Tops',
          swatchColor: Color(0xFF183B2D),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Silver Studs',
          category: 'Accessories',
          swatchColor: Color(0xFFB7BDB8),
          icon: Icons.watch_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'female_western_midi',
      title: 'Wrap Midi Dress & Denim Jacket',
      description:
          'Flattering terracotta wrap midi dress balanced with a light-wash cropped denim jacket for versatile day-to-evening wear.',
      occasion: 'Western',
      weatherTags: ['Hot', 'Cold', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Terracotta Wrap Midi',
          category: 'Dresses',
          swatchColor: Color(0xFFB5644C),
          icon: Icons.woman_2_outlined,
        ),
        OutfitPieceVisual(
          name: 'Cropped Denim Jacket',
          category: 'Outerwear',
          swatchColor: Color(0xFF567494),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Cream Block Heels',
          category: 'Shoes',
          swatchColor: Color(0xFFF1E6D4),
          icon: Icons.directions_walk_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'female_ethnic_kurta',
      title: 'Block-Print Kurta & Palazzo Set',
      description:
          'Botanical block-printed cotton kurta paired with airy cream palazzos and a sheer chanderi dupatta.',
      occasion: 'Ethnic',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Botanical Block Kurta',
          category: 'Tops',
          swatchColor: Color(0xFF3E6852),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Cream Cotton Palazzos',
          category: 'Bottoms',
          swatchColor: Color(0xFFF6EFE3),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Embroidered Juttis',
          category: 'Shoes',
          swatchColor: Color(0xFFC59B6D),
          icon: Icons.directions_walk_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'female_party_slip',
      title: 'Emerald Satin Slip & Trench',
      description:
          'Lustrous emerald satin slip dress paired with a draped warm-beige trench and minimalist gold hoops.',
      occasion: 'Party',
      weatherTags: ['Cold', 'Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Emerald Satin Slip',
          category: 'Dresses',
          swatchColor: Color(0xFF1E5641),
          icon: Icons.woman_2_outlined,
        ),
        OutfitPieceVisual(
          name: 'Warm Beige Trench',
          category: 'Outerwear',
          swatchColor: Color(0xFFDECBB0),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Gold Sculpted Hoops',
          category: 'Accessories',
          swatchColor: Color(0xFFD0A95E),
          icon: Icons.watch_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'female_work_poplin',
      title: 'Poplin Shirt & Pleated Midi',
      description:
          'Crisp striped poplin shirt tucked into an olive pleated midi skirt for polished campus or studio days.',
      occasion: 'Work',
      weatherTags: ['Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.female,
      pieces: [
        OutfitPieceVisual(
          name: 'Ivory Poplin Shirt',
          category: 'Tops',
          swatchColor: Color(0xFFF8F4EC),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Olive Pleated Skirt',
          category: 'Bottoms',
          swatchColor: Color(0xFF4F6D4A),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Tan Leather Tote',
          category: 'Accessories',
          swatchColor: Color(0xFF8C5E3C),
          icon: Icons.shopping_bag_outlined,
        ),
      ],
    ),

    // ---------------- PREFER NOT TO SAY (UNISEX / INCLUSIVE) ----------------
    CuratedOutfitLook(
      id: 'unisex_casual_overshirt',
      title: 'Organic Tee & Wide Trousers',
      description:
          'Versatile relaxed-fit organic cotton tee layered with a lightweight sand overshirt and straight wide-leg trousers.',
      occasion: 'Casual',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.preferNotToSay,
      pieces: [
        OutfitPieceVisual(
          name: 'Sand Linen Overshirt',
          category: 'Outerwear',
          swatchColor: Color(0xFFE3D5BE),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Organic Cream Tee',
          category: 'Tops',
          swatchColor: Color(0xFFFFF8ED),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Charcoal Wide Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFF333835),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'unisex_formal_monochrome',
      title: 'Minimalist Relaxed Suit',
      description:
          'Clean gender-neutral tailoring with a double-breasted forest jacket, fine mock-neck knit, and pleated trousers.',
      occasion: 'Formal',
      weatherTags: ['Cold', 'Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.preferNotToSay,
      pieces: [
        OutfitPieceVisual(
          name: 'Deep Forest Suit Jacket',
          category: 'Outerwear',
          swatchColor: Color(0xFF183B2D),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Oatmeal Mock-Neck Knit',
          category: 'Tops',
          swatchColor: Color(0xFFE7DEC9),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Tailored Forest Slacks',
          category: 'Bottoms',
          swatchColor: Color(0xFF244C3A),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'unisex_streetwear_hoodie',
      title: 'Heavyweight Hoodie & Utility Cargos',
      description:
          'Inclusive street silhouette featuring a sage heavyweight fleece hoodie, parachute cargos, and weather-ready sneakers.',
      occasion: 'Streetwear',
      weatherTags: ['Cold', 'Rainy', 'Any weather'],
      genderCategory: StyleGenderPreference.preferNotToSay,
      pieces: [
        OutfitPieceVisual(
          name: 'Sage Heavyweight Hoodie',
          category: 'Tops',
          swatchColor: Color(0xFF8AA487),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Slate Utility Cargos',
          category: 'Bottoms',
          swatchColor: Color(0xFF3E4441),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Off-White Sneakers',
          category: 'Shoes',
          swatchColor: Color(0xFFF2ECE1),
          icon: Icons.directions_walk_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'unisex_traditional_khadi',
      title: 'Handwoven Khadi Kurta Set',
      description:
          'Timeless breathable khadi kurta in warm cream paired with relaxed straight-cut trousers and a textured woven vest.',
      occasion: 'Traditional',
      weatherTags: ['Hot', 'Any weather'],
      genderCategory: StyleGenderPreference.preferNotToSay,
      pieces: [
        OutfitPieceVisual(
          name: 'Textured Olive Vest',
          category: 'Outerwear',
          swatchColor: Color(0xFF4F6D4A),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Warm Cream Khadi Kurta',
          category: 'Tops',
          swatchColor: Color(0xFFF5ECE0),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Relaxed Straight Pants',
          category: 'Bottoms',
          swatchColor: Color(0xFFE3D8C6),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'unisex_party_velvet',
      title: 'Evening Draped Shirt & Trousers',
      description:
          'Fluid satin-matte forest button-up styled half-tucked into wide black tailored trousers for relaxed evening elegance.',
      occasion: 'Party',
      weatherTags: ['Hot', 'Cold', 'Any weather'],
      genderCategory: StyleGenderPreference.preferNotToSay,
      pieces: [
        OutfitPieceVisual(
          name: 'Forest Satin-Matte Shirt',
          category: 'Tops',
          swatchColor: Color(0xFF244C3A),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Wide Black Trousers',
          category: 'Bottoms',
          swatchColor: Color(0xFF202221),
          icon: Icons.straighten_outlined,
        ),
        OutfitPieceVisual(
          name: 'Brushed Steel Ring & Watch',
          category: 'Accessories',
          swatchColor: Color(0xFF9EA5A0),
          icon: Icons.watch_outlined,
        ),
      ],
    ),
    CuratedOutfitLook(
      id: 'unisex_western_trench',
      title: 'Classic Trench & Straight Denim',
      description:
          'All-weather beige trench coat layered over a crisp white shirt and vintage-wash straight denim.',
      occasion: 'Western',
      weatherTags: ['Rainy', 'Cold', 'Any weather'],
      genderCategory: StyleGenderPreference.preferNotToSay,
      pieces: [
        OutfitPieceVisual(
          name: 'Warm Beige Trench',
          category: 'Outerwear',
          swatchColor: Color(0xFFD6C4A8),
          icon: Icons.layers_outlined,
        ),
        OutfitPieceVisual(
          name: 'Crisp White Tee',
          category: 'Tops',
          swatchColor: Color(0xFFFAF7F2),
          icon: Icons.checkroom_outlined,
        ),
        OutfitPieceVisual(
          name: 'Vintage Straight Denim',
          category: 'Bottoms',
          swatchColor: Color(0xFF425B78),
          icon: Icons.straighten_outlined,
        ),
      ],
    ),
  ];
}
