import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/models/clothing_item.dart';
import 'package:flutter_app/models/style_preference.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/services/auth_session_service.dart';
import 'package:flutter_app/widgets/ui_feedback.dart';

const bool _runLiveE2e = bool.fromEnvironment(
  'RUN_LIVE_E2E',
  defaultValue: false,
);

const bool _runLiveMl = bool.fromEnvironment(
  'RUN_LIVE_ML',
  defaultValue: false,
);

const String _liveBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://127.0.0.1:8000',
);

class _FakePickerPlatform extends ImagePickerPlatform {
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

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 45),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      final visibleTexts = find
          .byType(RichText)
          .evaluate()
          .map((e) => (e.widget as RichText).text.toPlainText())
          .where((s) => s.trim().isNotEmpty)
          .toList();
      throw TestFailure(
        'Timed out waiting for live UI condition. Visible texts: $visibleTexts',
      );
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _yieldForLiveHttp(
  WidgetTester tester, {
  Duration delay = const Duration(milliseconds: 900),
}) async {
  await tester.runAsync(() => Future<void>.delayed(delay));
  await tester.pump(const Duration(milliseconds: 20));
}

Future<void> _pumpTransitions(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 120)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

File _findRealTestJacketImage() {
  final manifestFile = File('../ml/split_manifest.json');
  final manifest =
      jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
  final splits = manifest['splits'] as Map<String, dynamic>;
  final testEntries = splits['test'] as List<dynamic>;
  for (final raw in testEntries) {
    final entry = raw as Map<String, dynamic>;
    if (entry['category'] == 'jacket') {
      final rawPath = entry['path'].toString().replaceAll('\\', '/');
      final rel = rawPath.split('/').skip(1).join('/');
      final file = File('../tmp_garment_data/$rel');
      if (file.existsSync()) {
        return file;
      }
    }
  }
  throw StateError('Real held-out jacket image not found under ../tmp_garment_data/');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
    'Live Flutter + FastAPI E2E Integration',
    skip: !(_runLiveE2e && !_runLiveMl)
        ? 'Pass --dart-define=RUN_LIVE_E2E=true with RUN_LIVE_ML=false against ML_ENABLED=false FastAPI on $_liveBaseUrl'
        : false,
    () {
      late Directory tempDir;
      late File realJacketFile;
      late ImagePickerPlatform previousPickerPlatform;
      late _FakePickerPlatform fakePicker;
      HttpOverrides? previousHttpOverrides;

      setUpAll(() {
        tempDir = Directory.systemTemp.createTempSync('rewear_live_e2e_');
        realJacketFile = _findRealTestJacketImage();
      });

      tearDownAll(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      setUp(() {
        previousHttpOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        AuthSessionService.setSecureStorageForTesting(null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempDir.path,
        );
        previousPickerPlatform = ImagePickerPlatform.instance;
        fakePicker = _FakePickerPlatform();
        ImagePickerPlatform.instance = fakePicker;
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        ImagePickerPlatform.instance = previousPickerPlatform;
        HttpOverrides.global = previousHttpOverrides;
      });

      testWidgets(
        'Full UI journey: Auth, Wardrobe ResNet50 preview & 2048d embedding, Purchase Check, Outfits, Analytics, Logout & Cleanup',
        (tester) async {
          final unique = DateTime.now().microsecondsSinceEpoch;
          final email = 'phase7b-ui-$unique@example.com';
          const password = 'StrongLivePass!123';
          const fullName = 'Phase7B Live User';
          var deletedViaUi = false;

          await tester.binding.setSurfaceSize(const Size(1280, 900));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(const ReWearApp());
          await _pumpUntil(
            tester,
            () => find.text('Sign In').evaluate().isNotEmpty,
          );

          // 1. Register via AuthPage UI
          await tester.tap(find.text('Sign In').first);
          await tester.pumpAndSettle();

          await tester.tap(find.text('Create Account').first);
          await tester.pumpAndSettle();

          await tester.enterText(
            find.widgetWithText(TextFormField, 'Full name (optional)'),
            fullName,
          );
          await tester.enterText(
            find.widgetWithText(TextFormField, 'Email address'),
            email,
          );
          await tester.enterText(
            find.widgetWithText(TextFormField, 'Password'),
            password,
          );

          await tester.ensureVisible(find.widgetWithText(ElevatedButton, 'Create Account'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ElevatedButton, 'Create Account'));
          await tester.pump();

          await _pumpUntil(
            tester,
            () => find.text('Hello, $fullName').evaluate().isNotEmpty,
          );
          await _yieldForLiveHttp(tester);
          expect(find.text('Synced'), findsOneWidget);

          final storedToken = await AuthSessionService.loadToken();
          expect(storedToken, isNotNull);
          expect(storedToken!.isNotEmpty, isTrue);

          final prefs = await SharedPreferences.getInstance();
          expect(prefs.containsKey(AuthSessionService.tokenKey), isFalse);

          // Verify GET /auth/me via live ApiClient with persisted token
          final probeClient = ApiClient(baseUrl: _liveBaseUrl);
          probeClient.setAuthToken(storedToken);
          addTearDown(probeClient.dispose);

          try {
            final me = await tester.runAsync(() => probeClient.getCurrentUser());
            expect(me!.email, email);

            // 2. Wardrobe Upload, ResNet50 Preview Classification, Palette, Save & 2048d Embedding
            await tester.tap(find.text('Wardrobe'));
            await _pumpTransitions(tester);

            await tester.tap(find.text('Add Clothes'));
            await _pumpTransitions(tester);

            fakePicker.queue.add(XFile(realJacketFile.path, name: 'jacket.jpg'));
            await tester.tap(find.text('Upload clothing photo'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Choose from Gallery'));
            await tester.pump(const Duration(milliseconds: 350));

            await _pumpUntil(
              tester,
              () => find.textContaining('AI detected').evaluate().isNotEmpty,
            );

            expect(find.textContaining('dominant color(s)'), findsOneWidget);

            await tester.enterText(
              find.widgetWithText(TextField, 'Clothing name'),
              'ResNet50 Test Jacket',
            );
            await tester.enterText(
              find.widgetWithText(TextField, 'Price (optional)'),
              '2499',
            );

            await tester.ensureVisible(find.text('Save Clothing Item'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Save Clothing Item'));

            await _pumpUntil(
              tester,
              () =>
                  find.text('Add to Your Wardrobe').evaluate().isEmpty &&
                  find.text('ResNet50 Test Jacket').evaluate().isNotEmpty,
            );
            await _yieldForLiveHttp(tester);

            // Retrieve items directly from backend to confirm persistence
            final remoteItems = await tester.runAsync(() => probeClient.getWardrobe());
            expect(remoteItems!.length, 1);
            final savedItem = remoteItems.first;
            expect(savedItem.name, 'ResNet50 Test Jacket');
            expect(savedItem.imageUrl, startsWith('local://'));

            // Verify persisted embedding + authenticated private image bytes
            final embStatus = await tester.runAsync(
              () => probeClient.getWardrobeItemEmbeddingStatus(savedItem.id),
            );
            expect(embStatus!.exists, isTrue);
            expect(embStatus.embeddingDim, 2048);

            final privateImg = await tester.runAsync(
              () => probeClient.getWardrobeItemImage(savedItem.id),
            );
            expect(privateImg!.isNotEmpty, isTrue);

            // Open Edit -> Analyze dialog via tooltip and confirm UI displays embedding + AI analysis
            await tester.tap(find.byTooltip('Analyze clothing item').first);
            await _pumpUntil(
              tester,
              () =>
                  find.textContaining('Embedding ready').evaluate().isNotEmpty &&
                  find.textContaining('Backbone: resnet50').evaluate().isNotEmpty,
            );
            expect(find.textContaining('2048d'), findsOneWidget);
            expect(find.textContaining('Backbone: resnet50'), findsOneWidget);
            expect(find.textContaining('Embedding saved'), findsOneWidget);

            // Dismiss Edit sheet
            Navigator.of(tester.element(find.text('Edit & Review Clothing'))).pop();
            await _pumpTransitions(tester);

            // 3. Purchase-Check Workflow through PurchaseCheckPage UI
            await tester.tap(find.text('Purchase Check'));
            await _pumpTransitions(tester);

            fakePicker.queue.add(XFile(realJacketFile.path, name: 'candidate_jacket.jpg'));
            await tester.tap(find.text('Upload purchase photo'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Choose from Gallery'));
            await _pumpUntil(
              tester,
              () => find.text('Tap to change').evaluate().isNotEmpty,
            );

            await tester.enterText(
              find.widgetWithText(TextField, 'Item name (optional)'),
              'Candidate Jacket',
            );
            await tester.ensureVisible(find.text('Analyse Purchase'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Analyse Purchase'));
            await tester.pump(const Duration(milliseconds: 50));

            await _pumpUntil(
              tester,
              () => find.text('Your Purchase Analysis').evaluate().isNotEmpty,
            );

            expect(find.text('Redundancy Score'), findsOneWidget);
            expect(find.text('Compatibility Score'), findsOneWidget);
            expect(find.text('N/A'), findsOneWidget);
            expect(
              find.text(
                'Outfit compatibility scoring unavailable while ML recommendations are disabled or insufficient.',
              ),
              findsOneWidget,
            );
            expect(find.text('Redundant'), findsOneWidget);
            expect(find.text('Similar Items in Your Wardrobe'), findsOneWidget);
            expect(find.textContaining('ResNet50 Test Jacket'), findsWidgets);
            expect(find.text('Recent Purchase Checks'), findsOneWidget);

            // 4. Other features: Outfits, Wear logs, Recommendations (503 ML disabled), Analytics, Predictions
            // Daily Wear UI log wear
            await tester.tap(find.text('Daily Wear'));
            await _pumpTransitions(tester);
            expect(find.text('ResNet50 Test Jacket'), findsOneWidget);

            // Live Outfit creation + Wear log + Analytics + Usage Prediction + Recommendations (503)
            final secondItem = await tester.runAsync(
              () => probeClient.addClothing(
                savedItem.copyWith(id: '', name: 'Test Trousers', category: 'trousers'),
              ),
            );
            final outfit = await tester.runAsync(
              () => probeClient.createOutfit(
                name: 'Smoke Outfit',
                clothingItemIds: [savedItem.id, secondItem!.id],
                occasion: 'casual',
              ),
            );
            expect(outfit!.name, 'Smoke Outfit');
            final outfits = await tester.runAsync(() => probeClient.getOutfits());
            expect(outfits!.any((o) => o.id == outfit.id), isTrue);

            final wearLog = await tester.runAsync(
              () => probeClient.createWearLog(
                clothingItemId: savedItem.id,
                occasion: 'casual',
              ),
            );
            expect(wearLog!.clothingItemId, savedItem.id);

            final overview = await tester.runAsync(() => probeClient.getAnalyticsOverview());
            expect(overview!.totalWardrobeItems, greaterThanOrEqualTo(2));

            // Discover UI with live FastAPI (shows ML disabled error banner gracefully if generated)
            await tester.tap(find.text('Discover'));
            await _pumpTransitions(tester);
            expect(find.byType(DiscoverPage), findsOneWidget);

            // Open Analytics page from Home
            await tester.tap(find.text('Home'));
            await _pumpTransitions(tester);
            await tester.ensureVisible(find.text('Wardrobe Analytics'));
            await tester.tap(find.text('Wardrobe Analytics'));
            await _pumpUntil(
              tester,
              () => find.byType(WardrobeAnalyticsPage).evaluate().isNotEmpty,
            );
            await _yieldForLiveHttp(tester);

            // Verify Purchase Check history & Usage Predictions (ml->503 vs baseline->200)
            final pcHistory = await tester.runAsync(
              () => probeClient.getPurchaseChecks(limit: 10),
            );
            expect(pcHistory!.total, greaterThanOrEqualTo(1));

            final mlPredErr = await tester.runAsync<ApiException?>(() async {
              try {
                await probeClient.generateUsagePredictions(mode: 'ml');
                return null;
              } on ApiException catch (e) {
                return e;
              }
            });
            expect(mlPredErr, isNotNull);
            expect(mlPredErr!.statusCode, 503);

            final predList = await tester.runAsync(
              () => probeClient.getUsagePredictions(limit: 10),
            );
            expect(predList!.total, 0);

            // Return Home
            Navigator.of(tester.element(find.byType(WardrobeAnalyticsPage))).pop();
            await _pumpTransitions(tester);

            // 5. Logout & Re-login & Delete Account UI
            await tester.ensureVisible(find.text('Profile'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Profile'));
            await _pumpUntil(
              tester,
              () => find.text('Sign Out').evaluate().isNotEmpty,
            );
            await tester.ensureVisible(find.text('Sign Out'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Sign Out'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Sign Out').last);
            await _pumpUntil(
              tester,
              () => find
                  .text('Sign in to sync your wardrobe and wear logs with the ReWear cloud.')
                  .evaluate()
                  .isNotEmpty,
            );
            Navigator.of(tester.element(find.text('Sign Out').evaluate().isNotEmpty
                    ? find.text('Sign Out')
                    : find.text('Sign Up'))).pop();
            await _pumpUntil(
              tester,
              () => find.text('Hello, Fashion Lover').evaluate().isNotEmpty,
            );
            expect(await AuthSessionService.loadToken(), isNull);

            // Sign back in via UI and delete account via UI Delete Account dialog
            await tester.ensureVisible(find.text('Sign In').first);
            await _pumpTransitions(tester);
            await tester.tap(find.text('Sign In').first);
            await _pumpTransitions(tester);
            await tester.enterText(
              find.widgetWithText(TextFormField, 'Email address'),
              email,
            );
            await tester.enterText(
              find.widgetWithText(TextFormField, 'Password'),
              password,
            );
            await tester.ensureVisible(find.widgetWithText(ElevatedButton, 'Sign In'));
            await _pumpTransitions(tester);
            await tester.tap(find.widgetWithText(ElevatedButton, 'Sign In'));
            await _pumpUntil(
              tester,
              () => find.text('Hello, $fullName').evaluate().isNotEmpty,
            );
            await _yieldForLiveHttp(tester);

            await tester.ensureVisible(find.text('Profile'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Profile'));
            await _pumpUntil(
              tester,
              () => find.text('Delete Account').evaluate().isNotEmpty,
            );
            await tester.ensureVisible(find.text('Delete Account'));
            await _pumpTransitions(tester);
            await tester.tap(find.text('Delete Account'));
            await _pumpTransitions(tester);

            await tester.enterText(
              find.widgetWithText(TextField, 'Confirm Password'),
              password,
            );
            await tester.tap(
              find.text('I understand this action cannot be undone.'),
            );
            await _pumpTransitions(tester);
            await tester.tap(find.text('Confirm Delete'));
            await _pumpUntil(
              tester,
              () => find.text('Sign In').evaluate().isNotEmpty,
            );
            deletedViaUi = true;
            await _yieldForLiveHttp(
              tester,
              delay: const Duration(milliseconds: 500),
            );
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(seconds: 32));
          } finally {
            if (!deletedViaUi) {
              try {
                await tester.runAsync(
                  () => probeClient.deleteCurrentUser(
                    password: password,
                    confirm: true,
                  ),
                );
              } catch (_) {}
            }
          }
        },
      );

      testWidgets(
        'Error handling: bad auth 401, network disconnect, invalid format 415, corrupt 400, oversized limit',
        (tester) async {
          final unique = DateTime.now().microsecondsSinceEpoch;
          final email = 'phase7b-err-$unique@example.com';
          const password = 'StrongLivePass!123';

          final client = ApiClient(baseUrl: _liveBaseUrl);
          addTearDown(client.dispose);

          final reg = await tester.runAsync(
            () => AuthSessionService.registerAndLogin(
              apiClient: client,
              email: email,
              password: password,
              fullName: 'Err User',
            ),
          );
          expect(reg!.email, email);

          try {
            // 1. Oversized (> 5 MB) caught cleanly by pickGarmentImage UI helper
            final oversizedFile = File('${tempDir.path}/oversized.png')
              ..writeAsBytesSync(Uint8List(5 * 1024 * 1024 + 64));
            fakePicker.queue.add(XFile(oversizedFile.path, name: 'oversized.png'));

            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: WardrobePage(
                    clothes: const [],
                    apiClient: client,
                    isAuthenticated: true,
                    onAdd: (_) async {},
                    onDelete: (_) async {},
                    onUpdate: (_, _) async {},
                    onLogWear: (_) async {},
                  ),
                ),
              ),
            );
            await tester.tap(find.text('Add Clothes'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Upload clothing photo'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Choose from Gallery'));
            await _pumpUntil(
              tester,
              () => find.textContaining('5 MB').evaluate().isNotEmpty,
            );

            // 2. Live API error codes: 415 unsupported MIME, 400 corrupt image, 401 bad JWT, 503 ML disabled
            Future<void> expectApiStatus(Future<Object?> Function() action, int code) async {
              final caught = await tester.runAsync<ApiException?>(() async {
                try {
                  await action();
                  return null;
                } on ApiException catch (e) {
                  return e;
                }
              });
              expect(caught, isNotNull, reason: 'Expected ApiException($code)');
              expect(caught!.statusCode, code);
            }

            // Multipart text/plain rejected by backend with 415 Unsupported Media Type
            final mimeReq = http.MultipartRequest(
              'POST',
              Uri.parse('$_liveBaseUrl/wardrobe/analyze-preview'),
            )
              ..headers['Authorization'] = 'Bearer ${client.authToken}'
              ..files.add(
                http.MultipartFile.fromBytes(
                  'file',
                  utf8.encode('not an image'),
                  filename: 'bad.txt',
                  contentType: MediaType('text', 'plain'),
                ),
              );
            final mimeResp = await tester.runAsync(() => mimeReq.send());
            expect(mimeResp!.statusCode, 415);

            // Non-image bytes are rejected upfront by client MIME detection with 415
            await expectApiStatus(
              () => client.analyzeWardrobePreview(
                Uint8List.fromList(utf8.encode('not an image')),
                filename: 'bad.txt',
              ),
              415,
            );

            final corruptJpeg = Uint8List.fromList([
              0xFF,
              0xD8,
              0xFF,
              0xE0,
              ...utf8.encode('corrupt-jpeg'),
            ]);
            await expectApiStatus(
              () => client.analyzeWardrobePreview(
                corruptJpeg,
                filename: 'corrupt.jpg',
              ),
              400,
            );

            await expectApiStatus(() => client.generateOutfitRecommendations(), 503);

            // 3. Unauthorized 401 callback via bad token on live server
            var unauthorizedTriggered = false;
            final badTokenClient = ApiClient(
              baseUrl: _liveBaseUrl,
              authToken: 'invalid.jwt.token',
              onUnauthorized: () {
                unauthorizedTriggered = true;
              },
            );
            addTearDown(badTokenClient.dispose);
            await expectApiStatus(() => badTokenClient.getCurrentUser(), 401);
            expect(unauthorizedTriggered, isTrue);

            // 4. Network disconnect handled cleanly on PurchaseCheckPage UI
            final deadClient = ApiClient(
              baseUrl: 'http://127.0.0.1:19999',
              authToken: client.authToken,
            );
            addTearDown(deadClient.dispose);
            await tester.pumpWidget(
              MaterialApp(
                key: const ValueKey('dead-purchase-check-app'),
                home: PurchaseCheckPage(
                  apiClient: deadClient,
                  isAuthenticated: true,
                ),
              ),
            );
            await tester.pumpAndSettle();

            // Verify missing-photo validation prevents submission before upload
            await tester.enterText(
              find.widgetWithText(TextField, 'Item name (optional)'),
              'Offline Shirt',
            );
            await tester.ensureVisible(find.text('Analyse Purchase'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Analyse Purchase'));
            await tester.pumpAndSettle();
            expect(
              find.text('Upload a garment photo before running a purchase check.'),
              findsWidgets,
            );

            fakePicker.queue.add(XFile(realJacketFile.path, name: 'offline_jacket.jpg'));
            await tester.ensureVisible(find.text('Upload purchase photo'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Upload purchase photo'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Choose from Gallery'));
            await _pumpUntil(
              tester,
              () => find.text('Tap to change').evaluate().isNotEmpty,
            );

            await tester.ensureVisible(find.text('Analyse Purchase'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Analyse Purchase'));
            await _pumpUntil(
              tester,
              () => find
                  .textContaining('Network error analyzing purchase:')
                  .evaluate()
                  .isNotEmpty,
            );
            expect(find.textContaining('Local Wardrobe Fallback'), findsNothing);
            expect(find.text('Your Purchase Analysis'), findsNothing);
          } finally {
            await tester.runAsync(
              () => client.deleteCurrentUser(password: password, confirm: true),
            );
          }
        },
      );
    },
  );

  group(
    'Live Flutter + FastAPI + ML E2E Integration',
    skip: !(_runLiveE2e && _runLiveMl)
        ? 'Pass --dart-define=RUN_LIVE_E2E=true --dart-define=RUN_LIVE_ML=true with ML_ENABLED=true on $_liveBaseUrl'
        : false,
    () {
      late Directory tempDir;
      late File realJacketFile;
      late ImagePickerPlatform previousPickerPlatform;
      late _FakePickerPlatform fakePicker;
      HttpOverrides? previousHttpOverrides;

      setUpAll(() {
        tempDir = Directory.systemTemp.createTempSync('rewear_live_ml_e2e_');
        realJacketFile = _findRealTestJacketImage();
      });

      tearDownAll(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      setUp(() {
        previousHttpOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        AuthSessionService.setSecureStorageForTesting(null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => tempDir.path,
        );
        previousPickerPlatform = ImagePickerPlatform.instance;
        fakePicker = _FakePickerPlatform();
        ImagePickerPlatform.instance = fakePicker;
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        ImagePickerPlatform.instance = previousPickerPlatform;
        HttpOverrides.global = previousHttpOverrides;
      });

      testWidgets(
        'Discover, Sustainability Dashboard, and Purchase Check integrate with live ML_ENABLED=true backend',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(1280, 900));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final unique = DateTime.now().microsecondsSinceEpoch;
          final email = 'phase8c-fl-$unique@example.com';
          final sparseEmail = 'phase8c-sp-$unique@example.com';
          const password = 'StrongLivePass!123';

          final client = ApiClient(
            baseUrl: _liveBaseUrl,
            recommendationsEndpoint: '/recommendations',
            usagePredictionEndpoint: '/usage-predictions',
            purchaseCheckEndpoint: '/purchase-checks',
          );
          final sparseClient = ApiClient(
            baseUrl: _liveBaseUrl,
            recommendationsEndpoint: '/recommendations',
            usagePredictionEndpoint: '/usage-predictions',
            purchaseCheckEndpoint: '/purchase-checks',
          );
          addTearDown(client.dispose);
          addTearDown(sparseClient.dispose);

          final user = await tester.runAsync(
            () => AuthSessionService.registerAndLogin(
              apiClient: client,
              email: email,
              password: password,
              fullName: 'Phase8C UI User',
            ),
          );
          expect(user!.email, email);

          final sparseUser = await tester.runAsync(
            () => AuthSessionService.registerAndLogin(
              apiClient: sparseClient,
              email: sparseEmail,
              password: password,
              fullName: 'Phase8C Sparse User',
            ),
          );
          expect(sparseUser!.email, sparseEmail);

          try {
            // 1. Seed insufficient single-item wardrobe & verify Discover insufficient state (with zero passive POSTs)
            final emptyRecsBefore = await tester.runAsync(
              () => client.getRecommendationsPage(limit: 20),
            );
            expect(emptyRecsBefore!.total, 0);

            final jacketItem = await tester.runAsync(() async {
              final created = await client.addClothing(
                const ClothingItem(
                  id: '',
                  name: 'Olive Field Jacket',
                  category: 'jacket',
                  color: 'olive',
                  season: 'winter',
                  material: 'wool_blend',
                ),
              );
              await client.uploadClothingImage(
                created.id,
                realJacketFile.readAsBytesSync(),
                filename: 'jacket.jpg',
              );
              await client.analyzeWardrobeItem(created.id);
              return created;
            });

            // Open Discover with only 1 jacket -> passive load triggers 0 POSTs; explicit Generate shows insufficient info
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: DiscoverPage(
                    clothes: [jacketItem!.toLocalMap()],
                    apiClient: client,
                    isAuthenticated: true,
                    genderPreference: StyleGenderPreference.male,
                    onReused: (_, {occasion, weatherCondition}) async {},
                  ),
                ),
              ),
            );
            await _pumpUntil(
              tester,
              () => find.text('Top 3 Outfit Recommendations').evaluate().isNotEmpty,
            );
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 500)),
            );
            await tester.pump();

            final recsAfterPassiveOpen = await tester.runAsync(
              () => client.getRecommendationsPage(limit: 20),
            );
            expect(recsAfterPassiveOpen!.total, 0);

            final generateAiLooksButton = find.descendant(
              of: find.widgetWithText(
                AppSectionHeader,
                'AI Outfit Recommendations',
              ),
              matching: find.text('Generate AI Looks'),
            );
            await tester.ensureVisible(generateAiLooksButton);
            await tester.tap(generateAiLooksButton);
            await _pumpUntil(
              tester,
              () => find.textContaining('Not enough compatible wardrobe items').evaluate().isNotEmpty,
            );

            // 2. Add shirt + trousers + >=12 wear logs spanning 14 days
            final shirtItem = await tester.runAsync(
              () => client.addClothing(
                const ClothingItem(
                  id: '',
                  name: 'Classic White Shirt',
                  category: 'shirt',
                  color: 'white',
                  season: 'all_season',
                  material: 'cotton',
                ),
              ),
            );
            final trousersItem = await tester.runAsync(
              () => client.addClothing(
                const ClothingItem(
                  id: '',
                  name: 'Charcoal Tailored Trousers',
                  category: 'trousers',
                  color: 'charcoal',
                  season: 'all_season',
                  material: 'wool',
                ),
              ),
            );
            final now = DateTime.now().toUtc();
            await tester.runAsync(() async {
              for (var i = 0; i < 12; i++) {
                final daysAgo = 14 - (i ~/ 2) * 2;
                await client.createWearLog(
                  clothingItemId: i.isEven ? shirtItem!.id : trousersItem!.id,
                  wornAt: now.subtract(Duration(days: daysAgo)),
                  occasion: 'work',
                );
              }
            });

            // Re-mount DiscoverPage with complete wardrobe, change filters (still 0 POSTs), then Generate & Save
            await tester.pumpWidget(
              MaterialApp(
                key: const ValueKey('discover-rich-wardrobe'),
                home: Scaffold(
                  body: DiscoverPage(
                    clothes: [
                      jacketItem.toLocalMap(),
                      shirtItem!.toLocalMap(),
                      trousersItem!.toLocalMap(),
                    ],
                    apiClient: client,
                    isAuthenticated: true,
                    genderPreference: StyleGenderPreference.male,
                    onReused: (_, {occasion, weatherCondition}) async {},
                  ),
                ),
              ),
            );
            await _pumpUntil(
              tester,
              () => find.text('Top 3 Outfit Recommendations').evaluate().isNotEmpty,
            );
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 400)),
            );
            await tester.pump();

            final workChip = find.widgetWithText(ChoiceChip, 'Work');
            await tester.ensureVisible(workChip);
            await tester.tap(workChip);
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 300)),
            );
            await tester.pump();

            final coldChip = find.widgetWithText(ChoiceChip, 'Cold');
            await tester.ensureVisible(coldChip);
            await tester.tap(coldChip);
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 300)),
            );
            await tester.pump();

            final beforeExplicitCount = await tester.runAsync(
              () => client.getRecommendationsPage(limit: 20),
            );
            expect(beforeExplicitCount!.total, 0);

            await tester.ensureVisible(generateAiLooksButton);
            await tester.tap(generateAiLooksButton);
            await _pumpUntil(
              tester,
              () => find.text('Work Outfit #1').evaluate().isNotEmpty,
            );
            expect(find.text('Save Outfit'), findsWidgets);

            await tester.ensureVisible(find.text('Save Outfit').first);
            await tester.tap(find.text('Save Outfit').first);
            await _pumpUntil(
              tester,
              () => find.text('Saved').evaluate().isNotEmpty,
            );

            // 3. Sustainability Dashboard UI: insufficient history vs forecasted state
            await tester.pumpWidget(
              MaterialApp(
                key: const ValueKey('analytics-sparse'),
                home: WardrobeAnalyticsPage(
                  apiClient: sparseClient,
                  isAuthenticated: true,
                ),
              ),
            );
            await _pumpUntil(
              tester,
              () => find.text('Cloud Analytics Active').evaluate().isNotEmpty,
            );
            await tester.scrollUntilVisible(
              find.text('Refresh Forecast'),
              150,
              scrollable: find.byType(Scrollable).first,
            );
            await Scrollable.ensureVisible(
              tester.element(find.text('Refresh Forecast')),
              alignment: 0.5,
            );
            await tester.pump();
            await tester.tap(find.text('Refresh Forecast'));
            await _pumpUntil(
              tester,
              () =>
                  find.textContaining('Add active clothing items').evaluate().isNotEmpty ||
                  find.textContaining('Insufficient').evaluate().isNotEmpty,
            );

            await tester.pumpWidget(
              MaterialApp(
                key: const ValueKey('analytics-live-forecast'),
                home: WardrobeAnalyticsPage(
                  apiClient: client,
                  isAuthenticated: true,
                ),
              ),
            );
            await _pumpUntil(
              tester,
              () => find.text('Cloud Analytics Active').evaluate().isNotEmpty,
            );
            await tester.scrollUntilVisible(
              find.text('Refresh Forecast'),
              150,
              scrollable: find.byType(Scrollable).first,
            );
            await Scrollable.ensureVisible(
              tester.element(find.text('Refresh Forecast')),
              alignment: 0.5,
            );
            await tester.pump();
            await tester.tap(find.text('Refresh Forecast'));
            await _pumpUntil(
              tester,
              () => find.textContaining('Tracked items').evaluate().isNotEmpty,
            );
            expect(find.textContaining('30-day'), findsWidgets);

            // Re-open Sustainability Dashboard fresh and confirm GET /usage-predictions?latest_only=true persists
            await tester.pumpWidget(
              MaterialApp(
                key: const ValueKey('analytics-live-reload'),
                home: WardrobeAnalyticsPage(
                  apiClient: client,
                  isAuthenticated: true,
                ),
              ),
            );
            await _pumpUntil(
              tester,
              () => find.text('Cloud Analytics Active').evaluate().isNotEmpty,
            );
            await tester.scrollUntilVisible(
              find.text('Refresh Forecast'),
              150,
              scrollable: find.byType(Scrollable).first,
            );
            await Scrollable.ensureVisible(
              tester.element(find.text('Refresh Forecast')),
              alignment: 0.5,
            );
            await tester.pump();
            expect(find.textContaining('Tracked items'), findsOneWidget);

            // 4. PurchaseCheckPage UI: verify BOTH Redundancy Score AND real numeric Compatibility Score
            await tester.pumpWidget(
              MaterialApp(
                key: const ValueKey('purchase-check-live-ml'),
                home: PurchaseCheckPage(
                  apiClient: client,
                  isAuthenticated: true,
                ),
              ),
            );
            await tester.pumpAndSettle();

            fakePicker.queue.add(XFile(realJacketFile.path, name: 'candidate.jpg'));
            await tester.tap(find.text('Upload purchase photo'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Choose from Gallery'));
            await _pumpUntil(
              tester,
              () => find.text('Tap to change').evaluate().isNotEmpty,
            );
            await tester.enterText(
              find.widgetWithText(TextField, 'Item name (optional)'),
              'Olive Candidate Jacket',
            );
            await tester.scrollUntilVisible(
              find.text('Analyse Purchase'),
              150,
              scrollable: find.byType(Scrollable).first,
            );
            await Scrollable.ensureVisible(
              tester.element(find.text('Analyse Purchase')),
              alignment: 0.5,
            );
            await tester.pump();
            await tester.tap(find.text('Analyse Purchase'));
            await _pumpUntil(
              tester,
              () => find.text('Your Purchase Analysis').evaluate().isNotEmpty,
            );

            expect(find.text('Redundancy Score'), findsOneWidget);
            expect(find.text('Compatibility Score'), findsOneWidget);
            expect(find.text('N/A'), findsNothing);
            expect(find.text('Redundant'), findsOneWidget);
            expect(find.text('How well this item matches your existing wardrobe.'), findsOneWidget);
          } finally {
            for (final c in [client, sparseClient]) {
              try {
                await tester.runAsync(
                  () => c.deleteCurrentUser(password: password, confirm: true),
                );
              } catch (_) {}
            }
            client.dispose();
            sparseClient.dispose();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 500)),
            );
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(seconds: 32));
            await tester.pump();
          }
        },
      );
    },
  );
}
