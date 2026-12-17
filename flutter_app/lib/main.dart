import 'dart:convert';

// ignore: deprecated_member_use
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
import 'services/offline_sync_service.dart';
import 'services/private_image_cache.dart';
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

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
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
    WidgetsBinding.instance.addObserver(this);
    loadWardrobe();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _apiClient.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && currentUser != null) {
      _syncPendingOperationsAndRefresh();
    }
  }

  Future<void> _syncPendingOperationsAndRefresh() async {
    if (currentUser == null) return;
    final report = await OfflineSyncService.instance.syncAll(
      _apiClient,
      onUnauthorized: _handleSessionExpired,
    );
    if (report.syncedCount > 0 || report.resolvedIds.isNotEmpty) {
      await loadWardrobe();
    }
  }

  Future<void> loadWardrobe() async {
    try {
      currentUser = await AuthSessionService.restoreSession(_apiClient);
      var localClothes = await LocalWardrobeStorage.loadWardrobe();
      clothes = localClothes;

      if (currentUser != null) {
        final syncReport = await OfflineSyncService.instance.syncAll(
          _apiClient,
          onUnauthorized: _handleSessionExpired,
        );
        localClothes = await LocalWardrobeStorage.loadWardrobe();
        clothes = localClothes;

        if (!syncReport.pausedDueToAuth && currentUser != null) {
          try {
            final remoteItems = await _apiClient.getWardrobe();
            clothes = await OfflineSyncService.instance.mergeRemoteWardrobe(
              remoteItems,
              localClothes,
            );
            await LocalWardrobeStorage.saveWardrobe(clothes);
          } on ApiException catch (e) {
            if (e.isUnauthorized) {
              await _handleSessionExpired();
            } else {
              debugPrint('Falling back to cached wardrobe: $e');
            }
          } catch (e) {
            debugPrint('Falling back to cached wardrobe: $e');
          }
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
              onProfileUpdated: (updated) {
                _handleProfileUpdated(updated);
                if (context.mounted) {
                  setRouteState(() {});
                }
              },
              onAccountDeleted: () async {
                await _handleAccountDeleted();
                if (context.mounted) {
                  Navigator.pop(context);
                }
              },
              onSessionExpired: _handleSessionExpired,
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
      clothes = [];
      todayWearIds = [];
      reusedItems = 0;
    });
    AppFeedback.showInfo(context, 'Signed out and cleared local account data.');
  }

  void _handleProfileUpdated(UserProfile updated) {
    if (!mounted) return;
    setState(() {
      currentUser = updated;
    });
  }

  Future<void> _handleAccountDeleted() async {
    if (!mounted) return;
    setState(() {
      currentUser = null;
      clothes = [];
      todayWearIds = [];
      reusedItems = 0;
      selectedIndex = 0;
    });
    AppFeedback.showInfo(
      context,
      'Your account and local data have been deleted.',
    );
  }

  Future<void> _handleSessionExpired() async {
    final pendingCount = await OfflineSyncService.instance.pendingCount();
    if (pendingCount > 0) {
      _apiClient.setAuthToken(null);
      PrivateImageCache.instance.clear();
      await AuthSessionService.clearSession();
      if (!mounted) return;
      setState(() {
        currentUser = null;
      });
      AppFeedback.showWarning(
        context,
        'Session expired. $pendingCount offline change(s) preserved until you sign in again.',
      );
      return;
    }

    await AuthSessionService.logout(_apiClient);
    if (!mounted) return;
    setState(() {
      currentUser = null;
      clothes = [];
      todayWearIds = [];
      reusedItems = 0;
    });
    AppFeedback.showWarning(
      context,
      'Your session has expired. Please sign in again.',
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
    final localTempId = (newItem['id']?.toString().isNotEmpty ?? false)
        ? newItem['id'].toString()
        : 'wardrobe_${DateTime.now().microsecondsSinceEpoch}_${clothes.length}';
    newItem['id'] = localTempId;

    var queuedOffline = false;
    if (currentUser != null) {
      ClothingItem? created;
      try {
        created = await _apiClient.addClothing(
          ClothingItem.fromJson(newItem),
        );
        if (imageBase64.isNotEmpty) {
          final bytes = base64Decode(imageBase64);
          created = await _apiClient.uploadClothingImage(created.id, bytes);
        }
        newItem = created.copyWith(imageBase64: imageBase64).toLocalMap();
      } catch (e) {
        debugPrint('Backend addClothing failed, queueing for offline sync: $e');
        if (created != null) {
          newItem = created.copyWith(imageBase64: imageBase64).toLocalMap();
          if (imageBase64.isNotEmpty &&
              (OfflineSyncService.isTransientFailure(e) ||
                  (e is ApiException && e.isUnauthorized))) {
            await OfflineSyncService.instance.enqueueWardrobeUpdate(
              created.id,
              const <String, dynamic>{},
              imageBase64: imageBase64,
              alreadyUpdatedFieldsOnServer: true,
            );
            queuedOffline = true;
          }
        } else if (OfflineSyncService.isTransientFailure(e) ||
            (e is ApiException && e.isUnauthorized) ||
            e is! ApiException) {
          await OfflineSyncService.instance.enqueueWardrobeCreate(
            ClothingItem.fromJson(newItem),
          );
          queuedOffline = true;
        } else if (mounted) {
          AppFeedback.showError(context, e.message);
          return;
        }
        if (e is ApiException && e.isUnauthorized) {
          await _handleSessionExpired();
        } else if (queuedOffline && mounted) {
          AppFeedback.showWarning(
            context,
            'Saved offline. Will sync automatically when online.',
          );
        }
      }
    } else {
      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem.fromJson(newItem),
      );
      queuedOffline = true;
    }

    if (queuedOffline) {
      newItem['pendingSync'] = true;
    }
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
        !OfflineSyncService.isTemporaryLocalId(id)) {
      try {
        await _apiClient.deleteClothing(id);
      } catch (e) {
        debugPrint('Backend deleteClothing failed, queueing: $e');
        if (OfflineSyncService.isTransientFailure(e) ||
            (e is ApiException && e.isUnauthorized)) {
          await OfflineSyncService.instance.enqueueWardrobeDelete(id);
          if (e is ApiException && e.isUnauthorized) {
            await _handleSessionExpired();
          }
        } else if (e is ApiException && !e.isNotFound) {
          await OfflineSyncService.instance.enqueueWardrobeDelete(id);
        }
      }
    } else if (id.isNotEmpty) {
      await OfflineSyncService.instance.enqueueWardrobeDelete(id);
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
    final model = ClothingItem.fromJson(merged);
    final updatePayload = model.toCreateJson();
    final changedImageBase64 =
        (newImage.isNotEmpty && newImage != oldImage) ? newImage : null;

    if (currentUser != null &&
        id.isNotEmpty &&
        !OfflineSyncService.isTemporaryLocalId(id)) {
      var patchSucceeded = false;
      try {
        var updatedRemote = await _apiClient.updateClothing(
          id,
          updatePayload,
        );
        patchSucceeded = true;
        if (changedImageBase64 != null) {
          updatedRemote = await _apiClient.uploadClothingImage(
            id,
            base64Decode(changedImageBase64),
          );
        }
        merged = updatedRemote.copyWith(imageBase64: newImage).toLocalMap();
      } catch (e) {
        debugPrint('Backend updateClothing failed, queueing: $e');
        if (OfflineSyncService.isTransientFailure(e) ||
            (e is ApiException && e.isUnauthorized) ||
            e is! ApiException) {
          await OfflineSyncService.instance.enqueueWardrobeUpdate(
            id,
            updatePayload,
            imageBase64: changedImageBase64,
            alreadyUpdatedFieldsOnServer: patchSucceeded,
          );
          merged['pendingSync'] = true;
          if (e is ApiException && e.isUnauthorized) {
            await _handleSessionExpired();
          }
        }
      }
    } else if (id.isNotEmpty) {
      await OfflineSyncService.instance.enqueueWardrobeUpdate(
        id,
        updatePayload,
        imageBase64: changedImageBase64,
      );
      merged['pendingSync'] = true;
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

    if (currentUser != null && !OfflineSyncService.isTemporaryLocalId(id)) {
      try {
        await _apiClient.createWearLog(clothingItemId: id);
      } catch (e) {
        debugPrint('Backend wear log failed, queueing offline sync: $e');
        if (OfflineSyncService.isTransientFailure(e) ||
            (e is ApiException && e.isUnauthorized) ||
            e is! ApiException) {
          await OfflineSyncService.instance.enqueueWearLogCreate(
            clothingItemId: id,
          );
          if (e is ApiException && e.isUnauthorized) {
            await _handleSessionExpired();
          }
        }
      }
    } else {
      await OfflineSyncService.instance.enqueueWearLogCreate(
        clothingItemId: id,
      );
    }
  }

  void changePage(int index) {
    setState(() => selectedIndex = index);
  }

  void toggleMockMode(bool value) {
    setState(() {
      _apiClient.setUseMock(value);
    });
    if (!value && currentUser != null) {
      _syncPendingOperationsAndRefresh();
    }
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

    final normalizedWeather =
        weatherCondition == 'Any weather' ? null : weatherCondition;
    for (final id in result.newlyLoggedIds) {
      if (currentUser != null && !OfflineSyncService.isTemporaryLocalId(id)) {
        try {
          await _apiClient.createWearLog(
            clothingItemId: id,
            occasion: occasion,
            weatherCondition: normalizedWeather,
          );
          continue;
        } catch (e) {
          debugPrint('Backend outfit wear log failed for $id, queueing: $e');
          if (!OfflineSyncService.isTransientFailure(e) &&
              !(e is ApiException && e.isUnauthorized) &&
              e is ApiException) {
            continue;
          }
          if (e is ApiException && e.isUnauthorized) {
            await OfflineSyncService.instance.enqueueWearLogCreate(
              clothingItemId: id,
              occasion: occasion,
              weatherCondition: normalizedWeather,
            );
            await _handleSessionExpired();
            break;
          }
        }
      }
      await OfflineSyncService.instance.enqueueWearLogCreate(
        clothingItemId: id,
        occasion: occasion,
        weatherCondition: normalizedWeather,
      );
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
        onSessionExpired: _handleSessionExpired,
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
        onSessionExpired: _handleSessionExpired,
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
