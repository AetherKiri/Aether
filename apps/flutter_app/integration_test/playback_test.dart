import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'alice_fixture.dart';
import 'archive_fixture.dart';
import 'cover_fixture.dart';
import 'launch_file_fixture.dart';
import 'minori_playback_fixture.dart';
import 'save_transfer_fixture.dart';
import 'system4_fixture.dart';
import 'systemnnn_fixture.dart';
import 'text_settings_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  const rfvpScript = String.fromEnvironment('AETHER_RFVP_SMOKE_HCB');
  testWidgets(
    'RFVP imports an HCB, receives input and saves to the game directory',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-rfvp-');
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
        } finally {
          await game.delete(recursive: true);
        }
      });
      await File(
        '${game.path}/input.hcb',
      ).writeAsBytes(base64Decode(rfvpScript));
      final savedShell = await ShellData.load();
      addTearDown(savedShell.save);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final importGame = find
          .byWidgetPredicate(
            (widget) =>
                widget is AstryxButton &&
                widget.key == const Key('import-game') &&
                widget.onPressed != null,
          )
          .hitTestable();
      await _waitFor(tester, importGame);
      await tester.tap(importGame);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(tester, play);
      final entry = (await ShellData.load()).games.single;
      expect(entry.runtime, 'rfvp');
      expect(entry.launchFile, 'input.hcb');

      final texture = find.byType(Texture);
      Future<void> start() async {
        await tester.tap(play);
        await _waitFor(tester, texture);
        expect(tester.getSize(texture).aspectRatio, closeTo(1024 / 640, 0.001));
      }

      await start();
      final rect = tester.getRect(texture);
      await tester.tapAt(
        rect.topLeft + Offset(rect.width * 200 / 1024, rect.height * 200 / 640),
      );
      final saveKey = await tester.sendKeyDownEvent(LogicalKeyboardKey.f5);
      expect(saveKey, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f5);
      final bank = Directory('${game.path}/savedata/rfvp');
      final deadline = Stopwatch()..start();
      var slots = <File>[];
      while (deadline.elapsed < const Duration(seconds: 5) && slots.isEmpty) {
        if (await bank.exists()) {
          slots = await bank
              .list(recursive: true)
              .where(
                (path) => path is File && path.path.endsWith('/rfvp_s000.bin'),
              )
              .cast<File>()
              .toList();
        }
        if (slots.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
      expect(slots, hasLength(1));
      expect(await slots.single.length(), greaterThan(16000));

      await tester.tap(find.byKey(const Key('exit-game')));
      final exit = find.byKey(const Key('confirm-exit')).hitTestable();
      await _waitFor(tester, exit);
      await tester.tap(exit);
      await _waitFor(tester, play);
      await start();
    },
    skip: rfvpScript.isEmpty,
  );

  testWidgets(
    'SystemNNN plays its startup movie and reloads a PC save',
    exerciseSystemNnnPlayback,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Minori imports, reveals dialogue, follows a choice and reloads a save',
    exerciseMinoriPlayback,
    skip: !const bool.fromEnvironment('AETHER_EXPECT_MINORI'),
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'System 4 opens an AIN, handles startup dialogs and reopens a save',
    exerciseSystem4Playback,
    skip: !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM4'),
    timeout: const Timeout(Duration(minutes: 2)),
  );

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

  testWidgets('macOS reads and writes portable ONS text settings', (_) async {
    await exerciseGameText();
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
      await writeSystem3Fixture(system3);
      final system35 = await Directory('${scratch.path}/System35').create();
      await writeSystem35Fixture(system35);
      final n2system = await Directory('${scratch.path}/N2System').create();
      final n2Scripts = await Directory('${n2system.path}/nss').create();
      const n2Profile = String.fromEnvironment('AETHER_N2SYSTEM_SMOKE_PROFILE');
      const n2Script = String.fromEnvironment('AETHER_N2SYSTEM_SMOKE_SCRIPT');
      expect(n2Profile, isNotEmpty, reason: 'Pass the N2System smoke profile');
      expect(n2Script, isNotEmpty, reason: 'Pass the N2System smoke script');
      await File(
        '${n2system.path}/aether-n2system.json',
      ).writeAsBytes(base64Decode(n2Profile));
      await File(
        '${n2Scripts.path}/boot.nss',
      ).writeAsBytes(base64Decode(n2Script));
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
      final n2Game = (folder: n2system, frameRatio: 320 / 180);
      final games = [onsGame, system3Game, system35Game, n2Game];
      const expectWa2 = bool.fromEnvironment('AETHER_EXPECT_WA2');
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(
        providers,
        containsAll(['onscripter', 'system3', 'xsystem35', 'n2system']),
      );
      final wa2 = Directory('${scratch.path}/WA2');
      if (expectWa2) {
        expect(providers, contains('wa2'));
        await wa2.create();
        // The provider fallback title can run with these asset-free markers.
        await File('${wa2.path}/WA2.exe').create();
        await File('${wa2.path}/script.pak').writeAsString('KCAP');
        await File('${wa2.path}/BGM.PAK').writeAsBytes([0x4c, 0x41, 0x43, 0]);
        games.add((folder: wa2, frameRatio: 1280 / 720));
      }
      expect(
        await runtimeChannel.invokeMethod<int>('cacheUsage'),
        isNonNegative,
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
        await expectLater(
          runtimeChannel.invokeMethod<int>('clearRuntimeCache'),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'cache_busy',
            ),
          ),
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

        if (game == n2Game) {
          // The script waits for three separate presses and then exits normally.
          for (var press = 0; press < 3; press++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
          }
        } else {
          await tester.tap(find.byKey(const Key('exit-game')));
          final confirm = find.byKey(const Key('confirm-exit'));
          await _waitFor(tester, confirm.hitTestable());
          await tester.tap(confirm);
        }
        await _waitFor(tester, importButton.hitTestable());
        expect(texture, findsNothing);
        expect(
          find.textContaining('runtime requested termination'),
          findsNothing,
        );
      }
      final savedLibrary = await ShellData.load();
      expect(
        savedLibrary.games.map((entry) => entry.runtime),
        unorderedEquals([
          'onscripter',
          'system3',
          'xsystem35',
          'n2system',
          if (expectWa2) 'wa2',
        ]),
      );
      expect(savedLibrary.games.every((entry) => entry.lastPlayed > 0), isTrue);
      final saveRoot = Directory('${system35.path}/savedata/xsystem35');
      expect(
        await saveRoot.list().where((entry) => entry is Directory).length,
        1,
      );
      expect(
        await Directory('${n2system.path}/savedata/AetherN2System').exists(),
        isTrue,
      );

      if (expectWa2) {
        expect(await Directory('${wa2.path}/savedata/wa2').exists(), isTrue);
      }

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

      if (providers?.contains('rfvp') == true) return;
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
