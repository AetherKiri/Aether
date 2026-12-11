import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'archive_fixture.dart';
import 'cover_fixture.dart';
import 'launch_file_fixture.dart';
import 'save_transfer_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'macOS exports and restores game-scoped portable saves',
    (_) async {
      await exercisePortableSaves();
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets('macOS discovers and edits a portable local cover', (_) async {
    await exerciseGameCover();
  });

  testWidgets('macOS uses shared validation for hand-picked launch files', (
    _,
  ) async {
    await exerciseLaunchFileSelection();
  });

  testWidgets(
    'macOS extracts password-protected archives into playable game folders',
    (tester) async {
      final scratch = await Directory.systemTemp.createTemp(
        'aether-mac-archive-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final archive = await writeOnsArchive(scratch, encrypted: true);
      final input = {'path': archive.path};
      final catalog = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspectArchive',
        input,
      );
      expect(
        catalog?['encrypted'] == true || catalog?['requiresPassword'] == true,
        isTrue,
      );
      final rejected = await runtimeChannel.invokeMapMethod<String, Object?>(
        'extractArchive',
        {...input, 'password': 'incorrect'},
      );
      expect(rejected, containsPair('requiresPassword', true));

      final extracted = (await runtimeChannel.invokeMapMethod<String, Object?>(
        'extractArchive',
        {...input, 'password': archiveFixturePassword},
      ))!;
      expect(extracted, containsPair('status', 0));
      final game = Directory(extracted['gamePath'] as String);
      expect(game.path, contains('/Library/Application Support/Games/'));
      addTearDown(() => game.delete(recursive: true));
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(details, containsPair('runtime', 'onscripter'));
      expect(details, containsPair('canPlay', true));
    },
  );

  testWidgets(
    'native runtimes start, pause, resume, exit and reopen',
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
      final system35 = await Directory('${scratch.path}/System35').create();
      await _writeSystem35Fixture(system35);
      final rfvp = await Directory('${scratch.path}/RFVP').create();
      final hcb = ByteData(24)
        ..setUint32(0, 8, Endian.little)
        ..setUint32(8, 4, Endian.little)
        ..setUint8(18, 1);
      await File(
        '${rfvp.path}/Script.HCB',
      ).writeAsBytes(hcb.buffer.asUint8List());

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
      final system35Game = (folder: system35, frameRatio: 640 / 480);
      final games = [onsGame, system3Game, system35Game];
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        containsAll(['onscripter', 'system3', 'xsystem35']),
      );
      for (final game in [...games, ...games]) {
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
        unorderedEquals(['onscripter', 'system3', 'xsystem35']),
      );
      expect(savedLibrary.games.every((entry) => entry.lastPlayed > 0), isTrue);
      final saveRoot = Directory('${system35.path}/savedata/xsystem35');
      expect(
        await saveRoot.list().where((entry) => entry is Directory).length,
        1,
      );

      chosenFolder = rfvp.path;
      await tester.tap(importButton);
      final unavailable = find.byKey(ValueKey('play-${rfvp.path}'));
      await _waitFor(tester, unavailable.hitTestable());
      final imported = (await ShellData.load()).games.singleWhere(
        (entry) => entry.path == rfvp.path,
      );
      expect(imported.runtime, 'rfvp');
      expect(imported.launchFile, 'Script.HCB');
      expect(imported.metadataSignals, contains('fvp-hcb'));

      await tester.tap(unavailable);
      await _waitFor(tester, find.textContaining('provider_missing'));
      expect(find.byType(Texture), findsNothing);
      expect(
        (await ShellData.load()).games
            .singleWhere((game) => game.path == rfvp.path)
            .lastPlayed,
        0,
      );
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

Future<void> _writeSystem35Fixture(Directory directory) async {
  // The same minimal ALD scenario used by the shared native session test.
  const page = [
    0x53,
    0x33,
    0x35,
    0x30,
    16,
    0,
    0,
    0,
    38,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0x57,
    0x57,
    0x02,
    0x80,
    0x7f,
    0x01,
    0xe0,
    0x7f,
    0x58,
    0x7f,
    0x59,
    0x43,
    0x7f,
    0x41,
    0x7f,
    0x40,
    26,
    0,
    0,
    0,
  ];
  final archive = Uint8List(1024)
    ..[0] = 1
    ..[3] = 2
    ..[6] = 2
    ..[256] = 1
    ..[257] = 2
    ..[512] = 16
    ..[516] = page.length
    ..setRange(528, 528 + page.length, page);
  await File('${directory.path}/ADISK.ALD').writeAsBytes(archive);
}
