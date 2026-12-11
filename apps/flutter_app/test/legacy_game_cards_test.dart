import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'two direct files keep separate cards and use the new parent bookmark',
    (tester) async {
      const parent = '/authorized/several games';
      const firstFile = 'B-Game.HCB';
      const secondFile = 'A-Other.XP3';
      final calls = <MethodCall>[];
      String? stored;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      tester.binding.platformDispatcher.localeTestValue = const Locale('en');
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        messenger.setMockMethodCallHandler(runtimeChannel, null);
        tester.binding.platformDispatcher.clearLocaleTestValue();
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        calls.add(call);
        if (call.method == 'saveShell') {
          stored = call.arguments as String;
          return null;
        }
        return switch (call.method) {
          'loadShell' => stored,
          'nativeSessions' => ['rfvp', 'kirikiri'],
          'readLegacyGameCards' => [
            {
              'title': 'RFVP original',
              'directFile': firstFile,
              'launchFile': 'Decoy.HCB',
              'lastPlayed': 1700000000123,
              'playDurationSeconds': 150,
            },
            {
              'title': 'KiriKiri original',
              'directFile': secondFile,
              'lastPlayed': 0,
              'playDurationSeconds': 0,
            },
          ],
          'chooseFolder' => {'path': parent, 'bookmark': 'parent-grant'},
          'validateLaunchFile' => {
            'reason': '',
            'launchFile': (call.arguments as Map)['portableEntry'],
          },
          'inspect' => {
            'title': 'Detected title',
            'runtime': (call.arguments as Map)['directFile'] == firstFile
                ? 'rfvp'
                : 'kirikiri',
            'canPlay': true,
          },
          'open' => {'textureId': 12, 'session': 1},
          _ => null,
        };
      });
      await const ShellData(cards: false).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-game')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Godot game cards'));
      await tester.pumpAndSettle();

      for (final title in ['RFVP original', 'KiriKiri original']) {
        await tester.tap(
          find.descendant(
            of: find.widgetWithText(ListTile, title),
            matching: find.text('Choose containing folder'),
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(find.text('Added to library'), findsNWidgets(2));
      final games = (await ShellData.load()).games;
      expect(games.map((game) => game.path), [
        '$parent/$firstFile',
        '$parent/$secondFile',
      ]);
      expect(games.map((game) => game.directFile), [firstFile, secondFile]);
      expect(games.map((game) => game.bookmark), [
        'parent-grant',
        'parent-grant',
      ]);
      expect(games.map((game) => game.launchFile), [null, null]);
      expect(
        calls
            .where((call) => call.method == 'validateLaunchFile')
            .map((call) => call.arguments),
        [
          {
            'path': parent,
            'bookmark': 'parent-grant',
            'portableEntry': firstFile,
          },
          {
            'path': parent,
            'bookmark': 'parent-grant',
            'portableEntry': secondFile,
          },
        ],
      );
      expect(
        calls
            .where((call) => call.method == 'inspect')
            .map((call) => call.arguments),
        [
          {
            'path': '$parent/$firstFile',
            'bookmark': 'parent-grant',
            'directFile': firstFile,
          },
          {
            'path': '$parent/$secondFile',
            'bookmark': 'parent-grant',
            'directFile': secondFile,
          },
        ],
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('play-$parent/$firstFile')));
      await tester.pump();
      expect(calls.lastWhere((call) => call.method == 'open').arguments, {
        'path': '$parent/$firstFile',
        'bookmark': 'parent-grant',
        'directFile': firstFile,
        'defaultGameScaling': 'linear',
        'pluginLoadMode': 'krkrsdl3',
        'runtime': 'rfvp',
      });
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'links only authorized folders and keeps selected entries and history',
    (tester) async {
      const title = 'Original RFVP card';
      const originalEntry = 'B-Route.HCB';
      const pickedPath = '/authorized/old game';
      const existingPath = '/authorized/existing';
      const automaticPath = '/authorized/automatic';
      const existing = GameEntry(
        path: existingPath,
        title: 'My Flutter card',
        runtime: 'rfvp',
        launchFile: 'Keep.HCB',
        playDurationSeconds: 42,
      );
      const selectedCard = {
        'title': title,
        'locationName': 'Old game directory',
        'launchFile': originalEntry,
        'lastPlayed': 1700000000123,
        'playDurationSeconds': 150,
        'bookmark': 'old-bookmark',
        'path': '/untrusted/source',
        'runtime': 'onscripter',
      };
      final initial = [
        selectedCard,
        {...selectedCard, 'title': 'Automatic entry', 'launchFile': ''},
        {...selectedCard, 'title': 'Existing entry'},
      ];
      final calls = <MethodCall>[];
      String? stored;
      var selectedPath = pickedPath;
      var entryMissing = true;
      var cancelFolder = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      tester.binding.platformDispatcher.localeTestValue = const Locale('en');
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        messenger.setMockMethodCallHandler(runtimeChannel, null);
        tester.binding.platformDispatcher.clearLocaleTestValue();
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        calls.add(call);
        if (call.method == 'saveShell') {
          stored = call.arguments as String;
          return null;
        }
        return switch (call.method) {
          'loadShell' => stored,
          'nativeSessions' => ['rfvp'],
          'readLegacyGameCards' => initial,
          'chooseFolder' =>
            cancelFolder
                ? null
                : {'path': selectedPath, 'bookmark': 'new-bookmark'},
          'validateLaunchFile' =>
            entryMissing
                ? {'reason': 'entry_missing', 'launchFile': ''}
                : {'reason': '', 'launchFile': originalEntry},
          'inspect' => {
            'title': 'Detected title',
            'runtime': 'rfvp',
            'launchFile': 'A-Default.HCB',
            'canPlay': true,
          },
          'open' => {'textureId': 12, 'session': 1},
          _ => null,
        };
      });
      await const ShellData(cards: false, games: [existing]).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('import-game')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Godot game cards'));
      await tester.pumpAndSettle();
      expect(find.text('/untrusted/source'), findsNothing);

      Future<void> choose(String title) async {
        await tester.tap(
          find.descendant(
            of: find.widgetWithText(ListTile, title),
            matching: find.text('Choose folder'),
          ),
        );
        await tester.pumpAndSettle();
      }

      await choose(title);
      expect(
        calls.where((call) => call.method == 'validateLaunchFile'),
        isEmpty,
      );
      cancelFolder = false;
      await choose(title);
      expect(
        find.text('The original launch file is missing from this folder.'),
        findsOneWidget,
      );
      expect((await ShellData.load()).games, hasLength(1));
      entryMissing = false;
      await choose(title);
      expect(find.text('Added to library'), findsOneWidget);

      selectedPath = automaticPath;
      await choose('Automatic entry');
      expect(find.text('Added to library'), findsNWidgets(2));

      selectedPath = existingPath;
      await choose('Existing entry');
      expect(find.text('Already in library'), findsOneWidget);
      final validations = calls.where(
        (call) => call.method == 'validateLaunchFile',
      );
      expect(validations, hasLength(2));
      for (final checked in validations) {
        expect(checked.arguments, {
          'path': pickedPath,
          'bookmark': 'new-bookmark',
          'portableEntry': originalEntry,
        });
      }
      final games = (await ShellData.load()).games;
      final imported = games.singleWhere((game) => game.path == pickedPath);
      expect(imported.title, title);
      expect(imported.runtime, 'rfvp');
      expect(imported.bookmark, 'new-bookmark');
      expect(imported.launchFile, originalEntry);
      expect(imported.lastPlayed, 1700000000123);
      expect(imported.playDurationSeconds, 150);
      expect(
        games.singleWhere((game) => game.path == automaticPath).launchFile,
        '',
      );
      expect(
        games.singleWhere((game) => game.path == existingPath).toJson(),
        existing.copyWith(bookmark: 'new-bookmark').toJson(),
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('play-$pickedPath')));
      await tester.pump();
      expect(calls.lastWhere((call) => call.method == 'open').arguments, {
        'path': pickedPath,
        'bookmark': 'new-bookmark',
        'launchFile': originalEntry,
        'defaultGameScaling': 'linear',
        'pluginLoadMode': 'krkrsdl3',
        'runtime': 'rfvp',
      });
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
