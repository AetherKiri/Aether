import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() condition,
  String description,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 24));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 40));
  }
  expect(condition(), isTrue, reason: description);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets('Ren’Py import honors the staged SDK capability', (tester) async {
    const playable = bool.fromEnvironment('AETHER_EXPECT_RENPY');
    final root = await Directory.systemTemp.createTemp('aether-renpy-');
    addTearDown(() => root.delete(recursive: true));
    final game = await Directory('${root.path}/RenPy fixture').create();
    final script = File('${game.path}/game/script.rpy');
    await script.parent.create();
    await script.writeAsString(r'''
define config.screen_width = 960
define config.screen_height = 540
define config.save_directory = "aether_flutter_fixture"
default aether_fixture_slot = 0

label main_menu:
    call screen fixture_menu
    return

label start:
    scene expression Solid("#19274e")
    $ aether_fixture_slot = 717
    call screen fixture_continue
    show screen fixture_save
    "第一句：Ren'Py 原生引擎已经启动。"
    jump start

label after_load:
    python:
        import os
        from pathlib import Path
        saves = Path(os.environ["RENPY_PATH_TO_SAVES"]).parent
        (saves / "fixture-restored").write_text(str(aether_fixture_slot), encoding="utf-8")
    return

screen fixture_save():
    timer 0.25 action FileSave("1", confirm=False)

screen fixture_continue():
    timer 0.15 action Return()

screen fixture_menu():
    if renpy.can_load("1-1"):
        timer 0.25 action FileLoad("1", confirm=False)
    else:
        timer 0.25 action Start()
''');
    final before = await ShellData.load();
    addTearDown(before.save);
    await const ShellData(
      appearance: (dark: false, backgroundEffects: false, language: 'en'),
    ).save();
    final metadata = await runtimeChannel.invokeMapMethod<String, Object?>(
      'inspect',
      {'path': game.path},
    );
    expect(metadata, containsPair('runtime', 'renpy'));
    expect(metadata, containsPair('canPlay', playable));
    if (!playable) {
      expect(metadata, containsPair('routeReason', 'player_unavailable'));
    }

    await tester.pumpWidget(
      AetherPlayerApp(chooseFolder: () async => game.path),
    );
    final import = find.byWidgetPredicate(
      (widget) =>
          widget is AstryxButton &&
          widget.key == const Key('import-game') &&
          widget.onPressed != null,
    );
    await _waitFor(
      tester,
      () => import.hitTestable().evaluate().isNotEmpty,
      'Import is enabled',
    );
    await tester.tap(import);
    final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
    await _waitFor(
      tester,
      () => play.evaluate().isNotEmpty,
      'Ren’Py is in the library',
    );
    await tester.tap(play);
    final exit = find.byKey(const Key('exit-renpy-game'));
    if (!playable) {
      final unavailable = find.text(
        'This Ren’Py project is unavailable in this build.',
      );
      await _waitFor(
        tester,
        () => unavailable.evaluate().isNotEmpty,
        'Missing SDK is reported',
      );
      expect(exit, findsNothing);
      expect(Directory('${game.path}/savedata').existsSync(), isFalse);
      return;
    }

    addTearDown(
      () => runtimeChannel.invokeMethod<int>('clearGameCache', {
        'path': game.path,
      }),
    );
    final pause = find.byTooltip('Pause').hitTestable();
    final loading = find.byKey(const Key('renpy-loading'));
    // The desktop test runner can attach before its window becomes active.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _waitFor(
      tester,
      () => pause.evaluate().isNotEmpty && loading.evaluate().isEmpty,
      'Ren’Py rendered in its native view',
    );
    final storage = Directory('${game.path}/savedata');
    await _waitFor(
      tester,
      () =>
          storage.existsSync() &&
          storage.listSync().any(
            (entry) =>
                entry.uri.pathSegments.last.startsWith('1-1-') &&
                entry.path.endsWith('.save'),
          ),
      'Ren’Py wrote the slot under the imported game',
    );
    await tester.tap(pause);
    final resume = find.byTooltip('Resume').hitTestable();
    await _waitFor(
      tester,
      () => resume.evaluate().isNotEmpty,
      'Pause is reversible',
    );
    await tester.tap(resume);
    await _exit(tester, exit, play);
    await tester.tap(play);
    await _waitFor(
      tester,
      () => pause.evaluate().isNotEmpty && loading.evaluate().isEmpty,
      'The reopened native view is ready',
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final restored = File('${storage.path}/fixture-restored');
    await _waitFor(
      tester,
      restored.existsSync,
      'Reopened game loaded the same slot',
    );
    expect(restored.readAsStringSync(), '717');
    await _exit(tester, exit, play);
  });
}

Future<void> _exit(WidgetTester tester, Finder exit, Finder play) async {
  await tester.tap(exit);
  final confirm = find.byKey(const Key('confirm-renpy-exit')).hitTestable();
  await _waitFor(
    tester,
    () => confirm.evaluate().isNotEmpty,
    'Exit confirmation is visible',
  );
  await tester.tap(confirm);
  await _waitFor(
    tester,
    () => play.evaluate().isNotEmpty,
    'Closing Ren’Py returns to the library',
  );
}
