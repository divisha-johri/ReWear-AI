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
import 'package:flutter_app/models/style_preference.dart';
import 'package:flutter_app/pages/discover_page.dart';
import 'package:flutter_app/pages/purchase_check_page.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/outfit_recommendation_service.dart';
import 'package:flutter_app/services/private_image_cache.dart';
import 'package:flutter_app/sustainability_dashboard_page.dart';
import 'package:flutter_app/widgets/garment_image.dart';
import 'package:flutter_app/widgets/outfit_visual_preview.dart';

class _TestPickerPlatform extends ImagePickerPlatform {
  final XFile file;
  _TestPickerPlatform(this.file);

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    return file;
  }
}

final Uint8List _valid1x1Png = Uint8List.fromList([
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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    GarmentImage.clearCache();
    PrivateImageCache.instance.clear();
  });

  group('Phase 10B Full-Stack Integration Tests', () {
    testWidgets(
      'OutfitVisualPreview renders local:// private images with Bearer auth and degrades safely on 404',
      (tester) async {
        final imageAuthHeaders = <String, String?>{};
        final mockHttp = MockClient((request) async {
          imageAuthHeaders[request.url.path] = request.headers['Authorization'];
          if (request.url.path == '/wardrobe/items/item-1/image') {
            return http.Response.bytes(
              _valid1x1Png,
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          return http.Response(jsonEncode({'detail': 'Not found'}), 404);
        });

        final api = ApiClient(authToken: 'secret-jwt', client: mockHttp);
        addTearDown(api.dispose);

        const look = CuratedOutfitLook(
          id: 'look-1',
          title: 'Smart Work Look',
          description: 'Clean minimal layering',
          occasion: 'Work',
          weatherTags: ['Any weather'],
          genderCategory: StyleGenderPreference.male,
          pieces: [
            OutfitPieceVisual(
              name: 'Crisp White Shirt',
              category: 'shirt',
              swatchColor: Colors.white,
              icon: Icons.checkroom_outlined,
            ),
            OutfitPieceVisual(
              name: 'Tailored Navy Chinos',
              category: 'trousers',
              swatchColor: Colors.blueGrey,
              icon: Icons.straighten_outlined,
            ),
          ],
          matchedWardrobeItems: [
            {
              'id': 'item-1',
              'name': 'Crisp White Shirt',
              'category': 'shirt',
              'imageUrl': 'local://item-1',
            },
            {
              'id': 'item-missing',
              'name': 'Tailored Navy Chinos',
              'category': 'trousers',
              'imageUrl': 'local://item-missing',
            },
          ],
          isMockData: false,
          sourceLabel: 'Backend AI Recommender',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OutfitVisualPreview(look: look, apiClient: api),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(imageAuthHeaders['/wardrobe/items/item-1/image'], 'Bearer secret-jwt');
        expect(
          imageAuthHeaders['/wardrobe/items/item-missing/image'],
          'Bearer secret-jwt',
        );
        // One authentic image rendered for item-1, plus fallback icon for missing item.
        expect(find.byType(Image), findsOneWidget);
        expect(find.byType(GarmentImage), findsNWidgets(2));
        expect(find.byIcon(Icons.checkroom_outlined), findsOneWidget);
      },
    );

    testWidgets(
      'WardrobeAnalyticsPage loads all /analytics/* endpoints, switches forecast mode, deletes predictions, and renders local:// insight image',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final requestedModes = <String>[];
        var deletedId = '';
        String? insightImageAuth;

        final mockHttp = MockClient((request) async {
          if (request.url.path == '/analytics/overview') {
            return http.Response(
              jsonEncode({
                'total_wardrobe_items': 4,
                'total_outfits': 2,
                'total_wear_logs': 15,
                'most_worn_item': {
                  'id': 'item-top',
                  'name': 'Cloud White Shirt',
                  'category': 'shirt',
                  'color': 'White',
                  'wear_count': 9,
                },
                'least_worn_item': {
                  'id': 'item-low',
                  'name': 'Velvet Jacket',
                  'category': 'jacket',
                  'color': 'Olive',
                  'wear_count': 0,
                },
              }),
              200,
            );
          }
          if (request.url.path == '/analytics/wardrobe-utilization') {
            return http.Response(
              jsonEncode({
                'total_items': 4,
                'worn_items': 3,
                'unworn_items': 1,
                'utilization_percentage': 75.0,
              }),
              200,
            );
          }
          if (request.url.path == '/analytics/wardrobe-distribution') {
            return http.Response(
              jsonEncode({
                'total_items': 4,
                'by_category': [
                  {'label': 'shirt', 'count': 2},
                  {'label': 'jacket', 'count': 2},
                ],
                'by_color': [],
                'by_season': [],
              }),
              200,
            );
          }
          if (request.url.path == '/analytics/wear-frequency') {
            return http.Response(
              jsonEncode({
                'year': 2026,
                'total_wears': 15,
                'months': [
                  {'year': 2026, 'month': 4, 'period': '2026-04', 'wear_count': 15},
                ],
              }),
              200,
            );
          }
          if (request.url.path == '/analytics/unused-items') {
            return http.Response(
              jsonEncode({
                'total': 1,
                'skip': 0,
                'limit': 50,
                'days': 30,
                'items': [
                  {
                    'id': 'item-low',
                    'name': 'Velvet Jacket',
                    'category': 'jacket',
                    'wear_count': 0,
                  },
                ],
              }),
              200,
            );
          }
          if (request.method == 'GET' && request.url.path == '/wardrobe/items') {
            return http.Response(
              jsonEncode({
                'total': 1,
                'skip': 0,
                'limit': 100,
                'items': [
                  {
                    'id': 'item-top',
                    'name': 'Cloud White Shirt',
                    'category': 'shirt',
                    'wear_count': 9,
                    'image_url': 'local://item-top',
                  },
                ],
              }),
              200,
            );
          }
          if (request.url.path == '/wardrobe/items/item-top/image') {
            insightImageAuth = request.headers['Authorization'];
            return http.Response.bytes(
              _valid1x1Png,
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          if (request.method == 'GET' && request.url.path == '/usage-predictions') {
            return http.Response(
              jsonEncode({
                'total': 1,
                'skip': 0,
                'limit': 100,
                'items': [
                  {
                    'id': 'pred-1',
                    'clothing_item_id': 'item-top',
                    'prediction_horizon_days': 30,
                    'predicted_wears': 6.4,
                    'utilization_tier': 'high',
                    'factors': {'mode': 'ml'},
                    'clothing_item': {
                      'id': 'item-top',
                      'name': 'Cloud White Shirt',
                      'category': 'shirt',
                    },
                  },
                ],
              }),
              200,
            );
          }
          if (request.method == 'POST' && request.url.path == '/usage-predictions') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final mode = body['mode'].toString();
            requestedModes.add(mode);
            return http.Response(
              jsonEncode({
                'status': 'ok',
                'predictions': [
                  {
                    'id': 'pred-2',
                    'clothing_item_id': 'item-top',
                    'prediction_horizon_days': 30,
                    'predicted_wears': 5.2,
                    'utilization_tier': 'medium',
                    'factors': {'mode': mode},
                    'clothing_item': {
                      'id': 'item-top',
                      'name': 'Cloud White Shirt',
                      'category': 'shirt',
                    },
                  },
                ],
                'insufficient_data_items': [
                  {
                    'clothing_item_id': 'item-low',
                    'name': 'Velvet Jacket',
                    'category': 'jacket',
                    'observed_logs': 1,
                    'minimum_required_logs': 2,
                    'message': 'Needs at least 2 wear logs',
                  },
                ],
                'forecasted_count': 1,
                'not_enough_data_count': 1,
              }),
              200,
            );
          }
          if (request.method == 'DELETE' && request.url.path == '/usage-predictions/pred-2') {
            deletedId = 'pred-2';
            return http.Response('', 204);
          }
          return http.Response('{}', 404);
        });

        final api = ApiClient(authToken: 'tok-analytics', client: mockHttp);
        addTearDown(api.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: WardrobeAnalyticsPage(apiClient: api, isAuthenticated: true),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('75.0%'), findsOneWidget);

        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('Cloud White Shirt • 9 wears'),
          200,
          scrollable: scrollable,
        );
        expect(find.text('Cloud White Shirt • 9 wears'), findsOneWidget);
        expect(insightImageAuth, 'Bearer tok-analytics');

        await tester.scrollUntilVisible(
          find.text('Baseline'),
          200,
          scrollable: scrollable,
        );
        await tester.tap(find.text('Baseline'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Refresh Forecast'));
        await tester.pumpAndSettle();

        expect(requestedModes, ['baseline']);
        await tester.ensureVisible(find.text('Items needing more wear logs'));
        expect(find.textContaining('Velvet Jacket'), findsWidgets);
        expect(find.textContaining('Needs more wears'), findsOneWidget);

        await tester.drag(scrollable, const Offset(0, 150));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Delete prediction'));
        await tester.pumpAndSettle();
        expect(deletedId, 'pred-2');
      },
    );

    testWidgets(
      'PurchaseCheckPage displays zero/null compatibility correctly, verdict labels, and vision breakdown',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var callCount = 0;
        final mockHttp = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/purchase-checks') {
            return http.Response(
              jsonEncode({'total': 0, 'skip': 0, 'limit': 10, 'items': []}),
              200,
            );
          }
          if (request.method == 'POST' && request.url.path == '/purchase-checks') {
            callCount++;
            return http.Response(
              jsonEncode({
                'id': 'pc-$callCount',
                'user_id': 'user-1',
                'item_name': 'Olive Overshirt',
                'category': 'shirt',
                'color': 'Olive',
                'brand': 'Uniqlo',
                'price': 2499.0,
                'redundancy_score': 0.15,
                'compatibility_score': callCount == 1 ? 0.0 : null,
                'verdict': 'unique',
                'analysis_summary': 'Distinct color and pairs with existing jeans.',
                'matching_outfit_count': 2,
                'top_matching_outfits': [
                  {'title': 'Weekend Denim Pairing', 'compatibility_score': 0.88},
                ],
                'similarity_matches': [
                  {'name': 'Blue Oxford Shirt', 'similarity': 0.22},
                ],
                'compared_embeddings_count': 3,
                'total_active_wardrobe_items': 4,
                'missing_embeddings_count': 1,
              }),
              201,
            );
          }
          return http.Response('{}', 404);
        });

        final prevPicker = ImagePickerPlatform.instance;
        ImagePickerPlatform.instance = _TestPickerPlatform(
          XFile.fromData(_valid1x1Png, name: 'overshirt.png'),
        );
        addTearDown(() => ImagePickerPlatform.instance = prevPicker);

        final api = ApiClient(authToken: 'tok-pc', client: mockHttp);
        addTearDown(api.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PurchaseCheckPage(apiClient: api, isAuthenticated: true),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Upload purchase photo'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Choose from Gallery'));
        await tester.pumpAndSettle();

        final analyseBtn = find.text('Analyse Purchase');
        await tester.ensureVisible(analyseBtn);
        await tester.tap(analyseBtn);
        await tester.pumpAndSettle();

        // Explicit 0.0 compatibility renders as "0%", NOT "N/A".
        expect(find.text('0%'), findsOneWidget);
        expect(find.text('N/A'), findsNothing);
        expect(find.text('Unique Addition'), findsOneWidget);
        expect(find.textContaining('Category: Shirt'), findsOneWidget);
        expect(find.textContaining('Color: Olive'), findsOneWidget);
        expect(find.textContaining('Brand: Uniqlo'), findsOneWidget);
        expect(find.textContaining('3/4 closet embeddings compared'), findsOneWidget);
        expect(find.text('Weekend Denim Pairing'), findsOneWidget);
        expect(find.text('Blue Oxford Shirt'), findsOneWidget);

        // Second response with null compatibility renders "N/A".
        await tester.ensureVisible(analyseBtn);
        await tester.tap(analyseBtn);
        await tester.pumpAndSettle();
        expect(find.text('N/A'), findsOneWidget);
      },
    );

    testWidgets(
      'DailyWearPage syncs remote wear logs, triggers onWearLogged once, keeps session on permission 403, and expires on inactive 403/401',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var wearLoggedCallbacks = 0;
        var expiredCallbacks = 0;
        var postCalls = 0;

        final mockHttp = MockClient((request) async {
          if (request.method == 'GET' && request.url.path == '/wardrobe/items') {
            return http.Response(
              jsonEncode({
                'total': 1,
                'skip': 0,
                'limit': 100,
                'items': [
                  {
                    'id': 'dw-1',
                    'name': 'Beige Chino',
                    'category': 'trousers',
                    'wear_count': 1,
                  },
                  {
                    'id': 'dw-2',
                    'name': 'Navy Loafers',
                    'category': 'shoes',
                    'wear_count': 0,
                  },
                  {
                    'id': 'dw-3',
                    'name': 'Olive Jacket',
                    'category': 'jacket',
                    'wear_count': 0,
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
          if (request.method == 'POST' && request.url.path == '/wear-logs') {
            postCalls++;
            if (postCalls == 1) {
              return http.Response(
                jsonEncode({'id': 'wl-1', 'clothing_item_id': 'dw-1'}),
                201,
              );
            }
            if (postCalls == 2) {
              return http.Response(
                jsonEncode({'detail': 'Insufficient permissions'}),
                403,
              );
            }
            return http.Response(
              jsonEncode({'detail': 'Inactive user account'}),
              403,
            );
          }
          return http.Response('{}', 404);
        });

        final api = ApiClient(authToken: 'tok-dw', client: mockHttp);
        addTearDown(api.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: DailyWearPage(
              apiClient: api,
              isAuthenticated: true,
              onWearLogged: () => wearLoggedCallbacks++,
              onSessionExpired: () async => expiredCallbacks++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Beige Chino'), findsOneWidget);
        final markWornBtns = find.widgetWithText(ElevatedButton, 'Mark Worn');
        await tester.tap(markWornBtns.first);
        await tester.pumpAndSettle();

        expect(postCalls, 1);
        expect(wearLoggedCallbacks, 1);
        expect(expiredCallbacks, 0);

        // Second wear log triggers permission 403 -> does NOT log user out.
        await tester.tap(find.widgetWithText(ElevatedButton, 'Mark Worn').first);
        await tester.pumpAndSettle();
        expect(postCalls, 2);
        expect(expiredCallbacks, 0);

        // Third wear log triggers 403 "Inactive user account" -> expires session.
        await tester.tap(find.widgetWithText(ElevatedButton, 'Mark Worn').first);
        await tester.pumpAndSettle();
        expect(postCalls, 3);
        expect(expiredCallbacks, 1);

        // DiscoverPage invokes onSessionExpired when API returns 401.
        final authErrorHttp = MockClient((request) async {
          return http.Response(jsonEncode({'detail': 'Expired'}), 401);
        });
        final expiredApi = ApiClient(authToken: 'bad-tok', client: authErrorHttp);
        addTearDown(expiredApi.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: DiscoverPage(
              clothes: const [],
              onReused: (_, {occasion, weatherCondition}) async {},
              apiClient: expiredApi,
              isAuthenticated: true,
              genderPreference: StyleGenderPreference.male,
              onSessionExpired: () async => expiredCallbacks++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(expiredCallbacks, greaterThanOrEqualTo(2));
      },
    );
  });
}
