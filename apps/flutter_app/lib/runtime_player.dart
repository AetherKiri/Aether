import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'game_controls.dart';
import 'game_play_time.dart';
import 'runtime_diagnostics.dart';
import 'runtime_overlay.dart';
import 'runtime_settings_form.dart';
import 'runtime_platform.dart';
import 'shell_model.dart';
import 'siglus_platform_dialogs.dart';
import 'softpal_editor.dart';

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
    this.controlLayout = GameControlLayout.standard,
  });

  final GameEntry game;
  final RuntimeDiagnostics? diagnostics;
  final PlaybackPreferences preferences;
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

  final _gameFocus = FocusNode();
  final _gameViewport = GlobalKey();
  final _gameSurface = GlobalKey();
  late final _keys = HeldGameKeys(_sendKey);
  final _pointerButtons = <int, int>{};
  GamePlayTime? _playTime;
  Timer? _playCheckpoint;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = false;
  bool _closing = false;
  bool _cursorVisible = true;

  int? _textureId;
  int? _session;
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
  _RuntimeAspectMode? _aspectMode;
  Size? _siglusWindowSize;
  bool _siglusPad = false;
  bool _busy = true;
  bool _paused = false;
  bool _showControls = false;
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

  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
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
    unawaited(_openGame());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _playCheckpoint?.cancel();
    _playTime?.pause();
    _platform.setMethodCallHandler(null);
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
      case 'frameSize':
        if (_cancellingLaunch) return null;
        final firstFrame = _frameSize == null;
        final size = call.arguments as Map<Object?, Object?>;
        setState(() {
          _frameSize = Size(
            (size['width'] as num).toDouble(),
            (size['height'] as num).toDouble(),
          );
        });
        if (_platformRoute == null && _softPalEditor == null) {
          _gameFocus.requestFocus();
        }
        if (firstFrame) {
          _launchClock.stop();
          _firstFrameMs = _launchClock.elapsedMilliseconds;
        }
        _record(
          firstFrame ? 'first_frame' : 'frame_resized',
          data: {
            'width': size['width'],
            'height': size['height'],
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
        _dismissPlatformPrompt();
        _closing = true;
        _updatePlayClock();
        final message = call.arguments as String?;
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
        widget.onFinished(message);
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

  bool _canWarpCursor(Map<Object?, Object?> request) =>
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
    if (!_canWarpCursor(request) ||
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
    if (!mounted || !_canWarpCursor(request)) return null;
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

  Widget _runtimeMenuEntry(Map<Object?, Object?> entry) {
    final label = (entry['label'] as String? ?? '')
        .split('\t')
        .first
        .replaceAll(RegExp(r'\(&.\)'), '');
    if (label.isEmpty) return const Divider();
    if (entry['children'] case final List<Object?> children) {
      return ExpansionTile(
        title: Text(label),
        childrenPadding: const EdgeInsetsDirectional.only(start: 16),
        children: [
          for (final child in children)
            _runtimeMenuEntry(child as Map<Object?, Object?>),
        ],
      );
    }
    return Builder(
      builder: (context) => ListTile(
        title: Text(label),
        trailing: entry['checked'] == true ? const Icon(Icons.check) : null,
        enabled: entry['enabled'] != false,
        onTap: entry['enabled'] != false
            ? () => Navigator.of(context).pop(entry['id'] as String?)
            : null,
      ),
    );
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
    _dismissPlatformPrompt();
    _keys.releaseAll();
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
    );
    _platformRoute = route;
    final response = await navigator.push(route);
    if (_platformRoute == route) {
      _platformRoute = null;
      if (mounted && !_closing) {
        (_softPalEditor == null ? _gameFocus : _softPalFocus)?.requestFocus();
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
        'manualEntry': widget.game.launchFile?.isNotEmpty == true,
        'scaling': widget.preferences.scaling.name,
      },
    );
    try {
      final result = await _platform.invokeMapMethod<String, Object?>('open', {
        ...widget.game.launchArguments,
        if (kIsWeb ||
            defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)
          'runtime': widget.game.runtime,
      });
      if (!mounted || _cancellingLaunch) return;
      _route = RuntimeDiagnostics.route(result?['route']);
      final texture = result?['textureId'];
      if (texture is! int) {
        _record(
          'launch_failed',
          failed: true,
          data: {'code': 'invalid_texture'},
        );
        widget.onFinished(_text('Could not open the game.', '无法打开游戏。'));
        return;
      }
      _record(_route.isEmpty ? 'session_opened' : 'route_resolved');
      if (result?['overlayFontPath'] case final String path) {
        unawaited(RuntimeOverlayView.loadFont(path));
      }
      setState(() {
        _session = result?['session'] as int?;
        _textureId = texture;
        if (result?['siglusPad'] == true) _siglusPad = true;
        _busy = false;
      });
      if (result?['requiresPlatformReady'] == true) {
        await _platform.invokeMethod<void>('runtimePlatformReady', _session);
      }
    } on MissingPluginException {
      if (!mounted || _cancellingLaunch) return;
      _record(
        'launch_failed',
        failed: true,
        data: {'code': 'host_unavailable'},
      );
      widget.onFinished(_text('Game playback is unavailable.', '当前平台无法播放游戏。'));
    } on PlatformException catch (error) {
      if (!mounted || _cancellingLaunch) return;
      _route = RuntimeDiagnostics.route(error.details);
      _record('launch_failed', failed: true, data: {'code': error.code});
      final message = switch (error.code) {
        'save_sync_busy' => _text(
          'Wait for the current save operation to finish.',
          '请等当前存档操作完成。',
        ),
        'save_sync_failed' =>
          error.message ??
              _text(
                'Could not sync this game’s iCloud saves.',
                '无法同步此游戏的 iCloud 存档。',
              ),
        _ => error.message ?? error.code,
      };
      widget.onFinished(message);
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
    _keys.releaseAll();
    _closing = true;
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
    if (paused) _keys.releaseAll();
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

  Future<void> _confirmExit() async {
    if (_busy || _textureId == null) return;
    final colors = _playerTheme(Theme.of(context).brightness).colorScheme;
    final exit = _text('Exit Game', '退出游戏');
    final cancel = _text('Cancel', '取消');
    final body = _text(
      'Exit the current game and return to the library?',
      '确定要退出当前游戏并返回媒体库吗？',
    );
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

  void _sendKey(int code, bool pressed) {
    final keyboard = HardwareKeyboard.instance;
    // Providers use the same modifier bits as the existing Godot host.
    final modifiers =
        (keyboard.isShiftPressed ? 0x01 : 0) |
        (keyboard.isAltPressed ? 0x02 : 0) |
        (keyboard.isControlPressed ? 0x04 : 0);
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
    if (pressed) {
      if (!_busy && !_paused && _frameSize != null) _keys.press(key, key.code);
    } else {
      _keys.release(key);
    }
  }

  void _toggleControls() {
    if (_showControls) {
      _keys.releaseAll();
      if (_siglusPad) {
        unawaited(
          _platform.invokeMethod<void>('siglusPad', {'session': _session}),
        );
      }
    }
    setState(() => _showControls = !_showControls);
    _gameFocus.requestFocus();
  }

  Future<void> _typeText() async {
    final texture = _textureId;
    _keys.releaseAll();
    final text = await showGameTextInput(context);
    if (!mounted || texture != _textureId || _paused || _busy) return;
    if (text != null) {
      for (final unicode in gameTextCodePoints(text)) {
        _sendInput(_Input.text, {'unicode': unicode});
      }
    }
    _gameFocus.requestFocus();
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
    if (key == null ||
        _frameSize == null ||
        _paused ||
        _platformRoute != null) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      _keys.release(event.physicalKey);
    } else if (event is KeyDownEvent) {
      if (HardwareKeyboard.instance.isMetaPressed) {
        return KeyEventResult.ignored;
      }
      _keys.press(event.physicalKey, key);
    }
    return KeyEventResult.handled;
  }

  void _onFocusChanged(bool focused) {
    if (!focused) _keys.releaseAll();
  }

  Widget _gameView() {
    final size = _frameSize!;
    final surface = _buildGameSurface(size);
    final mode = _aspectMode;
    if (mode == null) {
      return ClipRect(
        key: _gameViewport,
        child: AspectRatio(aspectRatio: size.aspectRatio, child: surface),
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
            children: [Positioned.fromRect(rect: rect, child: surface)],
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

  Widget _buildGameSurface(Size size) => LayoutBuilder(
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

      final gameInput = Focus(
        focusNode: _gameFocus,
        autofocus: _platformRoute == null,
        onKeyEvent: _onKey,
        onFocusChange: _onFocusChanged,
        child: Listener(
          key: _gameSurface,
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            _gameFocus.requestFocus();
            final button = (event.buttons & kSecondaryMouseButton) != 0 ? 1 : 0;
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
          child: Stack(
            fit: StackFit.expand,
            children: [
              MouseRegion(
                cursor: _cursorVisible || _paused
                    ? MouseCursor.defer
                    : SystemMouseCursors.none,
                child: runtimeSurface(
                  _textureId!,
                  widget.preferences.scaling.filter,
                ),
              ),
              if (_overlay case final overlay?)
                RuntimeOverlayView(
                  overlay: overlay,
                  fillFrame: _aspectMode != null,
                ),
            ],
          ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          gameInput,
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
  Widget build(BuildContext context) => Theme(
    data: _playerTheme(Theme.of(context).brightness),
    child: Builder(builder: _buildPlayer),
  );

  Widget _buildPlayer(BuildContext context) {
    final hasGame = _textureId != null;
    return Scaffold(
      backgroundColor: hasGame ? Colors.black : null,
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (hasGame && _frameSize != null)
            Center(child: _gameView())
          else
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
                child: GameControlPad(
                  opacity: widget.preferences.keyboardOpacity,
                  layout: widget.controlLayout,
                  siglusLabels: _siglusPad,
                  onKey: _onPadKey,
                  onTextInput: _typeText,
                ),
              ),
            ),
        ],
      ),
    );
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
