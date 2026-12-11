import 'dart:convert';
import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  const start = String.fromEnvironment('AETHER_CMVS_SMOKE_START');
  const archive = String.fromEnvironment('AETHER_CMVS_SMOKE_ARCHIVE');

  testWidgets(
    'CMVS preserves the provider profile check from the library',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-cmvs-');
      final previous = await ShellData.load();
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
          await previous.save();
        } finally {
          await game.delete(recursive: true);
        }
      });
      final pack = await Directory(
        '${game.path}/data/pack',
      ).create(recursive: true);
      await File('${pack.path}/start.ps3').writeAsBytes(base64Decode(start));
      await File('${pack.path}/script.cpz').writeAsBytes(base64Decode(archive));
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers, contains('cmvs'));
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
      await _waitFor(tester, import);
      await tester.tap(import);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(tester, play);
      expect((await ShellData.load()).games.single.runtime, 'cmvs');
      await tester.tap(play);
      await _waitFor(
        tester,
        find.textContaining('explicit profile selection required'),
      );
      expect(await Directory('${game.path}/savedata').exists(), isFalse);
    },
    skip: start.isEmpty || archive.isEmpty,
  );
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 20)) {
    await tester.pump(const Duration(milliseconds: 32));
    if (finder.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(finder, findsOneWidget);
}
