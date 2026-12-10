import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_app/main.dart';
import 'package:voice_app/ui/widgets/grid_menu_card.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

void main() {
  group('ResponsiveMetrics', () {
    test('selects 1 column and single-column mode on narrow portrait', () {
      const m = ResponsiveMetrics(width: 390, height: 844);
      expect(m.isLandscape, isFalse);
      expect(m.isTwoColumn, isFalse);
      expect(m.homeColumns, 1);
    });

    test('selects 2 columns on square or portrait-tablet sizes', () {
      const square = ResponsiveMetrics(width: 640, height: 640);
      expect(square.isTwoColumn, isFalse);
      expect(square.homeColumns, 2);

      const portraitWide = ResponsiveMetrics(width: 720, height: 860);
      expect(portraitWide.isTwoColumn, isFalse);
      expect(portraitWide.homeColumns, 2);
    });

    test('selects 3 columns and two-column mode on standard 16:10 landscape',
        () {
      const m = ResponsiveMetrics(width: 1120, height: 700);
      expect(m.isLandscape, isTrue);
      expect(m.isTwoColumn, isTrue);
      expect(m.homeColumns, 3);
      expect(m.sidebarWidth(), inInclusiveRange(280.0, 420.0));
    });

    test('selects 4 columns and two-column mode on ultrawide landscape', () {
      const m = ResponsiveMetrics(width: 1600, height: 700);
      expect(m.isLandscape, isTrue);
      expect(m.isTwoColumn, isTrue);
      expect(m.homeColumns, 4);
    });

    test('keeps single-column mode on tiny landscape windows below 680px', () {
      const m = ResponsiveMetrics(width: 560, height: 400);
      expect(m.isLandscape, isTrue);
      expect(m.isTwoColumn, isFalse);
    });
  });

  group('GridMenuCard vertical layout', () {
    testWidgets('renders badge, title, description, icons and handles tap',
        (WidgetTester tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 240,
              height: 160,
              child: GridMenuCard(
                title: 'ASR (STT)',
                description: 'Speech Recognition',
                badge: 'Core',
                verticalLayout: true,
                icon: Icons.mic_rounded,
                gradientColors: const [Color(0xFF2193b0), Color(0xFF6dd5ed)],
                onTap: () => tapped = true,
              ),
            ),
          ),
        ),
      );

      expect(find.text('ASR (STT)'), findsOneWidget);
      expect(find.text('Speech Recognition'), findsOneWidget);
      expect(find.text('Core'), findsOneWidget);
      expect(find.byIcon(Icons.mic_rounded), findsNWidgets(2));

      await tester.tap(find.byType(GridMenuCard));
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
    });
  });

  group('ResponsiveTwoColumnLayout', () {
    testWidgets('renders single-column builder when portrait',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500,
              height: 800,
              child: ResponsiveTwoColumnLayout(
                leftColumnBuilder: (_, __) => const Text('LEFT'),
                rightColumnBuilder: (_, __) => const Text('RIGHT'),
                singleColumnBuilder: (_, __) => const Text('SINGLE'),
              ),
            ),
          ),
        ),
      );

      expect(find.text('SINGLE'), findsOneWidget);
      expect(find.text('LEFT'), findsNothing);
      expect(find.text('RIGHT'), findsNothing);
    });

    testWidgets('renders left and right columns when width > height >= 680',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1080,
              height: 680,
              child: ResponsiveTwoColumnLayout(
                leftColumnBuilder: (_, __) => const Text('LEFT'),
                rightColumnBuilder: (_, __) => const Text('RIGHT'),
                singleColumnBuilder: (_, __) => const Text('SINGLE'),
              ),
            ),
          ),
        ),
      );

      expect(find.text('LEFT'), findsOneWidget);
      expect(find.text('RIGHT'), findsOneWidget);
      expect(find.text('SINGLE'), findsNothing);
    });
  });

  group('MyHomePage dynamic responsive grid', () {
    Future<void> pumpHomeAtSize(WidgetTester tester, Size size) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: MyHomePage(title: 'Voice Hub'),
        ),
      );
      await tester.pumpAndSettle();
    }

    Rect cardRect(WidgetTester tester, String title) => tester.getRect(
          find.ancestor(
            of: find.text(title),
            matching: find.byType(GridMenuCard),
          ),
        );

    const viewports = [
      (Size(320, 720), 'home_grid_mobile_mixed', 2, 14.0),
      (Size(640, 640), 'home_grid_2', 2, 14.0),
      (Size(1120, 700), 'home_grid_3', 3, 16.0),
      (Size(1600, 700), 'home_grid_4', 4, 16.0),
    ];
    for (final (size, gridKey, gridColumns, spacing) in viewports) {
      testWidgets('$gridKey keeps workflows two slots wide', (tester) async {
        await pumpHomeAtSize(tester, size);
        final grid = find.byKey(ValueKey(gridKey));
        final banner = find.byKey(const ValueKey('home_welcome_banner'));
        final repository = find.widgetWithText(OutlinedButton, '模型仓库');
        expect(find.byType(GridMenuCard), findsNWidgets(9));
        expect(
          find.descendant(of: banner, matching: repository),
          findsOneWidget,
        );
        expect(tester.getRect(banner).width, tester.getRect(grid).width);
        expect(tester.getRect(repository).left,
            greaterThan(tester.getRect(banner).center.dx));

        final core = [
          cardRect(tester, 'ASR (STT)'),
          cardRect(tester, 'TTS (Speech)'),
          cardRect(tester, 'NMT (Translate)'),
          cardRect(tester, 'LLM Chat'),
        ];
        final workflows = [
          cardRect(tester, 'Full-Duplex AI Voice Chat (全双工 AI 对话)'),
          cardRect(tester, 'Cascade Translation (级联语音翻译)'),
          cardRect(tester, 'Dual Dialogue (双人对话)'),
          cardRect(tester, 'Simultaneous Interpretation (同声传译)'),
          cardRect(tester, 'Audio File Subtitles (音频文件转录翻译)'),
        ];
        final smallWidth = core.first.width;
        final cardHeight = core.first.height;
        final rowStep = cardHeight + spacing;
        for (final card in [...core, ...workflows]) {
          expect(card.height, closeTo(cardHeight, 0.1));
        }
        expect(
          smallWidth * gridColumns + spacing * (gridColumns - 1),
          closeTo(tester.getRect(grid).width, 0.1),
        );
        final corePerRow = gridColumns == 3 ? 1 : gridColumns;
        final workflowsPerRow = gridColumns ~/ 2;
        for (final (index, card) in core.indexed) {
          expect(card.width, closeTo(smallWidth, 0.1));
          expect(card.top,
              closeTo(core.first.top + index ~/ corePerRow * rowStep, 0.1));
          expect(
              card.left,
              closeTo(
                  core.first.left + index % corePerRow * (smallWidth + spacing),
                  0.1));
        }
        for (final (index, card) in workflows.indexed) {
          expect(card.width, closeTo(2 * smallWidth + spacing, 0.1));
          expect(
              card.top,
              closeTo(workflows.first.top + index ~/ workflowsPerRow * rowStep,
                  0.1));
          expect(
              card.left,
              closeTo(
                  workflows.first.left +
                      index % workflowsPerRow * (2 * smallWidth + 2 * spacing),
                  0.1));
        }
        if (gridColumns == 3) {
          expect(workflows.first.top, closeTo(core.first.top, 0.1));
          expect(
              workflows.first.left, closeTo(core.first.right + spacing, 0.1));
        } else {
          expect(workflows.first.left, closeTo(core.first.left, 0.1));
          expect(workflows.first.top, greaterThan(core.last.bottom));
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('voice chat opens with the microphone off', (tester) async {
      final directory = Directory.systemTemp.createTempSync('voice_hub_voice_chat');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        directory.deleteSync(recursive: true);
      });

      await pumpHomeAtSize(tester, const Size(320, 720));
      final entry = find.text('Full-Duplex AI Voice Chat (全双工 AI 对话)');
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(find.text('Microphone off'), findsOneWidget);
      final start = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Start voice chat'));
      expect(start.onPressed, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('banner button opens the model management sheet',
        (tester) async {
      final directory = Directory.systemTemp.createTempSync('voice_hub_models');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getApplicationSupportDirectory');
        return directory.path;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        directory.deleteSync(recursive: true);
      });

      await pumpHomeAtSize(tester, const Size(1120, 700));
      await tester.tap(find.widgetWithText(OutlinedButton, '模型仓库'));
      await tester.pumpAndSettle();

      final sheet = tester.widget<ModelManagementSheet>(
        find.byType(ModelManagementSheet),
      );
      expect(sheet.initialType, 'asr');
    });
  });
}
