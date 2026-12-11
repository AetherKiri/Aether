import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'game_controls.dart';
import 'game_play_time.dart';
import 'runtime_diagnostics.dart';
import 'shell_model.dart';

const dedicatedPlayers = {
  'tyranoscript': (viewType: 'aether/tyrano_player', key: 'tyrano'),
  'renpy': (viewType: 'aether/renpy_player', key: 'renpy'),
};

enum _RenpyControlAction { togglePad, typeText }

class DedicatedPlayerPage extends StatefulWidget {
  const DedicatedPlayerPage({
    super.key,
    required this.game,
    required this.onStarted,
    required this.onFinished,
    required this.savePlayTime,
    required this.onPlayTimeSaveFailure,
    this.preferences = defaultPlaybackPreferences,
    this.controlLayout = GameControlLayout.standard,
    this.diagnostics,
  });

  final GameEntry game;
  final VoidCallback onStarted;
  final ValueChanged<String?> onFinished;
  final Future<bool> Function(int seconds) savePlayTime;
  final void Function(VoidCallback retry) onPlayTimeSaveFailure;
  final PlaybackPreferences preferences;
  final GameControlLayout controlLayout;
  final RuntimeDiagnostics? diagnostics;

  @override
  State<DedicatedPlayerPage> createState() => _DedicatedPlayerPageState();
}

class _DedicatedPlayerPageState extends State<DedicatedPlayerPage> {
  String get _runtime => widget.game.runtime;
  String get _engine => widget.game.engineLabel;
  String get _viewType => dedicatedPlayers[_runtime]!.viewType;
  String get _key => dedicatedPlayers[_runtime]!.key;
  bool get _hasPointerControls => _runtime == 'tyranoscript';
  bool get _appleRenpy =>
      !kIsWeb &&
      _runtime == 'renpy' &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);
  bool get _hasControls =>
      (_hasPointerControls || _appleRenpy) && widget.preferences.touchControls;
  bool get _canUseControls =>
      _hasControls &&
      _foreground &&
      _ready &&
      !_paused &&
      !_confirmingExit &&
      !_typingText &&
      !_closing;
  bool get _androidRenpy =>
      defaultTargetPlatform == TargetPlatform.android && _runtime == 'renpy';
  bool get _linuxRenpy =>
      defaultTargetPlatform == TargetPlatform.linux && _runtime == 'renpy';

  Map<String, String> get _projectFolder {
    final game = widget.game;
    if (game.directFile == null) return game.folder;
    final separator = game.path.lastIndexOf('/');
    return {
      'path': separator > 0 ? game.path.substring(0, separator) : '/',
      'bookmark': ?game.bookmark,
    };
  }

  static final _renpyKeyNames = {
    for (final key in GamePadKey.values) key.code: key.name,
    GameControlPad.f5: 'f5',
    GameControlPad.f9: 'f9',
  };

  late final _playTime = GamePlayTime(
    save: widget.savePlayTime,
    onFailure: widget.onPlayTimeSaveFailure,
  );
  late final AppLifecycleListener _lifecycle;
  late final _keys = HeldGameKeys(_sendKey);
  final _inputMenu = MenuController();
  final _launchTime = Stopwatch();
  final _linuxViewport = GlobalKey();
  DialogRoute<_RenpyControlAction>? _renpyControls;
  Rect? _linuxBounds;
  bool _linuxOpened = false;
  MethodChannel? _view;
  Timer? _pollTimer;
  Timer? _playCheckpoint;
  Duration? _documentLoadStart;
  int? _preparationProgress;
  bool _foreground = false;
  bool _requestingState = false;
  bool _syncing = false;
  bool _ready = false;
  bool _paused = false;
  bool _confirmingExit = false;
  bool _closing = false;
  bool _showControls = false;
  bool _typingText = false;
  Offset _pointer = const Offset(.5, .5);

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    if (_foreground) _launchTime.start();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (!mounted) return;
        setState(() => _foreground = state == AppLifecycleState.resumed);
        if (!_ready) {
          if (_foreground) {
            _launchTime.start();
          } else {
            _launchTime.stop();
          }
        }
        _updatePause();
      },
    );
    _record('launch_requested');
    if (_androidRenpy) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_closing) unawaited(_openAndroidRenpy());
      });
    }
  }

  @override
  void didUpdateWidget(DedicatedPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_hasControls || oldWidget.controlLayout != widget.controlLayout) {
      _keys.releaseAll();
    }
    if (!_hasControls) {
      _showControls = false;
      _dismissRenpyControls();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _dismissRenpyControls();
    _pollTimer?.cancel();
    _playCheckpoint?.cancel();
    _playTime.pause();
    _keys.releaseAll();
    if (!_closing) unawaited(_closeNativeView());
    super.dispose();
  }

  void _record(String event, {String? code, int? elapsedMs}) =>
      widget.diagnostics?.record(
        'playback',
        event,
        failed: code != null,
        data: {
          'requestedRuntime': _runtime,
          'host': 'dedicated',
          'player': _runtime,
          'code': ?code,
          if (event == 'first_frame')
            'elapsedMs': elapsedMs ?? _launchTime.elapsedMilliseconds,
        },
      );

  Future<void> _openAndroidRenpy() async {
    try {
      final result = await MethodChannel(_viewType)
          .invokeMapMethod<String, Object?>('open', {
            ..._projectFolder,
            'touchControls': widget.preferences.touchControls,
            'controlLayout': widget.controlLayout.name,
            'keyboardOpacity': widget.preferences.keyboardOpacity,
            'chinese': Localizations.localeOf(context).languageCode == 'zh',
          });
      if (!mounted || _closing) return;
      final firstFrame = result?['firstFrameMillis'] as int? ?? -1;
      if (firstFrame >= 0) {
        _ready = true;
        _record('first_frame', elapsedMs: firstFrame);
        widget.onStarted();
        final seconds = result?['playSeconds'] as int? ?? 0;
        Future<void> save() async {
          if (!await widget.savePlayTime(seconds)) {
            widget.onPlayTimeSaveFailure(() => unawaited(save()));
          }
        }

        if (seconds > 0) unawaited(save());
      }
      await _finish(code: result?['error'] as String?);
    } on PlatformException catch (error) {
      if (mounted) await _finish(code: error.code);
    } on MissingPluginException {
      if (mounted) await _finish(code: 'player_unavailable');
    }
  }

  void _onViewCreated(int id) {
    _observeView(MethodChannel('$_viewType/$id'));
  }

  void _observeView(MethodChannel channel) {
    if (!mounted || _closing) return;
    _view = channel;
    _updatePause();
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => unawaited(_pollState()),
    );
    unawaited(_pollState());
  }

  List<double> _nativeBounds(Rect rect) => [
    rect.left,
    rect.top,
    rect.width,
    rect.height,
  ];

  Future<void> _updateLinuxViewport() async {
    if (!mounted || _closing) return;
    final box = _linuxViewport.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.isEmpty) return;
    final bounds = box.localToGlobal(Offset.zero) & box.size;
    if (bounds == _linuxBounds) return;
    _linuxBounds = bounds;
    try {
      if (_view == null) {
        final channel = MethodChannel(_viewType);
        _view = channel;
        await channel.invokeMethod<void>('open', {
          ..._projectFolder,
          'bounds': _nativeBounds(bounds),
        });
        if (!mounted || _closing) return;
        _linuxOpened = true;
        if (_linuxBounds != bounds) {
          await channel.invokeMethod<void>(
            'setBounds',
            _nativeBounds(_linuxBounds!),
          );
        }
        _observeView(channel);
      } else if (_linuxOpened) {
        await _view!.invokeMethod<void>('setBounds', _nativeBounds(bounds));
      }
    } on PlatformException catch (error) {
      if (mounted) await _finish(code: error.code);
    } on MissingPluginException {
      if (mounted) await _finish(code: 'player_unavailable');
    }
  }

  Future<void> _pollState() async {
    if (!mounted || _closing || _confirmingExit || _requestingState) return;
    _requestingState = true;
    try {
      final state = await _view?.invokeMapMethod<String, Object?>('state');
      if (!mounted || _closing) return;
      switch (state?['phase']) {
        case 'preparing':
          final progress = state?['progress'] as int?;
          if (_syncing || _preparationProgress != progress) {
            setState(() {
              _syncing = false;
              _preparationProgress = progress;
            });
          }
        case 'syncing':
          if (!_syncing) {
            setState(() {
              _syncing = true;
              _preparationProgress = null;
            });
          }
        case 'loading':
          final start = _documentLoadStart ??= _launchTime.elapsed;
          if (_syncing || _preparationProgress != null) {
            setState(() {
              _syncing = false;
              _preparationProgress = null;
            });
          }
          if (_launchTime.elapsed - start > const Duration(seconds: 45)) {
            await _finish(code: 'startup_timeout');
          }
        case 'ready':
          if (_ready) return;
          _launchTime.stop();
          setState(() => _ready = true);
          _record('first_frame');
          widget.onStarted();
          _updatePlayClock();
          _playCheckpoint = Timer.periodic(
            const Duration(seconds: 30),
            (_) => _playTime.checkpoint(),
          );
        case 'closed':
          await _finish();
        case 'error':
          final code = state?['error'] as String? ?? 'invalid_project';
          await _finish(code: code == 'launch_cancelled' ? null : code);
      }
    } on PlatformException catch (error) {
      if (mounted) await _finish(code: error.code);
    } on MissingPluginException {
      if (mounted) await _finish(code: 'player_unavailable');
    } finally {
      _requestingState = false;
    }
  }

  void _updatePause() {
    if (!_canUseControls) {
      _keys.releaseAll();
      _inputMenu.close();
      _dismissRenpyControls();
    }
    _updatePlayClock();
    unawaited(_sendPause());
  }

  Future<void> _sendInput(Map<String, Object> event) async {
    try {
      await _view?.invokeMethod<void>('input', event);
    } on PlatformException catch (error) {
      if (mounted && !_closing) _record('input_failed', code: error.code);
    } on MissingPluginException {
      // The native view can be disposed while releasing a key.
    }
  }

  void _sendKey(int code, bool pressed) {
    if (_appleRenpy) {
      final key = _renpyKeyNames[code];
      if (key == null) return;
      unawaited(
        _sendInput({
          'type': 'key',
          'key': key,
          'pressed': pressed,
          if (key == 'space' && pressed) 'text': ' ',
        }),
      );
      return;
    }
    unawaited(_sendInput({'type': 'key', 'code': code, 'pressed': pressed}));
  }

  void _onPadKey(int code, bool pressed) {
    if (pressed) {
      if (_canUseControls && _showControls) _keys.press(code, code);
    } else {
      _keys.release(code);
    }
  }

  void _toggleControls() {
    if (!_canUseControls) return;
    if (_showControls) _keys.releaseAll();
    setState(() => _showControls = !_showControls);
  }

  void _sendPointer(String type, [Map<String, Object> values = const {}]) {
    if (!_hasPointerControls || !_canUseControls || !_showControls) return;
    unawaited(
      _sendInput({'type': type, 'x': _pointer.dx, 'y': _pointer.dy, ...values}),
    );
  }

  void _movePointer(Offset delta, Size size) {
    if (!_canUseControls || !_showControls || size.isEmpty) return;
    setState(() {
      _pointer = Offset(
        (_pointer.dx + delta.dx / size.width).clamp(0.0, .999),
        (_pointer.dy + delta.dy / size.height).clamp(0.0, .999),
      );
    });
    _sendPointer('move');
  }

  void _clickPointer(int button) {
    _sendPointer('button', {'button': button, 'pressed': true});
    _sendPointer('button', {'button': button, 'pressed': false});
  }

  Future<void> _typeText() async {
    if (!_canUseControls) return;
    _keys.releaseAll();
    setState(() => _typingText = true);
    final text = await showGameTextInput(context);
    if (!mounted) return;
    setState(() => _typingText = false);
    if (!_canUseControls) return;
    if (text != null && text.isNotEmpty) {
      await _sendInput({
        'type': 'text',
        'text': text,
        if (defaultTargetPlatform == TargetPlatform.android)
          'useActiveElement': true,
      });
    }
  }

  void _updatePlayClock() {
    if (_foreground && _ready && !_paused && !_confirmingExit && !_closing) {
      _playTime.resume();
    } else {
      _playTime.pause();
    }
  }

  Future<void> _sendPause() async {
    try {
      await _view?.invokeMethod<void>(
        'setPaused',
        !_foreground || _paused || _confirmingExit,
      );
    } on PlatformException catch (error) {
      if (mounted) await _finish(code: error.code);
    } on MissingPluginException {
      if (mounted) await _finish(code: 'player_unavailable');
    }
  }

  Future<void> _closeNativeView() async {
    try {
      await (_androidRenpy ? MethodChannel(_viewType) : _view)
          ?.invokeMethod<void>('close');
    } on PlatformException catch (error) {
      if (mounted) _record('close_failed', code: error.code);
    } on MissingPluginException {
      // The platform view may have been disposed with the route.
    }
  }

  String _message(String code) => switch (code) {
    'player_unavailable' => tr(
      context,
      'This $_engine project is unavailable in this build.',
      '当前构建无法运行此 $_engine 项目。',
    ),
    'invalid_project' => tr(
      context,
      'The $_engine project could not be opened. Import its folder again to renew access.',
      '无法打开 $_engine 项目。请重新导入游戏目录以恢复访问权限。',
    ),
    'storage_unavailable' => tr(
      context,
      'Could not prepare the $_engine save folder.',
      '无法准备 $_engine 存档目录。',
    ),
    'save_sync_busy' => tr(
      context,
      'Wait for the current save operation to finish.',
      '请等当前存档操作完成。',
    ),
    'save_sync_failed' => tr(
      context,
      'Could not sync this game’s iCloud saves.',
      '无法同步此游戏的 iCloud 存档。',
    ),
    'save_location_changed' => tr(
      context,
      'This game’s save location changed. Open the game again to retry.',
      '此游戏的存档位置已变更。请重新打开游戏后重试。',
    ),
    'asar_preparation_failed' => tr(
      context,
      'Could not prepare the TyranoScript archive. Check its game files and available space.',
      '无法准备 TyranoScript 归档。请检查游戏文件和可用空间。',
    ),
    'startup_timeout' => tr(
      context,
      '$_engine did not finish starting.',
      '$_engine 启动超时。',
    ),
    'session_unavailable' => tr(
      context,
      'Could not start the $_engine player.',
      '无法启动 $_engine 播放器。',
    ),
    _ => code,
  };

  Future<void> _finish({String? code}) async {
    if (!mounted || _closing) return;
    _closing = true;
    _dismissRenpyControls();
    _pollTimer?.cancel();
    _playCheckpoint?.cancel();
    _keys.releaseAll();
    _updatePlayClock();
    _record(
      code == null ? 'exited' : (_ready ? 'session_failed' : 'launch_failed'),
      code: code,
    );
    final message = code == null ? null : _message(code);
    await _closeNativeView();
    if (mounted) widget.onFinished(message);
  }

  Future<void> _requestExit() async {
    if (_closing || _confirmingExit) return;
    if (!_ready) {
      await _finish();
      return;
    }
    setState(() => _confirmingExit = true);
    _updatePause();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'Exit game?', '退出游戏？')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: Key('confirm-$_key-exit'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'Exit', '退出')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed == true) {
      await _finish();
    } else {
      setState(() => _confirmingExit = false);
      _updatePause();
    }
  }

  Widget _nativeView() => switch (defaultTargetPlatform) {
    TargetPlatform.iOS => UiKitView(
      viewType: _viewType,
      creationParams: {
        ..._projectFolder,
        if (widget.game.directFile != null) 'directPlayback': 'true',
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onViewCreated,
      gestureRecognizers: {
        Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
      },
    ),
    TargetPlatform.macOS => AppKitView(
      viewType: _viewType,
      creationParams: _projectFolder,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onViewCreated,
    ),
    TargetPlatform.android when _androidRenpy => const SizedBox.expand(),
    TargetPlatform.android => AndroidView(
      viewType: _viewType,
      creationParams: _projectFolder,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onViewCreated,
      gestureRecognizers: {
        Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
      },
    ),
    TargetPlatform.linux when _linuxRenpy => LayoutBuilder(
      builder: (context, constraints) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_updateLinuxViewport());
        });
        return SizedBox.expand(key: _linuxViewport);
      },
    ),
    _ => const SizedBox.shrink(),
  };

  String get _controlPadLabel => _showControls
      ? tr(context, 'Hide control pad', '隐藏虚拟按键')
      : tr(context, 'Control pad', '虚拟按键');

  Future<void> _openRenpyControls() async {
    if (!_canUseControls || _renpyControls != null) return;
    _keys.releaseAll();
    final padLabel = _controlPadLabel;
    final route = DialogRoute<_RenpyControlAction>(
      context: context,
      builder: (context) {
        Widget option(String label, _RenpyControlAction action) => Semantics(
          button: true,
          child: SimpleDialogOption(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            onPressed: () => Navigator.pop(context, action),
            child: Text(label),
          ),
        );
        return SimpleDialog(
          title: Text(tr(context, 'Game controls', '游戏控制')),
          children: [
            option(padLabel, _RenpyControlAction.togglePad),
            option(
              tr(context, 'Type text', '输入文字'),
              _RenpyControlAction.typeText,
            ),
          ],
        );
      },
    );
    _renpyControls = route;
    final action = await Navigator.of(context, rootNavigator: true).push(route);
    if (_renpyControls != route) return;
    _renpyControls = null;
    if (!mounted || !_canUseControls) return;
    switch (action) {
      case _RenpyControlAction.togglePad:
        _toggleControls();
      case _RenpyControlAction.typeText:
        await _typeText();
      case null:
        break;
    }
  }

  void _dismissRenpyControls() {
    final route = _renpyControls;
    _renpyControls = null;
    if (route == null) return;
    // A preference change or disposal can happen during a widget rebuild.
    scheduleMicrotask(() {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  Widget _controlsMenu() {
    Widget button(VoidCallback action) => IconButton(
      key: Key('$_key-input-menu'),
      color: Colors.white,
      tooltip: tr(context, 'Game controls', '游戏控制'),
      isSelected: _showControls,
      onPressed: _canUseControls ? action : null,
      icon: const Icon(Icons.sports_esports_outlined),
      selectedIcon: const Icon(Icons.sports_esports),
    );

    if (_appleRenpy && defaultTargetPlatform == TargetPlatform.iOS) {
      return button(_openRenpyControls);
    }
    return MenuAnchor(
      controller: _inputMenu,
      consumeOutsideTap: true,
      menuChildren: [
        MenuItemButton(
          onPressed: _toggleControls,
          leadingIcon: const Icon(Icons.sports_esports_outlined),
          child: Text(_controlPadLabel),
        ),
        MenuItemButton(
          onPressed: _typeText,
          leadingIcon: const Icon(Icons.keyboard),
          child: Text(tr(context, 'Type text', '输入文字')),
        ),
      ],
      builder: (context, controller, _) => button(() {
        if (controller.isOpen) {
          controller.close();
        } else {
          controller.open();
        }
      }),
    );
  }

  Widget _pointerHandle() => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, constraints) {
        const diameter = 44.0;
        final size = constraints.biggest;
        return Stack(
          children: [
            Positioned(
              left: _pointer.dx * size.width - diameter / 2,
              top: _pointer.dy * size.height - diameter / 2,
              child: MouseRegion(
                cursor: SystemMouseCursors.move,
                child: GestureDetector(
                  key: const Key('tyrano-pointer'),
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (event) => _movePointer(event.delta, size),
                  child: SizedBox.square(
                    dimension: diameter,
                    child: Tooltip(
                      message: tr(context, 'Drag the pointer', '拖动虚拟光标'),
                      child: const Center(
                        child: Icon(
                          Icons.my_location,
                          color: Colors.white,
                          size: 24,
                          shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _controlPad() => Positioned(
    left: 8,
    right: 8,
    bottom: 6,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        if (_hasPointerControls)
          Opacity(
            opacity: widget.preferences.keyboardOpacity,
            child: Material(
              color: const Color(0xDC1A1D23),
              borderRadius: BorderRadius.circular(12),
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => _clickPointer(1),
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    child: Text(tr(context, 'Left click', '左键点击')),
                  ),
                  TextButton(
                    onPressed: () => _clickPointer(2),
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    child: Text(tr(context, 'Right click', '右键点击')),
                  ),
                  IconButton(
                    tooltip: tr(context, 'Scroll up', '向上滚动'),
                    color: Colors.white,
                    onPressed: () => _sendPointer('scroll', {'delta': 1}),
                    icon: const Icon(Icons.keyboard_double_arrow_up),
                  ),
                  IconButton(
                    tooltip: tr(context, 'Scroll down', '向下滚动'),
                    color: Colors.white,
                    onPressed: () => _sendPointer('scroll', {'delta': -1}),
                    icon: const Icon(Icons.keyboard_double_arrow_down),
                  ),
                ],
              ),
            ),
          ),
        GameControlPad(
          opacity: widget.preferences.keyboardOpacity,
          layout: widget.controlLayout,
          onKey: (key, pressed) => _onPadKey(key.code, pressed),
          onFunctionKey: _appleRenpy ? _onPadKey : null,
          onTextInput: _typeText,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) unawaited(_requestExit());
    },
    child: Scaffold(
      backgroundColor: Colors.black,
      // The text dialog handles keyboard insets without resizing Ren'Py's SDL view.
      resizeToAvoidBottomInset:
          !(_appleRenpy && defaultTargetPlatform == TargetPlatform.iOS),
      body: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  key: Key('exit-$_key-game'),
                  onPressed: _requestExit,
                  tooltip: tr(context, 'Exit game', '退出游戏'),
                  icon: const Icon(Icons.close, color: Colors.white),
                ),
                Expanded(
                  child: Text(
                    widget.game.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                if (_hasControls) _controlsMenu(),
                IconButton(
                  onPressed: !_ready || _confirmingExit
                      ? null
                      : () {
                          setState(() => _paused = !_paused);
                          _updatePause();
                        },
                  color: Colors.white,
                  tooltip: _paused
                      ? tr(context, 'Resume', '继续')
                      : tr(context, 'Pause', '暂停'),
                  icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
                ),
              ],
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(offstage: _confirmingExit, child: _nativeView()),
                  if (_canUseControls && _showControls) ...[
                    if (_hasPointerControls) _pointerHandle(),
                    _controlPad(),
                  ],
                  if (!_ready)
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 12,
                        children: [
                          CircularProgressIndicator(
                            key: Key('$_key-loading'),
                            value: _preparationProgress == null
                                ? null
                                : _preparationProgress! / 100,
                            semanticsLabel: _syncing
                                ? null
                                : tr(
                                    context,
                                    'Preparing $_engine',
                                    '正在准备 $_engine',
                                  ),
                          ),
                          if (_syncing)
                            Text(
                              tr(
                                context,
                                'Syncing iCloud saves…',
                                '正在同步 iCloud 存档…',
                              ),
                              style: const TextStyle(color: Colors.white),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
