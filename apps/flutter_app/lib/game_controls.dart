import 'package:flutter/material.dart';

import 'astryx.dart';
import 'shell_model.dart';

bool usesTouchGameControls(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.iOS || TargetPlatform.android => true,
      _ => false,
    };

// Match the key codes used by the native Providers and Flash session.
enum GamePadKey {
  left(37, Icons.arrow_back, 'Left', '左'),
  up(38, Icons.arrow_upward, 'Up', '上'),
  down(40, Icons.arrow_downward, 'Down', '下'),
  right(39, Icons.arrow_forward, 'Right', '右'),
  space(32, Icons.space_bar, 'Space', '空格'),
  enter(13, Icons.keyboard_return, 'Enter', '回车'),
  escape(27, Icons.close, 'Escape', '退出键'),
  backspace(8, Icons.backspace_outlined, 'Backspace', '退格');

  const GamePadKey(this.code, this.icon, this.label, this.chinese);

  final int code;
  final IconData icon;
  final String label;
  final String chinese;
}

// A hardware key and an on-screen key can hold the same native key at once.
class HeldGameKeys {
  HeldGameKeys(this.send);

  final void Function(int code, bool pressed) send;
  final _sources = <Object, int>{};

  int? codeForSource(Object source) => _sources[source];

  bool press(Object source, int code) {
    if (_sources.containsKey(source)) return false;
    final wasHeld = _sources.containsValue(code);
    _sources[source] = code;
    if (!wasHeld) send(code, true);
    return !wasHeld;
  }

  bool release(Object source) {
    final code = _sources.remove(source);
    if (code == null) return false;
    if (!_sources.containsValue(code)) send(code, false);
    return true;
  }

  void releaseAll() {
    final codes = _sources.values.toSet();
    _sources.clear();
    for (final code in codes) {
      send(code, false);
    }
  }
}

Iterable<int> gameTextCodePoints(String text) =>
    text.runes.where((value) => value >= 32 && value != 127);

class GameControlPad extends StatelessWidget {
  const GameControlPad({
    super.key,
    required this.onKey,
    required this.onTextInput,
    required this.opacity,
    this.layout = GameControlLayout.standard,
    this.siglusLabels = false,
    this.onFunctionKey,
    this.functionKeysExpanded = false,
    this.onToggleFunctionKeys,
  });

  static const firstFunctionKey = 0x70;
  static const lastFunctionKey = 0x7b;
  static const f5 = 116;
  static const f9 = 120;

  final void Function(GamePadKey key, bool pressed) onKey;
  final VoidCallback onTextInput;
  final double opacity;
  final GameControlLayout layout;
  final bool siglusLabels;
  final void Function(int code, bool pressed)? onFunctionKey;
  final bool functionKeysExpanded;
  final VoidCallback? onToggleFunctionKeys;

  Widget _functionButton(int code, void Function(int, bool) send) {
    final label = 'F${code - firstFunctionKey + 1}';
    return GameControlButton(
      label: label,
      glyph: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 17),
      ),
      onKey: (pressed) => send(code, pressed),
    );
  }

  String _label(BuildContext context, GamePadKey key) {
    if (siglusLabels) {
      final label = switch (key) {
        GamePadKey.enter => 'A',
        GamePadKey.escape => 'B',
        GamePadKey.space => 'X',
        GamePadKey.backspace => 'Y',
        _ => null,
      };
      if (label != null) return label;
    }
    return tr(context, key.label, key.chinese);
  }

  Widget _button(BuildContext context, GamePadKey key) {
    final label = _label(context, key);
    final face = siglusLabels && key.index >= GamePadKey.space.index;
    return GameControlButton(
      label: label,
      glyph: face
          ? Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 17),
            )
          : Icon(key.icon, color: Colors.white, size: 20),
      onKey: (pressed) => onKey(key, pressed),
    );
  }

  @override
  Widget build(BuildContext context) => Center(
    child: Opacity(opacity: opacity, child: _pad(context)),
  );

  Widget _pad(BuildContext context) => Material(
    color: const Color(0xDC1A1D23),
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: Wrap(
        alignment: WrapAlignment.center,
        children: [
          if (layout != GameControlLayout.actions)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final key in [
                  GamePadKey.left,
                  GamePadKey.up,
                  GamePadKey.down,
                  GamePadKey.right,
                ])
                  _button(context, key),
              ],
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final key in [
                if (layout != GameControlLayout.directions) GamePadKey.space,
                GamePadKey.enter,
                GamePadKey.escape,
                if (layout != GameControlLayout.directions)
                  GamePadKey.backspace,
              ])
                _button(context, key),
              IconButton(
                tooltip: tr(context, 'Type text', '输入文字'),
                color: Colors.white,
                onPressed: onTextInput,
                constraints: const BoxConstraints.tightFor(
                  width: 44,
                  height: 44,
                ),
                icon: const Icon(Icons.keyboard, size: 21),
              ),
            ],
          ),
          if (onToggleFunctionKeys != null)
            TextButton.icon(
              onPressed: onToggleFunctionKeys,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              icon: Icon(
                functionKeysExpanded ? Icons.expand_more : Icons.expand_less,
              ),
              label: Text(
                functionKeysExpanded
                    ? tr(context, 'Hide function keys', '隐藏功能键')
                    : tr(context, 'Function keys', '功能键'),
              ),
            ),
          if (onFunctionKey case final sendFunctionKey?)
            if (onToggleFunctionKeys == null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _functionButton(f5, sendFunctionKey),
                  _functionButton(f9, sendFunctionKey),
                ],
              )
            else if (functionKeysExpanded)
              for (var code = firstFunctionKey; code <= lastFunctionKey; code++)
                _functionButton(code, sendFunctionKey),
        ],
      ),
    ),
  );
}

class GameControlButton extends StatelessWidget {
  const GameControlButton({
    super.key,
    required this.label,
    required this.glyph,
    required this.onKey,
    this.onCancel,
  });

  final String label;
  final Widget glyph;
  final ValueChanged<bool> onKey;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    onTap: () {
      onKey(true);
      onKey(false);
    },
    child: Tooltip(
      message: label,
      excludeFromSemantics: true,
      // Allow a key to be held without opening a tooltip over the game.
      triggerMode: TooltipTriggerMode.manual,
      child: ExcludeSemantics(
        child: InkResponse(
          onTapDown: (_) => onKey(true),
          onTapUp: (_) => onKey(false),
          onTapCancel: onCancel ?? () => onKey(false),
          onTap: () {},
          canRequestFocus: false,
          enableFeedback: false,
          child: SizedBox.square(dimension: 44, child: Center(child: glyph)),
        ),
      ),
    ),
  );
}

Future<String?> showGameTextInput(BuildContext context) => showDialog<String>(
  context: context,
  builder: (context) => const _GameTextDialog(),
);

class _GameTextDialog extends StatefulWidget {
  const _GameTextDialog();

  @override
  State<_GameTextDialog> createState() => _GameTextDialogState();
}

class _GameTextDialogState extends State<_GameTextDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(tr(context, 'Type text', '输入文字')),
    content: TextField(
      controller: _text,
      autofocus: true,
      textInputAction: TextInputAction.send,
      decoration: InputDecoration(labelText: tr(context, 'Text', '文字')),
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr(context, 'Cancel', '取消')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: Text(tr(context, 'Send', '发送')),
      ),
    ],
  );
}
