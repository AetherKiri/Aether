import 'dart:async';

import 'package:aether_player/game_details_page.dart';
import 'package:aether_player/game_mods_page.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const game = GameEntry(
    path: '/games/alice',
    title: 'AliceSoft game',
    runtime: 'xsystem4',
    bookmark: 'game-bookmark',
  );
  final channel =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => channel.setMockMethodCallHandler(runtimeChannel, null));

  testWidgets('keeps the installed list through cancellation and errors', (
    tester,
  ) async {
    const original = {'id': '101-1', 'name': 'First MOD'};
    const added = {'id': '102-2', 'name': 'Second MOD'};
    final calls = <MethodCall>[];
    final installation = Completer<Object?>();
    var fileChoices = 0;
    channel.setMockMethodCallHandler(runtimeChannel, (call) async {
      calls.add(call);
      if (call.method == 'installXsystemMod') {
        if (call.arguments['folder'] == true) return installation.future;
        if (++fileChoices == 1) return null;
        return {
          'ok': true,
          'mods': [original, added],
        };
      }
      if (call.method == 'xsystemMods') {
        if (call.arguments['operation'] == 'uninstall') {
          return {'ok': true, 'mods': []};
        }
        return {
          'ok': true,
          'mods': [original],
        };
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: GameModsPage(game: game)));
    await tester.pumpAndSettle();
    expect(find.text('First MOD'), findsOneWidget);

    await tester.tap(find.text('Choose file or archive'));
    await tester.pumpAndSettle();
    expect(find.text('First MOD'), findsOneWidget);

    await tester.tap(find.text('Choose folder'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('First MOD'), findsOneWidget);
    final remove = find.widgetWithText(TextButton, 'Remove');
    expect(tester.widget<TextButton>(remove).onPressed, isNull);
    installation.complete({'ok': false, 'error': 'invalid_archive'});
    await tester.pumpAndSettle();
    expect(find.textContaining('Cannot open this archive'), findsOneWidget);
    await tester.tap(find.text('Refresh list'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cannot open this archive'), findsNothing);

    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text('No MODs installed'), findsOneWidget);
    expect(calls.first.arguments, {
      'path': game.path,
      'bookmark': game.bookmark,
      'runtime': game.runtime,
      'operation': 'list',
    });
    expect(calls.last.arguments, containsPair('modId', '101-1'));
    await tester.tap(find.text('Choose file or archive'));
    await tester.pumpAndSettle();
    expect(find.text('Second MOD'), findsOneWidget);
    expect(find.text('No MODs installed'), findsNothing);
  });

  testWidgets(
    'details only shows the native MOD route when available',
    (tester) async {
      var available = false;
      channel.setMockMethodCallHandler(runtimeChannel, (call) async {
        if (call.method == 'xsystemModsAvailable') return available;
        if (call.method == 'xsystemMods') return {'ok': true, 'mods': []};
        return null;
      });
      Future<void> showDetails(Key key) async {
        await tester.pumpWidget(
          MaterialApp(
            home: GameDetailsPage(
              key: key,
              game: game,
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

      await showDetails(const ValueKey(false));
      expect(find.text('MOD manager'), findsNothing);
      available = true;
      await showDetails(const ValueKey(true));
      final entry = find.text('MOD manager');
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(GameModsPage), findsOneWidget);
      expect(find.text('No MODs installed'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );
}
