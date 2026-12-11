import 'package:aether_player/flash_player_page.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('aether/flash_touch_pointer_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '$platform Flash pointer controls target the stage and release',
      (tester) async {
        final inputs = <Map<Object?, Object?>>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'openFlash':
            case 'flashState':
              return {'textureId': 31, 'width': 320, 'height': 240};
            case 'flashInput':
              inputs.add(call.arguments as Map<Object?, Object?>);
              return null;
            case 'flashForeground':
            case 'closeFlash':
              return null;
            default:
              fail('Unexpected Flash call ${call.method}');
          }
        });

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: const FlashPlayerPage(
              channel: channel,
              title: 'Touch Pointer',
              location: {'source': 'flash-catalog', 'relative': 'pointer.swf'},
              preferences: defaultPlaybackPreferences,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Show game controls'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Show pointer controls'));
        await tester.pumpAndSettle();

        final stage = tester.getRect(find.byType(Texture));
        final target =
            stage.topLeft + Offset(stage.width / 4, stage.height / 4);
        await tester.tapAt(target);
        await tester.pump();
        expect(inputs.map((event) => event['kind']), [3]);
        expect(inputs.single['x'], closeTo(80, 0.01));
        expect(inputs.single['y'], closeTo(60, 0.01));
        expect(tester.getCenter(find.byIcon(Icons.gps_fixed)), target);
        inputs.clear();

        final right = find.bySemanticsLabel('Right click');
        expect(right.hitTestable(), findsOneWidget);
        final drag = await tester.startGesture(
          tester.getCenter(right),
          pointer: 101,
        );
        await tester.pump(const Duration(milliseconds: 150));
        await tester.tapAt(stage.center);
        await drag.up();
        await tester.pump();
        expect(inputs.map((event) => (event['kind'], event['code'])), [
          (4, 1),
          (3, 0),
          (5, 1),
        ]);
        expect(inputs.first['x'], closeTo(80, 0.01));
        expect(inputs.first['y'], closeTo(60, 0.01));
        expect(inputs.last['x'], closeTo(160, 0.01));
        expect(inputs.last['y'], closeTo(120, 0.01));
        inputs.clear();

        final mouse = await tester.startGesture(
          stage.center,
          pointer: 104,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await tester.tap(right);
        await mouse.up();
        await tester.pump();
        expect(inputs.map((event) => (event['kind'], event['code'])), [
          (3, 0),
          (4, 1),
          (5, 1),
        ]);
        inputs.clear();

        await tester.tap(find.bySemanticsLabel('Scroll down'));
        final wheel = await tester.startGesture(
          tester.getCenter(find.bySemanticsLabel('Scroll up')),
          pointer: 102,
        );
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pump(const Duration(milliseconds: 180));
        expect(inputs.map((event) => (event['kind'], event['y'])), [
          (6, -1.0),
          (6, 1.0),
        ]);
        await tester.pump(const Duration(milliseconds: 180));
        expect(inputs.length, greaterThan(2));
        expect(
          inputs.skip(2).map((event) => (event['kind'], event['y'])),
          everyElement((6, 1.0)),
        );

        // Closing the overlay cancels a held wheel before the finger lifts.
        final beforeHide = inputs.length;
        await tester.tap(find.byTooltip('Hide game controls'));
        await tester.pump(const Duration(milliseconds: 500));
        await wheel.up();
        expect(inputs.length, beforeHide);
        expect(find.byIcon(Icons.gps_fixed), findsNothing);
        inputs.clear();
        await tester.tapAt(stage.center);
        await tester.pump();
        expect(inputs.map((event) => (event['kind'], event['code'])), [
          (3, 0),
          (4, 0),
          (5, 0),
        ]);

        await tester.tap(find.byTooltip('Show game controls'));
        await tester.pumpAndSettle();
        inputs.clear();
        final down = await tester.startGesture(
          tester.getCenter(right),
          pointer: 103,
        );
        await tester.pump(const Duration(milliseconds: 150));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        await down.up();
        expect(inputs.map((event) => (event['kind'], event['code'])), [
          (4, 1),
          (5, 1),
        ]);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
