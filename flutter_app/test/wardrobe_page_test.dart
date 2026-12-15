import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/main.dart';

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
  });
}
