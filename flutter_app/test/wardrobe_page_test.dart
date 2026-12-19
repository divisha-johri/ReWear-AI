import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/api_client.dart';
import 'package:flutter_app/widgets/garment_image.dart';
import 'package:flutter_app/widgets/ui_feedback.dart';

class _TestWardrobePicker extends ImagePickerPlatform {
  XFile? nextFile;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    return nextFile;
  }
}

void main() {
  group('WardrobePage search, filters, and attribute review', () {
    final sampleClothes = <Map<String, dynamic>>[
      {
        'id': 'item-1',
        'name': 'Linen Shirt',
        'category': 'Tops',
        'color': 'White',
        'season': 'Summer',
        'brand': 'Uniqlo',
        'material': 'Linen',
        'price': 1499.0,
        'wearCount': 3,
        'dominantHexCode': '#FFFFFF',
        'isUncertain': false,
      },
      {
        'id': 'item-2',
        'name': 'Mystery Jacket',
        'category': 'Outerwear',
        'color': 'Navy',
        'season': 'Winter',
        'brand': 'Zara',
        'material': 'Wool',
        'price': 3499.0,
        'wearCount': 1,
        'dominantHexCode': '#1F3A5F',
        'isUncertain': true,
      },
    ];

    Widget wrapWardrobe(
      List<Map<String, dynamic>> clothes, {
      Future<void> Function(Map<String, dynamic>)? onAdd,
      Future<void> Function(int, Map<String, dynamic>)? onUpdate,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: WardrobePage(
            clothes: clothes,
            onAdd: onAdd ?? (_) async {},
            onDelete: (_) async {},
            onUpdate: onUpdate ?? (_, _) async {},
            onLogWear: (_) async {},
          ),
        ),
      );
    }

    testWidgets('filters items by search query and category/season/color', (tester) async {
      await tester.pumpWidget(wrapWardrobe(sampleClothes));

      expect(find.text('Linen Shirt'), findsOneWidget);
      expect(find.text('Mystery Jacket'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);

      // Search by brand/material.
      await tester.enterText(find.byType(TextField).first, 'uniqlo');
      await tester.pump();

      expect(find.text('Linen Shirt'), findsOneWidget);
      expect(find.text('Mystery Jacket'), findsNothing);

      // Clear search via close icon.
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(find.text('Mystery Jacket'), findsOneWidget);

      // Filter by category chip.
      await tester.tap(find.widgetWithText(ChoiceChip, 'Outerwear'));
      await tester.pump();
      expect(find.text('Linen Shirt'), findsNothing);
      expect(find.text('Mystery Jacket'), findsOneWidget);

      // Reset all filters.
      await tester.tap(find.byIcon(Icons.filter_alt_off));
      await tester.pump();
      expect(find.text('Linen Shirt'), findsOneWidget);
      expect(find.text('Mystery Jacket'), findsOneWidget);
    });

    testWidgets('opens AI attribute review banner for uncertain items and saves edits', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? updatedPayload;
      int? updatedIndex;

      await tester.pumpWidget(
        wrapWardrobe(
          sampleClothes,
          onUpdate: (index, item) async {
            updatedIndex = index;
            updatedPayload = item;
          },
        ),
      );

      // Tap edit button on the uncertain Mystery Jacket card.
      final editButton = find.byIcon(Icons.edit_outlined).at(1);
      await tester.ensureVisible(editButton);
      await tester.pumpAndSettle();
      await tester.tap(editButton);
      await tester.pumpAndSettle();

      expect(find.text('Edit & Review Clothing'), findsOneWidget);
      expect(
        find.textContaining('AI attribute prediction is uncertain'),
        findsOneWidget,
      );

      // Select Olive color via override dropdown, pick Work occasion, and save changes.
      final workChip = find.widgetWithText(FilterChip, 'Work');
      await tester.ensureVisible(workChip);
      await tester.tap(workChip);
      await tester.pump();

      final colorDropdown = find.widgetWithText(
        DropdownButtonFormField<String>,
        'Primary Color (auto-detected / optional override)',
      );
      await tester.ensureVisible(colorDropdown);
      await tester.tap(colorDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Olive').last);
      await tester.pumpAndSettle();

      final saveBtn = find.widgetWithText(ElevatedButton, 'Save Changes');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(updatedIndex, 1);
      expect(updatedPayload?['category'], 'jacket');
      expect(updatedPayload?['color'], 'Olive');
      expect(updatedPayload?['attributes']['occasions'], contains('work'));
    });

    testWidgets('displays embedding status, runs Analyze action, and surfaces 503/401 errors', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var analyzeStatusCode = 200;
      var sessionExpiredCalled = false;

      final mockHttp = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/wardrobe/items/item-1/embedding') {
          return http.Response(
            jsonEncode({
              'item_id': 'item-1',
              'exists': false,
              'model_version': 'resnet50-imagenet-v1',
              'embedding_dim': null,
              'extracted_at': null,
            }),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/wardrobe/items/item-1/analyze') {
          if (analyzeStatusCode != 200) {
            return http.Response(
              jsonEncode({
                'detail': analyzeStatusCode == 503
                    ? 'Vision features are disabled. Set VISION_ENABLED=true.'
                    : 'Not authenticated',
              }),
              analyzeStatusCode,
            );
          }
          return http.Response(
            jsonEncode({
              'item_id': 'item-1',
              'category': 'Tops',
              'predicted_category': 'linen shirt',
              'confidence': 0.92,
              'is_uncertain': false,
              'backbone': 'resnet50',
              'has_trained_head': true,
              'top_predictions': [
                {'category': 'linen shirt', 'confidence': 0.92},
              ],
              'color': 'Olive',
              'color_palette_names': ['olive', 'beige'],
              'dominant_hex_codes': ['#4F6D4A', '#E9DFCF'],
              'applied': false,
              'embedding_persisted': true,
              'embedding_record': {
                'id': 'emb-99',
                'user_id': 'u-1',
                'clothing_item_id': 'item-1',
                'model_name': 'resnet50',
                'model_version': 'resnet50-imagenet-v1',
                'embedding_dim': 2048,
                'extracted_at': '2026-12-13T10:00:00Z',
                'created_at': '2026-12-13T10:00:00Z',
                'updated_at': '2026-12-13T10:00:00Z',
              },
              'item': {
                'id': 'item-1',
                'user_id': 'u-1',
                'name': 'Linen Shirt',
                'category': 'Tops',
                'wear_count': 3,
                'purchase_price': '1499.00',
              },
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(
        authToken: 'wardrobe-tok',
        client: mockHttp,
      );
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WardrobePage(
              clothes: [sampleClothes.first],
              apiClient: api,
              isAuthenticated: true,
              onSessionExpired: () async {
                sessionExpiredCalled = true;
              },
              onAdd: (_) async {},
              onDelete: (_) async {},
              onUpdate: (_, _) async {},
              onLogWear: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Card shows Analyze icon button -> tapping opens sheet and triggers Analyze.
      final analyzeCardBtn = find.byTooltip('Analyze clothing item').first;
      await tester.tap(analyzeCardBtn);
      await tester.pumpAndSettle();

      expect(find.textContaining('Embedding ready'), findsOneWidget);
      expect(find.textContaining('2048d'), findsOneWidget);
      expect(find.textContaining('AI Analysis: Tops (linen shirt) • 92%'), findsOneWidget);
      expect(find.text('olive'), findsOneWidget);

      // Simulate 503 error when clicking Analyze Image again.
      analyzeStatusCode = 503;
      await tester.ensureVisible(find.text('Analyze Image'));
      await tester.tap(find.text('Analyze Image'));
      await tester.pumpAndSettle();
      expect(find.textContaining('VISION_ENABLED=true'), findsOneWidget);
      expect(sessionExpiredCalled, isFalse);

      // Simulate 401 expired session triggers onSessionExpired.
      analyzeStatusCode = 401;
      await tester.ensureVisible(find.text('Analyze Image'));
      await tester.tap(find.text('Analyze Image'));
      await tester.pumpAndSettle();
      expect(sessionExpiredCalled, isTrue);
    });

    testWidgets('vision preview shows warning/error banners for 400, 415, 503, and network errors and success banner on 200', (tester) async {
      final pngBytes = Uint8List.fromList([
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
      final badBytes = Uint8List.fromList(utf8.encode('not-an-image'));

      final prevPicker = ImagePickerPlatform.instance;
      final fakePicker = _TestWardrobePicker();
      ImagePickerPlatform.instance = fakePicker;
      addTearDown(() => ImagePickerPlatform.instance = prevPicker);

      var mode = '200';
      final mockHttp = MockClient((request) async {
        if (request.url.path == '/wardrobe/analyze-preview') {
          if (mode == 'network') {
            throw http.ClientException('Connection refused');
          }
          if (mode == '400') {
            return http.Response(
              jsonEncode({'detail': 'Uploaded image is corrupt'}),
              400,
            );
          }
          if (mode == '415') {
            return http.Response(
              jsonEncode({'detail': 'Unsupported image MIME type'}),
              415,
            );
          }
          if (mode == '503') {
            return http.Response(
              jsonEncode({'detail': 'Vision service disabled'}),
              503,
            );
          }
          return http.Response(
            jsonEncode({
              'category': 'shirt',
              'predicted_category': 'shirt',
              'confidence': 0.91,
              'is_uncertain': false,
              'color': 'White',
              'color_palette_names': ['white'],
              'dominant_hex_codes': ['#F5F5F5'],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final api = ApiClient(authToken: 'prev-tok', client: mockHttp);
      addTearDown(api.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WardrobePage(
              clothes: const [],
              apiClient: api,
              isAuthenticated: true,
              onAdd: (_) async {},
              onDelete: (_) async {},
              onUpdate: (_, _) async {},
              onLogWear: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add Clothes'));
      await tester.pumpAndSettle();

      Future<void> triggerPick(XFile file) async {
        fakePicker.nextFile = file;
        final previewTarget = find.text('Upload clothing photo').evaluate().isNotEmpty
            ? find.text('Upload clothing photo')
            : find.byType(GarmentImage).last;
        await tester.ensureVisible(previewTarget);
        await tester.tap(previewTarget);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Choose from Gallery'));
        await tester.pumpAndSettle();
      }

      // 1. HTTP 400 -> FeedbackKind.error
      mode = '400';
      await triggerPick(XFile.fromData(pngBytes, name: 'corrupt.png'));
      expect(
        find.byWidgetPredicate(
          (w) => w is AppStatusBanner && w.kind == FeedbackKind.error && w.message.contains('corrupt'),
        ),
        findsOneWidget,
      );

      // 2. Non-image 415 -> FeedbackKind.error
      await triggerPick(XFile.fromData(badBytes, name: 'bad.txt'));
      expect(
        find.byWidgetPredicate(
          (w) => w is AppStatusBanner && w.kind == FeedbackKind.error && w.message.contains('Unsupported image format'),
        ),
        findsOneWidget,
      );

      // 3. Server HTTP 415 -> FeedbackKind.error
      mode = '415';
      await triggerPick(XFile.fromData(pngBytes, name: 'sample.png'));
      expect(
        find.byWidgetPredicate(
          (w) => w is AppStatusBanner && w.kind == FeedbackKind.error && w.message.contains('Unsupported image MIME type'),
        ),
        findsOneWidget,
      );

      // 4. HTTP 503 -> FeedbackKind.warning
      mode = '503';
      await triggerPick(XFile.fromData(pngBytes, name: 'sample.png'));
      expect(
        find.byWidgetPredicate(
          (w) => w is AppStatusBanner && w.kind == FeedbackKind.warning && w.message.contains('Vision service'),
        ),
        findsOneWidget,
      );

      // 5. Network failure -> FeedbackKind.warning
      mode = 'network';
      await triggerPick(XFile.fromData(pngBytes, name: 'sample.png'));
      expect(
        find.byWidgetPredicate(
          (w) => w is AppStatusBanner && w.kind == FeedbackKind.warning && w.message.contains('Network unavailable'),
        ),
        findsOneWidget,
      );

      // 6. HTTP 200 -> FeedbackKind.success
      mode = '200';
      await triggerPick(XFile.fromData(pngBytes, name: 'sample.png'));
      expect(
        find.byWidgetPredicate(
          (w) => w is AppStatusBanner && w.kind == FeedbackKind.success && w.message.contains('AI detected'),
        ),
        findsOneWidget,
      );
    });
  });
}
