import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// A loose Artemis project with no commercial resources.
const _config = '''
; Artemis playback fixture
[WINDOWS]
WIDTH=320
HEIGHT=180
BOOT=system/first.iet
SAVEPATH=progress/story
''';

const _script = r'''
[var name="file_exists" system="file_exists" file="slot.dat" save="1"]
[if estimate="$file_exists == 1"]
  [load file="slot.dat" type="0"]
[/if]
[lyc id="scene" color="ffcc4433" width="320" height="180"]
[flip]
[if estimate="$file_exists == 0"]
  [callnative result="g.bridge" module="aether.fixture" method="missing"]
  [purchase varname="g.billing" key="test" sku="test" purchase="0"]
  [if estimate="$g.billing == -1"]
    [dialog title="Artemis startup input" message="Enter a value and choose No" varname="g.answer" textfield="g.name" textfieldsize="5"]
    [if estimate="$g.answer == 0"]
      [if estimate="$g.name == 'ab+12'"]
        [dialog title="Artemis received the exact text" message="Continue to the first scene"]
      [/if]
    [/if]
  [/if]
[/if]
@
[lyc id="scene" color="ff33aa66" width="320" height="180"]
[flip]
[save file="slot.dat"]
@
[lysave id="scene" file="resumed"]
[stop]
''';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'Artemis handles startup requests, then saves and loads its slot',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-artemis-');
      final previous = await ShellData.load();
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
          await previous.save();
        } finally {
          await game.delete(recursive: true);
        }
      });
      await Directory('${game.path}/system').create();
      await File('${game.path}/system.ini').writeAsString(_config);
      await File('${game.path}/system/first.iet').writeAsString(_script);
      final asset = await File(
        '${game.path}/game-asset.bin',
      ).writeAsString('resource');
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
        () async => import.evaluate().isNotEmpty,
        'import',
      );
      await tester.tap(import);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(tester, () async => play.evaluate().isNotEmpty, 'play');
      expect((await ShellData.load()).games.single.runtime, 'artemis');

      final texture = find.byType(Texture);
      Future<void> start() async {
        await tester.tap(play);
        await _waitFor(
          tester,
          () async => texture.evaluate().isNotEmpty,
          'first frame',
        );
        expect(tester.getSize(texture).aspectRatio, closeTo(320 / 180, 0.001));
      }

      await start();
      final startup = find.text('Artemis startup input').hitTestable();
      await _waitFor(
        tester,
        () async => startup.evaluate().isNotEmpty,
        'startup dialog',
      );
      await tester.enterText(find.byType(TextField), 'ab+12');
      await tester.tap(find.widgetWithText(TextButton, 'No').hitTestable());
      final received = find
          .text('Artemis received the exact text')
          .hitTestable();
      await _waitFor(
        tester,
        () async => received.evaluate().isNotEmpty,
        'text receipt',
      );
      await tester.tap(find.widgetWithText(TextButton, 'OK').hitTestable());
      await _waitFor(
        tester,
        () async => texture.hitTestable().evaluate().isNotEmpty,
        'game input after the dialog closes',
      );
      await tester.tapAt(tester.getCenter(texture));
      final slot = File('${game.path}/progress/story/slot.dat');
      await _waitFor(tester, () => slot.exists(), 'save slot');
      final saved = await slot.readAsBytes();
      expect(saved, isNotEmpty);

      await tester.tap(find.byKey(const Key('exit-game')));
      final confirm = find.byKey(const Key('confirm-exit')).hitTestable();
      await _waitFor(
        tester,
        () async => confirm.evaluate().isNotEmpty,
        'exit confirmation',
      );
      await tester.tap(confirm);
      await _waitFor(tester, () async => play.evaluate().isNotEmpty, 'library');

      if (Platform.isMacOS || Platform.isIOS) {
        final arguments = {
          'path': game.path,
          'title': 'Artemis fixture',
          'runtime': 'artemis',
        };
        final exported = (await runtimeChannel.invokeMapMethod<String, Object?>(
          'createSaveArchive',
          arguments,
        ))!;
        final id = exported['archiveId'] as String;
        addTearDown(
          () => runtimeChannel.invokeMethod<void>('discardSaveExport', id),
        );
        await slot.parent.delete(recursive: true);
        final restored = await runtimeChannel.invokeMapMethod<String, Object?>(
          'restoreSaveArchive',
          {...arguments, 'archivePath': exported['archivePath']},
        );
        expect(restored?['count'], exported['count']);
        expect(await slot.readAsBytes(), orderedEquals(saved));
        expect(await asset.readAsString(), 'resource');
      }

      await start();
      await tester.tapAt(tester.getCenter(texture));
      final resumed = File('${game.path}/progress/story/resumed.png');
      await _waitFor(tester, () => resumed.exists(), 'restored layer');
      expect(await resumed.length(), greaterThan(32));
      expect(await slot.readAsBytes(), orderedEquals(saved));
    },
    skip: !const bool.fromEnvironment('AETHER_EXPECT_ARTEMIS'),
  );
}

Future<void> _waitFor(
  WidgetTester tester,
  Future<bool> Function() ready,
  String expected,
) async {
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(seconds: 20)) {
    await tester.pump(const Duration(milliseconds: 32));
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for $expected.');
}
