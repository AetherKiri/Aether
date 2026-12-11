import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'astryx.dart';

class SiglusShareDialog extends StatefulWidget {
  const SiglusShareDialog({
    super.key,
    required this.text,
    this.preview,
    this.onSaveScreenshot,
  });

  final String text;
  final Uint8List? preview;
  final Future<bool?> Function()? onSaveScreenshot;

  @override
  State<SiglusShareDialog> createState() => _SiglusShareDialogState();
}

class _SiglusShareDialogState extends State<SiglusShareDialog> {
  late final _text = TextEditingController(text: widget.text);
  bool _attach = false;
  bool _saving = false;
  bool? _saved;

  Future<void> _saveScreenshot() async {
    setState(() {
      _saving = true;
      _saved = null;
    });
    bool? saved;
    try {
      saved = await widget.onSaveScreenshot!();
    } on Exception {
      saved = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = saved;
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(tr(context, 'Share from Siglus', '从 Siglus 分享')),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _text,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(
                labelText: tr(context, 'Text to share', '分享内容'),
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (widget.preview case final preview?) ...[
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: Image.memory(preview, fit: BoxFit.contain),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr(context, 'Attach screenshot', '附上截图')),
                value: _attach,
                onChanged: (selected) =>
                    setState(() => _attach = selected == true),
              ),
            ],
            if (_saving || _saved != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _saving
                      ? tr(context, 'Saving screenshot…', '正在保存截图…')
                      : _saved == true
                      ? tr(context, 'Screenshot saved.', '截图已保存。')
                      : tr(context, 'Could not save screenshot.', '无法保存截图。'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (widget.preview != null && widget.onSaveScreenshot != null)
          TextButton(
            onPressed: _saving ? null : _saveScreenshot,
            child: Text(tr(context, 'Save screenshot…', '保存截图…')),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(tr(context, 'Cancel', '取消')),
        ),
        FilledButton(
          onPressed: _saving || (_text.text.trim().isEmpty && !_attach)
              ? null
              : () => Navigator.pop(context, {
                  'text': _text.text,
                  'image': _attach,
                }),
          child: Text(tr(context, 'Share', '分享')),
        ),
      ],
    ),
  );
}

class SiglusBindingsDialog extends StatefulWidget {
  const SiglusBindingsDialog({
    super.key,
    required this.bindings,
    required this.devices,
  });

  final List<int> bindings;
  final List<String> devices;

  @override
  State<SiglusBindingsDialog> createState() => _SiglusBindingsDialogState();
}

class _SiglusBindingsDialogState extends State<SiglusBindingsDialog> {
  late final _bindings = List<int>.of(widget.bindings);

  @override
  Widget build(BuildContext context) {
    final actions = <int, String>{
      0: tr(context, 'Raw only', '仅原始手柄'),
      13: tr(context, 'Decide / Enter', '确认 / 回车'),
      27: tr(context, 'Cancel / Escape', '取消 / 退出键'),
      32: tr(context, 'Space', '空格'),
      17: tr(context, 'Skip / Control', '跳过 / Control'),
      9: 'Tab',
      33: tr(context, 'Page Up', '向上翻页'),
      34: tr(context, 'Page Down', '向下翻页'),
      37: tr(context, 'Left', '左'),
      38: tr(context, 'Up', '上'),
      39: tr(context, 'Right', '右'),
      40: tr(context, 'Down', '下'),
    };
    return AlertDialog(
      title: Text(tr(context, 'Siglus gamepad bindings', 'Siglus 手柄绑定')),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                widget.devices.isEmpty
                    ? tr(context, 'No gamepad connected', '未连接手柄')
                    : widget.devices.join(', '),
              ),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _bindings.length,
                itemBuilder: (context, button) {
                  final selected = _bindings[button];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: DropdownButtonFormField<int>(
                      key: ValueKey('siglus-binding-$button'),
                      autofocus: button == 0,
                      initialValue: selected,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: tr(
                          context,
                          'Button ${button + 1}',
                          '按键 ${button + 1}',
                        ),
                      ),
                      items: [
                        for (final action in actions.entries)
                          DropdownMenuItem(
                            value: action.key,
                            child: Text(action.value),
                          ),
                        if (!actions.containsKey(selected))
                          DropdownMenuItem(
                            value: selected,
                            child: Text(
                              'VK 0x${selected.toRadixString(16).toUpperCase().padLeft(2, '0')}',
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) _bindings[button] = value;
                      },
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr(context, 'Cancel', '取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _bindings),
          child: Text(tr(context, 'Save', '保存')),
        ),
      ],
    );
  }
}
