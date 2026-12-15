/// Shared wardrobe constants and canonical normalization helpers used across
/// Wardrobe, Discover, Profile, and Purchase Check.
const List<String> clothingCategories = [
  'Tops',
  'Bottoms',
  'Dresses',
  'Outerwear',
  'Shoes',
  'Accessories',
];

/// Locked 9 MVP backend/ML categories in canonical spelling.
const List<String> mvpClothingCategories = [
  'shirt',
  'T-shirt',
  'jeans',
  'trousers',
  'dress',
  'skirt',
  'jacket',
  'shoes',
  'accessories',
];

/// Editable category dropdown options including uncertain fallback.
const List<String> editableClothingCategories = [
  ...mvpClothingCategories,
  'uncertain',
];

const Map<String, String> categoryDisplayNames = {
  'shirt': 'Shirt',
  'T-shirt': 'T-shirt',
  'jeans': 'Jeans',
  'trousers': 'Trousers',
  'dress': 'Dress',
  'skirt': 'Skirt',
  'jacket': 'Jacket / Outerwear',
  'shoes': 'Shoes',
  'accessories': 'Accessories',
  'uncertain': 'Uncertain',
};

String categoryDisplayLabel(String? rawCategory) {
  final mvp = normalizeToMvpCategory(rawCategory);
  return categoryDisplayNames[mvp] ?? rawCategory?.trim() ?? 'Uncertain';
}

/// Maps UI category buckets, singular/plural names, and backend labels onto
/// one of the locked 9 MVP categories (or `uncertain`).
String normalizeToMvpCategory(String? rawCategory) {
  final trimmed = rawCategory?.trim() ?? '';
  if (trimmed.isEmpty) return 'shirt';

  final lower = trimmed.toLowerCase();
  if (lower == 'uncertain' || lower == 'unknown') return 'uncertain';
  if (lower == 't-shirt' ||
      lower == 'tshirt' ||
      lower == 'tee' ||
      lower == 'tshirts' ||
      lower == 't-shirts' ||
      lower == 'polo') {
    return 'T-shirt';
  }
  if (lower == 'shirt' ||
      lower == 'shirts' ||
      lower == 'top' ||
      lower == 'tops' ||
      lower == 'blouse' ||
      lower == 'sweater' ||
      lower == 'hoodie' ||
      lower == 'kurta') {
    return 'shirt';
  }
  if (lower == 'jeans' || lower == 'jean' || lower == 'denim') {
    return 'jeans';
  }
  if (lower == 'trouser' ||
      lower == 'trousers' ||
      lower == 'pants' ||
      lower == 'pant' ||
      lower == 'bottom' ||
      lower == 'bottoms' ||
      lower == 'chinos' ||
      lower == 'shorts' ||
      lower == 'leggings') {
    return 'trousers';
  }
  if (lower == 'dress' ||
      lower == 'dresses' ||
      lower == 'gown' ||
      lower == 'one-piece' ||
      lower == 'onepiece' ||
      lower == 'jumpsuit') {
    return 'dress';
  }
  if (lower == 'skirt' || lower == 'skirts') {
    return 'skirt';
  }
  if (lower == 'jacket' ||
      lower == 'jackets' ||
      lower == 'outerwear' ||
      lower == 'coat' ||
      lower == 'coats' ||
      lower == 'blazer' ||
      lower == 'cardigan') {
    return 'jacket';
  }
  if (lower == 'shoe' ||
      lower == 'shoes' ||
      lower == 'footwear' ||
      lower == 'sneaker' ||
      lower == 'sneakers' ||
      lower == 'boots' ||
      lower == 'heels' ||
      lower == 'sandals') {
    return 'shoes';
  }
  if (lower == 'accessory' ||
      lower == 'accessories' ||
      lower == 'bag' ||
      lower == 'bags' ||
      lower == 'hat' ||
      lower == 'belt' ||
      lower == 'watch' ||
      lower == 'scarf') {
    return 'accessories';
  }
  return 'uncertain';
}

/// Maps any backend or UI category into the high-level Wardrobe filter tab.
String categoryFilterBucket(String? rawCategory) {
  switch (normalizeToMvpCategory(rawCategory)) {
    case 'shirt':
    case 'T-shirt':
      return 'Tops';
    case 'jeans':
    case 'trousers':
    case 'skirt':
      return 'Bottoms';
    case 'dress':
      return 'Dresses';
    case 'jacket':
      return 'Outerwear';
    case 'shoes':
      return 'Shoes';
    case 'accessories':
      return 'Accessories';
    default:
      return 'Tops';
  }
}

bool categoryMatchesFilter(String? itemCategory, String selectedFilter) {
  if (selectedFilter == 'All') return true;
  if (selectedFilter == 'Uncertain') {
    return (itemCategory?.trim().toLowerCase() ?? '') == 'uncertain';
  }
  final itemMvp = normalizeToMvpCategory(itemCategory);
  if (itemCategory != null &&
      itemCategory.trim().toLowerCase() == selectedFilter.trim().toLowerCase()) {
    return true;
  }
  return categoryFilterBucket(itemMvp) == selectedFilter;
}

/// Resolves outfit composition slot (`dress`, `top`, `bottom`, `outerwear`,
/// `shoes`, `accessories`) aligned with backend `_resolve_outfit_slot` and
/// `ml/recommender/candidate_gen.py`.
String? resolveOutfitSlot(String? rawCategory) {
  switch (normalizeToMvpCategory(rawCategory)) {
    case 'dress':
      return 'dress';
    case 'shirt':
    case 'T-shirt':
      return 'top';
    case 'jeans':
    case 'trousers':
    case 'skirt':
      return 'bottom';
    case 'jacket':
      return 'outerwear';
    case 'shoes':
      return 'shoes';
    case 'accessories':
      return 'accessories';
    default:
      return null;
  }
}

/// Validates that selected garment categories do not combine a one-piece
/// (`dress`) with a separate `bottom` (`jeans`/`trousers`/`skirt`) or conflicting
/// slots. Returns an error message when invalid, or `null` when valid.
String? validateOutfitSlotCompatibility(Iterable<String?> categories) {
  bool hasDress = false;
  bool hasBottom = false;
  bool hasTop = false;
  for (final cat in categories) {
    final slot = resolveOutfitSlot(cat);
    if (slot == 'dress') hasDress = true;
    if (slot == 'bottom') hasBottom = true;
    if (slot == 'top') hasTop = true;
  }
  if (hasDress && hasBottom) {
    return 'A one-piece dress cannot be paired with bottoms (jeans, trousers, or skirt).';
  }
  if (hasDress && hasTop) {
    return 'A one-piece dress should not be paired with a separate top.';
  }
  return null;
}

const Map<String, String> wardrobeColorSwatches = {
  'Beige': '#EDE4D5',
  'Black': '#1F1F1F',
  'White': '#FFFFFF',
  'Navy': '#1F3A5F',
  'Blue': '#3B82F6',
  'Olive': '#4F6D4A',
  'Green': '#244C3A',
  'Red': '#B23A48',
  'Brown': '#7C5338',
  'Grey': '#8C8C8C',
};

const List<String> wardrobeSeasonOptions = [
  'All-Season',
  'Summer',
  'Winter',
  'Spring',
  'Fall',
  'Rainy',
];

const List<String> wardrobeOccasionOptions = [
  'Casual',
  'College',
  'Work',
  'Party',
  'Date',
  'Ethnic',
  'Formal',
  'Athletic',
];

String normalizeSeasonForBackend(String? season) {
  final trimmed = season?.trim() ?? '';
  if (trimmed.isEmpty) return 'all_season';
  switch (trimmed.toLowerCase()) {
    case 'all-season':
    case 'all_season':
    case 'all season':
    case 'any':
    case 'any weather':
      return 'all_season';
    case 'cold':
    case 'cool':
      return 'winter';
    case 'hot':
      return 'summer';
    default:
      return trimmed.toLowerCase();
  }
}

String normalizeWeatherConditionForBackend(String? weather) {
  final trimmed = weather?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.toLowerCase() == 'any weather') return '';
  switch (trimmed.toLowerCase()) {
    case 'cold':
    case 'cool':
    case 'winter':
      return 'cool';
    case 'hot':
    case 'warm':
    case 'summer':
      return 'hot';
    case 'rainy':
    case 'monsoon':
      return 'rainy';
    case 'all-season':
    case 'all_season':
      return 'all_season';
    default:
      return trimmed.toLowerCase();
  }
}
