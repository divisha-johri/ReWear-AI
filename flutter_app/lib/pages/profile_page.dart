import 'package:flutter/material.dart';

import '../daily_wear_page.dart';
import '../models/style_preference.dart';
import '../models/user_profile.dart';
import '../services/api_client.dart';
import '../services/auth_session_service.dart';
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
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final bool useMockApi;
  final ValueChanged<bool>? onToggleMockApi;
  final VoidCallback? onSignIn;
  final VoidCallback? onCreateAccount;
  final Future<void> Function()? onLogout;
  final StyleGenderPreference? genderPreference;
  final Future<void> Function(StyleGenderPreference preference)?
      onChangeGenderPreference;
  final ValueChanged<UserProfile>? onProfileUpdated;

  const ProfilePage({
    super.key,
    required this.totalClothes,
    required this.reusedItems,
    this.currentUser,
    this.apiClient,
    this.useMockApi = false,
    this.onToggleMockApi,
    this.onSignIn,
    this.onCreateAccount,
    this.onLogout,
    this.genderPreference,
    this.onChangeGenderPreference,
    this.onProfileUpdated,
  });

  Future<void> _confirmSignOut(BuildContext context) async {
    if (onLogout == null) return;
    final confirmed = await AppConfirmDialog.show(
      context,
      title: 'Sign out of ReWear AI?',
      message:
          'You will switch to local offline mode. Your locally cached wardrobe will stay on this device.',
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
          currentUser: currentUser,
          apiClient: apiClient,
          useMockApi: useMockApi,
          onToggleMockApi: onToggleMockApi,
          onSignIn: onSignIn,
          onCreateAccount: onCreateAccount,
          onLogout: onLogout != null ? () => _confirmSignOut(context) : null,
          genderPreference: genderPreference,
          onEditStylePreference: onChangeGenderPreference != null
              ? () => _editStylePreference(context)
              : null,
          onProfileUpdated: onProfileUpdated,
        ),
      ),
    );
  }
}

class ProfileContent extends StatelessWidget {
  final int totalClothes;
  final int reusedItems;
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final bool useMockApi;
  final ValueChanged<bool>? onToggleMockApi;
  final VoidCallback? onSignIn;
  final VoidCallback? onCreateAccount;
  final Future<void> Function()? onLogout;
  final StyleGenderPreference? genderPreference;
  final Future<void> Function()? onEditStylePreference;
  final ValueChanged<UserProfile>? onProfileUpdated;

  const ProfileContent({
    super.key,
    required this.totalClothes,
    required this.reusedItems,
    this.currentUser,
    this.apiClient,
    this.useMockApi = false,
    this.onToggleMockApi,
    this.onSignIn,
    this.onCreateAccount,
    this.onLogout,
    this.genderPreference,
    this.onEditStylePreference,
    this.onProfileUpdated,
  });

  Future<void> _showEditProfileDialog(BuildContext context) async {
    final user = currentUser;
    final client = apiClient;
    if (user == null || client == null) return;

    final nameController = TextEditingController(text: user.fullName ?? '');
    final climateController = TextEditingController(
      text: user.climateZone ?? '',
    );
    var saving = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              title: const Text('Edit Profile'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameController,
                    decoration: const InputDecoration(labelText: 'Full Name'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: climateController,
                    decoration: const InputDecoration(
                      labelText: 'Climate Zone (e.g. Tropical, Temperate)',
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      dialogError!,
                      style: const TextStyle(color: AppColors.danger, fontSize: 12.5),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          setDialogState(() {
                            saving = true;
                            dialogError = null;
                          });
                          try {
                            final updated = await client.updateProfile(
                              fullName: nameController.text.trim(),
                              climateZone: climateController.text.trim(),
                            );
                            final token = client.authToken;
                            if (token != null) {
                              await AuthSessionService.saveSession(
                                token: token,
                                user: updated,
                              );
                            }
                            onProfileUpdated?.call(updated);
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext);
                            }
                            if (context.mounted) {
                              AppFeedback.showSuccess(
                                context,
                                'Profile details saved.',
                              );
                            }
                          } on ApiException catch (e) {
                            setDialogState(() {
                              saving = false;
                              dialogError = e.message;
                            });
                          } catch (e) {
                            setDialogState(() {
                              saving = false;
                              dialogError = e.toString();
                            });
                          }
                        },
                  child: Text(saving ? 'Saving...' : 'Save'),
                ),
              ],
            );
          },
        );
      },
    );

    nameController.dispose();
    climateController.dispose();
  }

  Future<void> _showChangePasswordDialog(BuildContext context) async {
    final client = apiClient;
    if (currentUser == null || client == null) return;

    final currentController = TextEditingController();
    final newController = TextEditingController();
    final confirmController = TextEditingController();
    var saving = false;
    String? dialogError;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              title: const Text('Change Password'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: currentController,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Current Password',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: newController,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'New Password',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: confirmController,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Confirm New Password',
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      dialogError!,
                      style: const TextStyle(color: AppColors.danger, fontSize: 12.5),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          final next = newController.text;
                          if (next.length < 8) {
                            setDialogState(() {
                              dialogError =
                                  'New password must be at least 8 characters.';
                            });
                            return;
                          }
                          if (next != confirmController.text) {
                            setDialogState(() {
                              dialogError = 'New passwords do not match.';
                            });
                            return;
                          }
                          setDialogState(() {
                            saving = true;
                            dialogError = null;
                          });
                          try {
                            final msg = await client.changePassword(
                              currentPassword: currentController.text,
                              newPassword: next,
                            );
                            if (dialogContext.mounted) {
                              Navigator.pop(dialogContext);
                            }
                            if (context.mounted) {
                              AppFeedback.showSuccess(context, msg);
                            }
                          } on ApiException catch (e) {
                            setDialogState(() {
                              saving = false;
                              dialogError = e.message;
                            });
                          } catch (e) {
                            setDialogState(() {
                              saving = false;
                              dialogError = e.toString();
                            });
                          }
                        },
                  child: Text(saving ? 'Updating...' : 'Update'),
                ),
              ],
            );
          },
        );
      },
    );

    currentController.dispose();
    newController.dispose();
    confirmController.dispose();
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
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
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
                              if (apiClient != null) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: LuxurySecondaryButton(
                                        icon: Icons.edit_outlined,
                                        label: 'Edit Profile',
                                        onPressed: () =>
                                            _showEditProfileDialog(context),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: LuxurySecondaryButton(
                                        icon: Icons.lock_outline_rounded,
                                        label: 'Password',
                                        onPressed: () =>
                                            _showChangePasswordDialog(context),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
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
