import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import 'ui_feedback.dart';

/// Deep-green editorial banner without heavy gradients or drop shadows.
class EditorialHeroBanner extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color backgroundColor;
  final Color? borderColor;

  const EditorialHeroBanner({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.backgroundColor = AppColors.forestDeep,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: borderColor ?? AppColors.sage.withValues(alpha: 0.25),
          width: 1,
        ),
      ),
      child: Stack(
        children: [
          // Subtle minimalist botanical ring accent in top-right corner
          Positioned(
            right: -28,
            top: -28,
            child: IgnorePointer(
              child: Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppColors.sage.withValues(alpha: 0.14),
                    width: 1,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 4,
            top: 4,
            child: IgnorePointer(
              child: Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppColors.sage.withValues(alpha: 0.1),
                    width: 1,
                  ),
                ),
              ),
            ),
          ),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }
}

/// Small refined editorial pill badge (e.g., SMART REWEAR, CLOUD SYNCED, CPW).
class EditorialPillBadge extends StatelessWidget {
  final String label;
  final IconData? icon;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;

  const EditorialPillBadge({
    super.key,
    required this.label,
    this.icon,
    this.backgroundColor = AppColors.warmBeige,
    this.foregroundColor = AppColors.forestDeep,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(20),
        border: borderColor != null ? Border.all(color: borderColor!) : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13.5, color: foregroundColor),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: foregroundColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Editorial KPI metric card used on Home and Sustainability Analytics.
class StatMetricTile extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;
  final String? caption;
  final bool accentSage;

  const StatMetricTile({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
    this.caption,
    this.accentSage = false,
  });

  @override
  Widget build(BuildContext context) {
    return EditorialCard(
      color: accentSage ? AppColors.sageSoft : AppColors.white,
      borderColor: accentSage ? AppColors.sageBorder : AppColors.border,
      padding: const EdgeInsets.all(14),
      borderRadius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accentSage ? AppColors.white : AppColors.sageSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: AppColors.forest, size: 18),
              ),
              if (caption != null)
                Text(
                  caption!,
                  style: const TextStyle(
                    color: AppColors.mutedText,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: AppColors.forestDeep,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Frosted sage-tinted stat box used inside Deep Green hero banners.
class HeroMetricPill extends StatelessWidget {
  final String value;
  final String label;
  final IconData? icon;

  const HeroMetricPill({
    super.key,
    required this.value,
    required this.label,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
      decoration: BoxDecoration(
        color: AppColors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.sage.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, color: AppColors.sage, size: 17),
            const SizedBox(height: 4),
          ],
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: const TextStyle(
                color: AppColors.cream,
                fontSize: 18,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.cream.withValues(alpha: 0.78),
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Converts a hex string like `#244C3A` safely into a [Color].
Color colorFromHexSafe(String hex, {Color fallback = AppColors.warmBeige}) {
  try {
    final cleaned = hex.replaceAll('#', '').trim();
    if (cleaned.length == 6) {
      return Color(int.parse('FF$cleaned', radix: 16));
    }
    if (cleaned.length == 8) {
      return Color(int.parse(cleaned, radix: 16));
    }
    return fallback;
  } catch (_) {
    return fallback;
  }
}

/// Ensures Material widgets use [InkRipple.splashFactory] so test harnesses
/// without [AppTheme.lightTheme] do not fail loading `shaders/ink_sparkle.frag`.
class SafeSplashScope extends StatelessWidget {
  final Widget child;

  const SafeSplashScope({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (theme.splashFactory == InkRipple.splashFactory) {
      return child;
    }
    return Theme(
      data: theme.copyWith(splashFactory: InkRipple.splashFactory),
      child: child,
    );
  }
}
