import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/wardrobe_constants.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../widgets/garment_image.dart';
import '../widgets/image_source_sheet.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';

class WardrobePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final Future<void> Function(Map<String, dynamic>) onAdd;
  final Future<void> Function(int) onDelete;
  final Future<void> Function(int, Map<String, dynamic>) onUpdate;
  final Future<void> Function(int) onLogWear;

  const WardrobePage({
    super.key,
    required this.clothes,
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
        colorSwatches: wardrobeColorSwatches,
        seasonOptions: wardrobeSeasonOptions,
        onPickImage: _pickImage,
        onSubmit: (payload) async {
          if (isEdit) {
            await widget.onUpdate(editIndex, payload);
            if (!mounted) return;
            AppFeedback.showSuccess(context, 'Clothing details updated.');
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
          (item['category']?.toString().toLowerCase() ?? '') !=
              selectedFilter.toLowerCase()) {
        return false;
      }
      if (selectedSeason != 'All' &&
          (item['season']?.toString().toLowerCase() ?? '') !=
              selectedSeason.toLowerCase()) {
        return false;
      }
      if (selectedColor != 'All' &&
          (item['color']?.toString().toLowerCase() ?? '') !=
              selectedColor.toLowerCase()) {
        return false;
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
                // EDITORIAL WARDROBE HERO HEADER
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: EditorialHeroBanner(
                    backgroundColor: AppColors.forestDeep,
                    padding: const EdgeInsets.all(16),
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
                                    backgroundColor: AppColors.forest,
                                    foregroundColor: AppColors.sage,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    '${widget.clothes.length} Clothing Items',
                                    style: const TextStyle(
                                      color: AppColors.cream,
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.4,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    reviewCount > 0
                                        ? '$reviewCount item(s) flagged for attribute review'
                                        : 'Curate garments, track wears, and monitor cost per wear.',
                                    style: TextStyle(
                                      color: reviewCount > 0
                                          ? AppColors.warmBeige
                                          : AppColors.cream
                                              .withValues(alpha: 0.78),
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.white.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(13),
                              ),
                              child: const Icon(
                                Icons.checkroom_outlined,
                                color: AppColors.cream,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: showAddSheet,
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Add Clothes'),
                            style: ElevatedButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 10,
                              ),
                              backgroundColor: AppColors.warmBeige,
                              foregroundColor: AppColors.forestDeep,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // SEARCH BAR
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (value) => setState(() => searchQuery = value),
                    decoration: InputDecoration(
                      hintText: 'Search by name, brand, color, material...',
                      prefixIcon:
                          const Icon(Icons.search, color: AppColors.forest),
                      suffixIcon: searchQuery.isNotEmpty
                          ? IconButton(
                              onPressed: () {
                                _searchController.clear();
                                setState(() => searchQuery = '');
                              },
                              icon: const Icon(Icons.close),
                              tooltip: 'Clear search',
                            )
                          : null,
                    ),
                  ),
                ),

                // CATEGORY CHIPS
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18),
                  child: Text(
                    'CATEGORIES',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.mutedText,
                      letterSpacing: 1.1,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 42,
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
                          selectedColor: AppColors.forest,
                          backgroundColor: AppColors.white,
                          side: BorderSide(
                            color: isSelected
                                ? AppColors.forest
                                : AppColors.border,
                          ),
                          labelStyle: TextStyle(
                            color:
                                isSelected ? AppColors.cream : AppColors.charcoal,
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
                        ? 'Start adding garments you already own to track wears and build sustainable outfits.'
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
    final cpw = wearCount == 0 ? price : price / wearCount;
    final image = item['imageBase64']?.toString() ?? '';
    final imageUrl =
        item['imageUrl']?.toString() ?? item['image_url']?.toString() ?? '';
    final hex = item['dominantHexCode']?.toString() ?? '#EDE4D5';
    final colorName = item['color']?.toString() ?? '';
    final brand = item['brand']?.toString() ?? '';
    final category = item['category']?.toString() ?? '';
    final needsReview = item['isUncertain'] == true ||
        category.toLowerCase() == 'uncertain';

    return Material(
      color: AppColors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: needsReview
              ? AppColors.warning.withValues(alpha: 0.55)
              : AppColors.border,
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _editClothing(originalIndex),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // IMAGE-FOCUSED HERO PHOTO AREA
              Expanded(
                child: Stack(
                  children: [
                    GarmentImage(
                      imageBase64: image,
                      imageUrl: imageUrl,
                      width: double.infinity,
                      height: double.infinity,
                      borderRadius: 14,
                      iconSize: 42,
                      placeholderColor:
                          AppColors.warmBeige.withValues(alpha: 0.6),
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
                          child: const Text(
                            'Review',
                            style: TextStyle(
                              color: AppColors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    // Subtle color swatch indicator
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: colorFromHexSafe(hex),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: AppColors.white,
                            width: 1.8,
                          ),
                        ),
                      ),
                    ),
                    // Wear count pill
                    Positioned(
                      bottom: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.charcoal.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          '$wearCount wears',
                          style: const TextStyle(
                            color: AppColors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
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
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.charcoal,
                  fontSize: 14,
                  letterSpacing: -0.1,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                [
                  if (category.isNotEmpty) category,
                  if (brand.isNotEmpty) brand else if (colorName.isNotEmpty) colorName,
                ].join(' • '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 11.5,
                ),
              ),
              const SizedBox(height: 7),

              // PRICE & COST PER WEAR PILL
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: AppColors.warmBeige.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  '₹${price.toStringAsFixed(0)} • CPW ₹${cpw.toStringAsFixed(0)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.forestDeep,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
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
                        foregroundColor: AppColors.forestDeep,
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
                      child: const Text(
                        'Log Wear',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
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
                      color: AppColors.forest,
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
    );
  }
}

class _ClothingFormSheet extends StatefulWidget {
  final bool isEdit;
  final Map<String, dynamic> original;
  final Map<String, String> colorSwatches;
  final List<String> seasonOptions;
  final Future<String?> Function() onPickImage;
  final Future<void> Function(Map<String, dynamic> payload) onSubmit;

  const _ClothingFormSheet({
    required this.isEdit,
    required this.original,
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
  late String _dominantHex;
  late String _season;
  late bool _needsReview;
  bool _isPickingImage = false;
  bool _isSaving = false;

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
    _category = clothingCategories.contains(rawCategory)
        ? rawCategory
        : clothingCategories.first;
    _imageBase64 = orig['imageBase64']?.toString() ?? '';
    _selectedColorName =
        orig['color']?.toString().trim().isNotEmpty == true
            ? orig['color'].toString()
            : 'Beige';
    _dominantHex = orig['dominantHexCode']?.toString().isNotEmpty == true
        ? orig['dominantHexCode'].toString()
        : (widget.colorSwatches[_selectedColorName] ?? '#EDE4D5');
    _season = widget.seasonOptions.contains(orig['season']?.toString())
        ? orig['season'].toString()
        : widget.seasonOptions.first;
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

  Future<void> _pickImage() async {
    setState(() => _isPickingImage = true);
    final image = await widget.onPickImage();
    if (!mounted) return;
    setState(() {
      if (image != null) _imageBase64 = image;
      _isPickingImage = false;
    });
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
                'Tap to choose from camera or gallery',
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
                    'AI attribute prediction is uncertain. Please review and confirm the category and color.',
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
                      labelText: 'Price (₹)',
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
              items: clothingCategories.map((value) {
                return DropdownMenuItem(
                  value: value,
                  child: Text(value),
                );
              }).toList(),
              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    _category = value;
                    _needsReview = false;
                  });
                }
              },
            ),
            const SizedBox(height: 14),
            const Text(
              'Primary Color',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: AppColors.forestDeep,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: widget.colorSwatches.entries.map((entry) {
                final isSelected = _selectedColorName == entry.key;
                return ChoiceChip(
                  avatar: CircleAvatar(
                    backgroundColor: colorFromHexSafe(entry.value),
                    radius: 8,
                  ),
                  label: Text(entry.key),
                  selected: isSelected,
                  selectedColor: AppColors.warmBeige,
                  onSelected: (_) {
                    setState(() {
                      _selectedColorName = entry.key;
                      _dominantHex = entry.value;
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
                    labelText: 'Subcategory (e.g. T-Shirt, Jeans)',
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

                        setState(() => _isSaving = true);

                        final sub = _subcategoryController.text.trim();
                        final brand = _brandController.text.trim();
                        final size = _sizeController.text.trim();
                        final material = _materialController.text.trim();

                        final payload = <String, dynamic>{
                          ...widget.original,
                          'name': name,
                          'category': _category,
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
                          'dominantHexCode': _dominantHex,
                          'dominant_hex_codes': [_dominantHex],
                          'isUncertain': _needsReview,
                        };

                        Navigator.pop(context);
                        await widget.onSubmit(payload);
                      },
                child: Text(
                  widget.isEdit ? 'Save Changes' : 'Save Clothing Item',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
