import 'dart:convert';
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
  const modes = String.fromEnvironment('AETHER_EXPECT_SYSTEMC');
  const story = String.fromEnvironment('AETHER_SYSTEMC_STORY');
  const movie = String.fromEnvironment('AETHER_SYSTEMC_MOVIE');
  const oldSlot = String.fromEnvironment('AETHER_SYSTEMC_OLD_SLOT');

  testWidgets(
    'An iOS build with SystemC off keeps the existing file-only fallback',
    (tester) async {
      final game = await _fixture(story);
      final script = File('${game.path}/A0000_00.SPT');
      final original = await script.readAsBytes();
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('systemc')),
      );
      final location = {'path': game.path};
      final inspected = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        location,
      );
      expect(inspected, containsPair('runtime', 'kirikiri'));
      expect(inspected, containsPair('canPlay', false));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', location),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'native_session_unavailable'),
          ),
        ),
      );
      expect(await script.readAsBytes(), original);
      expect(await Directory('${game.path}/savedata').exists(), false);
    },
    skip: !Platform.isIOS || modes != 'false' || story.isEmpty,
  );

  testWidgets(
    'SystemC reloads an old slot and keeps it unchanged on iOS',
    (tester) async {
      final game = await _fixture(story);
      final slot = File('${game.path}/savedata/slot-1.json');
      await slot.parent.create();
      final original = gzip.decode(base64Decode(oldSlot));
      await slot.writeAsBytes(original);
      final play = await _import(tester, game);
      await tester.tap(play);
      await waitFor(tester, find.byType(Texture));
      await _touch(tester, 430, 115); // Load at the title.
      await _touch(tester, 70, 115); // Slot 1.
      await _touch(tester, 82, 263); // Confirm.
      await _touch(tester, 70, 115); // Save from the restored scene.
      await _touch(tester, 250, 115); // Slot 2.
      await _touch(tester, 82, 263);
      final saved = File('${game.path}/savedata/slot-2.json');
      await _expectStorySave(tester, saved);
      expect(await slot.readAsBytes(), original);
      await exitGame(tester);

      await tester.tap(play);
      await waitFor(tester, find.byType(Texture));
      await _touch(tester, 970, 115); // The native title-screen Exit command.
      await _touch(tester, 82, 263);
      await waitFor(tester, play);
      expect(await slot.readAsBytes(), original);
    },
    skip:
        !Platform.isIOS || modes != 'true' || story.isEmpty || oldSlot.isEmpty,
  );

  testWidgets(
    'SystemC applies and restores the game display setting on iOS',
    (tester) async {
      final game = await _fixture(story);
      final play = await _import(tester, game);
      final texture = find.byType(Texture);
      const gameAspect = 16 / 9;

      Future<void> start() async {
        await tester.tap(play);
        await waitFor(tester, texture);
      }

      await start();
      final viewport = tester.getSize(find.byType(Scaffold).last);
      expect((viewport.aspectRatio - gameAspect).abs(), greaterThan(.2));

      Future<void> expectAspect(double aspect) async {
        final wait = Stopwatch()..start();
        while (wait.elapsed < const Duration(seconds: 4) &&
            (tester.getSize(texture).aspectRatio - aspect).abs() >= .02) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(tester.getSize(texture).aspectRatio, closeTo(aspect, .02));
      }

      Future<void> expectSetting(int mode) async {
        final file = File('${game.path}/savedata/global.json');
        final state = jsonDecode(await file.readAsString()) as Map;
        final setting = (state['settings'] as List).cast<List>().singleWhere(
          (row) => row.first == 10,
        );
        expect(setting.last, mode);
      }

      await expectAspect(gameAspect);
      await _touch(tester, 610, 115); // Settings at the title.
      await _touch(tester, 460, 73); // Fullscreen stretch.
      await expectSetting(12);
      await expectAspect(viewport.aspectRatio);
      await exitGame(tester);

      await start();
      await expectAspect(viewport.aspectRatio);
      await _touch(tester, 610, 115);
      // The player controls can cover settings near the phone's top edge.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 180));
      await expectSetting(11);
      await expectAspect(gameAspect);
      await exitGame(tester);
    },
    skip: !Platform.isIOS || modes != 'true' || story.isEmpty,
  );

  testWidgets(
    'SystemC plays an AAC movie and returns to its script on iOS',
    (tester) async {
      final game = await _fixture(movie);
      final play = await _import(tester, game);
      await tester.tap(play);
      await waitFor(tester, find.byType(Texture));
      await _touch(tester, 250, 115);
      await expectRuntimeFrameColor(binding, tester, 'systemc-movie-magenta', (
        255,
        0,
        255,
      ));
      await expectRuntimeFrameColor(binding, tester, 'systemc-movie-cyan', (
        0,
        255,
        255,
      ));
      await tester.pump(const Duration(seconds: 5));
      await _touch(tester, 70, 115);
      await _touch(tester, 70, 115);
      await _touch(tester, 82, 263);
      await _expectStorySave(tester, File('${game.path}/savedata/slot-1.json'));
      await exitGame(tester);
    },
    skip: !Platform.isIOS || modes != 'true' || movie.isEmpty,
  );
}

Future<Directory> _fixture(String packed) async {
  final root = await Directory.systemTemp.createTemp('aether-systemc-');
  addTearDown(() => root.delete(recursive: true));
  final files =
      jsonDecode(utf8.decode(gzip.decode(base64Decode(packed)))) as Map;
  for (final entry in files.entries) {
    await File(
      '${root.path}/${entry.key}',
    ).writeAsBytes(base64Decode(entry.value as String));
  }
  return root;
}

Future<Finder> _import(WidgetTester tester, Directory root) async {
  final previous = await ShellData.load();
  addTearDown(() async {
    await runtimeChannel.invokeMethod<void>('close');
    await previous.save();
  });
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains('systemc'),
  );
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => root.path));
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
  final play = find.byKey(ValueKey('play-${root.path}')).hitTestable();
  await waitFor(tester, play);
  expect((await ShellData.load()).games.single.runtime, 'systemc');
  return play;
}

Future<void> _touch(WidgetTester tester, double x, double y) async {
  final bounds = tester.getRect(find.byType(Texture));
  await tester.tapAt(
    bounds.topLeft + Offset(bounds.width * x / 1280, bounds.height * y / 720),
  );
  await tester.pump(const Duration(milliseconds: 180));
}

Future<void> _expectStorySave(WidgetTester tester, File file) async {
  final wait = Stopwatch()..start();
  while (!await file.exists() && wait.elapsed < const Duration(seconds: 8)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(await file.readAsString(), contains('Reopened sample text.'));
}
