import 'dart:io';
import 'dart:typed_data' show Endian;

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'Linux Flutter imports ONS, forwards input and reopens its save',
    (tester) async {
      final fixture = File(
        '../../tests/fixtures/onscripter_smoke/interactive/0.txt',
      );
      final scratch = await Directory.systemTemp.createTemp('aether-linux-');
      addTearDown(() => scratch.delete(recursive: true));
      final game = await Directory('${scratch.path}/ONS 中文').create();
      await fixture.copy('${game.path}/0.txt');
      final save = File('${game.path}/savedata/save1.dat');

      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('onscripter'),
      );
      final route = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(route, containsPair('runtime', 'onscripter'));
      expect(route, containsPair('canPlay', true));

      final unavailable = await Directory('${scratch.path}/RFVP').create();
      final hcb = ByteData(24)
        ..setUint32(0, 8, Endian.little)
        ..setUint32(8, 4, Endian.little)
        ..setUint8(18, 1);
      await File(
        '${unavailable.path}/Script.HCB',
      ).writeAsBytes(hcb.buffer.asUint8List());
      final unsupported = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': unavailable.path},
      );
      expect(unsupported, containsPair('runtime', 'rfvp'));
      expect(unsupported, containsPair('canPlay', false));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', {
          'path': unavailable.path,
        }),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'route',
            containsPair('reason', 'provider_missing'),
          ),
        ),
      );

      final savedShell = await ShellData.load();
      addTearDown(savedShell.save);
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final import = find.byWidgetPredicate(
        (widget) =>
            widget is AstryxButton &&
            widget.key == const Key('import-game') &&
            widget.onPressed != null,
      );
      await waitFor(tester, import.hitTestable());
      await tester.tap(import);

      final play = find.byKey(ValueKey('play-${game.path}'));
      final texture = find.byType(Texture);
      Future<void> start() async {
        await waitFor(tester, play.hitTestable());
        await tester.tap(play);
        await waitFor(tester, texture);
        expect(tester.getSize(texture).aspectRatio, closeTo(640 / 480, 0.001));
      }

      await start();
      final pause = find.byKey(const Key('pause-game'));
      await tester.tap(pause);
      await waitFor(
        tester,
        find.descendant(of: pause, matching: find.byIcon(Icons.play_arrow)),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 150));
      expect(await save.exists(), isFalse);
      await tester.tap(pause);
      await waitFor(
        tester,
        find.descendant(of: pause, matching: find.byIcon(Icons.pause)),
      );

      await tester.tap(texture);
      final deadline = Stopwatch()..start();
      while (!await save.exists() && deadline.elapsed.inSeconds < 15) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await save.length(), greaterThan(0));
      await exitGame(tester);
      final stored = await ShellData.load();
      expect(stored.games.single.path, game.path);
      await start();
      await exitGame(tester);
    },
    skip: !Platform.isLinux,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
