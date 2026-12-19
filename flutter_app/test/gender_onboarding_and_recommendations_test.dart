import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/style_preference.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/services/outfit_recommendation_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('Gender Onboarding & Persistence', () {
    testWidgets(
      'asks gender before first Discover recommendations and remembers selection after restart',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(const ReWearApp());
        await tester.pumpAndSettle();

        // Opening Discover for the first time shows Gender Selection onboarding.
        await tester.tap(find.text('Discover'));
        await tester.pumpAndSettle();

        expect(find.text("Let's personalize your style"), findsOneWidget);
        expect(
          find.text(
            'Tell us your style preference so we can recommend outfits that suit you.',
          ),
          findsOneWidget,
        );
        expect(find.text('Male'), findsOneWidget);
        expect(find.text('Female'), findsOneWidget);
        expect(find.text('Prefer not to say'), findsOneWidget);

        // Continue is disabled until an option is selected.
        final continueBtnFinder =
            find.widgetWithText(ElevatedButton, 'Continue');
        expect(tester.widget<ElevatedButton>(continueBtnFinder).onPressed, isNull);

        // Select Male and continue.
        await tester.tap(find.text('Male'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<ElevatedButton>(continueBtnFinder).onPressed,
          isNotNull,
        );

        await tester.ensureVisible(continueBtnFinder);
        await tester.tap(continueBtnFinder);
        await tester.pumpAndSettle();

        // Smoothly shows personalized Discover screen with Top 3 recommendations.
        expect(find.text('Discover Your Style'), findsOneWidget);
        expect(find.text('Top 3 Outfit Recommendations'), findsOneWidget);
        expect(find.text("Men's Edit"), findsWidgets);
        expect(
          await LocalWardrobeStorage.loadGenderPreference(),
          StyleGenderPreference.male,
        );

        // Navigating away and back to Discover does not ask again.
        await tester.tap(find.text('Home'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discover'));
        await tester.pumpAndSettle();
        expect(find.text("Let's personalize your style"), findsNothing);
        expect(find.text('Top 3 Outfit Recommendations'), findsOneWidget);

        // Simulating full app restart preserves preference and skips onboarding.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.pumpWidget(const ReWearApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Discover'));
        await tester.pumpAndSettle();
        expect(find.text("Let's personalize your style"), findsNothing);
        expect(find.text('Discover Your Style'), findsOneWidget);
        expect(find.text("Men's Edit"), findsWidgets);
      },
    );

    testWidgets(
      'supports Female and Prefer not to say onboarding and editing in Profile',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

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

        expect(find.text("Women's Edit"), findsWidgets);
        expect(find.text("Women's Style"), findsWidgets);
        expect(
          await LocalWardrobeStorage.loadGenderPreference(),
          StyleGenderPreference.female,
        );

        // Edit preference from Profile -> Style & Recommendation Settings.
        await tester.tap(find.text('Home'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Profile'));
        await tester.pumpAndSettle();
        expect(find.text('Style Preference'), findsOneWidget);

        final changeBtn = find.text('Change Style Preference');
        await tester.ensureVisible(changeBtn);
        await tester.tap(changeBtn);
        await tester.pumpAndSettle();

        expect(find.text("Let's personalize your style"), findsOneWidget);
        await tester.tap(find.text('Prefer not to say'));
        await tester.pumpAndSettle();

        final saveBtn = find.widgetWithText(ElevatedButton, 'Continue');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(
          await LocalWardrobeStorage.loadGenderPreference(),
          StyleGenderPreference.preferNotToSay,
        );
        expect(
          find.text('Style preference updated to Prefer not to say.'),
          findsOneWidget,
        );

        // Return to Home and switch to Discover to verify updated Unisex & Inclusive Edit.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discover'));
        await tester.pumpAndSettle();
        expect(find.text('Unisex & Inclusive Edit'), findsWidgets);
      },
    );
  });

  group('Gender-Specific Recommendation Filtering & Wore This Today', () {
    test('returns 3 gender-specific looks for Male, Female, and Prefer not to say', () async {
      final maleCasual = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.male,
        occasion: 'Casual',
        weather: 'Any weather',
        wardrobe: const [],
      );
      expect(maleCasual.usedBackendApi, isFalse);
      expect(maleCasual.topLooks.length, 3);
      expect(maleCasual.topLooks.first.genderCategory, StyleGenderPreference.male);

      final femaleEthnic = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.female,
        occasion: 'Ethnic',
        weather: 'Hot',
        wardrobe: const [],
      );
      expect(femaleEthnic.topLooks.length, 3);
      expect(
        femaleEthnic.topLooks.first.genderCategory,
        StyleGenderPreference.female,
      );
      expect(femaleEthnic.topLooks.first.occasion, 'Ethnic');

      final unisexStreet = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.preferNotToSay,
        occasion: 'Streetwear',
        weather: 'Cold',
        wardrobe: const [],
      );
      expect(unisexStreet.topLooks.length, 3);
      expect(
        unisexStreet.topLooks.first.genderCategory,
        StyleGenderPreference.preferNotToSay,
      );
      expect(unisexStreet.topLooks.first.occasion, 'Streetwear');

      // Users can explore other styles regardless of saved preference.
      final exploreWomen = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.male,
        styleOverride: StyleGenderPreference.female,
        occasion: 'Western',
        weather: 'Any weather',
        wardrobe: const [],
      );
      expect(
        exploreWomen.topLooks.first.genderCategory,
        StyleGenderPreference.female,
      );
    });

    test('passes gender_preference, occasion, and weather to backend API when configured', () async {
      Uri? capturedUri;
      final mockHttp = MockClient((request) async {
        capturedUri = request.url;
        return http.Response(
          jsonEncode([
            {
              'id': 'api-rec-1',
              'title': 'API Curated Ethnic Set',
              'occasion': 'Ethnic',
              'description': 'Fetched from backend recommendation route.',
              'clothing_item_ids': <String>[],
              'compatibility_score': 0.94,
            },
          ]),
          200,
        );
      });

      final api = ApiClient(
        authToken: 'tok',
        recommendationsEndpoint: '/recommendations',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      final result = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.female,
        occasion: 'Ethnic',
        weather: 'Hot',
        wardrobe: const [],
        apiClient: api,
        isAuthenticated: true,
      );

      expect(result.usedBackendApi, isTrue);
      expect(result.topLooks.first.title, 'API Curated Ethnic Set');
      expect(capturedUri?.queryParameters['gender_preference'], 'female');
      expect(capturedUri?.queryParameters['occasion'], 'ethnic');
      expect(capturedUri?.queryParameters['weather_condition'], 'hot');

      // Even if recommendationsEndpoint points to /recommendations/outfits,
      // passive top-recommendation fetching must still use read-only GET, and
      // when backend succeeds with 0 matches it returns an empty list rather
      // than silently injecting mock lookbook entries.
      final methods = <String>[];
      final outfitsConfiguredClient = MockClient((request) async {
        methods.add('${request.method} ${request.url.path}');
        return http.Response(
          jsonEncode({'total': 0, 'skip': 0, 'limit': 20, 'items': []}),
          200,
        );
      });
      final apiOutfits = ApiClient(
        authToken: 'tok',
        recommendationsEndpoint: '/recommendations/outfits',
        client: outfitsConfiguredClient,
      );
      addTearDown(apiOutfits.dispose);

      final passiveEmpty = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.male,
        occasion: 'Casual',
        weather: 'Any weather',
        wardrobe: const [],
        apiClient: apiOutfits,
        isAuthenticated: true,
      );
      expect(passiveEmpty.usedBackendApi, isTrue);
      expect(passiveEmpty.topLooks, isEmpty);
      expect(passiveEmpty.errorMessage, isNull);
      expect(methods, ['GET /recommendations']);

      // On HTTP failure while authenticated, surface the error and never fall
      // back to mock lookbook outfits.
      var expiredCalls = 0;
      final errorClient = MockClient((request) async {
        return http.Response(jsonEncode({'detail': 'Session expired'}), 401);
      });
      final errorApi = ApiClient(
        authToken: 'expired-tok',
        client: errorClient,
      );
      addTearDown(errorApi.dispose);
      final errorResult = await OutfitRecommendationService.fetchTopRecommendations(
        userPreference: StyleGenderPreference.male,
        occasion: 'Casual',
        weather: 'Hot',
        wardrobe: const [],
        apiClient: errorApi,
        isAuthenticated: true,
        onSessionExpired: () async => expiredCalls++,
      );
      expect(errorResult.usedBackendApi, isFalse);
      expect(errorResult.topLooks, isEmpty);
      expect(errorResult.errorMessage, contains('Session expired'));
      expect(errorResult.sessionExpired, isTrue);
      expect(expiredCalls, 1);
    });

    testWidgets(
      'Discover filters by occasion, weather, All Styles, and logs Wore This Today',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          LocalWardrobeStorage.genderPreferenceKey,
          'male',
        );

        await tester.pumpWidget(const ReWearApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Discover'));
        await tester.pumpAndSettle();

        // Honest offline style guide notice is shown when signed out.
        expect(find.textContaining('Offline style guide active'), findsOneWidget);

        // Switch occasion to Traditional and weather to Hot.
        final traditionalChip = find.widgetWithText(ChoiceChip, 'Traditional');
        await tester.ensureVisible(traditionalChip);
        await tester.tap(traditionalChip);
        await tester.pumpAndSettle();
        expect(find.text('Ivory Cotton Kurta & Churidar'), findsOneWidget);

        final hotChip = find.widgetWithText(ChoiceChip, 'Hot');
        await tester.ensureVisible(hotChip);
        await tester.tap(hotChip);
        await tester.pumpAndSettle();

        // Explore All Styles freely even with Male saved preference.
        final allStylesChip = find.widgetWithText(ChoiceChip, 'All Styles');
        await tester.ensureVisible(allStylesChip);
        await tester.tap(allStylesChip);
        await tester.pumpAndSettle();
        expect(find.text('ALL STYLES LOOKBOOK'), findsOneWidget);

        // Tap Wore This Today on #1 Top Pick.
        final woreBtn = find.text('Wore This Today').first;
        await tester.ensureVisible(woreBtn);
        await tester.tap(woreBtn);
        await tester.pumpAndSettle();

        expect(find.text('Worn Today ✓'), findsWidgets);
        expect(await LocalWardrobeStorage.loadReusedItemsCount(), 1);
      },
    );
  });
}
