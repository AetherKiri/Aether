import 'dart:async';

import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _mobile = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
  testWidgets(
    'AppKit pan samples target the visible game once and respect modal hit tests',
    (tester) async {
      final player = await _openPlayer(tester, 'kirikiri');
      final game = tester.getRect(find.byType(Texture));
      final position =
          game.topLeft + Offset(game.width * .25, game.height * .75);
      Future<Object?> target(Offset point, {int session = 9}) => player.send(
        'runtimePanPosition',
        {'x': point.dx, 'y': point.dy, 'session': session},
      );
      expect(await target(position), {'x': 160.0, 'y': 270.0});
      expect(await target(position, session: 8), isNull);
      expect(await target(const Offset(1, 1)), isNull);

      final pan = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      await pan.panZoomStart(position);
      await pan.panZoomUpdate(position, pan: const Offset(9, -4), scale: 1.2);
      await pan.panZoomEnd();
      expect(player.inputs.where((event) => event['type'] == 4), isEmpty);

      final context = tester.element(find.byType(Texture));
      unawaited(
        showDialog<void>(context: context, builder: (_) => const AlertDialog()),
      );
      await tester.pumpAndSettle();
      expect(await target(position), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets(
    'hardware wheel keeps fractional deltas and identifies platform units',
    (tester) async {
      final player = await _openPlayer(tester, 'onscripter');
      final position = const Offset(160, 300);
      for (final dy in [-40.0, 7.5]) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: position,
            scrollDelta: Offset(0, dy),
            timeStamp: const Duration(microseconds: 123456),
          ),
        );
      }
      final events = player.inputs;
      expect(events.map((event) => event['type']), [4, 4]);
      switch (defaultTargetPlatform) {
        case TargetPlatform.macOS:
          expect(events.map((event) => event['wheelTimeMicros']), [
            123456,
            123456,
          ]);
          expect(events.map((event) => event['scroll']), [40.0, -7.5]);
        case TargetPlatform.android:
          expect(events.map((event) => event['wheelPixels']), [
            40.0 * tester.view.devicePixelRatio,
            -7.5 * tester.view.devicePixelRatio,
          ]);
        default:
          expect(events.map((event) => event['scroll']), [40.0, -7.5]);
          expect(
            events.every(
              (event) =>
                  !event.containsKey('wheelTimeMicros') &&
                  !event.containsKey('wheelPixels'),
            ),
            isTrue,
          );
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
  testWidgets('a stationary pair emits only the midpoint secondary action', (
    tester,
  ) async {
    final player = await _openPlayer(tester, 'systemnnn');
    final first = await tester.startGesture(const Offset(160, 280), pointer: 7);
    await first.moveBy(const Offset(1, 1));
    await tester.pump(const Duration(milliseconds: 120));
    expect(player.inputs, isEmpty);
    final second = await tester.startGesture(
      const Offset(240, 320),
      pointer: 8,
    );
    final expected = [
      {'type': 2, 'pointer': 0, 'x': 160.0, 'y': 180.0, 'button': 0},
      {'type': 1, 'pointer': 0, 'x': 160.0, 'y': 180.0, 'button': 1},
      {'type': 3, 'pointer': 0, 'x': 160.0, 'y': 180.0, 'button': 1},
    ];
    expect(player.inputs, expected);
    await second.moveBy(const Offset(20, 10));
    await first.up();
    await second.cancel();
    await tester.pump(const Duration(milliseconds: 200));
    expect(player.inputs, expected);

    player.inputs.clear();
    for (final pointer in [9, 10]) {
      final tap = await tester.startGesture(
        const Offset(160, 300),
        pointer: pointer,
      );
      await tap.up();
    }
    expect(player.inputs.map((input) => input['type']), [1, 3, 1, 3]);
    expect(
      player.inputs.map((input) => input['pointer']),
      List.filled(4, 100000),
    );
    expect(player.inputs.map((input) => input['button']), List.filled(4, 0));

    player.inputs.clear();
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
      pointer: 11,
    );
    await mouse.down(const Offset(160, 300));
    await mouse.up();
    expect(player.inputs.map((input) => input['type']), [1, 3]);
    expect(player.inputs.map((input) => input['pointer']), [11, 11]);
    expect(player.inputs.map((input) => input['button']), [1, 1]);
  }, variant: _mobile);

  testWidgets(
    'YU-RIS recognizes hardware middle clicks and held movement',
    (tester) async {
      final player = await _openPlayer(tester, 'yuris');
      final mouse = await tester.startGesture(
        const Offset(160, 300),
        pointer: 61,
        kind: PointerDeviceKind.mouse,
        buttons: kMiddleMouseButton,
      );
      await mouse.moveBy(const Offset(20, 0));
      await mouse.up();

      expect(
        player.inputs.map(
          (event) => (
            event['type'],
            event['pointer'],
            event['button'],
            event['modifiers'],
          ),
        ),
        [(1, 61, 2, null), (2, 61, 0, 0x20), (3, 61, 2, null)],
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'ONS drag forwards the full initial movement and original contact',
    (tester) async {
      final player = await _openPlayer(tester, 'onscripter');
      final drag = await tester.startGesture(
        const Offset(200, 325),
        pointer: 13,
      );
      await drag.moveBy(const Offset(0, -2));
      expect(player.inputs, isEmpty);
      await drag.moveBy(const Offset(0, -18));
      expect(player.inputs.map((input) => input['type']), [1, 2]);
      expect(player.inputs.last, containsPair('deltaY', -16.0));
      final second = await tester.startGesture(
        const Offset(260, 300),
        pointer: 14,
      );
      await second.cancel();
      await drag.moveBy(const Offset(5, -10));
      await drag.up();
      expect(player.inputs.map((input) => input['type']), [1, 2, 1, 3, 2, 3]);
      expect(player.inputs.map((input) => input['button']), List.filled(6, 0));
      expect(player.inputs.map((input) => input['pointer']), [
        100000,
        100000,
        100001,
        100001,
        100000,
        100000,
      ]);
      expect(player.inputs[3], containsPair('cancelled', true));
      expect(player.inputs[4], containsPair('deltaY', -8.0));
      expect(player.inputs.last.containsKey('cancelled'), isFalse);
    },
    variant: _mobile,
  );

  testWidgets(
    'BGI direct touch holds for a tap or moves the cursor without clicking',
    (tester) async {
      final player = await _openPlayer(tester, 'bgi');
      const point = Offset(200, 325);
      final tap = await tester.startGesture(point, pointer: 51);
      await tap.moveBy(const Offset(1, 2));
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.inputs, isEmpty);
      await tap.up();
      expect(player.inputs.map((input) => input['type']), [2, 1, 3]);
      expect(
        player.inputs.map((input) => (input['x'], input['y'])),
        List.filled(3, (160.0, 200.0)),
      );

      player.inputs.clear();
      final drag = await tester.startGesture(point, pointer: 52);
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.inputs, isEmpty);
      await drag.moveBy(const Offset(0, -2));
      await drag.moveBy(const Offset(0, -18));
      await drag.moveTo(point);
      await drag.up();
      expect(player.inputs.map((input) => input['type']), [2, 2]);
      expect(player.inputs.map((input) => input['pointer']), [100000, 100000]);
      expect(player.inputs.first, containsPair('deltaY', -16.0));
      expect(player.inputs.last, containsPair('y', 200.0));

      player.inputs.clear();
      final first = await tester.startGesture(point, pointer: 53);
      final second = await tester.startGesture(
        point + const Offset(30, 0),
        pointer: 54,
      );
      await first.up();
      await second.up();
      expect(player.inputs.map((input) => input['type']), [2, 1, 3]);
      expect(player.inputs.map((input) => input['button']), [0, 1, 1]);

      player.inputs.clear();
      final held = await tester.startGesture(point, pointer: 55);
      await tester.pump(const Duration(milliseconds: 200));
      final late = await tester.startGesture(
        point + const Offset(30, 0),
        pointer: 56,
      );
      await late.up();
      expect(player.inputs, isEmpty);
      await held.cancel();
      expect(player.inputs, isEmpty);
    },
    variant: _mobile,
  );

  testWidgets(
    'CatSystem2 cancels direct touch drag releases and preserves taps and mouse',
    (tester) async {
      final player = await _openPlayer(tester, 'catsystem2');
      const point = Offset(200, 325);
      for (final (pointer, delay) in [
        (57, Duration.zero),
        (58, const Duration(milliseconds: 200)),
      ]) {
        final drag = await tester.startGesture(point, pointer: pointer);
        await tester.pump(delay);
        await drag.moveBy(const Offset(25, 0));
        await drag.moveTo(point);
        await drag.up();
        expect(player.inputs.map((input) => input['type']), [1, 2, 2, 3]);
        expect(
          player.inputs.map((input) => input['pointer']),
          List.filled(4, 100000),
        );
        expect(player.inputs.last, containsPair('cancelled', true));
        player.inputs.clear();
      }

      final tap = await tester.startGesture(point, pointer: 59);
      await tap.moveBy(const Offset(2, 0));
      await tap.up();
      expect(player.inputs.map((input) => input['type']), [1, 3]);
      expect(player.inputs.last.containsKey('cancelled'), isFalse);

      player.inputs.clear();
      final mouse = await tester.startGesture(
        point,
        kind: PointerDeviceKind.mouse,
        pointer: 60,
      );
      await mouse.moveBy(const Offset(25, 0));
      await mouse.up();
      expect(player.inputs.map((input) => input['type']), [1, 2, 3]);
      expect(player.inputs.map((input) => input['pointer']), [60, 60, 60]);
      expect(player.inputs.last.containsKey('cancelled'), isFalse);
    },
    variant: _mobile,
  );

  testWidgets(
    'pending touches expire, cancel and stay out of lifecycle changes',
    (tester) async {
      final player = await _openPlayer(tester, 'catsystem2');
      const point = Offset(160, 300);
      final held = await tester.startGesture(point, pointer: 15);
      await tester.pump(const Duration(milliseconds: 180));
      expect(player.inputs.map((input) => input['type']), [1]);
      await held.cancel();
      expect(player.inputs.last, containsPair('cancelled', true));

      player.inputs.clear();
      final cancelled = await tester.startGesture(point, pointer: 16);
      await cancelled.cancel();
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.inputs, isEmpty);

      final resized = await tester.startGesture(point, pointer: 17);
      await player.send('frameSize', {'width': 320, 'height': 180});
      await resized.moveBy(const Offset(30, 0));
      await resized.up();
      expect(player.inputs, isEmpty);

      final paused = await tester.startGesture(point, pointer: 18);
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pump(const Duration(milliseconds: 200));
      await paused.up();
      expect(player.inputs, isEmpty);
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pump();

      final modal = await tester.startGesture(point, pointer: 19);
      final reply = player.send('runtimeMessage', {
        'session': 9,
        'title': 'Native modal',
        'message': 'Modal body',
        'buttons': 0,
      });
      await tester.pumpAndSettle();
      expect(find.text('Native modal'), findsOneWidget);
      await modal.up();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await reply;
      expect(player.inputs, isEmpty);

      final disposed = await tester.startGesture(point, pointer: 20);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 200));
      await disposed.up();
      expect(player.inputs, isEmpty);
    },
    variant: _mobile,
  );

  testWidgets('KiriKiri keeps separate rapid direct finger taps', (
    tester,
  ) async {
    final player = await _openPlayer(tester, 'kirikiri');
    for (final pointer in [21, 22]) {
      final tap = await tester.startGesture(
        const Offset(160, 300),
        pointer: pointer,
      );
      expect(player.inputs.last, containsPair('type', 1));
      await tap.up();
    }
    expect(player.inputs.map((input) => input['type']), [1, 3, 1, 3]);
    expect(
      player.inputs.map((input) => input['pointer']),
      List.filled(4, 100000),
    );
  }, variant: _mobile);

  testWidgets(
    'KiriKiri virtual mouse moves relatively and clicks at its aim',
    (tester) async {
      final player = await _openPlayer(tester, 'kirikiri');
      await _enableVirtualMouse(tester);
      final initialAim = tester.getCenter(find.byIcon(Icons.gps_fixed));
      final drag = await tester.startGesture(
        const Offset(160, 250),
        pointer: 31,
      );
      expect(player.inputs, isEmpty);
      await drag.moveBy(const Offset(50, -25));
      await drag.up();
      await tester.pump();
      expect(player.inputs, [
        {
          'type': 2,
          'pointer': 165535,
          'x': 360.0,
          'y': 160.0,
          'button': 0,
          'deltaX': 40.0,
          'deltaY': -20.0,
        },
      ]);
      expect(
        tester.getCenter(find.byIcon(Icons.gps_fixed)),
        initialAim + const Offset(50, -25),
      );

      player.inputs.clear();
      await tester.tapAt(const Offset(250, 410));
      expect(player.inputs.map((event) => event['type']), [1, 3]);
      expect(player.inputs.every((event) => event['x'] == 360.0), isTrue);
      expect(player.inputs.every((event) => event['y'] == 160.0), isTrue);
      expect(player.inputs.map((event) => event['button']), [0, 0]);

      player.inputs.clear();
      final first = await tester.startGesture(
        const Offset(180, 310),
        pointer: 32,
      );
      final second = await tester.startGesture(
        const Offset(220, 330),
        pointer: 33,
      );
      await second.up();
      expect(player.inputs, isEmpty);
      await first.up();
      expect(player.inputs.map((event) => event['type']), [1, 3]);
      expect(player.inputs.map((event) => event['button']), [1, 1]);
      expect(
        player.inputs.map(
          (event) => (event['pointer'], event['x'], event['y']),
        ),
        List.filled(2, (165535, 360.0, 160.0)),
      );

      player.inputs.clear();
      final cancelled = await tester.startGesture(
        const Offset(180, 310),
        pointer: 34,
      );
      await cancelled.cancel();
      expect(player.inputs, isEmpty);

      final physical = await tester.startGesture(
        const Offset(250, 400),
        pointer: 35,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await physical.up();
      expect(player.inputs.map((event) => event['pointer']), [35, 35]);
      expect(player.inputs.map((event) => event['button']), [1, 1]);
      expect(player.inputs.map((event) => event['x']), [200.0, 200.0]);

      await tester.tap(find.byTooltip('Use direct touch'));
      await tester.pump();
      expect(find.byIcon(Icons.gps_fixed), findsNothing);
      player.inputs.clear();
      await tester.tapAt(const Offset(250, 400));
      expect(player.inputs.map((event) => event['pointer']), [100000, 100000]);
    },
    variant: _mobile,
  );

  testWidgets(
    'virtual buttons and repeating wheel release on fold and pause',
    (tester) async {
      final player = await _openPlayer(tester, 'kirikiri');
      await _enableVirtualMouse(tester);
      final left = find.bySemanticsLabel('Left click');
      final held = await tester.startGesture(
        tester.getCenter(left),
        pointer: 41,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(player.inputs.map((event) => event['type']), [2, 1]);

      final drag = await tester.startGesture(
        const Offset(170, 250),
        pointer: 42,
      );
      await drag.moveBy(const Offset(25, 0));
      await drag.up();
      await held.up();
      expect(player.inputs.map((event) => event['type']), [2, 1, 2, 3]);
      expect(player.inputs[1], containsPair('modifiers', 8));
      expect(player.inputs[1], containsPair('x', 320.0));
      expect(player.inputs.last, containsPair('x', 340.0));

      player.inputs.clear();
      await tester.tap(find.bySemanticsLabel('Scroll down'));
      final up = find.bySemanticsLabel('Scroll up');
      final wheel = await tester.startGesture(
        tester.getCenter(up),
        pointer: 43,
      );
      await tester.pump(const Duration(milliseconds: 550));
      expect(player.inputs.length, greaterThanOrEqualTo(3));
      expect(player.inputs.map((event) => event['type']), everyElement(4));
      expect(player.inputs.first, containsPair('scroll', -1));
      expect(
        player.inputs.skip(1).map((event) => event['scroll']),
        everyElement(1),
      );
      expect(player.inputs.map((event) => event['x']), everyElement(340.0));
      final beforeFold = player.inputs.length;
      await tester.tap(find.byTooltip('Hide game controls'));
      await tester.pump(const Duration(milliseconds: 500));
      await wheel.up();
      expect(player.inputs.length, beforeFold);
      expect(find.byIcon(Icons.gps_fixed), findsNothing);

      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pump();
      final right = find.bySemanticsLabel('Right click');
      final secondHold = await tester.startGesture(
        tester.getCenter(right),
        pointer: 44,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(player.inputs.last, containsPair('type', 1));
      expect(player.inputs.last, containsPair('modifiers', 16));
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pump();
      expect(player.inputs.last, containsPair('type', 3));
      expect(player.inputs.last, containsPair('cancelled', true));
      final pausedInputs = player.inputs.length;
      await secondHold.up();
      expect(player.inputs.length, pausedInputs);
      expect(find.byIcon(Icons.gps_fixed), findsNothing);

      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pump();
      final pending = await tester.startGesture(
        const Offset(170, 250),
        pointer: 45,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await pending.up();
      expect(player.inputs.length, pausedInputs);

      final modalHold = await tester.startGesture(
        tester.getCenter(right),
        pointer: 46,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(player.inputs.last, containsPair('type', 1));
      final reply = player.send('runtimeMessage', {
        'session': 9,
        'title': 'Native modal',
        'message': 'Modal body',
        'buttons': 0,
      });
      await tester.pumpAndSettle();
      expect(player.inputs.last, containsPair('type', 3));
      expect(player.inputs.last, containsPair('cancelled', true));
      final modalInputs = player.inputs.length;
      await modalHold.up();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await reply;
      expect(player.inputs.length, modalInputs);

      final disposingHold = await tester.startGesture(
        tester.getCenter(right),
        pointer: 47,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(player.inputs.last, containsPair('type', 1));
      await tester.pumpWidget(const SizedBox());
      expect(player.inputs.last, containsPair('type', 3));
      expect(player.inputs.last, containsPair('cancelled', true));
      await disposingHold.up();
    },
    variant: _mobile,
  );

  testWidgets('virtual mouse clamps to the visible cover viewport', (
    tester,
  ) async {
    final player = await _openPlayer(tester, 'exhibit');
    await player.send('runtimeAspectMode', {'session': 9, 'mode': 'cover'});
    await tester.pump();
    await _enableVirtualMouse(tester);
    final drag = await tester.startGesture(const Offset(400, 300), pointer: 48);
    await drag.moveBy(const Offset(-600, 0));
    await drag.up();
    await tester.pump();
    expect(tester.getCenter(find.byIcon(Icons.gps_fixed)).dx, closeTo(0, .01));
    expect(player.inputs, hasLength(1));
    expect(player.inputs.single['x'], closeTo(80, .5));
    final aim = player.inputs.single['x'];
    await tester.tapAt(const Offset(500, 350));
    expect(player.inputs.skip(1).map((event) => event['x']), [aim, aim]);
  }, variant: _mobile);

  testWidgets(
    'ExHIBIT exposes all function keys at phone width and F4 reaches the game once',
    (tester) async {
      final player = await _openPlayer(tester, 'exhibit');
      tester.view.physicalSize = const Size(640, 1136);
      await tester.pump();
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pump();
      expect(find.byTooltip('F4'), findsNothing);
      await tester.tap(find.text('Function keys'));
      await tester.pump();
      final viewport = tester.getRect(find.byType(Scaffold));
      for (var number = 1; number <= 12; number++) {
        final key = find.byTooltip('F$number');
        expect(key.hitTestable(), findsOneWidget);
        final rect = tester.getRect(key);
        expect(rect.width, greaterThanOrEqualTo(44));
        expect(rect.height, greaterThanOrEqualTo(44));
        expect(
          viewport.contains(rect.topLeft) &&
              viewport.contains(rect.bottomRight),
          isTrue,
        );
      }
      await tester.tap(find.byTooltip('F4'));
      expect(player.inputs, [
        {'type': 5, 'key': 0x73},
        {'type': 6, 'key': 0x73},
      ]);
      final hold = await tester.startGesture(
        tester.getCenter(find.byTooltip('F12')),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.text('Hide function keys'));
      await tester.pump();
      expect(find.byTooltip('F12'), findsNothing);
      expect(player.inputs.sublist(2), [
        {'type': 5, 'key': 0x7b},
        {'type': 6, 'key': 0x7b},
      ]);
      await hold.up();
      expect(player.inputs.length, 4);
    },
    variant: _mobile,
  );

  testWidgets(
    'ExHIBIT releases only the removed hold and clears keys when backgrounded',
    (tester) async {
      final player = await _openPlayer(tester, 'exhibit');
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pump();
      await tester.tap(find.text('Function keys'));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f4);
      final touch = await tester.startGesture(
        tester.getCenter(find.byTooltip('F4')),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.text('Hide function keys'));
      await tester.pump();
      await touch.up();
      expect(player.inputs, [
        {'type': 5, 'key': 0x73},
      ]);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f4);
      expect(player.inputs.last, {'type': 6, 'key': 0x73});

      await tester.tap(find.text('Function keys'));
      await tester.pump();
      final another = await tester.startGesture(
        tester.getCenter(find.byTooltip('F1')),
      );
      await tester.pump(const Duration(milliseconds: 150));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(player.inputs.sublist(2), [
        {'type': 5, 'key': 0x70},
        {'type': 6, 'key': 0x70},
      ]);
      await another.up();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.tap(find.byTooltip('Hide game controls'));
      await tester.pump();
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pump();
      expect(find.byTooltip('F1'), findsNothing);
      expect(player.inputs.length, 4);
    },
    variant: _mobile,
  );

  testWidgets(
    'RFVP forwards touch save and load keys and releases on hide',
    (tester) async {
      final player = await _openPlayer(tester, 'rfvp');
      expect(find.byTooltip('F9'), findsNothing);
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pump();

      expect(find.text('Function keys'), findsNothing);
      expect(find.byTooltip('F4'), findsNothing);
      await tester.tap(find.byTooltip('F5'));
      final load = find.byTooltip('F9');
      final hold = await tester.startGesture(tester.getCenter(load));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.byTooltip('Hide game controls'));
      await tester.pump();
      await hold.up();

      expect(load, findsNothing);
      expect(player.inputs, [
        {'type': 5, 'key': 116},
        {'type': 6, 'key': 116},
        {'type': 5, 'key': 120},
        {'type': 6, 'key': 120},
      ]);
    },
    variant: _mobile,
  );
}

Future<void> _enableVirtualMouse(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Show game controls'));
  await tester.pump();
  await tester.tap(find.byTooltip('Use virtual mouse'));
  await tester.pump();
  expect(find.byIcon(Icons.gps_fixed), findsOneWidget);
}

Future<
  ({
    List<Map<Object?, Object?>> inputs,
    Future<Object?> Function(String, Map<String, Object?>) send,
  })
>
_openPlayer(WidgetTester tester, String runtime) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final inputs = <Map<Object?, Object?>>[];
  messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
    if (call.method == 'open') {
      return {
        'textureId': 5,
        'session': 9,
        'route': {'runtime': runtime},
      };
    }
    if (call.method == 'input') {
      inputs.add(call.arguments as Map<Object?, Object?>);
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(runtimeChannel, null));

  Future<Object?> send(String method, Map<String, Object?> fields) async {
    final result = Completer<Object?>();
    unawaited(
      messenger.handlePlatformMessage(
        runtimeChannel.name,
        runtimeChannel.codec.encodeMethodCall(MethodCall(method, fields)),
        (data) => result.complete(
          data == null ? null : runtimeChannel.codec.decodeEnvelope(data),
        ),
      ),
    );
    return result.future;
  }

  await tester.pumpWidget(
    MaterialApp(
      home: RuntimePlayerPage(
        game: GameEntry(
          path: '/fixture',
          title: 'Pointer fixture',
          runtime: runtime,
        ),
        onStarted: () {},
        onFinished: (_) {},
      ),
    ),
  );
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pump();
  await send('frameSize', {'width': 640, 'height': 360});
  await tester.pumpAndSettle();
  return (inputs: inputs, send: send);
}
