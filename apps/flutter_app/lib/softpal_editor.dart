import 'package:flutter/material.dart';

String limitSoftPalName(String value, int limit) {
  var units = 0;
  final result = StringBuffer();
  for (final codePoint in value.runes) {
    units += codePoint < 0x80 || (codePoint >= 0xff61 && codePoint <= 0xff9f)
        ? 1
        : 2;
    if (units > limit) break;
    result.writeCharCode(codePoint);
  }
  return result.toString();
}

class SoftPalStandDialog extends StatefulWidget {
  const SoftPalStandDialog({
    super.key,
    required this.fields,
    required this.title,
    required this.nameLabel,
    required this.textLabel,
    required this.cancel,
    required this.confirm,
  });

  final Map<String, String> fields;
  final String title;
  final String nameLabel;
  final String textLabel;
  final String cancel;
  final String confirm;

  @override
  State<SoftPalStandDialog> createState() => _SoftPalStandDialogState();
}

class _SoftPalStandDialogState extends State<SoftPalStandDialog> {
  late final _name = TextEditingController(text: widget.fields['name']);
  late final _text = TextEditingController(text: widget.fields['text']);
  late final _options = (widget.fields['options'] ?? '')
      .split('\n')
      .where((option) => option.isNotEmpty)
      .toList();

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    scrollable: true,
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_options.isNotEmpty)
            DropdownButtonFormField<int>(
              decoration: InputDecoration(labelText: widget.nameLabel),
              isExpanded: true,
              items: [
                for (final (index, option) in _options.indexed)
                  DropdownMenuItem(value: index, child: Text(option)),
              ],
              onChanged: (selected) {
                if (selected != null) _name.text = _options[selected];
              },
            ),
          TextField(
            key: const Key('softpal-stand-name'),
            controller: _name,
            decoration: InputDecoration(labelText: widget.nameLabel),
          ),
          TextField(
            key: const Key('softpal-stand-text'),
            controller: _text,
            autofocus: true,
            minLines: 4,
            maxLines: 8,
            decoration: InputDecoration(
              labelText: widget.textLabel,
              helperText:
                  "${widget.fields['text_width'] ?? '0'} × "
                  "${widget.fields['line_limit'] ?? '0'}",
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.cancel),
      ),
      FilledButton(
        key: const Key('softpal-stand-confirm'),
        onPressed: () => Navigator.pop(
          context,
          'accepted=1&name=${Uri.encodeComponent(_name.text)}'
          '&text=${Uri.encodeComponent(_text.text)}',
        ),
        child: Text(widget.confirm),
      ),
    ],
  );
}
