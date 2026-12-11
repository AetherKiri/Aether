import 'dart:async';
import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'system4_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'System 4 waits for the shell before delivering its first dialog',
    (tester) async {
      final root = Platform.isAndroid
          ? await Directory(
              '${Directory.systemTemp.parent.path}/files/games',
            ).create(recursive: true)
          : Directory.systemTemp;
      final game = await root.createTemp('aether-system4-ready-');
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
        } finally {
          runtimeChannel.setMethodCallHandler(null);
          await game.delete(recursive: true);
        }
      });
      await writeSystem4Fixture(game);
      final question = Completer<(int, String)>();
      final saved = Completer<String>();
      final ended = Completer<Object?>();
      var acknowledged = false;
      var prematureDialogs = 0;
      runtimeChannel.setMethodCallHandler((call) async {
        if (call.method == 'ended' && !ended.isCompleted) {
          ended.complete(call.arguments);
        }
        if (call.method != 'runtimeDialog') return null;
        if (!acknowledged) {
          prematureDialogs++;
          return false;
        }
        final request = call.arguments as Map<Object?, Object?>;
        final fields = Uri.splitQueryString(request['argument'] as String);
        final message = fields['message'] ?? '';
        if (!question.isCompleted) {
          question.complete((request['session'] as int, message));
        } else if (!saved.isCompleted) {
          saved.complete(message);
        }
        return true;
      });

      final opened = await runtimeChannel.invokeMapMethod<String, Object?>(
        'open',
        {'path': game.path, 'runtime': 'xsystem4'},
      );
      expect(opened, containsPair('requiresPlatformReady', true));
      expect(opened?['route'], containsPair('runtime', 'xsystem4'));
      final session = opened!['session'] as int;
      await runtimeChannel.invokeMethod<void>(
        'runtimePlatformReady',
        session + 1,
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(prematureDialogs, 0);

      acknowledged = true;
      await runtimeChannel.invokeMethod<void>('runtimePlatformReady', session);
      expect(await question.future.timeout(const Duration(seconds: 10)), (
        session,
        'Write a checkpoint? &+%',
      ));
      expect(
        await saved.future.timeout(const Duration(seconds: 10)),
        'Checkpoint saved',
      );
      expect(await ended.future.timeout(const Duration(seconds: 10)), isNull);
      expect(prematureDialogs, 0);
      final bank = await Directory(
        '${game.path}/savedata/xsystem4',
      ).list().where((entry) => entry is Directory).single;
      expect(
        await File('${bank.path}/checkpoint.asd').length(),
        greaterThan(0),
      );
    },
    skip: !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM4'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
