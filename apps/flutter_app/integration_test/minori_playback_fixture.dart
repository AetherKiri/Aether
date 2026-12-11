import 'dart:convert';
import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/runtime_overlay.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> exerciseMinoriPlayback(WidgetTester tester) async {
  const sys = String.fromEnvironment('AETHER_MINORI_SYS_PAZ');
  const scripts = String.fromEnvironment('AETHER_MINORI_SCR_PAZ');
  expect(sys, isNotEmpty, reason: 'Pass the generated Minori fixture');
  expect(scripts, isNotEmpty, reason: 'Pass the generated Minori fixture');
  final game = await Directory.systemTemp.createTemp('aether-minori-');
  addTearDown(() async {
    try {
      await runtimeChannel.invokeMethod<void>('close');
    } finally {
      await game.delete(recursive: true);
    }
  });
  await File('${game.path}/sppl1.exe').create();
  await File('${game.path}/sys.paz').writeAsBytes(base64Decode(sys));
  await File('${game.path}/scr.paz').writeAsBytes(base64Decode(scripts));

  final savedShell = await ShellData.load();
  addTearDown(savedShell.save);
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));

  final importGame = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  await _waitFor(tester, importGame.hitTestable());
  await tester.tap(importGame);
  final play = find.byKey(ValueKey('play-${game.path}'));
  await _waitFor(tester, play.hitTestable());
  final imported = (await ShellData.load()).games.single;
  expect(imported.runtime, 'minori');
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains('minori'),
  );
  if (Platform.isMacOS || Platform.isIOS || Platform.isAndroid) {
    try {
      final session = await runtimeChannel.invokeMapMethod<String, Object?>(
        'open',
        {...imported.launchArguments, 'runtime': imported.runtime},
      );
      final font = session?['overlayFontPath'];
      expect(font, isA<String>());
      final handle = await File(font as String).open();
      try {
        expect(ascii.decode(await handle.read(4)), 'OTTO');
      } finally {
        await handle.close();
      }
    } finally {
      await runtimeChannel.invokeMethod<void>('close');
    }
  }
  final texture = find.byType(Texture);
  final exit = find.byKey(const Key('exit-game'));
  final confirmExit = find.byKey(const Key('confirm-exit')).hitTestable();
  Future<void> open() async {
    await tester.tap(play);
    await _waitFor(tester, texture);
    expect(tester.getSize(texture).aspectRatio, closeTo(1280 / 720, 0.001));
  }

  Future<void> close() async {
    await tester.tap(exit);
    await _waitFor(tester, confirmExit);
    await tester.tap(confirmExit);
    await _waitFor(tester, play.hitTestable());
    expect(texture, findsNothing);
  }

  Future<void> clickGame(double x, double y) {
    final frame = tester.getRect(texture);
    return tester.tapAt(
      Offset(
        frame.left + x * frame.width / 1280,
        frame.top + y * frame.height / 720,
      ),
    );
  }

  final overlay = find.byType(RuntimeOverlayView);
  Finder overlayText(String value) => find.descendant(
    of: overlay,
    matching: find.byWidgetPredicate(
      (widget) => widget is Text && widget.semanticsLabel == value,
      description: 'Minori overlay showing $value',
    ),
  );

  await open();
  await clickGame(1100, 48);
  if (const bool.fromEnvironment('AETHER_EXPECT_MINORI_MOVIE')) {
    final movieFrame = find.byWidgetPredicate(
      (widget) =>
          widget is Texture &&
          (tester.getSize(texture).aspectRatio - 160 / 120).abs() < 0.01,
      description: 'the 160×120 Minori movie',
    );
    await _waitFor(tester, movieFrame);
    final skipClock = Stopwatch()..start();
    await clickGame(640, 360);
    await _waitFor(tester, movieFrame, present: false);
    expect(skipClock.elapsed, lessThan(const Duration(seconds: 7)));
  }
  await _waitFor(tester, overlayText('【語り手】'));
  await _waitFor(tester, overlayText('テストです'));
  await _waitFor(
    tester,
    find.descendant(of: overlay, matching: find.byType(CustomPaint)),
  );
  await clickGame(640, 350);
  final mountain = find.widgetWithText(FilledButton, '山').hitTestable();
  await _waitFor(tester, mountain);
  expect(find.widgetWithText(FilledButton, '港'), findsOneWidget);
  await tester.tap(mountain);
  final line = overlayText('山に着いた');
  await _waitFor(tester, line);

  await clickGame(1230, 665);
  await tester.pump(const Duration(milliseconds: 100));
  await clickGame(1136, 652);
  await tester.pump(const Duration(milliseconds: 100));
  final prompt = find.text('Enter a name for slot 1');
  final save = find.widgetWithText(TextButton, 'OK').hitTestable();
  final cancel = find.widgetWithText(TextButton, 'Cancel').hitTestable();
  final slot = File('${game.path}/savedata/minori/save/slot-01.sav');

  await clickGame(130, 110);
  await _waitFor(tester, cancel);
  await tester.tap(cancel);
  await _waitFor(tester, prompt, present: false);
  expect(await slot.exists(), isFalse);

  await clickGame(130, 110);
  await _waitFor(tester, prompt);
  await _waitFor(tester, save);
  await tester.enterText(find.byType(TextField), '回憶');
  await tester.tap(save);
  final waitForSave = Stopwatch()..start();
  while (!await slot.exists() &&
      waitForSave.elapsed < const Duration(seconds: 10)) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(await slot.exists(), isTrue, reason: 'The provider wrote slot 1');
  expect(await slot.length(), greaterThan(0));

  await close();
  await open();
  await clickGame(1100, 96);
  final slotLabel = overlayText('Slot 1\n回憶');
  await _waitFor(tester, slotLabel);
  await clickGame(130, 110);
  await _waitFor(tester, line);
  expect(slotLabel, findsNothing);

  await _waitFor(
    tester,
    find.descendant(of: overlay, matching: find.byType(CustomPaint)),
  );
  await clickGame(640, 350);
  await _waitFor(tester, overlayText('帰り道'));
  await close();
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  bool present = true,
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 35)) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty == present) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  final messages = tester
      .widgetList<Text>(find.byType(Text))
      .map((v) => v.data);
  expect(
    finder,
    present ? findsOneWidget : findsNothing,
    reason: 'Visible text: ${messages.join(" / ")}',
  );
}
