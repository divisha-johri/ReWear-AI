import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'auth_page.dart';
import 'core/wardrobe_constants.dart';
import 'daily_wear_page.dart';
import 'models/clothing_item.dart';
import 'models/offline_sync_operation.dart';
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
import 'widgets/garment_image.dart';
import 'widgets/ui_feedback.dart';

export 'core/wardrobe_constants.dart';
export 'pages/discover_page.dart';
export 'pages/home_page.dart';
export 'pages/profile_page.dart';
export 'pages/purchase_check_page.dart';
export 'pages/wardrobe_page.dart';
export 'sustainability_dashboard_page.dart';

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
  final ApiClient? apiClient;

  const MainScreen({super.key, this.apiClient});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  late final ApiClient _apiClient;
  late final bool _ownsApiClient;

  int selectedIndex = 0;
  int _syncVersion = 0;
  bool isLoading = true;
  bool _handlingUnauthorized = false;

  UserProfile? currentUser;
  String? _lastAuthenticatedUserId;
  StyleGenderPreference? genderPreference;
  List<Map<String, dynamic>> clothes = [];
  List<String> todayWearIds = [];
  int reusedItems = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsApiClient = widget.apiClient == null;
    _apiClient = widget.apiClient ??
        ApiClient(
          recommendationsEndpoint: '/recommendations',
          usagePredictionEndpoint: '/usage-predictions',
          purchaseCheckEndpoint: '/purchase-checks',
        );
    _apiClient.onUnauthorized = () => _handleSessionExpired();
    loadWardrobe();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _apiClient.onUnauthorized = null;
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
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
      final persistedOwnerId = _lastAuthenticatedUserId ??
          await LocalWardrobeStorage.loadLastAuthenticatedUserId();
      currentUser = await AuthSessionService.restoreSession(_apiClient);
      if (currentUser != null) {
        if (persistedOwnerId != null &&
            persistedOwnerId != currentUser!.id) {
          await LocalWardrobeStorage.clearAllUserState();
          GarmentImage.clearCache();
          PrivateImageCache.instance.clear();
        }
        _lastAuthenticatedUserId = currentUser!.id;
        await LocalWardrobeStorage.saveLastAuthenticatedUserId(currentUser!.id);
      } else {
        _lastAuthenticatedUserId = persistedOwnerId;
      }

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

            try {
              final wearLogs = await _apiClient.getWearLogs(limit: 200);
              reusedItems = await LocalWardrobeStorage.syncDailyLogsFromWearLogs(
                wearLogs,
                wardrobeItems: clothes,
              );
            } catch (e) {
              debugPrint('Wear logs sync skipped: $e');
            }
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

      final serverGenderPref = StyleGenderPreference.fromStorage(
        currentUser?.genderPreference ??
            currentUser?.stylePreferences?['gender']?.toString(),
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
      final ownerId = previousUserId ??
          _lastAuthenticatedUserId ??
          await LocalWardrobeStorage.loadLastAuthenticatedUserId();
      if (ownerId != null && ownerId != user.id) {
        await LocalWardrobeStorage.clearAllUserState();
        GarmentImage.clearCache();
        PrivateImageCache.instance.clear();
      }
      _lastAuthenticatedUserId = user.id;
      await LocalWardrobeStorage.saveLastAuthenticatedUserId(user.id);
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
    final ownerId = currentUser?.id ??
        _lastAuthenticatedUserId ??
        await LocalWardrobeStorage.loadLastAuthenticatedUserId();
    await AuthSessionService.logout(_apiClient, ownerUserId: ownerId);
    final preservedOps = await OfflineSyncService.instance.loadQueue();
    final hasPreservedQueue = preservedOps.isNotEmpty;
    await LocalWardrobeStorage.clearAllUserState(
      preserveOfflineQueue: hasPreservedQueue,
    );
    if (hasPreservedQueue && ownerId != null) {
      _lastAuthenticatedUserId = ownerId;
      await LocalWardrobeStorage.saveLastAuthenticatedUserId(ownerId);
    } else {
      _lastAuthenticatedUserId = null;
    }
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
    if (hasPreservedQueue) {
      final pendingCount = preservedOps
          .where((op) => op.status != SyncOperationStatus.conflict)
          .length;
      final noticeCount = pendingCount > 0
          ? '$pendingCount offline change(s)'
          : 'Offline queue item(s)';
      AppFeedback.showInfo(
        context,
        'Signed out. $noticeCount preserved until you sign in again.',
      );
    } else {
      AppFeedback.showInfo(context, 'Signed out and cleared local account data.');
    }
  }

  void _handleProfileUpdated(UserProfile updated) {
    if (!mounted) return;
    setState(() {
      currentUser = updated;
      final serverGender = StyleGenderPreference.fromStorage(
        updated.genderPreference,
      );
      if (serverGender != null) {
        genderPreference = serverGender;
      }
    });
  }

  Future<void> _handleAccountDeleted() async {
    await LocalWardrobeStorage.clearAllUserState();
    _lastAuthenticatedUserId = null;
    GarmentImage.clearCache();
    PrivateImageCache.instance.clear();
    if (!mounted) return;
    setState(() {
      currentUser = null;
      clothes = [];
      todayWearIds = [];
      reusedItems = 0;
      genderPreference = null;
      selectedIndex = 0;
      _syncVersion++;
    });
    AppFeedback.showInfo(
      context,
      'Your account and local data have been deleted.',
    );
  }

  Future<void> _handleSessionExpired() async {
    if (_handlingUnauthorized) return;
    _handlingUnauthorized = true;
    try {
      final preservedOwnerId = currentUser?.id ??
          _lastAuthenticatedUserId ??
          await LocalWardrobeStorage.loadLastAuthenticatedUserId();
      final queuedOps = await OfflineSyncService.instance.loadQueue();
      if (queuedOps.isNotEmpty) {
        final pendingCount = queuedOps
            .where((op) => op.status != SyncOperationStatus.conflict)
            .length;
        _apiClient.setAuthToken(null);
        PrivateImageCache.instance.clear();
        GarmentImage.clearCache();
        await AuthSessionService.clearSession();
        if (preservedOwnerId != null) {
          _lastAuthenticatedUserId = preservedOwnerId;
          await LocalWardrobeStorage.saveLastAuthenticatedUserId(
            preservedOwnerId,
          );
        }
        if (!mounted) return;
        setState(() {
          currentUser = null;
        });
        final noticeCount = pendingCount > 0
            ? '$pendingCount offline change(s)'
            : 'Offline queue item(s)';
        AppFeedback.showWarning(
          context,
          'Session expired. $noticeCount preserved until you sign in again.',
        );
        return;
      }

      await AuthSessionService.logout(_apiClient);
      await LocalWardrobeStorage.clearAllUserState();
      _lastAuthenticatedUserId = null;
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
        'Your session has expired. Please sign in again.',
      );
    } finally {
      _handlingUnauthorized = false;
    }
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
    final existingHexes =
        (newItem['dominant_hex_codes'] ?? newItem['dominantHexCodes']) as List?;

    var queuedOffline = false;
    if (currentUser != null) {
      ClothingItem? created;
      try {
        var activeItem = await _apiClient.addClothing(
          ClothingItem.fromJson(newItem),
        );
        created = activeItem;
        if (imageBase64.isNotEmpty) {
          final bytes = base64Decode(imageBase64);
          try {
            activeItem = await _apiClient.uploadClothingImage(
              activeItem.id,
              bytes,
            );
            created = activeItem;
          } catch (uploadError) {
            if (!OfflineSyncService.isTransientFailure(uploadError) &&
                !(uploadError is ApiException && uploadError.isUnauthorized)) {
              // Roll back empty DB record so permanent image errors do not leave an orphan item.
              try {
                await _apiClient.deleteClothing(activeItem.id);
              } catch (_) {}
              created = null;
            }
            rethrow;
          }
          final shouldApplySuggestions =
              existingHexes == null || existingHexes.isEmpty;
          try {
            final analyzed = await _apiClient.analyzeClothingItem(
              activeItem.id,
              applySuggestions: shouldApplySuggestions,
              includeEmbedding: true,
            );
            final updatedRaw = analyzed['item'];
            if (updatedRaw is Map) {
              activeItem = ClothingItem.fromJson(
                Map<String, dynamic>.from(updatedRaw),
              );
              created = activeItem;
            }
          } catch (analyzeError) {
            debugPrint('Auto vision analyze after upload failed: $analyzeError');
          }
        }
        newItem = activeItem.copyWith(imageBase64: imageBase64).toLocalMap();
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
    newItem['id'] = (newItem['id']?.toString().isNotEmpty ?? false)
        ? newItem['id']
        : localTempId;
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
            (e is ApiException && e.isUnauthorized) ||
            e is! ApiException) {
          await OfflineSyncService.instance.enqueueWardrobeDelete(id);
          if (e is ApiException && e.isUnauthorized) {
            await _handleSessionExpired();
          }
        } else if (!e.isNotFound) {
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
    final updatePayload = model.toUpdateJson();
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

    final rawWeather = normalizeWeatherConditionForBackend(weatherCondition);
    final normalizedWeather = rawWeather.isEmpty ? null : rawWeather;
    final normalizedOccasion = occasion?.toLowerCase();
    for (final id in result.newlyLoggedIds) {
      if (currentUser != null && !OfflineSyncService.isTemporaryLocalId(id)) {
        try {
          await _apiClient.createWearLog(
            clothingItemId: id,
            occasion: normalizedOccasion,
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
              occasion: normalizedOccasion,
              weatherCondition: normalizedWeather,
            );
            await _handleSessionExpired();
            break;
          }
        }
      }
      await OfflineSyncService.instance.enqueueWearLogCreate(
        clothingItemId: id,
        occasion: normalizedOccasion,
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
        onSessionExpired: _handleSessionExpired,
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
        onSessionExpired: _handleSessionExpired,
      ),
      DailyWearPage(
        apiClient: _apiClient,
        isAuthenticated: currentUser != null,
        syncVersion: _syncVersion,
        onWearLogged: refreshReusedCount,
        onSessionExpired: _handleSessionExpired,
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
