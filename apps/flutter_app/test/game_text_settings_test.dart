import 'dart:async';

import 'package:aether_player/game_details_page.dart';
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
              'runtime': 'onscripter',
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

  testWidgets('can reset an inherited legacy encoding to automatic', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var inherited = true;
    messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
      if (call.method == 'setGameEncoding') {
        expect((call.arguments as Map)['encoding'], '');
        inherited = false;
      }
      return {
        'encodings': ['', 'GBK', 'CP932'],
        'encoding': '',
        'legacyEncoding': inherited ? 'GBK' : '',
        'supportsFont': false,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(runtimeChannel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GameTextSettingsPanel(
            game: const GameEntry(
              path: '/game',
              title: 'Game',
              runtime: 'systemc',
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
    expect(find.text('From the old library (GBK)'), findsOneWidget);
    expect(dropdown().value, isNull);
    dropdown().onChanged!('');
    await tester.pumpAndSettle();
    expect(inherited, isFalse);
    expect(dropdown().value, '');
    expect(find.text('From the old library (GBK)'), findsNothing);
  });

  testWidgets('imports a game encoding file and clears its fallback', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var imported = false;
    var cancelled = true;
    final operations = <String>[];
    messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
      operations.add(call.method);
      if (call.method == 'chooseGameTextTransfer') {
        return cancelled
            ? null
            : {'path': '/transfer.json', 'bookmark': 'grant'};
      }
      if (call.method == 'importGameTextTransfer') {
        expect(call.arguments, {
          'path': '/external/game',
          'runtime': 'systemc',
          'sourcePath': '/transfer.json',
          'sourceBookmark': 'grant',
        });
        imported = true;
      }
      if (call.method == 'clearGameTextTransfer') imported = false;
      return {
        'encoding': '',
        'encodings': ['', 'GBK'],
        'legacyEncoding': imported ? 'GBK' : '',
        'canImportLegacyTransfer': !imported,
        'hasLegacyTransfer': imported,
        'supportsFont': false,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(runtimeChannel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GameTextSettingsPanel(
            game: const GameEntry(
              path: '/external/game',
              title: 'Game',
              runtime: 'systemc',
            ),
            busy: false,
            onBusyChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.text('Import legacy encoding');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(operations, ['gameTextSettings', 'chooseGameTextTransfer']);

    cancelled = false;
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('From the old library (GBK)'), findsOneWidget);
    expect(button, findsNothing);
    final dropdown = tester.widget<DropdownButton<String>>(
      find.byKey(const Key('game-text-encoding')),
    );
    dropdown.onChanged!('');
    await tester.pumpAndSettle();
    expect(operations.last, 'clearGameTextTransfer');
    expect(operations, isNot(contains('setGameEncoding')));
    expect(button, findsOneWidget);
  });

  testWidgets(
    'game details displays only the selected runtime’s native text capabilities',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requested = <String>[];
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        if (call.method != 'gameTextSettings') return null;
        final runtime = (call.arguments as Map)['runtime'] as String;
        requested.add(runtime);
        return switch (runtime) {
          'kaguya' => {
            'encoding': 'GBK',
            'encodings': ['', 'CP932', 'GBK', 'UTF-8'],
            'supportsFont': false,
          },
          'entisgls' => {
            'encodings': [''],
            'supportsFont': true,
          },
          _ => {'encodings': [], 'supportsFont': false},
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(runtimeChannel, null),
      );

      Future<void> openDetails(String runtime) async {
        await tester.pumpWidget(
          MaterialApp(
            home: GameDetailsPage(
              key: ValueKey(runtime),
              game: GameEntry(
                path: '/game/$runtime',
                title: 'Game',
                runtime: runtime,
              ),
              rename: (_) async => true,
              setLaunchFile: (_) async => true,
              coverChanged: () {},
              recordSaveBackup: (_) async => true,
              backgroundEffects: false,
              startGame: (_) {},
              removeGame: () async => true,
              appPlayback: defaultPlaybackPreferences,
              changePlayback: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final encoding = find.byKey(const Key('game-text-encoding'));
      final font = find.text('Choose font file');

      await openDetails('kaguya');
      expect(tester.widget<DropdownButton<String>>(encoding).value, 'GBK');
      expect(font, findsNothing);
      await openDetails('entisgls');
      expect(encoding, findsNothing);
      expect(font, findsOneWidget);
      await openDetails('cmvs');
      expect(encoding, findsNothing);
      expect(font, findsNothing);
      expect(requested, ['kaguya', 'entisgls', 'cmvs']);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );
}
