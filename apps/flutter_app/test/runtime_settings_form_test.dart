import 'dart:convert';

import 'package:aether_player/runtime_settings_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a native confirmation can return its cancel action', (
    tester,
  ) async {
    final response = await _openForm(tester, [
      {'kind': 'button', 'id': '1', 'text': 'OK'},
      {'kind': 'button', 'id': '2', 'text': 'Cancel'},
    ]);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(response.single, {'result': '2', 'values': <String, Object>{}});
  });

  testWidgets('a native shortcut form returns text with its action', (
    tester,
  ) async {
    final response = await _openForm(tester, [
      {'kind': 'multiline', 'id': 'profile', 'value': 'keys=0'},
      {'kind': 'button', 'id': 'defaults', 'text': 'Reset defaults'},
      {'kind': 'button', 'id': 'apply', 'text': 'Apply'},
    ]);
    await tester.enterText(find.byType(TextFormField), 'flags=0x1\nkeys=0');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(response.single, {
      'result': 'apply',
      'values': {'profile': 'flags=0x1\nkeys=0'},
    });
  });

  testWidgets('native settings return the selected option index', (
    tester,
  ) async {
    final response = await _openForm(tester, [
      {'kind': 'label', 'text': 'Quality'},
      {
        'kind': 'select',
        'id': 'quality',
        'options': ['Low', 'High'],
        'selected': 0,
      },
      {'kind': 'button', 'id': '1', 'text': 'OK'},
      {'kind': 'button', 'id': '2', 'text': 'Cancel'},
    ]);
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(response.single, {
      'result': '1',
      'values': {'quality': 1},
    });
  });

  testWidgets('native defaults reset only the visible settings page', (
    tester,
  ) async {
    final response = await _openForm(tester, [
      {
        'kind': 'tabs',
        'id': '1048',
        'options': ['System', 'Sound'],
        'selected': 0,
      },
      {
        'kind': 'check',
        'id': '0_1005',
        'text': 'Fast skip',
        'value': false,
        'default': false,
        'page': 0,
      },
      {
        'kind': 'radio',
        'id': '1_1054',
        'text': 'Window',
        'group': 'display',
        'value': false,
        'default': true,
        'page': 1,
      },
      {
        'kind': 'radio',
        'id': '1_1055',
        'text': 'Full screen',
        'group': 'display',
        'value': true,
        'default': false,
        'page': 1,
      },
      {
        'kind': 'slider',
        'id': '1_1001',
        'text': 'Volume',
        'max': 100,
        'value': 20,
        'default': 65,
        'page': 1,
      },
      {'kind': 'button', 'id': '1', 'text': 'OK'},
      {
        'kind': 'button',
        'id': '1000',
        'text': 'Defaults',
        'action': 'defaults',
      },
    ]);
    await tester.tap(find.text('Fast skip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sound'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Defaults'));
    await tester.pumpAndSettle();
    expect(response, isEmpty);
    expect(tester.widget<Slider>(find.byType(Slider)).value, 65);
    await tester.tap(find.text('Full screen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(response.single, {
      'result': '1',
      'values': {
        '1048': 1,
        '0_1005': true,
        '1_1054': false,
        '1_1055': true,
        '1_1001': 65,
      },
    });
  });

  testWidgets(
    'slot pages request thumbnails by slot and submit the row index',
    (tester) async {
      final previews = <int?>[];
      final response = await _openForm(tester, [
        {
          'kind': 'tabs',
          'id': '1048',
          'options': ['Page 1', 'Auto / Quick'],
          'selected': 0,
        },
        {
          'kind': 'slot_list',
          'id': '1010',
          'columns': ['No', 'Chapter', 'Comment', 'Date'],
          'rows': [
            [
              {
                'slot': 101,
                'selectable': true,
                'cells': ['1', 'Chapter one', '', '2026-12-05'],
              },
            ],
            [
              {
                'slot': 10001,
                'selectable': false,
                'cells': ['Auto', '', '', ''],
              },
              {
                'slot': 10003,
                'selectable': true,
                'cells': ['Q 01', 'Chapter two', '', '2026-12-05'],
              },
            ],
          ],
        },
        {'kind': 'preview', 'id': '1051'},
        {'kind': 'button', 'id': '1', 'text': 'Load'},
        {'kind': 'button', 'id': '2', 'text': 'Cancel'},
      ], onSlotPreview: previews.add);
      final load = find.widgetWithText(FilledButton, 'Load');
      expect(tester.widget<FilledButton>(load).onPressed, isNull);
      await tester.tap(find.text('Chapter one'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto / Quick'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(load).onPressed, isNull);
      await tester.tap(find.text('Auto'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(load).onPressed, isNull);
      await tester.tap(find.text('Chapter two'));
      await tester.pumpAndSettle();
      expect(previews, [101, null, null, 10003]);
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(response.single, {
        'result': '1',
        'values': {'1048': 1, '1010': 1},
      });
    },
  );
}

Future<List<Object?>> _openForm(
  WidgetTester tester,
  List<Map<String, Object>> items, {
  ValueChanged<int?>? onSlotPreview,
}) async {
  final response = <Object?>[];
  final argument = jsonEncode({'title': 'Runtime form', 'items': items});
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async {
              final result = await showDialog<String>(
                context: context,
                builder: (_) => runtimeSettingsForm(
                  argument,
                  onSlotPreview: onSlotPreview,
                )!,
              );
              response.add(result == null ? null : jsonDecode(result));
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return response;
}
