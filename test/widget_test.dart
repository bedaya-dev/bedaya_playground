import 'package:flutter_test/flutter_test.dart';

import 'package:bedaya_playground/main.dart';

void main() {
  testWidgets('starts on the role screen', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    expect(find.text('Choose a role'), findsOneWidget);
    expect(find.text('Device'), findsOneWidget);
    expect(find.text('Controller'), findsOneWidget);
  });
}
