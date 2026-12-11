import 'dart:async';

import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/runtime_text_editor.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

RuntimeTextInputState _state(int revision, TextEditingValue value) =>
    RuntimeTextInputState(
      revision: revision,
      imeActive: true,
      hasAttention: true,
      attention: Offset.zero,
      editingValue: value,
    );

const _seed = TextEditingValue(
  text: 'A😀B',
  selection: TextSelection(baseOffset: 3, extentOffset: 1),
);

Widget _app(
  RuntimeTextInputState input,
  Future<RuntimeTextInputState?> Function(Map<String, Object>) apply, {
  VoidCallback? onBackspace,
}) => MaterialApp(
  home: Scaffold(
    body: RuntimeTextEditor(
      input: input,
      apply: apply,
      onKey: (_) => KeyEventResult.ignored,
      onDone: () {},
      onBackspace: onBackspace ?? () {},
    ),
  ),
);

void main() {
  testWidgets(
    'mobile playback keyboard follows in-game focus even in direct mode',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final inputs = <Object?>[];
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        if (call.method == 'open') return {'textureId': 42, 'session': 11};
        if (call.method == 'input') inputs.add(call.arguments);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(runtimeChannel, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: '/kirikiri',
              runtime: 'kirikiri',
              title: 'KiriKiri',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      Future<void> event(String method, Map<String, Object> payload) async {
        await messenger.handlePlatformMessage(
          runtimeChannel.name,
          runtimeChannel.codec.encodeMethodCall(MethodCall(method, payload)),
          (_) {},
        );
        await tester.pumpAndSettle();
      }

      await event('frameSize', {'width': 640, 'height': 480});
      final focus = {
        'session': 11,
        'revision': 1,
        'attention': true,
        'imeActive': false,
        'x': 50,
        'y': 75,
        'canEdit': false,
        'selectionStart': 0,
        'selectionEnd': 0,
      };
      await event('gameTextInputState', {...focus, 'session': 12});
      expect(find.byType(RuntimeTextEditor), findsNothing);
      await event('gameTextInputState', focus);
      expect(find.byType(RuntimeTextEditor), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      const arrow = LogicalKeyboardKey.arrowLeft;
      await tester.sendKeyDownEvent(arrow);
      await tester.sendKeyRepeatEvent(arrow);
      await tester.sendKeyUpEvent(arrow);
      expect(inputs, isEmpty);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(selection: TextSelection.collapsed(offset: 0)),
      );
      await tester.pumpAndSettle();
      expect(inputs, [
        {'type': 5, 'key': 8},
        {'type': 6, 'key': 8},
      ]);
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pumpAndSettle();
      expect(find.byType(RuntimeTextEditor), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pumpAndSettle();
      expect(find.byType(RuntimeTextEditor), findsOneWidget);
      await event('gameTextInputState', {
        ...focus,
        'revision': 2,
        'attention': false,
      });
      expect(find.byType(RuntimeTextEditor), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'direct editor preserves erases and typing during a pending commit',
    (tester) async {
      const direct = RuntimeTextInputState(
        revision: 1,
        imeActive: true,
        hasAttention: false,
        attention: Offset.zero,
        editingValue: null,
      );
      final first = Completer<RuntimeTextInputState?>();
      final events = <String>[];
      await tester.pumpWidget(
        _app(direct, (edit) {
          events.add(edit['replacement'] as String);
          return events.length == 1 ? first.future : Future.value(direct);
        }, onBackspace: () => events.add('Backspace')),
      );
      await tester.pumpAndSettle();
      final field = tester.widget<EditableText>(find.byType(EditableText));
      final marker = field.controller.text;
      void type(String text) => tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
      );
      type('${marker}😀');
      await tester.pump();
      type(marker); // Delete the pending scalar.
      type(''); // Delete once more against the marker.
      type('${marker}語');
      expect(events, ['😀']);
      first.complete(direct);
      await tester.pumpAndSettle();
      expect(events, ['😀', 'Backspace', 'Backspace', '語']);
      expect(field.controller.text, marker);
    },
  );

  testWidgets('a newer focus revision discards queued direct erases', (
    tester,
  ) async {
    RuntimeTextInputState direct(int revision) => RuntimeTextInputState(
      revision: revision,
      imeActive: true,
      hasAttention: false,
      attention: Offset.zero,
      editingValue: null,
    );
    final old = direct(1), current = direct(2);
    final first = Completer<RuntimeTextInputState?>();
    final events = <Object>[];
    Future<RuntimeTextInputState?> apply(Map<String, Object> edit) {
      events.add([edit['revision'], edit['replacement']]);
      return events.length == 1 ? first.future : Future.value(current);
    }

    void type(String text) => tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    void erase() => events.add('Backspace');
    await tester.pumpWidget(_app(old, apply, onBackspace: erase));
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    final marker = field.controller.text;
    type('${marker}A');
    type(marker);
    await tester.pumpWidget(_app(current, apply, onBackspace: erase));
    first.complete(old);
    await tester.pumpAndSettle();
    type('${marker}B');
    await tester.pumpAndSettle();
    expect(events, [
      [1, 'A'],
      [2, 'B'],
    ]);
    expect(field.controller.text, marker);
  });

  testWidgets('commits composition once and replaces a full emoji', (
    tester,
  ) async {
    final edits = <Map<String, Object>>[];
    const committed = TextEditingValue(
      text: 'A日本B',
      selection: TextSelection.collapsed(offset: 3),
    );
    await tester.pumpWidget(
      _app(_state(1, _seed), (edit) async {
        edits.add(edit);
        return _state(2, committed);
      }),
    );
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.value, _seed);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'AにB',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 1, end: 2),
      ),
    );
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'A日本B',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3),
      ),
    );
    await tester.pump();
    expect(edits, isEmpty);

    tester.testTextInput.updateEditingValue(committed);
    await tester.pumpAndSettle();
    expect(edits, [
      {
        'revision': 1,
        'replaceStart': 1,
        'replaceEnd': 3,
        'replacement': '日本',
        'selectionStart': 3,
        'selectionEnd': 3,
      },
    ]);
    expect(field.controller.value, committed);
  });

  testWidgets('preserves later text intent while a commit is in flight', (
    tester,
  ) async {
    final edits = <Map<String, Object>>[];
    final first = Completer<RuntimeTextInputState?>();
    const afterFirst = TextEditingValue(
      text: 'A😃B',
      selection: TextSelection.collapsed(offset: 3),
    );
    const afterSecond = TextEditingValue(
      text: 'A😃中B',
      selection: TextSelection.collapsed(offset: 4),
    );
    await tester.pumpWidget(
      _app(_state(1, _seed), (edit) {
        edits.add(edit);
        return edits.length == 1
            ? first.future
            : Future.value(_state(3, afterSecond));
      }),
    );
    await tester.pumpAndSettle();
    tester.testTextInput.updateEditingValue(afterFirst);
    await tester.pump();
    tester.testTextInput.updateEditingValue(afterSecond);
    await tester.pump();
    expect(edits.single['replaceStart'], 1);
    expect(edits.single['replaceEnd'], 3);
    first.complete(_state(2, afterFirst));
    await tester.pumpAndSettle();
    expect(edits.last, {
      'revision': 2,
      'replaceStart': 3,
      'replaceEnd': 3,
      'replacement': '中',
      'selectionStart': 4,
      'selectionEnd': 4,
    });
    expect(edits, hasLength(2));
  });

  testWidgets('a newer game selection replaces uncommitted IME text', (
    tester,
  ) async {
    final edits = <Map<String, Object>>[];
    Future<RuntimeTextInputState?> apply(Map<String, Object> edit) async {
      edits.add(edit);
      return null;
    }

    await tester.pumpWidget(_app(_state(1, _seed), apply));
    await tester.pumpAndSettle();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'AにB',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 1, end: 2),
      ),
    );
    await tester.pump();
    const gameMovedCaret = TextEditingValue(
      text: 'A😀B',
      selection: TextSelection.collapsed(offset: 4),
    );
    await tester.pumpWidget(_app(_state(2, gameMovedCaret), apply));
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.value, gameMovedCaret);
    expect(edits, isEmpty);
  });
}
