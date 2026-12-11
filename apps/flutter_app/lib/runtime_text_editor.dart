import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';

/// The native player's current text focus. Offsets use UTF-16, like Flutter.
class RuntimeTextInputState {
  const RuntimeTextInputState({
    required this.revision,
    required this.imeActive,
    required this.hasAttention,
    required this.attention,
    required this.editingValue,
  });

  static RuntimeTextInputState? decode(Map<Object?, Object?> data) {
    final revision = data['revision'];
    final x = data['x'];
    final y = data['y'];
    if (revision is! int || x is! num || y is! num) return null;

    final text = data['text'];
    final base = data['selectionStart'];
    final extent = data['selectionEnd'];
    final value =
        data['canEdit'] == true &&
            text is String &&
            base is int &&
            extent is int
        ? TextEditingValue(
            text: text,
            selection: TextSelection(
              baseOffset: base.clamp(0, text.length),
              extentOffset: extent.clamp(0, text.length),
            ),
          )
        : null;
    return RuntimeTextInputState(
      revision: revision,
      imeActive: data['imeActive'] == true,
      hasAttention: data['attention'] == true,
      attention: Offset(x.toDouble(), y.toDouble()),
      editingValue: value,
    );
  }

  final int revision;
  final bool imeActive;
  final bool hasAttention;
  final Offset attention;
  // Some game layers publish a caret and only accept direct key input.
  final TextEditingValue? editingValue;
}

const _directMarker = '\u200b';

({Map<String, Object> arguments, int backspaces}) _editArguments(
  RuntimeTextInputState state,
  TextEditingValue before,
  TextEditingValue after,
) {
  // Compare whole scalars so two emoji with a shared high surrogate cannot
  // produce a replacement that splits a UTF-16 pair.
  final mirrored = state.editingValue != null;
  String content(String text) => !mirrored && text.startsWith(_directMarker)
      ? text.substring(_directMarker.length)
      : text;
  final oldRunes = content(before.text).runes.toList();
  final newText = content(after.text);
  final newRunes = newText.runes.toList();
  var prefix = 0;
  var start = 0;
  while (prefix < oldRunes.length &&
      prefix < newRunes.length &&
      oldRunes[prefix] == newRunes[prefix]) {
    start += oldRunes[prefix++] > 0xffff ? 2 : 1;
  }
  var oldTail = oldRunes.length;
  var newTail = newRunes.length;
  var suffix = 0;
  while (mirrored &&
      oldTail > prefix &&
      newTail > prefix &&
      oldRunes[oldTail - 1] == newRunes[newTail - 1]) {
    suffix += oldRunes[--oldTail] > 0xffff ? 2 : 1;
    newTail--;
  }
  // Direct-input engines can erase and append at the caret. Preserve any
  // common suffix only for engines that accept a replacement range.
  final erasedMarker = before.text == _directMarker && after.text.isEmpty;
  return (
    backspaces: mirrored
        ? 0
        : oldRunes.length - prefix + (erasedMarker ? 1 : 0),
    arguments: {
      'revision': state.revision,
      'replaceStart': mirrored ? start : -1,
      'replaceEnd': mirrored ? before.text.length - suffix : -1,
      'replacement': newText.substring(start, newText.length - suffix),
      'selectionStart': mirrored ? after.selection.baseOffset : -1,
      'selectionEnd': mirrored ? after.selection.extentOffset : -1,
    },
  );
}

/// Gives the system IME a real editable client while the game draws its text.
class RuntimeTextEditor extends StatefulWidget {
  const RuntimeTextEditor({
    super.key,
    required this.input,
    required this.apply,
    required this.onKey,
    required this.onDone,
    required this.onBackspace,
  });

  final RuntimeTextInputState input;
  final Future<RuntimeTextInputState?> Function(Map<String, Object>) apply;
  final KeyEventResult Function(KeyEvent) onKey;
  final VoidCallback onDone;
  final VoidCallback onBackspace;

  @override
  State<RuntimeTextEditor> createState() => RuntimeTextEditorState();
}

class RuntimeTextEditorState extends State<RuntimeTextEditor> {
  // A soft keyboard does not report deletion against an empty backing field.
  // Only the difference is sent to the game, so the marker is never typed.
  static const _directBuffer = TextEditingValue(
    text: _directMarker,
    selection: TextSelection.collapsed(offset: 1),
  );
  final _focus = FocusNode();
  final _editable = GlobalKey<EditableTextState>();
  late final TextEditingController _controller;
  late RuntimeTextInputState _source;
  late TextEditingValue _committed;
  bool _writingController = false;
  bool _applying = false;
  final _pendingDirect = Queue<TextEditingValue>();

  @override
  void initState() {
    super.initState();
    _source = widget.input;
    _committed = _source.editingValue ?? _directBuffer;
    _controller = TextEditingController.fromValue(_committed)
      ..addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showKeyboard();
    });
  }

  @override
  void didUpdateWidget(covariant RuntimeTextEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_applying && widget.input.revision > _source.revision) {
      _sync(widget.input);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void showKeyboard() => _editable.currentState?.requestKeyboard();

  void _replaceValue(TextEditingValue value) {
    _writingController = true;
    _controller.value = value;
    _writingController = false;
  }

  void _sync(RuntimeTextInputState state) {
    _source = state;
    _committed = state.editingValue ?? _directBuffer;
    _replaceValue(_committed);
  }

  TextEditingValue? get _keyboardValue {
    final value = _controller.value;
    if (!value.selection.isValid ||
        (value.isComposingRangeValid && !value.composing.isCollapsed)) {
      return null;
    }
    return value.copyWith(composing: TextRange.empty);
  }

  void _changed() {
    if (_writingController) return;
    final next = _keyboardValue;
    if (next == null) return;
    if (_source.editingValue == null) {
      // Remember each soft-keyboard erase while a previous native edit awaits
      // its reply. Re-arm an empty field so another Backspace can be reported.
      _pendingDirect.addLast(next);
      if (next.text.isEmpty) _replaceValue(_directBuffer);
    }
    if (!_applying) unawaited(_drain());
  }

  Future<void> _drain() async {
    _applying = true;
    try {
      while (mounted) {
        if (widget.input.revision > _source.revision) {
          _pendingDirect.clear();
          _sync(widget.input);
          return;
        }
        final queued = _pendingDirect.isNotEmpty;
        final next = queued ? _pendingDirect.removeFirst() : _keyboardValue;
        if (next == null) return;
        if (next == _committed) {
          if (queued) continue;
          if (_source.editingValue == null && next != _directBuffer) {
            _sync(_source);
          }
          return;
        }
        if (!await _commit(next)) {
          _pendingDirect.clear();
          return;
        }
      }
    } finally {
      _applying = false;
    }
  }

  Future<bool> _commit(TextEditingValue next) async {
    final edit = _editArguments(_source, _committed, next);
    for (var i = 0; i < edit.backspaces; ++i) {
      widget.onBackspace();
    }
    if (_source.editingValue == null && edit.arguments['replacement'] == '') {
      _committed = next.text.isEmpty ? _directBuffer : next;
      return true;
    }
    final reply = await widget.apply(edit.arguments);
    if (!mounted) return false;
    final event = widget.input.revision >= _source.revision
        ? widget.input
        : _source;
    final current = reply == null || event.revision > reply.revision
        ? event
        : reply;
    final direct = current.editingValue == null;
    final changedMode = direct != (_source.editingValue == null);
    _source = current;
    _committed = direct ? next : current.editingValue!;
    if (reply == null ||
        event.revision > reply.revision ||
        changedMode ||
        (!direct && _committed != next)) {
      // The engine can reject stale edits or apply game-specific limits.
      _sync(current);
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) => widget.onKey(event),
        child: EditableText(
          key: _editable,
          controller: _controller,
          focusNode: _focus,
          style: const TextStyle(color: Colors.transparent, fontSize: 1),
          cursorColor: Colors.transparent,
          backgroundCursorColor: Colors.transparent,
          selectionColor: Colors.transparent,
          showCursor: false,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          onEditingComplete: widget.onDone,
        ),
      ),
    ),
  );
}
