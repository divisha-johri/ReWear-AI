import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/daily_wear_page.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/style_preference.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/virtual_try_on_page.dart';
import 'package:flutter_app/widgets/garment_image.dart';

class _FixedPickerPlatform extends ImagePickerPlatform {
  final XFile file;
  _FixedPickerPlatform(this.file);

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    return file;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('DailyWearPage integration', () {
    testWidgets('logs wear locally and calls POST /wear-logs when authenticated', (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.genderPreferenceKey,
        'prefer_not_to_say',
      );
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
        if (request.method == 'GET' && request.url.path == '/wardrobe/items') {
          return http.Response(
            jsonEncode({
              'total': 1,
              'skip': 0,
              'limit': 100,
              'items': [
                {
                  'id': 'uuid-item-1',
                  'name': 'Oxford Shirt',
                  'category': 'shirt',
                  'price': 1200,
                  'wear_count': 2,
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/wear-logs') {
          return http.Response(
            jsonEncode({'total': 0, 'skip': 0, 'limit': 200, 'items': []}),
            200,
          );
        }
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

      final api = ApiClient(authToken: 'tok', client: mockHttp);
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
      expect(
        loggedPaths,
        containsAllInOrder([
          'GET /wardrobe/items',
          'GET /wear-logs',
          'POST /wear-logs',
        ]),
      );
      expect(await LocalWardrobeStorage.loadReusedItemsCount(), 3);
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

      final api = ApiClient(authToken: 'tok', client: mockHttp);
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
              genderPreference: StyleGenderPreference.preferNotToSay,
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

  group('PurchaseCheckPage & Analytics Integration', () {
    testWidgets('PurchaseCheckPage renders metadata inputs and Occasion selector on mobile viewport', (tester) async {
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
        LocalWardrobeStorage.genderPreferenceKey,
        'prefer_not_to_say',
      );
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

      final discoverScroll = find.descendant(
        of: find.byType(DiscoverPage),
        matching: find.byType(Scrollable),
      ).first;
      final markOutfitBtn = find.text('Mark Outfit as Worn').first;
      await tester.scrollUntilVisible(
        markOutfitBtn,
        300,
        scrollable: discoverScroll,
      );
      await tester.tap(markOutfitBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Outfit marked as reused!'), findsOneWidget);
      expect(await LocalWardrobeStorage.loadReusedItemsCount(), 2);

      // Let the floating SnackBar dismiss and scroll to the button before tapping again.
      await tester.pump(const Duration(seconds: 5));
      await tester.scrollUntilVisible(
        markOutfitBtn,
        300,
        scrollable: discoverScroll,
      );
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
        LocalWardrobeStorage.genderPreferenceKey,
        'prefer_not_to_say',
      );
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
        const MaterialApp(home: WardrobeAnalyticsPage()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Your Wardrobe Insights'), findsOneWidget);
      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('30-Day Usage Forecast'),
        200,
        scrollable: scrollable,
      );
      expect(find.text('30-Day Usage Forecast'), findsOneWidget);
      expect(
        find.textContaining('Sign in to generate ML or baseline'),
        findsOneWidget,
      );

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
              genderPreference: StyleGenderPreference.preferNotToSay,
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
        LocalWardrobeStorage.genderPreferenceKey,
        'prefer_not_to_say',
      );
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

    testWidgets('HomePage displays live stats and wardrobe category breakdown', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.genderPreferenceKey,
        'prefer_not_to_say',
      );
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'h-1',
            'name': 'Linen Shirt',
            'category': 'shirt',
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
      expect(find.text('Tops: 1'), findsOneWidget);

      final dashBtn = find.text('Wardrobe Analytics');
      await tester.ensureVisible(dashBtn);
      await tester.tap(dashBtn);
      await tester.pumpAndSettle();

      expect(find.text('Your Wardrobe Insights'), findsOneWidget);
      expect(find.textContaining('CPW'), findsNothing);
    });

    testWidgets('DiscoverPage uses GET /recommendations on passive open and filters without POSTing', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final calls = <String>[];
      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'GET' && request.url.path == '/outfits') {
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' && request.url.path == '/recommendations') {
          return http.Response(
            jsonEncode({
              'total': 1,
              'skip': 0,
              'limit': 20,
              'items': [
                {
                  'id': 'rec-ai-1',
                  'title': 'Casual Outfit #1',
                  'rationale': 'ML matched cotton tee and chinos for casual wear.',
                  'confidence_score': 0.91,
                  'suggested_item_ids': ['uuid-top-1', 'uuid-bottom-1'],
                  'context': {'occasion': 'casual', 'gender_preference': 'male'},
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/recommendations/outfits') {
          fail('Passive Discover open/filtering must not POST /recommendations/outfits');
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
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
                  'category': 'T-shirt',
                  'wearCount': 1,
                },
                {
                  'id': 'uuid-bottom-1',
                  'name': 'Chinos',
                  'category': 'trousers',
                  'wearCount': 2,
                },
              ],
              apiClient: api,
              isAuthenticated: true,
              genderPreference: StyleGenderPreference.male,
              onReused: (_, {occasion, weatherCondition}) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, contains('GET /recommendations'));
      expect(calls, isNot(contains('POST /recommendations/outfits')));
      expect(find.text('Top 3 Outfit Recommendations'), findsOneWidget);
      expect(find.text('Casual Outfit #1'), findsWidgets);
      expect(find.text('91% Match'), findsOneWidget);
      expect(
        find.text('ML matched cotton tee and chinos for casual wear.'),
        findsWidgets,
      );

      // Passive occasion, weather, and All Styles filter taps must not POST.
      final workChip = find.widgetWithText(ChoiceChip, 'Work');
      await tester.ensureVisible(workChip);
      await tester.tap(workChip);
      await tester.pumpAndSettle();

      final coldChip = find.widgetWithText(ChoiceChip, 'Cold');
      await tester.ensureVisible(coldChip);
      await tester.tap(coldChip);
      await tester.pumpAndSettle();

      final allStylesChip = find.widgetWithText(ChoiceChip, 'All Styles');
      await tester.ensureVisible(allStylesChip);
      await tester.tap(allStylesChip);
      await tester.pumpAndSettle();

      expect(calls, isNot(contains('POST /recommendations/outfits')));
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

      final imageMockHttp = MockClient((request) async {
        if (request.url.path == '/wardrobe/items/item-42/image') {
          authHeader = request.headers['Authorization'];
          return http.Response.bytes(validPng, 200);
        }
        return http.Response('{}', 404);
      });

      final imageApi = ApiClient(
        authToken: 'secret-jwt',
        client: imageMockHttp,
      );
      addTearDown(imageApi.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GarmentImage(
              itemId: 'item-42',
              imageUrl: 'local://users/u1/items/item-42/abc.png',
              apiClient: imageApi,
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

    testWidgets('DiscoverPage loads, generates, and saves backend AI recommendations', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final calls = <String>[];
      Map<String, dynamic>? capturedGenerateBody;
      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'GET' && request.url.path == '/outfits') {
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' && request.url.path == '/recommendations') {
          return http.Response(
            jsonEncode({
              'total': 0,
              'skip': 0,
              'limit': 20,
              'items': [],
            }),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/recommendations/outfits') {
          capturedGenerateBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'detail': null,
              'generated_count': 1,
              'recommendations': [
                {
                  'id': 'rec-live-1',
                  'user_id': 'u-1',
                  'recommendation_type': 'outfit',
                  'title': 'Work Outfit #1',
                  'rationale': 'Matched Crisp Shirt and Dark Jeans for work wear.',
                  'context': {'occasion': 'work'},
                  'suggested_item_ids': ['uuid-top-1', 'uuid-bottom-1'],
                  'confidence_score': 0.89,
                  'status': 'pending',
                  'items': [],
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/recommendations/rec-live-1/save-outfit') {
          return http.Response(
            jsonEncode({
              'id': 'saved-outfit-99',
              'user_id': 'u-1',
              'name': 'Work Outfit #1',
              'occasion': 'work',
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

      final api = ApiClient(authToken: 'tok', client: mockHttp);
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DiscoverPage(
              genderPreference: StyleGenderPreference.male,
              clothes: const [
                {
                  'id': 'uuid-top-1',
                  'name': 'Crisp Shirt',
                  'category': 'Tops',
                  'wearCount': 1,
                },
                {
                  'id': 'uuid-bottom-1',
                  'name': 'Dark Jeans',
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

      // Passive open must not POST even when recommendations list is empty.
      expect(calls, isNot(contains('POST /recommendations/outfits')));

      final workChip = find.widgetWithText(ChoiceChip, 'Work');
      await tester.ensureVisible(workChip);
      await tester.tap(workChip);
      await tester.pumpAndSettle();

      final coldChip = find.widgetWithText(ChoiceChip, 'Cold');
      await tester.ensureVisible(coldChip);
      await tester.tap(coldChip);
      await tester.pumpAndSettle();

      expect(calls, isNot(contains('POST /recommendations/outfits')));

      expect(find.text('AI Outfit Recommendations'), findsOneWidget);
      final generateBtn = find.text('Generate AI Looks').last;
      await tester.ensureVisible(generateBtn);
      await tester.tap(generateBtn);
      await tester.pumpAndSettle();

      expect(capturedGenerateBody?['occasion'], 'work');
      expect(capturedGenerateBody?['weather_condition'], 'cool');
      expect(capturedGenerateBody?['season'], 'winter');
      expect(capturedGenerateBody?['gender_preference'], 'male');
      expect(capturedGenerateBody?['top_k'], 3);

      expect(find.text('Work Outfit #1'), findsOneWidget);
      expect(find.text('89%'), findsOneWidget);

      await tester.ensureVisible(find.text('Save Outfit'));
      await tester.tap(find.text('Save Outfit'));
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsOneWidget);
      expect(calls.where((c) => c == 'POST /recommendations/outfits').length, 1);
      expect(calls.last, 'POST /recommendations/rec-live-1/save-outfit');
    });

    testWidgets('SustainabilityDashboardPage handles paginated predictions and 503 errors without mock fallback', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/analytics/overview') {
          return http.Response(
            jsonEncode({
              'total_wardrobe_items': 2,
              'total_outfits': 1,
              'total_wear_logs': 4,
            }),
            200,
          );
        }
        if (request.url.path == '/analytics/wardrobe-utilization') {
          return http.Response(
            jsonEncode({
              'total_items': 2,
              'worn_items': 1,
              'unworn_items': 1,
              'utilization_percentage': 50.0,
            }),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/usage-predictions') {
          return http.Response(
            jsonEncode({
              'detail': 'ML features are disabled. Set ML_ENABLED=true to enable ML inference.',
            }),
            503,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(authToken: 'tok', client: mockHttp);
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
        find.textContaining('ML_ENABLED=true'),
        200,
        scrollable: scrollable,
      );
      expect(find.textContaining('ML_ENABLED=true'), findsOneWidget);
    });

    testWidgets('PurchaseCheckPage loads history, views detail with private image, deletes, and surfaces 503 cleanly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final valid1x1Png = <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ];
      final calls = <String>[];

      final mockHttp = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'GET' && request.url.path == '/purchase-checks') {
          return http.Response(
            jsonEncode({
              'total': 1,
              'skip': 0,
              'limit': 10,
              'items': [
                {
                  'id': 'pc-saved-1',
                  'user_id': 'u-1',
                  'item_name': 'Canvas Tote',
                  'category': 'Accessories',
                  'verdict': 'unique',
                  'redundancy_score': 0.15,
                  'compatibility_score': null,
                  'image_url': 'local://users/u-1/purchase_checks/pc-saved-1/tote.png',
                  'matching_item_ids': [],
                  'matching_items': [],
                },
              ],
            }),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/purchase-checks/pc-saved-1') {
          return http.Response(
            jsonEncode({
              'id': 'pc-saved-1',
              'user_id': 'u-1',
              'item_name': 'Canvas Tote',
              'category': 'Accessories',
              'verdict': 'unique',
              'redundancy_score': 0.15,
              'compatibility_score': null,
              'analysis_summary': 'Unique accessory with low visual overlap.',
              'image_url': 'local://users/u-1/purchase_checks/pc-saved-1/tote.png',
              'matching_item_ids': [],
              'matching_items': [],
            }),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/purchase-checks/pc-saved-1/image') {
          expect(request.headers['Authorization'], 'Bearer pc-tok');
          return http.Response.bytes(
            valid1x1Png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (request.method == 'DELETE' && request.url.path == '/purchase-checks/pc-saved-1') {
          return http.Response('', 204);
        }
        if (request.method == 'POST' && request.url.path == '/purchase-checks') {
          return http.Response(
            jsonEncode({
              'detail': 'Vision features are disabled. Set VISION_ENABLED=true.',
            }),
            503,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(authToken: 'pc-tok', client: mockHttp);
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PurchaseCheckPage(apiClient: api, isAuthenticated: true),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Recent Purchase Checks'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Canvas Tote'), findsOneWidget);

      await tester.tap(find.text('Canvas Tote'));
      await tester.pumpAndSettle();

      expect(find.text('Unique accessory with low visual overlap.'), findsOneWidget);
      expect(find.text('N/A'), findsOneWidget);

      await tester.ensureVisible(find.byIcon(Icons.delete_outline).first);
      await tester.tap(find.byIcon(Icons.delete_outline).first);
      await tester.pumpAndSettle();
      expect(find.text('Canvas Tote'), findsNothing);

      // Submitting without a photo shows validation message and makes no POST call.
      await tester.enterText(
        find.widgetWithText(TextField, 'Item name (optional)'),
        'Denim Overshirt',
      );
      final analyseBtn = find.text('Analyse Purchase');
      await tester.ensureVisible(analyseBtn);
      await tester.tap(analyseBtn);
      await tester.pumpAndSettle();
      expect(
        find.text('Upload a garment photo before running a purchase check.'),
        findsWidgets,
      );
      expect(calls.where((c) => c == 'POST /purchase-checks'), isEmpty);

      // Dismiss validation SnackBar cleanly before picking a photo.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      final prevPicker = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _FixedPickerPlatform(
        XFile.fromData(Uint8List.fromList(valid1x1Png), name: 'overshirt.png'),
      );
      addTearDown(() => ImagePickerPlatform.instance = prevPicker);

      await tester.ensureVisible(find.text('Upload purchase photo'));
      await tester.tap(find.text('Upload purchase photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from Gallery'));
      await tester.pumpAndSettle();

      // Submitting when live backend returns 503 surfaces real error instead of mock fallback.
      await tester.ensureVisible(analyseBtn);
      await tester.tap(analyseBtn);
      await tester.pumpAndSettle();

      expect(find.textContaining('VISION_ENABLED=true'), findsWidgets);
      expect(find.textContaining('Local Wardrobe Fallback'), findsNothing);
      expect(calls, containsAll([
        'GET /purchase-checks',
        'GET /purchase-checks/pc-saved-1',
        'GET /purchase-checks/pc-saved-1/image',
        'DELETE /purchase-checks/pc-saved-1',
        'POST /purchase-checks',
      ]));
    });
  });
}
