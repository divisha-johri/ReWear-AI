// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../daily_wear_page.dart';
import '../models/style_preference.dart';
import '../models/user_profile.dart';
import '../services/api_client.dart';
import '../services/auth_session_service.dart';
import '../sustainability_dashboard_page.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../virtual_try_on_page.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';
import 'gender_selection_page.dart';
import 'purchase_check_page.dart';

/// Luxury editorial Profile & Settings page (accessible from top bar or route).
class ProfilePage extends StatelessWidget {
  final int totalClothes;
  final int reusedItems;
  final double averageCostPerWear;
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final bool useMockApi;
  final ValueChanged<bool>? onToggleMockApi;
  final VoidCallback? onSignIn;
  final VoidCallback? onCreateAccount;
  final Future<void> Function()? onLogout;
  final ValueChanged<UserProfile>? onProfileUpdated;
  final Future<void> Function()? onAccountDeleted;
  final Future<void> Function()? onSessionExpired;
  final StyleGenderPreference? genderPreference;
  final Future<void> Function(StyleGenderPreference preference)?
      onChangeGenderPreference;

  const ProfilePage({
    super.key,
    required this.totalClothes,
    required this.reusedItems,
    this.averageCostPerWear = 0,
    this.currentUser,
    this.apiClient,
    this.useMockApi = false,
    this.onToggleMockApi,
    this.onSignIn,
    this.onCreateAccount,
    this.onLogout,
    this.onProfileUpdated,
    this.onAccountDeleted,
    this.onSessionExpired,
    this.genderPreference,
    this.onChangeGenderPreference,
  });

  Future<void> _confirmSignOut(BuildContext context) async {
    if (onLogout == null) return;
    final confirmed = await AppConfirmDialog.show(
      context,
      title: 'Sign out of ReWear AI?',
      message:
          'You will be signed out and local cached session, private images, and account wardrobe data will be cleared from this device.',
      confirmLabel: 'Sign Out',
      isDestructive: true,
      icon: Icons.logout_rounded,
    );
    if (confirmed) {
      await onLogout!();
    }
  }

  Future<void> _editStylePreference(BuildContext context) async {
    final updated = await Navigator.push<StyleGenderPreference>(
      context,
      AppPageRoute<StyleGenderPreference>(
        builder: (_) => GenderSelectionPage(
          initialSelection: genderPreference,
          isEditing: true,
        ),
      ),
    );
    if (updated != null && onChangeGenderPreference != null) {
      await onChangeGenderPreference!(updated);
      if (context.mounted) {
        AppFeedback.showSuccess(
          context,
          'Style preference updated to ${updated.label}.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeSplashScope(
      child: Scaffold(
        backgroundColor: AppColors.warmIvory,
        appBar: AppBar(
          title: const Text('Profile & Settings'),
        ),
        body: ProfileContent(
          totalClothes: totalClothes,
          reusedItems: reusedItems,
          averageCostPerWear: averageCostPerWear,
          currentUser: currentUser,
          apiClient: apiClient,
          useMockApi: useMockApi,
          onToggleMockApi: onToggleMockApi,
          onSignIn: onSignIn,
          onCreateAccount: onCreateAccount,
          onLogout: onLogout != null ? () => _confirmSignOut(context) : null,
          onProfileUpdated: onProfileUpdated,
          onAccountDeleted: onAccountDeleted,
          onSessionExpired: onSessionExpired,
          genderPreference: genderPreference,
          onEditStylePreference: onChangeGenderPreference != null
              ? () => _editStylePreference(context)
              : null,
        ),
      ),
    );
  }
}

class ProfileContent extends StatelessWidget {
  final int totalClothes;
  final int reusedItems;
  final double averageCostPerWear;
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final bool useMockApi;
  final ValueChanged<bool>? onToggleMockApi;
  final VoidCallback? onSignIn;
  final VoidCallback? onCreateAccount;
  final Future<void> Function()? onLogout;
  final ValueChanged<UserProfile>? onProfileUpdated;
  final Future<void> Function()? onAccountDeleted;
  final Future<void> Function()? onSessionExpired;
  final StyleGenderPreference? genderPreference;
  final Future<void> Function()? onEditStylePreference;

  const ProfileContent({
    super.key,
    required this.totalClothes,
    required this.reusedItems,
    this.averageCostPerWear = 0,
    this.currentUser,
    this.apiClient,
    this.useMockApi = false,
    this.onToggleMockApi,
    this.onSignIn,
    this.onCreateAccount,
    this.onLogout,
    this.onProfileUpdated,
    this.onAccountDeleted,
    this.onSessionExpired,
    this.genderPreference,
    this.onEditStylePreference,
  });

  Future<void> _openEditProfile(BuildContext context, UserProfile user) async {
    if (apiClient == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _EditProfileSheet(
        user: user,
        apiClient: apiClient!,
        onUpdated: (updated) {
          onProfileUpdated?.call(updated);
          if (context.mounted) {
            AppFeedback.showSuccess(context, 'Profile updated successfully.');
          }
        },
        onSessionExpired: () async {
          if (onSessionExpired != null) {
            await onSessionExpired!();
          }
        },
      ),
    );
  }

  Future<void> _openChangePassword(BuildContext context) async {
    if (apiClient == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.cream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ChangePasswordSheet(
        apiClient: apiClient!,
        onPasswordChanged: (message) {
          if (context.mounted) {
            AppFeedback.showSuccess(context, message);
          }
        },
        onSessionExpired: () async {
          if (onSessionExpired != null) {
            await onSessionExpired!();
          }
        },
      ),
    );
  }

  Future<void> _openDeleteAccount(BuildContext context) async {
    if (apiClient == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _DeleteAccountDialog(
        apiClient: apiClient!,
        onDeleted: () async {
          if (onAccountDeleted != null) {
            await onAccountDeleted!();
          }
        },
        onSessionExpired: () async {
          if (onSessionExpired != null) {
            await onSessionExpired!();
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = currentUser;

    return ResponsiveBody(
      maxWidth: 780,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        child: Column(
          children: [
            // LUXURY EDITORIAL MEMBER CARD
            EditorialCard(
              padding: const EdgeInsets.all(22),
              borderRadius: 22,
              child: Column(
                children: [
                  Container(
                    width: 78,
                    height: 78,
                    decoration: BoxDecoration(
                      color: AppColors.warmIvory,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: AppColors.softBeige,
                        width: 2,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        (user?.displayName.isNotEmpty ?? false)
                            ? user!.displayName[0].toUpperCase()
                            : 'R',
                        style: AppTypography.mainHeading(
                          color: AppColors.deepForest,
                          fontSize: 30,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    user?.displayName ?? 'Fashion Lover',
                    style: AppTypography.sectionHeading(
                      color: AppColors.charcoal,
                      fontSize: 25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    user?.email ?? 'ReWear AI Member • Local Atelier',
                    style: AppTypography.body(
                      color: AppColors.mutedText,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.warmIvory,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: user == null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Sign in to sync your wardrobe and wear logs with the ReWear cloud.',
                                textAlign: TextAlign.center,
                                style: AppTypography.body(
                                  color: AppColors.mutedText,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: LuxuryPrimaryButton(
                                      label: 'Sign In',
                                      onPressed: onSignIn,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: LuxurySecondaryButton(
                                      label: 'Sign Up',
                                      onPressed: onCreateAccount,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              const Icon(
                                Icons.cloud_done_outlined,
                                color: AppColors.deepForest,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Account connected to ReWear Cloud',
                                  style: AppTypography.cardTitle(
                                    color: AppColors.charcoal,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: onLogout,
                                child: const Text('Sign Out'),
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            const AppSectionHeader(
              kicker: 'Overview',
              title: 'Your Wardrobe Summary',
              subtitle: 'Live metrics from your closet activity',
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 124,
                    child: StatMetricTile(
                      icon: Icons.checkroom_outlined,
                      value: totalClothes.toString(),
                      label: 'Clothing Items',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 124,
                    child: StatMetricTile(
                      icon: Icons.calendar_today_outlined,
                      value: reusedItems.toString(),
                      label: 'Wear Logs',
                      accentSage: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _profileTile(
              Icons.cloud_outlined,
              'Sync Status',
              user != null ? 'Cloud Synced' : 'Local Mode',
            ),
            const SizedBox(height: 22),

            const AppSectionHeader(
              kicker: 'Personalization',
              title: 'Style & Recommendation Settings',
              subtitle:
                  'Customize default outfit recommendations without restricting other styles',
            ),
            const SizedBox(height: 12),
            EditorialCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.sageSoft,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          genderPreference?.icon ?? Icons.style_outlined,
                          color: AppColors.deepForest,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Style Preference',
                              style: AppTypography.cardTitle(
                                color: AppColors.charcoal,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              genderPreference?.cardDescription ??
                                  'Choose your style preference in Discover or here.',
                              style: AppTypography.body(
                                color: AppColors.mutedText,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      EditorialPillBadge(
                        label: genderPreference?.label ?? 'Not Set',
                        backgroundColor: AppColors.softBeige,
                        foregroundColor: AppColors.charcoal,
                      ),
                    ],
                  ),
                  if (onEditStylePreference != null) ...[
                    const SizedBox(height: 14),
                    LuxurySecondaryButton(
                      icon: Icons.tune_rounded,
                      label: genderPreference == null
                          ? 'Set Style Preference'
                          : 'Change Style Preference',
                      onPressed: onEditStylePreference,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 22),

            const AppSectionHeader(
              kicker: 'Atelier Tools',
              title: 'Wardrobe Studio',
              subtitle:
                  'Inspect analytics, preview virtual fits, or evaluate purchases',
            ),
            const SizedBox(height: 12),
            EditorialCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LuxuryPrimaryButton(
                    icon: Icons.shopping_bag_outlined,
                    label: 'Check Before You Buy',
                    onPressed: () {
                      Navigator.push(
                        context,
                        AppPageRoute<void>(
                          builder: (context) => PurchaseCheckPage(
                            apiClient: apiClient,
                            isAuthenticated: user != null,
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  LuxurySecondaryButton(
                    icon: Icons.analytics_outlined,
                    label: 'View Wardrobe Analytics',
                    onPressed: () {
                      Navigator.push(
                        context,
                        AppPageRoute<void>(
                          builder: (context) => WardrobeAnalyticsPage(
                            apiClient: apiClient,
                            isAuthenticated: user != null,
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: LuxurySecondaryButton(
                          icon: Icons.calendar_today_outlined,
                          label: 'Daily Wear',
                          onPressed: () {
                            Navigator.push(
                              context,
                              AppPageRoute<void>(
                                builder: (_) => DailyWearPage(
                                  apiClient: apiClient,
                                  isAuthenticated: user != null,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: LuxurySecondaryButton(
                          icon: Icons.accessibility_new_rounded,
                          label: 'Try-On',
                          onPressed: () {
                            Navigator.push(
                              context,
                              AppPageRoute<void>(
                                builder: (_) => const VirtualTryOnPage(),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            if (user != null && apiClient != null) ...[
              const SizedBox(height: 16),
              EditorialCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Account Management',
                      style: AppTypography.cardTitle(
                        color: AppColors.charcoal,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (user.climateZone != null &&
                        user.climateZone!.trim().isNotEmpty) ...[
                      Row(
                        children: [
                          const Icon(
                            Icons.thermostat_outlined,
                            color: AppColors.deepForest,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Climate zone: ${user.climateZone}',
                              style: AppTypography.body(
                                color: AppColors.mutedText,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                    OutlinedButton.icon(
                      onPressed: () => _openEditProfile(context, user),
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Edit Profile'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => _openChangePassword(context),
                      icon: const Icon(Icons.lock_reset_outlined),
                      label: const Text('Change Password'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => _openDeleteAccount(context),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.danger,
                        side: const BorderSide(color: AppColors.danger),
                      ),
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: const Text('Delete Account'),
                    ),
                  ],
                ),
              ),
            ],

            if (onToggleMockApi != null) ...[
              const SizedBox(height: 16),
              EditorialCard(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: SwitchListTile(
                  title: Text(
                    'Mock API Mode',
                    style: AppTypography.cardTitle(
                      color: AppColors.charcoal,
                      fontSize: 14.5,
                    ),
                  ),
                  subtitle: Text(
                    useMockApi
                        ? 'Using simulated API responses'
                        : 'Live FastAPI (${apiClient?.baseUrl ?? ''})',
                    style: AppTypography.body(
                      color: AppColors.mutedText,
                      fontSize: 12.5,
                    ),
                  ),
                  value: useMockApi,
                  activeThumbColor: AppColors.deepForest,
                  onChanged: (value) {
                    onToggleMockApi!(value);
                    AppFeedback.showInfo(
                      context,
                      value
                          ? 'Switched to Mock API Mode.'
                          : 'Switched to Live FastAPI Mode.',
                    );
                  },
                ),
              ),
            ],

            const SizedBox(height: 28),
            Text(
              'REWEAR AI',
              style: AppTypography.sectionHeading(
                color: AppColors.deepForest,
                fontSize: 18,
              ).copyWith(letterSpacing: 2.4),
            ),
            const SizedBox(height: 4),
            Text(
              'Smart Wardrobe & Luxury Editorial Studio',
              style: AppTypography.editorialAccent(
                color: AppColors.olive,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  static Widget _profileTile(IconData icon, String title, String value) {
    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      borderRadius: 16,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.warmIvory,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: AppColors.deepForest, size: 19),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: AppTypography.body(
                color: AppColors.charcoal,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
            EditorialPillBadge(
            label: value,
            backgroundColor: AppColors.softBeige,
            foregroundColor: AppColors.charcoal,
          ),
        ],
      ),
    );
  }
}

class _EditProfileSheet extends StatefulWidget {
  final UserProfile user;
  final ApiClient apiClient;
  final ValueChanged<UserProfile> onUpdated;
  final Future<void> Function() onSessionExpired;

  const _EditProfileSheet({
    required this.user,
    required this.apiClient,
    required this.onUpdated,
    required this.onSessionExpired,
  });

  @override
  State<_EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends State<_EditProfileSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _fullNameController;
  late final TextEditingController _emailController;
  late final TextEditingController _climateZoneController;
  late final TextEditingController _stylesController;

  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _fullNameController = TextEditingController(
      text: widget.user.fullName ?? '',
    );
    _emailController = TextEditingController(text: widget.user.email);
    _climateZoneController = TextEditingController(
      text: widget.user.climateZone ?? '',
    );
    final rawStyles = widget.user.stylePreferences?['styles'];
    final styleText = rawStyles is List
        ? rawStyles.map((e) => e.toString()).join(', ')
        : (widget.user.stylePreferences?['preferred_style']?.toString() ?? '');
    _stylesController = TextEditingController(text: styleText);
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _emailController.dispose();
    _climateZoneController.dispose();
    _stylesController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate() || _isSaving) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    final styleTokens = _stylesController.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    Map<String, dynamic>? updatedPrefs;
    if (styleTokens.isNotEmpty) {
      updatedPrefs = {
        ...?widget.user.stylePreferences,
        'styles': styleTokens,
      };
    } else if (widget.user.stylePreferences != null) {
      updatedPrefs = Map<String, dynamic>.from(widget.user.stylePreferences!)
        ..remove('styles')
        ..remove('preferred_style');
      if (updatedPrefs.isEmpty) updatedPrefs = null;
    }

    final req = UserProfileUpdateRequest(
      email: _emailController.text.trim().toLowerCase(),
      fullName: _fullNameController.text.trim(),
      includeFullName: true,
      climateZone: _climateZoneController.text.trim(),
      includeClimateZone: true,
      stylePreferences: updatedPrefs,
      includeStylePreferences:
          updatedPrefs != null || widget.user.stylePreferences != null,
    );

    try {
      final updated = await AuthSessionService.updateProfile(
        apiClient: widget.apiClient,
        update: req,
      );
      if (!mounted) return;
      Navigator.pop(context);
      widget.onUpdated(updated);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        Navigator.pop(context);
        await widget.onSessionExpired();
        return;
      }
      setState(() {
        _isSaving = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Edit Profile',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: AppColors.deepForest,
                ),
              ),
              const SizedBox(height: 14),
              if (_errorMessage != null) ...[
                AppStatusBanner(
                  kind: FeedbackKind.error,
                  message: _errorMessage!,
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                controller: _fullNameController,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Full Name',
                  prefixIcon: Icon(Icons.person_outline),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _emailController,
                enabled: !_isSaving,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email Address',
                  prefixIcon: Icon(Icons.email_outlined),
                ),
                validator: (value) {
                  final trimmed = value?.trim() ?? '';
                  if (trimmed.isEmpty ||
                      !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(trimmed)) {
                    return 'Enter a valid email address.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _climateZoneController,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Climate Zone',
                  hintText: 'e.g. Tropical, Temperate, Cold',
                  prefixIcon: Icon(Icons.thermostat_outlined),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _stylesController,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Style Preferences (comma-separated)',
                  hintText: 'e.g. Minimal, Casual, Classic',
                  prefixIcon: Icon(Icons.style_outlined),
                ),
              ),
              const SizedBox(height: 18),
              ElevatedButton(
                onPressed: _isSaving ? null : _submit,
                child: Text(_isSaving ? 'Saving...' : 'Save Profile'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChangePasswordSheet extends StatefulWidget {
  final ApiClient apiClient;
  final ValueChanged<String> onPasswordChanged;
  final Future<void> Function() onSessionExpired;

  const _ChangePasswordSheet({
    required this.apiClient,
    required this.onPasswordChanged,
    required this.onSessionExpired,
  });

  @override
  State<_ChangePasswordSheet> createState() => _ChangePasswordSheetState();
}

class _ChangePasswordSheetState extends State<_ChangePasswordSheet> {
  final _formKey = GlobalKey<FormState>();
  final _currentController = TextEditingController();
  final _newController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _obscureCurrent = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate() || _isSaving) return;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final res = await AuthSessionService.changePassword(
        apiClient: widget.apiClient,
        currentPassword: _currentController.text,
        newPassword: _newController.text,
      );
      if (!mounted) return;
      Navigator.pop(context);
      widget.onPasswordChanged(res.message);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        Navigator.pop(context);
        await widget.onSessionExpired();
        return;
      }
      setState(() {
        _isSaving = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Change Password',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: AppColors.deepForest,
                ),
              ),
              const SizedBox(height: 14),
              if (_errorMessage != null) ...[
                AppStatusBanner(
                  kind: FeedbackKind.error,
                  message: _errorMessage!,
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                controller: _currentController,
                enabled: !_isSaving,
                obscureText: _obscureCurrent,
                decoration: InputDecoration(
                  labelText: 'Current Password',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureCurrent
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () =>
                        setState(() => _obscureCurrent = !_obscureCurrent),
                  ),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Enter your current password.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _newController,
                enabled: !_isSaving,
                obscureText: _obscureNew,
                decoration: InputDecoration(
                  labelText: 'New Password',
                  prefixIcon: const Icon(Icons.lock_reset_outlined),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureNew
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(() => _obscureNew = !_obscureNew),
                  ),
                ),
                validator: (value) {
                  if (value == null || value.length < 8) {
                    return 'Password must be at least 8 characters.';
                  }
                  if (value == _currentController.text) {
                    return 'New password must differ from current password.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _confirmController,
                enabled: !_isSaving,
                obscureText: _obscureConfirm,
                decoration: InputDecoration(
                  labelText: 'Confirm New Password',
                  prefixIcon: const Icon(Icons.check_circle_outline),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureConfirm
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () =>
                        setState(() => _obscureConfirm = !_obscureConfirm),
                  ),
                ),
                validator: (value) {
                  if (value != _newController.text) {
                    return 'Passwords do not match.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 18),
              ElevatedButton(
                onPressed: _isSaving ? null : _submit,
                child: Text(_isSaving ? 'Updating...' : 'Update Password'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DeleteAccountDialog extends StatefulWidget {
  final ApiClient apiClient;
  final Future<void> Function() onDeleted;
  final Future<void> Function() onSessionExpired;

  const _DeleteAccountDialog({
    required this.apiClient,
    required this.onDeleted,
    required this.onSessionExpired,
  });

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _passwordController = TextEditingController();
  bool _confirmed = false;
  bool _obscurePassword = true;
  bool _isDeleting = false;
  String? _errorMessage;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _passwordController.text;
    if (password.isEmpty || !_confirmed || _isDeleting) return;

    setState(() {
      _isDeleting = true;
      _errorMessage = null;
    });

    try {
      await AuthSessionService.deleteAccount(
        apiClient: widget.apiClient,
        password: password,
      );
      if (!mounted) return;
      Navigator.pop(context);
      await widget.onDeleted();
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        Navigator.pop(context);
        await widget.onSessionExpired();
        return;
      }
      setState(() {
        _isDeleting = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDeleting = false;
        _errorMessage = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text(
        'Delete Account?',
        style: TextStyle(color: AppColors.danger, fontWeight: FontWeight.bold),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'This will permanently delete your account, wardrobe items, outfits, wear logs, purchase checks, and cached data.',
              style: TextStyle(color: AppColors.ink, fontSize: 13),
            ),
            const SizedBox(height: 12),
            if (_errorMessage != null) ...[
              AppStatusBanner(
                kind: FeedbackKind.error,
                message: _errorMessage!,
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: _passwordController,
              enabled: !_isDeleting,
              obscureText: _obscurePassword,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Confirm Password',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Material(
              type: MaterialType.transparency,
              child: CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: AppColors.danger,
                value: _confirmed,
                onChanged: _isDeleting
                    ? null
                    : (val) => setState(() => _confirmed = val == true),
                title: const Text(
                  'I understand this action cannot be undone.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.ink),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: _isDeleting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: (_isDeleting ||
                  !_confirmed ||
                  _passwordController.text.isEmpty)
              ? null
              : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.danger,
            foregroundColor: Colors.white,
          ),
          child: Text(_isDeleting ? 'Deleting...' : 'Confirm Delete'),
        ),
      ],
    );
  }
}
