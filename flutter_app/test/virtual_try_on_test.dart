import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/models/user_profile.dart';
import 'package:flutter_app/models/virtual_try_on_result.dart';
import 'package:flutter_app/pages/discover_page.dart';
import 'package:flutter_app/pages/home_page.dart';
import 'package:flutter_app/pages/profile_page.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/local_wardrobe_storage.dart';
import 'package:flutter_app/virtual_try_on_page.dart';

final Uint8List _validPng = Uint8List.fromList([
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

String get _validPngDataUri => 'data:image/png;base64,${base64Encode(_validPng)}';

class _QueuedPicker extends ImagePickerPlatform {
  final List<XFile> queue = <XFile>[];

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    if (queue.isEmpty) return null;
    return queue.removeAt(0);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('VirtualTryOnResult & ApiClient.requestVirtualTryOn', () {
    test('parses valid VirtualTryOnResult and rejects malformed data URIs safely', () {
      final result = VirtualTryOnResult.fromJson({
        'image_data_uri': _validPngDataUri,
        'mime_type': 'image/png',
        'engine_name': 'pose_composite',
        'processing_duration_ms': 48.2,
        'is_generative': false,
        'width': 320,
        'height': 480,
        'warnings': ['Lightweight 2D preview only.'],
        'garment_source': 'wardrobe_item',
        'wardrobe_item_id': 'item-123',
        'disclaimer': 'Non-generative local 2D garment fitting preview.',
      });

      expect(result.engineName, 'pose_composite');
      expect(result.isGenerative, isFalse);
      expect(result.decodedImageBytes(), _validPng);

      const broken = VirtualTryOnResult(
        imageDataUri: 'not-a-data-uri',
        mimeType: 'image/png',
        engineName: 'pose_composite',
        processingDurationMs: 1.0,
        garmentSource: 'uploaded_image',
      );
      expect(broken.decodedImageBytes(), isNull);
    });

    test('validates consent, token, garment exclusivity, size, and MIME before HTTP call', () async {
      var httpCalls = 0;
      final api = ApiClient(
        authToken: 'tryon-jwt',
        client: MockClient((_) async {
          httpCalls++;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(api.dispose);

      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          garmentItemId: 'item-1',
          consent: false,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400)),
      );

      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          garmentItemId: 'item-1',
          garmentImageBytes: _validPng,
          consent: true,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400)),
      );

      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          consent: true,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 400)),
      );

      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: Uint8List.fromList(utf8.encode('not-an-image')),
          garmentItemId: 'item-1',
          consent: true,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 415)),
      );

      api.setAuthToken(null);
      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          garmentItemId: 'item-1',
          consent: true,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );

      expect(httpCalls, 0);
    });

    test('sends authenticated multipart POST /try-on for wardrobe item and direct garment upload', () async {
      final capturedRequests = <({String? auth, String? contentType, String body})>[];

      final mockHttp = MockClient.streaming((request, bodyStream) async {
        final bodyBytes = await bodyStream.toBytes();
        final bodyText = utf8.decode(bodyBytes, allowMalformed: true);
        capturedRequests.add((
          auth: request.headers['Authorization'],
          contentType: request.headers['content-type'],
          body: bodyText,
        ));

        final isWardrobe = bodyText.contains('name="garment_item_id"');
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'image_data_uri': _validPngDataUri,
                'mime_type': 'image/png',
                'engine_name': 'pose_composite',
                'processing_duration_ms': 35.6,
                'is_generative': false,
                'width': 240,
                'height': 360,
                'warnings': ['Non-generative 2D preview.'],
                'garment_source': isWardrobe ? 'wardrobe_item' : 'uploaded_image',
                'wardrobe_item_id': isWardrobe ? 'item-uuid-1' : null,
                'disclaimer': 'Non-generative local 2D fitting preview.',
              }),
            ),
          ),
          200,
        );
      });

      final api = ApiClient(
        authToken: 'secret-jwt',
        baseUrl: 'http://127.0.0.1:8001',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      // 1) Wardrobe item source
      final wardrobeRes = await api.requestVirtualTryOn(
        personImageBytes: _validPng,
        personFilename: 'me.png',
        garmentItemId: 'item-uuid-1',
        garmentCategory: 'shirt',
        consent: true,
      );
      expect(wardrobeRes.garmentSource, 'wardrobe_item');
      expect(wardrobeRes.wardrobeItemId, 'item-uuid-1');
      expect(wardrobeRes.decodedImageBytes(), _validPng);

      // 2) Direct garment upload source
      final directRes = await api.requestVirtualTryOn(
        personImageBytes: _validPng,
        garmentImageBytes: _validPng,
        garmentFilename: 'jacket.png',
        garmentCategory: 'jacket',
        consent: true,
      );
      expect(directRes.garmentSource, 'uploaded_image');
      expect(directRes.wardrobeItemId, isNull);

      expect(capturedRequests.length, 2);
      for (final req in capturedRequests) {
        expect(req.auth, 'Bearer secret-jwt');
        expect(req.contentType, contains('multipart/form-data'));
        expect(req.body, contains('name="person_image"'));
        expect(req.body, contains('name="consent"\r\n\r\ntrue'));
        expect(req.body, contains('name="output_format"\r\n\r\nPNG'));
      }
      expect(capturedRequests[0].body, contains('name="garment_item_id"\r\n\r\nitem-uuid-1'));
      expect(capturedRequests[0].body, isNot(contains('name="garment_image"')));
      expect(capturedRequests[1].body, contains('name="garment_image"'));
      expect(capturedRequests[1].body, isNot(contains('name="garment_item_id"')));
    });

    test('maps backend HTTP error codes, network errors, and malformed responses cleanly', () async {
      var unauthorizedFired = false;
      var statusToReturn = 503;
      var responsePayload = jsonEncode({'detail': 'TRY_ON_ENABLED is false'});
      var throwNetwork = false;

      final mockHttp = MockClient.streaming((request, bodyStream) async {
        await bodyStream.toBytes();
        if (throwNetwork) {
          throw http.ClientException('Connection refused');
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode(responsePayload)),
          statusToReturn,
        );
      });

      final api = ApiClient(
        authToken: 'tok',
        client: mockHttp,
        onUnauthorized: () => unauthorizedFired = true,
      );
      addTearDown(api.dispose);

      for (final code in [400, 403, 404, 413, 415, 422, 429, 503, 504]) {
        statusToReturn = code;
        responsePayload = jsonEncode({'detail': 'Error $code'});
        await expectLater(
          () => api.requestVirtualTryOn(
            personImageBytes: _validPng,
            garmentItemId: 'item-1',
            consent: true,
          ),
          throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', code)),
        );
      }

      statusToReturn = 401;
      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          garmentItemId: 'item-1',
          consent: true,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401)),
      );
      expect(unauthorizedFired, isTrue);

      // Malformed data URI in 200 response -> 502 ApiException
      statusToReturn = 200;
      responsePayload = jsonEncode({
        'image_data_uri': 'data:image/png;base64,!!!invalid-base64!!!',
        'mime_type': 'image/png',
        'engine_name': 'pose_composite',
        'processing_duration_ms': 1.0,
        'garment_source': 'wardrobe_item',
      });
      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          garmentItemId: 'item-1',
          consent: true,
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 502)),
      );

      // Network failure -> statusCode 0 & isNetworkError
      throwNetwork = true;
      await expectLater(
        () => api.requestVirtualTryOn(
          personImageBytes: _validPng,
          garmentItemId: 'item-1',
          consent: true,
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 0)
              .having((e) => e.isNetworkError, 'isNetworkError', isTrue),
        ),
      );
    });
  });

  group('VirtualTryOnPage UI workflow & navigation', () {
    testWidgets('supports wardrobe selection, direct upload exclusivity, consent, loading, retry, and preview metadata', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prevPicker = ImagePickerPlatform.instance;
      final fakePicker = _QueuedPicker();
      ImagePickerPlatform.instance = fakePicker;
      addTearDown(() => ImagePickerPlatform.instance = prevPicker);

      var tryOnCalls = 0;
      Completer<http.StreamedResponse>? pendingTryOn;
      var sessionExpiredCalled = false;

      final mockHttp = MockClient.streaming((request, bodyStream) async {
        await bodyStream.toBytes();
        if (request.method == 'GET' && request.url.path == '/wardrobe/items') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode([
                  {
                    'id': 'wardrobe-uuid-1',
                    'name': 'Olive Oxford Shirt',
                    'category': 'shirt',
                    'image_url': '',
                    'wear_count': 2,
                  },
                ]),
              ),
            ),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/try-on') {
          tryOnCalls++;
          if (tryOnCalls == 1) {
            return pendingTryOn!.future;
          }
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'image_data_uri': _validPngDataUri,
                  'mime_type': 'image/png',
                  'engine_name': 'pose_composite',
                  'processing_duration_ms': 62.4,
                  'is_generative': false,
                  'width': 240,
                  'height': 360,
                  'warnings': ['Lightweight 2D overlay only.'],
                  'garment_source': 'uploaded_image',
                  'wardrobe_item_id': null,
                  'disclaimer': 'Non-generative local 2D garment fitting preview.',
                }),
              ),
            ),
            200,
          );
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 404);
      });

      final api = ApiClient(
        authToken: 'tryon-tok',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: VirtualTryOnPage(
            apiClient: api,
            isAuthenticated: true,
            onSessionExpired: () async {
              sessionExpiredCalled = true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Wardrobe item loaded via authenticated GET /wardrobe/items.
      expect(find.text('Olive Oxford Shirt'), findsOneWidget);

      // Select person photo.
      fakePicker.queue.add(XFile.fromData(_validPng, name: 'me.png'));
      await tester.ensureVisible(find.text('Choose Your Photo'));
      await tester.tap(find.text('Choose Your Photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from Gallery'));
      await tester.pumpAndSettle();

      // Select wardrobe item, then replace it by uploading a direct garment photo.
      await tester.ensureVisible(find.text('Olive Oxford Shirt'));
      await tester.tap(find.text('Olive Oxford Shirt'));
      await tester.pumpAndSettle();
      expect(find.text('1 saved wardrobe item selected'), findsOneWidget);

      fakePicker.queue.add(XFile.fromData(_validPng, name: 'coat.png'));
      await tester.ensureVisible(find.text('Or Upload a Garment Photo'));
      await tester.tap(find.text('Or Upload a Garment Photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from Gallery'));
      await tester.pumpAndSettle();
      expect(find.text('1 direct garment photo selected'), findsOneWidget);

      // Dismiss SnackBar before scrolling/tapping bottom CTA.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Consent must be explicitly checked before request is sent.
      await tester.ensureVisible(find.text('Request Virtual Try-On'));
      await tester.tap(find.text('Request Virtual Try-On'));
      await tester.pumpAndSettle();
      expect(find.text('Please provide consent before continuing.'), findsOneWidget);
      expect(tryOnCalls, 0);

      // Check consent checkbox.
      final consentTile = find.textContaining('I consent to processing my uploaded photo');
      await tester.ensureVisible(consentTile);
      await tester.tap(consentTile);
      await tester.pumpAndSettle();

      // First submit -> loading state while pending, then 503 error + Retry button.
      pendingTryOn = Completer<http.StreamedResponse>();
      await tester.ensureVisible(find.text('Request Virtual Try-On'));
      await tester.tap(find.text('Request Virtual Try-On'));
      await tester.pump();
      expect(find.text('Generating...'), findsOneWidget);
      expect(find.text('Generating local 2D fitting preview...'), findsOneWidget);

      pendingTryOn.complete(
        http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({'detail': 'Disabled'}))),
          503,
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Retry Try-On'), findsOneWidget);
      expect(sessionExpiredCalled, isFalse);

      // Retry succeeds and shows preview image, engine metadata, disclaimer, and warnings.
      await tester.ensureVisible(find.text('Retry Try-On'));
      await tester.tap(find.text('Retry Try-On'));
      await tester.pumpAndSettle();

      expect(find.text('Your Fitting Preview'), findsOneWidget);
      expect(find.text('Engine: pose_composite'), findsOneWidget);
      expect(find.text('62 ms'), findsOneWidget);
      expect(find.text('240×360'), findsOneWidget);
      expect(find.text('Non-generative 2D preview'), findsOneWidget);
      expect(find.text('Non-generative local 2D garment fitting preview.'), findsOneWidget);
      expect(find.text('Lightweight 2D overlay only.'), findsOneWidget);
    });

    testWidgets('HomePage, ProfilePage, and DiscoverPage pass authenticated ApiClient into VirtualTryOnPage', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LocalWardrobeStorage.genderPreferenceKey,
        'prefer_not_to_say',
      );

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/wardrobe/items') {
          return http.Response('[]', 200);
        }
        return http.Response('{}', 200);
      });
      final api = ApiClient(authToken: 'nav-jwt', client: mockHttp);
      addTearDown(api.dispose);
      const user = UserProfile(id: 'u1', email: 'u@example.com', fullName: 'Aria');

      // 1) ProfilePage -> VirtualTryOnPage receives authenticated client
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('nav-profile'),
          home: ProfilePage(
            totalClothes: 0,
            reusedItems: 0,
            currentUser: user,
            apiClient: api,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Try-On'));
      await tester.tap(find.text('Try-On'));
      await tester.pumpAndSettle();
      final profilePageWidget =
          tester.widget<VirtualTryOnPage>(find.byType(VirtualTryOnPage));
      expect(profilePageWidget.apiClient, same(api));
      expect(profilePageWidget.isAuthenticated, isTrue);

      // 2) HomePage -> VirtualTryOnPage receives authenticated client
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('nav-home'),
          home: HomePage(
            clothes: const [],
            reusedItems: 0,
            currentUser: user,
            apiClient: api,
            onManageWardrobe: () {},
            onDiscover: () {},
            onRefreshWardrobe: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final homeTryOn = find.text('Virtual\nTry-On');
      await tester.ensureVisible(homeTryOn);
      await tester.tap(homeTryOn);
      await tester.pumpAndSettle();
      final homePageWidget =
          tester.widget<VirtualTryOnPage>(find.byType(VirtualTryOnPage));
      expect(homePageWidget.apiClient, same(api));
      expect(homePageWidget.isAuthenticated, isTrue);

      // 3) DiscoverPage -> VirtualTryOnPage receives authenticated client
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('nav-discover'),
          home: DiscoverPage(
            clothes: const [],
            onReused: (_, {occasion, weatherCondition}) async {},
            apiClient: api,
            isAuthenticated: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final discoverTryOn = find.widgetWithText(ElevatedButton, 'Virtual Try-On');
      await tester.ensureVisible(discoverTryOn);
      await tester.tap(discoverTryOn);
      await tester.pumpAndSettle();
      final discoverPageWidget =
          tester.widget<VirtualTryOnPage>(find.byType(VirtualTryOnPage));
      expect(discoverPageWidget.apiClient, same(api));
      expect(discoverPageWidget.isAuthenticated, isTrue);
    });
  });
}
