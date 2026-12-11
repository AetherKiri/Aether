import 'dart:async';

import 'package:aether_player/game_play_time.dart';
import 'package:flutter_test/flutter_test.dart';

class _Clock extends Fake implements Stopwatch {
  @override
  Duration elapsed = Duration.zero;
  @override
  bool isRunning = false;

  @override
  void start() => isRunning = true;
  @override
  void stop() => isRunning = false;

  void advance(int milliseconds) {
    if (isRunning) elapsed += Duration(milliseconds: milliseconds);
  }
}

void main() {
  test(
    'pause excludes time away and a pending checkpoint saves each second once',
    () async {
      final clock = _Clock();
      final writes = <int>[];
      final first = Completer<bool>();
      final time = GamePlayTime(
        clock: clock,
        save: (seconds) async {
          writes.add(seconds);
          return writes.length == 1 ? first.future : true;
        },
      );
      clock.advance(4000);
      time.checkpoint();
      expect(writes, isEmpty);
      time.resume();
      clock.advance(2400);
      time.checkpoint();
      expect(writes, [2]);
      time.pause();
      clock.advance(10000);
      time.resume();
      clock.advance(1700);
      time.pause();
      first.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(writes, [2, 2]);
      time.checkpoint();
      expect(writes, [2, 2]);
    },
  );

  test(
    'a failed final checkpoint can be retried after the session ends',
    () async {
      final clock = _Clock();
      final writes = <int>[];
      late void Function() retry;
      final time = GamePlayTime(
        clock: clock,
        save: (seconds) async {
          writes.add(seconds);
          return writes.length > 1;
        },
        onFailure: (action) => retry = action,
      );
      time.resume();
      clock.advance(12300);
      time.pause();
      await Future<void>.delayed(Duration.zero);
      retry();
      await Future<void>.delayed(Duration.zero);
      retry();
      expect(writes, [12, 12]);
    },
  );
}
