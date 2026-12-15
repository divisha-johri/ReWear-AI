import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/style_preference.dart';
import '../models/wear_log.dart';

/// Result of logging one or more items as worn for a given day.
class WearLogBatchResult {
  final List<Map<String, dynamic>> wardrobe;
  final List<String> wornTodayIds;
  final List<String> newlyLoggedIds;
  final int newlyLoggedCount;
  final int reusedItemsCount;

  const WearLogBatchResult({
    required this.wardrobe,
    required this.wornTodayIds,
    this.newlyLoggedIds = const [],
    required this.newlyLoggedCount,
    required this.reusedItemsCount,
  });
}

/// Shared SharedPreferences persistence helper for wardrobe and daily wear logs.
class LocalWardrobeStorage {
  LocalWardrobeStorage._();

  static const String wardrobeKey = 'wardrobe_clothes';
  static const String reusedItemsKey = 'reused_items';
  static const String favoriteOutfitsKey = 'favorite_outfits';
  static const String plannedOutfitsKey = 'planned_outfits';
  static const String wornItemsPrefix = 'worn_items_';
  static const String genderPreferenceKey = 'user_style_gender_preference';
  static const String wornLookbooksPrefix = 'worn_lookbooks_';

  /// Formats a [DateTime] into the daily storage key `worn_items_YYYY-MM-DD`.
  static String dailyWearKey([DateTime? date]) {
    final target = date ?? DateTime.now();
    final formatted =
        '${target.year}-${target.month.toString().padLeft(2, '0')}-${target.day.toString().padLeft(2, '0')}';
    return '$wornItemsPrefix$formatted';
  }

  static String dailyLookbookKey([DateTime? date]) {
    final target = date ?? DateTime.now();
    final formatted =
        '${target.year}-${target.month.toString().padLeft(2, '0')}-${target.day.toString().padLeft(2, '0')}';
    return '$wornLookbooksPrefix$formatted';
  }

  /// Clears all user-scoped cached wardrobe, outfit, wear-log, and preference
  /// entries on logout or account switch so two accounts never bleed state.
  static Future<void> clearAllUserState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(wardrobeKey);
    await prefs.remove(reusedItemsKey);
    await prefs.remove(favoriteOutfitsKey);
    await prefs.remove(plannedOutfitsKey);
    await prefs.remove(genderPreferenceKey);
    final keysToRemove = prefs
        .getKeys()
        .where(
          (k) =>
              k.startsWith(wornItemsPrefix) ||
              k.startsWith(wornLookbooksPrefix),
        )
        .toList();
    for (final key in keysToRemove) {
      await prefs.remove(key);
    }
  }

  /// Loads wardrobe items and backfills missing `id` values once if needed.
  static Future<List<Map<String, dynamic>>> loadWardrobe() async {
    final prefs = await SharedPreferences.getInstance();
    final savedClothes = prefs.getString(wardrobeKey);
    if (savedClothes == null || savedClothes.isEmpty) {
      return <Map<String, dynamic>>[];
    }

    late final List<dynamic> decoded;
    try {
      final raw = jsonDecode(savedClothes);
      if (raw is! List) return <Map<String, dynamic>>[];
      decoded = raw;
    } catch (_) {
      return <Map<String, dynamic>>[];
    }

    final items = decoded
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();

    var changed = false;
    for (var index = 0; index < items.length; index++) {
      final id = items[index]['id']?.toString();
      if (id == null || id.isEmpty) {
        items[index]['id'] =
            'wardrobe_${DateTime.now().microsecondsSinceEpoch}_$index';
        changed = true;
      }
    }

    if (changed) {
      await prefs.setString(wardrobeKey, jsonEncode(items));
    }

    return items;
  }

  /// Persists the full wardrobe list and optionally the cumulative reused count.
  static Future<void> saveWardrobe(
    List<Map<String, dynamic>> clothes, {
    int? reusedItems,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(wardrobeKey, jsonEncode(clothes));
    if (reusedItems != null) {
      await prefs.setInt(reusedItemsKey, reusedItems);
    }
  }

  static Future<int> loadReusedItemsCount() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(reusedItemsKey) ?? 0;
  }

  static Future<List<String>> loadWornIdsForDate([DateTime? date]) async {
    final prefs = await SharedPreferences.getInstance();
    return List<String>.from(prefs.getStringList(dailyWearKey(date)) ?? []);
  }

  static Future<Map<String, List<String>>> loadAllDailyLogs() async {
    final prefs = await SharedPreferences.getInstance();
    final logs = <String, List<String>>{};
    for (final key in prefs.getKeys()) {
      if (key.startsWith(wornItemsPrefix)) {
        final date = key.substring(wornItemsPrefix.length);
        final savedIds = prefs.getStringList(key);
        if (savedIds != null) {
          logs[date] = List<String>.from(savedIds);
        }
      }
    }
    return logs;
  }

  /// Synchronizes `GET /wear-logs` entries from the backend into local daily
  /// `worn_items_YYYY-MM-DD` keys and returns the resolved total wear count.
  static Future<int> syncDailyLogsFromWearLogs(
    List<WearLogEntry> wearLogs, {
    List<Map<String, dynamic>>? wardrobeItems,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final byDate = <String, Set<String>>{};

    for (final log in wearLogs) {
      final itemId = log.clothingItemId?.trim() ?? '';
      if (itemId.isEmpty) continue;
      final localDate = log.wornAt.toLocal();
      final key = dailyWearKey(localDate);
      byDate.putIfAbsent(key, () => <String>{}).add(itemId);
    }

    for (final entry in byDate.entries) {
      final existing = Set<String>.from(prefs.getStringList(entry.key) ?? []);
      existing.addAll(entry.value);
      await prefs.setStringList(entry.key, existing.toList());
    }

    final wardrobeCountSum = (wardrobeItems ?? const <Map<String, dynamic>>[])
        .fold<int>(
          0,
          (sum, item) =>
              sum +
              ((item['wearCount'] ?? item['wear_count'] ?? 0) as num).toInt(),
        );
    final resolvedTotal = wearLogs.length > wardrobeCountSum
        ? wearLogs.length
        : wardrobeCountSum;
    await prefs.setInt(reusedItemsKey, resolvedTotal);
    return resolvedTotal;
  }

  /// Marks [itemIds] as worn today, preventing duplicate same-day entries and
  /// keeping `wearCount`, `worn_items_YYYY-MM-DD`, and `reused_items` in sync.
  static Future<WearLogBatchResult> logItemsWornToday(
    List<String> itemIds, {
    DateTime? date,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final key = dailyWearKey(date);
    final wardrobe = await loadWardrobe();
    final wornToday = List<String>.from(prefs.getStringList(key) ?? []);
    final newlyLoggedIds = <String>[];
    var reusedCount = prefs.getInt(reusedItemsKey) ?? 0;

    for (final rawId in itemIds) {
      final id = rawId.trim();
      if (id.isEmpty || wornToday.contains(id)) continue;

      final index = wardrobe.indexWhere(
        (item) => item['id']?.toString() == id,
      );
      if (index == -1) continue;

      final currentCount =
          ((wardrobe[index]['wearCount'] ?? wardrobe[index]['wear_count'] ?? 0)
                  as num)
              .toInt();
      final newCount = currentCount + 1;
      wardrobe[index] = {
        ...wardrobe[index],
        'wearCount': newCount,
        'wear_count': newCount,
      };
      wornToday.add(id);
      newlyLoggedIds.add(id);
    }

    if (newlyLoggedIds.isNotEmpty) {
      reusedCount += newlyLoggedIds.length;
      await prefs.setStringList(key, wornToday);
      await prefs.setString(wardrobeKey, jsonEncode(wardrobe));
      await prefs.setInt(reusedItemsKey, reusedCount);
    }

    return WearLogBatchResult(
      wardrobe: wardrobe,
      wornTodayIds: wornToday,
      newlyLoggedIds: newlyLoggedIds,
      newlyLoggedCount: newlyLoggedIds.length,
      reusedItemsCount: reusedCount,
    );
  }

  static Future<List<String>> loadFavoriteOutfits() async {
    final prefs = await SharedPreferences.getInstance();
    return List<String>.from(prefs.getStringList(favoriteOutfitsKey) ?? []);
  }

  static Future<void> saveFavoriteOutfits(List<String> favorites) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(favoriteOutfitsKey, favorites);
  }

  static Future<List<Map<String, dynamic>>> loadPlannedOutfits() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(plannedOutfitsKey);
    if (raw == null || raw.isEmpty) return <Map<String, dynamic>>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <Map<String, dynamic>>[];
      return decoded
          .whereType<Map>()
          .map((entry) => Map<String, dynamic>.from(entry))
          .toList();
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }

  static Future<void> savePlannedOutfits(
    List<Map<String, dynamic>> outfits,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(plannedOutfitsKey, jsonEncode(outfits));
  }

  static Future<StyleGenderPreference?> loadGenderPreference() async {
    final prefs = await SharedPreferences.getInstance();
    return StyleGenderPreference.fromStorage(
      prefs.getString(genderPreferenceKey),
    );
  }

  static Future<void> saveGenderPreference(
    StyleGenderPreference preference,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(genderPreferenceKey, preference.storageValue);
  }

  static Future<void> clearGenderPreference() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(genderPreferenceKey);
  }

  static Future<List<String>> loadWornLookbooksForDate([DateTime? date]) async {
    final prefs = await SharedPreferences.getInstance();
    return List<String>.from(prefs.getStringList(dailyLookbookKey(date)) ?? []);
  }

  /// Records a curated lookbook outfit as worn today; returns false if already logged today.
  static Future<bool> logLookbookOutfitWornToday(
    String outfitId, {
    DateTime? date,
  }) async {
    final id = outfitId.trim();
    if (id.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    final key = dailyLookbookKey(date);
    final wornToday = List<String>.from(prefs.getStringList(key) ?? []);
    if (wornToday.contains(id)) {
      return false;
    }
    wornToday.add(id);
    await prefs.setStringList(key, wornToday);
    final reusedCount = (prefs.getInt(reusedItemsKey) ?? 0) + 1;
    await prefs.setInt(reusedItemsKey, reusedCount);
    return true;
  }
}
