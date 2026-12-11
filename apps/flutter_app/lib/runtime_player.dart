import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'game_controls.dart';
import 'game_play_time.dart';
import 'majiro_game_cursor.dart';
import 'runtime_diagnostics.dart';
import 'runtime_overlay.dart';
import 'runtime_settings_form.dart';
import 'runtime_platform.dart';
import 'runtime_text_editor.dart';
import 'shell_model.dart';
import 'siglus_platform_dialogs.dart';
import 'softpal_editor.dart';
import 'xsystem_modifier_dialog.dart';

// Event values match engine_input_event_type_t in the shared engine API.
enum _Input {
  down(1),
  move(2),
  up(3),
  scroll(4),
  keyDown(5),
  keyUp(6),
  text(7);

  const _Input(this.value);
  final int value;
}

enum _RuntimeAspectMode { stretch, contain, native, cover }

class RuntimePlayerPage extends StatefulWidget {
  const RuntimePlayerPage({
    super.key,
    required this.game,
    required this.onStarted,
    required this.onFinished,
    this.diagnostics,
    this.savePlayTime,
    this.onPlayTimeSaveFailure,
    this.preferences = defaultPlaybackPreferences,
    this.scalingOverride,
    this.outputResolutionOverride,
    this.frameEnhancementOverride,
    this.appFrameEnhancement = FrameEnhancementSettings.off,
    this.pluginLoadMode = KiriKiriPluginLoadMode.core,
    this.controlLayout = GameControlLayout.standard,
  });

  final GameEntry game;
  final RuntimeDiagnostics? diagnostics;
  final PlaybackPreferences preferences;
  final GameScaling? scalingOverride;
  final GameOutputResolution? outputResolutionOverride;
  final FrameEnhancementSettings? frameEnhancementOverride;
  final FrameEnhancementSettings appFrameEnhancement;
  final KiriKiriPluginLoadMode pluginLoadMode;
  final GameControlLayout controlLayout;
  final VoidCallback onStarted;
  final ValueChanged<String?> onFinished;
  final Future<bool> Function(int seconds)? savePlayTime;
  final void Function(VoidCallback retry)? onPlayTimeSaveFailure;

  @override
  State<RuntimePlayerPage> createState() => _RuntimePlayerPageState();
}

class _RuntimePlayerPageState extends State<RuntimePlayerPage> {
  static const _platform = runtimeChannel;
  GameScaling? _gameFileScaling;

  GameScaling get _scaling =>
      (widget.scalingOverride ?? _gameFileScaling ?? widget.preferences.scaling)
          .availableMode;
  // The native engines reserve this range for direct-touch contacts.
  static const _touchPointerIdBase = 100000;
  // Match Godot's virtual mouse without sharing a direct-touch contact ID.
  static const _virtualPointerId = _touchPointerIdBase + 65535;
  static const _secondaryTouchWindow = Duration(milliseconds: 180);
  static const _secondaryTouchSlop = 4.0;
  static final _maxRuntimeScale = _runtimeScaleLimit();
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
  static final _majiroKeyNames = _buildMajiroKeyNames();

  static Map<String, LogicalKeyboardKey> _buildMajiroKeyNames() {
    final letterDigitOrFunction = RegExp(r'^(?:[a-z0-9]|f[1-9]|f1\d|f2[0-4])$');
    return {
      for (final key in LogicalKeyboardKey.knownLogicalKeys)
        if (letterDigitOrFunction.hasMatch(key.keyLabel.toLowerCase()))
          key.keyLabel.toLowerCase(): key,
      'backspace': LogicalKeyboardKey.backspace,
      'tab': LogicalKeyboardKey.tab,
      'enter': LogicalKeyboardKey.enter,
      'kp enter': LogicalKeyboardKey.numpadEnter,
      'escape': LogicalKeyboardKey.escape,
      'space': LogicalKeyboardKey.space,
      'pageup': LogicalKeyboardKey.pageUp,
      'pagedown': LogicalKeyboardKey.pageDown,
      'end': LogicalKeyboardKey.end,
      'home': LogicalKeyboardKey.home,
      'left': LogicalKeyboardKey.arrowLeft,
      'up': LogicalKeyboardKey.arrowUp,
      'right': LogicalKeyboardKey.arrowRight,
      'down': LogicalKeyboardKey.arrowDown,
      'insert': LogicalKeyboardKey.insert,
      'delete': LogicalKeyboardKey.delete,
      'pause': LogicalKeyboardKey.pause,
      'print': LogicalKeyboardKey.printScreen,
      'clear': LogicalKeyboardKey.clear,
      'menu': LogicalKeyboardKey.contextMenu,
      'help': LogicalKeyboardKey.help,
      'numlock': LogicalKeyboardKey.numLock,
      'scrolllock': LogicalKeyboardKey.scrollLock,
      'kp multiply': LogicalKeyboardKey.numpadMultiply,
      'kp divide': LogicalKeyboardKey.numpadDivide,
      'kp subtract': LogicalKeyboardKey.numpadSubtract,
      'kp period': LogicalKeyboardKey.numpadDecimal,
      'kp add': LogicalKeyboardKey.numpadAdd,
      for (var digit = 0; digit <= 9; digit++)
        'kp $digit': LogicalKeyboardKey(
          LogicalKeyboardKey.numpad0.keyId + digit,
        ),
      'exclam': LogicalKeyboardKey.exclamation,
      'quotedbl': LogicalKeyboardKey.quote,
      'numbersign': LogicalKeyboardKey.numberSign,
      'dollar': LogicalKeyboardKey.dollar,
      'percent': LogicalKeyboardKey.percent,
      'ampersand': LogicalKeyboardKey.ampersand,
      'apostrophe': LogicalKeyboardKey.quoteSingle,
      'parenleft': LogicalKeyboardKey.parenthesisLeft,
      'parenright': LogicalKeyboardKey.parenthesisRight,
      'asterisk': LogicalKeyboardKey.asterisk,
      'plus': LogicalKeyboardKey.add,
      'comma': LogicalKeyboardKey.comma,
      'minus': LogicalKeyboardKey.minus,
      'period': LogicalKeyboardKey.period,
      'slash': LogicalKeyboardKey.slash,
      'colon': LogicalKeyboardKey.colon,
      'semicolon': LogicalKeyboardKey.semicolon,
      'less': LogicalKeyboardKey.less,
      'equal': LogicalKeyboardKey.equal,
      'greater': LogicalKeyboardKey.greater,
      'question': LogicalKeyboardKey.question,
      'at': LogicalKeyboardKey.at,
      'bracketleft': LogicalKeyboardKey.bracketLeft,
      'backslash': LogicalKeyboardKey.backslash,
      'bracketright': LogicalKeyboardKey.bracketRight,
      'asciicircum': LogicalKeyboardKey.caret,
      'underscore': LogicalKeyboardKey.underscore,
      'quoteleft': LogicalKeyboardKey.backquote,
      'braceleft': LogicalKeyboardKey.braceLeft,
      'bar': LogicalKeyboardKey.bar,
      'braceright': LogicalKeyboardKey.braceRight,
      'asciitilde': LogicalKeyboardKey.tilde,
    };
  }

  final _gameFocus = FocusNode();
  final _gameViewport = GlobalKey();
  final _gameSurface = GlobalKey();
  final _gameEditor = GlobalKey<RuntimeTextEditorState>();
  late final _keys = HeldGameKeys(_sendKey);
  final _pointerContacts =
      <int, ({int nativeId, int button, Offset? tapOrigin})>{};
  final _secondaryTouchPointers = <int>{};
  final _virtualTouchIds = <int>{};
  final _virtualGesture = _VirtualPointerGesture();
  final _virtualPointer = ValueNotifier(const Offset(.5, .5));
  final _virtualButtons = <int>{};
  Offset? _lastVirtualPosition;
  Timer? _virtualWheelTimer;
  int? _virtualWheelDirection;
  ({PointerDownEvent event, VoidCallback send})? _pendingPrimaryTouch;
  Timer? _primaryTouchTimer;
  GamePlayTime? _playTime;
  Timer? _playCheckpoint;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = false;
  bool _closing = false;
  bool _cursorVisible = true;
  MajiroGameCursor? _majiroCursor;
  bool _majiroCursorFocused = true;

  int? _textureId;
  int? _session;
  (int, String)? _pendingFrameEnhancementStatus;
  (int, RuntimeTextInputState)? _pendingGameText;
  RuntimeTextInputState? _gameText;
  Timer? _reopenKeyboard;
  bool _confirmingExit = false;
  DialogRoute<bool>? _exitConfirmation;
  bool _typingText = false;
  bool _siglusControllerBlocked = false;
  final _pendingMajiroMenus = <int, String>{};
  String? _majiroMenuSource;
  final _majiroMenu = ValueNotifier<List<Map<Object?, Object?>>>(const []);
  final _majiroMenuController = MenuController();
  List<(SingleActivator, String)> _majiroShortcuts = const [];
  final _heldMajiroShortcuts = <PhysicalKeyboardKey>{};
  DialogRoute<Object?>? _platformRoute;
  StreamController<Uint8List?>? _formPreview;
  (int, int)? _pendingFormPreview;
  int _formPreviewRequestId = 0;
  Map<Object?, Object?>? _overlay;
  Map<String, String>? _softPalEditor;
  TextEditingController? _softPalName;
  FocusNode? _softPalFocus;
  bool _updatingSoftPalName = false;
  Size? _frameSize;
  Size? _presentedSize;
  ({int session, int width, int height})? _requestedViewport;
  ({int session, int width, int height})? _sentViewport;
  bool _viewportUpdateScheduled = false;
  _RuntimeAspectMode? _aspectMode;
  Size? _siglusWindowSize;
  bool _siglusPad = false;
  bool _busy = true;
  bool _paused = false;
  bool _showControls = false;
  bool _pointerMode = false;
  bool _functionKeysExpanded = false;
  bool _preparingSync = false;
  bool _cancellingLaunch = false;
  bool _showDiagnostics = false;
  int _issueMarkers = 0;
  final _launchClock = Stopwatch();
  int? _firstFrameMs;
  Map<String, String> _route = const {};

  String _text(String english, String chinese) =>
      Localizations.localeOf(context).languageCode == 'zh' ? chinese : english;

  void _record(
    String name, {
    bool failed = false,
    Map<String, Object?> data = const {},
  }) => widget.diagnostics?.record(
    'playback',
    name,
    failed: failed,
    data: {'requestedRuntime': widget.game.runtime, ..._route, ...data},
  );

  void _recordFrameEnhancementStatus(String status) => _record(
    status == 'active'
        ? 'frame_enhancement_active'
        : 'frame_enhancement_fallback',
  );

  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        if (!_foreground) {
          _resetPointerGestures();
          _keys.releaseAll();
        }
        if (_gameText != null || _pointerMode || _macosMajiroCursor) {
          setState(() {});
        }
        _updatePlayClock();
      },
    );
    if (widget.savePlayTime case final save?) {
      _playTime = GamePlayTime(
        save: save,
        onFailure: widget.onPlayTimeSaveFailure,
      );
    }
    _platform.setMethodCallHandler(_onNativeEvent);
    if (_desktopMajiroMenu) {
      // Route menu accelerators before the game view forwards raw keys.
      FocusManager.instance.addEarlyKeyEventHandler(_onMajiroShortcut);
    }
    unawaited(_openGame());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _resetPointerGestures();
    _virtualPointer.dispose();
    _keys.releaseAll();
    _reopenKeyboard?.cancel();
    _playCheckpoint?.cancel();
    _playTime?.pause();
    _platform.setMethodCallHandler(null);
    if (_desktopMajiroMenu) {
      FocusManager.instance.removeEarlyKeyEventHandler(_onMajiroShortcut);
    }
    _majiroMenu.dispose();
    _gameFocus.dispose();
    _softPalName?.dispose();
    _softPalFocus?.dispose();
    super.dispose();
  }

  Future<Object?> _onNativeEvent(MethodCall call) async {
    if (!mounted) return null;
    switch (call.method) {
      case 'saveSyncPreparing':
        if (_textureId == null) {
          _record('sync_preparing');
          setState(() => _preparingSync = true);
        }
      case 'frameEnhancementStatus':
        if (call.arguments
            case {'session': final int session, 'status': final String status}
            when !_closing &&
                !_cancellingLaunch &&
                (status == 'active' || status == 'fallback')) {
          if (session == _session) {
            _recordFrameEnhancementStatus(status);
          } else if (_session == null && _busy) {
            _pendingFrameEnhancementStatus = (session, status);
          }
        }
      case 'frameSize':
        if (_cancellingLaunch) return null;
        final firstFrame = _frameSize == null;
        final size = call.arguments as Map<Object?, Object?>;
        final frameSize = Size(
          (size['width'] as num).toDouble(),
          (size['height'] as num).toDouble(),
        );
        final presented = Size(
          (size['outputWidth'] as num?)?.toDouble() ?? frameSize.width,
          (size['outputHeight'] as num?)?.toDouble() ?? frameSize.height,
        );
        final sourceChanged = frameSize != _frameSize;
        if (!sourceChanged && presented == _presentedSize) return null;
        if (sourceChanged) _resetPointerGestures();
        setState(() {
          _frameSize = frameSize;
          _presentedSize = presented;
        });
        if (sourceChanged &&
            _platformRoute == null &&
            _softPalEditor == null &&
            !_gameEditorActive) {
          _gameFocus.requestFocus();
        }
        if (firstFrame) {
          _launchClock.stop();
          _firstFrameMs = _launchClock.elapsedMilliseconds;
        }
        _record(
          firstFrame
              ? 'first_frame'
              : sourceChanged
              ? 'frame_resized'
              : 'output_resized',
          data: {
            'width': size['width'],
            'height': size['height'],
            if (size['outputWidth'] case final num width
                when width != size['width'])
              'outputWidth': width,
            if (size['outputHeight'] case final num height
                when height != size['height'])
              'outputHeight': height,
            if (firstFrame) 'elapsedMs': _firstFrameMs,
          },
        );
        if (firstFrame) {
          widget.onStarted();
          _updatePlayClock();
          if (_playTime case final time?) {
            _playCheckpoint = Timer.periodic(
              const Duration(seconds: 30),
              (_) => time.checkpoint(),
            );
          }
        }
      case 'ended':
        final reply = call.arguments;
        final terminal = reply is Map<Object?, Object?> ? reply : null;
        if (terminal != null &&
            (_session == null ||
                terminal['session'] != _session ||
                _closing ||
                _cancellingLaunch)) {
          return null;
        }
        final openAlert = terminal?['keepKirikiriAlert'] == true
            ? _platformRoute
            : null;
        _resetPointerGestures();
        _dismissExitConfirmation();
        if (openAlert == null) _dismissPlatformPrompt();
        if (terminal == null) {
          _closing = true;
        } else {
          setState(() => _closing = true);
        }
        _updatePlayClock();
        final message =
            (terminal == null ? reply : terminal['message']) as String?;
        if (message == null) {
          _record('exited');
        } else if (_firstFrameMs == null) {
          _record(
            'launch_failed',
            failed: true,
            data: {
              'code': 'no_first_frame',
              'elapsedMs': _launchClock.elapsedMilliseconds,
            },
          );
        } else {
          _record(
            'session_failed',
            failed: true,
            data: {'code': 'runtime_player'},
          );
        }
        if (openAlert != null) await openAlert.popped;
        if (terminal != null) {
          await _showKirikiriAlerts(terminal['kirikiriAlerts']);
        }
        if (mounted) widget.onFinished(message);
      case 'textInput':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          return _requestTextInput(request);
        }
      case 'runtimeDialog':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          return _requestRuntimeDialog(request['argument'] as String);
        }
      case 'runtimePopupMenu':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          final entries = request['entries'] as List<Object?>;
          return _showPlatformPrompt<String>(
            (_) => SimpleDialog(
              children: [
                for (final entry in entries)
                  _runtimeMenuEntry(entry as Map<Object?, Object?>),
              ],
            ),
          );
        }
      case 'majiroWindowMenu':
        final request = call.arguments;
        if (request is Map<Object?, Object?> &&
            request['session'] is int &&
            request['argument'] is String &&
            !_cancellingLaunch &&
            !_closing) {
          final session = request['session'] as int;
          final source = request['argument'] as String;
          if (_session == null && _busy) {
            // A game's initial menu can arrive before open returns its session.
            _pendingMajiroMenus[session] = source;
          } else if (session == _session) {
            _updateMajiroMenu(source);
          }
        }
      case 'gameTextInputState':
        final data = call.arguments;
        if (data is Map<Object?, Object?> &&
            data['session'] is int &&
            !_closing &&
            !_cancellingLaunch) {
          final session = data['session'] as int;
          if (RuntimeTextInputState.decode(data) case final state?) {
            if (_session == null && _busy) {
              _pendingGameText = (session, state);
            } else if (session == _session) {
              _setGameText(state);
            }
          }
        }
      case 'runtimePlatformDialog':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          return _requestRuntimePlatformDialog(
            request['argument'] as String,
            authoredTextButtons: request['authoredTextButtons'] == true,
          );
        }
      case 'softPalNameEditor':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          _updateSoftPalEditor(
            (request['fields'] as Map).cast<String, String>(),
          );
        }
      case 'softPalStandDialog':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          final fields = (request['fields'] as Map).cast<String, String>();
          final prompt = SoftPalStandDialog(
            fields: fields,
            title: _text('Stand Text Editor', '立绘文本编辑'),
            nameLabel: _text('Name', '名称'),
            textLabel: _text('Dialogue', '对白'),
            cancel: _text('Cancel', '取消'),
            confirm: _text('OK', '确定'),
          );
          return _showPlatformPrompt<String>((_) => prompt);
        }
      case 'runtimeForm':
        final request = call.arguments as Map<Object?, Object?>;
        if (_acceptsDisplayEvent(request)) {
          return _showRuntimeForm(request['argument'] as String);
        }
      case 'runtimeFormPreview':
        final reply = call.arguments;
        if (reply is Map<Object?, Object?> &&
            _acceptsDisplayEvent(reply) &&
            _platformRoute?.isCurrent == true &&
            _pendingFormPreview == (reply['slot'], reply['requestId'])) {
          _pendingFormPreview = null;
          _formPreview?.add(_decodeFormPreview(reply['png']));
        }
      case 'exhibitDisplaySettings':
        final request = call.arguments;
        if (request is Map<Object?, Object?> &&
            _acceptsDisplayEvent(request) &&
            _platformRoute == null) {
          return _showExhibitDisplaySettings();
        }
      case 'exhibitScreenshotFailed':
        final request = call.arguments;
        if (request is Map<Object?, Object?> && _acceptsDisplayEvent(request)) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              content: Text(
                _text('Could not save the game screenshot.', '无法保存游戏截图。'),
              ),
            ),
          );
        }
      case 'runtimeMessage':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          return _showRuntimeMessage(
            request['title'] as String,
            request['message'] as String,
            request['buttons'] as int,
          );
        }
      case 'choices':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          return _requestChoice((request['options'] as List).cast<String>());
        }
      case 'cursorVisibility':
        final request = call.arguments as Map<Object?, Object?>;
        if (_session != null && request['session'] == _session && !_closing) {
          setState(() => _cursorVisible = request['visible'] != false);
        }
      case 'majiroCursorImage':
        final request = call.arguments;
        if (_macosMajiroCursor &&
            request is Map<Object?, Object?> &&
            _acceptsDisplayEvent(request)) {
          if (request['revision'] case final int revision
              when revision > (_majiroCursor?.revision ?? 0)) {
            setState(() {
              _majiroCursor = MajiroGameCursor(_session!, revision);
              _majiroCursorFocused = request['focused'] != false;
            });
          }
        }
      case 'majiroCursorFocus':
        final request = call.arguments;
        if (_macosMajiroCursor &&
            request is Map<Object?, Object?> &&
            _acceptsDisplayEvent(request) &&
            request['focused'] is bool &&
            request['focused'] != _majiroCursorFocused) {
          setState(() => _majiroCursorFocused = request['focused'] as bool);
        }
      case 'runtimeAspectMode':
        final request = call.arguments;
        if (request is Map<Object?, Object?> && _acceptsDisplayEvent(request)) {
          final mode = switch (request['mode']) {
            'stretch' => _RuntimeAspectMode.stretch,
            'contain' => _RuntimeAspectMode.contain,
            'native' => _RuntimeAspectMode.native,
            'cover' => _RuntimeAspectMode.cover,
            _ => null,
          };
          if (mode != null && _aspectMode != mode) {
            _resetPointerGestures();
            setState(() => _aspectMode = mode);
          }
        }
      case 'siglusWindow':
        final request = call.arguments;
        if (request is Map<Object?, Object?> && _acceptsDisplayEvent(request)) {
          final width = request['width'];
          final height = request['height'];
          setState(() {
            _siglusPad = true;
            _aspectMode = _RuntimeAspectMode.contain;
            _siglusWindowSize =
                request['fullscreen'] != true &&
                    width is int &&
                    width > 0 &&
                    height is int &&
                    height > 0
                ? Size(width.toDouble(), height.toDouble())
                : null;
          });
        }
      case 'siglusShare':
        final request = call.arguments;
        if (request is Map<Object?, Object?> && _acceptsDisplayEvent(request)) {
          final previewId = request['previewId'];
          return _showPlatformPrompt<Map<String, Object>>(
            (_) => SiglusShareDialog(
              text: request['text'] as String? ?? '',
              preview: request['preview'] as Uint8List?,
              onSaveScreenshot: previewId is String
                  ? () => _platform.invokeMethod<bool>('siglusSavePreview', {
                      'session': request['session'],
                      'previewId': previewId,
                    })
                  : null,
            ),
          );
        }
      case 'siglusBindings':
        final request = call.arguments;
        if (request is Map<Object?, Object?> && _acceptsDisplayEvent(request)) {
          final bindings = (request['bindings'] as List).cast<int>();
          if (bindings.length != 32) return null;
          return _showPlatformPrompt<List<int>>(
            (_) => SiglusBindingsDialog(
              bindings: bindings,
              devices: (request['devices'] as List).cast<String>(),
            ),
          );
        }
      case 'runtimePanPosition':
        final request = call.arguments;
        if (request is Map<Object?, Object?>) return _panPosition(request);
      case 'runtimeCursorWarp':
        final request = call.arguments;
        if (request is Map<Object?, Object?>) {
          return _cursorWarpPosition(request);
        }
      case 'runtimeOverlay':
        final overlay = call.arguments as Map<Object?, Object?>;
        if (_session != null && overlay['session'] == _session && !_closing) {
          setState(() => _overlay = overlay);
        }
    }
    return null;
  }

  bool _acceptsDisplayEvent(Map<Object?, Object?> request) =>
      _session != null &&
      request['session'] == _session &&
      !_cancellingLaunch &&
      !_closing;

  bool get _touchPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  void _syncSiglusControllerBlock() {
    final session = _session;
    final isSiglus = defaultTargetPlatform == TargetPlatform.android
        ? _route['runtime'] == 'siglus'
        : _siglusPad;
    if (kIsWeb ||
        !const {
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.macOS,
        }.contains(defaultTargetPlatform) ||
        !isSiglus ||
        session == null) {
      return;
    }
    final blocked =
        _platformRoute != null || _confirmingExit || _typingText || _closing;
    if (_siglusControllerBlocked == blocked) return;
    _siglusControllerBlocked = blocked;
    unawaited(
      _platform.invokeMethod<void>('siglusControllerBlock', {
        'session': session,
        'blocked': blocked,
      }),
    );
  }

  bool get _desktopMajiroMenu =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  bool get _macosMajiroCursor =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.macOS &&
      (_route['runtime'] ?? widget.game.runtime) == 'majiro';

  MouseCursor _gameSurfaceCursor(BuildContext context) {
    if (_macosMajiroCursor) {
      if (!_foreground ||
          !_majiroCursorFocused ||
          _paused ||
          _busy ||
          _closing ||
          _confirmingExit ||
          _platformRoute != null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return MouseCursor.defer;
      }
      final cursor = _majiroCursor;
      if (_cursorVisible && cursor != null) return cursor;
    }
    return _cursorVisible || _paused
        ? MouseCursor.defer
        : SystemMouseCursors.none;
  }

  bool get _gameEditorActive =>
      _foreground &&
      !_closing &&
      !_busy &&
      !_paused &&
      !_confirmingExit &&
      _platformRoute == null &&
      _gameText?.hasAttention == true &&
      (_touchPlatform || _gameText?.imeActive == true);

  void _setGameText(RuntimeTextInputState state) {
    if (state.revision < (_gameText?.revision ?? 0)) return;
    final wasEditing = _gameEditorActive;
    setState(() => _gameText = state);
    if (wasEditing && !_gameEditorActive && _platformRoute == null) {
      _gameFocus.requestFocus();
    }
  }

  Future<RuntimeTextInputState?> _applyGameText(
    Map<String, Object> edit,
  ) async {
    if (!_gameEditorActive || _session == null) return null;
    try {
      final reply = await _platform.invokeMapMethod<Object?, Object?>(
        'gameTextInputEdit',
        {'session': _session, ...edit},
      );
      return reply == null ? null : RuntimeTextInputState.decode(reply);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  void _resumeKeyboardAfterTap() {
    if (!_touchPlatform ||
        !_gameEditorActive ||
        View.of(context).viewInsets.bottom != 0) {
      return;
    }
    _reopenKeyboard?.cancel();
    _reopenKeyboard = Timer(const Duration(milliseconds: 65), () {
      if (mounted && _gameEditorActive) {
        _gameEditor.currentState?.showKeyboard();
      }
    });
  }

  Map<String, double>? _panPosition(Map<Object?, Object?> request) {
    final frame = _frameSize;
    final surface = _gameSurface.currentContext?.findRenderObject();
    final x = request['x'];
    final y = request['y'];
    if (!_canUseGameSurface(request) ||
        _busy ||
        _confirmingExit ||
        _typingText ||
        frame == null ||
        surface is! RenderBox ||
        !surface.hasSize ||
        x is! num ||
        y is! num ||
        !x.isFinite ||
        !y.isFinite) {
      return null;
    }
    final point = Offset(x.toDouble(), y.toDouble());
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hit, point, View.of(context).viewId);
    if (!hit.path.any((entry) => entry.target == surface)) return null;
    final local = surface.globalToLocal(point);
    return {
      'x': (local.dx / surface.size.width * frame.width).clamp(
        0,
        frame.width - 1,
      ),
      'y': (local.dy / surface.size.height * frame.height).clamp(
        0,
        frame.height - 1,
      ),
    };
  }

  bool _canUseGameSurface(Map<Object?, Object?> request) =>
      _acceptsDisplayEvent(request) &&
      _textureId != null &&
      _foreground &&
      !_paused &&
      _platformRoute == null &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<Map<String, double>?> _cursorWarpPosition(
    Map<Object?, Object?> request,
  ) async {
    final u = request['u'];
    final v = request['v'];
    if (!_canUseGameSurface(request) ||
        u is! num ||
        v is! num ||
        !u.isFinite ||
        !v.isFinite ||
        u < 0 ||
        u >= 1 ||
        v < 0 ||
        v >= 1) {
      return null;
    }
    // An aspect or size request from the same tick can change the texture's
    // rectangle before the cursor request is applied.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_canUseGameSurface(request)) return null;
    final surface = _gameSurface.currentContext?.findRenderObject();
    final viewport = _gameViewport.currentContext?.findRenderObject();
    if (surface is! RenderBox ||
        viewport is! RenderBox ||
        !surface.hasSize ||
        !viewport.hasSize) {
      return null;
    }
    final point = surface.localToGlobal(
      Offset(surface.size.width * u, surface.size.height * v),
    );
    final view = View.of(context);
    final viewSize = view.physicalSize / view.devicePixelRatio;
    if (!(Offset.zero & viewSize).contains(point) ||
        !(Offset.zero & viewport.size).contains(
          viewport.globalToLocal(point),
        )) {
      return null;
    }
    return {
      'x': point.dx,
      'y': point.dy,
      'viewWidth': viewSize.width,
      'viewHeight': viewSize.height,
    };
  }

  String _runtimeMenuLabel(String text) => text
      .split('\t')
      .first
      .replaceAll(RegExp(r'\(&.\)'), '')
      .replaceAll('&&', '&');

  Widget _runtimeMenuEntry(Map<Object?, Object?> entry) {
    final label = _runtimeMenuLabel(entry['label'] as String? ?? '');
    if (label.isEmpty) return const Divider();
    final enabled = entry['enabled'] != false;
    if (entry['children'] case final List<Object?> children) {
      return ExpansionTile(
        enabled: enabled,
        title: Text(label),
        childrenPadding: const EdgeInsetsDirectional.only(start: 16),
        children: [
          for (final child in children.whereType<Map<Object?, Object?>>())
            _runtimeMenuEntry(child),
        ],
      );
    }
    final command = entry['id'];
    final checked = entry['checked'] == true;
    return Builder(
      builder: (context) => Semantics(
        checked: checked ? true : null,
        child: ListTile(
          title: Text(label),
          trailing: checked ? const Icon(Icons.check) : null,
          enabled: enabled,
          onTap: enabled && command is String
              ? () => Navigator.of(context).pop(command)
              : null,
        ),
      ),
    );
  }

  void _updateMajiroMenu(String source) {
    if (_majiroMenuSource == source) return;
    try {
      final entries = jsonDecode(source);
      if (entries is! List) return;
      final menu = entries.whereType<Map<Object?, Object?>>().toList();
      setState(() {
        _majiroMenuSource = source;
        _majiroShortcuts = _desktopMajiroMenu
            ? _majiroMenuShortcuts(menu).toList()
            : const [];
        _majiroMenu.value = menu;
      });
    } on FormatException {
      return;
    }
  }

  SingleActivator? _majiroShortcut(String label) {
    final separator = label.indexOf('\t');
    if (separator <= 0) return null;
    final parts = label.substring(separator + 1).toLowerCase().split('+');
    final key = _majiroKeyNames[parts.removeLast()];
    if (key == null) return null;
    // Match Godot's platform-specific modifier names. Extra prefixes are
    // ignored, but the trailing key must be a recognized key name.
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final meta = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => 'command',
      TargetPlatform.windows => 'windows',
      _ => 'meta',
    };
    return SingleActivator(
      key,
      control: parts.contains('ctrl'),
      shift: parts.contains('shift'),
      alt: parts.contains(mac ? 'option' : 'alt'),
      meta: parts.contains(meta),
      includeRepeats: false,
    );
  }

  Iterable<(SingleActivator, String)> _majiroMenuShortcuts(
    List<Object?> entries, {
    bool nested = false,
  }) sync* {
    for (final entry in entries.whereType<Map<Object?, Object?>>()) {
      final label = entry['label'];
      if (label is! String || label.isEmpty) continue;
      if (entry['children'] case final List<Object?> children) {
        yield* _majiroMenuShortcuts(children, nested: true);
      } else if (entry['id'] case final String command
          when nested && entry['enabled'] != false && command.isNotEmpty) {
        if (_majiroShortcut(label) case final shortcut?) {
          yield (shortcut, command);
        }
      }
    }
  }

  KeyEventResult _onMajiroShortcut(KeyEvent event) {
    if ((event is KeyUpEvent &&
            _heldMajiroShortcuts.remove(event.physicalKey)) ||
        (event is KeyRepeatEvent &&
            _heldMajiroShortcuts.contains(event.physicalKey))) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent ||
        event.synthesized ||
        _majiroShortcuts.isEmpty ||
        _session == null ||
        _frameSize == null ||
        !_foreground ||
        _busy ||
        _closing ||
        _paused ||
        _confirmingExit ||
        _platformRoute != null ||
        ModalRoute.isCurrentOf(context) == false) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    for (final (shortcut, command) in _majiroShortcuts) {
      if (shortcut.accepts(event, keyboard)) {
        _heldMajiroShortcuts.add(event.physicalKey);
        if (_majiroMenuController.isOpen) _majiroMenuController.close();
        unawaited(_sendMajiroMenuCommand(command));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  List<Widget> _majiroMenuItems(
    List<Map<Object?, Object?>> entries, {
    bool nested = false,
  }) => [
    for (final entry in entries)
      if (entry['label'] case final String text)
        _majiroMenuItem(entry, text, nested: nested),
  ];

  Widget _majiroMenuItem(
    Map<Object?, Object?> entry,
    String text, {
    required bool nested,
  }) {
    if (text.isEmpty) return const Divider(height: 8);
    final label = _runtimeMenuLabel(text);
    if (entry['children'] case final List<Object?> children) {
      final items = _majiroMenuItems(
        children.whereType<Map<Object?, Object?>>().toList(),
        nested: true,
      );
      return SubmenuButton(menuChildren: items, child: Text(label));
    }
    final command = entry['id'];
    return MenuItemButton(
      leadingIcon: entry['checked'] == true ? const Icon(Icons.check) : null,
      shortcut: nested && _desktopMajiroMenu ? _majiroShortcut(text) : null,
      onPressed: entry['enabled'] != false && command is String
          ? () => unawaited(_sendMajiroMenuCommand(command))
          : null,
      child: Text(label),
    );
  }

  Future<void> _openMajiroMenu() async {
    final session = _session;
    final command = await _showPlatformPrompt<String>(
      (context) => ValueListenableBuilder(
        valueListenable: _majiroMenu,
        builder: (context, entries, _) => SimpleDialog(
          title: Text(_text('Game menu', '游戏菜单')),
          children: [
            for (final entry in entries) _runtimeMenuEntry(entry),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context),
              child: Text(_text('Close', '关闭')),
            ),
          ],
        ),
      ),
    );
    if (mounted && _session == session && command != null) {
      await _sendMajiroMenuCommand(command);
    }
  }

  Widget _majiroMenuButton() {
    Widget button(VoidCallback onPressed) => IconButton(
      key: const Key('majiro-game-menu'),
      color: Colors.white,
      tooltip: _text('Game menu', '游戏菜单'),
      onPressed: _busy || _paused || _frameSize == null ? null : onPressed,
      icon: const Icon(Icons.menu, size: 20),
    );

    if (_touchPlatform) return button(_openMajiroMenu);
    return MenuAnchor(
      controller: _majiroMenuController,
      menuChildren: _majiroMenuItems(_majiroMenu.value),
      builder: (context, controller, child) => button(() {
        if (controller.isOpen) {
          controller.close();
        } else {
          controller.open();
        }
      }),
    );
  }

  Future<void> _sendMajiroMenuCommand(String command) async {
    if (_session == null || _closing || _paused || _platformRoute != null) {
      return;
    }
    _gameFocus.requestFocus();
    try {
      await _platform.invokeMethod<void>('majiroWindowCommand', {
        'session': _session,
        'command': command,
      });
    } on PlatformException catch (error) {
      if (mounted && !_closing) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              error.message ??
                  _text('Could not run the game command.', '无法执行游戏命令。'),
            ),
          ),
        );
      }
    }
  }

  void _dismissPlatformPrompt() {
    _pendingFormPreview = null;
    final route = _platformRoute;
    _platformRoute = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  Future<String?> _showRuntimeForm(String argument) async {
    final preview = StreamController<Uint8List?>.broadcast();
    final form = runtimeSettingsForm(
      argument,
      slotPreview: preview.stream,
      onSlotPreview: (slot) => _requestFormPreview(slot, preview),
    );
    if (form == null) {
      await preview.close();
      return null;
    }
    _formPreview = preview;
    try {
      return await _showPlatformPrompt<String>((_) => form);
    } finally {
      if (identical(_formPreview, preview)) {
        _formPreview = null;
        _pendingFormPreview = null;
      }
      await preview.close();
    }
  }

  Future<void> _requestFormPreview(
    int? slot,
    StreamController<Uint8List?> preview,
  ) async {
    if (!identical(_formPreview, preview) ||
        _session == null ||
        _closing ||
        _platformRoute?.isCurrent != true) {
      return;
    }
    _pendingFormPreview = null;
    preview.add(null);
    if (slot == null) return;
    final requestId = ++_formPreviewRequestId;
    _pendingFormPreview = (slot, requestId);
    try {
      await _platform.invokeMethod<void>('runtimeFormPreview', {
        'session': _session,
        'slot': slot,
        'requestId': requestId,
      });
    } on PlatformException {
      if (_pendingFormPreview == (slot, requestId)) _pendingFormPreview = null;
    } on MissingPluginException {
      if (_pendingFormPreview == (slot, requestId)) _pendingFormPreview = null;
    }
  }

  Uint8List? _decodeFormPreview(Object? value) {
    if (value is! String || value.isEmpty || value.length.isOdd) return null;
    final bytes = Uint8List(value.length ~/ 2);
    for (var index = 0; index < bytes.length; index++) {
      final offset = index * 2;
      final byte = int.tryParse(value.substring(offset, offset + 2), radix: 16);
      if (byte == null || byte < 0) return null;
      bytes[index] = byte;
    }
    return bytes;
  }

  Future<String?> _showExhibitDisplaySettings() {
    final labels = {
      _RuntimeAspectMode.contain: _text('Fit', '保持比例'),
      _RuntimeAspectMode.native: _text('Original size', '原始大小'),
      _RuntimeAspectMode.cover: _text('Fill and crop', '填满并裁剪'),
      _RuntimeAspectMode.stretch: _text('Stretch', '拉伸'),
    };
    final selected = _aspectMode ?? _RuntimeAspectMode.contain;
    return _showPlatformPrompt<String>(
      (context) => SimpleDialog(
        title: Text(_text('Display settings', '显示设置')),
        children: [
          for (final MapEntry(:key, :value) in labels.entries)
            Semantics(
              selected: key == selected,
              child: SimpleDialogOption(
                onPressed: () => Navigator.pop(context, key.name),
                child: Row(
                  children: [
                    Expanded(child: Text(value)),
                    if (key == selected) const Icon(Icons.check, size: 20),
                  ],
                ),
              ),
            ),
          const Divider(),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'shortcuts'),
            child: Text(_text('Keyboard shortcuts', '快捷键配置')),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: Text(_text('Close', '关闭')),
          ),
        ],
      ),
    );
  }

  Future<T?> _showPlatformPrompt<T>(
    WidgetBuilder builder, {
    bool barrierDismissible = true,
  }) async {
    _resetPointerGestures();
    _dismissPlatformPrompt();
    _keys.releaseAll();
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
    );
    _platformRoute = route;
    _syncSiglusControllerBlock();
    if (_gameText != null || _pointerMode || _macosMajiroCursor) {
      setState(() {});
    }
    final response = await navigator.push(route);
    if (_platformRoute == route) {
      _platformRoute = null;
      if (mounted && !_closing) {
        _syncSiglusControllerBlock();
        if (_gameText != null || _pointerMode || _macosMajiroCursor) {
          setState(() {});
        }
        if (!_gameEditorActive) {
          (_softPalEditor == null ? _gameFocus : _softPalFocus)?.requestFocus();
        }
      }
    }
    return response;
  }

  void _updateSoftPalEditor(Map<String, String> fields) {
    final operation = fields['operation'];
    if (operation == '3') {
      setState(() => _softPalEditor = null);
      _gameFocus.requestFocus();
      return;
    }
    if (operation != '1' && _softPalEditor == null) return;
    _softPalName ??= TextEditingController()..addListener(_sendSoftPalName);
    _softPalFocus ??= FocusNode(
      onKeyEvent: (node, event) {
        final value = _softPalName!.value;
        if (value.composing.isValid && !value.composing.isCollapsed) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.escape) {
          return _onKey(node, event);
        }
        return KeyEventResult.ignored;
      },
    );
    setState(() => _softPalEditor = fields);
    if (operation == '1' || operation == '5') {
      _updatingSoftPalName = true;
      _softPalName!.value = TextEditingValue(
        text: limitSoftPalName(fields['text'] ?? '', _softPalNameLimit),
        selection: const TextSelection.collapsed(offset: 0),
      );
      _updatingSoftPalName = false;
    }
    if (operation == '1') {
      _keys.releaseAll();
      _softPalFocus!.requestFocus();
    }
  }

  int get _softPalNameLimit =>
      (int.tryParse(_softPalEditor?['limit'] ?? '') ?? 32).clamp(1, 32);

  void _sendSoftPalName() {
    if (_updatingSoftPalName || _softPalEditor == null || _closing) return;
    final value = _softPalName!.value;
    final text = limitSoftPalName(value.text, _softPalNameLimit);
    final offset = value.selection.extentOffset.clamp(0, text.length);
    final caret = text.substring(0, offset).runes.length;
    final composing = value.composing.isValid && !value.composing.isCollapsed;
    unawaited(
      _platform.invokeMethod<void>('softPalNameChanged', {
        'session': _session,
        'argument':
            'text=${Uri.encodeComponent(text)}&caret=$caret'
            '&composing=${composing ? 1 : 0}',
      }),
    );
  }

  Widget _softPalNameField(
    Map<String, String> fields,
    Size canvas,
    BoxConstraints constraints,
  ) {
    final scaleX = constraints.maxWidth / canvas.width;
    final scaleY = constraints.maxHeight / canvas.height;
    int field(String key, int fallback) =>
        int.tryParse(fields[key] ?? '') ?? fallback;
    return Positioned(
      left: field('x', 0) * scaleX,
      top: field('y', 0) * scaleY,
      width: field('width', 1).clamp(1, 8192) * scaleX,
      height: field('height', 1).clamp(1, 8192) * scaleY,
      child: Material(
        color: Colors.white,
        child: TextField(
          key: const Key('softpal-name-editor'),
          controller: _softPalName,
          focusNode: _softPalFocus,
          enabled: !_paused,
          cursorColor: Colors.black,
          style: TextStyle(
            color: Colors.black,
            fontSize: field('font_size', 24).clamp(1, 512) * scaleY,
          ),
          textAlignVertical: TextAlignVertical.center,
          decoration: const InputDecoration(
            isCollapsed: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(horizontal: 2),
          ),
          inputFormatters: [
            TextInputFormatter.withFunction((before, after) {
              if (after.composing.isValid && !after.composing.isCollapsed) {
                return after;
              }
              final text = limitSoftPalName(after.text, _softPalNameLimit);
              return text == after.text
                  ? after
                  : TextEditingValue(
                      text: text,
                      selection: TextSelection.collapsed(
                        offset: after.selection.extentOffset.clamp(
                          0,
                          text.length,
                        ),
                      ),
                    );
            }),
          ],
        ),
      ),
    );
  }

  Future<String?> _requestTextInput(Map<Object?, Object?> request) async {
    final cancel = _text('Cancel', '取消');
    final confirm = _text('OK', '确定');
    final reply = await _showPlatformPrompt<(bool, String)>(
      (_) => _RuntimeTextPrompt(
        title: request['title'] as String,
        prompt: request['prompt'] as String,
        initial: request['initial'] as String,
        cancel: cancel,
        confirm: confirm,
      ),
    );
    return reply?.$2;
  }

  Future<bool?> _requestRuntimeDialog(String argument) {
    final Map<String, String> fields;
    try {
      fields = Uri.splitQueryString(argument);
    } on FormatException {
      return Future.value(false);
    }
    return _showRuntimeMessage(
      fields['title'] ?? '',
      fields['message'] ?? '',
      fields['yes_no'] == '1' ? 4 : 0,
    );
  }

  Future<String> _requestRuntimePlatformDialog(
    String argument, {
    required bool authoredTextButtons,
  }) async {
    final Map<String, String> fields;
    try {
      fields = Uri.splitQueryString(argument);
    } on FormatException {
      return 'result=0&text=';
    }
    final title = fields['title'] ?? '';
    final message = fields['message'] ?? '';
    final yesNo = fields['yes_no'] == '1';
    if (fields['text_field'] == '1') {
      final maximum = int.tryParse(fields['maximum_characters'] ?? '');
      final minimumInteger = int.tryParse(fields['minimum_integer'] ?? '');
      final maximumInteger = int.tryParse(fields['maximum_integer'] ?? '');
      final integerRange = minimumInteger != null && maximumInteger != null
          ? (minimumInteger, maximumInteger)
          : null;
      final prompt = _RuntimeTextPrompt(
        title: title,
        prompt: message,
        initial: fields['text'] ?? '',
        cancel: authoredTextButtons
            ? (yesNo ? _text('No', '否') : null)
            : _text('Cancel', '取消'),
        confirm: authoredTextButtons && yesNo
            ? _text('Yes', '是')
            : _text('OK', '确定'),
        replyWithTextOnCancel: authoredTextButtons,
        maxLength: maximum != null && maximum > 0 ? maximum : null,
        integerRange: integerRange,
      );
      final reply = await _showPlatformPrompt<(bool, String)>((_) => prompt);
      final result = reply?.$1 == true ? 1 : 0;
      return 'result=$result&text=${Uri.encodeComponent(reply?.$2 ?? '')}';
    }
    final buttons = <(int, String)>[];
    for (final entry in (fields['buttons'] ?? '').split('|')) {
      final separator = entry.indexOf(':');
      if (separator <= 0) continue;
      final id = int.tryParse(entry.substring(0, separator));
      final label = entry.substring(separator + 1);
      if (id != null && id > 0 && label.isNotEmpty) buttons.add((id, label));
    }
    if (buttons.isEmpty) {
      if (yesNo) {
        buttons.addAll([(1, _text('Yes', '是')), (0, _text('No', '否'))]);
      } else {
        buttons.add((1, _text('OK', '确定')));
      }
    }
    final response = await _showPlatformPrompt<int>(
      (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(message),
        actions: [
          for (final (id, label) in buttons)
            TextButton(
              onPressed: () => Navigator.pop(context, id),
              child: Text(label),
            ),
        ],
      ),
    );
    return 'result=${response ?? 0}&text=';
  }

  Future<bool?> _showRuntimeMessage(String title, String message, int buttons) {
    final ok = _text('OK', '确定');
    final cancel = _text('Cancel', '取消');
    final (confirm, decline) = switch (buttons) {
      1 => (ok, cancel),
      4 => (_text('Yes', '是'), _text('No', '否')),
      5 => (_text('Retry', '重试'), cancel),
      _ => (ok, null),
    };
    return _showPlatformPrompt<bool>(
      (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(message),
        actions: [
          if (decline != null)
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(decline),
            ),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
  }

  Future<void> _showKirikiriAlerts(Object? alerts) async {
    if (alerts is! List<Object?>) return;
    for (final alert in alerts) {
      if (!mounted || _cancellingLaunch) return;
      if (alert case {
        'title': final String title,
        'message': final String message,
      }) {
        await _showRuntimeMessage(title, message, 0);
      }
    }
  }

  Future<int?> _requestChoice(List<String> options) => _showPlatformPrompt<int>(
    (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        constraints: const BoxConstraints(maxWidth: 560),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < options.length; index++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: FilledButton(
                  autofocus: index == 0,
                  onPressed: () => Navigator.pop(context, index),
                  child: Text(
                    options[index],
                    style: const TextStyle(
                      fontFamily: RuntimeOverlayView.fontFamily,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
    barrierDismissible: false,
  );

  Future<void> _openGame() async {
    _launchClock.start();
    _record(
      'launch_requested',
      data: {
        'manualEntry':
            widget.game.directFile != null ||
            widget.game.startupScript.isNotEmpty ||
            widget.game.launchFile?.isNotEmpty == true,
        'scaling': widget.preferences.scaling.id,
      },
    );
    try {
      final result = await _platform.invokeMapMethod<String, Object?>('open', {
        ...widget.game.launchArguments,
        if (widget.scalingOverride case final scaling?)
          'gameScalingOverride': scaling.availableMode.id,
        'defaultGameScaling': widget.preferences.scaling.availableMode.id,
        if (supportsNativeGameOutputResolution)
          if (widget.outputResolutionOverride case final resolution?)
            'gameOutputResolutionOverride': resolution.id
          else if (widget.preferences.outputResolution !=
              GameOutputResolution.original)
            'defaultGameOutputResolution':
                widget.preferences.outputResolution.id,
        if (supportsNativeGameOutputResolution) ...{
          'frameEnhancement': ?widget.frameEnhancementOverride?.toJson(),
          if (widget.appFrameEnhancement != FrameEnhancementSettings.off)
            'appFrameEnhancement': widget.appFrameEnhancement.toJson(),
        },
        if (supportsKiriKiriPluginLoadMode)
          'pluginLoadMode': widget.pluginLoadMode.id,
        if (kIsWeb ||
            defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux)
          'runtime': widget.game.runtime,
      });
      if (!mounted || _cancellingLaunch) return;
      _route = RuntimeDiagnostics.route(result?['route']);
      final texture = result?['textureId'];
      if (texture is! int) {
        _dismissExitConfirmation();
        _record(
          'launch_failed',
          failed: true,
          data: {'code': 'invalid_texture'},
        );
        widget.onFinished(_text('Could not open the game.', '无法打开游戏。'));
        return;
      }
      _gameFileScaling = GameScaling.fromId(result?['gameFileScaling']);
      _record(
        _route.isEmpty ? 'session_opened' : 'route_resolved',
        data: {'scaling': _scaling.id},
      );
      if (result?['overlayFontPath'] case final String path) {
        unawaited(RuntimeOverlayView.loadFont(path));
      }
      _resetPointerGestures();
      setState(() {
        _session = result?['session'] as int?;
        _textureId = texture;
        if (result?['siglusPad'] == true) _siglusPad = true;
        _busy = false;
      });
      _syncSiglusControllerBlock();
      final initialMenu = _pendingMajiroMenus[_session];
      _pendingMajiroMenus.clear();
      if (initialMenu != null) _updateMajiroMenu(initialMenu);
      if (_pendingGameText case (final session, final state)) {
        _pendingGameText = null;
        if (session == _session) _setGameText(state);
      }
      if (_pendingFrameEnhancementStatus case (final session, final status)) {
        _pendingFrameEnhancementStatus = null;
        if (session == _session) {
          _recordFrameEnhancementStatus(status);
        }
      }
      if (result?['requiresPlatformReady'] == true) {
        await _platform.invokeMethod<void>('runtimePlatformReady', _session);
      }
    } on MissingPluginException {
      if (!mounted || _cancellingLaunch) return;
      _dismissExitConfirmation();
      _record(
        'launch_failed',
        failed: true,
        data: {'code': 'host_unavailable'},
      );
      widget.onFinished(_text('Game playback is unavailable.', '当前平台无法播放游戏。'));
    } on PlatformException catch (error) {
      if (!mounted || _cancellingLaunch) return;
      _dismissExitConfirmation();
      final details = error.details;
      _route = RuntimeDiagnostics.route(details);
      _record('launch_failed', failed: true, data: {'code': error.code});
      final runtime = runtimeDisplayName(
        _route['runtime'] ?? widget.game.runtime,
      );
      final message = switch ((_route['reason'], error.code)) {
        ('unsupported_game', _) => _text(
          'Could not identify this game’s engine. Check that the game files are complete and that Aether supports its engine.',
          '无法识别此游戏的引擎。请确认游戏文件完整，且 Aether 支持该引擎。',
        ),
        ('provider_missing', _) => _text(
          'This build does not include the $runtime runtime.',
          '当前版本未包含 $runtime 引擎。',
        ),
        (_, 'save_sync_busy') => _text(
          'Wait for the current save operation to finish.',
          '请等当前存档操作完成。',
        ),
        (_, 'save_sync_failed') =>
          error.message ??
              _text(
                'Could not sync this game’s iCloud saves.',
                '无法同步此游戏的 iCloud 存档。',
              ),
        _ => error.message ?? error.code,
      };
      if (details case {
        'kirikiriAlerts': final List<Object?> alerts,
      } when alerts.isNotEmpty) {
        setState(() => _closing = true);
        await _showKirikiriAlerts(alerts);
      }
      if (mounted && !_cancellingLaunch) widget.onFinished(message);
    }
  }

  Future<void> _cancelLaunch() async {
    if (_cancellingLaunch) return;
    setState(() => _cancellingLaunch = true);
    try {
      await _platform.invokeMethod<void>('close');
      if (mounted) {
        _record('launch_cancelled');
        widget.onFinished(null);
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _cancellingLaunch = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message ?? error.code)));
    }
  }

  Future<void> _closeGame() async {
    if (_busy || _textureId == null) return;
    _resetPointerGestures();
    _keys.releaseAll();
    _closing = true;
    _syncSiglusControllerBlock();
    _updatePlayClock();
    setState(() => _busy = true);
    try {
      await _platform.invokeMethod<void>('close');
      if (mounted) {
        _dismissPlatformPrompt();
        _record('exited');
        widget.onFinished(null);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        _record('close_failed', failed: true, data: {'code': error.code});
        _closing = false;
        _syncSiglusControllerBlock();
        _updatePlayClock();
        setState(() => _busy = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message ?? error.code)));
      }
    }
  }

  Future<void> _togglePause() async {
    if (_busy || _frameSize == null) return;
    final paused = !_paused;
    if (paused) {
      _resetPointerGestures();
      _keys.releaseAll();
    }
    setState(() => _busy = true);
    try {
      await _platform.invokeMethod<void>('setPaused', paused);
      if (mounted && _textureId != null) {
        _record(paused ? 'paused' : 'resumed');
        setState(() => _paused = paused);
        _updatePlayClock();
      }
      if (!paused) _gameFocus.requestFocus();
    } on PlatformException catch (error) {
      if (mounted) {
        _record('pause_failed', failed: true, data: {'code': error.code});
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message ?? error.code)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _updatePlayClock() {
    if (_frameSize != null && _foreground && !_paused && !_closing) {
      _playTime?.resume();
    } else {
      _playTime?.pause();
    }
  }

  void _dismissExitConfirmation() {
    final route = _exitConfirmation;
    _exitConfirmation = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  Future<void> _confirmExit({bool allowLaunching = false}) async {
    if (_closing ||
        _confirmingExit ||
        _cancellingLaunch ||
        (_textureId == null ? !allowLaunching : _busy)) {
      return;
    }
    _resetPointerGestures();
    _keys.releaseAll();
    final colors = _playerTheme(Theme.of(context).brightness).colorScheme;
    final exit = _text('Exit Game', '退出游戏');
    final cancel = _text('Cancel', '取消');
    final body = _text(
      'Exit the current game and return to the library?',
      '确定要退出当前游戏并返回媒体库吗？',
    );
    setState(() => _confirmingExit = true);
    _syncSiglusControllerBlock();
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<bool>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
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
            _badge(Icons.library_books_outlined, colors),
            const SizedBox(width: 14),
            Flexible(child: Text(exit)),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 82),
          child: Text(
            body,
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
            child: Text(cancel),
          ),
          FilledButton(
            key: const Key('confirm-exit'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(148, 52),
              foregroundColor: colors.onPrimary,
              backgroundColor: colors.primary,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(exit),
          ),
        ],
      ),
    );
    _exitConfirmation = route;
    final confirmed = await navigator.push(route);
    if (!mounted || _exitConfirmation != route) return;
    _exitConfirmation = null;
    setState(() => _confirmingExit = false);
    if (confirmed == true) {
      await (_textureId == null ? _cancelLaunch() : _closeGame());
    } else {
      _syncSiglusControllerBlock();
      if (_textureId != null && !_paused && !_gameEditorActive) {
        _gameFocus.requestFocus();
      }
    }
  }

  void _sendInput(_Input input, Map<String, Object> values) {
    if (_textureId == null || _paused) return;
    unawaited(
      _platform.invokeMethod<void>('input', {'type': input.value, ...values}),
    );
  }

  void _sendKey(int code, bool pressed, {bool repeat = false}) {
    final keyboard = HardwareKeyboard.instance;
    // Providers use the same modifier bits as the existing Godot host.
    final modifiers =
        (keyboard.isShiftPressed ? 0x01 : 0) |
        (keyboard.isAltPressed ? 0x02 : 0) |
        (keyboard.isControlPressed ? 0x04 : 0) |
        (repeat ? 0x80 : 0);
    _sendInput(pressed ? _Input.keyDown : _Input.keyUp, {
      'key': code,
      if (modifiers != 0) 'modifiers': modifiers,
    });
  }

  void _onPadKey(GamePadKey key, bool pressed) {
    if (_siglusPad) {
      final button = switch (key) {
        GamePadKey.enter => 0,
        GamePadKey.escape => 1,
        GamePadKey.space => 2,
        GamePadKey.backspace => 3,
        GamePadKey.up => 11,
        GamePadKey.down => 12,
        GamePadKey.left => 13,
        GamePadKey.right => 14,
      };
      unawaited(
        _platform.invokeMethod<void>('siglusPad', {
          'session': _session,
          'button': button,
          'down': pressed,
        }),
      );
      return;
    }
    _onPadInput(key, key.code, pressed);
  }

  void _onPadInput(Object source, int code, bool pressed) {
    if (pressed) {
      if (_foreground && !_busy && !_paused && _frameSize != null) {
        _keys.press(source, code);
      }
    } else {
      _keys.release(source);
    }
  }

  void _toggleControls() {
    if (_showControls) {
      _releaseVirtualPointer();
      _keys.releaseAll();
      if (_siglusPad) {
        unawaited(
          _platform.invokeMethod<void>('siglusPad', {'session': _session}),
        );
      }
    }
    setState(() {
      _showControls = !_showControls;
      if (!_showControls) _functionKeysExpanded = false;
    });
    _gameFocus.requestFocus();
  }

  bool get _virtualPointerActive =>
      _touchPlatform &&
      widget.preferences.touchControls &&
      _showControls &&
      _pointerMode &&
      _canSendPendingTouch;

  void _togglePointerMode() {
    _resetPointerGestures();
    setState(() => _pointerMode = !_pointerMode);
    if (!_gameEditorActive) _gameFocus.requestFocus();
  }

  void _sendVirtualPointer(
    _Input kind,
    Offset at, {
    int button = 0,
    Offset? delta,
    int? scroll,
    bool cancelled = false,
  }) => _sendInput(kind, {
    'pointer': _virtualPointerId,
    'x': at.dx,
    'y': at.dy,
    'button': button,
    if (kind == _Input.down || kind == _Input.up)
      'modifiers': 1 << (button + 3),
    if (delta != null) ...{'deltaX': delta.dx, 'deltaY': delta.dy},
    'scroll': ?scroll,
    if (cancelled) 'cancelled': true,
  });

  static Offset _clampPointer(Offset at, Rect bounds) => Offset(
    at.dx.clamp(bounds.left, bounds.right),
    at.dy.clamp(bounds.top, bounds.bottom),
  );

  Offset _virtualPointerIn(Size draw, Rect bounds) {
    final aim = _virtualPointer.value;
    return _clampPointer(
      Offset(aim.dx * draw.width, aim.dy * draw.height),
      bounds,
    );
  }

  Offset? _positionVirtualPointer([Offset delta = Offset.zero]) {
    final frame = _frameSize;
    final surface = _gameSurface.currentContext?.findRenderObject();
    final viewport = _gameViewport.currentContext?.findRenderObject();
    if (frame == null ||
        frame.isEmpty ||
        surface is! RenderBox ||
        !surface.hasSize ||
        surface.size.isEmpty ||
        viewport is! RenderBox ||
        !viewport.hasSize) {
      return null;
    }
    final draw = surface.size;
    final bounds = (Offset.zero & draw).intersect(
      Rect.fromPoints(
        surface.globalToLocal(viewport.localToGlobal(Offset.zero)),
        surface.globalToLocal(
          viewport.localToGlobal(viewport.size.bottomRight(Offset.zero)),
        ),
      ),
    );
    if (bounds.isEmpty) return null;
    final previous = _virtualPointerIn(draw, bounds);
    final next = _clampPointer(previous + delta, bounds);
    Offset framePosition(Offset local) => Offset(
      (local.dx * frame.width / draw.width).clamp(0, frame.width - 1),
      (local.dy * frame.height / draw.height).clamp(0, frame.height - 1),
    );
    final at = framePosition(next);
    _virtualPointer.value = Offset(next.dx / draw.width, next.dy / draw.height);
    if (_lastVirtualPosition != at) {
      _lastVirtualPosition = at;
      _sendVirtualPointer(_Input.move, at, delta: at - framePosition(previous));
    }
    return at;
  }

  void _onVirtualButton(int button, bool pressed, {bool cancelled = false}) {
    if (pressed) {
      if (!_virtualPointerActive || _virtualButtons.contains(button)) {
        return;
      }
      final at = _positionVirtualPointer();
      if (at == null) return;
      _virtualButtons.add(button);
      _sendVirtualPointer(_Input.down, at, button: button);
    } else if (_virtualButtons.remove(button)) {
      final at = cancelled
          ? _lastVirtualPosition
          : _positionVirtualPointer() ?? _lastVirtualPosition;
      if (at != null) {
        _sendVirtualPointer(
          _Input.up,
          at,
          button: button,
          cancelled: cancelled,
        );
      }
      if (!cancelled) _resumeKeyboardAfterTap();
    }
  }

  void _onVirtualWheel(int direction, bool pressed) {
    if (!pressed) {
      if (_virtualWheelDirection == direction) _stopVirtualWheel();
      return;
    }
    if (!_virtualPointerActive || _virtualWheelDirection != null) {
      return;
    }
    _virtualWheelDirection = direction;
    void scroll() {
      if (!_virtualPointerActive) return;
      final at = _positionVirtualPointer();
      if (at != null) _sendVirtualPointer(_Input.scroll, at, scroll: direction);
    }

    scroll();
    _virtualWheelTimer = Timer(const Duration(milliseconds: 360), () {
      scroll();
      _virtualWheelTimer = Timer.periodic(
        const Duration(milliseconds: 90),
        (_) => scroll(),
      );
    });
  }

  void _stopVirtualWheel() {
    _virtualWheelTimer?.cancel();
    _virtualWheelTimer = null;
    _virtualWheelDirection = null;
  }

  void _releaseVirtualPointer() {
    _stopVirtualWheel();
    _virtualGesture.reset();
    if (_lastVirtualPosition case final at?) {
      for (final button in _virtualButtons) {
        _sendVirtualPointer(_Input.up, at, button: button, cancelled: true);
      }
    }
    _virtualButtons.clear();
    _lastVirtualPosition = null;
  }

  Widget _virtualPointerCursor(Size draw, Rect? visible) =>
      ValueListenableBuilder(
        valueListenable: _virtualPointer,
        child: const IgnorePointer(
          child: Icon(
            Icons.gps_fixed,
            size: 24,
            color: Colors.white,
            shadows: [Shadow(color: Colors.black, blurRadius: 4)],
          ),
        ),
        builder: (context, _, child) {
          final surface = Offset.zero & draw;
          final at = _virtualPointerIn(
            draw,
            surface.intersect(visible ?? surface),
          );
          return Positioned(left: at.dx - 12, top: at.dy - 12, child: child!);
        },
      );

  Widget _virtualPointerControls() => Opacity(
    opacity: widget.preferences.keyboardOpacity,
    child: Material(
      color: const Color(0xDC1A1D23),
      borderRadius: BorderRadius.circular(12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (label, icon, action, cancel) in [
            (
              _text('Left click', '左键点击'),
              Icons.touch_app_outlined,
              (bool pressed) => _onVirtualButton(0, pressed),
              () => _onVirtualButton(0, false, cancelled: true),
            ),
            (
              _text('Right click', '右键点击'),
              Icons.ads_click,
              (bool pressed) => _onVirtualButton(1, pressed),
              () => _onVirtualButton(1, false, cancelled: true),
            ),
            (
              _text('Scroll up', '向上滚动'),
              Icons.keyboard_double_arrow_up,
              (bool pressed) => _onVirtualWheel(1, pressed),
              null,
            ),
            (
              _text('Scroll down', '向下滚动'),
              Icons.keyboard_double_arrow_down,
              (bool pressed) => _onVirtualWheel(-1, pressed),
              null,
            ),
          ])
            GameControlButton(
              label: label,
              glyph: Icon(icon, color: Colors.white),
              onKey: action,
              onCancel: cancel,
            ),
        ],
      ),
    ),
  );

  void _toggleFunctionKeys() {
    if (_functionKeysExpanded) {
      // A physical key or another pad button may still be held.
      for (
        var code = GameControlPad.firstFunctionKey;
        code <= GameControlPad.lastFunctionKey;
        code++
      ) {
        _keys.release(code);
      }
    }
    setState(() => _functionKeysExpanded = !_functionKeysExpanded);
    _gameFocus.requestFocus();
  }

  Future<void> _typeText() async {
    final texture = _textureId;
    _releaseVirtualPointer();
    _keys.releaseAll();
    _typingText = true;
    _syncSiglusControllerBlock();
    try {
      final text = await showGameTextInput(context);
      if (!mounted || texture != _textureId || _paused || _busy) return;
      if (text != null) {
        for (final unicode in gameTextCodePoints(text)) {
          _sendInput(_Input.text, {'unicode': unicode});
        }
      }
      _gameFocus.requestFocus();
    } finally {
      _typingText = false;
      if (mounted) _syncSiglusControllerBlock();
    }
  }

  int? _virtualKey(LogicalKeyboardKey key) {
    final virtualKey = _virtualKeys[key];
    if (virtualKey != null) return virtualKey;
    if (key.keyId >= LogicalKeyboardKey.f1.keyId &&
        key.keyId <= LogicalKeyboardKey.f24.keyId) {
      return 0x70 + key.keyId - LogicalKeyboardKey.f1.keyId;
    }

    final label = key.keyLabel.toUpperCase();
    if (label.length != 1) return null;
    final code = label.codeUnitAt(0);
    return (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5A)
        ? code
        : null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = _virtualKey(event.logicalKey);
    if (_frameSize == null || _paused || _platformRoute != null) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final character = event.character;
    final directText =
        !_touchPlatform &&
        _gameText?.hasAttention == true &&
        _gameText?.imeActive == false &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        character != null;
    if (key == null && !directText) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _keys.release(event.physicalKey);
    } else if (event is KeyRepeatEvent) {
      if (_keys.codeForSource(event.physicalKey) case final heldKey?
          when !keyboard.isMetaPressed) {
        _sendKey(heldKey, true, repeat: true);
      }
    } else if (event is KeyDownEvent) {
      if (keyboard.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      if (key != null) _keys.press(event.physicalKey, key);
    }
    if (directText && event is! KeyUpEvent) {
      for (final unicode in gameTextCodePoints(character)) {
        _sendInput(_Input.text, {'unicode': unicode});
      }
    }
    return KeyEventResult.handled;
  }

  void _onFocusChanged(bool focused) {
    if (!focused) {
      _resetPointerGestures();
      _keys.releaseAll();
    }
  }

  KeyEventResult _onEditingKey(KeyEvent event) {
    final key = _virtualKey(event.logicalKey);
    if (key == 0x1b ||
        (key != null && key >= 0x70 && key <= 0x87) ||
        (_gameText?.editingValue == null && (key == 0x08 || key == 0x2e))) {
      return _onKey(_gameFocus, event);
    }
    return KeyEventResult.ignored;
  }

  void _sendEditorKey(int code) {
    if (!_gameEditorActive) return;
    _sendKey(code, true);
    _sendKey(code, false);
  }

  Widget _gameView() {
    final size = _frameSize!;
    final mode = _aspectMode;
    if (mode == null) {
      return ClipRect(
        key: _gameViewport,
        child: AspectRatio(
          aspectRatio: size.aspectRatio,
          child: _buildGameSurface(size),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        if (viewport.isEmpty) return const SizedBox.shrink();
        final scaleX = viewport.width / size.width;
        final scaleY = viewport.height / size.height;
        final window = _siglusWindowSize;
        final scaleLimit = window == null
            ? _maxRuntimeScale
            : math.min(
                _maxRuntimeScale,
                math.min(
                  window.width / size.width,
                  window.height / size.height,
                ),
              );
        final draw = switch (mode) {
          _RuntimeAspectMode.stretch => viewport,
          _RuntimeAspectMode.native => size,
          _RuntimeAspectMode.contain => _scaledFrame(
            size,
            math.min(math.min(scaleX, scaleY), scaleLimit),
          ),
          _RuntimeAspectMode.cover => _scaledFrame(
            size,
            math.max(scaleX, scaleY),
          ),
        };
        final rect = Rect.fromLTWH(
          ((viewport.width - draw.width) / 2).floorToDouble(),
          ((viewport.height - draw.height) / 2).floorToDouble(),
          draw.width,
          draw.height,
        );
        return ClipRect(
          key: _gameViewport,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fromRect(
                rect: rect,
                child: _buildGameSurface(
                  size,
                  visible: -rect.topLeft & viewport,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static Size _scaledFrame(Size size, double scale) => Size(
    (size.width * scale).floorToDouble(),
    (size.height * scale).floorToDouble(),
  );

  static double _runtimeScaleLimit() {
    final value = double.tryParse(
      runtimeEnvironment('AETHERKIRI_GAME_VIEW_MAX_SCALE') ?? '',
    );
    return value != null && value.isFinite ? value.clamp(.25, 8).toDouble() : 8;
  }

  bool _isTouch(PointerEvent event) =>
      _touchPlatform && event.kind == PointerDeviceKind.touch;

  bool get _usesSecondaryTouch =>
      _touchPlatform &&
      const {
        'advhd',
        'bgi',
        'catsystem2',
        'onscripter',
        'systemc',
        'systemnnn',
      }.contains(_route['runtime'] ?? widget.game.runtime);

  bool get _canSendPendingTouch =>
      _foreground &&
      !_paused &&
      !_closing &&
      !_busy &&
      !_confirmingExit &&
      _platformRoute == null;

  ({PointerDownEvent event, VoidCallback send})? _takePendingTouch() {
    _primaryTouchTimer?.cancel();
    _primaryTouchTimer = null;
    final pending = _pendingPrimaryTouch;
    _pendingPrimaryTouch = null;
    return pending;
  }

  void _discardPendingTouch() {
    final pending = _takePendingTouch();
    if (pending != null) _pointerContacts.remove(pending.event.pointer);
  }

  void _resetPointerGestures() {
    _discardPendingTouch();
    _releaseVirtualPointer();
  }

  void _flushPendingTouch() {
    if (!_canSendPendingTouch) {
      _discardPendingTouch();
      return;
    }
    _takePendingTouch()?.send();
  }

  int _nativePointerId(PointerDownEvent event) {
    if (!_isTouch(event)) return event.pointer;
    // Flutter creates a new ID for each contact. Native games can retain
    // per-pointer state, so reuse the lowest available touch ID after release.
    var id = _touchPointerIdBase;
    while (_pointerContacts.values.any((contact) => contact.nativeId == id)) {
      id++;
    }
    return id;
  }

  FilterQuality _textureFilter(BuildContext context, Size draw) {
    final scaling = _scaling;
    if (!scaling.usesViewport || draw.isEmpty || !draw.isFinite) {
      return scaling.filter;
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final width = (draw.width * ratio).ceil();
    final height = (draw.height * ratio).ceil();
    if (_session case final session? when width > 0 && height > 0) {
      _requestOutputViewport((session: session, width: width, height: height));
    }
    return _presentedSize == Size(width.toDouble(), height.toDouble())
        ? FilterQuality.none
        : scaling.filter;
  }

  void _requestOutputViewport(({int session, int width, int height}) viewport) {
    if (_requestedViewport == viewport) return;
    _requestedViewport = viewport;
    if (_viewportUpdateScheduled) return;
    _viewportUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportUpdateScheduled = false;
      final latest = _requestedViewport;
      if (!mounted ||
          _closing ||
          latest == null ||
          latest.session != _session ||
          latest == _sentViewport) {
        return;
      }
      _sentViewport = latest;
      unawaited(
        _setOutputViewport(latest.session, latest.width, latest.height),
      );
    });
  }

  Future<void> _setOutputViewport(int session, int width, int height) async {
    try {
      await _platform.invokeMethod<bool>('setOutputViewport', {
        'session': session,
        'width': width,
        'height': height,
      });
    } on MissingPluginException {
      // Earlier preview hosts keep their regular presentation size.
    } on PlatformException {
      // A viewport can arrive as the game closes.
    }
  }

  Widget _buildGameSurface(Size size, {Rect? visible}) => LayoutBuilder(
    builder: (context, constraints) {
      final filter = _textureFilter(context, constraints.biggest);
      final runtime = _route['runtime'] ?? widget.game.runtime;
      final cursorOnlyTouch = runtime == 'bgi';
      final cancelDraggedTouch = runtime == 'catsystem2';

      void sendPointer(
        _Input input,
        PointerEvent event, {
        int? pointer,
        int button = 0,
        int modifiers = 0,
        Offset? position,
        Offset? delta,
        bool cancelled = false,
      }) {
        final local = position ?? event.localPosition;
        _sendInput(input, {
          'pointer':
              pointer ??
              _pointerContacts[event.pointer]?.nativeId ??
              event.pointer,
          'x': (local.dx / constraints.maxWidth * size.width).clamp(
            0,
            size.width - 1,
          ),
          'y': (local.dy / constraints.maxHeight * size.height).clamp(
            0,
            size.height - 1,
          ),
          'button': button,
          if (modifiers != 0) 'modifiers': modifiers,
          if (_isTouch(event) &&
              (event is PointerMoveEvent || delta != null)) ...{
            'deltaX':
                (delta ?? event.localDelta).dx /
                constraints.maxWidth *
                size.width,
            'deltaY':
                (delta ?? event.localDelta).dy /
                constraints.maxHeight *
                size.height,
          },
          if (cancelled || event is PointerCancelEvent) 'cancelled': true,
          if (event is PointerScrollEvent) ...{
            'scroll': -event.scrollDelta.dy,
            if (defaultTargetPlatform == TargetPlatform.macOS)
              'wheelTimeMicros': event.timeStamp.inMicroseconds,
            if (defaultTargetPlatform == TargetPlatform.android)
              'wheelPixels':
                  -event.scrollDelta.dy * View.of(context).devicePixelRatio,
          },
        });
      }

      bool releasePointer(PointerEvent event) {
        if (_secondaryTouchPointers.remove(event.pointer)) return false;
        final contact = _pointerContacts[event.pointer];
        if (contact == null) return false;
        final primaryTouch = _isTouch(event) && contact.button == 0;
        final cursorOnly = primaryTouch && cursorOnlyTouch;
        final origin = contact.tapOrigin;
        final delta = origin == null ? null : event.localPosition - origin;
        final dragged =
            primaryTouch &&
            (cursorOnlyTouch || cancelDraggedTouch) &&
            (delta == null || delta.distance >= _secondaryTouchSlop);
        if (_pendingPrimaryTouch?.event.pointer == event.pointer) {
          if (event is PointerCancelEvent) {
            _discardPendingTouch();
            return false;
          }
          if (cursorOnly && dragged) {
            if (_canSendPendingTouch) {
              sendPointer(_Input.move, event, delta: delta);
            }
            _discardPendingTouch();
            return false;
          }
          _flushPendingTouch();
        }
        if (_pointerContacts.remove(event.pointer) == null ||
            (cursorOnly && dragged)) {
          return false;
        }
        sendPointer(
          _Input.up,
          event,
          pointer: contact.nativeId,
          button: contact.button,
          position: cursorOnly ? origin : null,
          cancelled: cancelDraggedTouch && dragged,
        );
        return true;
      }

      void pressPointer(PointerDownEvent event) {
        final gestureTouch = _usesSecondaryTouch && _isTouch(event);
        if (gestureTouch) {
          if (!_canSendPendingTouch) return;
          if (_secondaryTouchPointers.isNotEmpty) {
            _secondaryTouchPointers.add(event.pointer);
            return;
          }
          if (_pendingPrimaryTouch case final first?
              when _primaryTouchTimer?.isActive == true) {
            final midpoint =
                (first.event.localPosition + event.localPosition) / 2;
            _discardPendingTouch();
            _secondaryTouchPointers.addAll([
              first.event.pointer,
              event.pointer,
            ]);
            sendPointer(_Input.move, event, pointer: 0, position: midpoint);
            sendPointer(
              _Input.down,
              event,
              pointer: 0,
              button: 1,
              position: midpoint,
            );
            sendPointer(
              _Input.up,
              event,
              pointer: 0,
              button: 1,
              position: midpoint,
            );
            return;
          }
        }
        final firstTouch =
            gestureTouch &&
            !_pointerContacts.values.any(
              (contact) => contact.nativeId >= _touchPointerIdBase,
            );
        final button = event.buttons & kSecondaryMouseButton != 0
            ? 1
            : event.buttons & kMiddleMouseButton != 0
            ? 2
            : 0;
        final cursorOnly = cursorOnlyTouch && gestureTouch && button == 0;
        if (cursorOnly && !firstTouch) return;
        final pointer = _nativePointerId(event);
        _pointerContacts[event.pointer] = (
          nativeId: pointer,
          button: button,
          tapOrigin:
              gestureTouch &&
                  button == 0 &&
                  (cursorOnlyTouch || cancelDraggedTouch)
              ? event.localPosition
              : null,
        );
        void forward() {
          if (cursorOnly) sendPointer(_Input.move, event, pointer: pointer);
          sendPointer(_Input.down, event, pointer: pointer, button: button);
        }

        if (firstTouch) {
          // Resolve a stationary pair before sending a primary press. Some
          // runtimes activate a primary contact even after a cancelled release.
          _pendingPrimaryTouch = (event: event, send: forward);
          _primaryTouchTimer = Timer(_secondaryTouchWindow, () {
            // BGI advances on press. A stationary hold can still become a drag.
            if (!cursorOnly) _flushPendingTouch();
          });
        } else {
          forward();
        }
      }

      void movePointer(PointerMoveEvent event) {
        Offset? delta;
        if (_usesSecondaryTouch && _isTouch(event)) {
          final contact = _pointerContacts[event.pointer];
          if (contact == null) return;
          final cursorOnly = cursorOnlyTouch && contact.button == 0;
          if (cursorOnly && !_canSendPendingTouch) return;
          if (_pendingPrimaryTouch case final pending?
              when pending.event.pointer == event.pointer) {
            delta = event.localPosition - pending.event.localPosition;
            if (delta.distance < _secondaryTouchSlop) return;
            if (cursorOnly) {
              _takePendingTouch();
            } else {
              _flushPendingTouch();
            }
            if (!_pointerContacts.containsKey(event.pointer)) return;
          }
          if (contact.tapOrigin case final origin?
              when (event.localPosition - origin).distance >=
                  _secondaryTouchSlop) {
            _pointerContacts[event.pointer] = (
              nativeId: contact.nativeId,
              button: contact.button,
              tapOrigin: null,
            );
          }
        }
        const mouseButtons =
            kPrimaryMouseButton | kSecondaryMouseButton | kMiddleMouseButton;
        // The engine stores its held mouse buttons in modifier bits 3–5.
        final modifiers = event.kind == PointerDeviceKind.mouse
            ? (event.buttons & mouseButtons) << 3
            : 0;
        sendPointer(_Input.move, event, delta: delta, modifiers: modifiers);
      }

      final gameInput = Focus(
        focusNode: _gameFocus,
        autofocus: _platformRoute == null && !_gameEditorActive,
        onKeyEvent: _onKey,
        onFocusChange: _onFocusChanged,
        child: Listener(
          key: _gameSurface,
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (!_gameEditorActive) {
              _gameFocus.requestFocus();
            } else if (!_touchPlatform) {
              _gameEditor.currentState?.showKeyboard();
            }
            if (_virtualPointerActive && _isTouch(event)) {
              _virtualTouchIds.add(event.pointer);
              _virtualGesture.press(event);
            } else {
              pressPointer(event);
            }
          },
          onPointerUp: (event) {
            if (_virtualTouchIds.remove(event.pointer)) {
              final button = _virtualGesture.release(event);
              if (button != null && !_virtualButtons.contains(button)) {
                _onVirtualButton(button, true);
                _onVirtualButton(button, false);
              }
            } else if (releasePointer(event) || !_usesSecondaryTouch) {
              _resumeKeyboardAfterTap();
            }
          },
          onPointerCancel: (event) {
            if (_virtualTouchIds.remove(event.pointer)) {
              _virtualGesture.release(event, cancelled: true);
            } else {
              releasePointer(event);
            }
          },
          onPointerMove: (event) {
            if (_virtualTouchIds.contains(event.pointer)) {
              final delta = _virtualGesture.move(event);
              if (delta != Offset.zero && _virtualPointerActive) {
                _positionVirtualPointer(delta);
              }
            } else {
              movePointer(event);
            }
          },
          onPointerHover: (event) => sendPointer(_Input.move, event),
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              sendPointer(_Input.scroll, event);
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              MouseRegion(
                cursor: _gameSurfaceCursor(context),
                onExit: _majiroCursor == null
                    ? null
                    : (event) => _majiroCursor?.leave(event.device),
                child: runtimeSurface(_textureId!, filter),
              ),
              if (_overlay case final overlay?)
                RuntimeOverlayView(
                  overlay: overlay,
                  fillFrame: _aspectMode != null,
                ),
              if (_virtualPointerActive)
                _virtualPointerCursor(constraints.biggest, visible),
            ],
          ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          gameInput,
          if (_gameText case final input? when _gameEditorActive)
            Positioned(
              left: (input.attention.dx * constraints.maxWidth / size.width)
                  .clamp(0, math.max(0, constraints.maxWidth - 2)),
              top: (input.attention.dy * constraints.maxHeight / size.height)
                  .clamp(0, math.max(0, constraints.maxHeight - 2)),
              width: 2,
              height: 2,
              child: RuntimeTextEditor(
                key: _gameEditor,
                input: input,
                apply: _applyGameText,
                onKey: _onEditingKey,
                onDone: () => _sendEditorKey(0x0d),
                onBackspace: () => _sendEditorKey(0x08),
              ),
            ),
          if (_softPalEditor case final editor?)
            _softPalNameField(editor, size, constraints),
        ],
      );
    },
  );

  Widget _badge(IconData icon, ColorScheme colors) {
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
    final colors = _playerTheme(Theme.of(context).brightness).colorScheme;
    final progress = _preparingSync
        ? _text('Preparing iCloud saves…', '正在准备 iCloud 存档…')
        : _text('Launching visual novel...', '正在启动视觉小说...');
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
                        semanticsLabel: progress,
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
                progress,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (_preparingSync)
                TextButton(
                  key: const Key('cancel-sync-launch'),
                  onPressed: _cancellingLaunch ? null : _cancelLaunch,
                  child: Text(_text('Cancel launch', '取消启动')),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static ThemeData _playerTheme(Brightness brightness) {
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

  Widget _playbackControls() {
    final exit = _text('Return to Library', '返回媒体库');
    final pause = _paused ? _text('Resume', '继续') : _text('Pause', '暂停');
    final runtime = _route['runtime'];
    final hasModifier =
        !kIsWeb &&
        (runtime == 'xsystem4' || runtime == 'xsystem35') &&
        const {
          TargetPlatform.macOS,
          TargetPlatform.iOS,
          TargetPlatform.android,
        }.contains(defaultTargetPlatform);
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
          if (_majiroMenu.value.isNotEmpty) _majiroMenuButton(),
          if (hasModifier)
            IconButton(
              key: const Key('xsystem-modifier'),
              tooltip: _text('Modifier', '修改器'),
              color: Colors.white,
              icon: const Icon(Icons.tune, size: 20),
              onPressed:
                  _busy ||
                      _paused ||
                      _closing ||
                      _frameSize == null ||
                      _session == null
                  ? null
                  : () {
                      final session = _session;
                      if (session == null || _platformRoute != null) return;
                      unawaited(
                        _showPlatformPrompt<void>(
                          (_) => XSystemModifierDialog(
                            session: session,
                            runtime: runtime!,
                          ),
                        ),
                      );
                    },
            ),
          if (widget.preferences.touchControls &&
              (_siglusPad || usesTouchGameControls(context)))
            IconButton(
              color: Colors.white,
              tooltip: _showControls
                  ? _text('Hide game controls', '隐藏游戏按键')
                  : _text('Show game controls', '显示游戏按键'),
              onPressed: _busy || _paused || _frameSize == null
                  ? null
                  : _toggleControls,
              isSelected: _showControls,
              icon: const Icon(Icons.sports_esports_outlined, size: 20),
              selectedIcon: const Icon(Icons.sports_esports, size: 20),
            ),
          if (_showControls &&
              widget.preferences.touchControls &&
              _touchPlatform)
            IconButton(
              color: Colors.white,
              isSelected: _pointerMode,
              tooltip: _pointerMode
                  ? _text('Use direct touch', '使用直接触控')
                  : _text('Use virtual mouse', '使用虚拟鼠标'),
              icon: const Icon(Icons.mouse_outlined, size: 20),
              selectedIcon: const Icon(Icons.mouse, size: 20),
              onPressed: _busy || _paused || _frameSize == null
                  ? null
                  : _togglePointerMode,
            ),
          if (widget.diagnostics != null)
            IconButton(
              key: const Key('playback-diagnostics'),
              tooltip: _showDiagnostics
                  ? _text('Hide runtime diagnostics', '隐藏运行时调试信息')
                  : _text('Show runtime diagnostics', '显示运行时调试信息'),
              color: Colors.white,
              isSelected: _showDiagnostics,
              onPressed: () {
                setState(() => _showDiagnostics = !_showDiagnostics);
                _gameFocus.requestFocus();
              },
              icon: const Icon(Icons.bug_report_outlined, size: 20),
              selectedIcon: const Icon(Icons.bug_report, size: 20),
            ),
        ],
      ),
    );
  }

  Widget _diagnosticsPanel() {
    final size = _frameSize;
    final firstFrameMs = _firstFrameMs;
    final runtime = runtimeDisplayName(
      _route['runtime'] ?? widget.game.runtime,
    );
    final format = _text(
      'Native RGBA · Flutter texture',
      '原生 RGBA · Flutter 纹理',
    );
    return Material(
      color: const Color(0xF01A1D23),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 300,
          maxHeight: MediaQuery.sizeOf(context).height * .45,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Theme(
            data: _playerTheme(Brightness.dark),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Text(
                  runtime,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(format, style: const TextStyle(color: Colors.white70)),
                if (size != null)
                  Text(
                    '${size.width.toInt()} × ${size.height.toInt()}',
                    style: const TextStyle(color: Colors.white),
                  ),
                if (firstFrameMs != null)
                  Text(
                    _text(
                      'First frame · $firstFrameMs ms',
                      '首帧 · $firstFrameMs 毫秒',
                    ),
                    style: const TextStyle(color: Colors.white70),
                  ),
                if (_route['reason'] case final reason?)
                  Text(reason, style: const TextStyle(color: Colors.white70)),
                TextButton.icon(
                  onPressed: () {
                    setState(() => _issueMarkers++);
                    _record(
                      'issue_marked',
                      data: {
                        'marker': _issueMarkers,
                        'paused': _paused,
                        'width': size?.width.toInt(),
                        'height': size?.height.toInt(),
                        'firstFrameMs': firstFrameMs,
                      },
                    );
                    _gameFocus.requestFocus();
                  },
                  icon: Icon(
                    _issueMarkers > 0 ? Icons.check : Icons.flag_outlined,
                    size: 18,
                  ),
                  label: Text(
                    _issueMarkers > 0
                        ? _text('Marked #$_issueMarkers', '已标记 #$_issueMarkers')
                        : _text('Mark issue', '标记问题'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = Theme(
      data: _playerTheme(Theme.of(context).brightness),
      child: Builder(builder: _buildPlayer),
    );
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return player;
    }
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(_confirmExit(allowLaunching: true));
      },
      child: player,
    );
  }

  Widget _buildPlayer(BuildContext context) {
    final hasGame = _textureId != null;
    final runtime = _route['runtime'] ?? widget.game.runtime;
    final exhibitPad = runtime == 'exhibit' && usesTouchGameControls(context);
    return Scaffold(
      backgroundColor: hasGame ? Colors.black : null,
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (hasGame && _frameSize != null)
            Center(child: _gameView())
          else if (!_closing)
            _launchPanel(),
          if (hasGame)
            Positioned(
              top: 12,
              left: 12,
              child: SafeArea(child: _playbackControls()),
            ),
          if (hasGame && _showDiagnostics)
            Positioned(
              top: 66,
              left: 12,
              right: 12,
              child: SafeArea(
                bottom: false,
                child: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: _diagnosticsPanel(),
                ),
              ),
            ),
          if (widget.preferences.touchControls &&
              _showControls &&
              !_busy &&
              !_paused &&
              hasGame &&
              _frameSize != null)
            Positioned(
              left: 8,
              right: 8,
              bottom: 6,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    if (_virtualPointerActive) _virtualPointerControls(),
                    GameControlPad(
                      opacity: widget.preferences.keyboardOpacity,
                      layout: widget.controlLayout,
                      siglusLabels: _siglusPad,
                      onKey: _onPadKey,
                      onTextInput: _typeText,
                      onFunctionKey: exhibitPad || runtime == 'rfvp'
                          ? (key, pressed) => _onPadInput(key, key, pressed)
                          : null,
                      functionKeysExpanded: _functionKeysExpanded,
                      onToggleFunctionKeys: exhibitPad
                          ? _toggleFunctionKeys
                          : null,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// A stationary touch clicks at the current aim. A stationary pair right-clicks
// after both contacts lift. Movement never sends a game button press on its own.
class _VirtualPointerGesture {
  static const _pairWindow = Duration(milliseconds: 220);
  static const _dragSlop = 10.0;

  final _contacts = <int, Offset>{};
  int? _primary;
  Offset _lastPosition = Offset.zero;
  Duration _firstPress = Duration.zero;
  int _count = 0;
  bool _click = false;

  void press(PointerDownEvent event) {
    _contacts[event.pointer] = event.localPosition;
    _count++;
    if (_count == 1) {
      _primary = event.pointer;
      _lastPosition = event.localPosition;
      _firstPress = event.timeStamp;
      _click = true;
    } else if (_count > 2 || event.timeStamp - _firstPress > _pairWindow) {
      _click = false;
    }
  }

  Offset move(PointerMoveEvent event) {
    final start = _contacts[event.pointer];
    if (start == null) return Offset.zero;
    if ((event.localPosition - start).distance >= _dragSlop) _click = false;
    if (event.pointer != _primary || (_count > 1 && _click)) return Offset.zero;
    final delta = event.localPosition - _lastPosition;
    _lastPosition = event.localPosition;
    return delta;
  }

  int? release(PointerEvent event, {bool cancelled = false}) {
    final start = _contacts.remove(event.pointer);
    if (start == null) return null;
    if (cancelled || (event.localPosition - start).distance >= _dragSlop) {
      _click = false;
    }
    if (_contacts.isNotEmpty) return null;
    final button = _click ? _count - 1 : null;
    reset();
    return button;
  }

  void reset() {
    _contacts.clear();
    _primary = null;
    _count = 0;
    _click = false;
  }
}

class _RuntimeTextPrompt extends StatefulWidget {
  const _RuntimeTextPrompt({
    required this.title,
    required this.prompt,
    required this.initial,
    required this.cancel,
    required this.confirm,
    this.replyWithTextOnCancel = false,
    this.maxLength,
    this.integerRange,
  });

  final String title;
  final String prompt;
  final String initial;
  final String? cancel;
  final String confirm;
  final bool replyWithTextOnCancel;
  final int? maxLength;
  final (int, int)? integerRange;

  @override
  State<_RuntimeTextPrompt> createState() => _RuntimeTextPromptState();
}

class _RuntimeTextPromptState extends State<_RuntimeTextPrompt> {
  late final _text = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.initial,
      selection: TextSelection(
        baseOffset: 0,
        extentOffset: widget.initial.length,
      ),
    ),
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final integerRange = widget.integerRange;
    String? validValue(String text) {
      if (integerRange == null) return text;
      final value = int.tryParse(text);
      if (value == null || value < integerRange.$1 || value > integerRange.$2) {
        return null;
      }
      return value.toString();
    }

    void submit(String text) {
      final value = validValue(text);
      if (value != null) Navigator.pop(context, (true, value));
    }

    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _text,
        autofocus: true,
        maxLength: widget.maxLength,
        keyboardType: integerRange == null
            ? null
            : TextInputType.numberWithOptions(signed: integerRange.$1 < 0),
        decoration: InputDecoration(
          labelText: widget.prompt,
          helperText: integerRange == null
              ? null
              : '${integerRange.$1} – ${integerRange.$2}',
        ),
        textInputAction: TextInputAction.done,
        onChanged: integerRange == null ? null : (_) => setState(() {}),
        onSubmitted: submit,
      ),
      actions: [
        if (widget.cancel case final cancel?)
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              widget.replyWithTextOnCancel ? (false, _text.text) : null,
            ),
            child: Text(cancel),
          ),
        TextButton(
          onPressed: validValue(_text.text) == null
              ? null
              : () => submit(_text.text),
          child: Text(widget.confirm),
        ),
      ],
    );
  }
}
