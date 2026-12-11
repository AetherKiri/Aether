import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'systemnnn_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  const enabled = bool.fromEnvironment('AETHER_EXPECT_SYSTEMNNN');

  testWidgets(
    'Linux SystemNNN plays and pauses its startup movie and reloads a PC save',
    exerciseSystemNnnPlayback,
    skip: !Platform.isLinux || !enabled,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'Linux recognizes SystemNNN with its optional provider disabled',
    (tester) async {
      final game = await Directory.systemTemp.createTemp(
        'aether-systemnnn-off-',
      );
      addTearDown(() => game.delete(recursive: true));
      await writeSystemNnnFixture(game);
      final gameLocation = {'path': game.path};
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('systemnnn')),
      );
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        gameLocation,
      );
      expect(details, containsPair('runtime', 'systemnnn'));
      expect(details, containsPair('canPlay', false));
      expect(details, containsPair('routeReason', 'provider_missing'));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', gameLocation),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'route',
            containsPair('reason', 'provider_missing'),
          ),
        ),
      );
    },
    skip: !Platform.isLinux || enabled,
  );
}
