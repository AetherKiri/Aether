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
  const scene = String.fromEnvironment('AETHER_EXHIBIT_SMOKE_RLD');
  const enabled = bool.fromEnvironment(
    'AETHER_EXPECT_EXHIBIT',
    defaultValue: true,
  );

  testWidgets('ExHIBIT imports and renders a loose RLD game', (tester) async {
    final game = await Directory.systemTemp.createTemp('aether-exhibit-');
    final savedShell = await ShellData.load();
    addTearDown(() async {
      try {
        await runtimeChannel.invokeMethod<void>('close');
        await savedShell.save();
      } finally {
        await game.delete(recursive: true);
      }
    });
    await Directory('${game.path}/rld').create();
    await File('${game.path}/rld/start.rld').writeAsBytes(base64Decode(scene));
    await File('${game.path}/ExHIBIT.ini').writeAsString(
      '[setting]\r\nW_VIEW=320\r\nH_VIEW=240\r\n[release]\r\nentry=start\r\n',
    );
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
    expect((await ShellData.load()).games.single.runtime, 'exhibit');
    final providers = await runtimeChannel.invokeListMethod<String>(
      'nativeSessions',
    );
    final route = await runtimeChannel.invokeMapMethod<String, Object?>(
      'inspect',
      {'path': game.path},
    );
    expect(providers?.contains('exhibit'), enabled);
    expect(route, containsPair('runtime', 'exhibit'));
    expect(route, containsPair('canPlay', enabled));
    if (!enabled) {
      expect(route, containsPair('routeReason', 'provider_missing'));
      expect(find.byType(Texture), findsNothing);
      return;
    }

    final texture = find.byType(Texture);
    Future<void> start() async {
      await tester.tap(play);
      await _waitFor(
        tester,
        texture,
        ready: () =>
            (tester.getSize(texture).aspectRatio - 320 / 240).abs() < 0.001,
      );
      expect(tester.getSize(texture).aspectRatio, closeTo(320 / 240, 0.001));
    }

    await start();
    await tester.tapAt(tester.getRect(texture).center);
    await tester.tap(find.byKey(const Key('exit-game')));
    final exit = find.byKey(const Key('confirm-exit')).hitTestable();
    await _waitFor(tester, exit);
    await tester.tap(exit);
    await _waitFor(tester, play);
    await start();
  }, skip: scene.isEmpty);
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  bool Function()? ready,
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 35)) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty && (ready == null || ready())) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(finder, findsOneWidget);
}
