import 'package:flutter/material.dart';

import '../daily_wear_page.dart';
import '../models/user_profile.dart';
import '../services/api_client.dart';
import '../sustainability_dashboard_page.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../virtual_try_on_page.dart';
import '../widgets/rewear_components.dart';
import '../widgets/ui_feedback.dart';
import 'purchase_check_page.dart';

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

  const ProfilePage({
    super.key,
    required this.totalClothes,
    required this.reusedItems,
    required this.averageCostPerWear,
    this.currentUser,
    this.apiClient,
    this.useMockApi = false,
    this.onToggleMockApi,
    this.onSignIn,
    this.onCreateAccount,
    this.onLogout,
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

  @override
  Widget build(BuildContext context) {
    final user = currentUser;

    return ResponsiveBody(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          children: [
            // EDITORIAL MEMBER CARD
            EditorialHeroBanner(
              backgroundColor: AppColors.forestDeep,
              padding: const EdgeInsets.all(22),
              child: Column(
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      color: AppColors.warmBeige,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: AppColors.sage.withValues(alpha: 0.45),
                        width: 2,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        (user?.displayName.isNotEmpty ?? false)
                            ? user!.displayName[0].toUpperCase()
                            : 'R',
                        style: const TextStyle(
                          color: AppColors.forestDeep,
                          fontSize: 30,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    user?.displayName ?? 'Fashion Lover',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: AppColors.cream,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    user?.email ?? 'ReWear AI Member • Offline Mode',
                    style: TextStyle(
                      color: AppColors.cream.withValues(alpha: 0.76),
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.white.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: AppColors.sage.withValues(alpha: 0.25),
                      ),
                    ),
                    child: user == null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Sign in to sync your wardrobe and wear logs with the ReWear backend.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: AppColors.cream.withValues(alpha: 0.9),
                                  fontSize: 12.5,
                                  height: 1.35,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: ElevatedButton(
                                      onPressed: onSignIn,
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.warmBeige,
                                        foregroundColor: AppColors.forestDeep,
                                      ),
                                      child: const Text('Sign In'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: onCreateAccount,
                                      style: OutlinedButton.styleFrom(
                                        backgroundColor: Colors.transparent,
                                        foregroundColor: AppColors.cream,
                                        side: BorderSide(
                                          color: AppColors.sage
                                              .withValues(alpha: 0.6),
                                        ),
                                      ),
                                      child: const Text('Sign Up'),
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
                                color: AppColors.sage,
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Text(
                                  'Account connected to ReWear Cloud',
                                  style: TextStyle(
                                    color: AppColors.cream,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () => _confirmSignOut(context),
                                child: const Text(
                                  'Sign Out',
                                  style: TextStyle(
                                    color: AppColors.warmBeige,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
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
              subtitle: 'Live stats from your closet activity',
            ),
            const SizedBox(height: 12),
            _profileTile(
              Icons.checkroom_outlined,
              'Total Clothing Items',
              totalClothes.toString(),
            ),
            _profileTile(
              Icons.recycling_outlined,
              'Items Reused / Wear Logs',
              reusedItems.toString(),
            ),
            _profileTile(
              Icons.currency_rupee,
              'Average Cost Per Wear',
              '₹${averageCostPerWear.toStringAsFixed(2)}',
            ),
            _profileTile(
              Icons.eco_outlined,
              'Sustainable Fashion',
              'Style responsibly',
            ),
            const SizedBox(height: 20),

            const AppSectionHeader(
              kicker: 'Mindful Tools',
              title: 'Should I Buy This?',
              subtitle:
                  'Check whether a new purchase fits or duplicates your existing wardrobe',
            ),
            const SizedBox(height: 12),
            EditorialCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ElevatedButton.icon(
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
                    icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                    label: const Text('Check Before You Buy'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.push(
                        context,
                        AppPageRoute<void>(
                          builder: (context) => SustainabilityDashboardPage(
                            apiClient: apiClient,
                            isAuthenticated: user != null,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.analytics_outlined, size: 18),
                    label: const Text('View Sustainability Dashboard'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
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
                          icon: const Icon(
                            Icons.calendar_today_outlined,
                            size: 17,
                          ),
                          label: const Text('Daily Wear'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              AppPageRoute<void>(
                                builder: (_) => const VirtualTryOnPage(),
                              ),
                            );
                          },
                          icon: const Icon(
                            Icons.accessibility_new_rounded,
                            size: 18,
                          ),
                          label: const Text('Try-On'),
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
                  title: const Text(
                    'Mock API Mode',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.forestDeep,
                    ),
                  ),
                  subtitle: Text(
                    useMockApi
                        ? 'Using simulated API responses'
                        : 'Live FastAPI (${apiClient?.baseUrl ?? ''})',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.mutedText,
                    ),
                  ),
                  value: useMockApi,
                  activeThumbColor: AppColors.forest,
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
            const Text(
              'REWEAR AI',
              style: TextStyle(
                fontSize: 15,
                color: AppColors.forestDeep,
                fontWeight: FontWeight.w800,
                letterSpacing: 2.0,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Wear more. Waste less. Stay stylish.',
              style: TextStyle(color: AppColors.mutedText, fontSize: 12.5),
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
              color: AppColors.sageSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: AppColors.forest, size: 19),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontWeight: FontWeight.w500,
                color: AppColors.charcoal,
              ),
            ),
          ),
          EditorialPillBadge(
            label: value,
            backgroundColor: AppColors.warmBeige.withValues(alpha: 0.7),
            foregroundColor: AppColors.forestDeep,
          ),
        ],
      ),
    );
  }
}
