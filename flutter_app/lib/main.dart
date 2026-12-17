import 'dart:convert';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'auth_page.dart';
import 'virtual_try_on_page.dart';
import 'services/api_client.dart';
import 'services/auth_session_service.dart';
import 'services/local_wardrobe_storage.dart';
import 'services/offline_sync_service.dart';
import 'services/private_image_cache.dart';
import 'models/clothing_item.dart';
import 'models/outfit_recommendation.dart';
import 'models/purchase_check_result.dart';
import 'models/user_profile.dart';
import 'models/wardrobe_vision_models.dart';
import 'daily_wear_page.dart';
import 'sustainability_dashboard_page.dart';
import 'theme/app_colors.dart';
import 'theme/app_theme.dart';
import 'widgets/garment_image.dart';
import 'widgets/image_source_sheet.dart';
import 'widgets/ui_feedback.dart';

const Color forest = AppColors.forest;
const Color cream = AppColors.cream;
const Color beige = AppColors.beige;
const Color lightGreen = AppColors.lightGreen;

const List<String> clothingCategories = [
  'Tops',
  'Bottoms',
  'Dresses',
  'Outerwear',
  'Shoes',
  'Accessories',
];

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

// --------------------------------------------------
// MAIN SCREEN AND LOCAL STORAGE
// --------------------------------------------------

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  final ApiClient _apiClient = ApiClient();

  int selectedIndex = 0;
  bool isLoading = true;

  UserProfile? currentUser;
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
    AppFeedback.showInfo(context, 'Your account and local data have been deleted.');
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
          AppFeedback.showError(context, (e).message);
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
    setState(() => clothes.add(newItem));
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

    setState(() => clothes.removeAt(index));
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
    });

    await saveWardrobe();
  }

Future<void> logWear(int index) async {
  if (index < 0 || index >= clothes.length) return;

  final id = clothes[index]['id']?.toString();
  if (id == null || id.isEmpty) return;

  final result = await LocalWardrobeStorage.logItemsWornToday([id]);
  if (!mounted) return;

  // Prevent duplicate logging on the same day.
  if (result.newlyLoggedCount == 0) {
    AppFeedback.showWarning(context, 'This item is already logged today!');
    return;
  }

  final loggedName = clothes[index]['name']?.toString() ?? 'Item';

  setState(() {
    clothes = result.wardrobe;
    todayWearIds = result.wornTodayIds;
    reusedItems = result.reusedItemsCount;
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

  double get totalCostPerWear {
    double totalCost = 0;
    int totalWears = 0;

    for (final item in clothes) {
      totalCost +=
          (item['price'] as num?)?.toDouble() ??
          (item['purchase_price'] as num?)?.toDouble() ??
          0;
      totalWears += (item['wearCount'] as num?)?.toInt() ?? 0;
    }

    if (totalWears == 0) return 0;
    return totalCost / totalWears;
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
        averageCostPerWear: totalCostPerWear,
        todayWearIds: todayWearIds,
        currentUser: currentUser,
        apiClient: _apiClient,
        onOpenAuth: () => openAuthPage(),
        onManageWardrobe: () => changePage(1),
        onDiscover: () => changePage(2),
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
      ),
      ProfilePage(
        totalClothes: clothes.length,
        reusedItems: reusedItems,
        averageCostPerWear: totalCostPerWear,
        currentUser: currentUser,
        apiClient: _apiClient,
        useMockApi: _apiClient.useMock,
        onToggleMockApi: toggleMockMode,
        onSignIn: () => openAuthPage(),
        onCreateAccount: () => openAuthPage(initialIsSignUp: true),
        onLogout: logout,
        onProfileUpdated: _handleProfileUpdated,
        onAccountDeleted: _handleAccountDeleted,
        onSessionExpired: _handleSessionExpired,
      ),
    ];

    return Scaffold(
      body: SafeArea(
        child: isLoading
            ? const AppLoadingState(message: 'Preparing your digital wardrobe...')
            : IndexedStack(index: selectedIndex, children: pages),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: changePage,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.checkroom_outlined),
            selectedIcon: Icon(Icons.checkroom),
            label: 'Wardrobe',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome),
            label: 'Discover',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// HOME PAGE
// --------------------------------------------------

class HomePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final int reusedItems;
  final double averageCostPerWear;
  final List<String>? todayWearIds;
  final UserProfile? currentUser;
  final ApiClient? apiClient;
  final VoidCallback? onOpenAuth;
  final VoidCallback onManageWardrobe;
  final VoidCallback onDiscover;
  final Future<void> Function() onRefreshWardrobe;

  const HomePage({
    super.key,
    required this.clothes,
    required this.reusedItems,
    required this.averageCostPerWear,
    this.todayWearIds,
    this.currentUser,
    this.apiClient,
    this.onOpenAuth,
    required this.onManageWardrobe,
    required this.onDiscover,
    required this.onRefreshWardrobe,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<String> _todayWearIds = [];
  bool _loadingToday = true;

  @override
  void initState() {
    super.initState();
    if (widget.todayWearIds != null) {
      _todayWearIds = List<String>.from(widget.todayWearIds!);
      _loadingToday = false;
    } else {
      _loadTodayWearLog();
    }
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.todayWearIds != null &&
        widget.todayWearIds != oldWidget.todayWearIds) {
      _todayWearIds = List<String>.from(widget.todayWearIds!);
      _loadingToday = false;
    }
  }

  Future<void> _loadTodayWearLog() async {
    try {
      final ids = await LocalWardrobeStorage.loadWornIdsForDate();
      if (!mounted) return;
      setState(() {
        _todayWearIds = ids;
        _loadingToday = false;
      });
    } catch (e) {
      debugPrint('Could not load today\'s wear log: $e');
      if (!mounted) return;
      setState(() => _loadingToday = false);
    }
  }

  Future<void> _openDailyWearPage() async {
    await Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => DailyWearPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
        ),
      ),
    );
    await widget.onRefreshWardrobe();
    await _loadTodayWearLog();
  }

  void _openPurchaseCheck() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => PurchaseCheckPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
        ),
      ),
    );
  }

  void _openVirtualTryOn() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => VirtualTryOnPage(apiClient: widget.apiClient),
      ),
    );
  }

  void _openSustainabilityDashboard() {
    Navigator.push<void>(
      context,
      AppPageRoute<void>(
        builder: (_) => SustainabilityDashboardPage(
          apiClient: widget.apiClient,
          isAuthenticated: widget.currentUser != null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final clothes = widget.clothes;
    final totalWears = clothes.fold<int>(
      0,
      (sum, item) => sum + ((item['wearCount'] as num?)?.toInt() ?? 0),
    );
    final wornCount = clothes.where((item) {
      return ((item['wearCount'] as num?)?.toInt() ?? 0) >= 1;
    }).length;
    final wardrobeUsedPct =
        clothes.isEmpty ? 0.0 : (wornCount / clothes.length) * 100;
    final uniqueItemsReusedToday = _todayWearIds.toSet().length;

    return ResponsiveBody(
      child: RefreshIndicator(
        onRefresh: widget.onRefreshWardrobe,
        color: forest,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'REWEAR',
                          style: TextStyle(
                            color: forest,
                            fontWeight: FontWeight.w800,
                            fontSize: 24,
                            letterSpacing: 2.2,
                          ),
                        ),
                        Text(
                          'STYLE MEETS SUSTAINABILITY',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.mutedText,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: widget.onOpenAuth,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            widget.currentUser == null
                                ? Icons.account_circle_outlined
                                : Icons.account_circle,
                            color: forest,
                            size: 22,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            widget.currentUser == null ? 'Sign In' : 'Synced',
                            style: const TextStyle(
                              color: forest,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),

              Text(
                widget.currentUser == null
                    ? 'Hello, Fashion Lover'
                    : 'Hello, ${widget.currentUser!.displayName}',
                style: const TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Your wardrobe, reimagined.',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: forest,
                  height: 1.18,
                  letterSpacing: -0.4,
                ),
              ),
              const SizedBox(height: 20),

              // DAILY SUSTAINABILITY IMPACT
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: lightGreen,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppColors.sage.withValues(alpha: 0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: const Icon(
                            Icons.eco_outlined,
                            color: forest,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Your Sustainability Impact',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: forest,
                                ),
                              ),
                              Text(
                                'Small choices today create a greener tomorrow.',
                                style: TextStyle(
                                  color: AppColors.mutedText,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (_loadingToday)
                      const Padding(
                        padding: EdgeInsets.all(14),
                        child: Center(
                          child: CircularProgressIndicator(color: forest),
                        ),
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: _impactCard(
                              Icons.recycling_outlined,
                              uniqueItemsReusedToday.toString(),
                              'Items Reused Today',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _impactCard(
                              Icons.checkroom_outlined,
                              _todayWearIds.length.toString(),
                              'Wear Logs Today',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _impactCard(
                              Icons.pie_chart_outline,
                              '${wardrobeUsedPct.toStringAsFixed(0)}%',
                              'Wardrobe Used',
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: _openDailyWearPage,
                        icon: const Icon(Icons.checkroom),
                        label: const Text('Log Today\'s Wear'),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Wear what you own before buying something new.',
                      style: TextStyle(
                        color: forest,
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // OUTFIT DISCOVERY SPOTLIGHT
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [forest, AppColors.forestDeep],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [
                    BoxShadow(
                      color: forest.withValues(alpha: 0.2),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.auto_awesome, color: beige, size: 15),
                          SizedBox(width: 6),
                          Text(
                            'SMART REWEAR',
                            style: TextStyle(
                              color: beige,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      _smartRewearPreviewText(clothes),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: widget.onDiscover,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: beige,
                        foregroundColor: forest,
                      ),
                      child: const Text('Explore outfits →'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              const AppSectionHeader(
                title: 'Quick Tools',
                subtitle: 'Check purchases, preview outfits, or review impact',
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _quickActionTile(
                      icon: Icons.shopping_bag_outlined,
                      label: 'Purchase\nCheck',
                      onTap: _openPurchaseCheck,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _quickActionTile(
                      icon: Icons.accessibility_new_rounded,
                      label: 'Virtual\nTry-On',
                      onTap: _openVirtualTryOn,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _quickActionTile(
                      icon: Icons.calendar_today_outlined,
                      label: 'Daily\nWear Log',
                      onTap: _openDailyWearPage,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 26),

              const AppSectionHeader(
                title: 'Your wardrobe at a glance',
                subtitle:
                    'Cost per wear is based on recorded purchase prices and wear counts.',
              ),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cols = constraints.maxWidth >= 680 ? 4 : 2;
                  return GridView.count(
                    crossAxisCount: cols,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: cols == 4 ? 1.25 : 1.4,
                    children: [
                      _statCard(
                        Icons.checkroom_outlined,
                        clothes.length.toString(),
                        'Clothing Items',
                      ),
                      _statCard(
                        Icons.recycling_outlined,
                        widget.reusedItems.toString(),
                        'Wear Logs',
                      ),
                      _statCard(
                        Icons.repeat_rounded,
                        totalWears.toString(),
                        'Total Wears',
                      ),
                      _statCard(
                        Icons.currency_rupee,
                        '₹${widget.averageCostPerWear.toStringAsFixed(0)}',
                        'Average CPW',
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 22),

              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: widget.onManageWardrobe,
                  icon: const Icon(Icons.checkroom_outlined),
                  label: const Text('Manage My Wardrobe'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _openSustainabilityDashboard,
                  icon: const Icon(Icons.analytics_outlined),
                  label: const Text('Sustainability Dashboard'),
                ),
              ),
              const SizedBox(height: 26),

              if (clothes.isNotEmpty) ...[
                AppSectionHeader(
                  title: 'Recently added',
                  trailing: TextButton(
                    onPressed: widget.onManageWardrobe,
                    child: const Text('View all'),
                  ),
                ),
                const SizedBox(height: 10),
                ...clothes.reversed.take(3).map((item) {
                  final wearCount = (item['wearCount'] as num?)?.toInt() ?? 0;
                  final price = (item['price'] as num?)?.toDouble() ?? 0;
                  final cpw = wearCount == 0 ? price : price / wearCount;
                  return EditorialCard(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        GarmentImage(
                          itemId: item['id']?.toString(),
                          apiClient: widget.apiClient,
                          imageBase64: item['imageBase64']?.toString() ?? '',
                          imageUrl: item['imageUrl']?.toString() ??
                              item['image_url']?.toString() ??
                              '',
                          width: 52,
                          height: 52,
                          borderRadius: 12,
                          iconSize: 22,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['name']?.toString() ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: forest,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${item['category'] ?? ''} • $wearCount wears',
                                style: const TextStyle(
                                  color: AppColors.mutedText,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.sand,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            'CPW ₹${cpw.toStringAsFixed(0)}',
                            style: const TextStyle(
                              color: forest,
                              fontWeight: FontWeight.w700,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ] else
                AppEmptyState(
                  icon: Icons.checkroom_outlined,
                  title: 'Start your digital wardrobe',
                  message:
                      'Add a few garments you already own to track cost-per-wear and unlock outfit combinations.',
                  actionLabel: 'Add Clothes',
                  onAction: widget.onManageWardrobe,
                ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickActionTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: lightGreen,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: forest, size: 22),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: forest,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  height: 1.25,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _smartRewearPreviewText(List<Map<String, dynamic>> items) {
    if (items.isEmpty) {
      return 'Add clothes to unlock rule-based outfit picks.';
    }
    final sorted = List<Map<String, dynamic>>.from(items)
      ..sort((a, b) {
        final aCount = (a['wearCount'] as num?)?.toInt() ?? 0;
        final bCount = (b['wearCount'] as num?)?.toInt() ?? 0;
        return aCount.compareTo(bCount);
      });
    final topPick = sorted.first;
    final name = topPick['name']?.toString() ?? 'Item';
    final count = (topPick['wearCount'] as num?)?.toInt() ?? 0;
    return 'Least-worn pick: $name ($count wears). Tap to see outfit ideas & favourites.';
  }

  static Widget _statCard(IconData icon, String value, String label) {
    return EditorialCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: forest, size: 20),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                    color: forest,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.mutedText,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// WARDROBE PAGE
// --------------------------------------------------


class WardrobePage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final ApiClient? apiClient;
  final bool isAuthenticated;
  final Future<void> Function()? onSessionExpired;
  final Future<void> Function(Map<String, dynamic>) onAdd;
  final Future<void> Function(int) onDelete;
  final Future<void> Function(int, Map<String, dynamic>) onUpdate;
  final Future<void> Function(int) onLogWear;

  const WardrobePage({
    super.key,
    required this.clothes,
    this.apiClient,
    this.isAuthenticated = false,
    this.onSessionExpired,
    required this.onAdd,
    required this.onDelete,
    required this.onUpdate,
    required this.onLogWear,
  });

  @override
  State<WardrobePage> createState() => _WardrobePageState();
}

class _WardrobePageState extends State<WardrobePage> {
  static const Map<String, String> _colorSwatches = {
    'Beige': '#E9DFCF',
    'Black': '#1F1F1F',
    'White': '#FFFFFF',
    'Navy': '#1F3A5F',
    'Blue': '#3B82F6',
    'Olive': '#4F6D4A',
    'Green': '#244C3A',
    'Red': '#B23A48',
    'Brown': '#7C5338',
    'Grey': '#8C8C8C',
  };

  static const List<String> _seasonOptions = [
    'All-Season',
    'Summer',
    'Winter',
    'Spring',
    'Fall',
    'Rainy',
  ];

  final TextEditingController _searchController = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  String selectedFilter = 'All';
  String selectedSeason = 'All';
  String selectedColor = 'All';
  String searchQuery = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<String?> _pickImage() {
    return pickGarmentImageBase64(context, _picker);
  }

  bool get _canUseRemoteVision {
    final client = widget.apiClient;
    if (client == null) return false;
    return widget.isAuthenticated ||
        (client.authToken?.isNotEmpty ?? false) ||
        client.useMock;
  }

  Future<void> showAddSheet() => _openClothingForm();

  Future<void> _editClothing(int index) => _openClothingForm(editIndex: index);

  Future<void> _openClothingForm({int? editIndex, bool autoAnalyze = false}) async {
    final isEdit = editIndex != null;
    if (isEdit && (editIndex < 0 || editIndex >= widget.clothes.length)) {
      return;
    }

    final original = isEdit
        ? Map<String, dynamic>.from(widget.clothes[editIndex])
        : <String, dynamic>{};

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ClothingFormSheet(
        isEdit: isEdit,
        original: original,
        apiClient: widget.apiClient,
        canUseRemoteVision: _canUseRemoteVision,
        autoAnalyzeOnOpen: autoAnalyze,
        onSessionExpired: widget.onSessionExpired,
        colorSwatches: _colorSwatches,
        seasonOptions: _seasonOptions,
        onPickImage: _pickImage,
        colorFromHex: _colorFromHex,
        onSubmit: (payload) async {
          if (isEdit) {
            await widget.onUpdate(editIndex, payload);
            if (!mounted) return;
            AppFeedback.showSuccess(context, 'Clothing details updated.');
          } else {
            await widget.onAdd(payload);
          }
        },
      ),
    );
  }

  Future<void> _confirmDelete(int index) async {
    final item = widget.clothes[index];
    final name = item['name']?.toString() ?? 'this clothing item';

    final confirmed = await AppConfirmDialog.show(
      context,
      title: 'Delete clothing?',
      message:
          'Are you sure you want to delete "$name" from your wardrobe? This action cannot be undone.',
      confirmLabel: 'Delete',
      isDestructive: true,
    );

    if (confirmed) {
      await widget.onDelete(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final normalizedQuery = searchQuery.trim().toLowerCase();
    final filteredClothes = widget.clothes.asMap().entries.where((entry) {
      final item = entry.value;
      if (selectedFilter != 'All' &&
          (item['category']?.toString().toLowerCase() ?? '') !=
              selectedFilter.toLowerCase()) {
        return false;
      }
      if (selectedSeason != 'All' &&
          (item['season']?.toString().toLowerCase() ?? '') !=
              selectedSeason.toLowerCase()) {
        return false;
      }
      if (selectedColor != 'All' &&
          (item['color']?.toString().toLowerCase() ?? '') !=
              selectedColor.toLowerCase()) {
        return false;
      }
      if (normalizedQuery.isNotEmpty) {
        final searchable = [
          item['name'],
          item['category'],
          item['subcategory'],
          item['brand'],
          item['color'],
          item['material'],
        ].whereType<Object>().map((v) => v.toString().toLowerCase()).join(' ');
        if (!searchable.contains(normalizedQuery)) {
          return false;
        }
      }
      return true;
    }).toList();

    final hasActiveFilters = selectedFilter != 'All' ||
        selectedSeason != 'All' ||
        selectedColor != 'All' ||
        normalizedQuery.isNotEmpty;

    final screenWidth = MediaQuery.of(context).size.width;
    final gridColumns = ResponsiveLayout.gridColumnsForWidth(screenWidth);
    final reviewCount = widget.clothes.where((item) {
      return item['isUncertain'] == true ||
          (item['category']?.toString().toLowerCase() ?? '') == 'uncertain';
    }).length;

    return ResponsiveBody(
      maxWidth: 980,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [forest, AppColors.forestDeep],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(
                          color: forest.withValues(alpha: 0.18),
                          blurRadius: 14,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${widget.clothes.length} Clothing Items',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 23,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: -0.3,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    reviewCount > 0
                                        ? '$reviewCount item(s) flagged for attribute review'
                                        : 'Organise garments, track wears, and calculate cost per wear',
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(
                                Icons.checkroom_outlined,
                                color: cream,
                                size: 26,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: showAddSheet,
                            icon: const Icon(Icons.add),
                            label: const Text('Add Clothes'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: beige,
                              foregroundColor: forest,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (value) => setState(() => searchQuery = value),
                    decoration: InputDecoration(
                      hintText: 'Search by name, brand, color, material...',
                      prefixIcon: const Icon(Icons.search, color: forest),
                      suffixIcon: searchQuery.isNotEmpty
                          ? IconButton(
                              onPressed: () {
                                _searchController.clear();
                                setState(() => searchQuery = '');
                              },
                              icon: const Icon(Icons.close),
                              tooltip: 'Clear search',
                            )
                          : null,
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Categories',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: forest,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: ['All', ...clothingCategories].map((category) {
                      final isSelected = selectedFilter == category;
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: ChoiceChip(
                          label: Text(category),
                          selected: isSelected,
                          selectedColor: beige,
                          labelStyle: TextStyle(
                            color: isSelected ? forest : AppColors.ink,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                          ),
                          onSelected: (_) {
                            setState(() => selectedFilter = category);
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedSeason,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Season',
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          items: ['All', ..._seasonOptions].map((s) {
                            return DropdownMenuItem(
                              value: s,
                              child: Text(s, overflow: TextOverflow.ellipsis),
                            );
                          }).toList(),
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => selectedSeason = value);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: selectedColor,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Color',
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                          items: ['All', ..._colorSwatches.keys].map((c) {
                            return DropdownMenuItem(
                              value: c,
                              child: Text(c, overflow: TextOverflow.ellipsis),
                            );
                          }).toList(),
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => selectedColor = value);
                            }
                          },
                        ),
                      ),
                      if (hasActiveFilters) ...[
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: 'Reset filters',
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              selectedFilter = 'All';
                              selectedSeason = 'All';
                              selectedColor = 'All';
                              searchQuery = '';
                            });
                          },
                          icon: const Icon(Icons.filter_alt_off, color: forest),
                        ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                  child: AppSectionHeader(
                    title: 'Your Clothes',
                    subtitle: hasActiveFilters
                        ? 'Showing ${filteredClothes.length} of ${widget.clothes.length} items'
                        : '${filteredClothes.length} total items',
                  ),
                ),
              ],
            ),
          ),
          if (filteredClothes.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                  child: AppEmptyState(
                    icon: hasActiveFilters
                        ? Icons.search_off_rounded
                        : Icons.checkroom_outlined,
                    title: widget.clothes.isEmpty
                        ? 'Your wardrobe is empty'
                        : 'No matching clothes found',
                    message: widget.clothes.isEmpty
                        ? 'Start adding garments you already own to track wears and build sustainable outfits.'
                        : 'Try clearing a filter or searching with another keyword.',
                    actionLabel: widget.clothes.isEmpty
                        ? 'Add your first clothing item'
                        : null,
                    onAction: widget.clothes.isEmpty ? showAddSheet : null,
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: gridColumns,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 296,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final entry = filteredClothes[index];
                    final item = entry.value;
                    final originalIndex = entry.key;

                    final wearCount =
                        (item['wearCount'] as num?)?.toInt() ?? 0;
                    final price = (item['price'] as num?)?.toDouble() ?? 0;
                    final cpw = wearCount == 0 ? price : price / wearCount;
                    final image = item['imageBase64']?.toString() ?? '';
                    final itemId = item['id']?.toString() ?? '';
                    final needsReview = item['isUncertain'] == true ||
                        (item['category']?.toString().toLowerCase() ?? '') ==
                            'uncertain';

                    return Material(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: () => _editClothing(originalIndex),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: needsReview
                                  ? AppColors.warning.withValues(alpha: 0.55)
                                  : AppColors.border,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: forest.withValues(alpha: 0.04),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Stack(
                                  children: [
                                    Container(
                                      width: double.infinity,
                                      decoration: BoxDecoration(
                                        color: lightGreen,
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: GarmentImage(
                                        itemId: item['id']?.toString(),
                                        apiClient: widget.apiClient,
                                        imageBase64: image,
                                        imageUrl: item['imageUrl']?.toString() ??
                                            item['image_url']?.toString() ??
                                            '',
                                        width: double.infinity,
                                        borderRadius: 14,
                                        iconSize: 44,
                                      ),
                                    ),
                                    if (needsReview)
                                      Positioned(
                                        top: 8,
                                        left: 8,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.amber.shade800,
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: const Text(
                                            'Review',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (_canUseRemoteVision &&
                                        itemId.isNotEmpty &&
                                        !itemId.startsWith('wardrobe_'))
                                      Positioned(
                                        top: 6,
                                        right: 6,
                                        child: Material(
                                          color: Colors.black
                                              .withValues(alpha: 0.58),
                                          shape: const CircleBorder(),
                                          child: IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            constraints: const BoxConstraints(
                                              minWidth: 30,
                                              minHeight: 30,
                                            ),
                                            padding: EdgeInsets.zero,
                                            tooltip: 'Analyze clothing item',
                                            onPressed: () => _openClothingForm(
                                              editIndex: originalIndex,
                                              autoAnalyze: true,
                                            ),
                                            icon: const Icon(
                                              Icons.auto_awesome,
                                              color: Colors.white,
                                              size: 16,
                                            ),
                                          ),
                                        ),
                                      ),
                                    Positioned(
                                      bottom: 8,
                                      right: 8,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black
                                              .withValues(alpha: 0.62),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Text(
                                          '$wearCount wears',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 9),
                              Text(
                                item['name']?.toString() ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: forest,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                item['category']?.toString() ?? '',
                                style: const TextStyle(
                                  color: AppColors.mutedText,
                                  fontSize: 11.5,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Row(
                                children: [
                                  Container(
                                    width: 12,
                                    height: 12,
                                    decoration: BoxDecoration(
                                      color: _colorFromHex(
                                        item['dominantHexCode']?.toString() ??
                                            '#E9DFCF',
                                      ),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: AppColors.border,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      (item['color']?.toString().isNotEmpty ??
                                              false)
                                          ? '${item['color']}'
                                          : 'Color',
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.ink,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.sand,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '₹${price.toStringAsFixed(0)} • CPW ₹${cpw.toStringAsFixed(0)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: forest,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextButton(
                                      style: TextButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 4,
                                        ),
                                        minimumSize: const Size(0, 32),
                                      ),
                                      onPressed: () async {
                                        await widget.onLogWear(originalIndex);
                                      },
                                      child: const Text(
                                        'Log Wear',
                                        style: TextStyle(fontSize: 11.5),
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    tooltip: 'Edit clothing',
                                    onPressed: () =>
                                        _editClothing(originalIndex),
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      color: forest,
                                      size: 19,
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    tooltip: 'Delete clothing',
                                    onPressed: () =>
                                        _confirmDelete(originalIndex),
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      color: AppColors.danger,
                                      size: 19,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                  childCount: filteredClothes.length,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Color _colorFromHex(String hex) {
    try {
      final value = hex.replaceAll('#', '');
      return Color(int.parse('FF$value', radix: 16));
    } catch (_) {
      return beige;
    }
  }
}


class DiscoverPage extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final Future<void> Function(
    List<String> itemIds, {
    String? occasion,
    String? weatherCondition,
  }) onReused;
  final ApiClient? apiClient;
  final bool isAuthenticated;

  const DiscoverPage({
    super.key,
    required this.clothes,
    required this.onReused,
    this.apiClient,
    this.isAuthenticated = false,
  });

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  String selectedOccasion = 'Casual';
  String selectedWeather = 'Any weather';

  final Set<String> _favourites = {};
  List<Map<String, dynamic>> _plannedOutfits = [];
  List<OutfitRecommendation> _remoteRecommendations = [];
  bool _loadingFavourites = true;
  bool _loadingRecommendations = false;
  bool _generatingRecommendations = false;
  String? _recommendationsError;

  @override
  void initState() {
    super.initState();
    _loadOutfitsAndFavourites();
  }

  @override
  void didUpdateWidget(covariant DiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isAuthenticated != oldWidget.isAuthenticated) {
      _loadOutfitsAndFavourites();
    }
  }

  // Create a stable key for each outfit.
  String _outfitKey(List<Map<String, dynamic>> items) {
    final names = items.map((item) {
      return item['id']?.toString() ??
          item['name']?.toString() ??
          'unknown';
    }).toList();

    names.sort();

    return names.join('|');
  }

  // Load saved favourite & planned outfits (local + FastAPI /outfits when signed in).
  Future<void> _loadOutfitsAndFavourites() async {
    try {
      final saved = await LocalWardrobeStorage.loadFavoriteOutfits();
      var planned = await LocalWardrobeStorage.loadPlannedOutfits();

      if (widget.isAuthenticated && widget.apiClient != null) {
        try {
          await OfflineSyncService.instance.syncAll(widget.apiClient!);
          planned = await LocalWardrobeStorage.loadPlannedOutfits();
          final remoteOutfits = await widget.apiClient!.getOutfits();
          planned = await OfflineSyncService.instance.mergeRemoteOutfits(
            remoteOutfits,
            planned,
          );
          await LocalWardrobeStorage.savePlannedOutfits(planned);
        } catch (e) {
          debugPrint('Remote outfits load failed, using local cache: $e');
        }
        await _loadRemoteRecommendations();
      }

      if (!mounted) return;

      setState(() {
        _favourites
          ..clear()
          ..addAll(saved);
        _plannedOutfits = planned;
        _loadingFavourites = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingFavourites = false;
        });
      }
    }
  }

  Future<void> _loadRemoteRecommendations() async {
    if (!widget.isAuthenticated || widget.apiClient == null) return;
    if (mounted) {
      setState(() {
        _loadingRecommendations = true;
        _recommendationsError = null;
      });
    }
    try {
      final page = await widget.apiClient!.getRecommendationsPage(limit: 20);
      if (!mounted) return;
      setState(() {
        _remoteRecommendations =
            page.items.where((rec) => !rec.isDismissed).toList();
        _loadingRecommendations = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRecommendations = false;
        _recommendationsError = e.statusCode == 404 ? null : e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRecommendations = false;
        _recommendationsError = e.toString();
      });
    }
  }

  Future<void> _generateRemoteRecommendations() async {
    if (!widget.isAuthenticated ||
        widget.apiClient == null ||
        _generatingRecommendations) {
      return;
    }

    setState(() {
      _generatingRecommendations = true;
      _recommendationsError = null;
    });

    try {
      final weatherParam = selectedWeather == 'Any weather'
          ? null
          : selectedWeather.toLowerCase();
      final response = await widget.apiClient!.generateOutfitRecommendations(
        occasion: selectedOccasion.toLowerCase(),
        weatherCondition: weatherParam,
        topK: 3,
      );
      if (!mounted) return;
      setState(() {
        if (response.recommendations.isNotEmpty) {
          final existingIds =
              response.recommendations.map((rec) => rec.id).toSet();
          _remoteRecommendations = [
            ...response.recommendations,
            ..._remoteRecommendations.where((r) => !existingIds.contains(r.id)),
          ];
        }
        _generatingRecommendations = false;
      });

      if (response.isOk && response.recommendations.isNotEmpty) {
        AppFeedback.showSuccess(
          context,
          'Generated ${response.generatedCount} AI outfit recommendation(s).',
        );
      } else {
        AppFeedback.showInfo(
          context,
          response.detail ??
              'Add more compatible wardrobe pieces to generate AI outfits.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      final message = e is ApiException ? e.message : e.toString();
      setState(() {
        _generatingRecommendations = false;
        _recommendationsError = message;
      });
      AppFeedback.showError(context, message);
    }
  }

  Future<void> _saveRecommendationAsOutfit(OutfitRecommendation rec) async {
    if (widget.apiClient == null) return;
    try {
      final saved = await widget.apiClient!.saveRecommendationAsOutfit(rec.id);
      if (!mounted) return;
      final savedMap = <String, dynamic>{
        'id': saved.id,
        'title': saved.name,
        'occasion': saved.occasion ?? 'Casual',
        'season': saved.season ?? 'All-Season',
        'isFavorite': saved.isFavorite,
        'itemIds': saved.clothingItemIds,
      };
      final updatedPlanned = [
        savedMap,
        ..._plannedOutfits.where((o) => o['id']?.toString() != saved.id),
      ];
      await LocalWardrobeStorage.savePlannedOutfits(updatedPlanned);
      if (!mounted) return;
      setState(() {
        _plannedOutfits = updatedPlanned;
        _remoteRecommendations = _remoteRecommendations.map((entry) {
          if (entry.id != rec.id) return entry;
          return OutfitRecommendation(
            id: entry.id,
            userId: entry.userId,
            outfitId: saved.id,
            recommendationType: entry.recommendationType,
            title: entry.title,
            rationale: entry.rationale,
            context: entry.context,
            occasion: entry.occasion,
            description: entry.description,
            clothingItemIds: entry.clothingItemIds,
            confidenceScore: entry.confidenceScore,
            compatibilityScore: entry.compatibilityScore,
            status: 'saved',
            items: entry.items,
            imageUrl: entry.imageUrl,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
          );
        }).toList();
      });
      AppFeedback.showSuccess(context, 'Saved "${saved.name}" to Planned Outfits.');
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : 'Could not save outfit.';
      AppFeedback.showError(context, msg);
    }
  }

  Future<void> _dismissRecommendation(OutfitRecommendation rec) async {
    if (widget.apiClient == null) return;
    try {
      await widget.apiClient!.updateRecommendationStatus(rec.id, 'dismissed');
      if (!mounted) return;
      setState(() {
        _remoteRecommendations.removeWhere((entry) => entry.id == rec.id);
      });
      AppFeedback.showInfo(context, 'Dismissed recommendation.');
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : 'Could not dismiss recommendation.';
      AppFeedback.showError(context, msg);
    }
  }

  List<Map<String, dynamic>> _resolveItemsForRecommendation(
    OutfitRecommendation rec,
  ) {
    if (rec.items.isNotEmpty) {
      return rec.items.map((item) => item.toLocalMap()).toList();
    }
    return widget.clothes
        .where((c) => rec.clothingItemIds.contains(c['id']?.toString()))
        .toList();
  }

  // Save or remove a favourite.
  Future<void> _toggleFavourite(
    List<Map<String, dynamic>> items, {
    String? title,
    String? plannedOutfitId,
  }) async {
    final key = _outfitKey(items);
    final willBeFavourite = !_favourites.contains(key);

    setState(() {
      if (willBeFavourite) {
        _favourites.add(key);
      } else {
        _favourites.remove(key);
      }
    });

    try {
      await LocalWardrobeStorage.saveFavoriteOutfits(
        _favourites.toList(),
      );

      if (plannedOutfitId != null) {
        final idx = _plannedOutfits.indexWhere(
          (entry) => entry['id']?.toString() == plannedOutfitId,
        );
        if (idx != -1) {
          _plannedOutfits[idx] = {
            ..._plannedOutfits[idx],
            'isFavorite': willBeFavourite,
          };
          await LocalWardrobeStorage.savePlannedOutfits(_plannedOutfits);
        }
      }

      if (widget.isAuthenticated && widget.apiClient != null) {
        final allItemIds = items
            .map((e) => e['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toList();
        final serverItemIds = allItemIds
            .where((id) => !OfflineSyncService.isTemporaryLocalId(id))
            .toList();
        if (plannedOutfitId != null &&
            !OfflineSyncService.isTemporaryLocalId(plannedOutfitId)) {
          try {
            await widget.apiClient!.updateOutfit(
              plannedOutfitId,
              isFavorite: willBeFavourite,
            );
          } catch (e) {
            if (OfflineSyncService.isTransientFailure(e) ||
                (e is ApiException && e.isUnauthorized) ||
                e is! ApiException) {
              await OfflineSyncService.instance.enqueueOutfitUpdate(
                plannedOutfitId,
                {'is_favorite': willBeFavourite},
              );
            } else {
              rethrow;
            }
          }
        } else if (plannedOutfitId != null) {
          await OfflineSyncService.instance.enqueueOutfitUpdate(
            plannedOutfitId,
            {'is_favorite': willBeFavourite},
          );
        } else if (willBeFavourite && allItemIds.isNotEmpty) {
          if (serverItemIds.length == allItemIds.length) {
            try {
              await widget.apiClient!.createOutfit(
                name: title ?? '$selectedOccasion Look',
                occasion: selectedOccasion,
                isFavorite: true,
                clothingItemIds: serverItemIds,
              );
            } catch (e) {
              if (OfflineSyncService.isTransientFailure(e) ||
                  (e is ApiException && e.isUnauthorized) ||
                  e is! ApiException) {
                await OfflineSyncService.instance.enqueueOutfitCreate(
                  localId: 'local_fav_${DateTime.now().microsecondsSinceEpoch}',
                  name: title ?? '$selectedOccasion Look',
                  occasion: selectedOccasion,
                  isFavorite: true,
                  clothingItemIds: allItemIds,
                );
              } else {
                rethrow;
              }
            }
          } else {
            await OfflineSyncService.instance.enqueueOutfitCreate(
              localId: 'local_fav_${DateTime.now().microsecondsSinceEpoch}',
              name: title ?? '$selectedOccasion Look',
              occasion: selectedOccasion,
              isFavorite: true,
              clothingItemIds: allItemIds,
            );
          }
        }
      }

      if (!mounted) return;

      AppFeedback.showSuccess(
        context,
        willBeFavourite
            ? 'Outfit added to favourites!'
            : 'Outfit removed from favourites.',
      );
    } catch (_) {
      if (!mounted) return;
      AppFeedback.showError(context, 'Could not save favourite outfit.');
    }
  }

  bool _matchesWeather(Map<String, dynamic> item) {
    if (selectedWeather == 'Any weather') return true;
    final season = (item['season']?.toString() ?? '').toLowerCase();
    final category = (item['category']?.toString() ?? '').toLowerCase();

    switch (selectedWeather) {
      case 'Hot':
        return season.isEmpty || season == 'summer' || season == 'all-season' || season == 'spring';
      case 'Cold':
        return season.isEmpty ||
            season == 'winter' ||
            season == 'fall' ||
            season == 'all-season' ||
            category == 'outerwear';
      case 'Rainy':
        return season.isEmpty ||
            season == 'rainy' ||
            season == 'all-season' ||
            category == 'outerwear';
      default:
        return true;
    }
  }

  // Smart Rewear: rule-based generator prioritizing the least-worn valid combinations.
  List<Map<String, dynamic>> _generateOutfits() {
    int wearCount(Map<String, dynamic> item) {
      final value = item['wearCount'];
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '0') ?? 0;
    }

    final weatherPool = widget.clothes.where(_matchesWeather).toList();
    final usedWeatherFilter =
        selectedWeather != 'Any weather' && weatherPool.isNotEmpty;
    final sourcePool = usedWeatherFilter ? weatherPool : widget.clothes;

    final tops = sourcePool
        .where((item) => item['category'] == 'Tops')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final bottoms = sourcePool
        .where((item) => item['category'] == 'Bottoms')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final dresses = sourcePool
        .where((item) => item['category'] == 'Dresses')
        .toList()
      ..sort((a, b) => wearCount(a).compareTo(wearCount(b)));

    final outerwearList = (selectedWeather == 'Cold' || selectedWeather == 'Rainy')
        ? (sourcePool
            .where((item) => item['category'] == 'Outerwear')
            .toList()
          ..sort((a, b) => wearCount(a).compareTo(wearCount(b))))
        : <Map<String, dynamic>>[];

    final outfits = <Map<String, dynamic>>[];
    final weatherNote = usedWeatherFilter
        ? ' and suited for $selectedWeather weather'
        : '';

    for (final dress in dresses) {
      final w = wearCount(dress);
      outfits.add({
        'title': '$selectedOccasion Dress Look',
        'items': [dress],
        'totalWear': w,
        'reason':
            'Rule-based match: standalone dress with $w recorded wear(s) for $selectedOccasion$weatherNote.',
      });
    }

    for (final top in tops) {
      for (final bottom in bottoms) {
        final topId = top['id']?.toString() ?? '';
        final bottomId = bottom['id']?.toString() ?? '';
        if (topId.isNotEmpty && topId == bottomId) continue;

        final items = <Map<String, dynamic>>[top, bottom];
        if (outerwearList.isNotEmpty) {
          final outer = outerwearList.first;
          final outerId = outer['id']?.toString() ?? '';
          if (outerId != topId && outerId != bottomId) {
            items.add(outer);
          }
        }
        final totalWear = items.fold<int>(0, (sum, item) => sum + wearCount(item));
        outfits.add({
          'title': '$selectedOccasion Combination',
          'items': items,
          'totalWear': totalWear,
          'reason':
              'Rule-based match: prioritizes least-worn pieces ($totalWear combined wears) for $selectedOccasion$weatherNote.',
        });
      }
    }

    // Rank complete outfits by their combined wear count (lowest first).
    outfits.sort((a, b) {
      return (a['totalWear'] as int).compareTo(b['totalWear'] as int);
    });

    return outfits.take(8).toList();
  }

  Future<void> _openOutfitPlannerSheet() async {
    if (widget.clothes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Add clothes in Wardrobe before planning an outfit.'),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _OutfitPlannerSheet(
        clothes: widget.clothes,
        initialOccasion: selectedOccasion,
        onSave: (title, occasion, season, selectedIds) async {
          var savedEntry = <String, dynamic>{
            'id': 'local_${DateTime.now().microsecondsSinceEpoch}',
            'title': title,
            'occasion': occasion,
            'season': season,
            'isFavorite': false,
            'itemIds': selectedIds,
          };

          var syncedRemotely = false;
          if (widget.isAuthenticated && widget.apiClient != null) {
            final remoteIds = selectedIds
                .where((id) => !OfflineSyncService.isTemporaryLocalId(id))
                .toList();
            if (remoteIds.isNotEmpty && remoteIds.length == selectedIds.length) {
              try {
                final created = await widget.apiClient!.createOutfit(
                  name: title,
                  occasion: occasion,
                  season: season,
                  clothingItemIds: remoteIds,
                );
                savedEntry['id'] = created.id;
                syncedRemotely = true;
              } catch (e) {
                debugPrint('Backend outfit create failed, queueing offline: $e');
              }
            }
          }

          if (!syncedRemotely) {
            await OfflineSyncService.instance.enqueueOutfitCreate(
              localId: savedEntry['id'].toString(),
              name: title,
              occasion: occasion,
              season: season,
              clothingItemIds: selectedIds,
            );
            savedEntry['pendingSync'] = true;
          }

          final updated = [savedEntry, ..._plannedOutfits];
          await LocalWardrobeStorage.savePlannedOutfits(updated);
          if (!mounted) return;
          setState(() => _plannedOutfits = updated);
          AppFeedback.showSuccess(context, 'Planned outfit saved!');
        },
      ),
    );
  }

  Future<void> _deletePlannedOutfit(int index) async {
    if (index < 0 || index >= _plannedOutfits.length) return;
    final outfitTitle =
        _plannedOutfits[index]['title']?.toString() ?? 'Planned Outfit';
    final confirmed = await AppConfirmDialog.show(
      context,
      title: 'Delete planned outfit?',
      message: 'Remove "$outfitTitle" from your planned outfits?',
      confirmLabel: 'Delete',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    final id = _plannedOutfits[index]['id']?.toString() ?? '';
    final updated = List<Map<String, dynamic>>.from(_plannedOutfits)
      ..removeAt(index);
    setState(() => _plannedOutfits = updated);
    await LocalWardrobeStorage.savePlannedOutfits(updated);

    if (widget.isAuthenticated &&
        widget.apiClient != null &&
        id.isNotEmpty &&
        !OfflineSyncService.isTemporaryLocalId(id)) {
      try {
        await widget.apiClient!.deleteOutfit(id);
      } catch (e) {
        debugPrint('Backend outfit delete failed, queueing offline: $e');
        if (OfflineSyncService.isTransientFailure(e) ||
            (e is ApiException && e.isUnauthorized) ||
            (e is ApiException && !e.isNotFound) ||
            e is! ApiException) {
          await OfflineSyncService.instance.enqueueOutfitDelete(id);
        }
      }
    } else if (id.isNotEmpty) {
      await OfflineSyncService.instance.enqueueOutfitDelete(id);
    }

    if (mounted) {
      AppFeedback.showSuccess(context, 'Deleted "$outfitTitle".');
    }
  }

  Future<void> _markOutfitWorn(
    List<Map<String, dynamic>> items,
  ) async {
    final itemIds = items
        .map((item) => item['id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList();

    if (itemIds.isEmpty) {
      if (!mounted) return;
      AppFeedback.showWarning(
        context,
        'No wardrobe items found for this outfit.',
      );
      return;
    }

    final wornToday = await LocalWardrobeStorage.loadWornIdsForDate();
    final hasNewItems = itemIds.any((id) => !wornToday.contains(id));

    if (!hasNewItems) {
      if (!mounted) return;
      AppFeedback.showWarning(
        context,
        'All items in this outfit are already logged today!',
      );
      return;
    }

    await widget.onReused(
      itemIds,
      occasion: selectedOccasion,
      weatherCondition: selectedWeather,
    );

    if (!mounted) return;

    AppFeedback.showSuccess(context, 'Outfit marked as reused!');
  }

  @override
  Widget build(BuildContext context) {
    final outfits = _generateOutfits();

    return ResponsiveBody(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [forest, AppColors.forestDeep],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: forest.withValues(alpha: 0.18),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.auto_awesome,
                          size: 26,
                          color: cream,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Discover Your Style',
                              style: TextStyle(
                                fontSize: 23,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Find fresh ways to wear what you already own.',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            EditorialCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Choose an occasion',
                    style: TextStyle(
                      color: forest,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      'Casual',
                      'College',
                      'Party',
                      'Work',
                    ].map((value) {
                      final isSelected = selectedOccasion == value;
                      return ChoiceChip(
                        label: Text(value),
                        selected: isSelected,
                        selectedColor: beige,
                        labelStyle: TextStyle(
                          color: isSelected ? forest : AppColors.ink,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                        ),
                        onSelected: (_) {
                          setState(() {
                            selectedOccasion = value;
                          });
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'Weather preference',
                    style: TextStyle(
                      color: forest,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      'Any weather',
                      'Hot',
                      'Cold',
                      'Rainy',
                    ].map((value) {
                      final isSelected = selectedWeather == value;
                      return ChoiceChip(
                        label: Text(value),
                        selected: isSelected,
                        selectedColor: beige,
                        labelStyle: TextStyle(
                          color: isSelected ? forest : AppColors.ink,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                        ),
                        onSelected: (_) {
                          setState(() {
                            selectedWeather = value;
                          });
                        },
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            AppStatusBanner(
              kind: FeedbackKind.info,
              message: selectedWeather == 'Any weather'
                  ? 'Showing outfit ideas for any weather.'
                  : 'Selected weather: $selectedWeather. Choose clothing appropriate for these conditions.',
            ),
            const SizedBox(height: 22),

            if (widget.isAuthenticated && widget.apiClient != null) ...[
              AppSectionHeader(
                title: 'AI Outfit Recommendations',
                subtitle: 'Synced with ReWear backend recommender',
                trailing: TextButton.icon(
                  onPressed: _generatingRecommendations
                      ? null
                      : _generateRemoteRecommendations,
                  icon: _generatingRecommendations
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: forest,
                          ),
                        )
                      : const Icon(Icons.auto_awesome, size: 17),
                  label: const Text('Generate AI Looks'),
                ),
              ),
              const SizedBox(height: 10),
              if (_loadingRecommendations)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator(color: forest)),
                )
              else if (_recommendationsError != null &&
                  _remoteRecommendations.isEmpty)
                AppStatusBanner(
                  kind: FeedbackKind.warning,
                  message: _recommendationsError!,
                )
              else if (_remoteRecommendations.isEmpty)
                const AppStatusBanner(
                  kind: FeedbackKind.info,
                  message:
                      'Tap "Generate AI Looks" to get personalized recommendations from the backend.',
                )
              else
                ..._remoteRecommendations.map((rec) {
                  final resolvedItems = _resolveItemsForRecommendation(rec);
                  return EditorialCard(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                rec.title,
                                style: const TextStyle(
                                  color: forest,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            if (rec.confidenceScore != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.sand,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  '${(rec.confidenceScore! * 100).round()}%',
                                  style: const TextStyle(
                                    color: forest,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ...resolvedItems.map(_buildClothingRow),
                        if (rec.description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          AppStatusBanner(
                            kind: FeedbackKind.info,
                            message: rec.description,
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: rec.isSaved
                                    ? null
                                    : () => _saveRecommendationAsOutfit(rec),
                                icon: Icon(
                                  rec.isSaved
                                      ? Icons.bookmark_added
                                      : Icons.bookmark_add_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  rec.isSaved ? 'Saved' : 'Save Outfit',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              onPressed: () => _dismissRecommendation(rec),
                              tooltip: 'Dismiss recommendation',
                              icon: const Icon(
                                Icons.close,
                                color: AppColors.mutedText,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              const SizedBox(height: 22),
            ],

            AppSectionHeader(
              title: 'Rule-Based Smart Rewear',
              subtitle: 'Ranks valid outfits by lowest total wear count',
              trailing: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: AppColors.sand,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '${outfits.length} looks',
                  style: const TextStyle(
                    color: forest,
                    fontWeight: FontWeight.w700,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),

            if (widget.clothes.isEmpty)
              _emptyCloset()
            else if (outfits.isEmpty)
              _noOutfits()
            else
              ...outfits.map((outfit) {
                final items =
                    List<Map<String, dynamic>>.from(outfit['items'] as List);
                final key = _outfitKey(items);
                return _buildOutfitCard(
                  title: outfit['title'] as String,
                  items: items,
                  reason: outfit['reason']?.toString(),
                  isFavourite: _favourites.contains(key),
                );
              }),

            const SizedBox(height: 22),

            AppSectionHeader(
              title: 'Your Planned Outfits',
              subtitle: 'Combine wardrobe items for upcoming days',
              trailing: TextButton.icon(
                onPressed: _openOutfitPlannerSheet,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Plan Outfit'),
              ),
            ),
            const SizedBox(height: 10),

            _buildPlannedOutfitsSection(),

            const SizedBox(height: 22),

            const AppSectionHeader(
              title: 'Your Favourite Outfits',
              subtitle: 'Saved combinations ready for quick reuse',
            ),
            const SizedBox(height: 10),

            _buildFavouriteSection(outfits),

            const SizedBox(height: 22),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    AppPageRoute<void>(
                      builder: (context) =>
                          VirtualTryOnPage(apiClient: widget.apiClient),
                    ),
                  );
                },
                icon: const Icon(Icons.accessibility_new_rounded),
                label: const Text('Virtual Try-On'),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildPlannedOutfitsSection() {
    if (_plannedOutfits.isEmpty) {
      return const AppEmptyState(
        icon: Icons.event_note_outlined,
        title: 'No planned outfits yet',
        message:
            'Tap "Plan Outfit" to combine garments from your wardrobe for upcoming days.',
      );
    }

    return Column(
      children: _plannedOutfits.asMap().entries.map((entry) {
        final index = entry.key;
        final planned = entry.value;
        final itemIds = List<String>.from(planned['itemIds'] as List? ?? []);
        final resolvedItems = widget.clothes
            .where((c) => itemIds.contains(c['id']?.toString()))
            .toList();
        final key = _outfitKey(resolvedItems);

        return _buildOutfitCard(
          title:
              '${planned['title'] ?? 'Planned Outfit'} • ${planned['occasion'] ?? 'Casual'}',
          items: resolvedItems,
          isFavourite:
              planned['isFavorite'] == true || _favourites.contains(key),
          onDelete: () => _deletePlannedOutfit(index),
          plannedOutfitId: planned['id']?.toString(),
        );
      }).toList(),
    );
  }

  // Outfit card.
  Widget _buildOutfitCard({
    required String title,
    required List<Map<String, dynamic>> items,
    required bool isFavourite,
    String? reason,
    VoidCallback? onDelete,
    String? plannedOutfitId,
  }) {
    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: forest,
                    fontWeight: FontWeight.w700,
                    fontSize: 16.5,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => _toggleFavourite(
                  items,
                  title: title,
                  plannedOutfitId: plannedOutfitId,
                ),
                icon: Icon(
                  isFavourite ? Icons.favorite : Icons.favorite_border,
                  color: isFavourite ? AppColors.danger : AppColors.mutedText,
                ),
                tooltip: isFavourite ? 'Remove favourite' : 'Save favourite',
              ),
              if (onDelete != null)
                IconButton(
                  onPressed: onDelete,
                  icon: const Icon(
                    Icons.delete_outline,
                    color: AppColors.danger,
                    size: 20,
                  ),
                  tooltip: 'Delete outfit',
                ),
            ],
          ),
          const SizedBox(height: 10),
          ...items.map(_buildClothingRow),
          if (reason != null && reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            AppStatusBanner(
              kind: FeedbackKind.info,
              message: reason,
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => _markOutfitWorn(items),
              icon: const Icon(Icons.checkroom),
              label: const Text('Mark Outfit as Worn'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClothingRow(
    Map<String, dynamic> item,
  ) {
    final name = item['name']?.toString() ?? 'Clothing item';

    final category =
        item['category']?.toString() ?? 'Other';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          _clothingImage(item),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: forest,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  category,
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const Icon(
            Icons.check_circle_outline,
            color: forest,
            size: 19,
          ),
        ],
      ),
    );
  }

  Widget _clothingImage(
    Map<String, dynamic> item,
  ) {
    final image = item['imageBase64']?.toString() ?? '';
    final imageUrl =
        item['imageUrl']?.toString() ?? item['image_url']?.toString() ?? '';

    return GarmentImage(
      itemId: item['id']?.toString(),
      apiClient: widget.apiClient,
      imageBase64: image,
      imageUrl: imageUrl,
      width: 55,
      height: 55,
      borderRadius: 10,
      iconSize: 24,
    );
  }

  Widget _buildFavouriteSection(
    List<Map<String, dynamic>> outfits,
  ) {
    if (_loadingFavourites) {
      return const Center(
        child: CircularProgressIndicator(
          color: forest,
        ),
      );
    }

    final seenKeys = <String>{};
    final favourites = <Map<String, dynamic>>[];

    for (final outfit in outfits) {
      final items = List<Map<String, dynamic>>.from(outfit['items'] as List);
      final key = _outfitKey(items);
      if (_favourites.contains(key) && seenKeys.add(key)) {
        favourites.add(outfit);
      }
    }

    for (final planned in _plannedOutfits) {
      final itemIds = List<String>.from(planned['itemIds'] as List? ?? []);
      final resolvedItems = widget.clothes
          .where((c) => itemIds.contains(c['id']?.toString()))
          .toList();
      if (resolvedItems.isEmpty) continue;
      final key = _outfitKey(resolvedItems);
      final isFav = planned['isFavorite'] == true || _favourites.contains(key);
      if (isFav && seenKeys.add(key)) {
        favourites.add({
          'title': planned['title']?.toString() ?? 'Planned Outfit',
          'items': resolvedItems,
          'plannedOutfitId': planned['id']?.toString(),
        });
      }
    }

    if (favourites.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: lightGreen,
          borderRadius: BorderRadius.circular(15),
        ),
        child: const Column(
          children: [
            Icon(
              Icons.favorite_border,
              color: forest,
              size: 35,
            ),
            SizedBox(height: 8),
            Text(
              'No favourite outfits yet.',
              style: TextStyle(
                color: forest,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 5),
            Text(
              'Tap the heart on an outfit to save it here.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.grey,
                fontSize: 12,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: favourites.map((outfit) {
        final items =
            List<Map<String, dynamic>>.from(
          outfit['items'] as List,
        );

        return _buildOutfitCard(
          title: outfit['title'] as String,
          items: items,
          isFavourite: true,
          plannedOutfitId: outfit['plannedOutfitId']?.toString(),
        );
      }).toList(),
    );
  }

  Widget _emptyCloset() {
    return const AppEmptyState(
      icon: Icons.checkroom_outlined,
      title: 'Your closet is empty!',
      message: 'Add clothing items in Wardrobe to discover outfit ideas.',
    );
  }

  Widget _noOutfits() {
    return const AppEmptyState(
      icon: Icons.style_outlined,
      title: 'Not enough matching clothes',
      message: 'Add a top and a bottom, or a dress, to create outfit combinations.',
    );
  }
}



// --------------------------------------------------
// PROFILE PAGE
// --------------------------------------------------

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
    this.onProfileUpdated,
    this.onAccountDeleted,
    this.onSessionExpired,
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

  Future<void> _openEditProfile(BuildContext context, UserProfile user) async {
    if (apiClient == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: cream,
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
      backgroundColor: cream,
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
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [forest, AppColors.forestDeep],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: forest.withValues(alpha: 0.18),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 42,
                    backgroundColor: cream,
                    child: Text(
                      (user?.displayName.isNotEmpty ?? false)
                          ? user!.displayName[0].toUpperCase()
                          : 'R',
                      style: const TextStyle(
                        color: forest,
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    user?.displayName ?? 'Fashion Lover',
                    style: const TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    user?.email ?? 'ReWear AI Member • Offline Mode',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    child: user == null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                'Sign in to sync your wardrobe and wear logs with the ReWear backend.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: ElevatedButton(
                                      onPressed: onSignIn,
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: beige,
                                        foregroundColor: forest,
                                      ),
                                      child: const Text('Sign In'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: onCreateAccount,
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.white,
                                        side: const BorderSide(
                                          color: Colors.white54,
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
                                color: cream,
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Text(
                                  'Account connected to ReWear Cloud',
                                  style: TextStyle(
                                    color: Colors.white,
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
                                    color: cream,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),

            const AppSectionHeader(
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
            _profileTile(Icons.eco_outlined, 'Sustainable Fashion', 'Style responsibly'),
            const SizedBox(height: 20),

            const AppSectionHeader(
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
                    icon: const Icon(Icons.shopping_bag_outlined),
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
                    icon: const Icon(Icons.analytics_outlined),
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
                          icon: const Icon(Icons.calendar_today_outlined, size: 17),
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
                                builder: (_) =>
                                    VirtualTryOnPage(apiClient: apiClient),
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

            if (user != null && apiClient != null) ...[
              const SizedBox(height: 20),
              const AppSectionHeader(
                title: 'Account & Security',
                subtitle: 'Manage your profile details and account credentials',
              ),
              const SizedBox(height: 12),
              EditorialCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (user.climateZone != null &&
                        user.climateZone!.trim().isNotEmpty) ...[
                      Row(
                        children: [
                          const Icon(
                            Icons.thermostat_outlined,
                            color: forest,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Climate zone: ${user.climateZone}',
                              style: const TextStyle(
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
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: SwitchListTile(
                  title: const Text(
                    'Mock API Mode',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: forest,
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
                  activeThumbColor: forest,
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

            const SizedBox(height: 26),
            const Text(
              'ReWear AI',
              style: TextStyle(
                fontSize: 19,
                color: forest,
                fontWeight: FontWeight.bold,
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
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: forest, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontWeight: FontWeight.w500,
                color: AppColors.ink,
              ),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: forest,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------
// PURCHASE CHECK PAGE - FRONTEND
// --------------------------------------------------


class PurchaseCheckPage extends StatefulWidget {
  final ApiClient? apiClient;
  final bool isAuthenticated;

  const PurchaseCheckPage({
    super.key,
    this.apiClient,
    this.isAuthenticated = false,
  });

  @override
  State<PurchaseCheckPage> createState() => _PurchaseCheckPageState();
}

class _PurchaseCheckPageState extends State<PurchaseCheckPage> {
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _priceController = TextEditingController();

  late final ApiClient _apiClient;
  late final bool _ownsApiClient;

  String? selectedCategory;
  String? imageBase64;
  bool isLoading = false;

  PurchaseCheckResult? result;
  String? errorMessage;
  bool usedLocalFallback = false;
  List<PurchaseCheckResult> _savedChecks = [];
  bool _loadingHistory = false;

  @override
  void initState() {
    super.initState();
    if (widget.apiClient != null && widget.isAuthenticated) {
      _apiClient = widget.apiClient!;
      _ownsApiClient = false;
    } else if (widget.apiClient != null && !widget.isAuthenticated) {
      _apiClient = ApiClient(useMock: true);
      _ownsApiClient = true;
    } else {
      _apiClient = ApiClient(useMock: true);
      _ownsApiClient = true;
    }
    if (widget.isAuthenticated && !_apiClient.useMock) {
      _loadSavedChecks();
    }
  }

  Future<void> _loadSavedChecks() async {
    setState(() => _loadingHistory = true);
    try {
      final list = await _apiClient.getPurchaseChecks(limit: 10);
      if (!mounted) return;
      setState(() {
        _savedChecks = list.items;
        _loadingHistory = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingHistory = false);
    }
  }

  Future<void> _openSavedCheck(PurchaseCheckResult summary) async {
    final checkId = summary.id;
    if (checkId == null || checkId.isEmpty) return;
    try {
      final detail = await _apiClient.getPurchaseCheck(checkId);
      if (!mounted) return;
      setState(() {
        result = detail;
        imageBase64 = null;
        errorMessage = null;
        usedLocalFallback = false;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : 'Could not load check detail.';
      AppFeedback.showError(context, msg);
    }
  }

  Future<void> _deleteSavedCheck(PurchaseCheckResult chk) async {
    final checkId = chk.id;
    if (checkId == null || checkId.isEmpty) return;
    try {
      await _apiClient.deletePurchaseCheck(checkId);
      if (!mounted) return;
      setState(() {
        _savedChecks.removeWhere((entry) => entry.id == checkId);
        if (result?.id == checkId) {
          result = null;
        }
      });
      AppFeedback.showSuccess(context, 'Deleted purchase check.');
    } catch (e) {
      if (!mounted) return;
      final msg = e is ApiException ? e.message : 'Could not delete purchase check.';
      AppFeedback.showError(context, msg);
    }
  }

  Future<void> pickPurchaseImage() async {
    final encoded = await pickGarmentImageBase64(context, _picker);
    if (encoded == null || !mounted) return;
    setState(() {
      imageBase64 = encoded;
      result = null;
      errorMessage = null;
    });
  }

  Future<PurchaseCheckResult> _buildLocalFallbackResult({
    required String itemName,
    String? category,
    double? price,
  }) async {
    final wardrobe = await LocalWardrobeStorage.loadWardrobe();
    final matching = wardrobe.where((item) {
      final itemCategory = item['category']?.toString().toLowerCase() ?? '';
      final itemLabel = item['name']?.toString().toLowerCase() ?? '';
      final catMatch = category != null &&
          category.isNotEmpty &&
          itemCategory == category.toLowerCase();
      final nameMatch = itemName.isNotEmpty &&
          (itemLabel.contains(itemName.toLowerCase()) ||
              itemName.toLowerCase().contains(itemLabel));
      return catMatch || nameMatch;
    }).toList();

    final sameCategoryCount = category == null
        ? 0
        : wardrobe
            .where((i) =>
                (i['category']?.toString().toLowerCase() ?? '') ==
                category.toLowerCase())
            .length;
    final redundancy = wardrobe.isEmpty
        ? 0.0
        : (sameCategoryCount >= 3
            ? 80.0
            : sameCategoryCount == 2
                ? 55.0
                : sameCategoryCount == 1
                    ? 30.0
                    : 10.0);
    final compatibility = wardrobe.isEmpty ? 50.0 : (100.0 - redundancy * 0.4);
    final verdict = redundancy >= 70
        ? 'Likely Redundant'
        : (redundancy >= 40 ? 'Consider Carefully' : 'Good Wardrobe Fit');

    final similarNames = matching
        .take(5)
        .map((e) => '${e['name'] ?? 'Item'} (${e['category'] ?? ''})')
        .toList();

    return PurchaseCheckResult(
      redundancyScore: redundancy,
      verdict: verdict,
      compatibilityScore: compatibility,
      explanation: wardrobe.isEmpty
          ? 'Your wardrobe is currently empty. Add existing clothes to compare overlap.'
          : 'Found $sameCategoryCount item(s) in the same category across your ${wardrobe.length} saved wardrobe item(s).',
      similarItems: similarNames,
      recommendation: price != null && price > 0
          ? 'At ₹${price.toStringAsFixed(0)}, wearing this 10 times gives ₹${(price / 10).toStringAsFixed(0)} per wear. Review similar items before buying.'
          : 'Compare this item against your existing wardrobe before purchasing.',
    );
  }

  Future<void> checkPurchase() async {
    final itemName = _nameController.text.trim();
    if (imageBase64 == null && itemName.isEmpty && selectedCategory == null) {
      AppFeedback.showWarning(
        context,
        'Upload a photo or enter an item name/category first.',
      );
      return;
    }

    setState(() {
      isLoading = true;
      result = null;
      errorMessage = null;
      usedLocalFallback = false;
    });

    final parsedPrice = double.tryParse(_priceController.text.trim());

    try {
      if (!widget.isAuthenticated) {
        final fallback = await _buildLocalFallbackResult(
          itemName: itemName,
          category: selectedCategory,
          price: parsedPrice,
        );
        if (!mounted) return;
        setState(() {
          result = fallback;
          usedLocalFallback = true;
          isLoading = false;
        });
        AppFeedback.showSuccess(context, 'Purchase analysis complete.');
        return;
      }

      final PurchaseCheckResult response;
      if (imageBase64 != null && imageBase64!.isNotEmpty) {
        final raw = imageBase64!.contains(',')
            ? imageBase64!.split(',').last
            : imageBase64!;
        response = await _apiClient.analyzePurchase(
          imageBytes: base64Decode(raw),
          itemName: itemName.isEmpty ? null : itemName,
          category: selectedCategory,
          price: parsedPrice,
        );
      } else {
        response = await _apiClient.checkPurchase(
          name: itemName.isEmpty ? null : itemName,
          category: selectedCategory,
          price: parsedPrice,
          fallbackOnMissingRoute: false,
        );
      }

      if (!mounted) return;

      setState(() {
        result = response;
        if (response.id != null && response.id!.isNotEmpty) {
          _savedChecks = [
            response,
            ..._savedChecks.where((entry) => entry.id != response.id),
          ];
        }
        usedLocalFallback = false;
        isLoading = false;
      });
      AppFeedback.showSuccess(context, 'Purchase analysis complete.');
    } on ApiException catch (e) {
      if (e.statusCode == 501 || e.isNetworkError) {
        final fallback = await _buildLocalFallbackResult(
          itemName: itemName,
          category: selectedCategory,
          price: parsedPrice,
        );
        if (!mounted) return;
        setState(() {
          result = fallback;
          usedLocalFallback = true;
          isLoading = false;
        });
        AppFeedback.showInfo(
          context,
          'Generated local wardrobe compatibility comparison.',
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        errorMessage = e.message;
        isLoading = false;
      });
      AppFeedback.showError(context, e.message);
    } catch (_) {
      final fallback = await _buildLocalFallbackResult(
        itemName: itemName,
        category: selectedCategory,
        price: parsedPrice,
      );
      if (!mounted) return;
      setState(() {
        result = fallback;
        usedLocalFallback = true;
        isLoading = false;
      });
      AppFeedback.showInfo(
        context,
        'Generated local wardrobe compatibility comparison.',
      );
    }
  }

  Widget scoreCard(
    String title,
    String value,
    String description,
    IconData icon, {
    double? progress,
    Color? accentColor,
  }) {
    final tint = accentColor ?? forest;
    return EditorialCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: lightGreen,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: tint, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: const TextStyle(
                          color: forest,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        value,
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          color: tint,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                if (progress != null) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    minHeight: 7,
                    borderRadius: BorderRadius.circular(8),
                    backgroundColor: AppColors.sand,
                    color: tint,
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  description,
                  style: const TextStyle(
                    color: AppColors.mutedText,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget buildResults() {
    if (result == null) {
      return const SizedBox.shrink();
    }

    final data = result!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppSectionHeader(
          title: 'Your Purchase Analysis',
          subtitle: 'Comparison against your current wardrobe',
        ),
        if (usedLocalFallback) ...[
          const SizedBox(height: 10),
          const AppStatusBanner(
            kind: FeedbackKind.info,
            message:
                'Local Wardrobe Fallback: Purchase-check API is unavailable. Showing category overlap against your saved wardrobe (not AI image similarity).',
          ),
        ],
        const SizedBox(height: 14),

        scoreCard(
          'Redundancy Score',
          '${data.redundancyScore.toStringAsFixed(0)}%',
          'Higher scores indicate more similarity to clothes you own.',
          Icons.content_copy,
          progress: data.redundancyScore / 100.0,
          accentColor:
              data.redundancyScore >= 70 ? AppColors.warning : forest,
        ),

        scoreCard(
          'Compatibility Score',
          data.id != null && !data.hasCompatibilityScore
              ? 'N/A'
              : '${data.compatibilityScore.toStringAsFixed(0)}%',
          data.id != null && !data.hasCompatibilityScore
              ? 'Outfit compatibility scoring skipped while ML service is disabled.'
              : 'How well this item matches your existing wardrobe.',
          Icons.checkroom,
          progress: data.id != null && !data.hasCompatibilityScore
              ? null
              : data.compatibilityScore / 100.0,
        ),

        scoreCard(
          'Verdict',
          data.verdict,
          'Recommendation based on your existing wardrobe.',
          Icons.lightbulb_outline,
        ),

        if (data.explanation.isNotEmpty) ...[
          const SizedBox(height: 10),
          EditorialCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Explanation',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: forest,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  data.explanation,
                  style: const TextStyle(color: AppColors.ink, fontSize: 13.5),
                ),
              ],
            ),
          ),
        ],

        if (data.matchingItems.isNotEmpty) ...[
          const SizedBox(height: 18),
          const AppSectionHeader(
            title: 'Similar Items in Your Wardrobe',
            subtitle: 'Already in your closet',
          ),
          const SizedBox(height: 10),
          ...data.matchingItems.map(
            (item) => EditorialCard(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  GarmentImage(
                    itemId: item.id,
                    apiClient: _apiClient,
                    imageUrl: item.imageUrl,
                    width: 44,
                    height: 44,
                    borderRadius: 10,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '${item.name} (${item.category})',
                      style: const TextStyle(
                        fontWeight: FontWeight.w500,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ] else if (data.similarItems.isNotEmpty) ...[
          const SizedBox(height: 18),
          const AppSectionHeader(
            title: 'Similar Items in Your Wardrobe',
            subtitle: 'Already in your closet',
          ),
          const SizedBox(height: 10),
          ...data.similarItems.map(
            (item) => EditorialCard(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.checkroom_outlined, color: forest, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      item,
                      style: const TextStyle(
                        fontWeight: FontWeight.w500,
                        color: AppColors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],

        if (data.recommendation.isNotEmpty) ...[
          const SizedBox(height: 14),
          AppStatusBanner(
            kind: FeedbackKind.success,
            title: 'ReWear Recommendation',
            message: data.recommendation,
          ),
        ],
      ],
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _priceController.dispose();
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: cream,
      appBar: AppBar(
        title: const Text('Should I Buy This?'),
        actions: [
          if (imageBase64 != null || result != null)
            IconButton(
              onPressed: isLoading
                  ? null
                  : () {
                      _nameController.clear();
                      _priceController.clear();
                      setState(() {
                        selectedCategory = null;
                        imageBase64 = null;
                        result = null;
                        errorMessage = null;
                        usedLocalFallback = false;
                      });
                    },
              icon: const Icon(Icons.restart_alt),
              tooltip: 'Clear form',
            ),
        ],
      ),
      body: ResponsiveBody(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Before you buy, check your wardrobe.',
                style: TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                  color: forest,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Upload a photo of the item you are considering to avoid duplicates and calculate value per wear.',
                style: TextStyle(color: AppColors.mutedText, fontSize: 13),
              ),
              const SizedBox(height: 18),

              GestureDetector(
                onTap: isLoading ? null : pickPurchaseImage,
                child: Container(
                  height: 220,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: lightGreen,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: AppColors.sage.withValues(alpha: 0.45),
                      width: 1.3,
                    ),
                  ),
                  child: imageBase64 == null &&
                          !(result?.id != null &&
                              (result?.imageUrl?.isNotEmpty ?? false))
                      ? const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.add_photo_alternate_outlined,
                              size: 52,
                              color: forest,
                            ),
                            SizedBox(height: 10),
                            Text(
                              'Upload purchase photo',
                              style: TextStyle(
                                color: forest,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            SizedBox(height: 4),
                            Text(
                              'Camera or gallery (up to 5 MB)',
                              style: TextStyle(
                                color: AppColors.mutedText,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(19),
                              child: imageBase64 != null
                                  ? Image.memory(
                                      base64Decode(imageBase64!),
                                      fit: BoxFit.contain,
                                    )
                                  : GarmentImage(
                                      purchaseCheckId: result!.id,
                                      apiClient: _apiClient,
                                      imageUrl: result!.imageUrl!,
                                      width: double.infinity,
                                      height: 220,
                                      borderRadius: 19,
                                      fit: BoxFit.contain,
                                      iconSize: 44,
                                    ),
                            ),
                            Positioned(
                              bottom: 10,
                              right: 10,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: const Text(
                                  'Tap to change',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 16),

              EditorialCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextField(
                      controller: _nameController,
                      decoration: const InputDecoration(
                        labelText: 'Item name (optional)',
                        hintText: 'e.g. Striped Linen Shirt',
                        prefixIcon: Icon(Icons.label_outline),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: selectedCategory,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Category (optional)',
                            ),
                            items: clothingCategories.map((c) {
                              return DropdownMenuItem(
                                value: c,
                                child: Text(c, overflow: TextOverflow.ellipsis),
                              );
                            }).toList(),
                            onChanged: isLoading
                                ? null
                                : (value) =>
                                    setState(() => selectedCategory = value),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _priceController,
                            keyboardType:
                                const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Price (₹)',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: isLoading ? null : checkPurchase,
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(
                    isLoading ? 'Analysing...' : 'Analyse Purchase',
                  ),
                ),
              ),

              if (isLoading) ...[
                const SizedBox(height: 20),
                const AppLoadingState(
                  message: 'Analysing against your wardrobe...',
                ),
              ],

              if (errorMessage != null) ...[
                const SizedBox(height: 18),
                AppStatusBanner(
                  kind: FeedbackKind.error,
                  message: errorMessage!,
                ),
              ],

              const SizedBox(height: 22),

              buildResults(),

              if (widget.isAuthenticated &&
                  !_apiClient.useMock &&
                  (_loadingHistory || _savedChecks.isNotEmpty)) ...[
                const SizedBox(height: 24),
                const AppSectionHeader(
                  title: 'Recent Purchase Checks',
                  subtitle: 'Saved analyses from your account',
                ),
                const SizedBox(height: 10),
                if (_loadingHistory)
                  const Center(child: CircularProgressIndicator(color: forest))
                else
                  ..._savedChecks.map((chk) {
                    return EditorialCard(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          GarmentImage(
                            purchaseCheckId: chk.id,
                            apiClient: _apiClient,
                            imageUrl: chk.imageUrl ?? '',
                            width: 48,
                            height: 48,
                            borderRadius: 10,
                            iconSize: 22,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: InkWell(
                              onTap: () => _openSavedCheck(chk),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    chk.itemName ?? 'Prospective Item',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: forest,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${chk.verdict} • ${chk.redundancyScore.toStringAsFixed(0)}% redundancy',
                                    style: const TextStyle(
                                      color: AppColors.mutedText,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => _deleteSavedCheck(chk),
                            tooltip: 'Delete purchase check',
                            icon: const Icon(
                              Icons.delete_outline,
                              color: AppColors.danger,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
Widget _impactCard(IconData icon, String value, String label) {
  return Container(
    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 5),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      children: [
        Icon(icon, color: forest, size: 23),
        const SizedBox(height: 8),
        Text(
          value,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: forest,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 10),
        ),
      ],
    ),
  );
}

class _OutfitPlannerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> clothes;
  final String initialOccasion;
  final Future<void> Function(
    String title,
    String occasion,
    String season,
    List<String> selectedIds,
  ) onSave;

  const _OutfitPlannerSheet({
    required this.clothes,
    required this.initialOccasion,
    required this.onSave,
  });

  @override
  State<_OutfitPlannerSheet> createState() => _OutfitPlannerSheetState();
}

class _OutfitPlannerSheetState extends State<_OutfitPlannerSheet> {
  final TextEditingController _nameController = TextEditingController();
  final Set<String> _selectedIds = <String>{};
  late String _occasion;
  String _season = 'All-Season';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _occasion = widget.initialOccasion;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Plan Custom Outfit',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: forest,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Outfit name',
                hintText: 'e.g. Friday Campus Look',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _occasion,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Occasion',
                      border: OutlineInputBorder(),
                    ),
                    items: ['Casual', 'College', 'Party', 'Work']
                        .map((o) => DropdownMenuItem(value: o, child: Text(o)))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _occasion = v);
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _season,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Season',
                      border: OutlineInputBorder(),
                    ),
                    items: ['All-Season', 'Summer', 'Winter', 'Rainy']
                        .map(
                          (s) => DropdownMenuItem(
                            value: s,
                            child: Text(s, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _season = v);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            const Text(
              'Select clothing items',
              style: TextStyle(
                color: forest,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView(
                shrinkWrap: true,
                children: widget.clothes.map((item) {
                  final id = item['id']?.toString() ?? '';
                  final checked = _selectedIds.contains(id);
                  return CheckboxListTile(
                    dense: true,
                    value: checked,
                    activeColor: forest,
                    title: Text(item['name']?.toString() ?? 'Item'),
                    subtitle: Text(item['category']?.toString() ?? ''),
                    onChanged: id.isEmpty
                        ? null
                        : (val) {
                            setState(() {
                              if (val == true) {
                                _selectedIds.add(id);
                              } else {
                                _selectedIds.remove(id);
                              }
                            });
                          },
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving
                    ? null
                    : () async {
                        final title = _nameController.text.trim();
                        if (title.isEmpty || _selectedIds.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Enter an outfit name and select at least one item.',
                              ),
                            ),
                          );
                          return;
                        }
                        setState(() => _saving = true);
                        await widget.onSave(
                          title,
                          _occasion,
                          _season,
                          _selectedIds.toList(),
                        );
                        if (context.mounted) {
                          Navigator.pop(context);
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: forest,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.all(14),
                ),
                child: const Text('Save Planned Outfit'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClothingFormSheet extends StatefulWidget {
  final bool isEdit;
  final Map<String, dynamic> original;
  final ApiClient? apiClient;
  final bool canUseRemoteVision;
  final bool autoAnalyzeOnOpen;
  final Future<void> Function()? onSessionExpired;
  final Map<String, String> colorSwatches;
  final List<String> seasonOptions;
  final Future<String?> Function() onPickImage;
  final Color Function(String) colorFromHex;
  final Future<void> Function(Map<String, dynamic> payload) onSubmit;

  const _ClothingFormSheet({
    required this.isEdit,
    required this.original,
    this.apiClient,
    this.canUseRemoteVision = false,
    this.autoAnalyzeOnOpen = false,
    this.onSessionExpired,
    required this.colorSwatches,
    required this.seasonOptions,
    required this.onPickImage,
    required this.colorFromHex,
    required this.onSubmit,
  });

  @override
  State<_ClothingFormSheet> createState() => _ClothingFormSheetState();
}

class _ClothingFormSheetState extends State<_ClothingFormSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _priceController;
  late final TextEditingController _subcategoryController;
  late final TextEditingController _brandController;
  late final TextEditingController _sizeController;
  late final TextEditingController _materialController;

  late String _category;
  late String _imageBase64;
  late String _selectedColorName;
  late String _dominantHex;
  late String _season;
  late bool _needsReview;
  bool _isPickingImage = false;
  bool _isSaving = false;

  ClothingItemEmbeddingStatus? _embeddingStatus;
  bool _loadingEmbeddingStatus = false;
  bool _isAnalyzing = false;
  WardrobeImageAnalysisResult? _analysisResult;
  String? _visionError;

  String get _itemId => widget.original['id']?.toString() ?? '';

  bool get _hasRemoteItem =>
      widget.isEdit &&
      widget.canUseRemoteVision &&
      widget.apiClient != null &&
      _itemId.isNotEmpty &&
      !_itemId.startsWith('wardrobe_');

  @override
  void initState() {
    super.initState();
    final orig = widget.original;
    _nameController = TextEditingController(
      text: orig['name']?.toString() ?? '',
    );
    _priceController = TextEditingController(
      text: widget.isEdit ? (orig['price'] ?? 0).toString() : '',
    );
    _subcategoryController = TextEditingController(
      text: orig['subcategory']?.toString() ?? '',
    );
    _brandController = TextEditingController(
      text: orig['brand']?.toString() ?? '',
    );
    _sizeController = TextEditingController(
      text: orig['size']?.toString() ?? '',
    );
    _materialController = TextEditingController(
      text: orig['material']?.toString() ?? '',
    );

    final rawCategory = orig['category']?.toString() ?? '';
    _category = clothingCategories.contains(rawCategory)
        ? rawCategory
        : clothingCategories.first;
    _imageBase64 = orig['imageBase64']?.toString() ?? '';
    _selectedColorName =
        orig['color']?.toString().trim().isNotEmpty == true
            ? orig['color'].toString()
            : 'Beige';
    _dominantHex = orig['dominantHexCode']?.toString().isNotEmpty == true
        ? orig['dominantHexCode'].toString()
        : (widget.colorSwatches[_selectedColorName] ?? '#E9DFCF');
    _season = widget.seasonOptions.contains(orig['season']?.toString())
        ? orig['season'].toString()
        : widget.seasonOptions.first;
    _needsReview = orig['isUncertain'] == true ||
        rawCategory.toLowerCase() == 'uncertain';

    if (_hasRemoteItem) {
      _loadEmbeddingStatus();
      if (widget.autoAnalyzeOnOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _analyzeStoredImage();
        });
      }
    }
  }

  String _formatVisionError(Object error) {
    if (error is ApiException) {
      switch (error.statusCode) {
        case 401:
        case 403:
          return 'Session expired or unauthorized (${error.statusCode}): ${error.message}';
        case 404:
          return '${error.message}. Upload a garment photo before analyzing.';
        case 422:
          return 'Invalid analysis options: ${error.message}';
        case 429:
          return 'Rate limit exceeded: ${error.message}';
        case 503:
          return 'Vision service unavailable: ${error.message}';
        default:
          return error.message;
      }
    }
    return error.toString();
  }

  Future<void> _loadEmbeddingStatus() async {
    final client = widget.apiClient;
    if (client == null || !_hasRemoteItem) return;

    setState(() {
      _loadingEmbeddingStatus = true;
    });
    try {
      final status = await client.getWardrobeItemEmbeddingStatus(_itemId);
      if (!mounted) return;
      setState(() {
        _embeddingStatus = status;
        _loadingEmbeddingStatus = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingEmbeddingStatus = false;
        _visionError = _formatVisionError(e);
      });
      if (e.isUnauthorized && widget.onSessionExpired != null) {
        await widget.onSessionExpired!();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingEmbeddingStatus = false;
        _visionError = _formatVisionError(e);
      });
    }
  }

  Future<void> _analyzeStoredImage() async {
    final client = widget.apiClient;
    if (client == null || !_hasRemoteItem || _isAnalyzing) return;

    setState(() {
      _isAnalyzing = true;
      _visionError = null;
    });

    try {
      final analysis = await client.analyzeWardrobeItem(
        _itemId,
        options: const WardrobeImageAnalyzeRequest(
          applySuggestions: false,
          includeEmbedding: true,
        ),
      );
      if (!mounted) return;
      setState(() {
        _analysisResult = analysis;
        if (analysis.embeddingPersisted && analysis.embeddingRecord != null) {
          _embeddingStatus = ClothingItemEmbeddingStatus(
            itemId: _itemId,
            exists: true,
            modelVersion: analysis.embeddingRecord!.modelVersion,
            embeddingDim: analysis.embeddingRecord!.embeddingDim,
            extractedAt: analysis.embeddingRecord!.extractedAt,
          );
        }
        _isAnalyzing = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isAnalyzing = false;
        _visionError = _formatVisionError(e);
      });
      if (e.isUnauthorized && widget.onSessionExpired != null) {
        await widget.onSessionExpired!();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAnalyzing = false;
        _visionError = _formatVisionError(e);
      });
    }
  }

  void _applyAnalysisSuggestions(WardrobeImageAnalysisResult analysis) {
    setState(() {
      if (clothingCategories.contains(analysis.category)) {
        _category = analysis.category;
      }
      final suggestedColor = analysis.color?.trim() ?? '';
      if (suggestedColor.isNotEmpty) {
        final matchedSwatch = widget.colorSwatches.keys.firstWhere(
          (k) => k.toLowerCase() == suggestedColor.toLowerCase(),
          orElse: () => _selectedColorName,
        );
        _selectedColorName = matchedSwatch;
        if (analysis.dominantHexCodes.isNotEmpty) {
          _dominantHex = analysis.dominantHexCodes.first;
        } else if (widget.colorSwatches.containsKey(matchedSwatch)) {
          _dominantHex = widget.colorSwatches[matchedSwatch]!;
        }
      } else if (analysis.dominantHexCodes.isNotEmpty) {
        _dominantHex = analysis.dominantHexCodes.first;
      }
      _needsReview = analysis.isUncertain;
    });
    AppFeedback.showSuccess(
      context,
      'Applied AI category & color suggestions. Save changes to persist.',
    );
  }

  Widget _buildVisionAndEmbeddingSection() {
    if (!widget.isEdit) return const SizedBox.shrink();

    final status = _embeddingStatus;
    final statusLabel = _loadingEmbeddingStatus
        ? 'Checking visual embedding...'
        : (!_hasRemoteItem
            ? 'Save & sync item while signed in to analyze image and store embedding.'
            : (status == null
                ? 'Embedding status unavailable'
                : (status.exists
                    ? 'Embedding ready • ${status.modelVersion} (${status.embeddingDim ?? 2048}d)'
                    : 'No embedding stored (${status.modelVersion})')));

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                status?.exists == true
                    ? Icons.verified_outlined
                    : Icons.hub_outlined,
                size: 18,
                color: status?.exists == true ? forest : AppColors.mutedText,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: status?.exists == true ? forest : AppColors.ink,
                  ),
                ),
              ),
              if (_hasRemoteItem)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Refresh embedding status',
                  onPressed: _loadingEmbeddingStatus ? null : _loadEmbeddingStatus,
                  icon: const Icon(Icons.refresh, size: 18, color: forest),
                ),
            ],
          ),
          if (_hasRemoteItem) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _isAnalyzing ? null : _analyzeStoredImage,
              icon: _isAnalyzing
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: forest,
                      ),
                    )
                  : const Icon(Icons.auto_awesome, size: 17),
              label: Text(_isAnalyzing ? 'Analyzing Image...' : 'Analyze Image'),
            ),
          ],
          if (_visionError != null) ...[
            const SizedBox(height: 8),
            AppStatusBanner(
              kind: FeedbackKind.error,
              message: _visionError!,
            ),
          ],
          if (_analysisResult != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: lightGreen.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'AI Analysis: ${_analysisResult!.category}'
                    '${_analysisResult!.predictedCategory.isNotEmpty && _analysisResult!.predictedCategory != _analysisResult!.category ? ' (${_analysisResult!.predictedCategory})' : ''}'
                    ' • ${(_analysisResult!.confidence * 100).round()}%',
                    style: const TextStyle(
                      color: forest,
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Backbone: ${_analysisResult!.backbone} • '
                    '${_analysisResult!.embeddingPersisted ? 'Embedding saved' : 'Preview only'}',
                    style: const TextStyle(
                      color: AppColors.mutedText,
                      fontSize: 11.5,
                    ),
                  ),
                  if (_analysisResult!.colorPaletteNames.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: _analysisResult!.colorPaletteNames
                          .map(
                            (colorName) => Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: Text(
                                colorName,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: AppColors.ink,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () =>
                          _applyAnalysisSuggestions(_analysisResult!),
                      child: const Text('Apply Suggestions'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _priceController.dispose();
    _subcategoryController.dispose();
    _brandController.dispose();
    _sizeController.dispose();
    _materialController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    setState(() => _isPickingImage = true);
    final image = await widget.onPickImage();
    if (!mounted) return;
    setState(() {
      if (image != null) _imageBase64 = image;
      _isPickingImage = false;
    });
  }

  Widget _buildImagePreview() {
    final existingImageUrl =
        widget.original['imageUrl']?.toString() ??
        widget.original['image_url']?.toString() ??
        '';
    final hasImage = _imageBase64.isNotEmpty || existingImageUrl.isNotEmpty;
    final Widget content = hasImage
        ? GarmentImage(
            itemId: widget.original['id']?.toString(),
            apiClient: widget.apiClient,
            imageBase64: _imageBase64,
            imageUrl: existingImageUrl,
            width: double.infinity,
            height: 150,
            borderRadius: 16,
            iconSize: 40,
          )
        : const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.add_a_photo_outlined,
                color: forest,
                size: 38,
              ),
              SizedBox(height: 8),
              Text(
                'Upload clothing photo',
                style: TextStyle(color: forest),
              ),
            ],
          );

    return Container(
      height: 150,
      width: double.infinity,
      decoration: BoxDecoration(
        color: lightGreen,
        borderRadius: BorderRadius.circular(16),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Center(child: content),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.isEdit ? 'Edit & Review Clothing' : 'Add to Your Wardrobe',
              style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.bold,
                color: forest,
              ),
            ),
            if (_needsReview) ...[
              const SizedBox(height: 12),
              const AppStatusBanner(
                kind: FeedbackKind.warning,
                message:
                    'AI attribute prediction is uncertain. Please review and confirm the category and color.',
              ),
            ],
            const SizedBox(height: 16),
            GestureDetector(
              onTap: _isPickingImage ? null : _pickImage,
              child: _buildImagePreview(),
            ),
            _buildVisionAndEmbeddingSection(),
            const SizedBox(height: 14),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Clothing name',
                hintText: 'e.g. White Shirt',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _priceController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Price (₹)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: _season,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Season',
                      border: OutlineInputBorder(),
                    ),
                    items: widget.seasonOptions.map((value) {
                      return DropdownMenuItem(
                        value: value,
                        child: Text(
                          value,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    }).toList(),
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _season = value);
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(
                labelText: 'Category',
                border: OutlineInputBorder(),
              ),
              items: clothingCategories.map((value) {
                return DropdownMenuItem(
                  value: value,
                  child: Text(value),
                );
              }).toList(),
              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    _category = value;
                    _needsReview = false;
                  });
                }
              },
            ),
            const SizedBox(height: 14),
            const Text(
              'Primary Color',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: forest,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: widget.colorSwatches.entries.map((entry) {
                final isSelected = _selectedColorName == entry.key;
                return ChoiceChip(
                  avatar: CircleAvatar(
                    backgroundColor: widget.colorFromHex(entry.value),
                    radius: 8,
                  ),
                  label: Text(entry.key),
                  selected: isSelected,
                  selectedColor: beige,
                  onSelected: (_) {
                    setState(() {
                      _selectedColorName = entry.key;
                      _dominantHex = entry.value;
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text(
                'More Details & AI Review',
                style: TextStyle(
                  color: forest,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              children: [
                const SizedBox(height: 6),
                TextField(
                  controller: _subcategoryController,
                  decoration: const InputDecoration(
                    labelText: 'Subcategory (e.g. T-Shirt, Jeans)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _brandController,
                        decoration: const InputDecoration(
                          labelText: 'Brand',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _sizeController,
                        decoration: const InputDecoration(
                          labelText: 'Size',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _materialController,
                  decoration: const InputDecoration(
                    labelText: 'Material (e.g. Cotton, Linen)',
                    border: OutlineInputBorder(),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Flag for attribute review',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: _needsReview,
                  activeThumbColor: forest,
                  onChanged: (value) {
                    setState(() => _needsReview = value);
                  },
                ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _isSaving
                    ? null
                    : () async {
                        final name = _nameController.text.trim();
                        final rawPrice = _priceController.text.trim();
                        final parsedPrice =
                            rawPrice.isEmpty ? 0.0 : double.tryParse(rawPrice);

                        if (name.isEmpty ||
                            parsedPrice == null ||
                            parsedPrice < 0) {
                          AppFeedback.showWarning(
                            context,
                            'Enter a valid name and price.',
                          );
                          return;
                        }

                        setState(() => _isSaving = true);

                        final sub = _subcategoryController.text.trim();
                        final brand = _brandController.text.trim();
                        final size = _sizeController.text.trim();
                        final material = _materialController.text.trim();

                        final payload = <String, dynamic>{
                          ...widget.original,
                          'name': name,
                          'category': _category,
                          'color': _selectedColorName,
                          'season': _season,
                          'subcategory': sub.isEmpty ? null : sub,
                          'brand': brand.isEmpty ? null : brand,
                          'size': size.isEmpty ? null : size,
                          'material': material.isEmpty ? null : material,
                          'price': parsedPrice,
                          'purchase_price': parsedPrice,
                          'wearCount':
                              (widget.original['wearCount'] as num?)?.toInt() ??
                                  0,
                          'imageBase64': _imageBase64,
                          'dominantHexCode': _dominantHex,
                          'dominant_hex_codes': [_dominantHex],
                          'isUncertain': _needsReview,
                        };

                        Navigator.pop(context);
                        await widget.onSubmit(payload);
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: forest,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.all(15),
                ),
                child: Text(
                  widget.isEdit ? 'Save Changes' : 'Save Clothing Item',
                ),
              ),
            ),
          ],
        ),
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
                  color: forest,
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
                  labelText: 'Climate Zone (optional)',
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
                  color: forest,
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