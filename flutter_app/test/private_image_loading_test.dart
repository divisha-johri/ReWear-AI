import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/auth_session_service.dart';
import 'package:flutter_app/services/private_image_cache.dart';
import 'package:flutter_app/widgets/garment_image.dart';

final Uint8List _valid1x1Png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PrivateImageCache.instance.clear();
  });

  group('PrivateImageCache security and caching', () {
    test('opaque cache keys never expose bearer tokens or raw private storage paths', () {
      const secretToken = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.supersecret';
      const rawPrivateRef = 'local://users/user-99/items/item-7/private-pic.png';

      final key = PrivateImageCache.keyForClient(
        baseUrl: 'http://127.0.0.1:8000',
        authToken: secretToken,
        itemId: 'item-7',
        reference: rawPrivateRef,
      );

      expect(key, isNot(contains(secretToken)));
      expect(key, isNot(contains('supersecret')));
      expect(key, isNot(contains('user-99')));
      expect(key, isNot(contains('private-pic.png')));
      expect(key, isNot(contains('local://')));
      expect(key, contains('item-7'));
    });

    test('cache stores bytes across reads and clears on AuthSessionService.logout', () async {
      final cache = PrivateImageCache(maxEntries: 2, maxTotalBytes: 1024);
      final key = PrivateImageCache.keyForClient(
        baseUrl: 'http://127.0.0.1:8000',
        authToken: 'tok-a',
        itemId: 'item-1',
        reference: 'local://users/u/items/item-1/a.png',
      );

      var fetchCount = 0;
      final first = await cache.getOrFetch(
        key,
        itemId: 'item-1',
        loader: () async {
          fetchCount++;
          return _valid1x1Png;
        },
      );
      final second = await cache.getOrFetch(
        key,
        itemId: 'item-1',
        loader: () async {
          fetchCount++;
          return _valid1x1Png;
        },
      );

      expect(fetchCount, 1);
      expect(first, _valid1x1Png);
      expect(second, _valid1x1Png);

      // Logout clears the global singleton cache.
      PrivateImageCache.instance.put(key, 'item-1', _valid1x1Png);
      expect(PrivateImageCache.instance.length, 1);
      final api = ApiClient(useMock: true, authToken: 'tok-a');
      addTearDown(api.dispose);
      await AuthSessionService.logout(api);
      expect(PrivateImageCache.instance.length, 0);
    });
  });

  group('GarmentImage authenticated private loading states', () {
    testWidgets('shows loading indicator then renders private image with bearer token and caches it', (tester) async {
      final completer = Completer<http.Response>();
      var requestCount = 0;
      String? capturedAuth;
      String? capturedPath;

      final mockHttp = MockClient((request) async {
        requestCount++;
        capturedAuth = request.headers['Authorization'];
        capturedPath = request.url.path;
        return completer.future;
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'bearer-tok-1',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final cache = PrivateImageCache();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              itemId: 'item-100',
              apiClient: api,
              imageCache: cache,
              imageUrl: 'local://users/u/items/item-100/shirt.png',
              width: 80,
              height: 80,
            ),
          ),
        ),
      );

      // Loading state before server responds.
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(Image), findsNothing);

      completer.complete(
        http.Response.bytes(
          _valid1x1Png,
          200,
          headers: {'content-type': 'image/png'},
        ),
      );
      await tester.pumpAndSettle();

      expect(capturedPath, '/wardrobe/items/item-100/image');
      expect(capturedAuth, 'Bearer bearer-tok-1');
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(requestCount, 1);

      // Subsequent render with cached image avoids redundant network call.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              key: const ValueKey('second-render'),
              itemId: 'item-100',
              apiClient: api,
              imageCache: cache,
              imageUrl: 'local://users/u/items/item-100/shirt.png',
              width: 80,
              height: 80,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      expect(requestCount, 1);
    });

    testWidgets('renders missing-image fallback on 404 or empty reference without errors', (tester) async {
      var requestCount = 0;
      final mockHttp = MockClient((request) async {
        requestCount++;
        return http.Response(jsonEncode({'detail': 'Stored image not found'}), 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      // 1) Empty imageUrl skips network call and renders missing placeholder.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              itemId: 'item-empty',
              apiClient: api,
              imageUrl: '',
              width: 60,
              height: 60,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.checkroom), findsOneWidget);
      expect(requestCount, 0);

      // 2) Server 404 renders missing-image state rather than broken error icon.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              key: const ValueKey('404-item'),
              itemId: 'item-404',
              apiClient: api,
              imageUrl: 'local://users/u/items/item-404/missing.jpg',
              width: 60,
              height: 60,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.checkroom), findsOneWidget);
      expect(find.byIcon(Icons.broken_image), findsNothing);
      expect(requestCount, 1);
    });

    testWidgets('renders error state on 401/500 failure and preserves offline base64 behavior', (tester) async {
      final mockHttp = MockClient((request) async {
        return http.Response(jsonEncode({'detail': 'Unauthorized'}), 401);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'expired-tok',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              itemId: 'item-err',
              apiClient: api,
              imageUrl: 'local://users/u/items/item-err/pic.png',
              width: 60,
              height: 60,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.broken_image), findsOneWidget);

      // Offline base64 renders even without apiClient, and unauthenticated local:// falls back safely.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                GarmentImage(
                  imageBase64: base64Encode(_valid1x1Png),
                  imageUrl: 'local://users/u/items/offline/pic.png',
                  width: 60,
                  height: 60,
                ),
                const GarmentImage(
                  imageUrl: 'local://users/u/items/no-session/pic.png',
                  width: 60,
                  height: 60,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.checkroom), findsOneWidget);
    });

    testWidgets('WardrobePage fetches private item images with bearer token', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final requestedImages = <String, String?>{};
      final mockHttp = MockClient((request) async {
        requestedImages[request.url.path] = request.headers['Authorization'];
        if (request.url.path == '/wardrobe/items/uuid-shirt/image') {
          return http.Response.bytes(
            _valid1x1Png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'wardrobe-jwt',
        baseUrl: 'http://127.0.0.1:8000',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WardrobePage(
              apiClient: api,
              clothes: const [
                {
                  'id': 'uuid-shirt',
                  'name': 'Private Shirt',
                  'category': 'Tops',
                  'price': 999,
                  'wearCount': 1,
                  'imageUrl': 'local://private/uuid-shirt/abc12345',
                },
              ],
              onAdd: (_) async {},
              onDelete: (_) async {},
              onUpdate: (_, _) async {},
              onLogWear: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(requestedImages['/wardrobe/items/uuid-shirt/image'], 'Bearer wardrobe-jwt');
      expect(find.byType(Image), findsOneWidget);
    });
  });
}
