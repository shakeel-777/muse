import 'package:flutter_test/flutter_test.dart';
import 'package:muse/main.dart';

void main() {
  testWidgets('App smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MuseApp());
    expect(find.byType(MuseApp), findsOneWidget);
  });
}
