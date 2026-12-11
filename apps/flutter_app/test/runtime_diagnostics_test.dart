import 'dart:convert';

import 'package:aether_player/runtime_diagnostics.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('exports a bounded timeline with structured fields', () async {
    final log = RuntimeDiagnostics();
    addTearDown(log.dispose);
    for (var index = 0; index < RuntimeDiagnostics.capacity + 1; index++) {
      log.record(
        'playback',
        'first_frame',
        data: {'width': 640, 'height': 480},
      );
    }
    log.record(
      'playback',
      'launch_failed',
      failed: true,
      data: {
        ...RuntimeDiagnostics.route({
          'runtime': 'onscripter',
          'host': 'none',
          'reason': 'native_session_unavailable',
          'entry': '/test/private-game',
        }),
        'code': 'runtime_player',
        'message': '/test/private-game could not be opened',
      },
    );
    expect(log.events.length, RuntimeDiagnostics.capacity);
    expect(log.events.first.sequence, 3);
    expect(log.discarded, 2);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late String payload;
    messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
      expect(call.method, 'exportDiagnostics');
      payload = call.arguments as String;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(runtimeChannel, null));
    expect(
      await log.export(appVersion: '0.1.0', runtimes: ['onscripter']),
      isTrue,
    );
    expect(payload, isNot(contains('private-game')));
    final report = jsonDecode(payload) as Map<String, dynamic>;
    expect(report['discardedEvents'], 2);
    final last = (report['events'] as List).last as Map;
    expect(last['level'], 'warning');
    expect(last['time'], endsWith('Z'));
    expect(last['data'], {
      'runtime': 'onscripter',
      'host': 'none',
      'reason': 'native_session_unavailable',
      'code': 'runtime_player',
    });
  });
}
