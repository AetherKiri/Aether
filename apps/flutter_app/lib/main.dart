import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

void main() => runApp(const AetherPlayerApp());

class AetherPlayerApp extends StatelessWidget {
  const AetherPlayerApp({super.key, this.chooseFolder});

  final Future<String?> Function()? chooseFolder;

  static ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final accent = dark ? const Color(0xFFFF6A3D) : const Color(0xFFC74C26);
    return ThemeData(
      colorScheme:
          ColorScheme.fromSeed(
            seedColor: accent,
            brightness: brightness,
          ).copyWith(
            primary: accent,
            onPrimary: dark ? const Color(0xFF16110F) : Colors.white,
            surface: dark ? const Color(0xFF1A1D23) : Colors.white,
            onSurface: dark ? const Color(0xFFF3F4F6) : const Color(0xFF16161A),
            onSurfaceVariant: dark
                ? const Color(0xFFA0A5B0)
                : const Color(0xFF555962),
          ),
      scaffoldBackgroundColor: dark
          ? const Color(0xFF0C0D10)
          : const Color(0xFFF4F3EF),
      fontFamily: 'Figtree',
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Aether Flutter Preview',
      debugShowCheckedModeBanner: false,
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: RuntimePlayerPage(chooseFolder: chooseFolder),
    );
  }
}

// Event values match engine_input_event_type_t in the shared engine API.
enum _Input {
  down(1),
  move(2),
  up(3),
  scroll(4),
  keyDown(5),
  keyUp(6);

  const _Input(this.value);
  final int value;
}

class RuntimePlayerPage extends StatefulWidget {
  const RuntimePlayerPage({super.key, this.chooseFolder});

  final Future<String?> Function()? chooseFolder;

  @override
  State<RuntimePlayerPage> createState() => _RuntimePlayerPageState();
}

class _RuntimePlayerPageState extends State<RuntimePlayerPage> {
  static const _platform = MethodChannel('aether/runtime_player');
  static final _virtualKeys = {
    LogicalKeyboardKey.backspace: 0x08,
    LogicalKeyboardKey.tab: 0x09,
    LogicalKeyboardKey.enter: 0x0D,
    LogicalKeyboardKey.numpadEnter: 0x0D,
    LogicalKeyboardKey.shiftLeft: 0xA0,
    LogicalKeyboardKey.shiftRight: 0xA1,
    LogicalKeyboardKey.controlLeft: 0xA2,
    LogicalKeyboardKey.controlRight: 0xA3,
    LogicalKeyboardKey.altLeft: 0xA4,
    LogicalKeyboardKey.altRight: 0xA5,
    LogicalKeyboardKey.escape: 0x1B,
    LogicalKeyboardKey.space: 0x20,
    LogicalKeyboardKey.pageUp: 0x21,
    LogicalKeyboardKey.pageDown: 0x22,
    LogicalKeyboardKey.end: 0x23,
    LogicalKeyboardKey.home: 0x24,
    LogicalKeyboardKey.arrowLeft: 0x25,
    LogicalKeyboardKey.arrowUp: 0x26,
    LogicalKeyboardKey.arrowRight: 0x27,
    LogicalKeyboardKey.arrowDown: 0x28,
    LogicalKeyboardKey.insert: 0x2D,
    LogicalKeyboardKey.delete: 0x2E,
  };

  final _gameFocus = FocusNode();
  final _heldKeys = <int>{};
  final _pointerButtons = <int, int>{};

  int? _textureId;
  Size? _frameSize;
  String? _message;
  bool _busy = false;
  bool _opening = false;
  bool _paused = false;

  String _text(String english, String chinese) =>
      Localizations.localeOf(context).languageCode == 'zh' ? chinese : english;

  @override
  void initState() {
    super.initState();
    _platform.setMethodCallHandler(_onNativeEvent);
  }

  @override
  void dispose() {
    _platform.setMethodCallHandler(null);
    _gameFocus.dispose();
    super.dispose();
  }

  Future<void> _onNativeEvent(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'frameSize':
        if (_textureId == null && !_opening) return;
        final size = call.arguments as Map<Object?, Object?>;
        setState(() {
          _frameSize = Size(
            (size['width'] as num).toDouble(),
            (size['height'] as num).toDouble(),
          );
        });
        _gameFocus.requestFocus();
      case 'ended':
        setState(() {
          _clearGame();
          _message = call.arguments as String?;
        });
    }
  }

  void _clearGame() {
    _textureId = null;
    _frameSize = null;
    _paused = false;
    _opening = false;
    _heldKeys.clear();
    _pointerButtons.clear();
  }

  Future<void> _chooseGame() async {
    if (_busy || _textureId != null) return;
    setState(() => _busy = true);
    try {
      final path =
          await (widget.chooseFolder?.call() ??
              _platform.invokeMethod<String>('chooseFolder'));
      if (path == null || !mounted) return;
      setState(() {
        _opening = true;
        _message = null;
      });
      final result = await _platform.invokeMapMethod<String, Object?>(
        'open',
        path,
      );
      if (!mounted) return;
      if (result == null) {
        setState(_clearGame);
        return;
      }
      setState(() {
        _textureId = result['textureId'] as int;
        _opening = false;
      });
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _clearGame();
          _message = error.message ?? error.code;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _closeGame() async {
    if (_busy || _textureId == null) return;
    setState(() => _busy = true);
    try {
      await _platform.invokeMethod<void>('close');
      if (mounted) setState(_clearGame);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _message = error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePause() async {
    if (_busy || _frameSize == null) return;
    final paused = !_paused;
    if (paused) _releaseKeys();
    setState(() => _busy = true);
    try {
      await _platform.invokeMethod<void>('setPaused', paused);
      if (mounted && _textureId != null) setState(() => _paused = paused);
      if (!paused) _gameFocus.requestFocus();
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message ?? error.code)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmExit() async {
    if (_busy || _textureId == null) return;
    final colors = Theme.of(context).colorScheme;
    final exit = _text('Exit Game', '退出游戏');
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.44),
      builder: (context) => AlertDialog(
        constraints: const BoxConstraints(
          minWidth: 520,
          maxWidth: 520,
          minHeight: 260,
        ),
        titlePadding: const EdgeInsets.fromLTRB(26, 24, 26, 0),
        contentPadding: const EdgeInsets.fromLTRB(26, 16, 26, 16),
        actionsPadding: const EdgeInsets.fromLTRB(26, 0, 26, 22),
        titleTextStyle: TextStyle(
          color: colors.onSurface,
          fontFamily: 'Figtree',
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: colors.onSurface.withValues(alpha: 0.1)),
        ),
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        title: Row(
          children: [
            _badge(Icons.library_books_outlined),
            const SizedBox(width: 14),
            Flexible(child: Text(exit)),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 82),
          child: Text(
            _text(
              'Exit the current game and return to the library?',
              '确定要退出当前游戏并返回媒体库吗？',
            ),
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 15),
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(112, 52),
              foregroundColor: colors.onSurface,
            ),
            onPressed: () => Navigator.pop(context, false),
            child: Text(_text('Cancel', '取消')),
          ),
          FilledButton(
            key: const Key('confirm-exit'),
            style: FilledButton.styleFrom(minimumSize: const Size(148, 52)),
            onPressed: () => Navigator.pop(context, true),
            child: Text(exit),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed == true) {
      await _closeGame();
    } else if (_textureId != null && !_paused) {
      _gameFocus.requestFocus();
    }
  }

  void _sendInput(_Input input, Map<String, Object> values) {
    if (_textureId == null || _paused) return;
    unawaited(
      _platform.invokeMethod<void>('input', {'type': input.value, ...values}),
    );
  }

  int? _virtualKey(LogicalKeyboardKey key) {
    final virtualKey = _virtualKeys[key];
    if (virtualKey != null) return virtualKey;

    final label = key.keyLabel.toUpperCase();
    if (label.length != 1) return null;
    final code = label.codeUnitAt(0);
    return (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5A)
        ? code
        : null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = _virtualKey(event.logicalKey);
    if (key == null || _frameSize == null || _paused) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (_heldKeys.remove(key)) _sendInput(_Input.keyUp, {'key': key});
    } else if (event is KeyDownEvent) {
      if (HardwareKeyboard.instance.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      if (_heldKeys.add(key)) _sendInput(_Input.keyDown, {'key': key});
    }
    return KeyEventResult.handled;
  }

  void _onFocusChanged(bool focused) {
    if (!focused) _releaseKeys();
  }

  void _releaseKeys() {
    for (final key in _heldKeys) {
      _sendInput(_Input.keyUp, {'key': key});
    }
    _heldKeys.clear();
  }

  Widget _gameView() {
    final size = _frameSize!;
    return AspectRatio(
      aspectRatio: size.aspectRatio,
      child: LayoutBuilder(
        builder: (context, constraints) {
          void sendPointer(_Input input, PointerEvent event, int button) {
            final local = event.localPosition;
            _sendInput(input, {
              'pointer': event.pointer,
              'x': (local.dx / constraints.maxWidth * size.width).clamp(
                0,
                size.width - 1,
              ),
              'y': (local.dy / constraints.maxHeight * size.height).clamp(
                0,
                size.height - 1,
              ),
              'button': button,
              if (event is PointerCancelEvent) 'cancelled': true,
              if (event is PointerScrollEvent) 'scroll': -event.scrollDelta.dy,
            });
          }

          void releasePointer(PointerEvent event) {
            final button = _pointerButtons.remove(event.pointer);
            if (button != null) sendPointer(_Input.up, event, button);
          }

          return Focus(
            focusNode: _gameFocus,
            autofocus: true,
            onKeyEvent: _onKey,
            onFocusChange: _onFocusChanged,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                _gameFocus.requestFocus();
                final button = (event.buttons & kSecondaryMouseButton) != 0
                    ? 1
                    : 0;
                _pointerButtons[event.pointer] = button;
                sendPointer(_Input.down, event, button);
              },
              onPointerUp: releasePointer,
              onPointerCancel: releasePointer,
              onPointerMove: (event) => sendPointer(_Input.move, event, 0),
              onPointerHover: (event) => sendPointer(_Input.move, event, 0),
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) {
                  sendPointer(_Input.scroll, event, 0);
                }
              },
              child: Texture(textureId: _textureId!),
            ),
          );
        },
      ),
    );
  }

  Widget _badge(IconData icon) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: colors.primary,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, size: 20, color: colors.onPrimary),
    );
  }

  Widget _launchPanel() {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Container(
          width: 400,
          padding: const EdgeInsets.fromLTRB(28, 28, 28, 24),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: colors.onSurface.withValues(alpha: 0.1)),
            boxShadow: const [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_opening || _textureId != null) ...[
                SizedBox(
                  width: 56,
                  height: 64,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox.square(
                        dimension: 56,
                        child: CircularProgressIndicator(
                          padding: const EdgeInsets.all(3),
                          strokeWidth: 3.5,
                          backgroundColor: colors.onSurface.withValues(
                            alpha: 0.08,
                          ),
                          semanticsLabel: _text(
                            'Launching visual novel...',
                            '正在启动视觉小说...',
                          ),
                        ),
                      ),
                      Icon(
                        Icons.refresh,
                        color: colors.onSurfaceVariant,
                        size: 20,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  _text('Launching visual novel...', '正在启动视觉小说...'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ] else ...[
                _badge(Icons.library_books_outlined),
                const SizedBox(height: 18),
                Text(
                  _text('Visual Novels', '视觉小说'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _message ??
                      _text(
                        'Choose an ONScripter or AliceSoft System 1–3 game folder.',
                        '选择 ONScripter 或 AliceSoft System 1–3 游戏文件夹。',
                      ),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  key: const Key('open-game'),
                  onPressed: _busy ? null : _chooseGame,
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: Text(_text('Open Game', '打开游戏')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _playbackControls() {
    final exit = _text('Return to Library', '返回媒体库');
    final pause = _paused ? _text('Resume', '继续') : _text('Pause', '暂停');
    return Material(
      color: const Color(0xDC1A1D23),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Colors.white12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const Key('exit-game'),
            color: Colors.white,
            tooltip: exit,
            onPressed: _busy ? null : _confirmExit,
            icon: const Icon(Icons.arrow_back, size: 20),
          ),
          IconButton(
            key: const Key('pause-game'),
            color: Colors.white,
            tooltip: pause,
            onPressed: _busy || _frameSize == null ? null : _togglePause,
            icon: Icon(_paused ? Icons.play_arrow : Icons.pause, size: 20),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasGame = _textureId != null;
    return Scaffold(
      backgroundColor: hasGame ? Colors.black : null,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (hasGame && _frameSize != null)
            Center(child: _gameView())
          else
            _launchPanel(),
          if (hasGame)
            Positioned(top: 12, left: 12, child: _playbackControls()),
        ],
      ),
    );
  }
}
