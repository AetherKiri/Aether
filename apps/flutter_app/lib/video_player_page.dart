import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';

const videoChannel = MethodChannel('aether/video_library');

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
  _VideoSnapshot? _video;
  Timer? _timer;
  String? _error;
  double? _dragPosition;
  bool _updating = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final foreground = state == AppLifecycleState.resumed;
        if (_foreground == foreground) return;
        _foreground = foreground;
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
      if (_foreground && !_updating) {
        unawaited(_update('videoState', _video?.textureId));
      }
    });
  }

  Future<void> _update(String method, [Object? arguments]) async {
    _updating = true;
    try {
      final values = await videoChannel.invokeMapMethod<Object?, Object?>(
        method,
        arguments,
      );
      if (values != null) {
        final video = _VideoSnapshot(values);
        if (mounted) {
          setState(() => _video = video);
        } else if (method == 'openVideo') {
          await videoChannel.invokeMethod<void>('closeVideo', video.textureId);
        }
      }
    } on PlatformException catch (error) {
      _timer?.cancel();
      if (mounted) {
        setState(() {
          _error =
              error.message ??
              tr(context, 'The video could not be opened.', '无法打开此视频。');
        });
      }
    } finally {
      _updating = false;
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
    _lifecycle.dispose();
    if (_video case final video?) {
      unawaited(videoChannel.invokeMethod<void>('closeVideo', video.textureId));
    }
    super.dispose();
  }

  String _timestamp(int milliseconds) {
    final value = Duration(milliseconds: milliseconds);
    final minutes = (value.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
    return value.inHours > 0
        ? '${value.inHours}:$minutes:$seconds'
        : '$minutes:$seconds';
  }

  Widget _subtitleMenu(_VideoSnapshot video) {
    return PopupMenuButton<int>(
      tooltip: tr(context, 'Subtitles', '字幕'),
      icon: const Icon(Icons.subtitles_outlined),
      initialValue: video.subtitleTrack,
      onSelected: (track) => unawaited(
        _update('selectVideoSubtitle', {
          'textureId': video.textureId,
          'track': track,
        }),
      ),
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

  Widget _frame(_VideoSnapshot video) => AspectRatio(
    aspectRatio: video.width / video.height,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Texture(textureId: video.textureId),
        if (video.caption.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    video.caption,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.clip,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _controls(_VideoSnapshot video) {
    final duration = math.max(1, video.duration);
    final position = (_dragPosition ?? video.position.toDouble()).clamp(
      0.0,
      duration.toDouble(),
    );
    final label = video.ended
        ? tr(context, 'Replay', '重播')
        : video.paused
        ? tr(context, 'Play', '播放')
        : tr(context, 'Pause', '暂停');
    return Row(
      children: [
        IconButton(
          color: Colors.white,
          tooltip: label,
          onPressed: () {
            if (video.ended) {
              if (video.seekable) {
                unawaited(
                  _update('seekVideo', {
                    'textureId': video.textureId,
                    'position': 0,
                  }),
                );
              } else {
                unawaited(_update('openVideo', widget.location));
              }
            } else {
              unawaited(
                _update('pauseVideo', {
                  'textureId': video.textureId,
                  'paused': !video.paused,
                }),
              );
            }
          },
          icon: Icon(
            video.ended
                ? Icons.replay
                : video.paused
                ? Icons.play_arrow
                : Icons.pause,
          ),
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
            onChanged: video.seekable
                ? (value) => setState(() => _dragPosition = value)
                : null,
            onChangeEnd: (value) async {
              await _update('seekVideo', {
                'textureId': video.textureId,
                'position': value.round(),
              });
              if (mounted) setState(() => _dragPosition = null);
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
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (video != null &&
              _error == null &&
              video.subtitleTracks.isNotEmpty)
            _subtitleMenu(video),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white),
                        ),
                      )
                    : video == null || video.width == 0 || video.height == 0
                    ? const CircularProgressIndicator(color: Colors.white)
                    : _frame(video),
              ),
            ),
            if (video != null && _error == null) _controls(video),
          ],
        ),
      ),
    );
  }
}
