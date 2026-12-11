import 'dart:async';
import 'dart:convert';

import 'package:aether_player/main.dart';
import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/cover_fixture.dart' show redCover, blueCover;

void main() {
  const path = '/test/ons';
  const importButton = Key('import-game');
  const playButton = Key('play-$path');
  final calls = <MethodCall>[];
  String? stored;
  var externalLinkOpens = true;
  Completer<void>? pendingSave;
  var failNextSave = false;
  String? pickedLaunchFile;
  Uint8List? cover;

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    binding.platformDispatcher.localeTestValue = const Locale('en');
    calls.clear();
    stored = null;
    externalLinkOpens = true;
    pendingSave = null;
    failNextSave = false;
    pickedLaunchFile = null;
    cover = null;
    messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'loadShell':
          return stored;
        case 'saveShell':
          final pending = pendingSave;
          pendingSave = null;
          await pending?.future;
          if (failNextSave) {
            failNextSave = false;
            throw PlatformException(code: 'shell_storage');
          }
          stored = call.arguments as String;
          return null;
        case 'openExternalUrl':
          return externalLinkOpens;
        case 'chooseFolder':
          return {'path': path, 'bookmark': 'opaque-bookmark'};
        case 'chooseArchive':
          return {'path': '/test/game.zip', 'bookmark': 'archive-bookmark'};
        case 'inspectArchive':
          return {
            'status': -12,
            'format': 'zip',
            'entries': 1,
            'requiresPassword': true,
          };
        case 'extractArchive':
          return {
            'status': 0,
            'gamePath': '/managed/Archive ONS',
            'bookmark': 'game-bookmark',
          };
        case 'inspect':
          return {'title': 'ONS fixture', 'runtime': 'onscripter'};
        case 'launchFileOptions':
          return {
            'canSelect': true,
            'suggestions': ['Script.HCB'],
          };
        case 'chooseLaunchFile':
          return pickedLaunchFile;
        case 'validateLaunchFile':
          final args = (call.arguments as Map).cast<String, String>();
          if (args['suggestion'] == 'Script.HCB') {
            return {'reason': '', 'launchFile': 'Script.HCB'};
          }
          return {'reason': 'entry_outside_game', 'launchFile': ''};
        case 'coverPreview':
          return cover;
        case 'chooseCover':
          return {'path': '/photos/new.png', 'bookmark': 'image-bookmark'};
        case 'saveCover':
          cover = base64Decode(blueCover);
          return null;
        case 'clearCover':
          cover = null;
          return null;
        case 'chooseSaveArchive':
          return {'path': '/test/backup.zip', 'bookmark': 'selected-backup'};
        case 'createSaveArchive':
          return {'archiveId': 'temporary-backup', 'count': 2};
        case 'restoreSaveArchive':
          return {'archiveId': 'previous-backup', 'count': 2, 'backedUp': true};
        case 'presentSaveArchive':
        case 'uploadSaveArchiveToICloud':
          return true;
        case 'downloadSaveArchiveFromICloud':
          return {
            'archiveId': 'cloud-download',
            'archivePath': '/test/cloud.zip',
          };
        case 'open':
          return {'textureId': 7};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(runtimeChannel, null);
      binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      binding.platformDispatcher.clearLocaleTestValue();
    });
  });

  testWidgets('imports a game and keeps playback in the library flow', (
    tester,
  ) async {
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    expect(find.text('No games added yet'), findsOneWidget);
    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game folder'));
    await tester.pumpAndSettle();
    expect(find.text('ONS fixture'), findsOneWidget);
    expect(calls.where((call) => call.method == 'open'), isEmpty);

    await tester.tap(find.byKey(const Key('library-view-list')));
    await tester.pumpAndSettle();
    expect((await ShellData.load()).cards, false);
    await tester.tap(find.byKey(const Key('library-view-cards')));
    await tester.pumpAndSettle();
    expect((await ShellData.load()).cards, true);

    await tester.enterText(find.byKey(const Key('search-games')), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('No matches found'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();

    for (var session = 0; session < 2; session++) {
      await tester.tap(find.byKey(playButton));
      await tester.pump();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await messenger.handlePlatformMessage(
        runtimeChannel.name,
        runtimeChannel.codec.encodeMethodCall(
          const MethodCall('frameSize', {'width': 640, 'height': 480}),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
      final texture = find.byType(Texture);
      expect(tester.widget<Texture>(texture).textureId, 7);
      expect(tester.getSize(texture).aspectRatio, closeTo(4 / 3, 0.001));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);

      for (final tooltip in ['Resume', 'Pause']) {
        await tester.tap(find.byKey(const Key('pause-game')));
        await tester.pumpAndSettle();
        expect(find.byTooltip(tooltip), findsOneWidget);
      }

      await tester.tap(find.byKey(const Key('exit-game')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(texture, findsOneWidget);

      await tester.tap(find.byKey(const Key('exit-game')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-exit')));
      await tester.pumpAndSettle();
      expect(texture, findsNothing);
      expect(find.byKey(playButton), findsOneWidget);
    }

    expect(
      calls
          .where((call) => call.method == 'open')
          .map((call) => call.arguments),
      [
        {'path': path, 'bookmark': 'opaque-bookmark'},
        {'path': path, 'bookmark': 'opaque-bookmark'},
      ],
    );
    expect(calls.where((call) => call.method == 'close').length, 2);
    expect(
      calls
          .where((call) => call.method == 'setPaused')
          .map((call) => call.arguments),
      [true, false, true, false],
    );
    expect(
      calls
          .where((call) => call.method == 'input')
          .map((call) => call.arguments),
      [
        {'type': 5, 'key': 13},
        {'type': 6, 'key': 13},
        {'type': 5, 'key': 13},
        {'type': 6, 'key': 13},
      ],
    );
    final library = await ShellData.load();
    expect(library.games.single.lastPlayed, greaterThan(0));
    expect(library.games.single.bookmark, 'opaque-bookmark');

    await tester.tap(find.text('Recently played'));
    await tester.pumpAndSettle();
    expect(find.byKey(playButton), findsOneWidget);
    await tester.tap(find.byTooltip('Manage game'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect((await ShellData.load()).games, isEmpty);
  });

  testWidgets('runtime controls use the shared key and Unicode events', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: RuntimePlayerPage(
          game: const GameEntry(
            path: path,
            title: 'ONS',
            runtime: 'onscripter',
          ),
          onStarted: () {},
          onFinished: (_) {},
        ),
      ),
    );
    await tester.pump();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await messenger.handlePlatformMessage(
      runtimeChannel.name,
      runtimeChannel.codec.encodeMethodCall(
        const MethodCall('frameSize', {'width': 640, 'height': 480}),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Left'), findsNothing);
    await tester.tap(find.byTooltip('Show game controls'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Enter'));
    await tester.tap(find.byTooltip('Type text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '界');
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pumpAndSettle();
    expect(
      calls
          .where((call) => call.method == 'input')
          .map((call) => call.arguments),
      [
        {'type': 5, 'key': 13},
        {'type': 6, 'key': 13},
        {'type': 7, 'unicode': 0x754c},
      ],
    );
  });

  testWidgets('details and rename preserve the imported game and its history', (
    tester,
  ) async {
    await const ShellData(
      games: [
        GameEntry(
          path: path,
          title: 'Original title',
          runtime: 'kirikiri',
          bookmark: 'opaque-bookmark',
          launchFile: 'Data.PART.XP3',
          metadataSignals: ['xp3-entry'],
          lastPlayed: 42,
        ),
      ],
    ).save();
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Manage game'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game details'));
    await tester.pumpAndSettle();
    expect(find.text(path), findsOneWidget);
    expect(find.text('Data.PART.XP3'), findsOneWidget);
    expect(find.text('Original title'), findsOneWidget);

    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    final title = find.widgetWithText(TextField, 'Title');
    final save = find.widgetWithText(FilledButton, 'Save');
    await tester.enterText(title, '   ');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(title, '  巡音  ');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect((await ShellData.load()).games.single.toJson(), {
      'path': path,
      'title': '巡音',
      'runtime': 'kirikiri',
      'bookmark': 'opaque-bookmark',
      'launchFile': 'Data.PART.XP3',
      'metadataSignals': ['xp3-entry'],
      'lastPlayed': 42,
    });
    expect(find.text('巡音'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('巡音'), findsOneWidget);

    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game folder'));
    await tester.pumpAndSettle();
    final reimported = (await ShellData.load()).games.single;
    expect(reimported.title, '巡音');
    expect(reimported.lastPlayed, 42);
    expect(reimported.launchFile, 'Data.PART.XP3');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    expect(find.text('巡音'), findsOneWidget);
  });

  testWidgets('selects, validates and resets a game launch file', (
    tester,
  ) async {
    await const ShellData(
      games: [
        GameEntry(
          path: path,
          title: 'Game',
          runtime: 'rfvp',
          bookmark: 'opaque-bookmark',
        ),
      ],
    ).save();
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    Future<void> details() async {
      await tester.tap(find.byTooltip('Manage game'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();
    }

    await details();
    final change = find.text('Change launch file');
    await tester.tap(change);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Script.HCB'));
    await tester.pumpAndSettle();
    expect((await ShellData.load()).games.single.launchFile, 'Script.HCB');
    expect(
      calls.lastWhere((call) => call.method == 'validateLaunchFile').arguments,
      {'path': path, 'bookmark': 'opaque-bookmark', 'suggestion': 'Script.HCB'},
    );

    pickedLaunchFile = '/unrelated/Game.EXE';
    await tester.tap(change);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Browse files'));
    await tester.pumpAndSettle();
    expect(
      find.text('The launch file must be inside this game folder.'),
      findsOneWidget,
    );
    expect((await ShellData.load()).games.single.launchFile, 'Script.HCB');

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(playButton));
    await tester.pump();
    expect(calls.lastWhere((call) => call.method == 'open').arguments, {
      'path': path,
      'bookmark': 'opaque-bookmark',
      'launchFile': 'Script.HCB',
    });

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    await details();
    await tester.tap(find.text('Restore auto-detection'));
    await tester.pumpAndSettle();
    expect(find.text('Detect automatically'), findsOneWidget);
    expect((await ShellData.load()).games.single.launchFile, '');

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game folder'));
    await tester.pumpAndSettle();
    expect((await ShellData.load()).games.single.launchFile, '');
  });

  testWidgets('refreshes the detail and library cover after change and clear', (
    tester,
  ) async {
    await const ShellData(
      games: [
        GameEntry(
          path: path,
          title: 'Game',
          runtime: 'onscripter',
          bookmark: 'opaque-bookmark',
        ),
      ],
    ).save();
    final initial = cover = base64Decode(redCover);
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    final image = find.byWidgetPredicate(
      (widget) => widget is Image && widget.image is MemoryImage,
    );
    Uint8List currentImage() =>
        (tester.widget<Image>(image).image as MemoryImage).bytes;
    expect(currentImage(), initial);

    Future<void> openDetails() async {
      await tester.tap(find.byTooltip('Manage game'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();
    }

    await openDetails();
    await tester.ensureVisible(find.text('Set cover'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set cover'));
    await tester.pumpAndSettle();
    expect(currentImage(), cover);
    expect(calls.lastWhere((call) => call.method == 'saveCover').arguments, {
      'path': path,
      'bookmark': 'opaque-bookmark',
      'sourcePath': '/photos/new.png',
      'sourceBookmark': 'image-bookmark',
    });
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(currentImage(), cover);

    await openDetails();
    await tester.ensureVisible(find.text('Clear cover'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear cover'));
    await tester.pumpAndSettle();
    expect(image, findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(image, findsNothing);
  });

  testWidgets(
    'exports and restores saves and remembers the previous backup',
    (tester) async {
      await const ShellData(
        games: [
          GameEntry(
            path: path,
            title: 'ONS fixture',
            runtime: 'onscripter',
            bookmark: 'game-bookmark',
            launchFile: '01.EXE',
          ),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      Future<void> details() async {
        await tester.tap(find.byTooltip('Manage game'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Game details'));
        await tester.pumpAndSettle();
      }

      Future<void> tapAction(String label) async {
        final button = find.text(label);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pump();
      }

      await details();
      await tapAction('Export saves');
      await tester.pumpAndSettle();
      expect(
        calls
            .lastWhere((call) => call.method == 'presentSaveArchive')
            .arguments,
        {'archiveId': 'temporary-backup', 'previous': false},
      );
      expect(
        calls.lastWhere((call) => call.method == 'discardSaveExport').arguments,
        'temporary-backup',
      );

      await tapAction('Restore from backup');
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Restore saves?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'restoreSaveArchive'),
        isEmpty,
      );

      await tapAction('Restore from backup');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(
        calls
            .lastWhere((call) => call.method == 'restoreSaveArchive')
            .arguments,
        {
          'path': path,
          'bookmark': 'game-bookmark',
          'title': 'ONS fixture',
          'runtime': 'onscripter',
          'launchFile': '01.EXE',
          'archivePath': '/test/backup.zip',
          'archiveBookmark': 'selected-backup',
        },
      );
      expect(
        (await ShellData.load()).games.single.lastSaveBackup,
        'previous-backup',
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
      await details();
      await tapAction('Export previous saves');
      await tester.pumpAndSettle();
      expect(
        calls
            .lastWhere((call) => call.method == 'presentSaveArchive')
            .arguments,
        {'archiveId': 'previous-backup', 'previous': true},
      );

      Future<void> cloudAction(String command) async {
        await tapAction('iCloud Drive');
        await tester.pumpAndSettle();
        await tester.tap(find.text(command));
        await tester.pump();
      }

      await cloudAction('Back up to iCloud Drive');
      await tester.pumpAndSettle();
      expect(
        calls
            .lastWhere((call) => call.method == 'uploadSaveArchiveToICloud')
            .arguments,
        {'archiveId': 'temporary-backup', 'title': 'ONS fixture'},
      );
      expect(
        calls.lastWhere((call) => call.method == 'discardSaveExport').arguments,
        'temporary-backup',
      );

      await cloudAction('Restore from iCloud Drive');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(
        calls
            .lastWhere((call) => call.method == 'downloadSaveArchiveFromICloud')
            .arguments,
        {'title': 'ONS fixture'},
      );
      expect(
        calls
            .lastWhere((call) => call.method == 'restoreSaveArchive')
            .arguments,
        {
          'path': path,
          'bookmark': 'game-bookmark',
          'title': 'ONS fixture',
          'runtime': 'onscripter',
          'launchFile': '01.EXE',
          'archivePath': '/test/cloud.zip',
        },
      );
      expect(
        calls.lastWhere((call) => call.method == 'discardSaveExport').arguments,
        'cloud-download',
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets('imports a password-protected archive into the library', (
    tester,
  ) async {
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compressed archive'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'Archive password'),
      'test password',
    );
    await tester.tap(find.text('Extract and import'));
    await tester.pumpAndSettle();
    expect(
      calls.singleWhere((call) => call.method == 'extractArchive').arguments,
      {
        'path': '/test/game.zip',
        'bookmark': 'archive-bookmark',
        'password': 'test password',
      },
    );
    final imported = (await ShellData.load()).games.single;
    expect(imported.path, '/managed/Archive ONS');
    expect(imported.bookmark, 'game-bookmark');
    expect(imported.runtime, 'onscripter');
    expect(calls.where((call) => call.method == 'open'), isEmpty);
  });

  testWidgets(
    'opens the official community and App Store links from settings',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(402, 874));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();

      const links = {
        'qq': 'https://aetherkiri.github.io/qq/',
        'telegram': 'https://t.me/+dMcISRvOwx42MzQ1',
        'review': 'https://apps.apple.com/app/id6796580469?action=write-review',
      };
      TextStyle menuLabelStyle(String rowKey) {
        final label = find.descendant(
          of: find.byKey(Key(rowKey)),
          matching: find.byType(Text),
        );
        return DefaultTextStyle.of(
          tester.element(label),
        ).style.merge(tester.widget<Text>(label).style);
      }

      final aboutStyle = menuLabelStyle('settings-about');
      for (final link in links.entries) {
        final rowKey = 'settings-link-${link.key}';
        final style = menuLabelStyle(rowKey);
        expect(style.fontSize, aboutStyle.fontSize);
        expect(style.fontWeight, aboutStyle.fontWeight);
        await tester.tap(find.byKey(Key(rowKey)));
        await tester.pumpAndSettle();
      }
      expect(
        calls
            .where((call) => call.method == 'openExternalUrl')
            .map((call) => call.arguments),
        links.values,
      );
      expect(find.byKey(const Key('save-settings')), findsNothing);

      await tester.tap(find.byKey(const Key('settings-about')));
      await tester.pumpAndSettle();
      externalLinkOpens = false;
      await tester.tap(find.byKey(const Key('about-link-qq')));
      await tester.pumpAndSettle();
      expect(find.text('Could not open link'), findsOneWidget);
      expect(find.text(links['qq']!), findsOneWidget);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Object? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(copied, {'text': links['qq']});
      expect(find.text('Could not open link'), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'applies and saves settings while preserving iOS edge back',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.byKey(const Key('save-settings')), findsNothing);
      await tester.tap(find.byKey(const Key('edit-theme')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('theme-dark')));
      await tester.pumpAndSettle();
      final anchor = find.byKey(const Key('edit-theme'));
      expect(Theme.of(tester.element(anchor)).brightness, Brightness.dark);

      expect(find.byKey(const Key('save-settings')), findsNothing);
      expect(find.byKey(const Key('cancel-settings')), findsNothing);
      expect((jsonDecode(stored!) as Map)['dark'], true);
      await tester.pumpWidget(const AetherPlayerApp(key: Key('relaunch')));
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.byKey(importButton))).brightness,
        Brightness.dark,
      );

      const size = Size(402, 874);
      const insets = FakeViewPadding(top: 62, bottom: 34);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.padding = insets;
      tester.view.viewPadding = insets;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await tester.binding.setSurfaceSize(size);
      await tester.pumpAndSettle();
      final import = find.byKey(importButton);
      final settings = find.byKey(const Key('nav-settings'));
      final palette = Theme.of(tester.element(import)).colorScheme;
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        palette.surface,
      );
      expect(
        tester
            .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
              find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            )
            .value,
        SystemUiOverlayStyle.light,
      );
      expect(tester.getTopLeft(import).dy, greaterThanOrEqualTo(insets.top));
      expect(
        tester.getBottomRight(settings).dy,
        lessThanOrEqualTo(size.height - insets.bottom),
      );
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsNothing);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        3,
      );
      await tester.tap(find.byKey(const Key('settings-appearance')));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      final background = find.byKey(const Key('background-effects'));
      expect(tester.widget<CupertinoSwitch>(background).value, isTrue);
      await tester.tap(background);
      await tester.pumpAndSettle();
      expect(tester.widget<CupertinoSwitch>(background).value, isFalse);

      final edge = Offset(2, tester.getCenter(background).dy);
      final originalPosition = tester.getTopLeft(background);
      final shortDrag = await tester.startGesture(edge);
      await shortDrag.moveBy(const Offset(32, 0));
      await tester.pump();
      await shortDrag.moveBy(const Offset(60, 0));
      await tester.pump();
      expect(
        tester.getTopLeft(background).dx,
        greaterThan(originalPosition.dx),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await shortDrag.up();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(background), originalPosition);
      expect(find.byType(NavigationBar), findsNothing);

      await tester.dragFrom(edge, const Offset(330, 0));
      await tester.pumpAndSettle();
      expect(background, findsNothing);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byKey(const Key('settings-appearance')), findsOneWidget);
      expect(find.byKey(const Key('save-settings')), findsNothing);
      await tester.tap(find.byKey(const Key('settings-appearance')));
      await tester.pumpAndSettle();
      expect(tester.widget<CupertinoSwitch>(background).value, isFalse);
      await tester.tap(find.byKey(const Key('settings-back')));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect((await ShellData.load()).appearance.backgroundEffects, false);

      const landscapeSize = Size(780, 370);
      const landscapeInsets = FakeViewPadding(left: 62, right: 62, bottom: 21);
      tester.view.physicalSize = landscapeSize;
      tester.view.padding = landscapeInsets;
      tester.view.viewPadding = landscapeInsets;
      await tester.binding.setSurfaceSize(landscapeSize);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('Appearance'), findsOneWidget);
      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pumpAndSettle();
      final search = find.byKey(const Key('search-games'));
      expect(tester.getCenter(search).dy, tester.getCenter(import).dy);
      expect(
        tester.getBottomRight(find.text('No games added yet')).dy,
        lessThan(landscapeSize.height - landscapeInsets.bottom),
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('serializes settings and library writes and retries a failure', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();

    Future<void> tapKey(String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    await tapKey('nav-settings');
    await tapKey('edit-theme');
    final firstWrite = Completer<void>();
    pendingSave = firstWrite;
    await tapKey('theme-dark');
    final editor = find.byKey(const Key('edit-theme'));
    expect(Theme.of(tester.element(editor)).brightness, Brightness.dark);
    expect(stored, isNull);

    await tapKey('nav-games');
    await tapKey('import-game');
    await tester.tap(find.text('Game folder'));
    await tester.pumpAndSettle();
    await tapKey('nav-settings');
    await tapKey('edit-theme');
    await tapKey('theme-light');
    expect(Theme.of(tester.element(editor)).brightness, Brightness.light);
    firstWrite.complete();
    await tester.pumpAndSettle();

    final saved = await ShellData.load();
    expect(saved.appearance.dark, isFalse);
    expect(saved.games.single.path, path);

    failNextSave = true;
    await tapKey('theme-dark');
    expect(Theme.of(tester.element(editor)).brightness, Brightness.dark);
    expect((await ShellData.load()).appearance.dark, isFalse);
    expect(find.text('Could not save settings.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    final retried = await ShellData.load();
    expect(retried.appearance.dark, isTrue);
    expect(retried.games.single.path, path);
  });
}
