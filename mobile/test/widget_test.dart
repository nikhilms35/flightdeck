import 'package:flutter_test/flutter_test.dart';
import 'package:flightdeck_mobile/main.dart';

void main() {
  testWidgets('app starts on the Fly page', (tester) async {
    await tester.pumpWidget(const FlightDeckApp());
    expect(find.text('Fly'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.text('ARM'), findsOneWidget);
  });
}
