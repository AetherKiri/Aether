import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'runtime_frame_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'Siglus stays recognizable with its provider disabled',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-siglus-off-');
      addTearDown(() => game.delete(recursive: true));
      await File(
        '${game.path}/Gameexe.ini',
      ).writeAsString('#SCREEN_SIZE=640,360');
      final saves = await Directory('${game.path}/save_chs').create();
      final slot = await File('${saves.path}/0000.sav').writeAsString('legacy');
      final arguments = {'path': game.path};
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('siglus')),
      );
      final metadata = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        arguments,
      );
      expect(metadata, containsPair('runtime', 'siglus'));
      expect(metadata, containsPair('canPlay', false));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', arguments),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'provider_missing'),
          ),
        ),
      );
      expect(await slot.readAsString(), 'legacy');
      expect(await saves.list().length, 1);
    },
    skip: !const bool.fromEnvironment('AETHER_EXPECT_SIGLUS_OFF'),
  );

  const config = String.fromEnvironment('AETHER_SIGLUS_CONFIG');
  const scene = String.fromEnvironment('AETHER_SIGLUS_SCENE');
  testWidgets(
    'Siglus renders a choice and restores a game-local save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-siglus-');
      final originalLibrary = await ShellData.load();
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
          await originalLibrary.save();
        } finally {
          await game.delete(recursive: true);
        }
      });
      await File('${game.path}/Gameexe.ini').writeAsBytes(base64Decode(config));
      await File('${game.path}/Scene.pck').writeAsBytes(base64Decode(scene));
      final saves = await Directory('${game.path}/save_chs').create();
      final slot = File('${saves.path}/0000.sav');
      final resumedSlot = File('${saves.path}/0001.sav');

      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('siglus'),
      );
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final import = find
          .byWidgetPredicate(
            (widget) =>
                widget is AstryxButton &&
                widget.key == const Key('import-game') &&
                widget.onPressed != null,
          )
          .hitTestable();
      await _waitFor(
        tester,
        () => import.evaluate().isNotEmpty,
        'import button',
      );
      await tester.tap(import);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(tester, () => play.evaluate().isNotEmpty, 'play button');
      expect((await ShellData.load()).games.single.runtime, 'siglus');

      final texture = find.byType(Texture);
      Future<void> start(String screenshot) async {
        await tester.tap(play);
        await _waitFor(tester, () {
          return texture.evaluate().isNotEmpty &&
              (tester.getSize(texture).aspectRatio - 640 / 360).abs() < 0.001;
        }, 'Siglus texture');
        await _waitFor(tester, () async {
          final sample = await sampleScreen(binding, tester, screenshot);
          // Check the blue selection panel against the black area outside it.
          final panel = sample(_gamePoint(tester.getRect(texture), 228, 104));
          final outside = sample(_gamePoint(tester.getRect(texture), 450, 190));
          return panel.$3 > 65 && outside.$3 < 30;
        }, 'visible selection after the platform dialog completes');
      }

      await start('siglus-first-frame');
      await runtimeChannel.invokeMethod<void>('setPaused', true);
      await runtimeChannel.invokeMethod<void>('setPaused', false);
      await tester.tapAt(_gamePoint(tester.getRect(texture), 65, 121));
      await _waitFor(tester, () => slot.exists(), 'first save slot');
      final saved = await slot.readAsBytes();
      expect(saved.length, greaterThan(1000));
      expect(await resumedSlot.exists(), false);

      await tester.tap(find.byKey(const Key('exit-game')));
      final exit = find.byKey(const Key('confirm-exit')).hitTestable();
      await _waitFor(tester, () => exit.evaluate().isNotEmpty, 'exit dialog');
      await tester.tap(exit);
      await _waitFor(
        tester,
        () => play.evaluate().isNotEmpty,
        'library after exit',
      );

      await start('siglus-reopened');
      expect(await slot.readAsBytes(), orderedEquals(saved));
      await tester.tapAt(_gamePoint(tester.getRect(texture), 65, 169));
      await _waitFor(tester, () async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        return resumedSlot.exists();
      }, 'reloaded checkpoint to create the second slot');
      expect(await resumedSlot.length(), greaterThan(1000));
      expect(await Directory('${game.path}/savedata').exists(), false);
    },
    skip: config.isEmpty || scene.isEmpty,
  );
}

Offset _gamePoint(Rect view, double x, double y) =>
    Offset(view.left + view.width * x / 640, view.top + view.height * y / 360);

Future<void> _waitFor(
  WidgetTester tester,
  FutureOr<bool> Function() ready,
  String description,
) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 30)) {
    await tester.pump(const Duration(milliseconds: 50));
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('Timed out waiting for $description.');
}
