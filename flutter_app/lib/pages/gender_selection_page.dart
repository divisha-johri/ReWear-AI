// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/style_preference.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../widgets/rewear_components.dart';

/// Luxury editorial gender / style preference onboarding and editing view.
class GenderSelectionView extends StatefulWidget {
  final StyleGenderPreference? initialSelection;
  final Future<void> Function(StyleGenderPreference preference) onContinue;
  final bool isEditing;

  const GenderSelectionView({
    super.key,
    this.initialSelection,
    required this.onContinue,
    this.isEditing = false,
  });

  @override
  State<GenderSelectionView> createState() => _GenderSelectionViewState();
}

class _GenderSelectionViewState extends State<GenderSelectionView> {
  StyleGenderPreference? _selected;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _selected = widget.initialSelection;
  }

  @override
  void didUpdateWidget(covariant GenderSelectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSelection != oldWidget.initialSelection &&
        _selected == null) {
      _selected = widget.initialSelection;
    }
  }

  Future<void> _handleContinue() async {
    final selected = _selected;
    if (selected == null || _saving) return;
    setState(() => _saving = true);
    try {
      await widget.onContinue(selected);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  List<String> _styleTagsFor(StyleGenderPreference pref) {
    switch (pref) {
      case StyleGenderPreference.male:
        return const ['Casual', 'Formal', 'Traditional', 'Streetwear', 'Party'];
      case StyleGenderPreference.female:
        return const [
          'Casual',
          'Formal',
          'Traditional',
          'Western',
          'Ethnic',
          'Party',
        ];
      case StyleGenderPreference.preferNotToSay:
        return const ['Versatile', 'Inclusive', 'Unisex', 'Everyday'];
    }
  }

  String _previewAssetFor(StyleGenderPreference pref) {
    switch (pref) {
      case StyleGenderPreference.male:
        return 'assets/images/look_male_casual.jpg';
      case StyleGenderPreference.female:
        return 'assets/images/look_female_editorial.jpg';
      case StyleGenderPreference.preferNotToSay:
        return 'assets/images/look_unisex_capsule.jpg';
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeSplashScope(
      child: ResponsiveBody(
        maxWidth: 660,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.isEditing ? 'STYLE SETTINGS' : 'CURATED FOR YOU',
                style: AppTypography.label(
                  color: AppColors.olive,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                "Let's personalize your style",
                style: AppTypography.mainHeading(
                  color: AppColors.charcoal,
                  fontSize: 32,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Tell us your style preference so we can recommend outfits that suit you.',
                style: AppTypography.body(
                  color: AppColors.mutedText,
                  fontSize: 14.5,
                ),
              ),
              const SizedBox(height: 22),

              // Selection option cards
              ...StyleGenderPreference.values.map((pref) {
                final isSelected = _selected == pref;
                final tags = _styleTagsFor(pref);

                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: LuxuryPressScale(
                    onTap: () => setState(() => _selected = pref),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? AppColors.white
                            : AppColors.ivorySurface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: isSelected
                              ? AppColors.deepForest
                              : AppColors.border,
                          width: isSelected ? 2 : 1,
                        ),
                        boxShadow: isSelected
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
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(20),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => setState(() => _selected = pref),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Curated fashion preview thumbnail
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(14),
                                  child: SizedBox(
                                    width: 72,
                                    height: 88,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        Image.asset(
                                          _previewAssetFor(pref),
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) => Container(
                                            color: AppColors.softBeige,
                                            child: Icon(
                                              pref.icon,
                                              color: AppColors.deepForest,
                                              size: 28,
                                            ),
                                          ),
                                        ),
                                        Positioned(
                                          left: 6,
                                          bottom: 6,
                                          child: Container(
                                            padding: const EdgeInsets.all(5),
                                            decoration: BoxDecoration(
                                              color: isSelected
                                                  ? AppColors.deepForest
                                                  : AppColors.white.withValues(
                                                      alpha: 0.9,
                                                    ),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Icon(
                                              pref.icon,
                                              size: 14,
                                              color: isSelected
                                                  ? AppColors.white
                                                  : AppColors.charcoal,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              pref.label,
                                              style: AppTypography.cardTitle(
                                                color: isSelected
                                                    ? AppColors.deepForest
                                                    : AppColors.charcoal,
                                                fontSize: 17.5,
                                              ),
                                            ),
                                          ),
                                          AnimatedSwitcher(
                                            duration: const Duration(
                                              milliseconds: 180,
                                            ),
                                            child: isSelected
                                                ? const Icon(
                                                    Icons.check_circle_rounded,
                                                    key: ValueKey('checked'),
                                                    color: AppColors.deepForest,
                                                    size: 22,
                                                  )
                                                : const Icon(
                                                    Icons
                                                        .radio_button_unchecked,
                                                    key: ValueKey('unchecked'),
                                                    color: AppColors.mutedTaupe,
                                                    size: 22,
                                                  ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        pref.cardDescription,
                                        style: AppTypography.body(
                                          color: AppColors.mutedText,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: tags.map((tag) {
                                          return Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 9,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isSelected
                                                  ? AppColors.sageSoft
                                                  : AppColors.warmIvory,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color: isSelected
                                                    ? AppColors.sageBorder
                                                    : AppColors.border,
                                              ),
                                            ),
                                            child: Text(
                                              tag,
                                              style: AppTypography.label(
                                                color: isSelected
                                                    ? AppColors.deepForest
                                                    : AppColors.mutedText,
                                                fontSize: 11,
                                                letterSpacing: 0.2,
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),

              const SizedBox(height: 6),

              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: AppColors.ivorySurface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 18,
                      color: AppColors.olive,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'These are recommendation defaults, not restrictions. You can explore every style and update this anytime in Profile.',
                        style: AppTypography.body(
                          color: AppColors.mutedText,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 22),

              LuxuryPressScale(
                onTap: (_selected == null || _saving) ? null : _handleContinue,
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: (_selected == null || _saving)
                        ? null
                        : _handleContinue,
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 52),
                      disabledBackgroundColor: AppColors.softBeige,
                      disabledForegroundColor: AppColors.mutedText,
                    ),
                    child: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: AppColors.white,
                            ),
                          )
                        : const Text('Continue'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-screen route wrapper when editing style preference from Profile or Discover.
class GenderSelectionPage extends StatelessWidget {
  final StyleGenderPreference? initialSelection;
  final bool isEditing;

  const GenderSelectionPage({
    super.key,
    this.initialSelection,
    this.isEditing = true,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.warmIvory,
      appBar: AppBar(
        title: Text(isEditing ? 'Style Preference' : 'Personalize Style'),
      ),
      body: SafeArea(
        child: GenderSelectionView(
          initialSelection: initialSelection,
          isEditing: isEditing,
          onContinue: (preference) async {
            if (context.mounted) {
              Navigator.pop(context, preference);
            }
          },
        ),
      ),
    );
  }
}
