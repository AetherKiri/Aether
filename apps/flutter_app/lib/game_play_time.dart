import 'dart:async';

/// Stores only new, whole seconds. An unsuccessful checkpoint stays pending.
class GamePlayTime {
  GamePlayTime({required this.save, this.onFailure, Stopwatch? clock})
    : _clock = clock ?? Stopwatch();

  final Future<bool> Function(int seconds) save;
  final void Function(void Function() retry)? onFailure;
  final Stopwatch _clock;
  int _saved = 0;
  bool _requested = false;
  bool _writing = false;

  void resume() => _clock.start();

  void pause() {
    _clock.stop();
    checkpoint();
  }

  void checkpoint() {
    if (_clock.elapsed.inSeconds <= _saved) return;
    _requested = true;
    if (!_writing) unawaited(_flush());
  }

  Future<void> _flush() async {
    _writing = true;
    try {
      while (_requested) {
        _requested = false;
        final seconds = _clock.elapsed.inSeconds - _saved;
        if (seconds <= 0) continue;
        if (await save(seconds)) {
          _saved += seconds;
        } else if (!_requested) {
          onFailure?.call(checkpoint);
        }
      }
    } finally {
      _writing = false;
    }
  }
}
