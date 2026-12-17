import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_app/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('ReWear AI app loads successfully', (WidgetTester tester) async {
    await tester.pumpWidget(const ReWearApp());

    await tester.pumpAndSettle();

    expect(find.text('REWEAR'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Wardrobe'), findsOneWidget);
    expect(find.text('Discover'), findsOneWidget);
    expect(find.text('Daily Wear'), findsOneWidget);
    expect(find.text('Purchase Check'), findsOneWidget);
    expect(find.text('Profile'), findsOneWidget);
  });
}
