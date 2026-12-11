import 'dart:async';

import 'package:aether_player/game_text_settings_panel.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'keeps the latest encoding and imports or resets a portable font',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final firstEncoding = Completer<void>();
      final writes = <String>[];
      var encoding = '';
      var font = '';
      Map<String, Object> data() => {
        'encoding': encoding,
        'encodings': ['', 'CP932', 'GBK'],
        'fontName': font,
        'fontAvailable': true,
      };
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        switch (call.method) {
          case 'gameTextSettings':
            return data();
          case 'setGameEncoding':
            final selected = (call.arguments as Map)['encoding'] as String;
            writes.add(selected);
            if (writes.length == 1) await firstEncoding.future;
            encoding = selected;
            return data();
          case 'chooseGameFont':
            return {'path': '/font.ttf', 'bookmark': 'authorized'};
          case 'importGameFont':
            expect(call.arguments, {
              'path': '/game',
              'sourcePath': '/font.ttf',
              'sourceBookmark': 'authorized',
            });
            font = 'font.ttf';
            return data();
          case 'resetGameFont':
            font = '';
            return data();
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(runtimeChannel, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GameTextSettingsPanel(
              game: const GameEntry(
                path: '/game',
                title: 'Game',
                runtime: 'onscripter',
              ),
              busy: false,
              onBusyChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      DropdownButton<String> dropdown() =>
          tester.widget(find.byKey(const Key('game-text-encoding')));
      dropdown().onChanged!('CP932');
      await tester.pump();
      dropdown().onChanged!('GBK');
      await tester.pump();
      expect(dropdown().value, 'GBK');
      expect(writes, ['CP932']);
      firstEncoding.complete();
      await tester.pumpAndSettle();
      expect(writes, ['CP932', 'GBK']);
      expect(dropdown().value, 'GBK');

      await tester.tap(find.text('Choose font file'));
      await tester.pumpAndSettle();
      expect(find.text('font.ttf'), findsOneWidget);
      await tester.tap(find.text('Use default font'));
      await tester.pumpAndSettle();
      expect(find.text('Default font'), findsOneWidget);
    },
  );
}
