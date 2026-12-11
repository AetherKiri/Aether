import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';

const videoChannel = MethodChannel('aether/video_library');
const _rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

class _SubtitleTrack {
  _SubtitleTrack(Map<Object?, Object?> value)
    : id = value['id'] as int,
      name = value['name'] as String,
      embedded = value['embedded'] == true;

  final int id;
  final String name;
  final bool embedded;
}

class _VideoSnapshot {
  _VideoSnapshot(Map<Object?, Object?> values)
    : textureId = values['textureId'] as int,
      width = values['width'] as int,
      height = values['height'] as int,
      position = values['position'] as int,
      duration = values['duration'] as int,
      seekable = values['seekable'] == true,
      paused = values['paused'] == true,
      rate = switch (values['rate']) {
        final num value when value.isFinite && value > 0 => value.toDouble(),
        _ => null,
      },
      ended = values['ended'] == true,
      subtitleTracks = (values['subtitleTracks'] as List<Object?>? ?? const [])
          .cast<Map<Object?, Object?>>()
          .map(_SubtitleTrack.new)
          .toList(growable: false),
      subtitleTrack = values['subtitleTrack'] as int? ?? 0,
      caption = values['caption'] as String? ?? '';

  final int textureId;
  final int width;
  final int height;
  final int position;
  final int duration;
  final bool seekable;
  final bool paused;
  final double? rate;
  final bool ended;
  final List<_SubtitleTrack> subtitleTracks;
  final int subtitleTrack;
  final String caption;
}

class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage({
    super.key,
    required this.title,
    required this.location,
  });

  final String title;
  final Map<String, String> location;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  late final AppLifecycleListener _lifecycle;
  final _notices = GlobalKey<ScaffoldMessengerState>();
  _VideoSnapshot? _video;
  Timer? _timer;
  String? _error;
  double? _dragPosition;
  Timer? _hideTimer;
  bool _controlsVisible = true;
  bool _menuOpen = false;
  bool _sliding = false;
  int? _pointer;
  Offset _startPoint = Offset.zero;
  int _startPosition = 0;
  ({int value, Future<void> reply})? _pendingSeek;
  ({bool value, Future<void> reply})? _pendingPause;
  ({double value, Future<void> reply})? _pendingRate;
  int _updates = 0;
  int _request = 0;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final foreground = state == AppLifecycleState.resumed;
        if (_foreground == foreground) return;
        _foreground = foreground;
        setState(() {
          _pointer = null;
          _sliding = false;
          _dragPosition = null;
        });
        _showControls();
        unawaited(_setForeground());
      },
    );
    unawaited(_open());
  }

  Future<void> _open() async {
    await _update('openVideo', widget.location);
    if (!mounted || _video == null || _error != null) return;
    if (!_foreground) await _setForeground();
    if (!mounted || _error != null) return;
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (_foreground && _updates == 0) {
        unawaited(_update('videoState', _video?.textureId));
      }
    });
  }

  Future<void> _update(String method, [Object? arguments]) async {
    final request = ++_request;
    _updates++;
    try {
      final values = await videoChannel.invokeMapMethod<Object?, Object?>(
        method,
        arguments,
      );
      if (values != null) {
        final video = _VideoSnapshot(values);
        if (mounted && request == _request) {
          final previous = _video;
          setState(() => _video = video);
          if (previous == null ||
              previous.paused != video.paused ||
              previous.ended != video.ended) {
            _showControls();
          }
        } else if (!mounted && method == 'openVideo') {
          await videoChannel.invokeMethod<void>('closeVideo', video.textureId);
        }
      }
    } on PlatformException catch (error) {
      if (mounted && request == _request) {
        if (method == 'setVideoRate') {
          _notices.currentState?.showSnackBar(
            SnackBar(
              content: Text(
                tr(context, 'Could not change playback speed.', '无法更改播放速度。'),
              ),
            ),
          );
          return;
        }
        _timer?.cancel();
        _hideTimer?.cancel();
        setState(() {
          _error =
              error.message ??
              tr(context, 'The video could not be opened.', '无法打开此视频。');
        });
      }
    } finally {
      _updates--;
    }
  }

  Future<void> _setForeground() async {
    final video = _video;
    if (video != null && _error == null) {
      await _update('videoForeground', {
        'textureId': video.textureId,
        'active': _foreground,
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _hideTimer?.cancel();
    _lifecycle.dispose();
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    if (_video case final video?) {
      unawaited(videoChannel.invokeMethod<void>('closeVideo', video.textureId));
    }
    super.dispose();
  }

  void _showControls([bool visible = true]) {
    _hideTimer?.cancel();
    if (_controlsVisible != visible) setState(() => _controlsVisible = visible);
    final video = _video;
    if (!visible ||
        !_foreground ||
        _menuOpen ||
        _pointer != null ||
        _sliding ||
        video == null ||
        video.paused ||
        video.ended ||
        MediaQuery.accessibleNavigationOf(context)) {
      return;
    }
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !MediaQuery.accessibleNavigationOf(context)) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  Future<void> _seek(int position) async {
    final video = _video;
    if (video == null ||
        !video.seekable ||
        !_foreground ||
        video.duration <= 0) {
      return;
    }
    final target = position.clamp(0, video.duration);
    final reply = _update('seekVideo', {
      'textureId': video.textureId,
      'position': target,
    });
    setState(() => _pendingSeek = (value: target, reply: reply));
    _showControls();
    await reply;
    if (mounted && _pendingSeek?.reply == reply) {
      setState(() => _pendingSeek = null);
    }
  }

  void _seekRelative(int milliseconds) {
    final video = _video;
    if (video == null) return;
    unawaited(_seek((_pendingSeek?.value ?? video.position) + milliseconds));
  }

  Future<void> _togglePlayback() async {
    final video = _video;
    if (video == null || !_foreground) return;
    _showControls();
    if (video.ended) {
      if (video.seekable) {
        await _seek(0);
      } else {
        await _update('openVideo', widget.location);
      }
    } else {
      final pause = !(_pendingPause?.value ?? video.paused);
      final reply = _update('pauseVideo', {
        'textureId': video.textureId,
        'paused': pause,
      });
      setState(() => _pendingPause = (value: pause, reply: reply));
      await reply;
      if (mounted && _pendingPause?.reply == reply) {
        setState(() => _pendingPause = null);
      }
    }
  }

  // A focused Material slider normally handles arrows before its ancestors.
  // Only intercept this page's playback keys while it is the active route.
  KeyEventResult _key(KeyEvent event) {
    if (!mounted ||
        !_foreground ||
        _menuOpen ||
        ModalRoute.of(context)?.isCurrent != true ||
        event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab) {
      _showControls();
      return KeyEventResult.ignored;
    }
    if (key != LogicalKeyboardKey.escape &&
        key != LogicalKeyboardKey.space &&
        key != LogicalKeyboardKey.arrowLeft &&
        key != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.escape) {
      unawaited(Navigator.maybePop(context));
    } else if (_video == null || _error != null) {
      return KeyEventResult.ignored;
    } else if (key == LogicalKeyboardKey.space) {
      unawaited(_togglePlayback());
    } else {
      _seekRelative(key == LogicalKeyboardKey.arrowRight ? 10000 : -10000);
    }
    return KeyEventResult.handled;
  }

  void _finishPointer(PointerEvent event, {bool cancelled = false}) {
    if (event.pointer != _pointer) return;
    final target = _dragPosition;
    final tap = (event.position - _startPoint).distance < 14;
    _pointer = null;
    setState(() => _dragPosition = null);
    if (!cancelled && target != null) {
      unawaited(_seek(target.round()));
    } else {
      _showControls(cancelled ? _controlsVisible : (!tap || !_controlsVisible));
    }
  }

  Widget _surface(_VideoSnapshot video) => LayoutBuilder(
    builder: (context, bounds) => Semantics(
      button: true,
      label: _controlsVisible
          ? tr(context, 'Hide video controls', '隐藏视频控件')
          : tr(context, 'Show video controls', '显示视频控件'),
      onTap: () => _showControls(!_controlsVisible),
      child: MouseRegion(
        cursor: _controlsVisible ? MouseCursor.defer : SystemMouseCursors.none,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (!_foreground ||
                _sliding ||
                _pointer != null ||
                event.buttons != kPrimaryButton) {
              return;
            }
            _pointer = event.pointer;
            _startPoint = event.position;
            _startPosition = _pendingSeek?.value ?? video.position;
            _hideTimer?.cancel();
          },
          onPointerMove: (event) {
            if (event.pointer != _pointer ||
                !video.seekable ||
                video.duration <= 0) {
              return;
            }
            final delta = event.position - _startPoint;
            if (_dragPosition == null &&
                (delta.dx.abs() < 14 || delta.dx.abs() < delta.dy.abs())) {
              return;
            }
            final span = (video.duration * 0.10).clamp(30000.0, 180000.0);
            final target = (_startPosition + delta.dx / bounds.maxWidth * span)
                .clamp(0.0, video.duration.toDouble());
            setState(() => _dragPosition = target);
            _showControls();
          },
          onPointerUp: _finishPointer,
          onPointerCancel: (event) => _finishPointer(event, cancelled: true),
          child: Stack(
            fit: StackFit.expand,
            alignment: Alignment.center,
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: video.width / video.height,
                  child: Texture(textureId: video.textureId),
                ),
              ),
              if (_dragPosition != null && _pointer != null)
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text(
                        '${_scrubDelta()}  ·  ${_timestamp(_dragPosition!.round())}',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  String _scrubDelta() {
    final seconds = ((_dragPosition! - _startPosition) / 1000).round();
    return seconds > 0 ? '+${seconds}s' : '${seconds}s';
  }

  String _timestamp(int milliseconds) {
    final value = Duration(milliseconds: milliseconds);
    final minutes = (value.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
    return value.inHours > 0
        ? '${value.inHours}:$minutes:$seconds'
        : '$minutes:$seconds';
  }

  void _setMenuOpen(bool open) {
    _menuOpen = open;
    _showControls();
  }

  Future<void> _setRate(double value) async {
    final video = _video;
    if (video == null || video.rate == null || !_foreground) return;
    _notices.currentState?.removeCurrentSnackBar();
    final reply = _update('setVideoRate', {
      'textureId': video.textureId,
      'rate': value,
    });
    setState(() => _pendingRate = (value: value, reply: reply));
    await reply;
    if (mounted && _pendingRate?.reply == reply) {
      setState(() => _pendingRate = null);
    }
  }

  String _rateLabel(double rate) =>
      '${rate == rate.roundToDouble() ? rate.toInt() : rate}×';

  Widget _rateMenu(double rate) {
    final selected = _pendingRate?.value ?? rate;
    return PopupMenuButton<double>(
      tooltip: tr(context, 'Playback speed', '播放速度'),
      initialValue: selected,
      onOpened: () => _setMenuOpen(true),
      onCanceled: () => _setMenuOpen(false),
      onSelected: (value) {
        _setMenuOpen(false);
        unawaited(_setRate(value));
      },
      itemBuilder: (context) => [
        for (final value in _rates)
          CheckedPopupMenuItem(
            value: value,
            checked: value == selected,
            child: Text(_rateLabel(value)),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: kMinInteractiveDimension),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Center(
            child: Text(
              _rateLabel(selected),
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  Widget _subtitleMenu(_VideoSnapshot video) {
    return PopupMenuButton<int>(
      tooltip: tr(context, 'Subtitles', '字幕'),
      icon: const Icon(Icons.subtitles_outlined),
      initialValue: video.subtitleTrack,
      onOpened: () => _setMenuOpen(true),
      onCanceled: () => _setMenuOpen(false),
      onSelected: (track) {
        _setMenuOpen(false);
        unawaited(
          _update('selectVideoSubtitle', {
            'textureId': video.textureId,
            'track': track,
          }),
        );
      },
      itemBuilder: (context) => [
        CheckedPopupMenuItem<int>(
          value: 0,
          checked: video.subtitleTrack == 0,
          child: Text(tr(context, 'Off', '关闭字幕')),
        ),
        for (final track in video.subtitleTracks)
          CheckedPopupMenuItem<int>(
            value: track.id,
            checked: video.subtitleTrack == track.id,
            child: Text(
              track.embedded
                  ? tr(
                      context,
                      '${track.name} (embedded)',
                      '内嵌 · ${track.name}',
                    )
                  : track.name,
            ),
          ),
      ],
    );
  }

  Widget _caption(String text) => IgnorePointer(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _controls(_VideoSnapshot video) {
    final duration = math.max(1, video.duration);
    final position =
        (_dragPosition ?? (_pendingSeek?.value ?? video.position).toDouble())
            .clamp(0.0, duration.toDouble());
    final label = video.ended
        ? tr(context, 'Replay', '重播')
        : (_pendingPause?.value ?? video.paused)
        ? tr(context, 'Play', '播放')
        : tr(context, 'Pause', '暂停');
    return Row(
      children: [
        IconButton(
          color: Colors.white,
          disabledColor: Colors.white38,
          tooltip: tr(context, 'Back 10 seconds', '后退 10 秒'),
          onPressed: video.seekable ? () => _seekRelative(-10000) : null,
          icon: const Icon(Icons.replay_10),
        ),
        IconButton(
          color: Colors.white,
          tooltip: label,
          onPressed: _togglePlayback,
          icon: Icon(
            video.ended
                ? Icons.replay
                : (_pendingPause?.value ?? video.paused)
                ? Icons.play_arrow
                : Icons.pause,
          ),
        ),
        IconButton(
          color: Colors.white,
          disabledColor: Colors.white38,
          tooltip: tr(context, 'Forward 10 seconds', '前进 10 秒'),
          onPressed: video.seekable ? () => _seekRelative(10000) : null,
          icon: const Icon(Icons.forward_10),
        ),
        Text(
          _timestamp(position.round()),
          style: const TextStyle(color: Colors.white),
        ),
        Expanded(
          child: Slider(
            activeColor: Colors.white,
            inactiveColor: Colors.white38,
            value: position,
            max: duration.toDouble(),
            onChangeStart: (value) {
              _pointer = null;
              _sliding = true;
              _showControls();
            },
            onChanged: video.seekable
                ? (value) {
                    if (_sliding) setState(() => _dragPosition = value);
                  }
                : null,
            onChangeEnd: (value) {
              if (!_sliding) return;
              _sliding = false;
              setState(() => _dragPosition = null);
              unawaited(_seek(value.round()));
            },
          ),
        ),
        if (video.duration > 0)
          Text(
            _timestamp(video.duration),
            style: const TextStyle(color: Colors.white),
          ),
        const SizedBox(width: 16),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    final showBars = _controlsVisible || _error != null;
    final playable = video != null && _error == null;
    return ScaffoldMessenger(
      key: _notices,
      child: MouseRegion(
        onHover: (event) {
          if (event.kind == PointerDeviceKind.mouse &&
              event.delta.distanceSquared > 0.25) {
            _showControls();
          }
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_error != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  )
                else if (video == null || video.width == 0 || video.height == 0)
                  const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  )
                else
                  _surface(video),
                if (showBars)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: kToolbarHeight,
                    child: AppBar(
                      primary: false,
                      backgroundColor: Colors.black87,
                      foregroundColor: Colors.white,
                      title: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      actions: [
                        if (playable && video.rate != null)
                          _rateMenu(video.rate!),
                        if (playable && video.subtitleTracks.isNotEmpty)
                          _subtitleMenu(video),
                      ],
                    ),
                  ),
                if (playable)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (video.caption.isNotEmpty) _caption(video.caption),
                        if (showBars)
                          ColoredBox(
                            color: Colors.black87,
                            child: _controls(video),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
