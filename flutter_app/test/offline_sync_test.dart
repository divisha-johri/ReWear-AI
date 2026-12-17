import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/daily_wear_page.dart';
import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/models/offline_sync_operation.dart';
import 'package:flutter_app/models/outfit.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/services/offline_sync_service.dart';

final String _tinyJpegBase64 = base64Encode(
  Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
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
        useMock: false,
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
      final service = OfflineSyncService();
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
        useMock: false,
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

      // Attempt 2: POST succeeds (serverId mapped), image upload hits network error
      final attempt2 = await service.syncAll(apiClient);
      expect(attempt2.failedRetryableCount, 1);
      expect(attempt2.remainingPendingCount, 1);
      expect(createCalls, 2);
      expect(uploadCalls, 1);
      queue = await service.loadQueue();
      expect(queue.single.action, SyncOperationAction.update);
      expect(queue.single.localId, serverId);

      // Attempt 3: Concurrent syncAll calls coalesce; ONLY image upload runs (no duplicate create!)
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
        useMock: false,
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
        useMock: false,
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
        useMock: false,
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
}
