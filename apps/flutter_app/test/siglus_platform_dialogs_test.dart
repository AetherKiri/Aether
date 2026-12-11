import 'dart:async';
import 'dart:convert';

import 'package:aether_player/siglus_platform_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _preview = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+tm1sAAAAASUVORK5CYII=',
);

void main() {
  testWidgets(
    'Siglus share requires an explicit action and opt-in attachment',
    (tester) async {
      final reply = await _open(
        tester,
        SiglusShareDialog(text: 'initial', preview: _preview),
      );
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false,
      );
      await tester.enterText(find.byType(TextField), 'edited');
      expect(reply, isEmpty);
      await tester.tap(find.text('Attach screenshot'));
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(reply.single, {'text': 'edited', 'image': true});
    },
  );

  testWidgets('Siglus share cancellation has no reply payload', (tester) async {
    final reply = await _open(tester, const SiglusShareDialog(text: 'draft'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(reply.single, isNull);
  });

  testWidgets('Siglus screenshot saves after export and can retry in place', (
    tester,
  ) async {
    final saves = <Completer<bool?>>[];
    final reply = await _open(
      tester,
      SiglusShareDialog(
        text: 'draft',
        preview: _preview,
        onSaveScreenshot: () {
          final save = Completer<bool?>();
          saves.add(save);
          return save.future;
        },
      ),
    );
    final save = find.widgetWithText(TextButton, 'Save screenshot…');
    await tester.enterText(find.byType(TextField), 'keep the draft');
    for (final result in [null, false, true]) {
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Saving screenshot…'), findsOneWidget);
      expect(tester.widget<TextButton>(save).onPressed, isNull);
      expect(find.text('Screenshot saved.'), findsNothing);
      saves.last.complete(result);
      await tester.pumpAndSettle();
      expect(find.text('Saving screenshot…'), findsNothing);
      expect(
        find.text('Could not save screenshot.'),
        result == false ? findsOneWidget : findsNothing,
      );
      expect(
        find.text('Screenshot saved.'),
        result == true ? findsOneWidget : findsNothing,
      );
      expect(reply, isEmpty);
    }
    expect(saves, hasLength(3));
    expect(find.text('keep the draft'), findsOneWidget);
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      false,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(reply.single, isNull);
  });

  testWidgets('Siglus gamepad saves all slots and preserves unknown VKs', (
    tester,
  ) async {
    final bindings = List<int>.filled(32, 0);
    bindings[31] = 88;
    final reply = await _open(
      tester,
      SiglusBindingsDialog(bindings: bindings, devices: []),
    );
    await tester.tap(find.byKey(const ValueKey('siglus-binding-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Decide / Enter').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(reply.single, [13, ...List<int>.filled(30, 0), 88]);
    expect(bindings.first, 0);
  });

  testWidgets('Siglus gamepad bindings support directional focus and select', (
    tester,
  ) async {
    await _open(
      tester,
      SiglusBindingsDialog(bindings: List<int>.filled(32, 0), devices: []),
    );
    Key? focusedBinding() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<DropdownButtonFormField<int>>()
        ?.key;
    expect(focusedBinding(), const ValueKey('siglus-binding-0'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(focusedBinding(), const ValueKey('siglus-binding-1'));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Decide / Enter'), findsOneWidget);
  });
}

Future<List<Object?>> _open(WidgetTester tester, Widget dialog) async {
  final results = <Object?>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => results.add(
            await showDialog<Object?>(context: context, builder: (_) => dialog),
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return results;
}
