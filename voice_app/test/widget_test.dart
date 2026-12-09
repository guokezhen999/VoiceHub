import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_app/ui/widgets/grid_menu_card.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';

void main() {
  group('GridMenuCard', () {
    testWidgets('renders title, description, icon and invokes onTap',
        (WidgetTester tester) async {
      var tapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              height: 110,
              child: GridMenuCard(
                title: 'Speech Recognition',
                description: 'Real-time local ASR',
                icon: Icons.mic,
                gradientColors: const [Colors.blue, Colors.indigo],
                onTap: () => tapped = true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Speech Recognition'), findsOneWidget);
      expect(find.text('Real-time local ASR'), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsNWidgets(2));

      await tester.tap(find.byType(GridMenuCard));
      await tester.pumpAndSettle();

      expect(tapped, isTrue);
    });
  });

  group('ResponsiveBilingualText', () {
    testWidgets('shows English only when width is below compact threshold',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 200,
              child: ResponsiveBilingualText(
                english: 'Translate',
                chinese: '翻译',
                compactWidthThreshold: 320,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Translate'), findsOneWidget);
      expect(find.text('Translate (翻译)'), findsNothing);
    });

    testWidgets('shows bilingual text when width meets compact threshold',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              child: ResponsiveBilingualText(
                english: 'Translate',
                chinese: '翻译',
                compactWidthThreshold: 320,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Translate (翻译)'), findsOneWidget);
    });
  });
}
