import 'dart:async';

import 'package:aether_player/runtime_overlay.dart';
import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'runtime display modes share texture, overlay and input geometry',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1200);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final inputs = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        if (call.method == 'open') return {'textureId': 5, 'session': 9};
        if (call.method == 'input') {
          inputs.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(runtimeChannel, null),
      );

      Future<Object?> event(String method, Map<String, Object?> fields) async {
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
        await tester.pumpAndSettle();
        return reply.future;
      }

      Future<void> aspect(String mode, {int session = 9}) async {
        await event('runtimeAspectMode', {'session': session, 'mode': mode});
      }

      Future<Object?> warp(double u, double v, {int session = 9}) =>
          event('runtimeCursorWarp', {'session': session, 'u': u, 'v': v});

      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: '/fixture',
              title: 'Display fixture',
              runtime: 'systemc',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await event('frameSize', {'width': 640, 'height': 360});
      final texture = find.byType(Texture);
      const contain = Rect.fromLTWH(0, 75, 800, 450);
      expect(tester.getRect(texture), contain);
      await aspect('stretch', session: 8);
      expect(tester.getRect(texture), contain);

      await aspect('native');
      expect(tester.getRect(texture), const Rect.fromLTWH(80, 120, 640, 360));
      expect(await warp(.25, .25), {
        'x': 240.0,
        'y': 210.0,
        'viewWidth': 800.0,
        'viewHeight': 600.0,
      });
      await tester.tapAt(const Offset(400, 100));
      expect(inputs, isEmpty);

      await aspect('stretch');
      expect(tester.getRect(texture), const Rect.fromLTWH(0, 0, 800, 600));
      await event('runtimeOverlay', {
        'session': 9,
        'width': 640,
        'height': 360,
        'labels': [
          {
            'text': 'Overlay marker',
            'visible': -1,
            'x': 100,
            'y': 90,
            'width': 160,
            'height': 40,
            'fontSize': 12,
            'color': 0xffffffff,
          },
        ],
      });
      final label = find.descendant(
        of: find.byType(RuntimeOverlayView),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.textSpan?.toPlainText() == 'Overlay marker',
        ),
      );
      expect(tester.getTopLeft(label), const Offset(125, 150));
      await tester.tapAt(const Offset(160, 300));
      expect(inputs.last, containsPair('x', 128.0));
      expect(inputs.last, containsPair('y', 180.0));

      await aspect('cover');
      expect(tester.getRect(texture), const Rect.fromLTWH(-133, 0, 1066, 600));
      await tester.tapAt(const Offset(267, 300));
      expect(inputs.last['x'], closeTo(400 * 640 / 1066, .001));
      expect(inputs.last['y'], 180.0);
      expect(await warp(0, .5), isNull);
      expect(await warp(.5, .5, session: 8), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(await warp(.5, .5), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(await warp(.5, .5), {
        'x': 400.0,
        'y': 300.0,
        'viewWidth': 800.0,
        'viewHeight': 600.0,
      });

      await aspect('contain');
      expect(tester.getRect(texture), contain);
      await aspect('unrecognized');
      expect(tester.getRect(texture), contain);
    },
  );
}
