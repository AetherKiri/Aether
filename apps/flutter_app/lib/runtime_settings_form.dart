import 'dart:convert';

import 'package:flutter/material.dart';

/// Presents native settings, confirmation and text forms.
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
  final fields = <Widget>[];
  final values = <String, Object>{};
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
        fields.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: DropdownButtonFormField<int>(
              key: ValueKey('runtime-setting-$id'),
              initialValue: selected,
              isExpanded: true,
              decoration: InputDecoration(labelText: label),
              items: [
                for (final (index, option) in options.cast<String>().indexed)
                  DropdownMenuItem(value: index, child: Text(option)),
              ],
              onChanged: (value) {
                if (value != null) values[id] = value;
              },
            ),
          ),
        );
        values[id] = selected;
        label = null;
      case 'multiline':
        final id = item['id'];
        final value = item['value'];
        if (label != null ||
            id is! String ||
            id.isEmpty ||
            values.containsKey(id) ||
            value is! String) {
          return null;
        }
        values[id] = value;
        fields.add(
          TextFormField(
            key: ValueKey('runtime-setting-$id'),
            initialValue: value,
            minLines: 1,
            maxLines: 6,
            onChanged: (value) => values[id] = value,
          ),
        );
      case 'button':
        final id = item['id'];
        final text = item['text'];
        if (id is! String ||
            id.isEmpty ||
            text is! String ||
            actions.containsKey(id)) {
          return null;
        }
        actions[id] = text;
      default:
        return null;
    }
  }
  if (label != null || actions.isEmpty) return null;

  return AlertDialog(
    title: Text(title),
    scrollable: true,
    content: fields.isEmpty
        ? null
        : SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: fields),
          ),
    actions: [
      for (final action in actions.entries)
        Builder(
          builder: (context) {
            void submit() => Navigator.pop(
              context,
              jsonEncode({'result': action.key, 'values': values}),
            );
            final caption = Text(action.value);
            return switch (action.key) {
              '1' ||
              'accept' ||
              'apply' => FilledButton(onPressed: submit, child: caption),
              _ => TextButton(onPressed: submit, child: caption),
            };
          },
        ),
    ],
  );
}
