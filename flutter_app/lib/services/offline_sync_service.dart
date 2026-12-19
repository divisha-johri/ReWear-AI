import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/clothing_item.dart';
import '../models/offline_sync_operation.dart';
import '../models/outfit.dart';
import 'api_client.dart';
import 'local_wardrobe_storage.dart';

/// Persistent offline mutation queue with idempotent coalescing, dependency
/// ID resolution, retry accounting, conflict tracking, and session-safe sync.
class OfflineSyncService {
  final DateTime Function() _clock;
  Future<SyncRunReport>? _activeSync;

  OfflineSyncService({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static final OfflineSyncService instance = OfflineSyncService();

  static const int maxTrackedRetries = 10;

  static bool isTemporaryLocalId(String? id) {
    if (id == null || id.isEmpty) return true;
    return id.startsWith('wardrobe_') ||
        id.startsWith('local_') ||
        id.startsWith('wearlog_');
  }

  /// Returns `true` when [error] represents a connectivity, timeout, rate-limit,
  /// or temporary server outage where keeping and retrying the operation is safe.
  static bool isTransientFailure(Object error) {
    if (error is ApiException) {
      if (error.isUnauthorized) return false;
      return error.isNetworkError ||
          error.isTimeout ||
          error.isRateLimited ||
          error.statusCode == 0 ||
          error.statusCode >= 500;
    }
    return error is TimeoutException;
  }

  /// Computes a capped exponential backoff duration for display/scheduling.
  static Duration backoffDelayForRetry(int retryCount) {
    final exponent = math.max(0, math.min(retryCount - 1, 6));
    return Duration(seconds: math.min(300, 2 * (1 << exponent)));
  }

  DateTime _nowUtc() => _clock().toUtc();

  Future<String> _nextOperationId() async {
    final prefs = await SharedPreferences.getInstance();
    final nextSeq = (prefs.getInt(LocalWardrobeStorage.offlineSyncSeqKey) ?? 0) + 1;
    await prefs.setInt(LocalWardrobeStorage.offlineSyncSeqKey, nextSeq);
    return 'op_${_nowUtc().microsecondsSinceEpoch}_$nextSeq';
  }

  Future<List<OfflineSyncOperation>> loadQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(LocalWardrobeStorage.offlineSyncQueueKey);
    if (raw == null || raw.isEmpty) {
      return <OfflineSyncOperation>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <OfflineSyncOperation>[];
      return decoded
          .whereType<Map>()
          .map(
            (entry) =>
                OfflineSyncOperation.fromJson(Map<String, dynamic>.from(entry)),
          )
          .toList();
    } catch (_) {
      return <OfflineSyncOperation>[];
    }
  }

  Future<void> _saveQueue(List<OfflineSyncOperation> queue) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      LocalWardrobeStorage.offlineSyncQueueKey,
      jsonEncode(queue.map((op) => op.toJson()).toList()),
    );
  }

  Future<Map<String, String>> loadIdMap() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(LocalWardrobeStorage.offlineSyncIdMapKey);
    if (raw == null || raw.isEmpty) {
      return <String, String>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      return decoded.map(
        (key, value) => MapEntry(key.toString(), value.toString()),
      );
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<void> _saveIdMap(Map<String, String> idMap) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      LocalWardrobeStorage.offlineSyncIdMapKey,
      jsonEncode(idMap),
    );
  }

  Future<List<SyncConflict>> loadConflicts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(LocalWardrobeStorage.offlineSyncConflictsKey);
    if (raw == null || raw.isEmpty) {
      return <SyncConflict>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <SyncConflict>[];
      return decoded
          .whereType<Map>()
          .map(
            (entry) => SyncConflict.fromJson(Map<String, dynamic>.from(entry)),
          )
          .toList();
    } catch (_) {
      return <SyncConflict>[];
    }
  }

  Future<void> _saveConflicts(List<SyncConflict> conflicts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      LocalWardrobeStorage.offlineSyncConflictsKey,
      jsonEncode(conflicts.map((entry) => entry.toJson()).toList()),
    );
  }

  Future<void> clearConflicts() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(LocalWardrobeStorage.offlineSyncConflictsKey);
  }

  Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(LocalWardrobeStorage.offlineSyncQueueKey);
    await prefs.remove(LocalWardrobeStorage.offlineSyncIdMapKey);
    await prefs.remove(LocalWardrobeStorage.offlineSyncConflictsKey);
    await prefs.remove(LocalWardrobeStorage.offlineSyncSeqKey);
  }

  Future<int> pendingCount() async {
    final queue = await loadQueue();
    return queue.where((op) => op.status == SyncOperationStatus.pending).length;
  }

  Future<List<OfflineSyncOperation>> loadFailedOperations() async {
    final queue = await loadQueue();
    return queue.where((op) => op.status == SyncOperationStatus.failed).toList();
  }

  Future<int> failedCount() async {
    final queue = await loadQueue();
    return queue.where((op) => op.status == SyncOperationStatus.failed).length;
  }

  /// Re-queues all retry-exhausted operations for another bounded retry cycle.
  Future<int> retryFailedOperations() async {
    final queue = await loadQueue();
    var resetCount = 0;
    final now = _nowUtc();
    for (var i = 0; i < queue.length; i++) {
      if (queue[i].status == SyncOperationStatus.failed) {
        queue[i] = queue[i].copyWith(
          status: SyncOperationStatus.pending,
          retryCount: 0,
          clearNextRetryAt: true,
          clearLastStatusCode: true,
          clearLastError: true,
          updatedAt: now,
        );
        resetCount++;
      }
    }
    if (resetCount > 0) {
      await _saveQueue(queue);
    }
    return resetCount;
  }

  Future<void> clearFailedOperation(String operationId) async {
    final queue = await loadQueue();
    final before = queue.length;
    queue.removeWhere(
      (op) =>
          op.operationId == operationId &&
          op.status == SyncOperationStatus.failed,
    );
    if (queue.length != before) {
      await _saveQueue(queue);
    }
  }

  Future<void> clearFailedOperations() async {
    final queue = await loadQueue();
    final before = queue.length;
    queue.removeWhere((op) => op.status == SyncOperationStatus.failed);
    if (queue.length != before) {
      await _saveQueue(queue);
    }
  }

  String _resolveWithMap(String id, Map<String, String> idMap) {
    var current = id;
    final visited = <String>{};
    while (idMap.containsKey(current) && !visited.contains(current)) {
      visited.add(current);
      current = idMap[current]!;
    }
    return current;
  }

  /// Resolves a possibly temporary local ID using any already-synced server mapping.
  Future<String> resolveId(String id) async {
    final idMap = await loadIdMap();
    return _resolveWithMap(id, idMap);
  }

  // ---------------------------------------------------------------------------
  // Enqueueing & coalescing
  // ---------------------------------------------------------------------------

  Future<OfflineSyncOperation> enqueueWardrobeCreate(ClothingItem item) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final targetId = _resolveWithMap(item.id, idMap);
    final now = _nowUtc();

    final payload = <String, dynamic>{
      ...item.toJson(),
      'id': targetId,
      if (item.imageUrl.isNotEmpty) 'image_url': item.imageUrl,
      if (item.imageBase64.isNotEmpty) 'image_base64': item.imageBase64,
    };

    final existingIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.create &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == item.id || op.localId == targetId),
    );
    if (existingIdx != -1) {
      final updated = queue[existingIdx].copyWith(
        payload: payload,
        clearNextRetryAt: true,
        updatedAt: now,
      );
      queue[existingIdx] = updated;
      await _saveQueue(queue);
      return updated;
    }

    final op = OfflineSyncOperation(
      operationId: await _nextOperationId(),
      entityType: SyncEntityType.wardrobeItem,
      action: SyncOperationAction.create,
      localId: targetId,
      payload: payload,
      dedupKey: 'wardrobe:create:$targetId',
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  Future<OfflineSyncOperation?> enqueueWardrobeUpdate(
    String itemId,
    Map<String, dynamic> updates, {
    String? imageBase64,
    bool alreadyUpdatedFieldsOnServer = false,
  }) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final targetId = _resolveWithMap(itemId, idMap);
    final now = _nowUtc();
    final sanitizedUpdates = _sanitizeWardrobeUpdates(updates);

    final deleteExists = queue.any(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.delete &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == itemId || op.localId == targetId),
    );
    if (deleteExists) return null;

    // Coalesce into an un-synced create for this local item if present.
    final createIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.create &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == itemId || op.localId == targetId),
    );
    if (createIdx != -1) {
      final existing = queue[createIdx];
      final mergedPayload = <String, dynamic>{
        ...existing.payload,
        ...sanitizedUpdates,
        if (imageBase64 != null && imageBase64.isNotEmpty)
          'image_base64': imageBase64,
      };
      final updated = existing.copyWith(
        payload: mergedPayload,
        clearNextRetryAt: true,
        updatedAt: now,
      );
      queue[createIdx] = updated;
      await _saveQueue(queue);
      return updated;
    }

    // Coalesce repeated updates to the same synced item.
    final updateIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.update &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == itemId || op.localId == targetId),
    );
    if (updateIdx != -1) {
      final existing = queue[updateIdx];
      final existingUpdates = existing.payload['updates'] is Map
          ? Map<String, dynamic>.from(existing.payload['updates'] as Map)
          : <String, dynamic>{};
      final mergedUpdates = alreadyUpdatedFieldsOnServer
          ? existingUpdates
          : <String, dynamic>{...existingUpdates, ...sanitizedUpdates};
      final nextPayload = <String, dynamic>{
        ...existing.payload,
        'updates': mergedUpdates,
        if (imageBase64 != null && imageBase64.isNotEmpty)
          'image_base64': imageBase64,
      };
      final updated = existing.copyWith(
        localId: targetId,
        payload: nextPayload,
        clearNextRetryAt: true,
        updatedAt: now,
      );
      queue[updateIdx] = updated;
      await _saveQueue(queue);
      return updated;
    }

    final op = OfflineSyncOperation(
      operationId: await _nextOperationId(),
      entityType: SyncEntityType.wardrobeItem,
      action: SyncOperationAction.update,
      localId: targetId,
      payload: {
        'updates': alreadyUpdatedFieldsOnServer
            ? <String, dynamic>{}
            : sanitizedUpdates,
        if (imageBase64 != null && imageBase64.isNotEmpty)
          'image_base64': imageBase64,
      },
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  /// Records a wardrobe deletion. If the item only exists in the pending create
  /// queue, cancels the create and cleans up dependent local operations cleanly.
  Future<OfflineSyncOperation?> enqueueWardrobeDelete(String itemId) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final targetId = _resolveWithMap(itemId, idMap);
    final now = _nowUtc();

    final hasPendingCreate = queue.any(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.create &&
          (op.localId == itemId || op.localId == targetId),
    );

    if (hasPendingCreate) {
      queue.removeWhere(
        (op) =>
            (op.entityType == SyncEntityType.wardrobeItem &&
                (op.localId == itemId || op.localId == targetId)) ||
            (op.entityType == SyncEntityType.wearLog &&
                (op.payload['clothing_item_id']?.toString() == itemId ||
                    op.payload['clothing_item_id']?.toString() == targetId)),
      );
      for (var i = 0; i < queue.length; i++) {
        if (queue[i].entityType == SyncEntityType.outfit) {
          queue[i] = _stripClothingIdFromOutfitOp(queue[i], {itemId, targetId});
        }
      }
      await _saveQueue(queue);
      return null;
    }

    // Cancel any pending edits and duplicate pending wear logs for deleted item.
    queue.removeWhere(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.update &&
          (op.localId == itemId || op.localId == targetId),
    );

    final existingDeleteIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.wardrobeItem &&
          op.action == SyncOperationAction.delete &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == itemId || op.localId == targetId),
    );
    if (existingDeleteIdx != -1) {
      return queue[existingDeleteIdx];
    }

    if (isTemporaryLocalId(targetId)) {
      await _saveQueue(queue);
      return null;
    }

    final op = OfflineSyncOperation(
      operationId: await _nextOperationId(),
      entityType: SyncEntityType.wardrobeItem,
      action: SyncOperationAction.delete,
      localId: targetId,
      dedupKey: 'wardrobe:delete:$targetId',
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  Future<OfflineSyncOperation> enqueueOutfitCreate({
    required String localId,
    required String name,
    String? description,
    String? occasion,
    String? season,
    bool isFavorite = false,
    List<String> clothingItemIds = const [],
  }) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final resolvedTargetId = _resolveWithMap(localId, idMap);
    final resolvedItemIds =
        clothingItemIds.map((id) => _resolveWithMap(id, idMap)).toList();
    final now = _nowUtc();

    final payload = <String, dynamic>{
      'name': name,
      if (description != null && description.isNotEmpty)
        'description': description,
      if (occasion != null && occasion.isNotEmpty) 'occasion': occasion,
      if (season != null && season.isNotEmpty) 'season': season,
      'is_favorite': isFavorite,
      'clothing_item_ids': resolvedItemIds,
    };

    final existingIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.create &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == localId || op.localId == resolvedTargetId),
    );
    if (existingIdx != -1) {
      final updated = queue[existingIdx].copyWith(
        payload: payload,
        clearNextRetryAt: true,
        updatedAt: now,
      );
      queue[existingIdx] = updated;
      await _saveQueue(queue);
      return updated;
    }

    final op = OfflineSyncOperation(
      operationId: await _nextOperationId(),
      entityType: SyncEntityType.outfit,
      action: SyncOperationAction.create,
      localId: resolvedTargetId,
      payload: payload,
      dedupKey: 'outfit:create:$resolvedTargetId',
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  Future<OfflineSyncOperation?> enqueueOutfitUpdate(
    String outfitId,
    Map<String, dynamic> updates,
  ) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final targetId = _resolveWithMap(outfitId, idMap);
    final now = _nowUtc();

    final normalizedUpdates = Map<String, dynamic>.from(updates);
    if (normalizedUpdates['clothing_item_ids'] is List) {
      normalizedUpdates['clothing_item_ids'] =
          (normalizedUpdates['clothing_item_ids'] as List)
              .map((entry) => _resolveWithMap(entry.toString(), idMap))
              .toList();
    }

    final deleteExists = queue.any(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.delete &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == outfitId || op.localId == targetId),
    );
    if (deleteExists) return null;

    final createIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.create &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == outfitId || op.localId == targetId),
    );
    if (createIdx != -1) {
      final existing = queue[createIdx];
      final updated = existing.copyWith(
        payload: <String, dynamic>{...existing.payload, ...normalizedUpdates},
        clearNextRetryAt: true,
        updatedAt: now,
      );
      queue[createIdx] = updated;
      await _saveQueue(queue);
      return updated;
    }

    final updateIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.update &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == outfitId || op.localId == targetId),
    );
    if (updateIdx != -1) {
      final existing = queue[updateIdx];
      final updated = existing.copyWith(
        localId: targetId,
        payload: <String, dynamic>{...existing.payload, ...normalizedUpdates},
        clearNextRetryAt: true,
        updatedAt: now,
      );
      queue[updateIdx] = updated;
      await _saveQueue(queue);
      return updated;
    }

    final op = OfflineSyncOperation(
      operationId: await _nextOperationId(),
      entityType: SyncEntityType.outfit,
      action: SyncOperationAction.update,
      localId: targetId,
      payload: normalizedUpdates,
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  Future<OfflineSyncOperation?> enqueueOutfitDelete(String outfitId) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final targetId = _resolveWithMap(outfitId, idMap);
    final now = _nowUtc();

    final hasPendingCreate = queue.any(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.create &&
          (op.localId == outfitId || op.localId == targetId),
    );

    if (hasPendingCreate) {
      queue.removeWhere(
        (op) =>
            (op.entityType == SyncEntityType.outfit &&
                (op.localId == outfitId || op.localId == targetId)) ||
            (op.entityType == SyncEntityType.wearLog &&
                (op.payload['outfit_id']?.toString() == outfitId ||
                    op.payload['outfit_id']?.toString() == targetId)),
      );
      await _saveQueue(queue);
      return null;
    }

    queue.removeWhere(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.update &&
          (op.localId == outfitId || op.localId == targetId),
    );

    final existingDeleteIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.outfit &&
          op.action == SyncOperationAction.delete &&
          op.status == SyncOperationStatus.pending &&
          (op.localId == outfitId || op.localId == targetId),
    );
    if (existingDeleteIdx != -1) {
      return queue[existingDeleteIdx];
    }

    if (isTemporaryLocalId(targetId)) {
      await _saveQueue(queue);
      return null;
    }

    final op = OfflineSyncOperation(
      operationId: await _nextOperationId(),
      entityType: SyncEntityType.outfit,
      action: SyncOperationAction.delete,
      localId: targetId,
      dedupKey: 'outfit:delete:$targetId',
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  Future<OfflineSyncOperation?> enqueueWearLogCreate({
    String? clothingItemId,
    String? outfitId,
    DateTime? wornAt,
    String? occasion,
    String? weatherCondition,
    double? temperatureC,
    String? notes,
    String? dedupKey,
  }) async {
    if ((clothingItemId == null || clothingItemId.trim().isEmpty) &&
        (outfitId == null || outfitId.trim().isEmpty)) {
      throw ArgumentError(
        'Either clothingItemId or outfitId must be provided.',
      );
    }

    final queue = await loadQueue();
    final idMap = await loadIdMap();
    final resolvedClothingId = clothingItemId != null && clothingItemId.isNotEmpty
        ? _resolveWithMap(clothingItemId.trim(), idMap)
        : null;
    final resolvedOutfitId = outfitId != null && outfitId.isNotEmpty
        ? _resolveWithMap(outfitId.trim(), idMap)
        : null;

    // Skip queuing wear logs for entities already pending deletion.
    final targetDeleted = queue.any(
      (op) =>
          op.action == SyncOperationAction.delete &&
          op.status == SyncOperationStatus.pending &&
          ((resolvedClothingId != null &&
                  op.entityType == SyncEntityType.wardrobeItem &&
                  op.localId == resolvedClothingId) ||
              (resolvedOutfitId != null &&
                  op.entityType == SyncEntityType.outfit &&
                  op.localId == resolvedOutfitId)),
    );
    if (targetDeleted) return null;

    final effectiveTimestamp = (wornAt ?? _clock()).toUtc();
    final localDay = effectiveTimestamp.toLocal();
    final dayBucket =
        '${localDay.year}-${localDay.month.toString().padLeft(2, '0')}-${localDay.day.toString().padLeft(2, '0')}';

    final effectiveDedupKey = dedupKey ??
        (resolvedClothingId != null
            ? 'wearLog:item:$resolvedClothingId:$dayBucket'
            : 'wearLog:outfit:$resolvedOutfitId:$dayBucket');

    final existingIdx = queue.indexWhere(
      (op) =>
          op.entityType == SyncEntityType.wearLog &&
          op.status == SyncOperationStatus.pending &&
          op.dedupKey == effectiveDedupKey,
    );
    if (existingIdx != -1) {
      return queue[existingIdx];
    }

    final now = _nowUtc();
    final opId = await _nextOperationId();
    final op = OfflineSyncOperation(
      operationId: opId,
      entityType: SyncEntityType.wearLog,
      action: SyncOperationAction.create,
      localId: 'wearlog_$opId',
      payload: {
        'clothing_item_id': ?resolvedClothingId,
        'outfit_id': ?resolvedOutfitId,
        'worn_at': effectiveTimestamp.toIso8601String(),
        if (occasion != null && occasion.isNotEmpty) 'occasion': occasion,
        if (weatherCondition != null && weatherCondition.isNotEmpty)
          'weather_condition': weatherCondition,
        'temperature_c': ?temperatureC,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      },
      dedupKey: effectiveDedupKey,
      createdAt: now,
      updatedAt: now,
    );
    queue.add(op);
    await _saveQueue(queue);
    return op;
  }

  // ---------------------------------------------------------------------------
  // Synchronization engine
  // ---------------------------------------------------------------------------

  /// Synchronizes pending offline operations in dependency order.
  ///
  /// Concurrent invocations share the active sync pass to prevent duplicate
  /// HTTP replays. Expired sessions (`401`/`403`) pause syncing without losing
  /// queued operations.
  Future<SyncRunReport> syncAll(
    ApiClient apiClient, {
    VoidCallback? onUnauthorized,
  }) {
    final active = _activeSync;
    if (active != null) {
      return active;
    }

    final run = _performSync(apiClient, onUnauthorized: onUnauthorized);
    _activeSync = run;
    return run.whenComplete(() {
      if (identical(_activeSync, run)) {
        _activeSync = null;
      }
    });
  }

  Future<SyncRunReport> _performSync(
    ApiClient apiClient, {
    VoidCallback? onUnauthorized,
  }) async {
    var queue = await loadQueue();
    final pendingAtStart =
        queue.where((op) => op.status == SyncOperationStatus.pending).toList();
    if (pendingAtStart.isEmpty) {
      return const SyncRunReport();
    }

    final hasToken =
        apiClient.authToken != null && apiClient.authToken!.trim().isNotEmpty;
    if (!hasToken) {
      onUnauthorized?.call();
      return SyncRunReport(
        remainingPendingCount: pendingAtStart.length,
        pausedDueToAuth: true,
      );
    }

    final idMap = await loadIdMap();
    final conflicts = await loadConflicts();
    final resolvedIds = <String, String>{};
    final newConflicts = <SyncConflict>[];
    final newlyFailedOps = <OfflineSyncOperation>[];
    var syncedCount = 0;
    var failedRetryableCount = 0;
    var deferredByBackoffCount = 0;
    var pausedDueToAuth = false;

    final orderedOps = _sortForDependencyExecution(pendingAtStart);

    for (final originalOp in orderedOps) {
      // Re-fetch latest state of this operation in case an earlier step rewrote
      // its target IDs.
      final idx = queue.indexWhere(
        (entry) => entry.operationId == originalOp.operationId,
      );
      if (idx == -1) continue;
      final op = queue[idx];
      if (op.status != SyncOperationStatus.pending) continue;

      if (op.retryCount >= maxTrackedRetries) {
        final failedOp = op.copyWith(
          status: SyncOperationStatus.failed,
          clearNextRetryAt: true,
          updatedAt: _nowUtc(),
          lastError:
              op.lastError ?? 'Maximum retry attempts ($maxTrackedRetries) reached.',
        );
        queue[idx] = failedOp;
        await _saveQueue(queue);
        newlyFailedOps.add(failedOp);
        continue;
      }

      if (op.nextRetryAt != null && _nowUtc().isBefore(op.nextRetryAt!)) {
        deferredByBackoffCount++;
        continue;
      }

      // Defer dependent outfits/wearLogs if a local parent ID is still waiting
      // in the queue to be created on the server.
      if (_hasUnresolvedPendingParent(op, queue, idMap)) {
        continue;
      }

      try {
        final OutcomeResult outcome = await _executeSingleOperation(
          apiClient: apiClient,
          op: op,
          idMap: idMap,
          queue: queue,
        );

        if (outcome.partialUpdateOp != null) {
          var nextPartialOp = outcome.partialUpdateOp!;
          if (outcome.pausedDueToAuth) {
            queue[idx] = nextPartialOp;
            await _saveQueue(queue);
            await _saveIdMap(idMap);
            resolvedIds.addAll(outcome.newlyMappedIds);
            pausedDueToAuth = true;
            onUnauthorized?.call();
            break;
          }

          if (nextPartialOp.retryCount >= maxTrackedRetries) {
            nextPartialOp = nextPartialOp.copyWith(
              status: SyncOperationStatus.failed,
              clearNextRetryAt: true,
            );
            newlyFailedOps.add(nextPartialOp);
          } else {
            final delay = backoffDelayForRetry(nextPartialOp.retryCount);
            nextPartialOp = nextPartialOp.copyWith(
              status: SyncOperationStatus.pending,
              nextRetryAt: _nowUtc().add(delay),
            );
            failedRetryableCount++;
          }
          queue[idx] = nextPartialOp;
          await _saveQueue(queue);
          await _saveIdMap(idMap);
          resolvedIds.addAll(outcome.newlyMappedIds);
          continue;
        }

        if (outcome.newlyMappedIds.isNotEmpty) {
          resolvedIds.addAll(outcome.newlyMappedIds);
          await _saveIdMap(idMap);
          for (final entry in outcome.newlyMappedIds.entries) {
            queue = _rewriteQueuedIds(queue, entry.key, entry.value);
          }
        }

        queue.removeWhere((entry) => entry.operationId == op.operationId);
        await _saveQueue(queue);
        syncedCount++;
      } catch (e) {
        if (e is ApiException && e.isUnauthorized) {
          pausedDueToAuth = true;
          await _saveQueue(queue);
          await _saveIdMap(idMap);
          onUnauthorized?.call();
          break;
        }

        if (isTransientFailure(e)) {
          final currentIdx = queue.indexWhere(
            (entry) => entry.operationId == op.operationId,
          );
          if (currentIdx != -1) {
            final current = queue[currentIdx];
            final nextRetryCount = current.retryCount + 1;
            final now = _nowUtc();
            final statusCode = e is ApiException ? e.statusCode : 0;
            final errorMessage = e.toString();

            if (nextRetryCount >= maxTrackedRetries) {
              final failedOp = current.copyWith(
                status: SyncOperationStatus.failed,
                retryCount: nextRetryCount,
                clearNextRetryAt: true,
                updatedAt: now,
                lastStatusCode: statusCode,
                lastError: errorMessage,
              );
              queue[currentIdx] = failedOp;
              newlyFailedOps.add(failedOp);
            } else {
              final delay = backoffDelayForRetry(nextRetryCount);
              queue[currentIdx] = current.copyWith(
                status: SyncOperationStatus.pending,
                retryCount: nextRetryCount,
                nextRetryAt: now.add(delay),
                updatedAt: now,
                lastStatusCode: statusCode,
                lastError: errorMessage,
              );
              failedRetryableCount++;
            }
            await _saveQueue(queue);
          }
          continue;
        }

        // Permanent 404/409/422/400/argument error: delete on 404 is idempotent.
        if (e is ApiException &&
            e.isNotFound &&
            op.action == SyncOperationAction.delete) {
          queue.removeWhere((entry) => entry.operationId == op.operationId);
          await _saveQueue(queue);
          syncedCount++;
          continue;
        }

        final statusCode = e is ApiException ? e.statusCode : 422;
        final conflict = SyncConflict(
          operationId: op.operationId,
          entityType: op.entityType,
          action: op.action,
          localId: op.localId,
          statusCode: statusCode,
          message: e is ApiException ? e.message : e.toString(),
          occurredAt: _nowUtc(),
        );
        conflicts.add(conflict);
        newConflicts.add(conflict);

        final currentIdx = queue.indexWhere(
          (entry) => entry.operationId == op.operationId,
        );
        if (currentIdx != -1) {
          queue[currentIdx] = queue[currentIdx].copyWith(
            status: SyncOperationStatus.conflict,
            clearNextRetryAt: true,
            updatedAt: _nowUtc(),
            lastStatusCode: statusCode,
            lastError: conflict.message,
          );
        }
        await _saveQueue(queue);
        await _saveConflicts(conflicts);
      }
    }

    final remainingPending = queue
        .where((op) => op.status == SyncOperationStatus.pending)
        .length;

    return SyncRunReport(
      syncedCount: syncedCount,
      failedRetryableCount: failedRetryableCount,
      deferredByBackoffCount: deferredByBackoffCount,
      exhaustedRetryCount: newlyFailedOps.length,
      conflictCount: newConflicts.length,
      remainingPendingCount: remainingPending,
      pausedDueToAuth: pausedDueToAuth,
      resolvedIds: resolvedIds,
      conflicts: newConflicts,
      failedOperations: newlyFailedOps,
    );
  }

  Future<OutcomeResult> _executeSingleOperation({
    required ApiClient apiClient,
    required OfflineSyncOperation op,
    required Map<String, String> idMap,
    required List<OfflineSyncOperation> queue,
  }) async {
    switch (op.entityType) {
      case SyncEntityType.wardrobeItem:
        return _executeWardrobeOp(apiClient, op, idMap);
      case SyncEntityType.outfit:
        return _executeOutfitOp(apiClient, op, idMap);
      case SyncEntityType.wearLog:
        return _executeWearLogOp(apiClient, op, idMap);
    }
  }

  Future<OutcomeResult> _executeWardrobeOp(
    ApiClient apiClient,
    OfflineSyncOperation op,
    Map<String, String> idMap,
  ) async {
    final targetId = _resolveWithMap(op.localId, idMap);
    switch (op.action) {
      case SyncOperationAction.create:
        final item = ClothingItem.fromJson(op.payload);
        var created = await apiClient.addClothing(item);
        final serverId = created.id.isNotEmpty ? created.id : op.localId;
        idMap[op.localId] = serverId;
        final mapped = <String, String>{
          if (op.localId != serverId) op.localId: serverId,
        };

        await LocalWardrobeStorage.replaceWardrobeItemId(
          op.localId,
          serverId,
          syncedItemFields: created.toLocalMap(),
        );

        final rawBase64 = op.payload['image_base64']?.toString() ?? '';
        if (rawBase64.isNotEmpty) {
          final bytes = _tryDecodeBase64(rawBase64);
          if (bytes != null) {
            try {
              created = await apiClient.uploadClothingImage(serverId, bytes);
              await _updateLocalWardrobeEntry(
                serverId,
                {
                  ...created.toLocalMap(),
                  'imageBase64': rawBase64,
                },
              );
            } catch (uploadError) {
              if (uploadError is ApiException && uploadError.isUnauthorized ||
                  isTransientFailure(uploadError)) {
                final isAuthError =
                    uploadError is ApiException && uploadError.isUnauthorized;
                // Convert create into an image-only update so item creation is
                // never duplicated on retry.
                return OutcomeResult(
                  newlyMappedIds: mapped,
                  pausedDueToAuth: isAuthError,
                  partialUpdateOp: op.copyWith(
                    action: SyncOperationAction.update,
                    localId: serverId,
                    payload: {
                      'updates': <String, dynamic>{},
                      'image_base64': rawBase64,
                    },
                    retryCount: isAuthError ? op.retryCount : op.retryCount + 1,
                    updatedAt: _nowUtc(),
                    lastStatusCode: uploadError is ApiException
                        ? uploadError.statusCode
                        : 0,
                    lastError: uploadError.toString(),
                  ),
                );
              }
              rethrow;
            }
          }
        }
        return OutcomeResult(newlyMappedIds: mapped);

      case SyncOperationAction.update:
        if (isTemporaryLocalId(targetId)) {
          throw const ApiException(
            statusCode: 404,
            message: 'Clothing item was not created on server before update.',
          );
        }
        final updates = op.payload['updates'] is Map
            ? _sanitizeWardrobeUpdates(
                Map<String, dynamic>.from(op.payload['updates'] as Map),
              )
            : <String, dynamic>{};

        if (updates.isNotEmpty) {
          final updated = await apiClient.updateClothing(targetId, updates);
          await _updateLocalWardrobeEntry(targetId, updated.toLocalMap());
        }

        final rawBase64 = op.payload['image_base64']?.toString() ?? '';
        if (rawBase64.isNotEmpty) {
          final bytes = _tryDecodeBase64(rawBase64);
          if (bytes != null) {
            try {
              final uploaded = await apiClient.uploadClothingImage(
                targetId,
                bytes,
              );
              await _updateLocalWardrobeEntry(
                targetId,
                {
                  ...uploaded.toLocalMap(),
                  'imageBase64': rawBase64,
                },
              );
            } catch (uploadError) {
              if (updates.isNotEmpty &&
                  ((uploadError is ApiException &&
                          uploadError.isUnauthorized) ||
                      isTransientFailure(uploadError))) {
                final isAuthError =
                    uploadError is ApiException && uploadError.isUnauthorized;
                return OutcomeResult(
                  pausedDueToAuth: isAuthError,
                  partialUpdateOp: op.copyWith(
                    localId: targetId,
                    payload: {
                      'updates': <String, dynamic>{},
                      'image_base64': rawBase64,
                    },
                    retryCount: isAuthError ? op.retryCount : op.retryCount + 1,
                    updatedAt: _nowUtc(),
                    lastStatusCode: uploadError is ApiException
                        ? uploadError.statusCode
                        : 0,
                    lastError: uploadError.toString(),
                  ),
                );
              }
              rethrow;
            }
          }
        }
        return const OutcomeResult();

      case SyncOperationAction.delete:
        if (isTemporaryLocalId(targetId)) {
          return const OutcomeResult();
        }
        await apiClient.deleteClothing(targetId);
        return const OutcomeResult();
    }
  }

  Future<OutcomeResult> _executeOutfitOp(
    ApiClient apiClient,
    OfflineSyncOperation op,
    Map<String, String> idMap,
  ) async {
    final targetId = _resolveWithMap(op.localId, idMap);
    switch (op.action) {
      case SyncOperationAction.create:
        final rawIds = (op.payload['clothing_item_ids'] as List<dynamic>? ?? [])
            .map((e) => _resolveWithMap(e.toString(), idMap))
            .where((id) => !isTemporaryLocalId(id))
            .toList();

        final created = await apiClient.createOutfit(
          name: (op.payload['name'] ?? 'Outfit').toString(),
          description: op.payload['description']?.toString(),
          occasion: op.payload['occasion']?.toString(),
          season: op.payload['season']?.toString(),
          isFavorite: op.payload['is_favorite'] == true,
          clothingItemIds: rawIds,
        );
        final serverId = created.id.isNotEmpty ? created.id : op.localId;
        idMap[op.localId] = serverId;
        await LocalWardrobeStorage.replaceOutfitId(
          op.localId,
          serverId,
          syncedOutfitFields: {
            'id': serverId,
            'title': created.name,
            'occasion': created.occasion ?? 'Casual',
            'season': created.season ?? 'All-Season',
            'isFavorite': created.isFavorite,
            'itemIds': created.clothingItemIds.isNotEmpty
                ? created.clothingItemIds
                : rawIds,
          },
        );
        return OutcomeResult(
          newlyMappedIds: {
            if (op.localId != serverId) op.localId: serverId,
          },
        );

      case SyncOperationAction.update:
        if (isTemporaryLocalId(targetId)) {
          throw const ApiException(
            statusCode: 404,
            message: 'Outfit was not created on server before update.',
          );
        }
        final rawIds = op.payload['clothing_item_ids'] is List
            ? (op.payload['clothing_item_ids'] as List)
                .map((e) => _resolveWithMap(e.toString(), idMap))
                .where((id) => !isTemporaryLocalId(id))
                .toList()
            : null;
        await apiClient.updateOutfit(
          targetId,
          name: op.payload['name']?.toString(),
          description: op.payload['description']?.toString(),
          occasion: op.payload['occasion']?.toString(),
          season: op.payload['season']?.toString(),
          isFavorite: op.payload['is_favorite'] is bool
              ? op.payload['is_favorite'] as bool
              : null,
          clothingItemIds: rawIds,
        );
        return const OutcomeResult();

      case SyncOperationAction.delete:
        if (isTemporaryLocalId(targetId)) {
          return const OutcomeResult();
        }
        await apiClient.deleteOutfit(targetId);
        return const OutcomeResult();
    }
  }

  Future<OutcomeResult> _executeWearLogOp(
    ApiClient apiClient,
    OfflineSyncOperation op,
    Map<String, String> idMap,
  ) async {
    if (op.action != SyncOperationAction.create) {
      return const OutcomeResult();
    }
    final rawClothingId = op.payload['clothing_item_id']?.toString();
    final rawOutfitId = op.payload['outfit_id']?.toString();
    final clothingId = rawClothingId != null && rawClothingId.isNotEmpty
        ? _resolveWithMap(rawClothingId, idMap)
        : null;
    final outfitId = rawOutfitId != null && rawOutfitId.isNotEmpty
        ? _resolveWithMap(rawOutfitId, idMap)
        : null;

    if ((clothingId == null || isTemporaryLocalId(clothingId)) &&
        (outfitId == null || isTemporaryLocalId(outfitId))) {
      throw const ApiException(
        statusCode: 404,
        message: 'Wear log target item/outfit does not exist on server.',
      );
    }

    final rawWornAt = op.payload['worn_at']?.toString();
    final wornAt = rawWornAt != null ? DateTime.tryParse(rawWornAt) : null;
    final rawTemp = op.payload['temperature_c'];
    final temperatureC = rawTemp is num ? rawTemp.toDouble() : null;

    await apiClient.createWearLog(
      clothingItemId:
          clothingId != null && !isTemporaryLocalId(clothingId) ? clothingId : null,
      outfitId:
          outfitId != null && !isTemporaryLocalId(outfitId) ? outfitId : null,
      wornAt: wornAt,
      occasion: op.payload['occasion']?.toString(),
      weatherCondition: op.payload['weather_condition']?.toString(),
      temperatureC: temperatureC,
      notes: op.payload['notes']?.toString(),
    );
    return const OutcomeResult();
  }

  // ---------------------------------------------------------------------------
  // Local state merge helpers (preserve unsynced local changes)
  // ---------------------------------------------------------------------------

  /// Merges [remoteItems] from `GET /wardrobe/items` with [localItems] while
  /// preserving offline-created items, pending/conflicted local updates, and
  /// suppressing items with pending deletes until the server confirms deletion.
  Future<List<Map<String, dynamic>>> mergeRemoteWardrobe(
    List<ClothingItem> remoteItems,
    List<Map<String, dynamic>> localItems,
  ) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();

    final pendingCreateIds = <String>{};
    final pendingUpdateIds = <String>{};
    final pendingDeleteIds = <String>{};

    for (final op in queue) {
      if (op.entityType != SyncEntityType.wardrobeItem) continue;
      final resolved = _resolveWithMap(op.localId, idMap);
      switch (op.action) {
        case SyncOperationAction.create:
          pendingCreateIds.add(op.localId);
          pendingCreateIds.add(resolved);
          break;
        case SyncOperationAction.update:
          pendingUpdateIds.add(op.localId);
          pendingUpdateIds.add(resolved);
          break;
        case SyncOperationAction.delete:
          pendingDeleteIds.add(op.localId);
          pendingDeleteIds.add(resolved);
          break;
      }
    }

    final merged = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    for (final remote in remoteItems) {
      if (pendingDeleteIds.contains(remote.id)) {
        continue;
      }

      final localIndex = localItems.indexWhere(
        (entry) =>
            entry['id']?.toString() == remote.id ||
            _resolveWithMap(entry['id']?.toString() ?? '', idMap) == remote.id,
      );
      final localMatch = localIndex != -1 ? localItems[localIndex] : null;

      if (localMatch != null && pendingUpdateIds.contains(remote.id)) {
        merged.add(<String, dynamic>{
          ...localMatch,
          'id': remote.id,
          'pendingSync': true,
        });
        seenIds.add(remote.id);
        continue;
      }

      final localMap = remote.toLocalMap();
      if (localMatch != null) {
        final localImageBase64 = localMatch['imageBase64']?.toString() ?? '';
        final localImageUrl =
            (localMatch['imageUrl'] ?? localMatch['image_url'] ?? '').toString();
        if (localImageBase64.isNotEmpty &&
            (remote.imageUrl == localImageUrl ||
                remote.imageUrl.isEmpty ||
                remote.imageUrl.startsWith('local://'))) {
          localMap['imageBase64'] = localImageBase64;
        }
      }
      merged.add(localMap);
      seenIds.add(remote.id);
    }

    for (final local in localItems) {
      final id = local['id']?.toString() ?? '';
      if (id.isEmpty || seenIds.contains(id)) continue;
      if (pendingCreateIds.contains(id) ||
          (isTemporaryLocalId(id) && !pendingDeleteIds.contains(id))) {
        merged.add(<String, dynamic>{
          ...local,
          'pendingSync': true,
        });
        seenIds.add(id);
      }
    }

    return merged;
  }

  /// Merges [remoteOutfits] with [localOutfits] while preserving unsynced
  /// local creations, pending edits, and pending deletions.
  Future<List<Map<String, dynamic>>> mergeRemoteOutfits(
    List<OutfitModel> remoteOutfits,
    List<Map<String, dynamic>> localOutfits,
  ) async {
    final queue = await loadQueue();
    final idMap = await loadIdMap();

    final pendingCreateIds = <String>{};
    final pendingUpdateIds = <String>{};
    final pendingDeleteIds = <String>{};

    for (final op in queue) {
      if (op.entityType != SyncEntityType.outfit) continue;
      final resolved = _resolveWithMap(op.localId, idMap);
      switch (op.action) {
        case SyncOperationAction.create:
          pendingCreateIds.add(op.localId);
          pendingCreateIds.add(resolved);
          break;
        case SyncOperationAction.update:
          pendingUpdateIds.add(op.localId);
          pendingUpdateIds.add(resolved);
          break;
        case SyncOperationAction.delete:
          pendingDeleteIds.add(op.localId);
          pendingDeleteIds.add(resolved);
          break;
      }
    }

    final merged = <Map<String, dynamic>>[];
    final seenIds = <String>{};

    for (final remote in remoteOutfits) {
      if (pendingDeleteIds.contains(remote.id)) {
        continue;
      }
      final localIdx = localOutfits.indexWhere(
        (entry) =>
            entry['id']?.toString() == remote.id ||
            _resolveWithMap(entry['id']?.toString() ?? '', idMap) == remote.id,
      );
      if (localIdx != -1 && pendingUpdateIds.contains(remote.id)) {
        merged.add(<String, dynamic>{
          ...localOutfits[localIdx],
          'id': remote.id,
          'pendingSync': true,
        });
      } else {
        merged.add({
          'id': remote.id,
          'title': remote.name,
          'occasion': remote.occasion ?? 'Casual',
          'season': remote.season ?? 'All-Season',
          'isFavorite': remote.isFavorite,
          'itemIds': remote.clothingItemIds,
        });
      }
      seenIds.add(remote.id);
    }

    for (final local in localOutfits) {
      final id = local['id']?.toString() ?? '';
      if (id.isEmpty || seenIds.contains(id)) continue;
      if (pendingCreateIds.contains(id) ||
          (isTemporaryLocalId(id) && !pendingDeleteIds.contains(id))) {
        merged.add(<String, dynamic>{
          ...local,
          'pendingSync': true,
        });
        seenIds.add(id);
      }
    }

    return merged;
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  List<OfflineSyncOperation> _sortForDependencyExecution(
    List<OfflineSyncOperation> pendingOps,
  ) {
    int phaseFor(OfflineSyncOperation op) {
      if (op.action == SyncOperationAction.delete) return 5;
      switch (op.entityType) {
        case SyncEntityType.wardrobeItem:
          return op.action == SyncOperationAction.create ? 0 : 1;
        case SyncEntityType.outfit:
          return op.action == SyncOperationAction.create ? 2 : 3;
        case SyncEntityType.wearLog:
          return 4;
      }
    }

    final sorted = List<OfflineSyncOperation>.from(pendingOps);
    sorted.sort((a, b) {
      final phaseDiff = phaseFor(a).compareTo(phaseFor(b));
      if (phaseDiff != 0) return phaseDiff;
      return a.createdAt.compareTo(b.createdAt);
    });
    return sorted;
  }

  bool _hasUnresolvedPendingParent(
    OfflineSyncOperation op,
    List<OfflineSyncOperation> queue,
    Map<String, String> idMap,
  ) {
    bool isPendingCreateFor(SyncEntityType type, String id) {
      final resolved = _resolveWithMap(id, idMap);
      if (!isTemporaryLocalId(resolved)) return false;
      return queue.any(
        (candidate) =>
            (candidate.status == SyncOperationStatus.pending ||
                candidate.status == SyncOperationStatus.failed) &&
            candidate.entityType == type &&
            candidate.action == SyncOperationAction.create &&
            (candidate.localId == id || candidate.localId == resolved),
      );
    }

    if (op.entityType == SyncEntityType.outfit &&
        op.payload['clothing_item_ids'] is List) {
      for (final rawId in op.payload['clothing_item_ids'] as List) {
        if (isPendingCreateFor(SyncEntityType.wardrobeItem, rawId.toString())) {
          return true;
        }
      }
    }

    if (op.entityType == SyncEntityType.wearLog) {
      final clothingId = op.payload['clothing_item_id']?.toString();
      final outfitId = op.payload['outfit_id']?.toString();
      if (clothingId != null &&
          clothingId.isNotEmpty &&
          isPendingCreateFor(SyncEntityType.wardrobeItem, clothingId)) {
        return true;
      }
      if (outfitId != null &&
          outfitId.isNotEmpty &&
          isPendingCreateFor(SyncEntityType.outfit, outfitId)) {
        return true;
      }
    }

    return false;
  }

  List<OfflineSyncOperation> _rewriteQueuedIds(
    List<OfflineSyncOperation> queue,
    String oldId,
    String newId,
  ) {
    if (oldId.isEmpty || newId.isEmpty || oldId == newId) return queue;
    return queue.map((op) {
      final nextPayload = Map<String, dynamic>.from(op.payload);
      var changed = false;

      var nextLocalId = op.localId;
      if (nextLocalId == oldId) {
        nextLocalId = newId;
        changed = true;
      }

      if (nextPayload['id']?.toString() == oldId) {
        nextPayload['id'] = newId;
        changed = true;
      }
      if (nextPayload['clothing_item_id']?.toString() == oldId) {
        nextPayload['clothing_item_id'] = newId;
        changed = true;
      }
      if (nextPayload['outfit_id']?.toString() == oldId) {
        nextPayload['outfit_id'] = newId;
        changed = true;
      }
      if (nextPayload['clothing_item_ids'] is List) {
        final rawList = nextPayload['clothing_item_ids'] as List;
        final replaced = rawList
            .map((entry) => entry.toString() == oldId ? newId : entry.toString())
            .toList();
        if (replaced.toString() != rawList.toString()) {
          nextPayload['clothing_item_ids'] = replaced;
          changed = true;
        }
      }

      var nextDedupKey = op.dedupKey;
      if (nextDedupKey != null && nextDedupKey.contains(oldId)) {
        nextDedupKey = nextDedupKey.replaceAll(oldId, newId);
        changed = true;
      }

      return changed
          ? op.copyWith(
              localId: nextLocalId,
              payload: nextPayload,
              dedupKey: nextDedupKey,
            )
          : op;
    }).toList();
  }

  OfflineSyncOperation _stripClothingIdFromOutfitOp(
    OfflineSyncOperation op,
    Set<String> removedIds,
  ) {
    final nextPayload = Map<String, dynamic>.from(op.payload);
    if (nextPayload['clothing_item_ids'] is List) {
      nextPayload['clothing_item_ids'] =
          (nextPayload['clothing_item_ids'] as List)
              .map((e) => e.toString())
              .where((id) => !removedIds.contains(id))
              .toList();
      return op.copyWith(payload: nextPayload);
    }
    return op;
  }

  Map<String, dynamic> _sanitizeWardrobeUpdates(Map<String, dynamic> updates) {
    final cleaned = Map<String, dynamic>.from(updates);
    final rawImageUrl = cleaned['image_url']?.toString() ?? '';
    if (rawImageUrl.startsWith('local://')) {
      cleaned.remove('image_url');
    }
    return cleaned;
  }

  Uint8List? _tryDecodeBase64(String raw) {
    try {
      final decoded = base64Decode(raw);
      return decoded.isEmpty ? null : decoded;
    } catch (_) {
      return null;
    }
  }

  Future<void> _updateLocalWardrobeEntry(
    String itemId,
    Map<String, dynamic> updatedFields,
  ) async {
    final wardrobe = await LocalWardrobeStorage.loadWardrobe();
    final idx = wardrobe.indexWhere((item) => item['id']?.toString() == itemId);
    if (idx == -1) return;
    final existing = wardrobe[idx];
    final preservedBase64 = existing['imageBase64']?.toString() ?? '';
    final merged = <String, dynamic>{
      ...existing,
      ...updatedFields,
      'id': itemId,
    };
    if ((merged['imageBase64']?.toString() ?? '').isEmpty &&
        preservedBase64.isNotEmpty) {
      merged['imageBase64'] = preservedBase64;
    }
    wardrobe[idx] = merged;
    await LocalWardrobeStorage.saveWardrobe(wardrobe);
  }
}

/// Internal result of executing one queued offline operation.
class OutcomeResult {
  final Map<String, String> newlyMappedIds;
  final OfflineSyncOperation? partialUpdateOp;
  final bool pausedDueToAuth;

  const OutcomeResult({
    this.newlyMappedIds = const {},
    this.partialUpdateOp,
    this.pausedDueToAuth = false,
  });
}
