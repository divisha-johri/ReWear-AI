// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'ui_feedback.dart';

export '../theme/app_theme.dart' show SafeSplashScope;

/// Subtle press-scale micro-interaction wrapper for buttons and interactive cards.
class LuxuryPressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double pressedScale;

  const LuxuryPressScale({
    super.key,
    required this.child,
    this.onTap,
    this.pressedScale = 0.985,
  });

  @override
  State<LuxuryPressScale> createState() => _LuxuryPressScaleState();
}

class _LuxuryPressScaleState extends State<LuxuryPressScale> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: widget.onTap == null
          ? null
          : (_) => setState(() => _pressed = true),
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// Primary Deep Forest CTA button with subtle press micro-interaction.
class LuxuryPrimaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool loading;
  final bool expand;

  const LuxuryPrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.loading = false,
    this.expand = true,
  });

  @override
  Widget build(BuildContext context) {
    final btn = LuxuryPressScale(
      onTap: (loading || onPressed == null) ? null : onPressed,
      child: ElevatedButton(
        onPressed: loading ? null : onPressed,
        child: loading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: AppColors.white,
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    );

    if (expand) {
      return SizedBox(width: double.infinity, child: btn);
    }
    return btn;
  }
}

/// Secondary crisp white outlined button with subtle press micro-interaction.
class LuxurySecondaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool expand;

  const LuxurySecondaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.expand = true,
  });

  @override
  Widget build(BuildContext context) {
    final btn = LuxuryPressScale(
      onTap: onPressed,
      child: OutlinedButton(
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );

    if (expand) {
      return SizedBox(width: double.infinity, child: btn);
    }
    return btn;
  }
}

/// Reusable luxury search field with clear control.
class LuxurySearchBar extends StatelessWidget {
  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback? onClear;

  const LuxurySearchBar({
    super.key,
    required this.controller,
    required this.hintText,
    required this.onChanged,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: AppColors.shadowSoft,
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        style: AppTypography.body(fontSize: 14),
        decoration: InputDecoration(
          hintText: hintText,
          prefixIcon: const Icon(
            Icons.search,
            color: AppColors.olive,
            size: 20,
          ),
          suffixIcon: controller.text.isNotEmpty
              ? IconButton(
                  onPressed: () {
                    controller.clear();
                    if (onClear != null) {
                      onClear!();
                    } else {
                      onChanged('');
                    }
                  },
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'Clear search',
                )
              : null,
        ),
      ),
    );
  }
}

/// Editorial banner container — defaults to refined White surface or subtle Deep Forest focal card.
class EditorialHeroBanner extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color backgroundColor;
  final Color? borderColor;

  const EditorialHeroBanner({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.backgroundColor = AppColors.white,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark =
        ThemeData.estimateBrightnessForColor(backgroundColor) ==
        Brightness.dark;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: borderColor ??
              (isDark
                  ? AppColors.sage.withValues(alpha: 0.22)
                  : AppColors.border),
          width: 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: AppColors.shadowSoft,
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

/// Editorial photographic banner with clean Warm Ivory overlay readability.
class EditorialPhotoCard extends StatelessWidget {
  final String assetPath;
  final double height;
  final double borderRadius;
  final Widget? overlayBadge;

  const EditorialPhotoCard({
    super.key,
    required this.assetPath,
    this.height = 176,
    this.borderRadius = 18,
    this.overlayBadge,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              assetPath,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                color: AppColors.softBeige,
                child: const Center(
                  child: Icon(
                    Icons.checkroom_outlined,
                    color: AppColors.olive,
                    size: 36,
                  ),
                ),
              ),
            ),
            if (overlayBadge != null)
              Positioned(
                left: 12,
                bottom: 12,
                child: overlayBadge!,
              ),
          ],
        ),
      ),
    );
  }
}

/// Refined editorial pill badge.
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
    this.backgroundColor = AppColors.softBeige,
    this.foregroundColor = AppColors.charcoal,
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
              style: AppTypography.label(
                color: foregroundColor,
                fontSize: 11,
                letterSpacing: 0.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Editorial KPI metric card using Playfair Display values and DM Sans labels.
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
      padding: const EdgeInsets.all(15),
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
                  color: accentSage ? AppColors.white : AppColors.warmIvory,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: AppColors.deepForest, size: 18),
              ),
              if (caption != null)
                Text(
                  caption!,
                  style: AppTypography.label(
                    color: AppColors.mutedText,
                    fontSize: 10.5,
                    letterSpacing: 0.2,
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
                  style: AppTypography.sectionHeading(
                    color: AppColors.charcoal,
                    fontSize: 25,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.body(
                  color: AppColors.mutedText,
                  fontSize: 12.5,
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

/// Stat pill used inside compact Deep Forest hero cards or light studio panels.
class HeroMetricPill extends StatelessWidget {
  final String value;
  final String label;
  final IconData? icon;
  final bool lightSurface;

  const HeroMetricPill({
    super.key,
    required this.value,
    required this.label,
    this.icon,
    this.lightSurface = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = lightSurface
        ? AppColors.warmIvory
        : AppColors.white.withValues(alpha: 0.1);
    final border = lightSurface
        ? AppColors.border
        : AppColors.sage.withValues(alpha: 0.25);
    final valueColor = lightSurface ? AppColors.charcoal : AppColors.warmIvory;
    final labelColor = lightSurface
        ? AppColors.mutedText
        : AppColors.warmIvory.withValues(alpha: 0.78);
    final iconColor = lightSurface ? AppColors.olive : AppColors.sage;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, color: iconColor, size: 17),
            const SizedBox(height: 4),
          ],
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: AppTypography.sectionHeading(
                color: valueColor,
                fontSize: 20,
              ),
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: AppTypography.label(
                color: labelColor,
                fontSize: 11,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Safely parses a `#RRGGBB` string into a [Color] with a Soft Beige fallback.
Color colorFromHexSafe(String? rawHex) {
  final hex = (rawHex ?? '').trim().replaceFirst('#', '');
  if (hex.length == 6) {
    final value = int.tryParse('FF$hex', radix: 16);
    if (value != null) return Color(value);
  }
  if (hex.length == 8) {
    final value = int.tryParse(hex, radix: 16);
    if (value != null) return Color(value);
  }
  return AppColors.softBeige;
}
