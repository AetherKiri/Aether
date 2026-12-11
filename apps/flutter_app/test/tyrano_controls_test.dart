import 'package:aether_player/dedicated_player_page.dart';
import 'package:aether_player/game_controls.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (runtime, channelName, playerKey) in [
    ('tyranoscript', 'aether/tyrano_player', 'tyrano'),
    ('renpy', 'aether/renpy_player', 'renpy'),
  ]) {
    testWidgets(
      '$runtime shows automatic sync and can exit while waiting',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        final finished = <String?>[];
        MethodChannel? viewChannel;
        var phase = 'preparing';
        var opened = false;
        var closeRequests = 0;
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
          call,
        ) async {
          if (call.method == 'create') {
            final id = (call.arguments as Map)['id'];
            viewChannel = MethodChannel('$channelName/$id');
            messenger.setMockMethodCallHandler(viewChannel!, (call) async {
              if (call.method == 'state') return {'phase': phase};
              if (call.method == 'close') closeRequests++;
              return null;
            });
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(
            SystemChannels.platform_views,
            null,
          );
          if (viewChannel != null) {
            messenger.setMockMethodCallHandler(viewChannel!, null);
          }
        });

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: DedicatedPlayerPage(
              game: GameEntry(
                path: '/fixture',
                title: runtime,
                runtime: runtime,
              ),
              onStarted: () => opened = true,
              onFinished: finished.add,
              savePlayTime: (_) async => true,
              onPlayTimeSaveFailure: (_) {},
            ),
          ),
        );
        await tester.pump();
        final syncMessage = find.text('Syncing iCloud saves…');
        expect(syncMessage, findsNothing);
        phase = 'syncing';
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump();
        expect(syncMessage, findsOneWidget);
        await tester.pump(const Duration(seconds: 46));
        expect(finished, isEmpty);
        expect(opened, isFalse);

        await tester.tap(find.byKey(Key('exit-$playerKey-game')));
        await tester.pump();
        expect(finished, [null]);
        expect(closeRequests, 1);
        phase = 'ready';
        await tester.pump(const Duration(milliseconds: 150));
        expect(opened, isFalse);
        await tester.pumpWidget(const SizedBox());
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );
  }

  testWidgets(
    'Tyrano applies the game pad layout and releases input on backgrounding',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      MethodChannel? viewChannel;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['id'];
          viewChannel = MethodChannel('aether/tyrano_player/$id');
          messenger.setMockMethodCallHandler(viewChannel!, (call) async {
            calls.add(call);
            if (call.method == 'state') return {'phase': 'ready'};
            return null;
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

      Future<void> showPage({required bool controls}) => tester.pumpWidget(
        MaterialApp(
          home: DedicatedPlayerPage(
            game: const GameEntry(
              path: '/fixture',
              title: 'Tyrano fixture',
              runtime: 'tyranoscript',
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

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await showPage(controls: false);
      await tester.pumpAndSettle();
      final menu = find.byKey(const Key('tyrano-input-menu'));
      expect(menu, findsNothing);
      final viewport = find.byWidgetPredicate(
        (view) => view is UiKitView || view is AppKitView,
      );
      final initialBounds = tester.getRect(viewport);

      await showPage(controls: true);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Control pad'));
      await tester.pumpAndSettle();
      expect(tester.getRect(viewport), initialBounds);
      final pad = tester.widget<GameControlPad>(find.byType(GameControlPad));
      expect(pad.layout, GameControlLayout.actions);
      expect(pad.opacity, .55);
      expect(find.byTooltip('Left'), findsNothing);
      expect(calls.where((call) => call.method == 'input'), isEmpty);

      final enter = find.byTooltip('Enter');
      final hold = await tester.startGesture(tester.getCenter(enter));
      await tester.pump(const Duration(milliseconds: 150));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await hold.up();
      expect(enter, findsNothing);
      expect(
        calls
            .where((call) => call.method == 'input')
            .map((call) => call.arguments),
        [
          {'type': 'key', 'code': 13, 'pressed': true},
          {'type': 'key', 'code': 13, 'pressed': false},
        ],
      );
      expect(calls.last.method, 'setPaused');
      expect(calls.last.arguments, true);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(enter, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );
}
