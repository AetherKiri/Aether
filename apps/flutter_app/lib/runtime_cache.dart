import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

enum RuntimeCacheOperation { measure, clear }

typedef RuntimeCacheStatus = ({
  int? bytes,
  RuntimeCacheOperation? running,
  RuntimeCacheOperation? failed,
  String? errorCode,
});

const emptyCacheStatus = (
  bytes: null,
  running: null,
  failed: null,
  errorCode: null,
);

Future<RuntimeCacheStatus> runRuntimeCache(
  RuntimeCacheOperation operation, {
  GameEntry? game,
}) async {
  int? bytes;
  String? errorCode;
  try {
    final method = switch ((game != null, operation)) {
      (false, RuntimeCacheOperation.measure) => 'cacheUsage',
      (false, RuntimeCacheOperation.clear) => 'clearRuntimeCache',
      (true, RuntimeCacheOperation.measure) => 'gameCacheUsage',
      (true, RuntimeCacheOperation.clear) => 'clearGameCache',
    };
    bytes = await runtimeChannel.invokeMethod<int>(method, game?.folder);
    if (bytes == null || bytes < 0) errorCode = 'cache_file_access';
  } on PlatformException catch (error) {
    errorCode = error.code;
  } on MissingPluginException {
    errorCode = 'unavailable';
  }
  return (
    bytes: errorCode == null ? bytes : null,
    running: null,
    failed: errorCode == null ? null : operation,
    errorCode: errorCode,
  );
}

String? runtimeCacheText(BuildContext context, RuntimeCacheStatus status) {
  final (:bytes, :running, :failed, :errorCode) = status;
  return switch ((running, failed, errorCode)) {
    (RuntimeCacheOperation.clear, _, _) => tr(
      context,
      'Clearing cache…',
      '正在清理缓存…',
    ),
    (RuntimeCacheOperation.measure, _, _) => tr(
      context,
      'Calculating usage…',
      '正在统计用量…',
    ),
    (_, _, 'cache_busy') => tr(
      context,
      'Close the game and retry.',
      '请退出游戏后重试。',
    ),
    (_, _, 'unavailable') => tr(
      context,
      'Cache management is unavailable.',
      '当前宿主未提供缓存管理。',
    ),
    (_, RuntimeCacheOperation.clear, _) => tr(
      context,
      'Could not clear the cache.',
      '无法清理缓存。',
    ),
    (_, RuntimeCacheOperation.measure, _) => tr(
      context,
      'Could not measure cache usage.',
      '无法统计缓存用量。',
    ),
    _ => bytes == null ? null : _formatCacheSize(bytes),
  };
}

String _formatCacheSize(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(unit == 0 || size >= 10 ? 0 : 1)} ${units[unit]}';
}

class GameCacheActions extends StatefulWidget {
  const GameCacheActions({super.key, required this.game});
  final GameEntry game;

  @override
  State<GameCacheActions> createState() => _GameCacheActionsState();
}

class _GameCacheActionsState extends State<GameCacheActions> {
  RuntimeCacheStatus _status = emptyCacheStatus;

  @override
  void initState() {
    super.initState();
    unawaited(_run(RuntimeCacheOperation.measure));
  }

  Future<void> _run(RuntimeCacheOperation operation) async {
    if (_status.running != null) return;
    setState(
      () => _status = (
        bytes: _status.bytes,
        running: operation,
        failed: null,
        errorCode: null,
      ),
    );
    final status = await runRuntimeCache(operation, game: widget.game);
    if (mounted) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    final status = runtimeCacheText(context, _status);
    return Column(
      spacing: 8,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr(
            context,
            'Can be regenerated. Saves are kept.',
            '缓存可重新生成，清理后仍会保留存档。',
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (status != null) Semantics(liveRegion: true, child: Text(status)),
        if (_status.running != null)
          const LinearProgressIndicator()
        else if (_status.failed case final operation?
            when _status.errorCode != 'unavailable')
          AstryxButton(
            background: palette.subtle,
            onPressed: () => _run(operation),
            child: Text(tr(context, 'Retry', '重试')),
          )
        else if ((_status.bytes ?? 0) > 0)
          AstryxButton(
            key: const Key('clear-game-cache'),
            background: palette.subtle,
            onPressed: () => _run(RuntimeCacheOperation.clear),
            child: Text(tr(context, 'Clear cache', '清理缓存')),
          ),
      ],
    );
  }
}
