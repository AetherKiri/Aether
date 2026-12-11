import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final timeout = DateTime.now().add(const Duration(seconds: 15));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(timeout)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(finder, findsOneWidget);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  const enabled = bool.fromEnvironment('AETHER_EXPECT_MAJIRO');
  testWidgets('Majiro follows the optional provider setting', (tester) async {
    final providers = await runtimeChannel.invokeListMethod<String>(
      'nativeSessions',
    );
    expect(providers?.contains('majiro'), enabled);
  });

  testWidgets('Majiro imports, accepts input and loads its save on reopen', (
    tester,
  ) async {
    const archive = String.fromEnvironment('AETHER_MAJIRO_SCENARIO');
    expect(archive, isNotEmpty, reason: 'Pass the generated scenario archive.');
    final game = await Directory.systemTemp.createTemp('aether-majiro-');
    addTearDown(() => game.delete(recursive: true));
    await File('${game.path}/scenario.arc').writeAsBytes(base64Decode(archive));
    final before = await ShellData.load();
    addTearDown(before.save);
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
    await _waitFor(tester, import.hitTestable());
    await tester.tap(import);
    final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
    await _waitFor(tester, play);
    final entry = (await ShellData.load()).games.single;
    expect(entry.runtime, 'majiro');

    await tester.tap(play);
    final frame = find.byElementPredicate((element) {
      final box = element.renderObject;
      return element.widget is Texture &&
          box is RenderBox &&
          box.hasSize &&
          (box.size.aspectRatio - 64 / 48).abs() < 0.001;
    });
    await _waitFor(tester, frame);
    final pause = find.byKey(const Key('pause-game'));
    final paused = find.descendant(
      of: pause,
      matching: find.byIcon(Icons.play_arrow),
    );
    await tester.tap(pause);
    await _waitFor(tester, paused);
    await tester.tap(frame, kind: PointerDeviceKind.mouse);
    await tester.tap(pause);
    await _waitFor(
      tester,
      find.descendant(of: pause, matching: find.byIcon(Icons.pause)),
    );
    await tester.tap(frame, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 300));

    Future<void> exitGame() async {
      final exit = find.byKey(const Key('exit-game')).hitTestable();
      await _waitFor(tester, exit);
      await tester.tap(exit);
      final confirm = find.byKey(const Key('confirm-exit')).hitTestable();
      await _waitFor(tester, confirm);
      await tester.tap(confirm);
      await _waitFor(tester, play);
    }

    await exitGame();
    if (!Platform.isAndroid) {
      final backup = await runtimeChannel.invokeMapMethod<String, Object?>(
        'createSaveArchive',
        {...entry.folder, 'runtime': entry.runtime, 'title': entry.title},
      );
      expect(backup?['count'], greaterThan(0));
      addTearDown(
        () => runtimeChannel.invokeMethod<void>(
          'discardSaveExport',
          backup?['archiveId'],
        ),
      );
    }
    expect(Directory('${game.path}/savedata').existsSync(), isFalse);

    await tester.tap(play);
    await _waitFor(tester, frame);
    await _waitFor(tester, find.textContaining('Fixture save restored.'));
    await tester.tap(find.text('OK').hitTestable());
    await exitGame();
  }, skip: !enabled);
}
