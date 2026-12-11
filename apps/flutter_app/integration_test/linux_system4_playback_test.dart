import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart' show waitFor;
import 'system4_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  const expectSystem4 = bool.fromEnvironment('AETHER_EXPECT_XSYSTEM4');

  testWidgets(
    'Linux System 4 answers startup prompts, renders, accepts Return, and restores its save',
    (tester) async {
      expect(
        system4FrameSmoke,
        isTrue,
        reason: 'Enable the System 4 frame fixture.',
      );
      await exerciseSystem4Playback(tester, waitForReturn: true);
    },
    skip: !Platform.isLinux || !expectSystem4,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'Linux imports a System 4 game and reports that the optional player is unavailable',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-system4-off-');
      addTearDown(() => game.delete(recursive: true));
      await writeSystem4Fixture(game);
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('xsystem4')),
      );
      final location = {'path': game.path};
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        location,
      );
      expect(details, containsPair('runtime', 'xsystem4'));
      expect(details, containsPair('canPlay', false));
      expect(details, containsPair('routeReason', 'provider_missing'));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', location),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'route',
            containsPair('reason', 'provider_missing'),
          ),
        ),
      );

      final savedShell = await ShellData.load();
      addTearDown(savedShell.save);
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
      await waitFor(tester, import.hitTestable());
      await tester.tap(import);
      await waitFor(
        tester,
        find.text(
          'Added to the library. The player for this game is unavailable in this build.',
        ),
      );
      expect((await ShellData.load()).games.single.runtime, 'xsystem4');
      expect(find.byType(Texture), findsNothing);
    },
    skip: !Platform.isLinux || expectSystem4,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
