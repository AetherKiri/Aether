import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'both native runtimes start, pause, resume, exit and reopen',
    (tester) async {
      // The macOS app is sandboxed. Write the redistributable CI fixtures into
      // its own temporary directory so the real plugin can open them.
      const encodedScript = String.fromEnvironment('AETHER_ONS_SMOKE_SCRIPT');
      expect(
        encodedScript,
        isNotEmpty,
        reason: 'Pass tests/fixtures/onscripter_smoke/0.txt',
      );
      final scratch = await Directory.systemTemp.createTemp('aether-flutter-');
      addTearDown(() => scratch.delete(recursive: true));
      final ons = await Directory('${scratch.path}/ONS').create();
      await File('${ons.path}/0.txt').writeAsBytes(base64Decode(encodedScript));
      final system3 = await Directory('${scratch.path}/System3').create();
      await _writeSystem3Fixture(system3);

      final savedShell = await ShellData.load();
      addTearDown(savedShell.save);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      var chosenFolder = ons.path;
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => chosenFolder),
      );
      final importButton = find.byWidgetPredicate(
        (widget) =>
            widget is AstryxButton &&
            widget.key == const Key('import-game') &&
            widget.onPressed != null,
        description: 'enabled Import button',
      );
      await _waitFor(tester, importButton.hitTestable());
      final onsGame = (folder: ons, frameRatio: 640 / 480);
      final system3Game = (folder: system3, frameRatio: 640 / 400);
      for (final game in [onsGame, system3Game, onsGame, system3Game]) {
        chosenFolder = game.folder.path;
        debugPrint(
          'Opening ${game.folder.path.split(Platform.pathSeparator).last}',
        );
        final play = find.byKey(ValueKey('play-$chosenFolder'));
        if (play.evaluate().isEmpty) {
          await tester.tap(importButton);
          await _waitFor(tester, play.hitTestable());
        }
        await tester.tap(play);
        final texture = find.byType(Texture);
        await _waitFor(tester, texture);
        expect(
          tester.getSize(texture).aspectRatio,
          closeTo(game.frameRatio, 0.001),
        );

        final pause = find.byKey(const Key('pause-game'));
        await tester.tap(pause);
        await _waitFor(
          tester,
          find.descendant(of: pause, matching: find.byIcon(Icons.play_arrow)),
        );
        await tester.tap(pause);
        await _waitFor(
          tester,
          find.descendant(of: pause, matching: find.byIcon(Icons.pause)),
        );

        await tester.tap(find.byKey(const Key('exit-game')));
        final confirm = find.byKey(const Key('confirm-exit'));
        await _waitFor(tester, confirm.hitTestable());
        await tester.tap(confirm);
        await _waitFor(tester, importButton.hitTestable());
        expect(texture, findsNothing);
      }
      final savedLibrary = await ShellData.load();
      expect(
        savedLibrary.games.map((entry) => entry.runtime),
        unorderedEquals(['onscripter', 'system3']),
      );
      expect(savedLibrary.games.every((entry) => entry.lastPlayed > 0), isTrue);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 35)) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  final messages = tester
      .widgetList<Text>(find.byType(Text))
      .map((v) => v.data);
  expect(
    finder,
    findsOneWidget,
    reason: 'Visible text: ${messages.join(" / ")}',
  );
}

Future<void> _writeSystem3Fixture(Directory directory) async {
  // Minimal DRI archive matching the repository's System3 native contract.
  final archive = Uint8List(768)
    ..[0] = 2
    ..[2] = 3
    ..[4] = 4
    ..[256] = 1
    ..[257] = 1;
  final script = [2, 0, ..."'Flutter fixture'A@".codeUnits, 2, 0];
  archive.setRange(512, 512 + script.length, script);
  await File('${directory.path}/ADISK.DAT').writeAsBytes(archive);
  await File('${directory.path}/ACG.DAT').create();
  await File(
    '${directory.path}/system3.ini',
  ).writeAsString('[config]\ngame=system3_generic\nencoding=utf8\n');
}
