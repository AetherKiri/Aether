import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'game_controls.dart';
import 'shell_model.dart';

enum _FlashInput {
  keyDown(1),
  keyUp(2),
  pointerMove(3),
  pointerDown(4),
  pointerUp(5),
  wheel(6),
  text(7);

  const _FlashInput(this.value);
  final int value;
}

class FlashPlayerPage extends StatefulWidget {
  const FlashPlayerPage({
    super.key,
    required this.channel,
    required this.title,
    required this.location,
    required this.preferences,
  });

  final MethodChannel channel;
  final String title;
  final Map<String, String> location;
  final PlaybackPreferences preferences;

  @override
  State<FlashPlayerPage> createState() => _FlashPlayerPageState();
}

class _FlashPlayerPageState extends State<FlashPlayerPage> {
  static final _virtualKeys = <LogicalKeyboardKey, int>{
    LogicalKeyboardKey.backspace: 8,
    LogicalKeyboardKey.tab: 9,
    LogicalKeyboardKey.enter: 13,
    LogicalKeyboardKey.numpadEnter: 13,
    LogicalKeyboardKey.shiftLeft: 16,
    LogicalKeyboardKey.shiftRight: 16,
    LogicalKeyboardKey.controlLeft: 17,
    LogicalKeyboardKey.controlRight: 17,
    LogicalKeyboardKey.altLeft: 18,
    LogicalKeyboardKey.altRight: 18,
    LogicalKeyboardKey.pause: 19,
    LogicalKeyboardKey.capsLock: 20,
    LogicalKeyboardKey.escape: 27,
    LogicalKeyboardKey.space: 32,
    LogicalKeyboardKey.pageUp: 33,
    LogicalKeyboardKey.pageDown: 34,
    LogicalKeyboardKey.end: 35,
    LogicalKeyboardKey.home: 36,
    LogicalKeyboardKey.arrowLeft: 37,
    LogicalKeyboardKey.arrowUp: 38,
    LogicalKeyboardKey.arrowRight: 39,
    LogicalKeyboardKey.arrowDown: 40,
    LogicalKeyboardKey.insert: 45,
    LogicalKeyboardKey.delete: 46,
    LogicalKeyboardKey.semicolon: 186,
    LogicalKeyboardKey.equal: 187,
    LogicalKeyboardKey.comma: 188,
    LogicalKeyboardKey.minus: 189,
    LogicalKeyboardKey.period: 190,
    LogicalKeyboardKey.slash: 191,
    LogicalKeyboardKey.backquote: 192,
    LogicalKeyboardKey.bracketLeft: 219,
    LogicalKeyboardKey.backslash: 220,
    LogicalKeyboardKey.bracketRight: 221,
    LogicalKeyboardKey.quote: 222,
  };

  final _focus = FocusNode();
  late final _keys = HeldGameKeys(_sendKey);
  final _pointers = <int, (int, Offset)>{};
  final _pointerPosition = ValueNotifier<Offset?>(null);
  final _virtualButtons = <int>{};
  int? _primaryTouch;
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  Timer? _wheelTimer;
  int? _wheelDirection;
  int? _texture;
  Size? _stage;
  String? _error;
  bool _foreground = true;
  bool _busy = false;
  bool _paused = false;
  bool _changingPause = false;
  bool _showControls = false;
  bool _pointerMode = false;

  bool get _showPointer =>
      widget.preferences.touchControls &&
      _showControls &&
      _pointerMode &&
      !_paused &&
      !_changingPause;

  bool get _acceptsInput => !_paused && _foreground && !_busy && _error == null;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final active = state == AppLifecycleState.resumed;
        if (active == _foreground) return;
        if (!active) _releaseInput();
        _foreground = active;
        _sendForeground();
      },
    );
    unawaited(_open());
    _timer = Timer.periodic(
      const Duration(milliseconds: 300),
      (_) => unawaited(_checkPlayback()),
    );
  }

  @override
  void didUpdateWidget(covariant FlashPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preferences.touchControls &&
        !widget.preferences.touchControls) {
      _releaseInput();
    }
  }

  Future<void> _open() async {
    if (_busy) return;
    _releaseInput();
    _pointerPosition.value = null;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final state = await widget.channel.invokeMapMethod<String, Object?>(
        'openFlash',
        widget.location,
      );
      if (state == null) throw PlatformException(code: 'flash_playback_failed');
      final texture = state['textureId'] as int;
      if (!mounted) {
        await widget.channel.invokeMethod<void>('closeFlash', texture);
        return;
      }
      setState(() {
        _texture = texture;
        _stage = Size(
          (state['width'] as int).toDouble(),
          (state['height'] as int).toDouble(),
        );
        _paused = state['paused'] == true;
      });
      if (!_foreground) _sendForeground();
    } on PlatformException catch (error) {
      if (mounted) _report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkPlayback() async {
    final texture = _texture;
    if (texture == null || _busy || !_foreground || _error != null) return;
    try {
      await widget.channel.invokeMethod<Object?>('flashState', texture);
    } on PlatformException catch (error) {
      if (mounted && _texture == texture && !_busy) _report(error);
    }
  }

  void _report(PlatformException error) {
    _stopWheel();
    setState(() {
      _error =
          error.message ??
          tr(context, 'Could not play this Flash game.', '无法播放此 Flash 游戏。');
    });
  }

  void _sendForeground() {
    if (_texture case final texture?) {
      unawaited(
        widget.channel.invokeMethod<void>('flashForeground', {
          'textureId': texture,
          'active': _foreground,
        }),
      );
    }
  }

  Future<void> _togglePause() async {
    final texture = _texture;
    if (texture == null || _busy || _changingPause) return;
    if (!_paused) _releaseInput();
    setState(() => _changingPause = true);
    try {
      final result = await widget.channel.invokeMapMethod<String, Object?>(
        'pauseFlash',
        {'textureId': texture, 'paused': !_paused},
      );
      if (mounted && result != null && texture == _texture) {
        setState(() => _paused = result['paused'] == true);
        if (!_paused) _focus.requestFocus();
      }
    } on PlatformException catch (error) {
      if (mounted) _report(error);
    } finally {
      if (mounted) setState(() => _changingPause = false);
    }
  }

  void _send(
    _FlashInput kind, {
    int code = 0,
    int unicode = 0,
    Offset at = Offset.zero,
  }) {
    final texture = _texture;
    if (texture == null || !_acceptsInput) return;
    unawaited(
      widget.channel.invokeMethod<void>('flashInput', {
        'textureId': texture,
        'kind': kind.value,
        'code': code,
        'unicode': unicode,
        'x': at.dx,
        'y': at.dy,
      }),
    );
  }

  void _releaseInput() {
    _stopWheel();
    _keys.releaseAll();
    final releases = {
      for (final (button, at) in _pointers.values) button: at,
      for (final button in _virtualButtons) button: _pointerAt,
    };
    for (final entry in releases.entries) {
      _send(_FlashInput.pointerUp, code: entry.key, at: entry.value);
    }
    _pointers.clear();
    _virtualButtons.clear();
    _primaryTouch = null;
  }

  bool _surfaceButtonHeld(int button) =>
      _pointers.values.any((contact) => contact.$1 == button);

  bool _buttonHeld(int button) =>
      _virtualButtons.contains(button) || _surfaceButtonHeld(button);

  Offset get _pointerAt =>
      _pointerPosition.value ?? _stage?.center(Offset.zero) ?? Offset.zero;

  void _movePointer(Offset position) {
    _pointerPosition.value = position;
    _send(_FlashInput.pointerMove, at: position);
  }

  void _onVirtualButton(int button, bool pressed) {
    if (pressed) {
      if (!_acceptsInput || !_showPointer || !_virtualButtons.add(button)) {
        return;
      }
      // A newly opened movie has no pointer until its first move.
      if (_pointerPosition.value == null) _movePointer(_pointerAt);
      if (!_surfaceButtonHeld(button)) {
        _send(_FlashInput.pointerDown, code: button, at: _pointerAt);
      }
    } else if (_virtualButtons.remove(button) && !_surfaceButtonHeld(button)) {
      _send(_FlashInput.pointerUp, code: button, at: _pointerAt);
    }
  }

  void _onVirtualWheel(int direction, bool pressed) {
    if (!pressed) {
      if (_wheelDirection == direction) _stopWheel();
      return;
    }
    if (!_acceptsInput || !_showPointer || _wheelDirection != null) return;
    _wheelDirection = direction;
    if (_pointerPosition.value == null) _movePointer(_pointerAt);
    final delta = Offset(0, direction.toDouble());
    void scroll() => _send(_FlashInput.wheel, at: delta);
    scroll();
    _wheelTimer = Timer(const Duration(milliseconds: 360), () {
      scroll();
      _wheelTimer = Timer.periodic(
        const Duration(milliseconds: 90),
        (_) => scroll(),
      );
    });
  }

  void _stopWheel() {
    _wheelTimer?.cancel();
    _wheelTimer = null;
    _wheelDirection = null;
  }

  void _sendKey(int code, bool pressed) =>
      _send(pressed ? _FlashInput.keyDown : _FlashInput.keyUp, code: code);

  void _sendText(String text) {
    for (final unicode in gameTextCodePoints(text)) {
      _send(_FlashInput.text, unicode: unicode);
    }
  }

  void _onPadKey(GamePadKey key, bool pressed) {
    if (pressed) {
      if (!_foreground ||
          _paused ||
          _changingPause ||
          _busy ||
          _error != null) {
        return;
      }
      if (_keys.press(key, key.code) && key == GamePadKey.space) _sendText(' ');
    } else {
      _keys.release(key);
    }
  }

  void _toggleControls() {
    if (_showControls) _releaseInput();
    setState(() => _showControls = !_showControls);
    _focus.requestFocus();
  }

  void _togglePointerMode() {
    _releaseInput();
    setState(() => _pointerMode = !_pointerMode);
    _focus.requestFocus();
  }

  Future<void> _typeText() async {
    final texture = _texture;
    _releaseInput();
    final text = await showGameTextInput(context);
    if (!mounted || texture != _texture) return;
    if (text != null) _sendText(text);
    if (!_paused && !_busy) _focus.requestFocus();
  }

  int? _keyCode(LogicalKeyboardKey key) {
    final code = _virtualKeys[key];
    if (code != null) return code;
    final label = key.keyLabel.toUpperCase();
    if (label.length == 1) {
      final value = label.codeUnitAt(0);
      return (value >= 48 && value <= 57) || (value >= 65 && value <= 90)
          ? value
          : null;
    }
    if (label.startsWith('F')) {
      final number = int.tryParse(label.substring(1));
      if (number != null && number >= 1 && number <= 24) return number + 111;
    }
    return null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) {
      return _keys.release(event.physicalKey)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (_paused ||
        _busy ||
        !_foreground ||
        HardwareKeyboard.instance.isMetaPressed ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final code = _keyCode(event.logicalKey);
    if (code != null) _keys.press(event.physicalKey, code);
    final input = event.character;
    if (input != null && !HardwareKeyboard.instance.isControlPressed) {
      _sendText(input);
    }
    return code != null || input != null
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  Widget _surface(Size size, int texture) => AspectRatio(
    aspectRatio: size.aspectRatio,
    child: LayoutBuilder(
      builder: (context, constraints) {
        Offset stagePosition(PointerEvent event) => Offset(
          (event.localPosition.dx * size.width / constraints.maxWidth).clamp(
            0,
            size.width - 1,
          ),
          (event.localPosition.dy * size.height / constraints.maxHeight).clamp(
            0,
            size.height - 1,
          ),
        );
        void release(PointerEvent event) {
          if (event.pointer == _primaryTouch) _primaryTouch = null;
          final previous = _pointers.remove(event.pointer);
          if (previous != null && !_buttonHeld(previous.$1)) {
            _send(
              _FlashInput.pointerUp,
              code: previous.$1,
              at: stagePosition(event),
            );
          }
        }

        return Focus(
          autofocus: true,
          focusNode: _focus,
          onKeyEvent: _onKey,
          onFocusChange: (active) {
            if (!active) _releaseInput();
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) {
              final touch = event.kind == PointerDeviceKind.touch;
              if (touch) {
                if (_primaryTouch != null) return;
                _primaryTouch = event.pointer;
              }
              _focus.requestFocus();
              final position = stagePosition(event);
              _movePointer(position);
              if (touch && _showPointer) return;
              final button = event.buttons & kSecondaryMouseButton != 0
                  ? 1
                  : event.buttons & kMiddleMouseButton != 0
                  ? 2
                  : 0;
              final wasHeld = _buttonHeld(button);
              _pointers[event.pointer] = (button, position);
              if (!wasHeld) {
                _send(_FlashInput.pointerDown, code: button, at: position);
              }
            },
            onPointerUp: release,
            onPointerCancel: release,
            onPointerMove: (event) {
              if (event.kind == PointerDeviceKind.touch &&
                  event.pointer != _primaryTouch) {
                return;
              }
              final position = stagePosition(event);
              if (_pointers[event.pointer] case final pressed?) {
                _pointers[event.pointer] = (pressed.$1, position);
              }
              _movePointer(position);
            },
            onPointerHover: (event) => _movePointer(stagePosition(event)),
            onPointerSignal: (event) {
              if (event is PointerScrollEvent) {
                _send(
                  _FlashInput.wheel,
                  at: Offset(0, -event.scrollDelta.dy / 40),
                );
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Texture(
                  textureId: texture,
                  filterQuality: widget.preferences.scaling.filter,
                ),
                if (_showPointer)
                  ValueListenableBuilder(
                    valueListenable: _pointerPosition,
                    builder: (context, position, _) {
                      final at = position ?? size.center(Offset.zero);
                      const radius = 12.0;
                      return Positioned(
                        left:
                            at.dx * constraints.maxWidth / size.width - radius,
                        top:
                            at.dy * constraints.maxHeight / size.height -
                            radius,
                        child: const IgnorePointer(
                          child: Icon(
                            Icons.gps_fixed,
                            size: radius * 2,
                            color: Colors.white,
                            shadows: [
                              Shadow(color: Colors.black, blurRadius: 4),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _pointerControls(BuildContext context) => Center(
    child: Opacity(
      opacity: widget.preferences.keyboardOpacity,
      child: Material(
        color: const Color(0xDC1A1D23),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (label, chinese, icon, action) in [
                (
                  'Left click',
                  '左键点击',
                  Icons.touch_app_outlined,
                  (bool held) => _onVirtualButton(0, held),
                ),
                (
                  'Right click',
                  '右键点击',
                  Icons.ads_click,
                  (bool held) => _onVirtualButton(1, held),
                ),
                (
                  'Scroll up',
                  '向上滚动',
                  Icons.keyboard_double_arrow_up,
                  (bool held) => _onVirtualWheel(1, held),
                ),
                (
                  'Scroll down',
                  '向下滚动',
                  Icons.keyboard_double_arrow_down,
                  (bool held) => _onVirtualWheel(-1, held),
                ),
              ])
                GameControlButton(
                  label: tr(context, label, chinese),
                  glyph: Icon(icon, color: Colors.white),
                  onKey: action,
                ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    _releaseInput();
    if (_texture case final texture?) {
      unawaited(widget.channel.invokeMethod<void>('closeFlash', texture));
    }
    _pointerPosition.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    resizeToAvoidBottomInset: false,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        if (widget.preferences.touchControls &&
            usesTouchGameControls(context) &&
            _texture != null &&
            _error == null) ...[
          IconButton(
            tooltip: _showControls
                ? tr(context, 'Hide game controls', '隐藏游戏按键')
                : tr(context, 'Show game controls', '显示游戏按键'),
            onPressed: _busy || _paused || _changingPause
                ? null
                : _toggleControls,
            isSelected: _showControls,
            icon: const Icon(Icons.sports_esports_outlined),
            selectedIcon: const Icon(Icons.sports_esports),
          ),
          if (_showControls)
            IconButton(
              tooltip: _pointerMode
                  ? tr(context, 'Show keyboard controls', '显示键盘按键')
                  : tr(context, 'Show pointer controls', '显示鼠标按键'),
              onPressed: _busy || _paused || _changingPause
                  ? null
                  : _togglePointerMode,
              icon: Icon(
                _pointerMode ? Icons.keyboard_outlined : Icons.mouse_outlined,
              ),
            ),
        ],
        if (_texture != null && _error == null && !_busy)
          IconButton(
            tooltip: _paused
                ? tr(context, 'Play', '播放')
                : tr(context, 'Pause', '暂停'),
            onPressed: _changingPause ? null : _togglePause,
            icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
          ),
        IconButton(
          tooltip: tr(context, 'Restart', '重新开始'),
          onPressed: _busy ? null : _open,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: _error != null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  )
                : _busy || _stage == null || _texture == null
                ? const CircularProgressIndicator(color: Colors.white)
                : _surface(_stage!, _texture!),
          ),
          if (widget.preferences.touchControls &&
              _showControls &&
              !_paused &&
              !_changingPause &&
              !_busy &&
              _error == null &&
              _texture != null)
            Positioned(
              left: 8,
              right: 8,
              bottom: 6,
              child: _showPointer
                  ? _pointerControls(context)
                  : GameControlPad(
                      opacity: widget.preferences.keyboardOpacity,
                      onKey: _onPadKey,
                      onTextInput: _typeText,
                    ),
            ),
        ],
      ),
    ),
  );
}
