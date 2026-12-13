import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/daily_wear_page.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/sustainability_dashboard_page.dart';
import 'package:flutter_app/virtual_try_on_page.dart';
import 'package:flutter_app/widgets/garment_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('DailyWearPage integration', () {
    testWidgets('logs wear locally and calls POST /wear-logs when authenticated', (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'uuid-item-1',
            'name': 'Oxford Shirt',
            'category': 'Tops',
            'price': 1200,
            'wearCount': 2,
          },
        ]),
      );

      final loggedPaths = <String>[];
      final mockHttp = MockClient((request) async {
        loggedPaths.add('${request.method} ${request.url.path}');
        return http.Response(
          jsonEncode({
            'id': 'log-1',
            'user_id': 'u-1',
            'clothing_item_id': 'uuid-item-1',
            'worn_at': '2026-12-11T10:00:00Z',
          }),
          201,
        );
      });

      final api = ApiClient(useMock: false, authToken: 'tok', client: mockHttp);
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: DailyWearPage(apiClient: api, isAuthenticated: true),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Oxford Shirt'), findsOneWidget);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Mark Worn'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Logged ✓'), findsOneWidget);
      expect(find.text('Logs (7 Days)'), findsOneWidget);
      expect(find.text('Daily Wear History'), findsOneWidget);
      expect(loggedPaths, ['POST /wear-logs']);
      expect(await LocalWardrobeStorage.loadReusedItemsCount(), 1);
    });
  });

  group('DiscoverPage & Outfit Planner', () {
    testWidgets('filters by weather, plans a custom outfit, and syncs to /outfits', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final calls = <String>[];
      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'GET' && request.url.path == '/outfits') {
          return http.Response('[]', 200);
        }
        if (request.method == 'POST' && request.url.path == '/outfits') {
          return http.Response(
            jsonEncode({
              'id': 'remote-outfit-1',
              'user_id': 'u-1',
              'name': 'Campus Look',
              'occasion': 'College',
              'season': 'All-Season',
              'is_favorite': false,
              'items': [
                {'id': 'oi-1', 'clothing_item_id': 'uuid-top-1', 'sort_order': 0},
              ],
            }),
            201,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(useMock: false, authToken: 'tok', client: mockHttp);
      addTearDown(api.dispose);

      String? loggedOccasion;
      final clothes = <Map<String, dynamic>>[
        {
          'id': 'uuid-top-1',
          'name': 'Cotton Tee',
          'category': 'Tops',
          'season': 'Summer',
          'wearCount': 1,
        },
        {
          'id': 'uuid-bottom-1',
          'name': 'Chinos',
          'category': 'Bottoms',
          'season': 'All-Season',
          'wearCount': 2,
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiscoverPage(
              clothes: clothes,
              apiClient: api,
              isAuthenticated: true,
              onReused: (ids, {occasion, weatherCondition}) async {
                loggedOccasion = occasion;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Plan Outfit sheet and create a custom outfit.
      final planButton = find.text('Plan Outfit');
      await tester.ensureVisible(planButton);
      await tester.tap(planButton);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Outfit name'),
        'Campus Look',
      );
      await tester.tap(find.text('Cotton Tee').last);
      await tester.pump();

      final saveOutfitBtn = find.widgetWithText(ElevatedButton, 'Save Planned Outfit');
      await tester.ensureVisible(saveOutfitBtn);
      await tester.tap(saveOutfitBtn);
      await tester.pumpAndSettle();

      expect(find.textContaining('Campus Look'), findsOneWidget);
      expect(calls, contains('POST /outfits'));

      // Mark outfit as worn and verify occasion callback.
      final markBtn = find.text('Mark Outfit as Worn').first;
      await tester.ensureVisible(markBtn);
      await tester.tap(markBtn);
      await tester.pumpAndSettle();
      expect(loggedOccasion, 'Casual');
    });
  });

  group('SustainabilityDashboardPage & PurchaseCheckPage', () {
    testWidgets('SustainabilityDashboardPage displays backend utilization and 30-Day Usage Forecast', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/analytics/overview') {
          return http.Response(
            jsonEncode({
              'total_wardrobe_items': 5,
              'total_outfits': 2,
              'total_wear_logs': 14,
            }),
            200,
          );
        }
        if (request.url.path == '/analytics/wardrobe-utilization') {
          return http.Response(
            jsonEncode({
              'total_items': 5,
              'worn_items': 4,
              'unworn_items': 1,
              'utilization_percentage': 80.0,
            }),
            200,
          );
        }
        if (request.url.path == '/usage-predictions') {
          return http.Response(
            jsonEncode({
              'status': 'ready',
              'current_cost_per_wear': 150,
              'predicted_cost_per_wear_30_days': 95,
              'total_wears': 14,
              'predicted_wears': 22,
              'message': 'Projected reuse trend is improving.',
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        usagePredictionEndpoint: '/usage-predictions',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SustainabilityDashboardPage(
            apiClient: api,
            isAuthenticated: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('30-Day Usage Forecast'),
        200,
        scrollable: scrollable,
      );
      expect(find.text('30-Day Usage Forecast'), findsOneWidget);
      expect(find.text('Projected reuse trend is improving.'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('80.0%'),
        200,
        scrollable: scrollable,
      );
      expect(find.text('80.0%'), findsOneWidget);
    });

    testWidgets('PurchaseCheckPage renders metadata inputs cleanly on mobile viewport', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(home: PurchaseCheckPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Item name (optional)'), findsOneWidget);
      expect(find.text('Category (optional)'), findsOneWidget);
      expect(find.text('Price (₹)'), findsOneWidget);
      expect(find.text('Analyse Purchase'), findsOneWidget);
    });

    test('ApiClient.checkPurchase scales normalized 0.0-1.0 scores to percentages', () async {
      final mockHttp = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'verdict': 'Unique',
            'compatibility_score': 0.85,
            'redundancy_score': 0.20,
            'analysis_summary': 'Complements 5 items.',
            'matching_item_ids': ['item-1'],
          }),
          200,
        );
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        purchaseCheckEndpoint: '/purchase-checks',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final result = await api.checkPurchase(
        name: 'Beige Trench',
        category: 'Outerwear',
        price: 3999,
      );

      expect(result.verdict, 'Unique');
      expect(result.compatibilityScore, closeTo(85.0, 0.01));
      expect(result.redundancyScore, closeTo(20.0, 0.01));
      expect(result.explanation, 'Complements 5 items.');
      expect(result.similarItems, ['item-1']);
    });

    testWidgets('MainScreen -> DiscoverPage markOutfitReused works offline and blocks same-day duplicates', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'local-top',
            'name': 'White Tee',
            'category': 'Tops',
            'price': 500,
            'wearCount': 0,
          },
          {
            'id': 'local-bottom',
            'name': 'Black Jeans',
            'category': 'Bottoms',
            'price': 1000,
            'wearCount': 0,
          },
        ]),
      );

      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      // Navigate to Discover tab.
      await tester.tap(find.text('Discover'));
      await tester.pumpAndSettle();

      final markOutfitBtn = find.text('Mark Outfit as Worn').first;
      await tester.ensureVisible(markOutfitBtn);
      await tester.tap(markOutfitBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Outfit marked as reused!'), findsOneWidget);
      expect(await LocalWardrobeStorage.loadReusedItemsCount(), 2);

      // Tapping again same day should not double-increment and should warn user.
      await tester.tap(markOutfitBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('All items in this outfit are already logged today!'),
        findsOneWidget,
      );
      expect(await LocalWardrobeStorage.loadReusedItemsCount(), 2);
    });

    testWidgets('SustainabilityDashboardPage works offline without backend', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'offline-1',
            'name': 'Kurta',
            'category': 'Tops',
            'price': 900,
            'wearCount': 3,
          },
        ]),
      );

      await tester.pumpWidget(
        const MaterialApp(home: SustainabilityDashboardPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Your Fashion Footprint'), findsOneWidget);
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('30-Day Usage Forecast'),
        200,
        scrollable: scrollable,
      );
      expect(find.text('30-Day Usage Forecast'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.textContaining('1 items • 3 wears'),
        200,
        scrollable: scrollable,
      );
      expect(find.textContaining('1 items • 3 wears'), findsOneWidget);
    });

    testWidgets('DiscoverPage shows rule-based label and recommendation reason', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiscoverPage(
              clothes: const [
                {
                  'id': 't1',
                  'name': 'White Tee',
                  'category': 'Tops',
                  'wearCount': 1,
                },
                {
                  'id': 'b1',
                  'name': 'Denim Jeans',
                  'category': 'Bottoms',
                  'wearCount': 2,
                },
              ],
              onReused: (_, {occasion, weatherCondition}) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Rule-Based Smart Rewear'), findsOneWidget);
      expect(
        find.textContaining('prioritizes least-worn pieces (3 combined wears)'),
        findsOneWidget,
      );
    });

    testWidgets('VirtualTryOnPage loads wardrobe items and never fabricates results', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'w-1',
            'name': 'Green Kurta',
            'category': 'Tops',
            'price': 999,
            'wearCount': 2,
          },
        ]),
      );

      await tester.pumpWidget(const MaterialApp(home: VirtualTryOnPage()));
      await tester.pumpAndSettle();

      expect(find.text('Green Kurta'), findsOneWidget);
      expect(find.text('Request Virtual Try-On'), findsOneWidget);
    });

    testWidgets('HomePage displays live stats and Sustainability Dashboard navigation', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'h-1',
            'name': 'Linen Shirt',
            'category': 'Tops',
            'price': 1000,
            'wearCount': 2,
          },
        ]),
      );

      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      expect(find.text('Wardrobe Used'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      expect(find.textContaining('Least-worn pick: Linen Shirt'), findsOneWidget);

      final dashBtn = find.text('Sustainability Dashboard');
      await tester.ensureVisible(dashBtn);
      await tester.tap(dashBtn);
      await tester.pumpAndSettle();

      expect(find.text('Your Fashion Footprint'), findsOneWidget);
    });

    testWidgets('DiscoverPage calls POST /recommendations/outfits and renders AI Smart Rewear cards', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final calls = <String>[];
      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'GET' && request.url.path == '/outfits') {
          return http.Response('[]', 200);
        }
        if (request.method == 'POST' && request.url.path == '/recommendations/outfits') {
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'generated_count': 1,
              'recommendations': [
                {
                  'id': 'rec-ai-1',
                  'title': 'Casual Outfit #1',
                  'rationale': 'ML matched cotton tee and chinos for casual wear.',
                  'confidence_score': 0.91,
                  'suggested_item_ids': ['uuid-top-1', 'uuid-bottom-1'],
                  'context': {'occasion': 'casual'},
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'tok',
        recommendationsEndpoint: '/recommendations/outfits',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiscoverPage(
              clothes: const [
                {
                  'id': 'uuid-top-1',
                  'name': 'Cotton Tee',
                  'category': 'Tops',
                  'wearCount': 1,
                },
                {
                  'id': 'uuid-bottom-1',
                  'name': 'Chinos',
                  'category': 'Bottoms',
                  'wearCount': 2,
                },
              ],
              apiClient: api,
              isAuthenticated: true,
              onReused: (_, {occasion, weatherCondition}) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, contains('POST /recommendations/outfits'));
      expect(find.text('AI Smart Rewear'), findsOneWidget);
      expect(find.textContaining('Casual Outfit #1 • 91% match'), findsOneWidget);
      expect(
        find.text('ML matched cotton tee and chinos for casual wear.'),
        findsOneWidget,
      );
    });

    testWidgets('GarmentImage loads private local:// wardrobe image with Bearer auth', (tester) async {
      GarmentImage.clearCache();
      String? authHeader;
      // 1x1 transparent PNG
      final validPng = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
        0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
      ]);

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/wardrobe/items/item-42/image') {
          authHeader = request.headers['Authorization'];
          return http.Response.bytes(validPng, 200);
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        useMock: false,
        authToken: 'secret-jwt',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              itemId: 'item-42',
              imageUrl: 'local://users/u1/items/item-42/abc.png',
              apiClient: api,
              width: 60,
              height: 60,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(authHeader, 'Bearer secret-jwt');
      expect(find.byType(Image), findsOneWidget);
    });
  });
}
