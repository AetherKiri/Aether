import 'dart:async';

import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Majiro cursor follows the active macOS game surface',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final appearances = <Map<Object?, Object?>>[];
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        calls.add(call);
        if (call.method == 'open') {
          return {
            'textureId': 5,
            'session': 9,
            'route': {'runtime': 'majiro'},
            'requiresPlatformReady': true,
          };
        }
        if (call.method == 'majiroCursorAppearance') {
          appearances.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(runtimeChannel, null),
      );

      Future<Object?> event(String method, Map<String, Object?> fields) {
        final reply = Completer<Object?>();
        unawaited(
          messenger.handlePlatformMessage(
            runtimeChannel.name,
            runtimeChannel.codec.encodeMethodCall(MethodCall(method, fields)),
            (data) => reply.complete(
              data == null ? null : runtimeChannel.codec.decodeEnvelope(data),
            ),
          ),
        );
        return reply.future;
      }

      Future<void> update(String name, Map<String, Object?> fields) async {
        await event(name, {'session': 9, ...fields});
        await tester.pumpAndSettle();
      }

      void expectAppearance(bool active, int revision) {
        expect(appearances.last, containsPair('session', 9));
        expect(appearances.last, containsPair('active', active));
        expect(appearances.last, containsPair('revision', revision));
      }

      var returnedToLibrary = false;
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: '/fixture',
              title: 'Cursor fixture',
              runtime: 'majiro',
            ),
            onStarted: () {},
            onFinished: (_) => returnedToLibrary = true,
          ),
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(
        calls
            .singleWhere((call) => call.method == 'runtimePlatformReady')
            .arguments,
        9,
      );
      await update('frameSize', {'width': 640, 'height': 360});
      await update('runtimeAspectMode', {'mode': 'contain'});
      await update('majiroCursorImage', {'revision': 1, 'focused': true});
      expect(appearances, isEmpty);

      final center = tester.getCenter(find.byType(Texture));
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 42,
      );
      await mouse.addPointer(location: center);
      await tester.pumpAndSettle();
      expectAppearance(true, 1);

      appearances.clear();
      await update('majiroCursorImage', {'revision': 7, 'session': 8});
      await update('majiroCursorImage', {'revision': 1, 'focused': false});
      expect(appearances, isEmpty);
      await update('majiroCursorImage', {'revision': 2, 'focused': true});
      expect(appearances, hasLength(2));
      expect(appearances.first, containsPair('active', false));
      expect(appearances.first, containsPair('revision', 1));
      expectAppearance(true, 2);

      await update('cursorVisibility', {'visible': false});
      expectAppearance(false, 2);
      expect(
        tester.binding.mouseTracker.debugDeviceActiveCursor(
          appearances.last['device'] as int,
        ),
        SystemMouseCursors.none,
      );
      await update('cursorVisibility', {'visible': true});
      expectAppearance(true, 2);
      await update('majiroCursorFocus', {'focused': false});
      expectAppearance(false, 2);
      await update('majiroCursorFocus', {'focused': true});
      expectAppearance(true, 2);

      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expectAppearance(false, 2);
      await tester.tap(find.byTooltip('Resume'));
      await tester.pumpAndSettle();
      expectAppearance(true, 2);

      final prompt = event('runtimeMessage', {
        'session': 9,
        'title': 'In-game dialog',
        'message': 'Keep playing?',
        'buttons': 0,
      });
      await tester.pumpAndSettle();
      expectAppearance(false, 2);
      expect(find.text('In-game dialog'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(await prompt, true);
      expectAppearance(true, 2);

      await mouse.moveTo(const Offset(400, 50));
      await tester.pumpAndSettle();
      expectAppearance(false, 2);
      await mouse.moveTo(center);
      await tester.pumpAndSettle();
      expectAppearance(true, 2);
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(appearances.last, containsPair('active', false));
      expect(appearances.last.containsKey('revision'), isFalse);

      await mouse.addPointer(location: center);
      await tester.pumpAndSettle();
      expectAppearance(true, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expectAppearance(false, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expectAppearance(true, 2);

      await tester.tap(find.byTooltip('Return to Library'));
      await tester.pumpAndSettle();
      expectAppearance(false, 2);
      await tester.tap(find.widgetWithText(FilledButton, 'Exit Game'));
      await tester.pumpAndSettle();
      expect(returnedToLibrary, isTrue);
      expect(calls.any((call) => call.method == 'close'), isTrue);
      appearances.clear();
      await update('majiroCursorImage', {'revision': 3, 'focused': true});
      expect(appearances, isEmpty);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
}
