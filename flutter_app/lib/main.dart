import 'dart:convert';

import 'package:flutter/material.dart';

import 'auth_page.dart';
import 'daily_wear_page.dart';
import 'models/clothing_item.dart';
import 'models/style_preference.dart';
import 'models/user_profile.dart';
import 'pages/discover_page.dart';
import 'pages/home_page.dart';
import 'pages/profile_page.dart';
import 'pages/purchase_check_page.dart';
import 'pages/wardrobe_page.dart';
import 'services/api_client.dart';
import 'services/auth_session_service.dart';
import 'services/local_wardrobe_storage.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/ui_feedback.dart';

export 'core/wardrobe_constants.dart';
export 'pages/discover_page.dart';
export 'pages/home_page.dart';
export 'pages/profile_page.dart';
export 'pages/purchase_check_page.dart';
export 'pages/wardrobe_page.dart';

const Color forest = AppColors.forest;
const Color cream = AppColors.cream;
const Color beige = AppColors.beige;
const Color lightGreen = AppColors.lightGreen;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ReWearApp());
}

class ReWearApp extends StatelessWidget {
  const ReWearApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'ReWear AI',
      theme: AppTheme.lightTheme,
      home: const MainScreen(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final ApiClient _apiClient = ApiClient();

  int selectedIndex = 0;
  int _syncVersion = 0;
  bool isLoading = true;

  UserProfile? currentUser;
  StyleGenderPreference? genderPreference;
  List<Map<String, dynamic>> clothes = [];
  List<String> todayWearIds = [];
  int reusedItems = 0;

  @override
  void initState() {
    super.initState();
    loadWardrobe();
  }

  @override
  void dispose() {
    _apiClient.dispose();
    super.dispose();
  }

  Future<void> loadWardrobe() async {
    try {
      currentUser = await AuthSessionService.restoreSession(_apiClient);
      final localClothes = await LocalWardrobeStorage.loadWardrobe();
      clothes = localClothes;

      if (currentUser != null) {
        try {
          final remoteItems = await _apiClient.getWardrobe();
          final localImageById = <String, String>{
            for (final item in localClothes)
              if ((item['id']?.toString() ?? '').isNotEmpty &&
                  (item['imageBase64']?.toString() ?? '').isNotEmpty)
                item['id'].toString(): item['imageBase64'].toString(),
          };
          clothes = remoteItems.map((item) {
            final cachedBase64 = localImageById[item.id] ?? '';
            return item.copyWith(imageBase64: cachedBase64).toLocalMap();
          }).toList();
          await LocalWardrobeStorage.saveWardrobe(clothes);
        } catch (e) {
          debugPrint('Falling back to cached wardrobe: $e');
        }
      }

      reusedItems = await LocalWardrobeStorage.loadReusedItemsCount();
      todayWearIds = await LocalWardrobeStorage.loadWornIdsForDate();
      genderPreference = await LocalWardrobeStorage.loadGenderPreference();
      if (genderPreference == null &&
          currentUser?.stylePreferences?['gender'] != null) {
        final remotePref = StyleGenderPreference.fromStorage(
          currentUser!.stylePreferences!['gender'].toString(),
        );
        if (remotePref != null) {
          genderPreference = remotePref;
          await LocalWardrobeStorage.saveGenderPreference(remotePref);
        }
      }
      _syncVersion++;
    } catch (e) {
      debugPrint('Error loading wardrobe: $e');
    }

    if (mounted) {
      setState(() => isLoading = false);
    }
  }

  Future<void> openAuthPage({bool initialIsSignUp = false}) async {
    final user = await Navigator.push<UserProfile>(
      context,
      AppPageRoute<UserProfile>(
        builder: (_) => AuthPage(
          apiClient: _apiClient,
          initialIsSignUp: initialIsSignUp,
        ),
      ),
    );

    if (user != null && mounted) {
      setState(() {
        currentUser = user;
      });
      await loadWardrobe();
      if (!mounted) return;
      AppFeedback.showSuccess(context, 'Signed in as ${user.displayName}');
    }
  }

  Future<void> openProfilePage() async {
    await Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => StatefulBuilder(
          builder: (context, setRouteState) {
            return ProfilePage(
              totalClothes: clothes.length,
              reusedItems: reusedItems,
              currentUser: currentUser,
              apiClient: _apiClient,
              useMockApi: _apiClient.useMock,
              onToggleMockApi: (val) {
                toggleMockMode(val);
                setRouteState(() {});
              },
              onSignIn: () async {
                Navigator.pop(context);
                await openAuthPage();
              },
              onCreateAccount: () async {
                Navigator.pop(context);
                await openAuthPage(initialIsSignUp: true);
              },
              onLogout: () async {
                await logout();
                if (context.mounted) {
                  setRouteState(() {});
                }
              },
              genderPreference: genderPreference,
              onChangeGenderPreference: (pref) async {
                await updateGenderPreference(pref);
                if (context.mounted) {
                  setRouteState(() {});
                }
              },
            );
          },
        ),
      ),
    );
  }

  Future<void> logout() async {
    await AuthSessionService.logout(_apiClient);
    if (!mounted) return;
    setState(() {
      currentUser = null;
    });
    AppFeedback.showInfo(context, 'Signed out. Switched to offline mode.');
  }

  Future<void> saveWardrobe() async {
    await LocalWardrobeStorage.saveWardrobe(
      clothes,
      reusedItems: reusedItems,
    );
  }

  Future<void> addClothing(Map<String, dynamic> item) async {
    var newItem = Map<String, dynamic>.from(item);
    final imageBase64 = newItem['imageBase64']?.toString() ?? '';

    if (currentUser != null) {
      try {
        var created = await _apiClient.addClothing(
          ClothingItem.fromJson(newItem),
        );
        if (imageBase64.isNotEmpty) {
          final bytes = base64Decode(imageBase64);
          created = await _apiClient.uploadClothingImage(created.id, bytes);
        }
        newItem = created.copyWith(imageBase64: imageBase64).toLocalMap();
      } catch (e) {
        debugPrint('Backend addClothing failed, saving locally: $e');
        if (mounted) {
          AppFeedback.showWarning(
            context,
            'Saved locally (server unavailable).',
          );
        }
      }
    }

    newItem['id'] = (newItem['id']?.toString().isNotEmpty ?? false)
        ? newItem['id']
        : 'wardrobe_${DateTime.now().microsecondsSinceEpoch}_${clothes.length}';
    setState(() {
      clothes.add(newItem);
      _syncVersion++;
    });
    await saveWardrobe();
    if (mounted) {
      AppFeedback.showSuccess(
        context,
        'Added "${newItem['name'] ?? 'Item'}" to your wardrobe.',
      );
    }
  }

  Future<void> deleteClothing(int index) async {
    if (index < 0 || index >= clothes.length) return;
    final removedName = clothes[index]['name']?.toString() ?? 'Item';
    final id = clothes[index]['id']?.toString() ?? '';

    setState(() {
      clothes.removeAt(index);
      _syncVersion++;
    });
    await saveWardrobe();

    if (currentUser != null &&
        id.isNotEmpty &&
        !id.startsWith('wardrobe_')) {
      try {
        await _apiClient.deleteClothing(id);
      } catch (e) {
        debugPrint('Backend deleteClothing failed: $e');
      }
    }

    if (mounted) {
      AppFeedback.showSuccess(
        context,
        'Removed "$removedName" from your wardrobe.',
      );
    }
  }

  Future<void> updateClothing(
    int index,
    Map<String, dynamic> updatedItem,
  ) async {
    if (index < 0 || index >= clothes.length) return;

    final previous = Map<String, dynamic>.from(clothes[index]);
    var merged = <String, dynamic>{
      ...previous,
      ...updatedItem,
    };

    final id = merged['id']?.toString() ?? '';
    final newImage = merged['imageBase64']?.toString() ?? '';
    final oldImage = previous['imageBase64']?.toString() ?? '';

    if (currentUser != null &&
        id.isNotEmpty &&
        !id.startsWith('wardrobe_')) {
      try {
        final model = ClothingItem.fromJson(merged);
        var updatedRemote = await _apiClient.updateClothing(
          id,
          model.toCreateJson(),
        );
        if (newImage.isNotEmpty && newImage != oldImage) {
          updatedRemote = await _apiClient.uploadClothingImage(
            id,
            base64Decode(newImage),
          );
        }
        merged = updatedRemote.copyWith(imageBase64: newImage).toLocalMap();
      } catch (e) {
        debugPrint('Backend updateClothing failed, saved locally: $e');
      }
    }

    setState(() {
      clothes[index] = merged;
      _syncVersion++;
    });

    await saveWardrobe();
  }

  Future<void> logWear(int index) async {
    if (index < 0 || index >= clothes.length) return;

    final id = clothes[index]['id']?.toString();
    if (id == null || id.isEmpty) return;

    final result = await LocalWardrobeStorage.logItemsWornToday([id]);
    if (!mounted) return;

    if (result.newlyLoggedCount == 0) {
      AppFeedback.showWarning(context, 'This item is already logged today!');
      return;
    }

    final loggedName = clothes[index]['name']?.toString() ?? 'Item';

    setState(() {
      clothes = result.wardrobe;
      todayWearIds = result.wornTodayIds;
      reusedItems = result.reusedItemsCount;
      _syncVersion++;
    });

    AppFeedback.showSuccess(context, '$loggedName marked as worn today.');

    if (currentUser != null && !id.startsWith('wardrobe_')) {
      try {
        await _apiClient.createWearLog(clothingItemId: id);
      } catch (e) {
        debugPrint('Backend wear log failed, kept local log: $e');
      }
    }
  }

  void changePage(int index) {
    setState(() => selectedIndex = index);
  }

  void toggleMockMode(bool value) {
    setState(() {
      _apiClient.setUseMock(value);
    });
  }

  Future<void> updateGenderPreference(StyleGenderPreference preference) async {
    await LocalWardrobeStorage.saveGenderPreference(preference);
    if (!mounted) return;
    setState(() {
      genderPreference = preference;
    });
  }

  Future<void> refreshReusedCount() async {
    final localClothes = await LocalWardrobeStorage.loadWardrobe();
    final count = await LocalWardrobeStorage.loadReusedItemsCount();
    final wornIds = await LocalWardrobeStorage.loadWornIdsForDate();
    if (!mounted) return;
    setState(() {
      clothes = localClothes;
      reusedItems = count;
      todayWearIds = wornIds;
    });
  }

  Future<void> markOutfitReused(
    List<String> itemIds, {
    String? occasion,
    String? weatherCondition,
  }) async {
    final result = await LocalWardrobeStorage.logItemsWornToday(itemIds);
    if (result.newlyLoggedCount == 0) return;

    if (mounted) {
      setState(() {
        clothes = result.wardrobe;
        todayWearIds = result.wornTodayIds;
        reusedItems = result.reusedItemsCount;
        _syncVersion++;
      });
    }

    if (currentUser != null) {
      for (final id in result.newlyLoggedIds) {
        if (id.startsWith('wardrobe_')) continue;
        try {
          await _apiClient.createWearLog(
            clothingItemId: id,
            occasion: occasion,
            weatherCondition: weatherCondition == 'Any weather'
                ? null
                : weatherCondition,
          );
        } catch (e) {
          debugPrint('Backend outfit wear log failed for $id: $e');
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(
        clothes: clothes,
        reusedItems: reusedItems,
        todayWearIds: todayWearIds,
        currentUser: currentUser,
        apiClient: _apiClient,
        onOpenAuth: () => openAuthPage(),
        onOpenProfile: openProfilePage,
        onManageWardrobe: () => changePage(1),
        onDiscover: () => changePage(2),
        onOpenDailyWear: () => changePage(3),
        onOpenPurchaseCheck: () => changePage(4),
        onRefreshWardrobe: loadWardrobe,
      ),
      WardrobePage(
        clothes: clothes,
        onAdd: addClothing,
        onDelete: deleteClothing,
        onUpdate: updateClothing,
        onLogWear: logWear,
      ),
      DiscoverPage(
        clothes: clothes,
        onReused: markOutfitReused,
        apiClient: _apiClient,
        isAuthenticated: currentUser != null,
        genderPreference: genderPreference,
        onGenderSelected: updateGenderPreference,
        userName: currentUser?.displayName,
        onLookbookWearLogged: refreshReusedCount,
      ),
      DailyWearPage(
        apiClient: _apiClient,
        isAuthenticated: currentUser != null,
        syncVersion: _syncVersion,
        onWearLogged: refreshReusedCount,
      ),
      PurchaseCheckPage(
        apiClient: _apiClient,
        isAuthenticated: currentUser != null,
      ),
    ];

    return Scaffold(
      backgroundColor: AppColors.warmIvory,
      body: SafeArea(
        child: isLoading
            ? const AppLoadingState(
                message: 'Preparing your digital wardrobe...',
              )
            : IndexedStack(index: selectedIndex, children: pages),
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.white,
          border: Border(
            top: BorderSide(color: AppColors.border, width: 1),
          ),
          boxShadow: [
            BoxShadow(
              color: AppColors.shadowSoft,
              blurRadius: 16,
              offset: Offset(0, -4),
            ),
          ],
        ),
        child: Align(
          heightFactor: 1.0,
          alignment: Alignment.center,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 940),
            child: NavigationBar(
              selectedIndex: selectedIndex,
              onDestinationSelected: changePage,
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home_rounded),
                  label: 'Home',
                ),
                NavigationDestination(
                  icon: Icon(Icons.checkroom_outlined),
                  selectedIcon: Icon(Icons.checkroom_rounded),
                  label: 'Wardrobe',
                ),
                NavigationDestination(
                  icon: Icon(Icons.auto_awesome_outlined),
                  selectedIcon: Icon(Icons.auto_awesome_rounded),
                  label: 'Discover',
                ),
                NavigationDestination(
                  icon: Icon(Icons.calendar_today_outlined),
                  selectedIcon: Icon(Icons.calendar_month_rounded),
                  label: 'Daily Wear',
                ),
                NavigationDestination(
                  icon: Icon(Icons.shopping_bag_outlined),
                  selectedIcon: Icon(Icons.shopping_bag_rounded),
                  label: 'Purchase Check',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
