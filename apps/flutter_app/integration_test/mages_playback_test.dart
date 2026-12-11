import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart';
import 'runtime_frame_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  const setting = String.fromEnvironment('AETHER_EXPECT_MAGES');
  const fixtureProfile = bool.fromEnvironment('AETHER_MAGES_FIXTURE_PROFILE');

  testWidgets(
    'MAGES keeps detection with and without the native provider',
    (tester) async {
      final game = await _createGame();
      addTearDown(() => game.parent.delete(recursive: true));
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      final available = setting == 'true';
      expect(providers?.contains('mages'), available);
      final inspected = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(inspected, containsPair('runtime', 'mages'));
      expect(inspected, containsPair('canPlay', available));
      if (!available) {
        expect(inspected, containsPair('routeReason', 'provider_missing'));
      }
    },
    skip: setting.isEmpty,
  );

  testWidgets(
    'MAGES opens the bundled test profile from the game library',
    (tester) async {
      final game = await _createGame();
      final previous = await ShellData.load();
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
          await previous.save();
        } finally {
          await game.parent.delete(recursive: true);
        }
      });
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
      await waitFor(tester, import);
      await tester.tap(import);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await waitFor(tester, play);
      expect((await ShellData.load()).games.single.runtime, 'mages');

      final slot = File('${game.path}/savedata/mages/saves/mo8/checkpoint.dat');
      final basePaths = File('${game.path}/savedata/mages/basepaths.lua');
      final texture = find.byType(Texture);
      for (var attempt = 0; attempt < 2; attempt++) {
        await tester.tap(play);
        await waitFor(tester, texture);
        if (Platform.isAndroid && attempt == 0) {
          await binding.convertFlutterSurfaceToImage();
        }
        await expectRuntimeFrameColor(binding, tester, 'mages-$attempt', (
          0,
          0,
          0,
        ));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await exitGame(tester);
        expect(
          await basePaths.readAsString(),
          contains('/savedata/mages/saves'),
        );
        if (attempt == 0) {
          await slot.writeAsString('existing save');
        } else {
          expect(await slot.readAsString(), 'existing save');
        }
      }
    },
    skip: !(Platform.isIOS || Platform.isAndroid) || !fixtureProfile,
  );
}

Future<Directory> _createGame() async {
  final temp = await Directory.systemTemp.createTemp('aether-mages-');
  final game = await Directory('${temp.path}/mo8').create();
  for (final entry in ['script.mpk', 'system.mpk', 'bg1.mpk']) {
    await File('${game.path}/$entry').create();
  }
  return game;
}
