import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/wardrobe_constants.dart';
import '../models/purchase_check_result.dart';
import '../services/api_client.dart';
import '../services/local_wardrobe_storage.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../widgets/garment_image.dart';
import '../widgets/image_source_sheet.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';

class PurchaseCheckPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final Future<void> Function()? onSessionExpired;

  const PurchaseCheckPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
    this.onSessionExpired,
  });

  @override
  State<PurchaseCheckPage> createState() => _PurchaseCheckPageState();
}

class _PurchaseCheckPageState extends State<PurchaseCheckPage> {
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _priceController = TextEditingController();

  late final ApiClient _apiClient;
  late final bool _ownsApiClient;

  String? selectedCategory;
  String selectedOccasion = 'Casual';
  String? imageBase64;
  bool isLoading = false;

  PurchaseCheckResult? result;
  String? errorMessage;
  bool usedLocalFallback = false;
  List<PurchaseCheckResult> _savedChecks = [];
  bool _loadingHistory = false;

  @override
  void initState() {
    super.initState();
    if (widget.apiClient != null && widget.isAuthenticated) {
      _apiClient = widget.apiClient!;
      _ownsApiClient = false;
    } else if (widget.apiClient != null && !widget.isAuthenticated) {
      _apiClient = ApiClient(useMock: true);
      _ownsApiClient = true;
    } else {
      _apiClient = ApiClient(useMock: true);
      _ownsApiClient = true;
    }
    if (widget.isAuthenticated && !_apiClient.useMock) {
      _loadSavedChecks();
    }
  }

  Future<void> _loadSavedChecks() async {
    setState(() => _loadingHistory = true);
    try {
      final list = await _apiClient.getPurchaseChecks(limit: 10);
      if (!mounted) return;
      setState(() {
        _savedChecks = list.items;
        _loadingHistory = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _loadingHistory = false);
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingHistory = false);
    }
  }

  Future<void> _openSavedCheck(PurchaseCheckResult summary) async {
    final checkId = summary.id;
    if (checkId == null || checkId.isEmpty) return;
    try {
      final detail = await _apiClient.getPurchaseCheck(checkId);
      if (!mounted) return;
      setState(() {
        result = detail;
        imageBase64 = null;
        errorMessage = null;
        usedLocalFallback = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
        return;
      }
      AppFeedback.showError(context, e.message);
    } catch (_) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not load check detail.');
    }
  }

  Future<void> _deleteSavedCheck(PurchaseCheckResult chk) async {
    final checkId = chk.id;
    if (checkId == null || checkId.isEmpty) return;
    try {
      await _apiClient.deletePurchaseCheck(checkId);
      if (!mounted) return;
      setState(() {
        _savedChecks.removeWhere((entry) => entry.id == checkId);
        if (result?.id == checkId) {
          result = null;
        }
      });
      AppFeedback.showSuccess(context, 'Deleted purchase check.');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
        return;
      }
      AppFeedback.showError(context, e.message);
    } catch (_) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not delete purchase check.');
    }
  }

  Future<void> pickPurchaseImage() async {
    final encoded = await pickGarmentImageBase64(context, _picker);
    if (encoded == null || !mounted) return;
    setState(() {
      imageBase64 = encoded;
      result = null;
      errorMessage = null;
    });
  }

  Future<PurchaseCheckResult> _buildLocalFallbackResult({
    required String itemName,
    String? category,
    double? price,
  }) async {
    final wardrobe = await LocalWardrobeStorage.loadWardrobe();
    final targetBucket = category != null && category.isNotEmpty
        ? categoryFilterBucket(category)
        : null;
    final matching = wardrobe.where((item) {
      final itemBucket = categoryFilterBucket(item['category']?.toString());
      final itemLabel = item['name']?.toString().toLowerCase() ?? '';
      final catMatch = targetBucket != null && itemBucket == targetBucket;
      final nameMatch = itemName.isNotEmpty &&
          (itemLabel.contains(itemName.toLowerCase()) ||
              itemName.toLowerCase().contains(itemLabel));
      return catMatch || nameMatch;
    }).toList();

    final sameCategoryCount = targetBucket == null
        ? 0
        : wardrobe
            .where((i) =>
                categoryFilterBucket(i['category']?.toString()) == targetBucket)
            .length;
    final redundancy = wardrobe.isEmpty
        ? 0.0
        : (sameCategoryCount >= 3
            ? 80.0
            : sameCategoryCount == 2
                ? 55.0
                : sameCategoryCount == 1
                    ? 30.0
                    : 10.0);
    final compatibility = wardrobe.isEmpty ? 50.0 : (100.0 - redundancy * 0.4);
    final verdict = redundancy >= 70
        ? 'Likely Redundant'
        : (redundancy >= 40 ? 'Consider Carefully' : 'Good Wardrobe Fit');

    final similarNames = matching
        .take(5)
        .map((e) => '${e['name'] ?? 'Item'} (${e['category'] ?? ''})')
        .toList();

    return PurchaseCheckResult(
      redundancyScore: redundancy,
      verdict: verdict,
      compatibilityScore: compatibility,
      explanation: wardrobe.isEmpty
          ? 'Your wardrobe is currently empty. Add existing clothes to compare overlap.'
          : 'Found $sameCategoryCount item(s) in the same category across your ${wardrobe.length} saved wardrobe item(s).',
      similarItems: similarNames,
      recommendation: price != null && price > 0
          ? 'Priced at ₹${price.toStringAsFixed(0)}. Review similar items in your closet before buying.'
          : 'Compare this item against your existing wardrobe before purchasing.',
    );
  }

  Future<void> checkPurchase() async {
    final itemName = _nameController.text.trim();
    if (imageBase64 == null && itemName.isEmpty && selectedCategory == null) {
      AppFeedback.showWarning(
        context,
        'Upload a photo or enter an item name/category first.',
      );
      return;
    }

    setState(() {
      isLoading = true;
      result = null;
      errorMessage = null;
      usedLocalFallback = false;
    });

    final parsedPrice = double.tryParse(_priceController.text.trim());

    try {
      if (!widget.isAuthenticated) {
        final fallback = await _buildLocalFallbackResult(
          itemName: itemName,
          category: selectedCategory,
          price: parsedPrice,
        );
        if (!mounted) return;
        setState(() {
          result = fallback;
          usedLocalFallback = true;
          isLoading = false;
        });
        AppFeedback.showSuccess(context, 'Purchase analysis complete.');
        return;
      }

      final normalizedCategory = selectedCategory != null
          ? normalizeToMvpCategory(selectedCategory)
          : null;
      final PurchaseCheckResult response;
      if (imageBase64 != null && imageBase64!.isNotEmpty) {
        final raw = imageBase64!.contains(',')
            ? imageBase64!.split(',').last
            : imageBase64!;
        response = await _apiClient.analyzePurchase(
          imageBytes: base64Decode(raw),
          itemName: itemName.isEmpty ? null : itemName,
          category: normalizedCategory,
          price: parsedPrice,
          occasion: selectedOccasion.toLowerCase(),
        );
      } else {
        response = await _apiClient.submitPurchaseCheck(
          name: itemName.isEmpty ? null : itemName,
          category: normalizedCategory,
          price: parsedPrice,
          occasion: selectedOccasion.toLowerCase(),
        );
      }

      if (!mounted) return;

      setState(() {
        result = response;
        if (response.id != null && response.id!.isNotEmpty) {
          _savedChecks = [
            response,
            ..._savedChecks.where((entry) => entry.id != response.id),
          ];
        }
        usedLocalFallback = false;
        isLoading = false;
      });
      AppFeedback.showSuccess(context, 'Purchase analysis complete.');
    } on ApiException catch (e) {
      if (e.statusCode == 501 || e.isNetworkError) {
        final fallback = await _buildLocalFallbackResult(
          itemName: itemName,
          category: selectedCategory,
          price: parsedPrice,
        );
        if (!mounted) return;
        setState(() {
          result = fallback;
          usedLocalFallback = true;
          isLoading = false;
        });
        AppFeedback.showInfo(
          context,
          'Generated local wardrobe compatibility comparison.',
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        errorMessage = e.message;
        isLoading = false;
      });
      AppFeedback.showError(context, e.message);
      if (e.isUnauthorized) {
        await widget.onSessionExpired?.call();
      }
    } catch (_) {
      final fallback = await _buildLocalFallbackResult(
        itemName: itemName,
        category: selectedCategory,
        price: parsedPrice,
      );
      if (!mounted) return;
      setState(() {
        result = fallback;
        usedLocalFallback = true;
        isLoading = false;
      });
      AppFeedback.showInfo(
        context,
        'Generated local wardrobe compatibility comparison.',
      );
    }
  }

  Widget scoreCard(
    String title,
    String value,
    String description,
    IconData icon, {
    double? progress,
    Color? accentColor,
  }) {
    final tint = accentColor ?? AppColors.deepForest;
    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.sageSoft,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: tint, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: AppTypography.cardTitle(
                          color: AppColors.charcoal,
                          fontSize: 15.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        value,
                        textAlign: TextAlign.end,
                        style: AppTypography.sectionHeading(
                          color: tint,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ],
                ),
                if (progress != null) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: progress.clamp(0.0, 1.0),
                      minHeight: 7,
                      backgroundColor: AppColors.softBeige,
                      color: tint,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  description,
                  style: AppTypography.body(
                    color: AppColors.mutedText,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget buildResults() {
    if (result == null) {
      return const SizedBox.shrink();
    }

    final data = result!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppSectionHeader(
          kicker: 'Result',
          title: 'Your Purchase Analysis',
          subtitle: 'Comparison against your current wardrobe',
        ),
        if (usedLocalFallback) ...[
          const SizedBox(height: 10),
          const AppStatusBanner(
            kind: FeedbackKind.info,
            message:
                'Local Wardrobe Fallback: Purchase-check API is unavailable. Showing category overlap against your saved wardrobe (not AI image similarity).',
          ),
        ],
        const SizedBox(height: 14),

        scoreCard(
          'Redundancy Score',
          '${data.redundancyScore.toStringAsFixed(0)}%',
          'Higher scores indicate more similarity to clothes you own.',
          Icons.content_copy,
          progress: data.redundancyScore / 100.0,
          accentColor: data.redundancyScore >= 70
              ? AppColors.warning
              : AppColors.deepForest,
        ),

        scoreCard(
          'Compatibility Score',
          data.id != null && !data.hasCompatibilityScore
              ? 'N/A'
              : '${data.compatibilityScore.toStringAsFixed(0)}%',
          data.id != null && !data.hasCompatibilityScore
              ? 'Outfit compatibility scoring skipped while ML service is disabled.'
              : 'How well this item matches your existing wardrobe.',
          Icons.checkroom,
          progress: data.id != null && !data.hasCompatibilityScore
              ? null
              : data.compatibilityScore / 100.0,
        ),

        scoreCard(
          'Verdict',
          data.verdict,
          'Recommendation based on your existing wardrobe.',
          Icons.lightbulb_outline,
        ),

        if (data.explanation.isNotEmpty) ...[
          const SizedBox(height: 8),
          EditorialCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Explanation',
                  style: AppTypography.cardTitle(
                    fontSize: 16,
                    color: AppColors.charcoal,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  data.explanation,
                  style: AppTypography.body(
                    color: AppColors.charcoal,
                    fontSize: 13.5,
                  ),
                ),
              ],
            ),
          ),
        ],

        if (data.matchingItems.isNotEmpty) ...[
          const SizedBox(height: 18),
          const AppSectionHeader(
            title: 'Similar Items in Your Wardrobe',
            subtitle: 'Already in your closet',
          ),
          const SizedBox(height: 10),
          ...data.matchingItems.map(
            (item) => EditorialCard(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              borderRadius: 14,
              child: Row(
                children: [
                  GarmentImage(
                    itemId: item.id,
                    apiClient: _apiClient,
                    imageUrl: item.imageUrl,
                    width: 44,
                    height: 44,
                    borderRadius: 10,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '${item.name} (${item.category})',
                      style: AppTypography.body(
                        fontWeight: FontWeight.w500,
                        color: AppColors.charcoal,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ] else if (data.similarItems.isNotEmpty) ...[
          const SizedBox(height: 18),
          const AppSectionHeader(
            title: 'Similar Items in Your Wardrobe',
            subtitle: 'Already in your closet',
          ),
          const SizedBox(height: 10),
          ...data.similarItems.map(
            (item) => EditorialCard(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              borderRadius: 14,
              child: Row(
                children: [
                  const Icon(
                    Icons.checkroom_outlined,
                    color: AppColors.deepForest,
                    size: 19,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      item,
                      style: AppTypography.body(
                        fontWeight: FontWeight.w500,
                        color: AppColors.charcoal,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],

        if (data.recommendation.isNotEmpty) ...[
          const SizedBox(height: 14),
          AppStatusBanner(
            kind: FeedbackKind.success,
            title: 'ReWear Recommendation',
            message: data.recommendation,
          ),
        ],
      ],
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _priceController.dispose();
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeSplashScope(
      child: Scaffold(
        backgroundColor: AppColors.warmIvory,
        appBar: AppBar(
          title: const Text('Should I Buy This?'),
          actions: [
            if (imageBase64 != null || result != null)
              IconButton(
                onPressed: isLoading
                    ? null
                    : () {
                        _nameController.clear();
                        _priceController.clear();
                        setState(() {
                          selectedCategory = null;
                          imageBase64 = null;
                          result = null;
                          errorMessage = null;
                          usedLocalFallback = false;
                        });
                      },
                icon: const Icon(Icons.restart_alt),
                tooltip: 'Clear form',
              ),
          ],
        ),
        body: ResponsiveBody(
          maxWidth: 780,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                EditorialCard(
                  padding: const EdgeInsets.all(20),
                  borderRadius: 22,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const EditorialPillBadge(
                        label: 'CONSIDERED SHOPPING',
                        backgroundColor: AppColors.sageSoft,
                        foregroundColor: AppColors.deepForest,
                        borderColor: AppColors.sageBorder,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Before you buy, check your wardrobe.',
                        style: AppTypography.sectionHeading(
                          color: AppColors.charcoal,
                          fontSize: 24,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Upload a photo of the item you are considering to avoid duplicates and check wardrobe compatibility.',
                        style: AppTypography.body(
                          color: AppColors.mutedText,
                          fontSize: 13.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                GestureDetector(
                  onTap: isLoading ? null : pickPurchaseImage,
                  child: Container(
                    height: 210,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: AppColors.border,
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
                    child: (imageBase64 == null &&
                            (result?.imageUrl?.isEmpty ?? true))
                        ? Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.all(15),
                                decoration: BoxDecoration(
                                  color: AppColors.warmIvory,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: AppColors.border),
                                ),
                                child: const Icon(
                                  Icons.add_photo_alternate_outlined,
                                  size: 32,
                                  color: AppColors.deepForest,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Upload purchase photo',
                                style: AppTypography.cardTitle(
                                  color: AppColors.charcoal,
                                  fontSize: 15.5,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Camera or gallery (up to 5 MB)',
                                style: AppTypography.body(
                                  color: AppColors.mutedText,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          )
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(19),
                                child: imageBase64 != null
                                    ? Image.memory(
                                        base64Decode(imageBase64!),
                                        fit: BoxFit.contain,
                                      )
                                    : GarmentImage(
                                        purchaseCheckId: result!.id,
                                        apiClient: _apiClient,
                                        imageUrl: result!.imageUrl ?? '',
                                        width: double.infinity,
                                        height: 210,
                                        borderRadius: 19,
                                        iconSize: 38,
                                      ),
                              ),
                              Positioned(
                                bottom: 10,
                                right: 10,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.charcoal
                                        .withValues(alpha: 0.8),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    'Tap to change',
                                    style: AppTypography.label(
                                      color: AppColors.white,
                                      fontSize: 11,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
                const SizedBox(height: 16),

                EditorialCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      TextField(
                        controller: _nameController,
                        decoration: const InputDecoration(
                          labelText: 'Item name (optional)',
                          hintText: 'e.g. Striped Linen Shirt',
                          prefixIcon: Icon(Icons.label_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: selectedCategory,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Category (optional)',
                              ),
                              items: editableClothingCategories
                                  .where((c) => c != 'uncertain')
                                  .map((c) {
                                return DropdownMenuItem(
                                  value: c,
                                  child: Text(
                                    categoryDisplayLabel(c),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              }).toList(),
                              onChanged: isLoading
                                  ? null
                                  : (value) =>
                                      setState(() => selectedCategory = value),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _priceController,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Price (₹)',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedOccasion,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Occasion',
                        ),
                        items: wardrobeOccasionOptions.map((occ) {
                          return DropdownMenuItem(
                            value: occ,
                            child: Text(occ, overflow: TextOverflow.ellipsis),
                          );
                        }).toList(),
                        onChanged: isLoading
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() => selectedOccasion = value);
                                }
                              },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),

                LuxuryPrimaryButton(
                  icon: Icons.auto_awesome,
                  label: isLoading ? 'Analysing...' : 'Analyse Purchase',
                  loading: isLoading,
                  onPressed: isLoading ? null : checkPurchase,
                ),

                if (isLoading) ...[
                  const SizedBox(height: 20),
                  const AppLoadingState(
                    message: 'Analysing against your wardrobe...',
                  ),
                ],

                if (errorMessage != null) ...[
                  const SizedBox(height: 18),
                  AppStatusBanner(
                    kind: FeedbackKind.error,
                    message: errorMessage!,
                  ),
                ],

                const SizedBox(height: 24),

                buildResults(),

                if (widget.isAuthenticated &&
                    !_apiClient.useMock &&
                    (_loadingHistory || _savedChecks.isNotEmpty)) ...[
                  const SizedBox(height: 24),
                  const AppSectionHeader(
                    title: 'Recent Purchase Checks',
                    subtitle: 'Saved analyses from your account',
                  ),
                  const SizedBox(height: 10),
                  if (_loadingHistory)
                    const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.deepForest,
                      ),
                    )
                  else
                    ..._savedChecks.map((chk) {
                      return EditorialCard(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            GarmentImage(
                              purchaseCheckId: chk.id,
                              apiClient: _apiClient,
                              imageUrl: chk.imageUrl ?? '',
                              width: 48,
                              height: 48,
                              borderRadius: 10,
                              iconSize: 22,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: InkWell(
                                onTap: () => _openSavedCheck(chk),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      chk.itemName ?? 'Prospective Item',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.cardTitle(
                                        color: AppColors.deepForest,
                                        fontSize: 14,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${chk.verdict} • ${chk.redundancyScore.toStringAsFixed(0)}% redundancy',
                                      style: AppTypography.body(
                                        color: AppColors.mutedText,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => _deleteSavedCheck(chk),
                              tooltip: 'Delete purchase check',
                              icon: const Icon(
                                Icons.delete_outline,
                                color: AppColors.danger,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
