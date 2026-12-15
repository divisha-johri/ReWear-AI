import 'dart:convert';

import 'package:flutter/material.dart';

import 'auth_page.dart';
import 'core/wardrobe_constants.dart';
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
import 'widgets/garment_image.dart';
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
  final ApiClient _apiClient = ApiClient(
    recommendationsEndpoint: '/recommendations/outfits',
    usagePredictionEndpoint: '/usage-predictions',
    purchaseCheckEndpoint: '/purchase-checks',
  );

  int selectedIndex = 0;
  int _syncVersion = 0;
  bool isLoading = true;
  bool _handlingUnauthorized = false;

  UserProfile? currentUser;
  StyleGenderPreference? genderPreference;
  List<Map<String, dynamic>> clothes = [];
  List<String> todayWearIds = [];
  int reusedItems = 0;

  @override
  void initState() {
    super.initState();
    _apiClient.onUnauthorized = _handleUnauthorizedSession;
    loadWardrobe();
  }

  @override
  void dispose() {
    _apiClient.onUnauthorized = null;
    _apiClient.dispose();
    super.dispose();
  }

  Future<void> _handleUnauthorizedSession() async {
    if (_handlingUnauthorized || currentUser == null) return;
    _handlingUnauthorized = true;
    try {
      await AuthSessionService.clearSession();
      _apiClient.setAuthToken(null);
      await LocalWardrobeStorage.clearAllUserState();
      GarmentImage.clearCache();
      if (!mounted) return;
      setState(() {
        currentUser = null;
        clothes = [];
        todayWearIds = [];
        reusedItems = 0;
        genderPreference = null;
        _syncVersion++;
      });
      AppFeedback.showWarning(
        context,
        'Your session expired. Please sign in again.',
      );
    } finally {
      _handlingUnauthorized = false;
    }
  }

  Future<void> loadWardrobe() async {
    try {
      final previousUserId = currentUser?.id;
      currentUser = await AuthSessionService.restoreSession(_apiClient);
      if (currentUser != null &&
          previousUserId != null &&
          previousUserId != currentUser!.id) {
        await LocalWardrobeStorage.clearAllUserState();
        GarmentImage.clearCache();
      }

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

          try {
            final wearLogs = await _apiClient.getWearLogs(limit: 200);
            reusedItems = await LocalWardrobeStorage.syncDailyLogsFromWearLogs(
              wearLogs,
              wardrobeItems: clothes,
            );
          } catch (e) {
            debugPrint('Wear logs sync skipped: $e');
          }
        } catch (e) {
          debugPrint('Falling back to cached wardrobe: $e');
        }
      }

      reusedItems = await LocalWardrobeStorage.loadReusedItemsCount();
      todayWearIds = await LocalWardrobeStorage.loadWornIdsForDate();

      final serverGenderPref = StyleGenderPreference.fromStorage(
        currentUser?.genderPreference,
      );
      if (serverGenderPref != null) {
        genderPreference = serverGenderPref;
        await LocalWardrobeStorage.saveGenderPreference(serverGenderPref);
      } else {
        genderPreference = await LocalWardrobeStorage.loadGenderPreference();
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
    final previousUserId = currentUser?.id;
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
      if (previousUserId != user.id) {
        await LocalWardrobeStorage.clearAllUserState();
        GarmentImage.clearCache();
      }
      setState(() {
        currentUser = user;
        clothes = [];
        todayWearIds = [];
        reusedItems = 0;
        genderPreference = StyleGenderPreference.fromStorage(
          user.genderPreference,
        );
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
              onProfileUpdated: (updated) {
                setState(() {
                  currentUser = updated;
                  final serverGender = StyleGenderPreference.fromStorage(
                    updated.genderPreference,
                  );
                  if (serverGender != null) {
                    genderPreference = serverGender;
                  }
                });
                setRouteState(() {});
              },
            );
          },
        ),
      ),
    );
  }

  Future<void> logout() async {
    await AuthSessionService.logout(_apiClient);
    await LocalWardrobeStorage.clearAllUserState();
    GarmentImage.clearCache();
    if (!mounted) return;
    setState(() {
      currentUser = null;
      clothes = [];
      todayWearIds = [];
      reusedItems = 0;
      genderPreference = null;
      _syncVersion++;
    });
    AppFeedback.showInfo(
      context,
      'Signed out and cleared cached session data.',
    );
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
    final existingHexes =
        (newItem['dominant_hex_codes'] ?? newItem['dominantHexCodes']) as List?;

    if (currentUser != null) {
      try {
        var created = await _apiClient.addClothing(
          ClothingItem.fromJson(newItem),
        );
        if (imageBase64.isNotEmpty) {
          final bytes = base64Decode(imageBase64);
          try {
            created = await _apiClient.uploadClothingImage(created.id, bytes);
          } catch (uploadError) {
            // Roll back empty DB record so image failure does not leave an orphan item.
            try {
              await _apiClient.deleteClothing(created.id);
            } catch (_) {}
            rethrow;
          }
          if (existingHexes == null || existingHexes.isEmpty) {
            try {
              final analyzed = await _apiClient.analyzeClothingItem(
                created.id,
                applySuggestions: true,
                includeEmbedding: true,
              );
              final updatedRaw = analyzed['item'];
              if (updatedRaw is Map) {
                created = ClothingItem.fromJson(
                  Map<String, dynamic>.from(updatedRaw),
                );
              }
            } catch (analyzeError) {
              debugPrint('Auto vision analyze after upload failed: $analyzeError');
            }
          }
        }
        newItem = created.copyWith(imageBase64: imageBase64).toLocalMap();
      } on ApiException catch (e) {
        if (mounted) {
          AppFeedback.showError(context, 'Could not save garment: ${e.message}');
        }
        rethrow;
      } catch (e) {
        if (mounted) {
          AppFeedback.showError(context, 'Could not reach server: $e');
        }
        rethrow;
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
    final removed = Map<String, dynamic>.from(clothes[index]);
    final removedName = removed['name']?.toString() ?? 'Item';
    final id = removed['id']?.toString() ?? '';

    if (currentUser != null &&
        id.isNotEmpty &&
        !id.startsWith('wardrobe_')) {
      try {
        await _apiClient.deleteClothing(id);
      } on ApiException catch (e) {
        if (mounted) {
          AppFeedback.showError(context, 'Could not delete item: ${e.message}');
        }
        return;
      } catch (e) {
        if (mounted) {
          AppFeedback.showError(context, 'Could not delete item: $e');
        }
        return;
      }
    }

    setState(() {
      clothes.removeAt(index);
      _syncVersion++;
    });
    await saveWardrobe();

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
      final model = ClothingItem.fromJson(merged);
      var updatedRemote = await _apiClient.updateClothing(
        id,
        model.toUpdateJson(),
      );
      if (newImage.isNotEmpty && newImage != oldImage) {
        updatedRemote = await _apiClient.uploadClothingImage(
          id,
          base64Decode(newImage),
        );
      }
      merged = updatedRemote.copyWith(imageBase64: newImage).toLocalMap();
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

    if (currentUser != null && !id.startsWith('wardrobe_')) {
      try {
        await _apiClient.createWearLog(clothingItemId: id);
      } catch (e) {
        if (mounted) {
          AppFeedback.showWarning(
            context,
            'Wear logged locally, server sync failed: $e',
          );
        }
        return;
      }
    }

    if (mounted) {
      AppFeedback.showSuccess(context, '$loggedName marked as worn today.');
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
    if (currentUser != null) {
      try {
        final updatedUser = await _apiClient.updateProfile(
          genderPreference: preference.apiValue,
        );
        currentUser = updatedUser;
        final token = _apiClient.authToken;
        if (token != null) {
          await AuthSessionService.saveSession(token: token, user: updatedUser);
        }
      } catch (e) {
        debugPrint('Could not sync gender preference to backend: $e');
      }
    }
    if (!mounted) return;
    setState(() {
      genderPreference = preference;
      _syncVersion++;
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
      final normalizedWeather = normalizeWeatherConditionForBackend(
        weatherCondition,
      );
      for (final id in result.newlyLoggedIds) {
        if (id.startsWith('wardrobe_')) continue;
        try {
          await _apiClient.createWearLog(
            clothingItemId: id,
            occasion: occasion?.toLowerCase(),
            weatherCondition:
                normalizedWeather.isEmpty ? null : normalizedWeather,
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
        apiClient: _apiClient,
        isAuthenticated: currentUser != null,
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
