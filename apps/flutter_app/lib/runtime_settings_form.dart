import 'dart:convert';

import 'package:flutter/material.dart';

/// Presents the ordered label/select fields of a native settings request.
Widget? runtimeSettingsForm(String argument) {
  final Object? form;
  try {
    form = jsonDecode(argument);
  } on FormatException {
    return null;
  }
  if (form is! Map || form['title'] is! String || form['items'] is! List) {
    return null;
  }
  final title = form['title'] as String;
  final items = form['items'] as List;
  if (items.isEmpty || items.length > 256) return null;
  final fields = <({String id, String label, List<String> options})>[];
  final values = <String, int>{};
  final actions = <String, String>{};
  String? label;
  for (final item in items) {
    if (item is! Map) return null;
    switch (item['kind']) {
      case 'label':
        if (label != null || item['text'] is! String) return null;
        label = item['text'] as String;
      case 'select':
        final id = item['id'];
        final options = item['options'];
        final selected = item['selected'];
        if (label == null ||
            id is! String ||
            id.isEmpty ||
            values.containsKey(id) ||
            options is! List ||
            options.isEmpty ||
            options.length > 4096 ||
            options.any((option) => option is! String) ||
            selected is! int ||
            selected < 0 ||
            selected >= options.length) {
          return null;
        }
        fields.add((id: id, label: label, options: options.cast<String>()));
        values[id] = selected;
        label = null;
      case 'button':
        final id = item['id'];
        final text = item['text'];
        if ((id != '1' && id != '2') ||
            text is! String ||
            actions.containsKey(id)) {
          return null;
        }
        actions[id as String] = text;
      default:
        return null;
    }
  }
  if (label != null || fields.isEmpty || actions.length != 2) return null;

  return StatefulBuilder(
    builder: (context, setState) => AlertDialog(
      title: Text(title),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final field in fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: DropdownButtonFormField<int>(
                  key: ValueKey('runtime-setting-${field.id}'),
                  initialValue: values[field.id],
                  isExpanded: true,
                  decoration: InputDecoration(labelText: field.label),
                  items: [
                    for (final (index, option) in field.options.indexed)
                      DropdownMenuItem(value: index, child: Text(option)),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => values[field.id] = value);
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(actions['2']!),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            jsonEncode({'result': '1', 'values': values}),
          ),
          child: Text(actions['1']!),
        ),
      ],
    ),
  );
}
