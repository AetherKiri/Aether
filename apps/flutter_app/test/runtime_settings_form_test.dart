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
}

Future<List<Object?>> _openForm(
  WidgetTester tester,
  List<Map<String, Object>> items,
) async {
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
                builder: (_) => runtimeSettingsForm(argument)!,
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
