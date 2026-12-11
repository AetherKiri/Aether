import 'dart:async';
import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'entisgls_fixture.dart';
import 'runtime_frame_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'EntisGLS renders an original NOA scene and reopens the game',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-entisgls-');
      addTearDown(() => game.delete(recursive: true));
      await writeEntisGlsFixture(game);
      final save = await Directory('${game.path}/savedata').create();
      final slot = await File(
        '${save.path}/slot.dat',
      ).writeAsString('original');
      final arguments = {'path': game.path};
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        arguments,
      );
      expect(details, containsPair('runtime', 'entisgls'));
      expect(details, containsPair('canPlay', true));

      addTearDown(() async {
        runtimeChannel.setMethodCallHandler(null);
        await runtimeChannel.invokeMethod<void>('close');
      });
      for (var play = 0; play < 2; ++play) {
        final presented = Completer<void>();
        runtimeChannel.setMethodCallHandler((call) async {
          if (call.method == 'frameSize') {
            final frame = call.arguments as Map;
            if (frame['width'] == 320 && frame['height'] == 180) {
              if (!presented.isCompleted) presented.complete();
            }
          } else if (call.method == 'ended' && !presented.isCompleted) {
            presented.completeError(
              StateError('EntisGLS stopped: ${call.arguments}'),
            );
          }
          return null;
        });
        final opened = await runtimeChannel.invokeMapMethod<String, Object?>(
          'open',
          arguments,
        );
        expect(opened?['route'], containsPair('runtime', 'entisgls'));
        expect(opened?['route'], containsPair('host', 'native'));
        final textureId = opened?['textureId'] as int;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 320,
                height: 180,
                child: Texture(textureId: textureId),
              ),
            ),
          ),
        );
        await presented.future.timeout(const Duration(seconds: 20));
        if (Platform.isIOS) {
          await expectRuntimeFrameColor(
            binding,
            tester,
            'entisgls-title-$play',
            (208, 64, 32),
          );
        }

        await runtimeChannel.invokeMethod<void>('setPaused', true);
        await runtimeChannel.invokeMethod<void>('setPaused', false);
        await runtimeChannel.invokeMethod<void>('input', {
          'type': 5,
          'key': 13,
        });
        await runtimeChannel.invokeMethod<void>('input', {
          'type': 6,
          'key': 13,
        });
        await runtimeChannel.invokeMethod<void>('close');
        expect(await slot.readAsString(), 'original');
      }
    },
    skip:
        Platform.isAndroid ||
        !const bool.fromEnvironment('AETHER_EXPECT_ENTISGLS'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
