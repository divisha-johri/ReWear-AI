import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/wardrobe_constants.dart';
import '../services/api_client.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../widgets/garment_image.dart';
import '../widgets/image_source_sheet.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';

class WardrobePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final Future<void> Function(Map<String, dynamic>) onAdd;
  final Future<void> Function(int) onDelete;
  final Future<void> Function(int, Map<String, dynamic>) onUpdate;
  final Future<void> Function(int) onLogWear;

  const WardrobePage({
    super.key,
    required this.clothes,
    this.apiClient,
    this.isAuthenticated = false,
    required this.onAdd,
    required this.onDelete,
    required this.onUpdate,
    required this.onLogWear,
  });

  @override
  State<WardrobePage> createState() => _WardrobePageState();
}

class _WardrobePageState extends State<WardrobePage> {
  final TextEditingController _searchController = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  String selectedFilter = 'All';
  String selectedSeason = 'All';
  String selectedColor = 'All';
  String searchQuery = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<String?> _pickImage() {
    return pickGarmentImageBase64(context, _picker);
  }

  Future<void> showAddSheet() => _openClothingForm();

  Future<void> _editClothing(int index) => _openClothingForm(editIndex: index);

  Future<void> _openClothingForm({int? editIndex}) async {
    final isEdit = editIndex != null;
    if (isEdit && (editIndex < 0 || editIndex >= widget.clothes.length)) {
      return;
    }

    final original = isEdit
        ? Map<String, dynamic>.from(widget.clothes[editIndex])
        : <String, dynamic>{};

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
        builder: (_) => SafeSplashScope(
          child: _ClothingFormSheet(
            isEdit: isEdit,
            original: original,
            apiClient: widget.apiClient,
            isAuthenticated: widget.isAuthenticated,
            colorSwatches: wardrobeColorSwatches,
            seasonOptions: wardrobeSeasonOptions,
            onPickImage: _pickImage,
            onSubmit: (payload) async {
              if (isEdit) {
                await widget.onUpdate(editIndex, payload);
              } else {
                await widget.onAdd(payload);
              }
            },
          ),
        ),
    );
  }

  Future<void> _confirmDelete(int index) async {
    final item = widget.clothes[index];
    final name = item['name']?.toString() ?? 'this clothing item';

    final confirmed = await AppConfirmDialog.show(
      context,
      title: 'Delete clothing?',
      message:
          'Are you sure you want to delete "$name" from your wardrobe? This action cannot be undone.',
      confirmLabel: 'Delete',
      isDestructive: true,
    );

    if (confirmed) {
      await widget.onDelete(index);
    }
  }

  void _resetFilters() {
    _searchController.clear();
    setState(() {
      selectedFilter = 'All';
      selectedSeason = 'All';
      selectedColor = 'All';
      searchQuery = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = searchQuery.trim().toLowerCase();
    final filteredClothes = widget.clothes.asMap().entries.where((entry) {
      final item = entry.value;
      if (selectedFilter != 'All' &&
          !categoryMatchesFilter(item['category']?.toString(), selectedFilter)) {
        return false;
      }
      if (selectedSeason != 'All' &&
          normalizeSeasonForBackend(item['season']?.toString()) !=
              normalizeSeasonForBackend(selectedSeason)) {
        return false;
      }
      if (selectedColor != 'All') {
        final primaryColor = (item['color']?.toString() ?? '').toLowerCase();
        final attrs = item['attributes'] is Map
            ? Map<String, dynamic>.from(item['attributes'] as Map)
            : null;
        final palette = (attrs?['color_palette_names'] as List<dynamic>? ?? [])
            .map((e) => e.toString().toLowerCase());
        if (primaryColor != selectedColor.toLowerCase() &&
            !palette.contains(selectedColor.toLowerCase())) {
          return false;
        }
      }
      if (normalizedQuery.isNotEmpty) {
        final searchable = [
          item['name'],
          item['category'],
          item['subcategory'],
          item['brand'],
          item['color'],
          item['material'],
        ].whereType<Object>().map((v) => v.toString().toLowerCase()).join(' ');
        if (!searchable.contains(normalizedQuery)) {
          return false;
        }
      }
      return true;
    }).toList();

    final hasActiveFilters = selectedFilter != 'All' ||
        selectedSeason != 'All' ||
        selectedColor != 'All' ||
        normalizedQuery.isNotEmpty;

    final screenWidth = MediaQuery.of(context).size.width;
    final gridColumns = ResponsiveLayout.gridColumnsForWidth(screenWidth);
    final reviewCount = widget.clothes.where((item) {
      return item['isUncertain'] == true ||
          (item['category']?.toString().toLowerCase() ?? '') == 'uncertain';
    }).length;

    return SafeSplashScope(
      child: ResponsiveBody(
      maxWidth: 980,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // LUXURY EDITORIAL WARDROBE HEADER
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  child: EditorialCard(
                    padding: const EdgeInsets.all(18),
                    borderRadius: 22,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const EditorialPillBadge(
                                    label: 'DIGITAL CLOSET',
                                    backgroundColor: AppColors.sageSoft,
                                    foregroundColor: AppColors.deepForest,
                                    borderColor: AppColors.sageBorder,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    '${widget.clothes.length} Clothing Items',
                                    style: AppTypography.sectionHeading(
                                      color: AppColors.charcoal,
                                      fontSize: 24,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    reviewCount > 0
                                        ? '$reviewCount item(s) flagged for attribute review'
                                        : 'Organize garments, track wears, and curate your closet.',
                                    style: AppTypography.body(
                                      color: reviewCount > 0
                                          ? AppColors.warning
                                          : AppColors.mutedText,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: AppColors.warmIvory,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: const Icon(
                                Icons.checkroom_outlined,
                                color: AppColors.deepForest,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        LuxuryPrimaryButton(
                          icon: Icons.add,
                          label: 'Add Clothes',
                          onPressed: showAddSheet,
                        ),
                      ],
                    ),
                  ),
                ),

                // SEARCH BAR
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                  child: LuxurySearchBar(
                    controller: _searchController,
                    hintText: 'Search by name, brand, color, material...',
                    onChanged: (value) => setState(() => searchQuery = value),
                  ),
                ),

                // CATEGORY CHIPS
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Text(
                    'CATEGORIES',
                    style: AppTypography.label(
                      color: AppColors.olive,
                      fontSize: 11,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: ['All', ...clothingCategories].map((category) {
                      final isSelected = selectedFilter == category;
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: ChoiceChip(
                          label: Text(category),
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
                            setState(() => selectedFilter = category);
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),

                // SEASON & COLOR FILTERS
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedSeason,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Season',
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          items: ['All', ...wardrobeSeasonOptions].map((s) {
                            return DropdownMenuItem(
                              value: s,
                              child: Text(s, overflow: TextOverflow.ellipsis),
                            );
                          }).toList(),
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => selectedSeason = value);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedColor,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Color',
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          items: ['All', ...wardrobeColorSwatches.keys].map((c) {
                            return DropdownMenuItem(
                              value: c,
                              child: Text(c, overflow: TextOverflow.ellipsis),
                            );
                          }).toList(),
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => selectedColor = value);
                            }
                          },
                        ),
                      ),
                      if (hasActiveFilters) ...[
                        const SizedBox(width: 6),
                        Material(
                          color: AppColors.warmBeige,
                          borderRadius: BorderRadius.circular(12),
                          child: IconButton(
                            tooltip: 'Reset filters',
                            onPressed: _resetFilters,
                            icon: const Icon(
                              Icons.filter_alt_off,
                              color: AppColors.forestDeep,
                              size: 20,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // SECTION HEADER
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 6),
                  child: AppSectionHeader(
                    title: 'Your Clothes',
                    subtitle: hasActiveFilters
                        ? 'Showing ${filteredClothes.length} of ${widget.clothes.length} items'
                        : '${filteredClothes.length} total items',
                  ),
                ),
              ],
            ),
          ),

          if (filteredClothes.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                  child: AppEmptyState(
                    icon: hasActiveFilters
                        ? Icons.search_off_rounded
                        : Icons.checkroom_outlined,
                    title: widget.clothes.isEmpty
                        ? 'Your wardrobe is empty'
                        : 'No matching clothes found',
                    message: widget.clothes.isEmpty
                        ? 'Start adding garments to organize outfits and track daily wears.'
                        : 'Try clearing a filter or searching with another keyword.',
                    actionLabel: widget.clothes.isEmpty
                        ? 'Add your first clothing item'
                        : 'Reset filters',
                    onAction:
                        widget.clothes.isEmpty ? showAddSheet : _resetFilters,
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: gridColumns,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 294,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final entry = filteredClothes[index];
                    return _buildGarmentCard(
                      item: entry.value,
                      originalIndex: entry.key,
                    );
                  },
                  childCount: filteredClothes.length,
                ),
              ),
            ),
        ],
      ),
    ),
    );
  }

  Widget _buildGarmentCard({
    required Map<String, dynamic> item,
    required int originalIndex,
  }) {
    final wearCount = (item['wearCount'] as num?)?.toInt() ?? 0;
    final price = (item['price'] as num?)?.toDouble() ?? 0;
    final season = item['season']?.toString() ?? 'All-Season';
    final image = item['imageBase64']?.toString() ?? '';
    final imageUrl =
        item['imageUrl']?.toString() ?? item['image_url']?.toString() ?? '';
    final hex = item['dominantHexCode']?.toString() ?? '#EDE4D5';
    final rawHexList =
        (item['dominant_hex_codes'] ?? item['dominantHexCodes']) as List?;
    final paletteHexes = (rawHexList != null && rawHexList.isNotEmpty)
        ? rawHexList.map((e) => e.toString()).take(3).toList()
        : <String>[hex];
    final colorName = item['color']?.toString() ?? '';
    final brand = item['brand']?.toString() ?? '';
    final category = categoryDisplayLabel(item['category']?.toString());
    final needsReview = item['isUncertain'] == true ||
        (item['category']?.toString().toLowerCase() ?? '') == 'uncertain';

    return LuxuryPressScale(
      onTap: () => _editClothing(originalIndex),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: needsReview
                ? AppColors.warning.withValues(alpha: 0.55)
                : AppColors.border,
            width: 1,
          ),
          boxShadow: const [
            BoxShadow(
              color: AppColors.shadowSoft,
              blurRadius: 16,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _editClothing(originalIndex),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // IMAGE-FOCUSED STUDIO GARMENT PHOTO AREA
                  Expanded(
                    child: Stack(
                      children: [
                        GarmentImage(
                          itemId: item['id']?.toString() ?? '',
                          apiClient: widget.apiClient,
                          imageBase64: image,
                          imageUrl: imageUrl,
                          width: double.infinity,
                          height: double.infinity,
                          borderRadius: 14,
                          iconSize: 40,
                          placeholderColor: AppColors.warmIvory,
                        ),
                        if (needsReview)
                          Positioned(
                            top: 8,
                            left: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.warning,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                'Review',
                                style: AppTypography.label(
                                  color: AppColors.white,
                                  fontSize: 10,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < paletteHexes.length; i++)
                                Transform.translate(
                                  offset: Offset(-4.0 * i, 0),
                                  child: Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      color: colorFromHexSafe(paletteHexes[i]),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: AppColors.white,
                                        width: 1.6,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Positioned(
                          bottom: 8,
                          right: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.charcoal.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              '$wearCount wears',
                              style: AppTypography.label(
                                color: AppColors.white,
                                fontSize: 10,
                                letterSpacing: 0.1,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  // GARMENT TITLE
                  Text(
                    item['name']?.toString() ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.cardTitle(
                      color: AppColors.charcoal,
                      fontSize: 14.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (category.isNotEmpty) category,
                      if (brand.isNotEmpty)
                        brand
                      else if (colorName.isNotEmpty)
                        colorName,
                    ].join(' • '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.body(
                      color: AppColors.mutedText,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 7),

                  // PRICE & SEASON TAG
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.warmIvory,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      price > 0
                          ? '₹${price.toStringAsFixed(0)} • $season'
                          : season,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.label(
                        color: AppColors.deepForest,
                        fontSize: 11,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),

                  // ACTIONS ROW
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            backgroundColor: AppColors.sageSoft,
                            foregroundColor: AppColors.deepForest,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            minimumSize: const Size(0, 32),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () async {
                            await widget.onLogWear(originalIndex);
                          },
                          child: Text(
                            'Log Wear',
                            style: AppTypography.label(
                              color: AppColors.deepForest,
                              fontSize: 11.5,
                              letterSpacing: 0.1,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: 'Edit clothing',
                        onPressed: () => _editClothing(originalIndex),
                        icon: const Icon(
                          Icons.edit_outlined,
                          color: AppColors.deepForest,
                          size: 18,
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: 'Delete clothing',
                        onPressed: () => _confirmDelete(originalIndex),
                        icon: const Icon(
                          Icons.delete_outline,
                          color: AppColors.danger,
                          size: 18,
                        ),
                      ),
                    ],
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

class _ClothingFormSheet extends StatefulWidget {
  final bool isEdit;
  final Map<String, dynamic> original;
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final Map<String, String> colorSwatches;
  final List<String> seasonOptions;
  final Future<String?> Function() onPickImage;
  final Future<void> Function(Map<String, dynamic> payload) onSubmit;

  const _ClothingFormSheet({
    required this.isEdit,
    required this.original,
    this.apiClient,
    this.isAuthenticated = false,
    required this.colorSwatches,
    required this.seasonOptions,
    required this.onPickImage,
    required this.onSubmit,
  });

  @override
  State<_ClothingFormSheet> createState() => _ClothingFormSheetState();
}

class _ClothingFormSheetState extends State<_ClothingFormSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _priceController;
  late final TextEditingController _subcategoryController;
  late final TextEditingController _brandController;
  late final TextEditingController _sizeController;
  late final TextEditingController _materialController;

  late String _category;
  late String _imageBase64;
  late String _selectedColorName;
  late List<String> _dominantHexCodes;
  late List<String> _colorPaletteNames;
  late Set<String> _selectedOccasions;
  late String _season;
  late bool _needsReview;
  bool _isPickingImage = false;
  bool _isAnalyzingImage = false;
  bool _isSaving = false;
  String? _analysisNote;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    final orig = widget.original;
    _nameController = TextEditingController(
      text: orig['name']?.toString() ?? '',
    );
    _priceController = TextEditingController(
      text: widget.isEdit ? (orig['price'] ?? 0).toString() : '',
    );
    _subcategoryController = TextEditingController(
      text: orig['subcategory']?.toString() ?? '',
    );
    _brandController = TextEditingController(
      text: orig['brand']?.toString() ?? '',
    );
    _sizeController = TextEditingController(
      text: orig['size']?.toString() ?? '',
    );
    _materialController = TextEditingController(
      text: orig['material']?.toString() ?? '',
    );

    final rawCategory = orig['category']?.toString() ?? '';
    _category = normalizeToMvpCategory(rawCategory);
    if (!editableClothingCategories.contains(_category)) {
      _category = 'shirt';
    }
    _imageBase64 = orig['imageBase64']?.toString() ?? '';

    final attrs = orig['attributes'] is Map
        ? Map<String, dynamic>.from(orig['attributes'] as Map)
        : null;

    final rawHexList =
        (orig['dominant_hex_codes'] ??
                orig['dominantHexCodes'] ??
                attrs?['dominant_hex_codes'])
            as List<dynamic>?;
    final singleHex = orig['dominantHexCode']?.toString() ?? '';
    _dominantHexCodes = rawHexList != null && rawHexList.isNotEmpty
        ? rawHexList.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
        : (singleHex.isNotEmpty ? <String>[singleHex] : <String>[]);

    final rawPalette = attrs?['color_palette_names'] as List<dynamic>?;
    _colorPaletteNames = rawPalette != null
        ? rawPalette.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
        : <String>[];

    _selectedColorName =
        orig['color']?.toString().trim().isNotEmpty == true
            ? orig['color'].toString().trim()
            : (_colorPaletteNames.isNotEmpty ? _colorPaletteNames.first : '');

    final rawOccasions = attrs?['occasions'] as List<dynamic>?;
    _selectedOccasions = rawOccasions != null
        ? rawOccasions
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toSet()
        : <String>{};

    final rawSeason = orig['season']?.toString() ?? '';
    _season = widget.seasonOptions.firstWhere(
      (opt) =>
          normalizeSeasonForBackend(opt) == normalizeSeasonForBackend(rawSeason),
      orElse: () => widget.seasonOptions.first,
    );
    _needsReview = orig['isUncertain'] == true ||
        rawCategory.toLowerCase() == 'uncertain';
  }

  @override
  void dispose() {
    _nameController.dispose();
    _priceController.dispose();
    _subcategoryController.dispose();
    _brandController.dispose();
    _sizeController.dispose();
    _materialController.dispose();
    super.dispose();
  }

  Future<void> _runVisionPreview(String encodedBase64) async {
    final client = widget.apiClient;
    if (client == null || !widget.isAuthenticated) return;

    setState(() {
      _isAnalyzingImage = true;
      _analysisNote = null;
    });

    try {
      final raw = encodedBase64.contains(',')
          ? encodedBase64.split(',').last
          : encodedBase64;
      final Uint8List bytes = base64Decode(raw);
      final result = await client.analyzeWardrobePreview(bytes);
      if (!mounted) return;

      final hexes = (result['dominant_hex_codes'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      final paletteNames =
          (result['color_palette_names'] as List<dynamic>? ?? [])
              .map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList();
      final primaryColor = result['color']?.toString().trim() ?? '';
      final predictedCat =
          (result['predicted_category'] ?? result['category'])?.toString() ??
              '';
      final confidence = (result['confidence'] as num?)?.toDouble() ?? 0.0;
      final isUncertain = result['is_uncertain'] == true;

      setState(() {
        if (hexes.isNotEmpty) _dominantHexCodes = hexes;
        if (paletteNames.isNotEmpty) _colorPaletteNames = paletteNames;
        if (primaryColor.isNotEmpty) {
          _selectedColorName = primaryColor;
        } else if (paletteNames.isNotEmpty) {
          _selectedColorName = paletteNames.first;
        }
        if (predictedCat.isNotEmpty && predictedCat != 'uncertain') {
          final normalized = normalizeToMvpCategory(predictedCat);
          if (editableClothingCategories.contains(normalized)) {
            _category = normalized;
          }
        }
        _needsReview = isUncertain;
        _analysisNote =
            'AI detected ${categoryDisplayLabel(predictedCat)} (${(confidence * 100).round()}%) and ${hexes.length} dominant color(s).';
        _isAnalyzingImage = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAnalyzingImage = false;
        _analysisNote = 'Auto-detection unavailable offline ($e).';
      });
    }
  }

  Future<void> _pickImage() async {
    setState(() => _isPickingImage = true);
    final image = await widget.onPickImage();
    if (!mounted) return;
    setState(() {
      if (image != null) _imageBase64 = image;
      _isPickingImage = false;
    });
    if (image != null && image.isNotEmpty) {
      await _runVisionPreview(image);
    }
  }

  Widget _buildImagePreview() {
    final Widget content = _imageBase64.isNotEmpty
        ? GarmentImage(
            imageBase64: _imageBase64,
            width: double.infinity,
            height: 164,
            borderRadius: 18,
            iconSize: 40,
          )
        : Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.border),
                ),
                child: const Icon(
                  Icons.add_a_photo_outlined,
                  color: AppColors.forest,
                  size: 28,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Upload clothing photo',
                style: TextStyle(
                  color: AppColors.forestDeep,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                'Auto-detects garment category & color palette',
                style: TextStyle(color: AppColors.mutedText, fontSize: 11.5),
              ),
            ],
          );

    return Container(
      height: 164,
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppColors.warmBeige.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Center(child: content),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final overrideColorOptions = <String>{
      if (_selectedColorName.isNotEmpty) _selectedColorName,
      ..._colorPaletteNames,
      ...widget.colorSwatches.keys,
    }.toList();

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
            Text(
              widget.isEdit ? 'Edit & Review Clothing' : 'Add to Your Wardrobe',
              style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w700,
                color: AppColors.forestDeep,
                letterSpacing: -0.3,
              ),
            ),
            if (_needsReview) ...[
              const SizedBox(height: 12),
              const AppStatusBanner(
                kind: FeedbackKind.warning,
                message:
                    'AI attribute prediction is uncertain. Please review and confirm the category and palette.',
              ),
            ],
            if (_isAnalyzingImage) ...[
              const SizedBox(height: 12),
              const AppStatusBanner(
                kind: FeedbackKind.info,
                message: 'Extracting garment category and color palette...',
              ),
            ] else if (_analysisNote != null) ...[
              const SizedBox(height: 12),
              AppStatusBanner(
                kind: FeedbackKind.success,
                message: _analysisNote!,
              ),
            ],
            if (_saveError != null) ...[
              const SizedBox(height: 12),
              AppStatusBanner(
                kind: FeedbackKind.error,
                message: _saveError!,
              ),
            ],
            const SizedBox(height: 16),
            GestureDetector(
              onTap: _isPickingImage ? null : _pickImage,
              child: _buildImagePreview(),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Clothing name',
                hintText: 'e.g. White Shirt',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _priceController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Price (optional)',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _season,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Season',
                    ),
                    items: widget.seasonOptions.map((value) {
                      return DropdownMenuItem(
                        value: value,
                        child: Text(
                          value,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    }).toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _season = value);
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(
                labelText: 'Category',
              ),
              items: editableClothingCategories.map((value) {
                return DropdownMenuItem(
                  value: value,
                  child: Text(categoryDisplayLabel(value)),
                );
              }).toList(),
              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    _category = value;
                    _needsReview = value == 'uncertain';
                  });
                }
              },
            ),
            const SizedBox(height: 14),
            const Text(
              'Detected Color Palette',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: AppColors.forestDeep,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 6),
            if (_dominantHexCodes.isNotEmpty || _colorPaletteNames.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _dominantHexCodes.length; i++)
                    EditorialPillBadge(
                      label: i < _colorPaletteNames.length
                          ? '${_colorPaletteNames[i]} (${_dominantHexCodes[i]})'
                          : _dominantHexCodes[i],
                      icon: Icons.circle,
                      backgroundColor: AppColors.white,
                      foregroundColor: AppColors.charcoal,
                      borderColor: colorFromHexSafe(_dominantHexCodes[i]),
                    ),
                ],
              )
            else
              Text(
                'Upload a garment photo to auto-extract dominant colors via OpenCV, or pick an override below.',
                style: AppTypography.body(
                  color: AppColors.mutedText,
                  fontSize: 12,
                ),
              ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _selectedColorName.isNotEmpty &&
                      overrideColorOptions.contains(_selectedColorName)
                  ? _selectedColorName
                  : null,
              decoration: const InputDecoration(
                labelText: 'Primary Color (auto-detected / optional override)',
              ),
              items: overrideColorOptions.map((name) {
                final hex = widget.colorSwatches[name];
                return DropdownMenuItem(
                  value: name,
                  child: Row(
                    children: [
                      if (hex != null) ...[
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: colorFromHexSafe(hex),
                            shape: BoxShape.circle,
                            border: Border.all(color: AppColors.border),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(name),
                    ],
                  ),
                );
              }).toList(),
              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    _selectedColorName = value;
                    final hex = widget.colorSwatches[value];
                    if (hex != null && _dominantHexCodes.isEmpty) {
                      _dominantHexCodes = [hex];
                    }
                  });
                }
              },
            ),
            const SizedBox(height: 14),
            const Text(
              'Occasions',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: AppColors.forestDeep,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: wardrobeOccasionOptions.map((occasion) {
                final normalized = occasion.toLowerCase();
                final isSelected = _selectedOccasions.any(
                  (e) => e.toLowerCase() == normalized,
                );
                return FilterChip(
                  label: Text(occasion),
                  selected: isSelected,
                  selectedColor: AppColors.sageSoft,
                  onSelected: (selected) {
                    setState(() {
                      if (selected) {
                        _selectedOccasions.add(normalized);
                      } else {
                        _selectedOccasions.removeWhere(
                          (e) => e.toLowerCase() == normalized,
                        );
                      }
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text(
                'More Details & AI Review',
                style: TextStyle(
                  color: AppColors.forestDeep,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              children: [
                const SizedBox(height: 6),
                TextField(
                  controller: _subcategoryController,
                  decoration: const InputDecoration(
                    labelText: 'Subcategory (e.g. Oxford, Denim, Polo)',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _brandController,
                        decoration: const InputDecoration(
                          labelText: 'Brand',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _sizeController,
                        decoration: const InputDecoration(
                          labelText: 'Size',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _materialController,
                  decoration: const InputDecoration(
                    labelText: 'Material (e.g. Cotton, Linen)',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Flag for attribute review',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: _needsReview,
                  activeThumbColor: AppColors.forest,
                  onChanged: (value) {
                    setState(() => _needsReview = value);
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _isSaving
                    ? null
                    : () async {
                        final name = _nameController.text.trim();
                        final rawPrice = _priceController.text.trim();
                        final parsedPrice =
                            rawPrice.isEmpty ? 0.0 : double.tryParse(rawPrice);

                        if (name.isEmpty ||
                            parsedPrice == null ||
                            parsedPrice < 0) {
                          AppFeedback.showWarning(
                            context,
                            'Enter a valid name and price.',
                          );
                          return;
                        }

                        setState(() {
                          _isSaving = true;
                          _saveError = null;
                        });

                        final sub = _subcategoryController.text.trim();
                        final brand = _brandController.text.trim();
                        final size = _sizeController.text.trim();
                        final material = _materialController.text.trim();

                        final origAttrs = widget.original['attributes'] is Map
                            ? Map<String, dynamic>.from(
                                widget.original['attributes'] as Map,
                              )
                            : <String, dynamic>{};

                        final mergedAttrs = <String, dynamic>{
                          ...origAttrs,
                          if (_dominantHexCodes.isNotEmpty)
                            'dominant_hex_codes': _dominantHexCodes,
                          if (_colorPaletteNames.isNotEmpty)
                            'color_palette_names': _colorPaletteNames,
                          'occasions': _selectedOccasions.toList(),
                          'is_uncertain': _needsReview,
                        };

                        final primaryHex = _dominantHexCodes.isNotEmpty
                            ? _dominantHexCodes.first
                            : (widget.colorSwatches[_selectedColorName] ??
                                '#EDE4D5');

                        final payload = <String, dynamic>{
                          ...widget.original,
                          'name': name,
                          'category': _category,
                          if (_selectedColorName.isNotEmpty)
                            'color': _selectedColorName,
                          'season': _season,
                          'subcategory': sub.isEmpty ? null : sub,
                          'brand': brand.isEmpty ? null : brand,
                          'size': size.isEmpty ? null : size,
                          'material': material.isEmpty ? null : material,
                          'price': parsedPrice,
                          'purchase_price': parsedPrice,
                          'wearCount':
                              (widget.original['wearCount'] as num?)?.toInt() ??
                                  0,
                          'imageBase64': _imageBase64,
                          'dominantHexCode': primaryHex,
                          'dominant_hex_codes': _dominantHexCodes.isNotEmpty
                              ? _dominantHexCodes
                              : <String>[primaryHex],
                          'isUncertain': _needsReview,
                          'attributes': mergedAttrs,
                        };

                        try {
                          await widget.onSubmit(payload);
                          if (!context.mounted) return;
                          Navigator.pop(context);
                          if (widget.isEdit) {
                            AppFeedback.showSuccess(
                              context,
                              'Clothing details updated.',
                            );
                          }
                        } on ApiException catch (e) {
                          if (!mounted) return;
                          setState(() {
                            _isSaving = false;
                            _saveError = e.message;
                          });
                        } catch (e) {
                          if (!mounted) return;
                          setState(() {
                            _isSaving = false;
                            _saveError = e.toString();
                          });
                        }
                      },
                child: Text(
                  _isSaving
                      ? 'Saving...'
                      : (widget.isEdit ? 'Save Changes' : 'Save Clothing Item'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
