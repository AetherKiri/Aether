import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Endian;

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'alice_fixture.dart';
import 'desktop_alice_playback.dart';
import 'desktop_playback_test_support.dart';

const _expectRfvp = bool.fromEnvironment('AETHER_EXPECT_RFVP');

Finder _enabledImport() => find
    .byWidgetPredicate(
      (widget) =>
          widget is AstryxButton &&
          widget.key == const Key('import-game') &&
          widget.onPressed != null,
    )
    .hitTestable();

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'Windows Flutter imports ONS and reopens a game-local save',
    (tester) async {
      final scratch = await Directory.systemTemp.createTemp('aether-windows-');
      addTearDown(() => scratch.delete(recursive: true));
      final game = await Directory('${scratch.path}/ONS 中文').create();
      await File(
        '../../tests/fixtures/onscripter_smoke/interactive/0.txt',
      ).copy('${game.path}/0.txt');
      final save = File('${game.path}/savedata/save1.dat');

      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('onscripter'),
      );
      final inspection = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(inspection, containsPair('runtime', 'onscripter'));
      expect(inspection, containsPair('canPlay', true));

      if (!_expectRfvp) {
        final unsupported = await Directory('${scratch.path}/RFVP').create();
        final hcb = ByteData(24)
          ..setUint32(0, 8, Endian.little)
          ..setUint32(8, 4, Endian.little)
          ..setUint8(18, 1);
        await File(
          '${unsupported.path}/Script.HCB',
        ).writeAsBytes(hcb.buffer.asUint8List());
        final unavailable = await runtimeChannel
            .invokeMapMethod<String, Object?>('inspect', {
              'path': unsupported.path,
            });
        expect(unavailable, containsPair('runtime', 'rfvp'));
        expect(unavailable, containsPair('canPlay', false));
        await expectLater(
          runtimeChannel.invokeMethod<Object?>('open', {
            'path': unsupported.path,
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.details,
              'route',
              containsPair('reason', 'provider_missing'),
            ),
          ),
        );
      }

      final previousShell = await runtimeChannel.invokeMethod<String>(
        'loadShell',
      );
      addTearDown(
        () => runtimeChannel.invokeMethod<void>(
          'saveShell',
          previousShell ?? '{}',
        ),
      );
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final import = _enabledImport();
      await waitFor(tester, import);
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
      expect((await ShellData.load()).games.single.path, game.path);
      await start();
      await exitGame(tester);
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'Windows Flutter imports RFVP and saves through the playback texture',
    (tester) async {
      final scratch = await Directory.systemTemp.createTemp('aether-rfvp-');
      addTearDown(() => scratch.delete(recursive: true));
      final game = await Directory('${scratch.path}/RFVP 中文').create();
      final source = File(
        const String.fromEnvironment(
          'AETHER_RFVP_FIXTURE',
          defaultValue:
              '../../out/flutter-native/windows/x64/rfvp-input-fixture.hcb',
        ),
      );
      await source.copy('${game.path}/input.hcb');
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('rfvp'),
      );
      final inspection = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(inspection, containsPair('runtime', 'rfvp'));
      expect(inspection, containsPair('canPlay', true));

      final previousShell = await runtimeChannel.invokeMethod<String>(
        'loadShell',
      );
      addTearDown(
        () => runtimeChannel.invokeMethod<void>(
          'saveShell',
          previousShell ?? '{}',
        ),
      );
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final import = _enabledImport();
      await waitFor(tester, import);
      await tester.tap(import);

      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      final texture = find.byType(Texture);
      Future<void> start() async {
        await waitFor(tester, play);
        await tester.tap(play);
        await waitFor(tester, texture);
        expect(tester.getSize(texture).aspectRatio, closeTo(1024 / 640, 0.001));
      }

      await start();
      final pointer = await tester.startGesture(tester.getCenter(texture));
      await tester.pump(const Duration(milliseconds: 80));
      await pointer.up();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f5);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f5);
      final save = File(
        '${game.path}/savedata/rfvp/03039d9aee24b3a8/save/rfvp_s000.bin',
      );
      final deadline = Stopwatch()..start();
      while (!await save.exists() && deadline.elapsed.inSeconds < 15) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await save.length(), greaterThan(16000));
      await exitGame(tester);

      await start();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f9);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f9);
      await exitGame(tester);
      expect((await ShellData.load()).games.single.path, game.path);
    },
    skip: !Platform.isWindows || !_expectRfvp,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  registerAlicePlaybackTests(
    'Windows',
    enabled: Platform.isWindows,
    platformDialogs: true,
  );

  testWidgets(
    'Windows System 3.9 waits for the current session before delivering a startup prompt',
    (tester) async {
      final game = await Directory.systemTemp.createTemp(
        'System 3.9 startup 中文 ',
      );
      addTearDown(() => game.delete(recursive: true));
      await writeSystem35Fixture(game, system39: true, promptAtLaunch: true);
      final sessions = <int>[];
      final firstReply = Completer<String>();
      final secondReply = Completer<String>();
      runtimeChannel.setMethodCallHandler((call) async {
        if (call.method == 'runtimePlatformDialog') {
          final request = call.arguments as Map<Object?, Object?>;
          sessions.add(request['session'] as int);
          return sessions.length == 1 ? firstReply.future : secondReply.future;
        }
        return null;
      });
      addTearDown(() async {
        if (!firstReply.isCompleted) firstReply.complete('result=0&text=');
        if (!secondReply.isCompleted) secondReply.complete('result=0&text=');
        await runtimeChannel.invokeMethod<void>('close');
        runtimeChannel.setMethodCallHandler(null);
      });

      Future<int> open() async {
        final reply = await runtimeChannel.invokeMapMethod<String, Object?>(
          'open',
          {'path': game.path},
        );
        expect(reply, containsPair('requiresPlatformReady', true));
        return reply!['session'] as int;
      }

      Future<void> waitForRequests(int count) async {
        final deadline = Stopwatch()..start();
        while (sessions.length < count && deadline.elapsed.inSeconds < 15) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(sessions.length, count);
      }

      final bank = Directory('${game.path}/savedata/xsystem35');
      Future<bool> hasSlot() async =>
          await bank.exists() &&
          await bank
              .list(recursive: true)
              .any(
                (file) =>
                    file is File && file.path.toLowerCase().endsWith('.asd'),
              );

      final first = await open();
      await tester.pump(const Duration(milliseconds: 250));
      expect(sessions, isEmpty);
      await runtimeChannel.invokeMethod<void>('runtimePlatformReady', first);
      await waitForRequests(1);
      expect(sessions, [first]);

      await runtimeChannel.invokeMethod<void>('close');
      expect(await hasSlot(), isFalse);
      final second = await open();
      expect(second, isNot(first));
      firstReply.complete('result=1&text=6');
      await runtimeChannel.invokeMethod<void>('runtimePlatformReady', first);
      await tester.pump(const Duration(milliseconds: 250));
      expect(sessions, [first]);
      expect(await hasSlot(), isFalse);

      await runtimeChannel.invokeMethod<void>('runtimePlatformReady', second);
      await waitForRequests(2);
      expect(sessions, [first, second]);
      secondReply.complete('result=1&text=5');
      final deadline = Stopwatch()..start();
      while (!await hasSlot() && deadline.elapsed.inSeconds < 15) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await hasSlot(), isTrue);
    },
    skip:
        !Platform.isWindows ||
        !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM35'),
    timeout: const Timeout(Duration(minutes: 3)),
  );

  for (final accept in [true, false]) {
    testWidgets(
      'Windows System 3.9 ${accept ? 'accepts' : 'cancels'} MJ inside the game texture',
      (tester) async {
        final game = await Directory.systemTemp.createTemp('System 3.9 MJ 中文 ');
        addTearDown(() => game.delete(recursive: true));
        await writeSystem35Fixture(game, system39: true, inlineTextInput: true);
        final firstFrame = Completer<void>();
        final prompts = <Object?>[];
        runtimeChannel.setMethodCallHandler((call) async {
          if (call.method == 'frameSize' && !firstFrame.isCompleted) {
            firstFrame.complete();
          }
          if (call.method == 'runtimePlatformDialog') {
            prompts.add(call.arguments);
          }
          return null;
        });
        addTearDown(() async {
          await runtimeChannel.invokeMethod<void>('close');
          runtimeChannel.setMethodCallHandler(null);
        });

        final opened = await runtimeChannel.invokeMapMethod<String, Object?>(
          'open',
          {'path': game.path},
        );
        expect(opened, containsPair('requiresPlatformReady', true));
        await runtimeChannel.invokeMethod<void>(
          'runtimePlatformReady',
          opened!['session'],
        );
        await firstFrame.future.timeout(const Duration(seconds: 15));

        Future<void> press(int key) async {
          await runtimeChannel.invokeMethod<void>('input', {
            'type': 5,
            'key': key,
          });
          await tester.pump(const Duration(milliseconds: 140));
          await runtimeChannel.invokeMethod<void>('input', {
            'type': 6,
            'key': key,
          });
        }

        await press(13);
        await tester.pump(const Duration(milliseconds: 250));
        expect(prompts, isEmpty);
        await runtimeChannel.invokeMethod<void>('input', {
          'type': 7,
          'unicode': 0x5a,
        });
        await press(accept ? 13 : 27);

        final bank = Directory('${game.path}/savedata/xsystem35');
        final deadline = Stopwatch()..start();
        File? slot;
        while (slot == null && deadline.elapsed.inSeconds < 15) {
          if (await bank.exists()) {
            await for (final file in bank.list(recursive: true)) {
              if (file is File && file.path.toLowerCase().endsWith('.asd')) {
                slot = file;
                break;
              }
            }
          }
          if (slot == null) await tester.pump(const Duration(milliseconds: 50));
        }
        expect(slot, isNotNull);
        await runtimeChannel.invokeMethod<void>('close');
        final saved = String.fromCharCodes(await slot!.readAsBytes());
        expect(
          saved,
          contains('$system35InlineInitialText${accept ? 'Z' : ''}\u0000'),
        );
        expect(prompts, isEmpty);
      },
      skip:
          !Platform.isWindows ||
          !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM35'),
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
