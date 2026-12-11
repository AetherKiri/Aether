import 'dart:async';

import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _mobile = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

void main() {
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
    'RFVP forwards touch save and load keys and releases on hide',
    (tester) async {
      final player = await _openPlayer(tester, 'rfvp');
      expect(find.byTooltip('F9'), findsNothing);
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pump();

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
