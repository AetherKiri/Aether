import 'package:aether_player/dedicated_player_page.dart';
import 'package:aether_player/game_controls.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Apple RenPy sends named pad keys and text to the active game view',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      MethodChannel? viewChannel;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final arguments = call.arguments as Map;
          expect(arguments['viewType'], 'aether/renpy_player');
          viewChannel = MethodChannel('aether/renpy_player/${arguments['id']}');
          messenger.setMockMethodCallHandler(viewChannel!, (call) async {
            calls.add(call);
            return call.method == 'state' ? {'phase': 'ready'} : null;
          });
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        if (viewChannel != null) {
          messenger.setMockMethodCallHandler(viewChannel!, null);
        }
      });

      Future<void> showPage(bool controls) => tester.pumpWidget(
        MaterialApp(
          home: DedicatedPlayerPage(
            game: const GameEntry(
              path: '/fixture',
              title: 'RenPy fixture',
              runtime: 'renpy',
            ),
            onStarted: () {},
            onFinished: (_) {},
            savePlayTime: (_) async => true,
            onPlayTimeSaveFailure: (_) {},
            preferences: (
              scaling: GameScaling.linear,
              outputResolution: GameOutputResolution.original,
              frameEnhancement: FrameEnhancementSettings.off,
              touchControls: controls,
              keyboardOpacity: .55,
            ),
            controlLayout: GameControlLayout.actions,
          ),
        ),
      );

      List<Object?> inputs() => [
        for (final call in calls)
          if (call.method == 'input') call.arguments,
      ];

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await showPage(false);
      await tester.pumpAndSettle();
      final menu = find.byTooltip('Game controls');
      final ios = defaultTargetPlatform == TargetPlatform.iOS;
      final dialog = find.byType(SimpleDialog);
      Future<void> openControlOptions() async {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        if (ios) {
          expect(dialog, findsOneWidget);
          expect(find.text('Game controls'), findsOneWidget);
        } else {
          expect(dialog, findsNothing);
        }
      }

      expect(menu, findsNothing);
      await showPage(true);
      expect(find.byType(GameControlPad), findsNothing);
      await openControlOptions();
      if (ios) {
        expect(
          find.bySemanticsLabel('Control pad').hitTestable(),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel('Type text').hitTestable(),
          findsOneWidget,
        );
      }
      await tester.tap(find.text('Control pad'));
      await tester.pumpAndSettle();
      final pad = tester.widget<GameControlPad>(find.byType(GameControlPad));
      expect(pad.layout, GameControlLayout.actions);
      expect(pad.opacity, .55);
      expect(find.byTooltip('Left'), findsNothing);
      expect(find.text('Right click'), findsNothing);
      expect(inputs(), isEmpty);

      await tester.tap(find.byTooltip('F5'));
      await tester.tap(find.byTooltip('Space'));
      await tester.pump();
      expect(inputs(), [
        {'type': 'key', 'key': 'f5', 'pressed': true},
        {'type': 'key', 'key': 'f5', 'pressed': false},
        {'type': 'key', 'key': 'space', 'pressed': true, 'text': ' '},
        {'type': 'key', 'key': 'space', 'pressed': false},
      ]);

      final nativeViewport = find.byType(UiKitView);
      final initialViewport = ios ? tester.getRect(nativeViewport) : null;
      if (ios) {
        await openControlOptions();
        await tester.tap(find.bySemanticsLabel('Hide control pad'));
        await tester.pumpAndSettle();
        expect(find.byType(GameControlPad), findsNothing);
        await openControlOptions();
        await tester.tap(find.bySemanticsLabel('Type text'));
      } else {
        await tester.tap(find.byTooltip('Type text'));
      }
      await tester.pumpAndSettle();
      if (ios) {
        addTearDown(tester.view.resetViewInsets);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(tester.getRect(nativeViewport), initialViewport);
      }
      const text = '月の光 🌙';
      await tester.enterText(find.byType(TextField), text);
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(inputs(), hasLength(5));
      expect(inputs().last, {'type': 'text', 'text': text});

      if (ios) {
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(tester.getRect(nativeViewport), initialViewport);
        await openControlOptions();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
        expect(find.byType(GameControlPad), findsNothing);
        expect(inputs(), hasLength(5));
        await openControlOptions();
        await tester.tap(find.bySemanticsLabel('Control pad'));
        await tester.pumpAndSettle();
      }

      calls.clear();
      final f9 = find.byTooltip('F9');
      final hold = await tester.startGesture(tester.getCenter(f9));
      await tester.pump(const Duration(milliseconds: 150));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await hold.up();
      expect(f9, findsNothing);
      final inputAndPause = calls.where(
        (call) => call.method == 'input' || call.method == 'setPaused',
      );
      expect(inputAndPause.map((call) => call.arguments), [
        {'type': 'key', 'key': 'f9', 'pressed': true},
        {'type': 'key', 'key': 'f9', 'pressed': false},
        true,
      ]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(f9, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );
}
