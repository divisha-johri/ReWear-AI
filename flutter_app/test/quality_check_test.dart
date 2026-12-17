import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/virtual_try_on_page.dart';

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
      expect(find.text('Mock API Mode'), findsOneWidget);

      // Toggle Mock API Mode switch
      final mockSwitch = find.byType(Switch);
      await tester.ensureVisible(mockSwitch);
      await tester.tap(mockSwitch);
      await tester.pumpAndSettle();
      expect(find.text('Switched to Mock API Mode.'), findsOneWidget);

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
        useMock: false,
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

    test('ApiClient mock mode covers wardrobe, outfits, wear logs, purchase check, and analytics', () async {
      final api = ApiClient(useMock: true);
      addTearDown(api.dispose);

      final item = await api.addClothing(
        const ClothingItem(id: '', name: 'Mock Dress', category: 'Dresses'),
      );
      expect(item.id, isNotEmpty);

      final outfit = await api.createOutfit(
        name: 'Mock Look',
        clothingItemIds: [item.id],
      );
      expect(outfit.name, 'Mock Look');

      final wearLogged = await api.logWear(item.id);
      expect(wearLogged, isTrue);

      final purchase = await api.checkPurchase(name: 'Mock Scarf');
      expect(purchase.verdict, isNotEmpty);

      final overview = await api.getAnalyticsOverview();
      expect(overview.totalWardrobeItems, greaterThan(0));
    });
  });
}
