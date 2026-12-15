import 'dart:convert';

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Displays a clothing item's base64 or network image with a neutral studio placeholder.
class GarmentImage extends StatelessWidget {
  final String imageBase64;
  final String imageUrl;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;
  final double iconSize;
  final Widget? emptyFallback;
  final Color? placeholderColor;

  const GarmentImage({
    super.key,
    this.imageBase64 = '',
    this.imageUrl = '',
    this.width,
    this.height,
    this.borderRadius = 14,
    this.fit = BoxFit.cover,
    this.iconSize = 28,
    this.emptyFallback,
    this.placeholderColor,
  });

  @override
  Widget build(BuildContext context) {
    final bg = placeholderColor ?? AppColors.warmIvory;

    final Widget fallback =
        emptyFallback ??
        Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(color: AppColors.border.withValues(alpha: 0.7)),
          ),
          child: Center(
            child: Icon(
              Icons.checkroom_outlined,
              color: AppColors.mutedTaupe,
              size: iconSize,
            ),
          ),
        );

    final Widget brokenFallback = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: AppColors.border.withValues(alpha: 0.7)),
      ),
      child: Center(
        child: Icon(
          Icons.image_not_supported_outlined,
          color: AppColors.mutedTaupe,
          size: iconSize,
        ),
      ),
    );

    if (imageBase64.isNotEmpty) {
      try {
        final rawBase64 = imageBase64.contains(',')
            ? imageBase64.split(',').last
            : imageBase64;
        return ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius),
          child: Image.memory(
            base64Decode(rawBase64),
            width: width,
            height: height,
            fit: fit,
            errorBuilder: (_, _, _) => brokenFallback,
          ),
        );
      } catch (_) {
        return fallback;
      }
    }

    if (imageUrl.startsWith('http://') || imageUrl.startsWith('https://')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Image.network(
          imageUrl,
          width: width,
          height: height,
          fit: fit,
          errorBuilder: (_, _, _) => brokenFallback,
        ),
      );
    }

    return fallback;
  }
}
