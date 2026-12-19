// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/outfit_recommendation_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'garment_image.dart';

/// Editorial visual preview for a recommended outfit: renders real wardrobe
/// photos when matched items have uploaded images (including authenticated
/// `local://` private images), backend image URLs when available, or curated
/// editorial fallback visuals offline.
class OutfitVisualPreview extends StatelessWidget {
  final CuratedOutfitLook look;
  final double height;
  final ApiClient? apiClient;

  const OutfitVisualPreview({
    super.key,
    required this.look,
    this.height = 178,
    this.apiClient,
  });

  bool get _hasAuthenticatedClient =>
      apiClient != null && (apiClient!.authToken?.trim().isNotEmpty ?? false);

  bool _isPrivateImageRef(String url) {
    final trimmed = url.trim();
    return trimmed.startsWith('local://') ||
        trimmed.startsWith('/wardrobe/items/') ||
        trimmed.contains('/wardrobe/items/');
  }

  bool _canRenderWardrobeItemPhoto(Map<String, dynamic> item) {
    final b64 = item['imageBase64']?.toString().trim() ?? '';
    if (b64.isNotEmpty) return true;
    final url =
        (item['imageUrl']?.toString() ?? item['image_url']?.toString() ?? '')
            .trim();
    if (url.isEmpty) return false;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return !_isPrivateImageRef(url) || _hasAuthenticatedClient;
    }
    if (_isPrivateImageRef(url)) {
      final itemId = item['id']?.toString().trim() ?? '';
      return _hasAuthenticatedClient &&
          itemId.isNotEmpty &&
          !itemId.startsWith('wardrobe_');
    }
    return false;
  }

  Widget _itemErrorFallback(Map<String, dynamic> item) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.warmBeige,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.checkroom_outlined,
              color: AppColors.deepForest,
              size: 26,
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                item['name']?.toString() ?? 'Item',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.label(
                  color: AppColors.charcoal,
                  fontSize: 10,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final matchedWithPhotos =
        look.matchedWardrobeItems.where(_canRenderWardrobeItemPhoto).toList();

    if (matchedWithPhotos.isNotEmpty) {
      final items = matchedWithPhotos.take(3).toList();
      return SizedBox(
        height: 128,
        child: Row(
          children: items.asMap().entries.map((entry) {
            final idx = entry.key;
            final item = entry.value;
            final itemId = item['id']?.toString() ?? '';
            final b64 = item['imageBase64']?.toString() ?? '';
            final url = item['imageUrl']?.toString() ??
                item['image_url']?.toString() ??
                '';
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: idx < items.length - 1 ? 8 : 0),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GarmentImage(
                      itemId: itemId,
                      apiClient: apiClient,
                      imageBase64: b64,
                      imageUrl: url,
                      height: 128,
                      borderRadius: 16,
                      iconSize: 28,
                      emptyFallback: _itemErrorFallback(item),
                      errorFallback: _itemErrorFallback(item),
                    ),
                    Positioned(
                      left: 6,
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.charcoal.withValues(alpha: 0.8),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          item['name']?.toString() ?? 'Item',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.label(
                            color: AppColors.white,
                            fontSize: 10.5,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      );
    }

    final remoteUrl = look.remoteImageUrl?.trim() ?? '';
    final primaryItemId = look.matchedWardrobeItems.isNotEmpty
        ? look.matchedWardrobeItems.first['id']?.toString() ?? ''
        : '';
    final canRenderRemote = remoteUrl.isNotEmpty &&
        ((!_isPrivateImageRef(remoteUrl) &&
                (remoteUrl.startsWith('http://') ||
                    remoteUrl.startsWith('https://'))) ||
            (_isPrivateImageRef(remoteUrl) &&
                _hasAuthenticatedClient &&
                primaryItemId.isNotEmpty &&
                !primaryItemId.startsWith('wardrobe_')));
    if (canRenderRemote) {
      return GarmentImage(
        itemId: primaryItemId.isNotEmpty ? primaryItemId : null,
        apiClient: apiClient,
        imageUrl: remoteUrl,
        height: height,
        width: double.infinity,
        borderRadius: 16,
        emptyFallback: _paletteFallback(),
        errorFallback: _paletteFallback(),
      );
    }

    final assetPath = look.assetImagePath;
    if (assetPath != null && assetPath.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Container(
              height: height,
              color: AppColors.warmIvory,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.asset(
                    assetPath,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => _paletteFallback(),
                  ),
                  Positioned(
                    right: 10,
                    bottom: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.white.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: look.pieces.take(3).map((piece) {
                          return Container(
                            width: 11,
                            height: 11,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            decoration: BoxDecoration(
                              color: piece.swatchColor,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: AppColors.border,
                                width: 0.8,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return _paletteFallback();
  }

  Widget _paletteFallback() {
    final pieces = look.pieces.take(3).toList();
    return SizedBox(
      height: 112,
      child: Row(
        children: pieces.asMap().entries.map((entry) {
          final idx = entry.key;
          final piece = entry.value;
          final isDark =
              ThemeData.estimateBrightnessForColor(piece.swatchColor) ==
              Brightness.dark;
          final fg = isDark ? AppColors.warmIvory : AppColors.charcoal;

          return Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: idx < pieces.length - 1 ? 8 : 0),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: piece.swatchColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: (isDark ? AppColors.white : AppColors.deepForest)
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(piece.icon, size: 17, color: fg),
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            piece.category.toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: AppTypography.label(
                              color: fg.withValues(alpha: 0.72),
                              fontSize: 8.5,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      piece.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.cardTitle(
                        color: fg,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}
