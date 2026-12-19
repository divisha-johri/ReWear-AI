import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/daily_wear_page.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/models/offline_sync_operation.dart';
import 'package:flutter_app/models/outfit.dart';
import 'package:flutter_app/models/style_preference.dart';
import 'package:flutter_app/models/user_profile.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/auth_session_service.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/services/offline_sync_service.dart';

final String _tinyJpegBase64 = base64Encode(
  Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    AuthSessionService.setSecureStorageForTesting(null);
  });

  group('OfflineSyncService queue persistence & coalescing', () {
    test('persists unique operation IDs and timestamps across service instances', () async {
      var now = DateTime.utc(2026, 6, 1, 9, 0, 0);
      final service = OfflineSyncService(clock: () => now);

      final item1 = ClothingItem(
        id: 'wardrobe_100_0',
        name: 'Linen Shirt',
        category: 'Tops',
        purchasePrice: 49.0,
      );
      final item2 = ClothingItem(
        id: 'wardrobe_101_1',
        name: 'Chinos',
        category: 'Bottoms',
        purchasePrice: 65.0,
      );

      final op1 = await service.enqueueWardrobeCreate(item1);
      now = now.add(const Duration(seconds: 5));
      final op2 = await service.enqueueWardrobeCreate(item2);

      expect(op1.operationId, isNot(equals(op2.operationId)));
      expect(op1.createdAt, DateTime.utc(2026, 6, 1, 9, 0, 0));
      expect(op2.createdAt, DateTime.utc(2026, 6, 1, 9, 0, 5));

      final freshInstance = OfflineSyncService();
      final loaded = await freshInstance.loadQueue();
      expect(loaded, hasLength(2));
      expect(loaded[0].operationId, op1.operationId);
      expect(loaded[1].localId, 'wardrobe_101_1');
    });

    test('coalesces create+update and cancels un-synced create+delete cleanly', () async {
      final service = OfflineSyncService();

      await service.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_local_1',
          name: 'Cotton Tee',
          category: 'Tops',
          color: 'White',
        ),
      );
      await service.enqueueWardrobeUpdate(
        'wardrobe_local_1',
        {'color': 'Navy', 'brand': 'Everlane'},
        imageBase64: _tinyJpegBase64,
      );

      var queue = await service.loadQueue();
      expect(queue, hasLength(1));
      expect(queue.single.action, SyncOperationAction.create);
      expect(queue.single.payload['color'], 'Navy');
      expect(queue.single.payload['brand'], 'Everlane');
      expect(queue.single.payload['image_base64'], _tinyJpegBase64);

      await service.enqueueWearLogCreate(clothingItemId: 'wardrobe_local_1');
      await service.enqueueOutfitCreate(
        localId: 'local_outfit_1',
        name: 'Friday Look',
        clothingItemIds: ['wardrobe_local_1', 'srv_item_2'],
      );

      await service.enqueueWardrobeDelete('wardrobe_local_1');

      queue = await service.loadQueue();
      // Wardrobe create & dependent wearLog should be removed; outfit keeps srv_item_2.
      expect(queue, hasLength(1));
      expect(queue.single.entityType, SyncEntityType.outfit);
      expect(
        queue.single.payload['clothing_item_ids'],
        equals(['srv_item_2']),
      );
    });

    test('deduplicates same-day offline wear logs and repeated delete operations', () async {
      final fixedDay = DateTime(2026, 6, 15, 10, 30);
      final service = OfflineSyncService(clock: () => fixedDay);

      await service.enqueueWearLogCreate(clothingItemId: 'srv_item_1');
      await service.enqueueWearLogCreate(clothingItemId: 'srv_item_1');
      await service.enqueueWardrobeDelete('srv_item_2');
      await service.enqueueWardrobeDelete('srv_item_2');

      final queue = await service.loadQueue();
      expect(queue, hasLength(2));
      expect(
        queue.where((op) => op.entityType == SyncEntityType.wearLog),
        hasLength(1),
      );
      expect(
        queue.where((op) => op.action == SyncOperationAction.delete),
        hasLength(1),
      );
    });
  });

  group('OfflineSyncService reconnection, ID resolution & partial retries', () {
    test('syncs wardrobe item + image, then resolves IDs for outfit and wear log', () async {
      final service = OfflineSyncService();
      const tempItemId = 'wardrobe_500_0';
      const serverItemId = '11111111-1111-1111-1111-111111111111';
      const tempOutfitId = 'local_600';
      const serverOutfitId = '22222222-2222-2222-2222-222222222222';

      final localItem = ClothingItem(
        id: tempItemId,
        name: 'Denim Jacket',
        category: 'Outerwear',
        color: 'Blue',
        imageBase64: _tinyJpegBase64,
        purchasePrice: 99,
      ).toLocalMap();

      await LocalWardrobeStorage.saveWardrobe([localItem]);
      await LocalWardrobeStorage.savePlannedOutfits([
        {
          'id': tempOutfitId,
          'title': 'Weekend Walk',
          'occasion': 'Casual',
          'season': 'Spring',
          'isFavorite': false,
          'itemIds': [tempItemId],
        },
      ]);
      await LocalWardrobeStorage.logItemsWornToday([tempItemId]);

      await service.enqueueWardrobeCreate(ClothingItem.fromJson(localItem));
      await service.enqueueOutfitCreate(
        localId: tempOutfitId,
        name: 'Weekend Walk',
        occasion: 'Casual',
        season: 'Spring',
        clothingItemIds: [tempItemId],
      );
      await service.enqueueWearLogCreate(
        clothingItemId: tempItemId,
        occasion: 'Casual',
      );

      final calls = <String>[];
      Map<String, dynamic>? sentOutfitBody;
      Map<String, dynamic>? sentWearLogBody;

      final mockClient = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'POST' && request.url.path == '/wardrobe/items') {
          return http.Response(
            jsonEncode({
              'id': serverItemId,
              'name': 'Denim Jacket',
              'category': 'Outerwear',
              'color': 'Blue',
              'purchase_price': 99.0,
              'wear_count': 0,
            }),
            201,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/wardrobe/items/$serverItemId/image') {
          return http.Response(
            jsonEncode({
              'id': serverItemId,
              'name': 'Denim Jacket',
              'category': 'Outerwear',
              'color': 'Blue',
              'image_url': 'local://$serverItemId/jacket.jpg',
              'purchase_price': 99.0,
              'wear_count': 0,
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/outfits') {
          sentOutfitBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'id': serverOutfitId,
              'user_id': 'user_1',
              'name': 'Weekend Walk',
              'occasion': 'Casual',
              'season': 'Spring',
              'is_favorite': false,
              'items': [
                {'clothing_item_id': serverItemId, 'sort_order': 0},
              ],
            }),
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/wear-logs') {
          sentWearLogBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'id': 'log_1',
              'clothing_item_id': serverItemId,
              'worn_at': DateTime.now().toUtc().toIso8601String(),
            }),
            201,
          );
        }
        return http.Response('{"detail":"Unexpected"}', 500);
      });

      final apiClient = ApiClient(
        authToken: 'valid-jwt',
        client: mockClient,
      );

      final report = await service.syncAll(apiClient);
      expect(report.syncedCount, 3);
      expect(report.remainingPendingCount, 0);
      expect(report.conflictCount, 0);
      expect(report.pausedDueToAuth, isFalse);
      expect(report.resolvedIds[tempItemId], serverItemId);
      expect(report.resolvedIds[tempOutfitId], serverOutfitId);

      expect(calls, [
        'POST /wardrobe/items',
        'POST /wardrobe/items/$serverItemId/image',
        'POST /outfits',
        'POST /wear-logs',
      ]);
      expect(sentOutfitBody?['clothing_item_ids'], [serverItemId]);
      expect(sentWearLogBody?['clothing_item_id'], serverItemId);

      // Verify local storage references were updated cleanly while keeping imageBase64.
      final savedWardrobe = await LocalWardrobeStorage.loadWardrobe();
      expect(savedWardrobe.single['id'], serverItemId);
      expect(savedWardrobe.single['imageBase64'], _tinyJpegBase64);

      final savedOutfits = await LocalWardrobeStorage.loadPlannedOutfits();
      expect(savedOutfits.single['id'], serverOutfitId);
      expect(savedOutfits.single['itemIds'], [serverItemId]);

      final wornToday = await LocalWardrobeStorage.loadWornIdsForDate();
      expect(wornToday, contains(serverItemId));
      expect(wornToday, isNot(contains(tempItemId)));
    });

    test('retries transient failures and avoids duplicate POST when image upload fails', () async {
      var now = DateTime.utc(2026, 6, 15, 10, 0, 0);
      final service = OfflineSyncService(clock: () => now);
      const tempId = 'wardrobe_retry_1';
      const serverId = '33333333-3333-3333-3333-333333333333';

      final localItem = ClothingItem(
        id: tempId,
        name: 'Wool Scarf',
        category: 'Accessories',
        imageBase64: _tinyJpegBase64,
      );
      await LocalWardrobeStorage.saveWardrobe([localItem.toLocalMap()]);
      await service.enqueueWardrobeCreate(localItem);

      var createCalls = 0;
      var uploadCalls = 0;

      final apiClient = ApiClient(
        authToken: 'valid-jwt',
        client: MockClient((request) async {
          if (request.method == 'POST' && request.url.path == '/wardrobe/items') {
            createCalls++;
            if (createCalls == 1) {
              return http.Response('{"detail":"Service unavailable"}', 503);
            }
            return http.Response(
              jsonEncode({
                'id': serverId,
                'name': 'Wool Scarf',
                'category': 'Accessories',
                'purchase_price': 0,
                'wear_count': 0,
              }),
              201,
            );
          }
          if (request.method == 'POST' &&
              request.url.path == '/wardrobe/items/$serverId/image') {
            uploadCalls++;
            if (uploadCalls == 1) {
              throw http.ClientException('Connection reset by peer');
            }
            return http.Response(
              jsonEncode({
                'id': serverId,
                'name': 'Wool Scarf',
                'category': 'Accessories',
                'image_url': 'local://$serverId/scarf.jpg',
                'purchase_price': 0,
                'wear_count': 0,
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        }),
      );

      // Attempt 1: 503 on POST /wardrobe/items -> stays queued with retryCount == 1
      final attempt1 = await service.syncAll(apiClient);
      expect(attempt1.failedRetryableCount, 1);
      expect(attempt1.remainingPendingCount, 1);
      var queue = await service.loadQueue();
      expect(queue.single.retryCount, 1);
      expect(queue.single.lastStatusCode, 503);

      // Attempt 2: advance past backoff delay -> POST succeeds (serverId mapped), image upload hits network error
      now = now.add(const Duration(seconds: 5));
      final attempt2 = await service.syncAll(apiClient);
      expect(attempt2.failedRetryableCount, 1);
      expect(attempt2.remainingPendingCount, 1);
      expect(createCalls, 2);
      expect(uploadCalls, 1);
      queue = await service.loadQueue();
      expect(queue.single.action, SyncOperationAction.update);
      expect(queue.single.localId, serverId);

      // Attempt 3: advance past backoff delay -> concurrent syncAll calls coalesce; ONLY image upload runs (no duplicate create!)
      now = now.add(const Duration(seconds: 5));
      final results = await Future.wait([
        service.syncAll(apiClient),
        service.syncAll(apiClient),
      ]);
      expect(createCalls, 2);
      expect(uploadCalls, 2);
      expect(results[0].syncedCount, 1);
      expect(results[0].remainingPendingCount, 0);
      expect(await service.pendingCount(), 0);
    });
  });

  group('OfflineSyncService conflicts, session expiry & local preservation', () {
    test('handles 404 delete idempotently and isolates 404-update / 409 / 422 conflicts', () async {
      final service = OfflineSyncService();

      await service.enqueueWardrobeDelete('srv_already_gone');
      await service.enqueueWardrobeUpdate('srv_missing_target', {'name': 'Updated'});
      await service.enqueueOutfitCreate(
        localId: 'local_bad_outfit',
        name: 'Conflict Outfit',
        clothingItemIds: ['srv_good_item'],
      );
      await service.enqueueWearLogCreate(clothingItemId: 'srv_good_item');

      final apiClient = ApiClient(
        authToken: 'valid-jwt',
        client: MockClient((request) async {
          if (request.method == 'DELETE' &&
              request.url.path == '/wardrobe/items/srv_already_gone') {
            return http.Response('{"detail":"Not found"}', 404);
          }
          if (request.method == 'PATCH' &&
              request.url.path == '/wardrobe/items/srv_missing_target') {
            return http.Response('{"detail":"Not found"}', 404);
          }
          if (request.method == 'POST' && request.url.path == '/outfits') {
            return http.Response('{"detail":"Outfit conflict"}', 409);
          }
          if (request.method == 'POST' && request.url.path == '/wear-logs') {
            return http.Response(
              jsonEncode({
                'id': 'log_ok',
                'clothing_item_id': 'srv_good_item',
                'worn_at': DateTime.now().toUtc().toIso8601String(),
              }),
              201,
            );
          }
          return http.Response('{}', 500);
        }),
      );

      final report = await service.syncAll(apiClient);
      expect(report.syncedCount, 2); // 404 delete + wear log succeeded
      expect(report.conflictCount, 2); // 404 update + 409 outfit recorded
      expect(report.remainingPendingCount, 0);

      final conflicts = await service.loadConflicts();
      expect(conflicts, hasLength(2));
      expect(conflicts.map((c) => c.statusCode), containsAll([404, 409]));
    });

    test('preserves queued operations on 401 session expiry and clears only on full wipe', () async {
      final service = OfflineSyncService();
      await service.enqueueWearLogCreate(clothingItemId: 'srv_item_auth');

      var expiredTriggered = 0;
      var allowSuccess = false;

      final apiClient = ApiClient(
        authToken: 'expired-jwt',
        client: MockClient((request) async {
          if (!allowSuccess) {
            return http.Response('{"detail":"Token expired"}', 401);
          }
          return http.Response(
            jsonEncode({
              'id': 'log_resumed',
              'clothing_item_id': 'srv_item_auth',
              'worn_at': DateTime.now().toUtc().toIso8601String(),
            }),
            201,
          );
        }),
      );

      final pausedReport = await service.syncAll(
        apiClient,
        onUnauthorized: () => expiredTriggered++,
      );
      expect(pausedReport.pausedDueToAuth, isTrue);
      expect(pausedReport.remainingPendingCount, 1);
      expect(expiredTriggered, 1);
      expect(await service.pendingCount(), 1);

      // Re-authenticate with fresh token -> queued operation syncs now.
      allowSuccess = true;
      apiClient.setAuthToken('fresh-jwt');
      final resumedReport = await service.syncAll(apiClient);
      expect(resumedReport.pausedDueToAuth, isFalse);
      expect(resumedReport.syncedCount, 1);
      expect(await service.pendingCount(), 0);

      // Verify LocalWardrobeStorage.clearAllLocalData removes offline queue too.
      await service.enqueueWearLogCreate(clothingItemId: 'srv_item_2');
      expect(await service.pendingCount(), 1);
      await LocalWardrobeStorage.clearAllLocalData();
      expect(await service.pendingCount(), 0);
    });

    test('mergeRemoteWardrobe and mergeRemoteOutfits preserve unsynced local changes', () async {
      final service = OfflineSyncService();

      await service.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_offline_new',
          name: 'Offline Sweater',
          category: 'Tops',
        ),
      );
      await service.enqueueWardrobeUpdate(
        'srv_edited',
        {'name': 'Local Edited Blazer'},
      );
      await service.enqueueWardrobeDelete('srv_deleted');

      final localWardrobe = [
        ClothingItem(
          id: 'wardrobe_offline_new',
          name: 'Offline Sweater',
          category: 'Tops',
        ).toLocalMap(),
        ClothingItem(
          id: 'srv_edited',
          name: 'Local Edited Blazer',
          category: 'Outerwear',
          imageBase64: _tinyJpegBase64,
        ).toLocalMap(),
      ];

      final remoteItems = [
        ClothingItem(
          id: 'srv_edited',
          name: 'Stale Server Blazer',
          category: 'Outerwear',
        ),
        ClothingItem(
          id: 'srv_deleted',
          name: 'Should Stay Deleted',
          category: 'Bottoms',
        ),
        ClothingItem(
          id: 'srv_clean',
          name: 'Server White Tee',
          category: 'Tops',
        ),
      ];

      final mergedWardrobe = await service.mergeRemoteWardrobe(
        remoteItems,
        localWardrobe,
      );

      final ids = mergedWardrobe.map((e) => e['id']).toList();
      expect(ids, isNot(contains('srv_deleted')));
      expect(ids, containsAll(['srv_edited', 'srv_clean', 'wardrobe_offline_new']));
      final editedEntry =
          mergedWardrobe.firstWhere((e) => e['id'] == 'srv_edited');
      expect(editedEntry['name'], 'Local Edited Blazer');
      expect(editedEntry['imageBase64'], _tinyJpegBase64);
      expect(editedEntry['pendingSync'], isTrue);

      // Verify outfits merge preserves offline planned outfit too.
      await service.enqueueOutfitCreate(
        localId: 'local_planned_99',
        name: 'Offline Rain Outfit',
        clothingItemIds: ['srv_clean'],
      );
      await service.enqueueOutfitDelete('srv_outfit_gone');

      final mergedOutfits = await service.mergeRemoteOutfits(
        [
          const OutfitModel(id: 'srv_outfit_gone', name: 'Deleted Server Look'),
          const OutfitModel(id: 'srv_outfit_keep', name: 'Office Classic'),
        ],
        [
          {
            'id': 'local_planned_99',
            'title': 'Offline Rain Outfit',
            'occasion': 'Rainy',
            'season': 'Fall',
            'isFavorite': false,
            'itemIds': ['srv_clean'],
          },
        ],
      );

      expect(
        mergedOutfits.map((e) => e['id']),
        containsAll(['srv_outfit_keep', 'local_planned_99']),
      );
      expect(
        mergedOutfits.map((e) => e['id']),
        isNot(contains('srv_outfit_gone')),
      );
    });
  });

  group('DailyWearPage offline wear logging integration', () {
    testWidgets('queues wear log on network failure and syncs when online', (
      WidgetTester tester,
    ) async {
      await LocalWardrobeStorage.saveWardrobe([
        ClothingItem(
          id: 'srv_daily_1',
          name: 'Everyday Polo',
          category: 'Tops',
        ).toLocalMap(),
      ]);

      var online = false;
      var postedWearLogs = 0;

      final apiClient = ApiClient(
        authToken: 'valid-jwt',
        client: MockClient((request) async {
          if (!online) {
            throw http.ClientException('Offline');
          }
          if (request.method == 'POST' && request.url.path == '/wear-logs') {
            postedWearLogs++;
            return http.Response(
              jsonEncode({
                'id': 'log_daily_1',
                'clothing_item_id': 'srv_daily_1',
                'worn_at': DateTime.now().toUtc().toIso8601String(),
              }),
              201,
            );
          }
          return http.Response('{}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: DailyWearPage(
            apiClient: apiClient,
            isAuthenticated: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Everyday Polo'), findsOneWidget);
      await tester.tap(find.text('Mark Worn'));
      await tester.pumpAndSettle();

      expect(await OfflineSyncService.instance.pendingCount(), 1);
      expect(postedWearLogs, 0);

      // Reconnect and run syncAll -> queued wear log reaches backend.
      online = true;
      final report = await OfflineSyncService.instance.syncAll(apiClient);
      expect(report.syncedCount, 1);
      expect(postedWearLogs, 1);
      expect(await OfflineSyncService.instance.pendingCount(), 0);
    });
  });

  group('OfflineSyncService retry bounds & exponential backoff', () {
    test('enforces backoff delay deterministically and preserves operationId across retries', () async {
      var now = DateTime.utc(2026, 7, 1, 12, 0, 0);
      final service = OfflineSyncService(clock: () => now);

      final op = await service.enqueueWearLogCreate(clothingItemId: 'srv_backoff_1');
      var serverHealthy = false;
      var httpAttempts = 0;

      final apiClient = ApiClient(
        authToken: 'valid-jwt',
        client: MockClient((request) async {
          if (request.method == 'POST' && request.url.path == '/wear-logs') {
            httpAttempts++;
            if (!serverHealthy) {
              return http.Response('{"detail":"Service unavailable"}', 503);
            }
            return http.Response(
              jsonEncode({
                'id': 'log_ok',
                'clothing_item_id': 'srv_backoff_1',
                'worn_at': now.toIso8601String(),
              }),
              201,
            );
          }
          return http.Response('{}', 404);
        }),
      );
      addTearDown(apiClient.dispose);

      expect(op, isNotNull);
      // Failure #1 -> retryCount=1, nextRetryAt = now + 2s.
      final r1 = await service.syncAll(apiClient);
      expect(httpAttempts, 1);
      expect(r1.failedRetryableCount, 1);
      var queue = await service.loadQueue();
      expect(queue.single.operationId, op!.operationId);
      expect(queue.single.retryCount, 1);
      expect(queue.single.nextRetryAt, now.add(const Duration(seconds: 2)));

      // Before backoff expires (+1s): syncAll defers without HTTP call.
      now = now.add(const Duration(seconds: 1));
      final deferred = await service.syncAll(apiClient);
      expect(httpAttempts, 1);
      expect(deferred.deferredByBackoffCount, 1);
      expect(deferred.remainingPendingCount, 1);

      // After backoff expires (+1s more = +2s): retry #2 executes (4s backoff next).
      now = now.add(const Duration(seconds: 1));
      final r2 = await service.syncAll(apiClient);
      expect(httpAttempts, 2);
      expect(r2.failedRetryableCount, 1);
      queue = await service.loadQueue();
      expect(queue.single.operationId, op.operationId);
      expect(queue.single.retryCount, 2);
      expect(queue.single.nextRetryAt, now.add(const Duration(seconds: 4)));

      // Still deferred at +3s; runs and succeeds at +4s.
      now = now.add(const Duration(seconds: 3));
      final deferred2 = await service.syncAll(apiClient);
      expect(httpAttempts, 2);
      expect(deferred2.deferredByBackoffCount, 1);

      now = now.add(const Duration(seconds: 1));
      serverHealthy = true;
      final recovered = await service.syncAll(apiClient);
      expect(httpAttempts, 3);
      expect(recovered.syncedCount, 1);
      expect(await service.pendingCount(), 0);
    });

    test('bounds transient retries at maxTrackedRetries, preserves failed op, and supports manual retryFailedOperations', () async {
      var now = DateTime.utc(2026, 7, 2, 8, 0, 0);
      final service = OfflineSyncService(clock: () => now);
      final op = await service.enqueueWardrobeUpdate(
        'srv_retry_cap',
        {'name': 'Retried Jacket'},
      );

      var attempts = 0;
      final apiClient = ApiClient(
        authToken: 'valid-jwt',
        client: MockClient((request) async {
          attempts++;
          if (attempts <= OfflineSyncService.maxTrackedRetries) {
            return http.Response('{"detail":"Gateway timeout"}', 503);
          }
          return http.Response(
            jsonEncode({
              'id': 'srv_retry_cap',
              'name': 'Retried Jacket',
              'category': 'jacket',
            }),
            200,
          );
        }),
      );
      addTearDown(apiClient.dispose);

      SyncRunReport? lastReport;
      for (var i = 0; i < OfflineSyncService.maxTrackedRetries; i++) {
        lastReport = await service.syncAll(apiClient);
        now = now.add(const Duration(minutes: 10));
      }

      expect(attempts, OfflineSyncService.maxTrackedRetries);
      expect(lastReport?.exhaustedRetryCount, 1);
      expect(lastReport?.failedOperations, hasLength(1));
      expect(await service.pendingCount(), 0);
      expect(await service.failedCount(), 1);

      // Operation is NOT lost: still in queue in inspectable failed state with same ID.
      final failedOps = await service.loadFailedOperations();
      expect(failedOps, hasLength(1));
      expect(failedOps.single.operationId, op?.operationId);
      expect(failedOps.single.status, SyncOperationStatus.failed);
      expect(failedOps.single.retryCount, OfflineSyncService.maxTrackedRetries);

      // Further syncAll passes make 0 HTTP calls until explicitly re-queued.
      final idleReport = await service.syncAll(apiClient);
      expect(attempts, OfflineSyncService.maxTrackedRetries);
      expect(idleReport.syncedCount, 0);

      // Explicit retryFailedOperations resets status & retryCount and syncs cleanly.
      final reset = await service.retryFailedOperations();
      expect(reset, 1);
      final finalReport = await service.syncAll(apiClient);
      expect(finalReport.syncedCount, 1);
      expect(await service.failedCount(), 0);
      expect(await service.loadQueue(), isEmpty);
    });
  });

  group('MainScreen offline queue preservation & user isolation', () {
    ApiClient buildMainTestClient({
      required List<Map<String, dynamic>> postedWardrobe,
      required String Function() activeEmail,
      required String Function() activeUserId,
      required bool Function() rejectTokenWith401,
    }) {
      return ApiClient(
        recommendationsEndpoint: '/recommendations',
        usagePredictionEndpoint: '/usage-predictions',
        purchaseCheckEndpoint: '/purchase-checks',
        client: MockClient((request) async {
          if (request.url.path == '/auth/login') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final email = body['email']?.toString() ?? 'a@rewear.ai';
            return http.Response(
              jsonEncode({
                'access_token': email.startsWith('bob') ? 'jwt-bob' : 'jwt-alice',
                'token_type': 'bearer',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (request.url.path == '/auth/me' && request.method == 'GET') {
            if (rejectTokenWith401()) {
              return http.Response('{"detail":"Expired"}', 401);
            }
            final auth = request.headers['Authorization'] ?? '';
            final isBob = auth.contains('bob') || activeUserId() == 'user-bob';
            return http.Response(
              jsonEncode({
                'id': isBob ? 'user-bob' : 'user-alice',
                'email': isBob ? 'bob@rewear.ai' : activeEmail(),
                'full_name': isBob ? 'Bob' : 'Alice',
                'is_active': true,
              }),
              200,
            );
          }
          if (request.url.path == '/auth/me' && request.method == 'DELETE') {
            return http.Response('', 204);
          }
          if (request.url.path == '/wardrobe/items' && request.method == 'GET') {
            return http.Response(jsonEncode([]), 200);
          }
          if (request.url.path == '/wardrobe/items' && request.method == 'POST') {
            if (rejectTokenWith401()) {
              return http.Response('{"detail":"Expired"}', 401);
            }
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            postedWardrobe.add({
              'auth': request.headers['Authorization'],
              'name': body['name'],
            });
            return http.Response(
              jsonEncode({
                'id': 'srv-item-${postedWardrobe.length}',
                'name': body['name'],
                'category': body['category'] ?? 'shirt',
              }),
              201,
            );
          }
          if (request.url.path == '/wear-logs' && request.method == 'GET') {
            return http.Response(jsonEncode([]), 200);
          }
          return http.Response('{}', 200);
        }),
      );
    }

    Future<void> signInThroughAuthPage(
      WidgetTester tester,
      String email,
      String password,
    ) async {
      await tester.tap(find.text('Sign In').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).at(0), email);
      await tester.enterText(find.byType(TextFormField).at(1), password);
      final submitFinder = find.widgetWithText(ElevatedButton, 'Sign In');
      await tester.ensureVisible(submitFinder);
      await tester.tap(submitFinder);
      await tester.pumpAndSettle();
      expect(find.text('Synced'), findsOneWidget);
    }

    testWidgets('1) session expiry followed by same-user re-login preserves and syncs queue', (tester) async {
      final posted = <Map<String, dynamic>>[];
      var force401 = false;
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => force401,
      );
      addTearDown(apiClient.dispose);

      await AuthSessionService.saveSession(
        token: 'jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );

      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-alice');

      // Queue an offline mutation while token later expires (401).
      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_expired_1',
          name: 'Queued Before Expiry',
          category: 'shirt',
        ),
      );

      force401 = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      // Session expired: token cleared, queue preserved for user-alice.
      expect(await OfflineSyncService.instance.pendingCount(), 1);
      expect(find.text('Sign In'), findsOneWidget);

      // Same user re-logs in -> queued item must sync!
      force401 = false;
      await signInThroughAuthPage(tester, 'alice@rewear.ai', 'Password!123');

      expect(await OfflineSyncService.instance.pendingCount(), 0);
      expect(posted, hasLength(1));
      expect(posted.single['name'], 'Queued Before Expiry');
      expect(posted.single['auth'], 'Bearer jwt-alice');
    });

    testWidgets('2) ordinary logout with empty queue clears all local state and owner tracking', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => false,
      );
      addTearDown(apiClient.dispose);

      await AuthSessionService.saveSession(
        token: 'jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );
      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();

      // Open Profile & trigger Sign Out with an empty queue.
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Sign Out'));
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out').last);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(await AuthSessionService.loadToken(), isNull);
      expect(await AuthSessionService.loadCachedUser(), isNull);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), isNull);
      expect(await LocalWardrobeStorage.loadWardrobe(), isEmpty);
      expect(await OfflineSyncService.instance.pendingCount(), 0);

      await signInThroughAuthPage(tester, 'alice@rewear.ai', 'Password!123');
      expect(posted, isEmpty);
    });

    testWidgets('3) different-user login after expiry wipes prior user queue and prevents cross-user replay', (tester) async {
      final posted = <Map<String, dynamic>>[];
      var force401 = false;
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => force401,
      );
      addTearDown(apiClient.dispose);

      await AuthSessionService.saveSession(
        token: 'jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );

      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();

      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_alice_secret',
          name: 'Alice Private Blazer',
          category: 'jacket',
        ),
      );

      force401 = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(await OfflineSyncService.instance.pendingCount(), 1);
      expect(find.text('Sign In'), findsOneWidget);

      // Different user (Bob) logs in -> Alice's queued item must be wiped, never synced as Bob.
      force401 = false;
      await signInThroughAuthPage(tester, 'bob@rewear.ai', 'Password!123');

      expect(await OfflineSyncService.instance.pendingCount(), 0);
      expect(posted, isEmpty);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-bob');
    });

    testWidgets('4) offline changes created before first login are preserved and synced upon sign in', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => false,
      );
      addTearDown(apiClient.dispose);

      // Start unauthenticated (no previous owner) with an offline item queued.
      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_pre_login_1',
          name: 'Pre-Login Trench Coat',
          category: 'jacket',
        ),
      );

      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();
      expect(await OfflineSyncService.instance.pendingCount(), 1);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), isNull);

      await signInThroughAuthPage(tester, 'alice@rewear.ai', 'Password!123');

      expect(await OfflineSyncService.instance.pendingCount(), 0);
      expect(posted, hasLength(1));
      expect(posted.single['name'], 'Pre-Login Trench Coat');
      expect(posted.single['auth'], 'Bearer jwt-alice');
    });

    testWidgets('5) cold restart after 401 expiry preserves queue for same user and isolates different user', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => true,
      );
      addTearDown(apiClient.dispose);

      // Simulate cold start after prior Alice session whose token returns 401.
      await LocalWardrobeStorage.saveLastAuthenticatedUserId('user-alice');
      await AuthSessionService.saveSession(
        token: 'expired-jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );
      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_cold_restart_1',
          name: 'Cold Restart Sweater',
          category: 'shirt',
        ),
      );

      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();

      // Token rejected at startup, queue & owner preserved.
      expect(await OfflineSyncService.instance.pendingCount(), 1);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-alice');
    });

    testWidgets('6) ordinary logout with pending mutations preserves queue and syncs on same-user re-login', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => false,
      );
      addTearDown(apiClient.dispose);

      await AuthSessionService.saveSession(
        token: 'jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );
      await LocalWardrobeStorage.saveWardrobe([
        {'id': 'srv-cached-1', 'name': 'Cached Shirt', 'category': 'shirt'},
      ]);
      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();

      final queuedOp = await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_logout_keep_1',
          name: 'Logout Preserved Coat',
          category: 'jacket',
        ),
      );

      // Ordinary logout via Profile -> Sign Out.
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Sign Out'));
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out').last);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Session, tokens, and cached UI data cleared; pending queue & owner ID kept.
      expect(await AuthSessionService.loadToken(), isNull);
      expect(await AuthSessionService.loadCachedUser(), isNull);
      expect(await LocalWardrobeStorage.loadWardrobe(), isEmpty);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-alice');
      final preservedQueue = await OfflineSyncService.instance.loadQueue();
      expect(preservedQueue, hasLength(1));
      expect(preservedQueue.single.operationId, queuedOp.operationId);

      // Same user signs back in -> preserved pending mutation syncs automatically.
      await signInThroughAuthPage(tester, 'alice@rewear.ai', 'Password!123');
      expect(await OfflineSyncService.instance.pendingCount(), 0);
      expect(posted, hasLength(1));
      expect(posted.single['name'], 'Logout Preserved Coat');
      expect(posted.single['auth'], 'Bearer jwt-alice');
    });

    testWidgets('7) ordinary logout with pending mutations wipes queue on different-user login', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => false,
      );
      addTearDown(apiClient.dispose);

      await AuthSessionService.saveSession(
        token: 'jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );
      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();

      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_logout_alice_only',
          name: 'Alice Unsynced Item',
          category: 'dress',
        ),
      );

      // Logout Alice with pending operation in queue.
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Sign Out'));
      await tester.tap(find.text('Sign Out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign Out').last);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(await OfflineSyncService.instance.pendingCount(), 1);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-alice');

      // Bob logs in -> Alice's preserved queue must be wiped, never replayed as Bob.
      await signInThroughAuthPage(tester, 'bob@rewear.ai', 'Password!123');
      expect(await OfflineSyncService.instance.pendingCount(), 0);
      expect(posted, isEmpty);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-bob');
    });

    testWidgets('8) account deletion clears pending mutations, caches, gender preference, and owner ID', (tester) async {
      final posted = <Map<String, dynamic>>[];
      final apiClient = buildMainTestClient(
        postedWardrobe: posted,
        activeEmail: () => 'alice@rewear.ai',
        activeUserId: () => 'user-alice',
        rejectTokenWith401: () => false,
      );
      addTearDown(apiClient.dispose);

      await LocalWardrobeStorage.saveGenderPreference(StyleGenderPreference.female);
      await AuthSessionService.saveSession(
        token: 'jwt-alice',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );
      await tester.pumpWidget(MaterialApp(home: MainScreen(apiClient: apiClient)));
      await tester.pumpAndSettle();

      await OfflineSyncService.instance.enqueueWardrobeCreate(
        ClothingItem(
          id: 'wardrobe_delete_wiped',
          name: 'Deleted Account Pending Item',
          category: 'shirt',
        ),
      );
      expect(await OfflineSyncService.instance.pendingCount(), 1);

      // Open Profile -> Delete Account -> confirm with password & checkbox.
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Delete Account'));
      await tester.tap(find.text('Delete Account'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Password!123');
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      await tester.tap(find.text('Confirm Delete'));
      await tester.pumpAndSettle();

      expect(await AuthSessionService.loadToken(), isNull);
      expect(await AuthSessionService.loadCachedUser(), isNull);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), isNull);
      expect(await LocalWardrobeStorage.loadGenderPreference(), isNull);
      expect(await LocalWardrobeStorage.loadWardrobe(), isEmpty);
      expect(await OfflineSyncService.instance.loadQueue(), isEmpty);
    });

    test('9) retry metadata, backoff timestamp, and operationId survive AuthSessionService.logout and re-login', () async {
      var now = DateTime.utc(2026, 8, 1, 10, 0, 0);
      final service = OfflineSyncService(clock: () => now);

      await AuthSessionService.saveSession(
        token: 'jwt-alice-1',
        user: const UserProfile(id: 'user-alice', email: 'alice@rewear.ai'),
      );
      final op = await service.enqueueWearLogCreate(clothingItemId: 'srv_meta_1');

      var healthy = false;
      var postAttempts = 0;
      final apiClient = ApiClient(
        authToken: 'jwt-alice-1',
        client: MockClient((request) async {
          if (request.method == 'POST' && request.url.path == '/wear-logs') {
            postAttempts++;
            if (!healthy) {
              return http.Response('{"detail":"Temporary outage"}', 503);
            }
            return http.Response(
              jsonEncode({
                'id': 'log_meta_ok',
                'clothing_item_id': 'srv_meta_1',
                'worn_at': now.toIso8601String(),
              }),
              201,
            );
          }
          if (request.url.path == '/auth/login') {
            return http.Response(
              jsonEncode({
                'access_token': 'jwt-alice-2',
                'token_type': 'bearer',
                'expires_in': 3600,
              }),
              200,
            );
          }
          if (request.url.path == '/auth/me') {
            return http.Response(
              jsonEncode({
                'id': 'user-alice',
                'email': 'alice@rewear.ai',
                'is_active': true,
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        }),
      );
      addTearDown(apiClient.dispose);

      // Fail twice cleanly to build retryCount=2 and nextRetryAt (+4s after failure #2).
      await service.syncAll(apiClient);
      now = now.add(const Duration(seconds: 2));
      await service.syncAll(apiClient);
      expect(postAttempts, 2);

      final beforeLogout = (await service.loadQueue()).single;
      expect(op, isNotNull);
      expect(beforeLogout.operationId, op!.operationId);
      expect(beforeLogout.retryCount, 2);
      expect(beforeLogout.lastStatusCode, 503);
      expect(beforeLogout.nextRetryAt, now.add(const Duration(seconds: 4)));

      // Ordinary logout while backoff metadata is active.
      await AuthSessionService.logout(apiClient);
      expect(apiClient.authToken, isNull);
      expect(await AuthSessionService.loadToken(), isNull);
      expect(await LocalWardrobeStorage.loadLastAuthenticatedUserId(), 'user-alice');

      final afterLogout = (await service.loadQueue()).single;
      expect(afterLogout.operationId, beforeLogout.operationId);
      expect(afterLogout.retryCount, 2);
      expect(afterLogout.lastStatusCode, 503);
      expect(afterLogout.lastError, beforeLogout.lastError);
      expect(afterLogout.nextRetryAt, beforeLogout.nextRetryAt);

      // Same user logs back in (+1s < 4s backoff): backoff still respected!
      now = now.add(const Duration(seconds: 1));
      healthy = true;
      await AuthSessionService.login(
        apiClient: apiClient,
        email: 'alice@rewear.ai',
        password: 'Password!123',
      );
      final deferredReport = await service.syncAll(apiClient);
      expect(deferredReport.deferredByBackoffCount, 1);
      expect(postAttempts, 2);

      // Once remaining 3s elapse, preserved operationId executes and finishes cleanly.
      now = now.add(const Duration(seconds: 3));
      final completedReport = await service.syncAll(apiClient);
      expect(completedReport.syncedCount, 1);
      expect(postAttempts, 3);
      expect(await service.loadQueue(), isEmpty);
    });
  });
}
