import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'alice_fixture.dart';
import 'desktop_playback_test_support.dart';

void registerAlicePlaybackTests(
  String platform, {
  required bool enabled,
  bool platformDialogs = false,
}) {
  testWidgets(
    '$platform System 1–3 renders dialogue and reopens its native save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('System 3 中文 ');
      addTearDown(() => game.delete(recursive: true));
      await writeSystem3Fixture(game);

      final play = await _importAliceGame(
        tester,
        game,
        'system3',
        'system3-dat',
      );
      final texture = await _playAliceGame(tester, play, 640 / 400);
      final touch = await tester.startGesture(tester.getCenter(texture));
      await tester.pump(const Duration(milliseconds: 100));
      await touch.up();
      final slot = await _waitForAliceSlot(
        tester,
        Directory('${game.path}/savedata/system3'),
        (file) => file.uri.pathSegments.last == 'ASLEEP_A.DAT',
      );
      expect(await slot.length(), 9510);
      expect(await File('${game.path}/ASLEEP_A.DAT').exists(), isFalse);
      final savedBytes = await slot.readAsBytes();

      await exitGame(tester);
      await _playAliceGame(tester, play, 640 / 400);
      expect(await slot.readAsBytes(), savedBytes);
      await exitGame(tester);
    },
    skip: !enabled || !const bool.fromEnvironment('AETHER_EXPECT_SYSTEM3'),
    timeout: const Timeout(Duration(minutes: 3)),
  );

  for (final version in ['3.5', '3.9']) {
    testWidgets(
      '$platform System $version renders a scene and reopens its native save',
      (tester) async {
        final game = await Directory.systemTemp.createTemp(
          'System $version 中文 ',
        );
        addTearDown(() => game.delete(recursive: true));
        final numberPrompt = platformDialogs && version == '3.9';
        await writeSystem35Fixture(
          game,
          system39: version == '3.9',
          numberPrompt: numberPrompt,
        );

        final play = await _importAliceGame(
          tester,
          game,
          'xsystem35',
          'system35-scenario-ald',
        );
        await _playAliceGame(tester, play, 640 / 480);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 150));
        await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
        if (numberPrompt) {
          final field = find.byType(TextField).hitTestable();
          await waitFor(tester, field);
          final ok = find.widgetWithText(TextButton, 'OK');
          await tester.enterText(field, '99');
          await tester.pump();
          expect(tester.widget<TextButton>(ok).onPressed, isNull);
          await tester.enterText(field, '5');
          await tester.pump();
          await tester.tap(ok);
        }
        final slot = await _waitForAliceSlot(
          tester,
          Directory('${game.path}/savedata/xsystem35'),
          (file) => file.path.toLowerCase().endsWith('.asd'),
        );
        final savedBytes = await slot.readAsBytes();
        expect(savedBytes, isNotEmpty);

        await exitGame(tester);
        await _playAliceGame(tester, play, 640 / 480);
        expect(await slot.readAsBytes(), savedBytes);
        await exitGame(tester);
      },
      skip: !enabled || !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM35'),
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

Future<Finder> _importAliceGame(
  WidgetTester tester,
  Directory game,
  String runtime,
  String signal,
) async {
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains(runtime),
  );
  final route = await runtimeChannel.invokeMapMethod<String, Object?>(
    'inspect',
    {'path': game.path},
  );
  expect(route, containsPair('runtime', runtime));
  expect(route, containsPair('canPlay', true));
  expect(route!['metadataSignals'], contains(signal));

  final savedShell = await ShellData.load();
  addTearDown(savedShell.save);
  addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));
  final import = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  await waitFor(tester, import.hitTestable());
  await tester.tap(import);
  return find.byKey(ValueKey('play-${game.path}'));
}

Future<Finder> _playAliceGame(
  WidgetTester tester,
  Finder play,
  double aspect,
) async {
  await waitFor(tester, play.hitTestable());
  await tester.tap(play);
  final texture = find.byType(Texture);
  await waitFor(tester, texture);
  expect(tester.getSize(texture).aspectRatio, closeTo(aspect, 0.001));
  return texture;
}

Future<File> _waitForAliceSlot(
  WidgetTester tester,
  Directory saves,
  bool Function(File) matches,
) async {
  final deadline = Stopwatch()..start();
  do {
    if (await saves.exists()) {
      final slots = await saves
          .list(recursive: true)
          .where((file) => file is File && matches(file))
          .cast<File>()
          .toList();
      if (slots.isNotEmpty && await slots.single.length() > 0) {
        return slots.single;
      }
    }
    await tester.pump(const Duration(milliseconds: 50));
  } while (deadline.elapsed.inSeconds < 15);
  throw TestFailure('The native save was never written under ${saves.path}.');
}
