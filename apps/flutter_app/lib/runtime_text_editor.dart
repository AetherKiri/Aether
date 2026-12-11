import 'dart:async';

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

Map<String, Object> _editArguments(
  RuntimeTextInputState state,
  TextEditingValue before,
  TextEditingValue after,
) {
  // Compare whole scalars so two emoji with a shared high surrogate cannot
  // produce a replacement that splits a UTF-16 pair.
  final oldRunes = before.text.runes.toList();
  final newRunes = after.text.runes.toList();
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
  while (oldTail > prefix &&
      newTail > prefix &&
      oldRunes[oldTail - 1] == newRunes[newTail - 1]) {
    suffix += oldRunes[--oldTail] > 0xffff ? 2 : 1;
    newTail--;
  }
  final mirrored = state.editingValue != null;
  return {
    'revision': state.revision,
    'replaceStart': mirrored ? start : -1,
    'replaceEnd': mirrored ? before.text.length - suffix : -1,
    'replacement': after.text.substring(start, after.text.length - suffix),
    'selectionStart': mirrored ? after.selection.baseOffset : -1,
    'selectionEnd': mirrored ? after.selection.extentOffset : -1,
  };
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
    text: '\u200b',
    selection: TextSelection.collapsed(offset: 1),
  );
  final _focus = FocusNode();
  final _editable = GlobalKey<EditableTextState>();
  late final TextEditingController _controller;
  late RuntimeTextInputState _source;
  late TextEditingValue _committed;
  bool _writingController = false;
  bool _applying = false;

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

  void _changed() {
    if (_applying || _writingController) return;
    final next = _controller.value;
    if (!next.selection.isValid ||
        (next.isComposingRangeValid && !next.composing.isCollapsed)) {
      return;
    }
    final committed = next.copyWith(composing: TextRange.empty);
    if (committed != _committed) unawaited(_commit(committed));
  }

  Future<void> _commit(TextEditingValue next) async {
    final edit = _editArguments(_source, _committed, next);
    if (_source.editingValue == null && edit['replacement'] == '') {
      if (next.text.isEmpty && _committed.text == _directBuffer.text) {
        widget.onBackspace();
        _committed = _directBuffer;
        _replaceValue(_directBuffer);
      } else {
        _committed = next;
      }
      return;
    }
    _applying = true;
    final reply = await widget.apply(edit);
    if (!mounted) return;
    _applying = false;
    final event = widget.input.revision >= _source.revision
        ? widget.input
        : _source;
    final current = reply == null || event.revision > reply.revision
        ? event
        : reply;
    final direct = current.editingValue == null;
    _source = current;
    _committed = direct ? next : current.editingValue!;
    if (reply == null ||
        event.revision > reply.revision ||
        (!direct && _committed != next)) {
      // The engine can reject stale edits or apply game-specific limits.
      _replaceValue(direct ? _directBuffer : _committed);
      if (direct) _committed = _directBuffer;
      return;
    }
    if (direct &&
        _controller.value.copyWith(composing: TextRange.empty) == next) {
      _committed = _directBuffer;
      _replaceValue(_directBuffer);
    }
    _changed();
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
