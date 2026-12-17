// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_typography.dart';

export '../theme/app_theme.dart' show SafeSplashScope;

/// Semantic types for inline banners and floating notifications.
enum FeedbackKind { info, success, warning, error }

/// Consistent floating SnackBar helpers across ReWear AI.
class AppFeedback {
  AppFeedback._();

  static void showSuccess(BuildContext context, String message) {
    _show(context, message, kind: FeedbackKind.success);
  }

  static void showWarning(BuildContext context, String message) {
    _show(context, message, kind: FeedbackKind.warning);
  }

  static void showError(BuildContext context, String message) {
    _show(context, message, kind: FeedbackKind.error);
  }

  static void showInfo(BuildContext context, String message) {
    _show(context, message, kind: FeedbackKind.info);
  }

  static void _show(
    BuildContext context,
    String message, {
    required FeedbackKind kind,
  }) {
    final (IconData icon, Color bg) = switch (kind) {
      FeedbackKind.success => (Icons.check_circle_outline, AppColors.deepForest),
      FeedbackKind.warning => (Icons.info_outline, AppColors.warning),
      FeedbackKind.error => (Icons.error_outline, AppColors.danger),
      FeedbackKind.info => (Icons.info_outline, AppColors.charcoal),
    };

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          backgroundColor: bg,
          content: Row(
            children: [
              Icon(icon, color: AppColors.white, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: AppTypography.body(
                    color: AppColors.white,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
  }
}

/// Reusable confirmation dialog with luxury editorial styling.
class AppConfirmDialog {
  AppConfirmDialog._();

  static Future<bool> show(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = 'Confirm',
    String cancelLabel = 'Cancel',
    bool isDestructive = true,
    IconData? icon,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          icon: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isDestructive ? AppColors.dangerBg : AppColors.sageSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(
              icon ??
                  (isDestructive
                      ? Icons.delete_outline
                      : Icons.help_outline_rounded),
              color: isDestructive ? AppColors.danger : AppColors.deepForest,
              size: 26,
            ),
          ),
          title: Text(
            title,
            style: AppTypography.sectionHeading(
              color: AppColors.charcoal,
              fontSize: 21,
            ),
          ),
          content: Text(
            message,
            textAlign: TextAlign.center,
            style: AppTypography.body(
              color: AppColors.mutedText,
              fontSize: 14,
            ),
          ),
          actionsAlignment: MainAxisAlignment.spaceEvenly,
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(116, 46),
              ),
              child: Text(cancelLabel),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(116, 46),
                backgroundColor:
                    isDestructive ? AppColors.danger : AppColors.deepForest,
                foregroundColor: AppColors.white,
              ),
              child: Text(confirmLabel),
            ),
          ],
        );
      },
    );
    return confirmed ?? false;
  }
}

/// Clean luxury editorial surface card with subtle depth and 16-22px radius.
class EditorialCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final Color color;
  final Color? borderColor;
  final double borderRadius;
  final bool elevated;

  const EditorialCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.color = AppColors.white,
    this.borderColor,
    this.borderRadius = 18,
    this.elevated = true,
  });

  @override
  Widget build(BuildContext context) {
    final card = Container(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: borderColor ?? AppColors.border,
          width: 1,
        ),
        boxShadow: elevated
            ? const [
                BoxShadow(
                  color: AppColors.shadowSoft,
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(borderRadius),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: padding,
          child: child,
        ),
      ),
    );

    if (margin != null) {
      return Padding(padding: margin!, child: card);
    }
    return card;
  }
}

/// Editorial section header using Playfair Display headings and Olive/DM Sans kickers.
class AppSectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? kicker;
  final Widget? trailing;

  const AppSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.kicker,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (kicker != null && kicker!.isNotEmpty) ...[
                Text(
                  kicker!.toUpperCase(),
                  style: AppTypography.label(
                    color: AppColors.olive,
                    fontSize: 11,
                    letterSpacing: 1.4,
                  ),
                ),
                const SizedBox(height: 3),
              ],
              Text(
                title,
                style: AppTypography.sectionHeading(
                  color: AppColors.charcoal,
                  fontSize: 22.5,
                ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: AppTypography.body(
                    color: AppColors.mutedText,
                    fontSize: 13.5,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing!,
        ],
      ],
    );
  }
}

/// Understated inline status banner.
class AppStatusBanner extends StatelessWidget {
  final FeedbackKind kind;
  final String message;
  final String? title;
  final Widget? trailing;

  const AppStatusBanner({
    super.key,
    required this.kind,
    required this.message,
    this.title,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color fg, Color bg, Color border) = switch (kind) {
      FeedbackKind.success => (
          Icons.check_circle_outline,
          AppColors.deepForest,
          AppColors.sageSoft,
          AppColors.sageBorder,
        ),
      FeedbackKind.warning => (
          Icons.auto_fix_high,
          AppColors.warning,
          AppColors.warningBg,
          AppColors.warning.withValues(alpha: 0.25),
        ),
      FeedbackKind.error => (
          Icons.error_outline,
          AppColors.danger,
          AppColors.dangerBg,
          AppColors.danger.withValues(alpha: 0.25),
        ),
      FeedbackKind.info => (
          Icons.info_outline,
          AppColors.olive,
          AppColors.ivorySurface,
          AppColors.border,
        ),
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: fg, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null && title!.isNotEmpty) ...[
                  Text(
                    title!,
                    style: AppTypography.cardTitle(
                      color: fg,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Text(
                  message,
                  style: AppTypography.body(
                    color: kind == FeedbackKind.error ? fg : AppColors.charcoal,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Consistent centered loading indicator.
class AppLoadingState extends StatelessWidget {
  final String message;

  const AppLoadingState({
    super.key,
    this.message = 'Loading your wardrobe...',
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppColors.white,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.border),
                boxShadow: const [
                  BoxShadow(
                    color: AppColors.shadowSoft,
                    blurRadius: 16,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: AppColors.deepForest,
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppTypography.body(
                color: AppColors.charcoal,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Consistent centered empty state card.
class AppEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return EditorialCard(
      color: AppColors.white,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 30),
      borderRadius: 20,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              color: AppColors.warmIvory,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: Icon(icon, color: AppColors.deepForest, size: 28),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppTypography.sectionHeading(
              color: AppColors.charcoal,
              fontSize: 20,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTypography.body(
              color: AppColors.mutedText,
              fontSize: 13.5,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: onAction,
              icon: const Icon(Icons.add, size: 18),
              label: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

/// Consistent retryable error state view.
class AppErrorState extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback onRetry;

  const AppErrorState({
    super.key,
    required this.title,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: EditorialCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: const BoxDecoration(
                  color: AppColors.dangerBg,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.error_outline,
                  color: AppColors.danger,
                  size: 28,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: AppTypography.sectionHeading(
                  color: AppColors.charcoal,
                  fontSize: 20,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: AppTypography.body(
                  color: AppColors.mutedText,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 18),
              ElevatedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Try Again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
