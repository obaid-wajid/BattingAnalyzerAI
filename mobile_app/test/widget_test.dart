import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';
import 'package:mobile_app/screens/analysis_screen.dart';

void main() {
  testWidgets('Welcome screen shows the app name', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: WelcomeScreen()));

    expect(find.text('BATTING ANALYZER'), findsOneWidget);
    expect(find.text('AI Powered Cricket Analysis'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('batting score averages the three ratings', () {
    expect(battingScore(5, 3, 4), 4);
    expect(battingScore(1, 1, 2), 1);
  });
}
