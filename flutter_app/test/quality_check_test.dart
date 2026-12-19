import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/virtual_try_on_page.dart';

class _QcPickerPlatform extends ImagePickerPlatform {
  final XFile file;
  _QcPickerPlatform(this.file);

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

  group('Final Quality Check — End-to-End Flows', () {
    testWidgets('all primary tabs and secondary screens navigate cleanly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      // Navigate via Daily Wear tab and back to Home
      await tester.tap(find.text('Daily Wear'));
      await tester.pumpAndSettle();
      expect(find.text('Daily Wear Log'), findsOneWidget);
      await tester.tap(find.text('Purchase Check'));
      await tester.pumpAndSettle();
      expect(find.text('Should I Buy This?'), findsOneWidget);

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();

      // Switch across primary NavigationBar tabs
      await tester.tap(find.text('Wardrobe'));
      await tester.pumpAndSettle();
      expect(find.text('0 Clothing Items'), findsOneWidget);

      await tester.tap(find.text('Discover'));
      await tester.pumpAndSettle();
      expect(find.text("Let's personalize your style"), findsOneWidget);
      await tester.tap(find.text('Prefer not to say'));
      await tester.pumpAndSettle();
      final continueBtn = find.widgetWithText(ElevatedButton, 'Continue');
      await tester.ensureVisible(continueBtn);
      await tester.tap(continueBtn);
      await tester.pumpAndSettle();
      expect(find.text('Discover Your Style'), findsOneWidget);

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      expect(find.text('Profile & Settings'), findsOneWidget);
      expect(find.text('Mock API Mode'), findsNothing);
      expect(find.byType(Switch), findsNothing);

      // Navigate Profile -> PurchaseCheckPage
      final buyCheckBtn = find.text('Check Before You Buy');
      await tester.ensureVisible(buyCheckBtn);
      await tester.tap(buyCheckBtn);
      await tester.pumpAndSettle();
      expect(find.text('Should I Buy This?'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Navigate Profile -> Virtual Try-On
      final tryOnBtn = find.text('Try-On');
      await tester.ensureVisible(tryOnBtn);
      await tester.tap(tryOnBtn);
      await tester.pumpAndSettle();
      expect(find.text('Try Before You Wear'), findsOneWidget);
    });

    testWidgets('Wardrobe CRUD, persistence across restart, and duplicate wear prevention work', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Wardrobe'));
      await tester.pumpAndSettle();

      // CREATE
      await tester.tap(find.text('Add Clothes'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Clothing name'),
        'Khaki Chinos',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Price (optional)'),
        '1800',
      );
      final saveBtn = find.widgetWithText(ElevatedButton, 'Save Clothing Item');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(find.text('1 Clothing Items'), findsOneWidget);
      expect(find.text('Khaki Chinos'), findsOneWidget);

      // Let the floating SnackBar dismiss so bottom card actions aren't covered.
      await tester.pump(const Duration(seconds: 5));

      // LOG WEAR + DUPLICATE PREVENTION
      final logWearBtn = find.text('Log Wear').first;
      await tester.ensureVisible(logWearBtn);
      await tester.pumpAndSettle();
      await tester.tap(logWearBtn);
      await tester.pumpAndSettle();
      expect(find.text('1 wears'), findsOneWidget);

      await tester.ensureVisible(logWearBtn);
      await tester.tap(logWearBtn);
      await tester.pumpAndSettle();
      expect(find.text('This item is already logged today!'), findsOneWidget);
      expect(find.text('1 wears'), findsOneWidget);

      // RESTART APP (fresh widget tree reading SharedPreferences)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Wardrobe'));
      await tester.pumpAndSettle();
      expect(find.text('Khaki Chinos'), findsOneWidget);
      expect(find.text('1 wears'), findsOneWidget);

      // DELETE WITH CONFIRMATION
      await tester.tap(find.byIcon(Icons.delete_outline).first);
      await tester.pumpAndSettle();
      expect(find.text('Delete clothing?'), findsOneWidget);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.text('0 Clothing Items'), findsOneWidget);
    });

    testWidgets('Favourite outfits persist across app restart', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'top-fav',
            'name': 'Ivory Kurta',
            'category': 'Tops',
            'wearCount': 1,
          },
          {
            'id': 'bot-fav',
            'name': 'Beige Trousers',
            'category': 'Bottoms',
            'wearCount': 1,
          },
        ]),
      );

      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Discover'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female'));
      await tester.pumpAndSettle();
      final continueBtn = find.widgetWithText(ElevatedButton, 'Continue');
      await tester.ensureVisible(continueBtn);
      await tester.tap(continueBtn);
      await tester.pumpAndSettle();

      final discoverScroll = find.descendant(
        of: find.byType(DiscoverPage),
        matching: find.byType(Scrollable),
      ).first;
      final favBtn = find.byIcon(Icons.favorite_border).first;
      await tester.scrollUntilVisible(
        favBtn,
        300,
        scrollable: discoverScroll,
      );
      await tester.tap(favBtn);
      await tester.pumpAndSettle();
      expect(await LocalWardrobeStorage.loadFavoriteOutfits(), isNotEmpty);

      // Restart app and confirm onboarding is skipped and favourite survives.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(const ReWearApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Discover'));
      await tester.pumpAndSettle();
      expect(find.text("Let's personalize your style"), findsNothing);
      expect(find.byIcon(Icons.favorite), findsWidgets);
    });

    testWidgets('Wardrobe Analytics calculates utilization %, total items, and unused alert without CPW', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();

      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 's-1',
            'name': 'Linen Blazer',
            'category': 'Outerwear',
            'price': 2000,
            'wearCount': 2,
          },
          {
            'id': 's-2',
            'name': 'Unworn Scarf',
            'category': 'Accessories',
            'price': 500,
            'wearCount': 0,
          },
        ]),
      );
      await prefs.setStringList(LocalWardrobeStorage.dailyWearKey(), ['s-1']);

      await tester.pumpWidget(
        const MaterialApp(home: WardrobeAnalyticsPage()),
      );
      await tester.pumpAndSettle();

      // 1 of 2 items worn -> 50.0% utilization, 2 total closet items, no CPW UI
      expect(find.text('50.0%'), findsOneWidget);
      expect(find.text('Total Closet Items'), findsOneWidget);
      expect(find.textContaining('CPW'), findsNothing);
      expect(find.textContaining('Cost Per Wear'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Unused clothing alert'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Unused clothing alert'), findsOneWidget);
      expect(find.textContaining('Unworn Scarf'), findsWidgets);
    });

    testWidgets('Purchase Check surfaces real API errors without mock scores and Virtual Try-On keeps validation guard', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.wardrobeKey,
        jsonEncode([
          {
            'id': 'pc-1',
            'name': 'Cotton Shirt',
            'category': 'shirt',
            'price': 1000,
            'wearCount': 2,
          },
        ]),
      );

      final api = ApiClient(
        authToken: 'tok',
        purchaseCheckEndpoint: '/purchase-checks',
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({'detail': 'Purchase-check ML service unavailable'}),
            503,
          ),
        ),
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PurchaseCheckPage(apiClient: api, isAuthenticated: true),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Item name (optional)'),
        'Cotton Shirt',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Price (₹)'),
        '1500',
      );
      final analyseBtn = find.text('Analyse Purchase');
      await tester.ensureVisible(analyseBtn);
      await tester.tap(analyseBtn);
      await tester.pumpAndSettle();
      expect(
        find.text('Upload a garment photo before running a purchase check.'),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      final validPng = Uint8List.fromList([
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
      final prevPicker = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = _QcPickerPlatform(
        XFile.fromData(validPng, name: 'cotton_shirt.png'),
      );
      addTearDown(() => ImagePickerPlatform.instance = prevPicker);

      await tester.ensureVisible(find.text('Upload purchase photo'));
      await tester.tap(find.text('Upload purchase photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from Gallery'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(analyseBtn);
      await tester.tap(analyseBtn);
      await tester.pumpAndSettle();

      expect(find.text('Your Purchase Analysis'), findsNothing);
      expect(find.textContaining('Purchase-check ML service unavailable'), findsWidgets);

      // Dismiss SnackBar before switching screens.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));

      // Virtual Try-On missing endpoint guard
      await tester.pumpWidget(const MaterialApp(home: VirtualTryOnPage()));
      await tester.pumpAndSettle();

      final tryBtn = find.text('Request Virtual Try-On');
      await tester.ensureVisible(tryBtn);
      await tester.tap(tryBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('Please upload your photo'), findsOneWidget);
    });

    test('ApiClient live FastAPI requests cover wardrobe, outfits, wear logs, purchase check, and analytics using configured baseUrl', () async {
      final requestedUrls = <String>[];
      final validPng = Uint8List.fromList([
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

      final mockHttp = MockClient((request) async {
        requestedUrls.add('${request.method} ${request.url}');
        if (request.method == 'POST' && request.url.path == '/wardrobe/items') {
          return http.Response(
            jsonEncode({
              'id': 'item-live-1',
              'name': 'Live Dress',
              'category': 'dress',
              'wear_count': 0,
            }),
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/outfits') {
          return http.Response(
            jsonEncode({
              'id': 'outfit-live-1',
              'name': 'Live Look',
              'clothing_item_ids': ['item-live-1'],
            }),
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/wear-logs') {
          return http.Response(
            jsonEncode({
              'id': 'log-live-1',
              'clothing_item_id': 'item-live-1',
              'worn_at': '2026-03-01T10:00:00Z',
            }),
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/purchase-checks') {
          return http.Response(
            jsonEncode({
              'id': 'pc-live-1',
              'item_name': 'Live Scarf',
              'redundancy_score': 0.25,
              'verdict': 'Unique',
              'compatibility_score': 0.88,
            }),
            201,
          );
        }
        if (request.method == 'GET' && request.url.path == '/analytics/overview') {
          return http.Response(
            jsonEncode({
              'total_wardrobe_items': 1,
              'total_outfits': 1,
              'total_wear_logs': 1,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'live-tok',
        baseUrl: 'http://127.0.0.1:8001',
        purchaseCheckEndpoint: '/purchase-checks',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final item = await api.addClothing(
        const ClothingItem(id: '', name: 'Live Dress', category: 'Dresses'),
      );
      expect(item.id, 'item-live-1');

      final outfit = await api.createOutfit(
        name: 'Live Look',
        clothingItemIds: [item.id],
      );
      expect(outfit.name, 'Live Look');

      final wearLogged = await api.logWear(item.id);
      expect(wearLogged, isTrue);

      final purchase = await api.checkPurchase(
        name: 'Live Scarf',
        imageBytes: validPng,
      );
      expect(purchase.verdict, 'Unique');

      final overview = await api.getAnalyticsOverview();
      expect(overview.totalWardrobeItems, 1);
      expect(
        requestedUrls,
        everyElement(contains('http://127.0.0.1:8001/')),
      );
    });
  });
}
