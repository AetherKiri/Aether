import 'dart:async';
import 'dart:convert';

import 'package:aether_player/game_controls.dart';
import 'package:aether_player/game_save_actions.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/cover_fixture.dart' show redCover, blueCover;

void main() {
  const path = '/test/ons';
  const importButton = Key('import-game');
  const playButton = Key('play-$path');
  const detailTitle = Key('game-details-title');
  const defaultNativeSessions = ['onscripter', 'system3', 'xsystem35'];
  final detailBack = find.byTooltip('Back to games');
  final calls = <MethodCall>[];
  String? stored;
  var nativeSessions = defaultNativeSessions;
  String? pickedLaunchFile;
  var selectedArchive = '/test/game.zip';
  var qlieLaunchOptions = false;
  String? gameRenderScaling;
  String? gameFileOutputResolution;
  String? legacyTextEncoding;
  Uint8List? cover;
  var photoPicked = false;
  var externalLinkOpens = true;
  Future<void> Function()? beforeShellSave;
  FutureOr<int> Function()? measureCache;
  FutureOr<int> Function()? clearCache;
  Future<Map<String, Object?>>? pendingOpen;
  Future<Map<String, Object?>?>? pendingInspect;
  FutureOr<bool?> Function()? exportDiagnostics;
  var androidSaveArchives = false;
  bool? androidGameArchives;
  int? archiveVolumeCount;
  var failArchiveDiscard = false;
  Completer<Map<String, Object?>>? archiveInspection;
  Map<String, Object?>? archiveExtraction;
  String? previousAndroidBackup;
  Future<Map<String, Object?>?>? minoriRecovery;

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    binding.platformDispatcher.localeTestValue = const Locale('en');
    calls.clear();
    stored = null;
    nativeSessions = defaultNativeSessions;
    pickedLaunchFile = null;
    selectedArchive = '/test/game.zip';
    qlieLaunchOptions = false;
    gameRenderScaling = null;
    gameFileOutputResolution = null;
    legacyTextEncoding = null;
    cover = null;
    photoPicked = false;
    externalLinkOpens = true;
    beforeShellSave = null;
    measureCache = null;
    clearCache = null;
    pendingOpen = null;
    pendingInspect = null;
    exportDiagnostics = null;
    androidSaveArchives = false;
    androidGameArchives = null;
    archiveVolumeCount = null;
    failArchiveDiscard = false;
    archiveInspection = null;
    archiveExtraction = null;
    previousAndroidBackup = null;
    minoriRecovery = null;
    messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'appVersion':
          return '0.1.0 (7)';
        case 'exportDiagnostics':
          return exportDiagnostics?.call();
        case 'nativeSessions':
          return nativeSessions;
        case 'cacheUsage':
          return measureCache?.call() ?? 0;
        case 'clearRuntimeCache':
          return clearCache?.call() ?? 0;
        case 'gameCacheUsage':
          return 2048;
        case 'clearGameCache':
          return 0;
        case 'loadShell':
          return stored;
        case 'saveShell':
          await beforeShellSave?.call();
          stored = call.arguments as String;
          return null;
        case 'chooseFolder':
          return {
            'path': path,
            'bookmark': 'opaque-bookmark',
            'legacyTextEncoding': ?legacyTextEncoding,
          };
        case 'openExternalUrl':
          return externalLinkOpens;
        case 'gameArchivesAvailable':
          return androidGameArchives;
        case 'chooseArchive':
          if (androidGameArchives == true) {
            return {
              'path': archiveVolumeCount == null
                  ? 'The KiriKiri Game.zip'
                  : 'The KiriKiri Game.zip.002',
              'archiveToken': 'selected-document',
              if (archiveVolumeCount case final count?)
                'volumeCount': count.toString(),
            };
          }
          return {'path': selectedArchive, 'bookmark': 'archive-bookmark'};
        case 'discardGameArchive':
          if (failArchiveDiscard) {
            throw PlatformException(code: 'archive_cleanup');
          }
          return null;
        case 'cancelArchive':
          archiveInspection?.complete({'cancelled': true});
          return null;
        case 'inspectArchive':
          if (archiveInspection case final pending?) return pending.future;
          return {
            'status': -12,
            'format': 'zip',
            'entries': 1,
            'requiresPassword': true,
          };
        case 'extractArchive':
          if (archiveExtraction case final response?) return response;
          if (androidGameArchives == true) {
            return {
              'status': 0,
              'gamePath': '/managed/archive-canonical',
              'title': 'The KiriKiri Game',
            };
          }
          return {
            'status': 0,
            'gamePath': '/managed/Archive ONS',
            'bookmark': 'game-bookmark',
          };
        case 'inspect':
          if (pendingInspect case final pending?) return pending;
          if ((call.arguments as Map?)?['directFile']
              case final String useFile) {
            return {'title': useFile, 'runtime': 'xsystem4'};
          }
          if ((call.arguments as Map?)?['path'] ==
              '/managed/archive-canonical') {
            return {'title': 'archive-canonical', 'runtime': 'kirikiri'};
          }
          return {'title': 'ONS fixture', 'runtime': 'onscripter'};
        case 'gameRenderScaling':
          return gameRenderScaling;
        case 'gameRenderSettings':
          return {
            'scaling': ?gameRenderScaling,
            'outputResolution': ?gameFileOutputResolution,
          };
        case 'launchFileOptions':
          if (qlieLaunchOptions) {
            return {'canSelect': false, 'canSetStartupScript': true};
          }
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
        case 'chooseCoverPhoto':
          if (!photoPicked) return null;
          cover = base64Decode(blueCover);
          return true;
        case 'saveCover':
          cover = base64Decode(blueCover);
          return null;
        case 'clearCover':
          cover = null;
          return null;
        case 'saveArchivesAvailable':
          return androidSaveArchives;
        case 'previousSaveBackup':
          return previousAndroidBackup;
        case 'chooseSaveArchive':
          return {'path': '/test/backup.zip', 'bookmark': 'selected-backup'};
        case 'createSaveArchive':
          return {'archiveId': 'temporary-backup', 'count': 2};
        case 'restoreSaveArchive':
          return {'archiveId': 'previous-backup', 'count': 2, 'backedUp': true};
        case 'recoverLegacyMinoriSaves':
          return minoriRecovery;
        case 'presentSaveArchive':
        case 'uploadSaveArchiveToICloud':
          return true;
        case 'downloadSaveArchiveFromICloud':
          return {
            'archiveId': 'cloud-download',
            'archivePath': '/test/cloud.zip',
          };
        case 'open':
          if (pendingOpen case final pending?) return pending;
          return {
            'textureId': 7,
            'session': calls.where((entry) => entry.method == 'open').length,
            'route': {
              'runtime': 'onscripter',
              'host': 'native',
              'reason': 'native_requested',
            },
          };
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(runtimeChannel, null);
      binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      binding.platformDispatcher.clearLocaleTestValue();
    });
  });

  testWidgets(
    'Apple, Android and Linux hosts open and reimport a library entry with its known runtime',
    (tester) async {
      if (defaultTargetPlatform == TargetPlatform.android) {
        legacyTextEncoding = 'GBK';
      }
      stored = jsonEncode({
        'games': [
          {
            'path': path,
            'title': 'Originally detected game',
            'runtime': 'bgi',
            'launchFile': 'data.arc',
          },
        ],
      });
      pendingInspect = Future.value({'title': 'Game', 'runtime': 'bgi'});
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();
      final chooseFolder = find.text('Game folder');
      if (chooseFolder.evaluate().isNotEmpty) {
        await tester.tap(chooseFolder);
        await tester.pumpAndSettle();
      }
      final inspected = calls
          .singleWhere((call) => call.method == 'inspect')
          .arguments;
      expect(inspected, containsPair('previousRuntime', 'bgi'));
      if (legacyTextEncoding case final encoding?) {
        expect(inspected, containsPair('legacyTextEncoding', encoding));
        expect(stored, isNot(contains('legacyTextEncoding')));
      }
      expect((await ShellData.load()).games.single.runtime, 'bgi');

      await tester.tap(find.byKey(playButton));
      await tester.pump();
      final launched = calls.singleWhere((call) => call.method == 'open');
      expect(launched.arguments, containsPair('runtime', 'bgi'));
      expect(launched.arguments, containsPair('launchFile', 'data.arc'));
      expect(launched.arguments, containsPair('pluginLoadMode', 'krkrsdl3'));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'KiriKiri plugin load mode applies immediately, autosaves, and reaches open',
    (tester) async {
      if (defaultTargetPlatform == TargetPlatform.linux) {
        nativeSessions = [...nativeSessions, 'kirikiri'];
      }
      final mobile =
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android;
      await tester.binding.setSurfaceSize(
        mobile ? const Size(402, 874) : const Size(1100, 720),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const game = GameEntry(
        path: path,
        title: 'KiriKiri game',
        runtime: 'kirikiri',
      );
      stored = jsonEncode({
        'games': [game.toJson()],
      });
      final dropdown = find.byKey(const Key('plugin-load-mode'));

      Future<void> openCompatibility() async {
        await tester.tap(find.byKey(const Key('nav-settings')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings-compatibility')));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await openCompatibility();
      expect(find.text('Core Compatibility'), findsOneWidget);
      await tester.ensureVisible(dropdown);
      final semantics = tester.ensureSemantics();
      try {
        final editor = find.bySemanticsIdentifier('kirikiri-plugin-load-mode');
        expect(editor, findsOneWidget);
        expect(tester.getSemantics(editor).rect.size, tester.getSize(dropdown));
      } finally {
        semantics.dispose();
      }
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Full Compatibility').last);
      await tester.pump();
      expect(
        tester.widget<DropdownButton<KiriKiriPluginLoadMode>>(dropdown).value,
        KiriKiriPluginLoadMode.full,
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(jsonDecode(stored!)['pluginLoadMode'], 'aether_all');

      await tester.pumpWidget(const AetherPlayerApp(key: Key('reload-mode')));
      await tester.pumpAndSettle();
      await openCompatibility();
      expect(find.text('Full Compatibility'), findsOneWidget);
      if (mobile) {
        await tester.tap(find.byKey(const Key('settings-back')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(playButton));
      await tester.pump();
      final launched = calls.singleWhere((call) => call.method == 'open');
      expect(launched.arguments, containsPair('runtime', 'kirikiri'));
      expect(launched.arguments, containsPair('pluginLoadMode', 'aether_all'));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  test(
    'QLIE startup paths use archive syntax and round-trip on folder cards',
    () {
      const card = {
        'path': '/game',
        'title': 'QLIE fixture',
        'runtime': 'qlie',
        'launchFile': 'original.EXE',
      };
      expect(
        normalizeQlieStartupScript(r' Script\alternate.s '),
        'Script/alternate.s',
      );
      expect(normalizeQlieStartupScript('   '), '');
      for (final invalid in [
        '/absolute.s',
        r'C:\absolute.s',
        'folder/../other.s',
        'folder/./other.s',
        'folder//other.s',
        'folder/',
        'folder/a\u0000.s',
      ]) {
        expect(normalizeQlieStartupScript(invalid), isNull, reason: invalid);
        expect(
          GameEntry.fromJson({
            ...card,
            'startupScript': invalid,
          })!.startupScript,
          '',
        );
      }
      final game = GameEntry.fromJson({
        ...card,
        'bookmark': 'opaque-bookmark',
        'startupScript': r'Script\alternate.s',
      })!;
      expect(game.launchArguments, {
        'path': '/game',
        'bookmark': 'opaque-bookmark',
        'startupScript': 'Script/alternate.s',
      });
      expect(
        GameEntry.fromJson(game.toJson())!.startupScript,
        'Script/alternate.s',
      );
      expect(
        game.copyWith(startupScript: '').toJson(),
        isNot(contains('startupScript')),
      );
      expect(
        game.copyWith(directFile: 'original.EXE').launchArguments,
        isNot(contains('startupScript')),
      );
    },
  );

  testWidgets(
    'QLIE startup edit recognizes a stale card and reaches ordinary open',
    (tester) async {
      final android = defaultTargetPlatform == TargetPlatform.android;
      final mobile = defaultTargetPlatform != TargetPlatform.macOS;
      await tester.binding.setSurfaceSize(
        mobile ? const Size(402, 874) : const Size(1100, 900),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      nativeSessions = ['qlie'];
      qlieLaunchOptions = true;
      final game = GameEntry(
        path: path,
        title: 'QLIE fixture',
        runtime: 'kirikiri',
        bookmark: android ? null : 'opaque-bookmark',
      );
      stored = jsonEncode({
        'games': [game.toJson()],
      });
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Manage game'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();
      final options = calls.singleWhere(
        (call) => call.method == 'launchFileOptions',
      );
      expect(options.arguments, game.folder);

      final edit = find.text('Edit startup script');
      await tester.ensureVisible(edit);
      await tester.tap(edit);
      await tester.pumpAndSettle();
      final entry = find.byKey(const Key('qlie-startup-script'));
      final save = find.widgetWithText(FilledButton, 'Save');
      await tester.enterText(entry, '../alternate.s');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid relative archive path.'), findsOneWidget);
      expect((await ShellData.load()).games.single.runtime, 'kirikiri');
      await tester.enterText(entry, r' Script\alternate.s ');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Script/alternate.s'), findsOneWidget);
      expect(find.text('Change launch file'), findsNothing);
      expect(calls.where((call) => call.method == 'chooseLaunchFile'), isEmpty);

      final saved = (await ShellData.load()).games.single;
      expect(saved.runtime, 'qlie');
      expect(saved.startupScript, 'Script/alternate.s');
      expect(saved.bookmark, game.bookmark);
      final start = find.byKey(const Key('game-details-start'));
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pump();
      final open = calls.singleWhere((call) => call.method == 'open');
      expect(open.arguments, containsPair('runtime', 'qlie'));
      expect(
        open.arguments,
        containsPair('startupScript', 'Script/alternate.s'),
      );
      expect(open.arguments, isNot(contains('launchFile')));
      if (!android) {
        expect(open.arguments, containsPair('bookmark', game.bookmark));
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  test('malformed and unknown stored KiriKiri plugin modes use Core', () async {
    for (final value in [null, 7, 'unknown']) {
      stored = jsonEncode({'pluginLoadMode': value});
      expect(
        (await ShellData.load()).pluginLoadMode,
        KiriKiriPluginLoadMode.core,
      );
    }
  });

  testWidgets(
    'Linux imports XP3 directly when KiriKiri is available',
    (tester) async {
      nativeSessions = ['onscripter', 'kirikiri'];
      selectedArchive = '/games/Demo.Xp3';
      pendingInspect = Future.value({
        'title': 'KiriKiri demo',
        'runtime': 'kirikiri',
      });
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('KiriKiri XP3 archive'));
      await tester.pumpAndSettle();

      expect(
        calls.where((call) => call.method == 'chooseArchive'),
        hasLength(1),
      );
      expect(calls.where((call) => call.method == 'inspectArchive'), isEmpty);
      expect(find.text('KiriKiri demo'), findsOneWidget);
      final imported = (await ShellData.load()).games.single;
      expect(imported.path, selectedArchive);
      expect(imported.runtime, 'kirikiri');
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'Linux uses the folder picker when KiriKiri is absent',
    (tester) async {
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();

      expect(
        calls.where((call) => call.method == 'chooseFolder'),
        hasLength(1),
      );
      expect(calls.where((call) => call.method == 'chooseArchive'), isEmpty);
      expect(find.text('ONS fixture'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'KiriKiri plugin load mode stays hidden on stock Linux and Windows',
    (tester) async {
      final linux = defaultTargetPlatform == TargetPlatform.linux;
      if (!linux) nativeSessions = [...nativeSessions, 'kirikiri'];
      await tester.binding.setSurfaceSize(const Size(1100, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await const ShellData(
        games: [
          GameEntry(path: path, title: 'KiriKiri game', runtime: 'kirikiri'),
        ],
        pluginLoadMode: KiriKiriPluginLoadMode.full,
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-compatibility')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plugin-load-mode')), findsNothing);
      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(playButton));
      await tester.pump();
      final launched = calls.singleWhere((call) => call.method == 'open');
      expect(
        launched.arguments,
        linux
            ? containsPair('pluginLoadMode', 'aether_all')
            : isNot(contains('pluginLoadMode')),
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

  testWidgets('preserves modifier keys for native keyboard shortcuts', (
    tester,
  ) async {
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(playButton));
    await tester.pump();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          runtimeChannel.name,
          runtimeChannel.codec.encodeMethodCall(
            const MethodCall('frameSize', {'width': 640, 'height': 480}),
          ),
          (_) {},
        );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);

    expect(
      calls
          .where((call) => call.method == 'input')
          .map((call) => call.arguments as Map)
          .where((args) => args['key'] == 0x73),
      [
        {'type': 5, 'key': 0x73},
        {'type': 6, 'key': 0x73},
        {'type': 5, 'key': 0x73, 'modifiers': 0x05},
        {'type': 6, 'key': 0x73, 'modifiers': 0x05},
      ],
    );
  });

  testWidgets(
    'repeats held hardware keys and ends their ownership at a modal',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'ONS fixture',
              runtime: 'onscripter',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      await tester.pump();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            runtimeChannel.name,
            runtimeChannel.codec.encodeMethodCall(
              const MethodCall('frameSize', {'width': 640, 'height': 480}),
            ),
            (_) {},
          );
      await tester.pumpAndSettle();

      const arrow = LogicalKeyboardKey.arrowDown;
      const shift = LogicalKeyboardKey.shiftLeft;
      Iterable<Map> arrowEvents() => calls
          .where((call) => call.method == 'input')
          .map((call) => call.arguments as Map)
          .where((arguments) => arguments['key'] == 0x28);

      await tester.sendKeyDownEvent(shift);
      await tester.sendKeyDownEvent(arrow);
      await tester.sendKeyRepeatEvent(arrow);
      await tester.sendKeyUpEvent(shift);
      await tester.sendKeyRepeatEvent(arrow);
      await tester.sendKeyUpEvent(arrow);
      expect(arrowEvents(), [
        {'type': 5, 'key': 0x28, 'modifiers': 0x01},
        {'type': 5, 'key': 0x28, 'modifiers': 0x81},
        {'type': 5, 'key': 0x28, 'modifiers': 0x80},
        {'type': 6, 'key': 0x28},
      ]);

      calls.clear();
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      final down = await tester.startGesture(
        tester.getCenter(find.byTooltip('Down')),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await tester.sendKeyDownEvent(arrow);
      await tester.sendKeyRepeatEvent(arrow);
      await tester.sendKeyUpEvent(arrow);
      expect(arrowEvents(), [
        {'type': 5, 'key': 0x28},
        {'type': 5, 'key': 0x28, 'modifiers': 0x80},
      ]);
      await down.up();
      await tester.pump();
      expect(arrowEvents().last, {'type': 6, 'key': 0x28});

      calls.clear();
      await tester.sendKeyDownEvent(arrow);
      await tester.tap(find.byKey(const Key('exit-game')));
      await tester.pumpAndSettle();
      await tester.sendKeyRepeatEvent(arrow);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.sendKeyRepeatEvent(arrow);
      await tester.sendKeyUpEvent(arrow);
      expect(arrowEvents(), [
        {'type': 5, 'key': 0x28},
        {'type': 6, 'key': 0x28},
      ]);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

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
      Future<Object?> requestText(int generation) {
        final reply = Completer<Object?>();
        unawaited(
          messenger.handlePlatformMessage(
            runtimeChannel.name,
            runtimeChannel.codec.encodeMethodCall(
              MethodCall('textInput', {
                'session': generation,
                'title': 'Save data',
                'prompt': 'Enter a save name',
                'initial': 'Slot 1',
              }),
            ),
            (message) =>
                reply.complete(runtimeChannel.codec.decodeEnvelope(message!)),
          ),
        );
        return reply.future;
      }

      final obsolete = requestText(session);
      await tester.pumpAndSettle();
      expect(await obsolete, isNull);
      expect(find.text('Save data'), findsNothing);

      final response = requestText(session + 1);
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextField, 'Enter a save name');
      expect(
        tester.widget<TextField>(field).controller?.selection.baseOffset,
        0,
      );
      if (session == 0) {
        await tester.enterText(field, '回憶');
        await tester.tap(find.widgetWithText(TextButton, 'OK'));
      } else {
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      }
      await tester.pumpAndSettle();
      expect(await response, session == 0 ? '回憶' : isNull);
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
        for (var attempt = 0; attempt < 2; attempt++)
          {
            'path': path,
            'bookmark': 'opaque-bookmark',
            'runtime': 'onscripter',
            'defaultGameScaling': 'linear',
            'pluginLoadMode': 'krkrsdl3',
          },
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

  testWidgets(
    'Android system Back closes a runtime prompt before confirming game exit',
    (tester) async {
      await const ShellData(
        games: [
          GameEntry(path: path, title: 'ONS fixture', runtime: 'onscripter'),
        ],
      ).save();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final systemCalls = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        systemCalls.add(call.method);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      Future<void> send(String method, Object? arguments) =>
          messenger.handlePlatformMessage(
            runtimeChannel.name,
            runtimeChannel.codec.encodeMethodCall(
              MethodCall(method, arguments),
            ),
            (_) {},
          );
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(playButton));
      await tester.pump();
      await send('frameSize', {'width': 640, 'height': 480});
      await tester.pumpAndSettle();
      unawaited(
        send('runtimeMessage', {
          'session': 1,
          'title': 'Engine notice',
          'message': 'Already open',
          'buttons': 0,
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('Engine notice'), findsOneWidget);
      await back();
      final confirm = find.byKey(const Key('confirm-exit'));
      expect(find.text('Engine notice'), findsNothing);
      expect(confirm, findsNothing);

      await back();
      expect(confirm, findsOneWidget);
      await back();
      expect(confirm, findsNothing);
      expect(find.byType(Texture), findsOneWidget);
      expect(calls.where((call) => call.method == 'close'), isEmpty);

      await back();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'close'), hasLength(1));
      expect(find.byKey(playButton), findsOneWidget);
      expect(systemCalls, isNot(contains('SystemNavigator.pop')));

      await tester.tap(find.byKey(playButton));
      await tester.pump();
      await send('frameSize', {'width': 640, 'height': 480});
      await back();
      expect(confirm, findsOneWidget);
      await send('ended', {'session': 2, 'message': null});
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(find.byKey(playButton), findsOneWidget);
      expect(calls.where((call) => call.method == 'close'), hasLength(1));

      await back();
      expect(
        systemCalls.where((call) => call == 'SystemNavigator.pop'),
        hasLength(1),
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android system Back confirms a pending launch and dismisses on launch failure',
    (tester) async {
      await const ShellData(
        games: [
          GameEntry(path: path, title: 'ONS fixture', runtime: 'onscripter'),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      final confirm = find.byKey(const Key('confirm-exit'));

      Future<Completer<Map<String, Object?>>> startAndBack() async {
        final opening = Completer<Map<String, Object?>>();
        pendingOpen = opening.future;
        await tester.tap(find.byKey(playButton));
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(confirm, findsOneWidget);
        return opening;
      }

      final cancelled = await startAndBack();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'close'), hasLength(1));
      cancelled.complete({'textureId': 7, 'session': 1});
      await tester.pumpAndSettle();
      expect(find.byKey(playButton), findsOneWidget);
      expect(find.byType(Texture), findsNothing);

      final rejected = await startAndBack();
      rejected.completeError(
        PlatformException(code: 'runtime_player', message: 'Could not start'),
      );
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      expect(find.byKey(playButton), findsOneWidget);
      expect(find.text('Could not start'), findsOneWidget);
      expect(calls.where((call) => call.method == 'close'), hasLength(1));
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android system Back keeps a starting Siglus session blocked until exit is dismissed',
    (tester) async {
      final opening = Completer<Map<String, Object?>>();
      pendingOpen = opening.future;
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Siglus',
              runtime: 'siglus',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const Key('confirm-exit')), findsOneWidget);
      opening.complete({
        'textureId': 7,
        'session': 42,
        'route': {'runtime': 'siglus'},
        'requiresPlatformReady': true,
      });
      await tester.pump();

      final controller = calls.indexWhere(
        (call) => call.method == 'siglusControllerBlock',
      );
      final ready = calls.indexWhere(
        (call) => call.method == 'runtimePlatformReady',
      );
      expect(controller, greaterThanOrEqualTo(0));
      expect(ready, greaterThan(controller));
      expect(calls[controller].arguments, {'session': 42, 'blocked': true});

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            runtimeChannel.name,
            runtimeChannel.codec.encodeMethodCall(
              const MethodCall('frameSize', {'width': 640, 'height': 480}),
            ),
            (_) {},
          );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('confirm-exit')), findsNothing);
      expect(
        calls
            .lastWhere((call) => call.method == 'siglusControllerBlock')
            .arguments,
        {'session': 42, 'blocked': false},
      );
      expect(calls.where((call) => call.method == 'close'), isEmpty);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'tab slides retarget during a switch and respect reduced motion',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final platform = tester.binding.platformDispatcher;
      platform.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: ''),
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      final settingsTab = find.byKey(const Key('nav-settings'));
      final gamesTab = find.byKey(const Key('nav-games'));
      final settingsRow = find.byKey(const Key('settings-appearance'));
      double settingsX() => tester.getTopLeft(settingsRow).dx;

      await tester.tap(settingsTab);
      await tester.pump();
      final start = settingsX();
      await tester.pump(const Duration(milliseconds: 70));
      final middle = settingsX();
      await tester.pumpAndSettle();
      final end = settingsX();
      expect(start - end, greaterThan(15));
      expect(middle, inExclusiveRange(end, start));

      await tester.tap(gamesTab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      await tester.tap(settingsTab);
      await tester.pump();
      expect(settingsX(), inExclusiveRange(end, start));
      await tester.pumpAndSettle();
      expect(settingsX(), end);

      platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      await tester.pumpAndSettle();
      await tester.tap(gamesTab);
      await tester.pump();
      await tester.tap(settingsTab);
      await tester.pump();
      expect(settingsX(), end);
    },
  );

  testWidgets('preserves the library filter, search and scroll across tabs', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await ShellData(
      cards: false,
      games: [
        for (var index = 1; index <= 24; index++)
          GameEntry(
            path: '/test/episode-$index',
            title: 'Episode $index',
            runtime: 'onscripter',
            lastPlayed: index,
          ),
      ],
    ).save();
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recently played'));
    final search = find.byKey(const Key('search-games'));
    await tester.enterText(search, 'Episode');
    await tester.pumpAndSettle();
    final results = find.byType(CustomScrollView);
    final scroll = tester.widget<CustomScrollView>(results).controller!;
    await tester.drag(results, const Offset(0, -520));
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    expect(offset, greaterThan(0));

    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    await tester.tap(find.byKey(const Key('nav-games')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, 'Episode');
    expect(tester.widget<CustomScrollView>(results).controller!.offset, offset);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(
            find.widgetWithText(ChoiceChip, 'Recently played'),
          )
          .selected,
      isTrue,
    );
    expect(find.text('Episode 24'), findsOneWidget);
  });

  testWidgets('applies the latest library layout while a write is pending', (
    tester,
  ) async {
    final firstWrite = Completer<void>();
    var writes = 0;
    beforeShellSave = () async {
      if (++writes == 1) await firstWrite.future;
    };
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('library-view-list')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(SliverList),
      ),
      findsOneWidget,
    );
    expect((await ShellData.load()).cards, isTrue);
    await tester.tap(find.byKey(const Key('library-view-cards')));
    await tester.pumpAndSettle();
    expect(find.byType(SliverGrid), findsOneWidget);

    firstWrite.complete();
    await tester.pumpAndSettle();
    expect(writes, 2);
    expect(find.byType(SliverGrid), findsOneWidget);
    expect((await ShellData.load()).cards, isTrue);
  });

  testWidgets('shows import progress and reports an empty inspection result', (
    tester,
  ) async {
    final inspection = Completer<Map<String, Object?>?>();
    pendingInspect = inspection.future;
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game folder'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('Identifying and adding game…'), findsOneWidget);
    expect(find.text('No games added yet'), findsNothing);

    inspection.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Identifying and adding game…'), findsNothing);
    expect(find.text('Could not read the game information.'), findsOneWidget);
    expect((await ShellData.load()).games, isEmpty);
  });

  testWidgets('shows playback diagnostics, marks issues and retries export', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(402, 874));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await const ShellData(
      games: [
        GameEntry(
          path: path,
          title: 'Private game title',
          runtime: 'onscripter',
        ),
      ],
    ).save();
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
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
    await tester.tap(find.byKey(const Key('playback-diagnostics')));
    await tester.pumpAndSettle();
    expect(find.text('640 × 480'), findsOneWidget);
    expect(find.textContaining('First frame ·'), findsOneWidget);
    await tester.tap(find.text('Mark issue'));
    await tester.pumpAndSettle();
    expect(find.text('Marked #1'), findsOneWidget);
    expect(find.byType(Texture), findsOneWidget);

    await tester.tap(find.byKey(const Key('exit-game')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-exit')));
    await tester.pumpAndSettle();
    final failed = Completer<Map<String, int>>();
    pendingOpen = failed.future;
    await tester.tap(find.byKey(playButton));
    await tester.pump();
    failed.completeError(
      PlatformException(
        code: 'runtime_player',
        message: 'Could not access /test/private-game',
        details: {
          'runtime': 'onscripter',
          'host': 'none',
          'reason': 'provider_unavailable',
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-diagnostics')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-open-diagnostics')));
    await tester.pumpAndSettle();
    expect(find.text('Game launch failed'), findsOneWidget);
    expect(find.text('Issue marked'), findsOneWidget);
    await tester.tap(find.text('Warnings only'));
    await tester.pumpAndSettle();
    expect(find.text('Issue marked'), findsNothing);

    final export = find.byKey(const Key('export-diagnostics'));
    exportDiagnostics = () => null;
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(find.text('Diagnostics exported.'), findsNothing);
    exportDiagnostics = () => throw PlatformException(code: 'write_failed');
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(find.text('Could not export diagnostics.'), findsOneWidget);
    exportDiagnostics = () => true;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Diagnostics exported.'), findsOneWidget);
    final json =
        calls.lastWhere((call) => call.method == 'exportDiagnostics').arguments
            as String;
    expect(json, contains('provider_unavailable'));
    expect(json, contains('native_requested'));
    expect(json, contains('issue_marked'));
    expect(json, isNot(contains('private-game')));
    expect(json, isNot(contains('Private game title')));
  });

  for (final failure in [
    (
      reason: 'unsupported_game',
      runtime: 'kirikiri',
      message:
          'Could not identify this game’s engine. Check that the game files are complete and that Aether supports its engine.',
    ),
    (
      reason: 'provider_missing',
      runtime: 'artemis',
      message: 'This build does not include the Artemis runtime.',
    ),
  ]) {
    testWidgets('a launch reports ${failure.reason}', (tester) async {
      final open = Completer<Map<String, Object?>>();
      pendingOpen = open.future;
      final messages = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Old card',
              runtime: 'kirikiri',
            ),
            onStarted: () {},
            onFinished: messages.add,
          ),
        ),
      );
      await tester.pump();
      open.completeError(
        PlatformException(
          code: 'runtime_player',
          message: 'Native launch error',
          details: {
            'reason': failure.reason,
            'runtime': failure.runtime,
            'host': 'none',
          },
        ),
      );
      await tester.pump();
      expect(messages, [failure.message]);
    });
  }

  testWidgets('KiriKiri startup notices precede the original launch error', (
    tester,
  ) async {
    final open = Completer<Map<String, Object?>>();
    pendingOpen = open.future;
    final messages = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RuntimePlayerPage(
          game: const GameEntry(
            path: path,
            title: 'KiriKiri',
            runtime: 'kirikiri',
          ),
          onStarted: () {},
          onFinished: messages.add,
        ),
      ),
    );
    open.completeError(
      PlatformException(
        code: 'runtime_player',
        message: 'Native launch error',
        details: {
          'runtime': 'kirikiri',
          'host': 'native',
          'kirikiriAlerts': [
            {'title': 'Script notice', 'message': 'Startup notice | 存档'},
            {
              'title': 'Fatal alert',
              'message': 'Game source could not be read',
            },
          ],
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Startup notice | 存档'), findsOneWidget);
    expect(find.text('Fatal alert'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(messages, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'OK'));
    await tester.pumpAndSettle();
    expect(find.text('Startup notice | 存档'), findsNothing);
    expect(find.text('Fatal alert'), findsOneWidget);
    expect(messages, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'OK'));
    await tester.pumpAndSettle();
    expect(messages, ['Native launch error']);
  });

  testWidgets(
    'KiriKiri terminal notices follow the active prompt before exit',
    (tester) async {
      final messages = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'KiriKiri',
              runtime: 'kirikiri',
            ),
            onStarted: () {},
            onFinished: messages.add,
          ),
        ),
      );
      await tester.pump();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> send(String method, Object? arguments) =>
          messenger.handlePlatformMessage(
            runtimeChannel.name,
            runtimeChannel.codec.encodeMethodCall(
              MethodCall(method, arguments),
            ),
            (_) {},
          );
      await send('frameSize', {'width': 640, 'height': 480});
      unawaited(
        send('runtimeMessage', {
          'session': 1,
          'title': 'Current notice',
          'message': 'Already on screen',
          'buttons': 0,
        }),
      );
      await tester.pumpAndSettle();
      final terminal = {
        'message': null,
        'keepKirikiriAlert': true,
        'kirikiriAlerts': [
          {'title': 'Last notice', 'message': 'The engine has exited'},
        ],
      };
      await send('ended', {...terminal, 'session': 2});
      unawaited(send('ended', {...terminal, 'session': 1}));
      await tester.pumpAndSettle();
      expect(find.text('Current notice'), findsOneWidget);
      expect(find.text('Last notice'), findsNothing);
      expect(messages, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, 'OK'));
      await tester.pumpAndSettle();
      expect(find.text('Current notice'), findsNothing);
      expect(find.text('Last notice'), findsOneWidget);
      expect(messages, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, 'OK'));
      await tester.pumpAndSettle();
      expect(messages, [null]);
    },
  );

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

  testWidgets(
    'Majiro game menu keeps command IDs and session state',
    (tester) async {
      final mobile = defaultTargetPlatform != TargetPlatform.macOS;
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Majiro',
              runtime: 'majiro',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> emit(MethodCall call) async {
        await messenger.handlePlatformMessage(
          runtimeChannel.name,
          runtimeChannel.codec.encodeMethodCall(call),
          (_) {},
        );
        await tester.pumpAndSettle();
      }

      const menu = 'majiroWindowMenu';
      final button = find.byKey(const Key('majiro-game-menu'));
      await emit(const MethodCall('frameSize', {'width': 320, 'height': 240}));
      await emit(
        const MethodCall(menu, {
          'session': 99,
          'argument': '[{"label":"Stale","id":"40007"}]',
        }),
      );
      expect(button, findsNothing);
      await emit(
        const MethodCall(menu, {
          'session': 1,
          'argument': '''[
        {"label":"File(&F)", "children":[
          {"label":"Capture && Save\\tCtrl+Shift+F5", "id":"40007", "checked":true},
          {"label":"Blocked", "id":"40011", "enabled":false}
        ]},
        {"label":"Quit", "id":"40001"}
      ]''',
        }),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.text('File'));
      await tester.pumpAndSettle();
      final row = mobile ? ListTile : MenuItemButton;
      final blocked = find.widgetWithText(row, 'Blocked');
      if (mobile) {
        expect(tester.widget<ListTile>(blocked).enabled, isFalse);
      } else {
        expect(tester.widget<MenuItemButton>(blocked).onPressed, isNull);
        final capture = tester.widget<MenuItemButton>(
          find.widgetWithText(MenuItemButton, 'Capture & Save'),
        );
        expect(
          capture.shortcut,
          isA<SingleActivator>()
              .having(
                (value) => value.trigger,
                'trigger',
                LogicalKeyboardKey.f5,
              )
              .having((value) => value.control, 'control', true)
              .having((value) => value.shift, 'shift', true)
              .having((value) => value.includeRepeats, 'repeats', false),
        );
      }
      expect(
        find.descendant(
          of: find.widgetWithText(row, 'Capture & Save'),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Capture & Save'));
      await tester.pumpAndSettle();
      expect(
        calls
            .singleWhere((call) => call.method == 'majiroWindowCommand')
            .arguments,
        {'session': 1, 'command': '40007'},
      );
      if (mobile) {
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.text('File'), findsOneWidget);
      }
      await emit(
        const MethodCall(menu, {
          'session': 1,
          'argument': '[{"label":"New command","id":"40001"}]',
        }),
      );
      if (!mobile) {
        await tester.tap(button);
        await tester.pumpAndSettle();
      }
      expect(find.text('File'), findsNothing);
      await tester.tap(find.text('New command'));
      await tester.pumpAndSettle();
      expect(calls.last.arguments, {'session': 1, 'command': '40001'});
      await emit(const MethodCall(menu, {'session': 1, 'argument': '[]'}));
      expect(button, findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'Majiro desktop menu shortcuts dispatch the live enabled leaf once',
    (tester) async {
      final opening = Completer<Map<String, Object?>>();
      pendingOpen = opening.future;
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Majiro',
              runtime: 'majiro',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> emit(MethodCall call) async {
        await messenger.handlePlatformMessage(
          runtimeChannel.name,
          runtimeChannel.codec.encodeMethodCall(call),
          (_) {},
        );
        await tester.pump();
      }

      Future<void> menu(List<Object> entries, {int session = 1}) => emit(
        MethodCall('majiroWindowMenu', {
          'session': session,
          'argument': jsonEncode(entries),
        }),
      );

      const capture = {'label': 'Capture\tsHiFt+cTrL+f5', 'id': '040007'};
      await menu([
        {'label': 'Top-level\tF8', 'id': '800'},
        {
          'label': 'Tools\tF9',
          'id': '900',
          'children': [
            {
              'label': 'Nested tools',
              'children': [capture],
            },
            {'label': 'Blocked\tF10', 'id': '1000', 'enabled': false},
            {'label': 'Ignored aliases\tControl+Alt+Cmd+Meta+F6', 'id': '600'},
            {'label': 'Option and Command\tOption+Command+F7', 'id': '700'},
            {'label': 'Save\tCtrl+S', 'id': '500'},
            {'label': 'Invalid\tCtrl+NotAKey', 'id': 'invalid'},
          ],
        },
      ]);
      await menu([
        {
          'label': 'Stale',
          'children': [
            {'label': 'Stale\tF11', 'id': 'stale'},
          ],
        },
      ], session: 99);
      opening.complete({'textureId': 7, 'session': 1});
      await tester.pump();
      await emit(const MethodCall('frameSize', {'width': 320, 'height': 240}));
      await tester.pumpAndSettle();

      const ctrl = LogicalKeyboardKey.controlLeft;
      const shift = LogicalKeyboardKey.shiftRight;
      const option = LogicalKeyboardKey.altRight;
      const command = LogicalKeyboardKey.metaLeft;
      const f5 = LogicalKeyboardKey.f5;
      await tester.sendKeyDownEvent(ctrl);
      await tester.sendKeyEvent(f5);
      await tester.sendKeyDownEvent(shift);
      await tester.sendKeyDownEvent(f5);
      await tester.sendKeyRepeatEvent(f5);
      await tester.sendKeyUpEvent(ctrl);
      await tester.sendKeyRepeatEvent(f5);
      await tester.sendKeyUpEvent(f5);
      await tester.sendKeyUpEvent(shift);
      await tester.sendKeyDownEvent(option);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.sendKeyDownEvent(command);
      await tester.sendKeyEvent(LogicalKeyboardKey.f7);
      await tester.sendKeyUpEvent(command);
      await tester.sendKeyUpEvent(option);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.sendKeyDownEvent(ctrl);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(ctrl);
      for (final key in [
        LogicalKeyboardKey.f8,
        LogicalKeyboardKey.f9,
        LogicalKeyboardKey.f10,
        LogicalKeyboardKey.f11,
      ]) {
        await tester.sendKeyEvent(key);
      }

      await menu([
        {
          'label': 'Tools',
          'children': [
            {...capture, 'enabled': false},
          ],
        },
      ]);
      await tester.sendKeyDownEvent(ctrl);
      await tester.sendKeyDownEvent(shift);
      await tester.sendKeyEvent(f5);
      await tester.sendKeyUpEvent(shift);
      await tester.sendKeyUpEvent(ctrl);

      expect(
        calls
            .where((call) => call.method == 'majiroWindowCommand')
            .map((call) => call.arguments),
        [
          {'session': 1, 'command': '040007'},
          {'session': 1, 'command': '700'},
          {'session': 1, 'command': '600'},
          {'session': 1, 'command': '500'},
        ],
      );
      expect(
        calls
            .where((call) => call.method == 'input')
            .map((call) => call.arguments as Map)
            .where((event) => event['key'] == 0x74),
        [
          {'type': 5, 'key': 0x74, 'modifiers': 0x04},
          {'type': 6, 'key': 0x74, 'modifiers': 0x04},
          {'type': 5, 'key': 0x74, 'modifiers': 0x05},
          {'type': 6, 'key': 0x74, 'modifiers': 0x05},
        ],
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets('platform text prompt can unwind while playback leaves', (
    tester,
  ) async {
    final inGame = ValueNotifier(true);
    addTearDown(inGame.dispose);
    Widget app() => MaterialApp(
      home: ValueListenableBuilder<bool>(
        valueListenable: inGame,
        builder: (_, isPlaying, _) => isPlaying
            ? RuntimePlayerPage(
                game: const GameEntry(
                  path: path,
                  title: 'System 3.5',
                  runtime: 'xsystem35',
                ),
                onStarted: () {},
                onFinished: (_) {},
              )
            : const Text('Library'),
      ),
    );
    await tester.pumpWidget(app());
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
    final result = Completer<Object?>();
    unawaited(
      messenger.handlePlatformMessage(
        runtimeChannel.name,
        runtimeChannel.codec.encodeMethodCall(
          const MethodCall('runtimePlatformDialog', {
            'session': 1,
            'argument': 'title=Name&text_field=1&text=Original',
          }),
        ),
        (data) => result.complete(runtimeChannel.codec.decodeEnvelope(data!)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '春花');
    inGame.value = false;
    await tester.pumpWidget(app());
    expect(tester.takeException(), isNull);
    await tester.tap(find.widgetWithText(TextButton, 'OK'));
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    expect(await result.future, 'result=1&text=${Uri.encodeComponent('春花')}');
  });

  testWidgets('first game frame preserves Siglus binding dialog focus', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RuntimePlayerPage(
          game: const GameEntry(path: path, title: 'Siglus', runtime: 'siglus'),
          onStarted: () {},
          onFinished: (_) {},
        ),
      ),
    );
    await tester.pump();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> send(MethodCall call) => messenger.handlePlatformMessage(
      runtimeChannel.name,
      runtimeChannel.codec.encodeMethodCall(call),
      (_) {},
    );
    unawaited(
      send(
        MethodCall('siglusBindings', {
          'session': 1,
          'bindings': List<int>.filled(32, 0),
          'devices': <String>[],
        }),
      ),
    );
    await tester.pump();
    await send(const MethodCall('frameSize', {'width': 640, 'height': 480}));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Decide / Enter'), findsOneWidget);
    expect(calls.where((call) => call.method == 'input'), isEmpty);
    await tester.tap(find.text('Decide / Enter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(calls.where((call) => call.method == 'input'), hasLength(2));
  });

  testWidgets(
    'an Apple Siglus session enables its virtual gamepad on open',
    (tester) async {
      pendingOpen = Future.value({
        'textureId': 1,
        'session': 1,
        'siglusPad': true,
      });
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Siglus',
              runtime: 'siglus',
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
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('A'));
      await tester.tap(find.byTooltip('Hide game controls'));
      expect(calls.where((call) => call.method == 'input'), isEmpty);
      expect(
        calls
            .where((call) => call.method == 'siglusPad')
            .map((call) => call.arguments),
        [
          {'session': 1, 'button': 0, 'down': true},
          {'session': 1, 'button': 0, 'down': false},
          {'session': 1},
        ],
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'Siglus blocks physical controller input while Flutter owns a modal',
    (tester) async {
      final android = defaultTargetPlatform == TargetPlatform.android;
      pendingOpen = Future.value({
        'textureId': 1,
        'session': 42,
        if (android) 'route': {'runtime': 'siglus'} else 'siglusPad': true,
      });
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Siglus',
              runtime: 'siglus',
            ),
            onStarted: () {},
            onFinished: (_) {},
          ),
        ),
      );
      await tester.pump();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Future<void> send(MethodCall call) => messenger.handlePlatformMessage(
        runtimeChannel.name,
        runtimeChannel.codec.encodeMethodCall(call),
        (_) {},
      );
      Iterable<Object?> blocks() => calls
          .where((call) => call.method == 'siglusControllerBlock')
          .map((call) => call.arguments);
      const blocked = {'session': 42, 'blocked': true};
      const unblocked = {'session': 42, 'blocked': false};
      const prompt = MethodCall('runtimePlatformDialog', {
        'session': 42,
        'argument': 'title=Game%20prompt&text_field=1&text=Original',
      });

      await send(const MethodCall('frameSize', {'width': 640, 'height': 480}));
      await tester.pumpAndSettle();
      expect(blocks(), isEmpty);
      unawaited(send(prompt));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked]);
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked, unblocked]);
      calls.clear();

      if (android) {
        await send(const MethodCall('siglusWindow', {'session': 42}));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Type text'));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked]);

      unawaited(send(prompt));
      await tester.pumpAndSettle();
      expect(find.text('Game prompt'), findsOneWidget);
      expect(blocks(), [blocked]);
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked]);

      await tester.enterText(find.byType(TextField), '界');
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked, unblocked]);
      final text = calls.indexWhere((call) => call.method == 'input');
      final resume = calls.lastIndexWhere(
        (call) => call.method == 'siglusControllerBlock',
      );
      expect(calls[text].arguments, {'type': 7, 'unicode': 0x754c});
      expect(text, lessThan(resume));

      await tester.tap(find.byKey(const Key('exit-game')));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked, unblocked, blocked]);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked, unblocked, blocked, unblocked]);

      await tester.tap(find.byKey(const Key('exit-game')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-exit')));
      await tester.pumpAndSettle();
      expect(blocks(), [blocked, unblocked, blocked, unblocked, blocked]);
      expect(calls.last.method, 'close');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('picking an ExHIBIT display mode returns it immediately', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RuntimePlayerPage(
          game: const GameEntry(
            path: path,
            title: 'ExHIBIT',
            runtime: 'exhibit',
          ),
          onStarted: () {},
          onFinished: (_) {},
        ),
      ),
    );
    await tester.pump();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> send(MethodCall call, PlatformMessageResponseCallback reply) =>
        messenger.handlePlatformMessage(
          runtimeChannel.name,
          runtimeChannel.codec.encodeMethodCall(call),
          reply,
        );
    await send(
      const MethodCall('frameSize', {'width': 640, 'height': 480}),
      (_) {},
    );

    Future<Object?> pick(String option) async {
      final result = Completer<Object?>();
      unawaited(
        send(
          const MethodCall('exhibitDisplaySettings', {'session': 1}),
          (data) => result.complete(runtimeChannel.codec.decodeEnvelope(data!)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pumpAndSettle();
      expect(find.text('Display settings'), findsNothing);
      return result.future;
    }

    expect(await pick('Stretch'), 'stretch');
    expect(await pick('Keyboard shortcuts'), 'shortcuts');
    expect(await pick('Close'), isNull);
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
          playDurationSeconds: 3780,
        ),
      ],
    ).save();
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Manage game'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game details'));
    await tester.pumpAndSettle();
    expect(find.text(path), findsNothing);
    final location = find.text('Location');
    await tester.ensureVisible(location);
    await tester.tap(location);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SelectableText, path), findsOneWidget);
    expect(find.text('Data.PART.XP3'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(detailTitle)).data, 'Original title');
    expect(find.textContaining('1h 3m'), findsOneWidget);

    await tester.ensureVisible(find.text('Rename'));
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
      'playDurationSeconds': 3780,
    });
    expect(tester.widget<Text>(find.byKey(detailTitle)).data, '巡音');
    await tester.tap(detailBack);
    await tester.pumpAndSettle();
    expect(find.text('巡音'), findsOneWidget);

    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game folder'));
    await tester.pumpAndSettle();
    final reimported = (await ShellData.load()).games.single;
    expect(reimported.title, '巡音');
    expect(reimported.lastPlayed, 42);
    expect(reimported.playDurationSeconds, 3780);
    expect(reimported.launchFile, 'Data.PART.XP3');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    expect(find.text('巡音'), findsOneWidget);
  });

  testWidgets('keeps primary actions reachable with enlarged text', (
    tester,
  ) async {
    final binding = tester.binding;
    await binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => binding.setSurfaceSize(null));
    binding.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(binding.platformDispatcher.clearTextScaleFactorTestValue);
    await const ShellData(
      games: [
        GameEntry(
          path: path,
          title: 'A game with a long title that needs several lines',
          runtime: 'onscripter',
        ),
      ],
    ).save();
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Manage game'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Game details'));
    await tester.pumpAndSettle();
    final start = find.byKey(const Key('game-details-start'));
    await tester.ensureVisible(start);
    expect(start.hitTestable(), findsOneWidget);
    await tester.tap(detailBack);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-appearance')));
    await tester.pumpAndSettle();
    final darkMode = find.byKey(const Key('theme-dark'));
    await tester.ensureVisible(darkMode);
    await tester.tap(darkMode);
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(darkMode)).brightness, Brightness.dark);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'game details keep the expanded sections across rotation',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(402, 874));
      await const ShellData(
        games: [
          GameEntry(path: path, title: 'ONS fixture', runtime: 'onscripter'),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Manage game'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();

      final gallery = find.byKey(const Key('game-details-cover'));
      final title = find.byKey(detailTitle);
      expect(
        tester.getBottomLeft(gallery).dy,
        lessThan(tester.getTopLeft(title).dy),
      );
      final information = find.text('Game information');
      await tester.ensureVisible(information);
      await tester.tap(information);
      await tester.pumpAndSettle();
      expect(find.text('Rename'), findsNothing);

      await tester.binding.setSurfaceSize(const Size(874, 402));
      await tester.pumpAndSettle();
      expect(
        tester.getTopRight(gallery).dx,
        lessThan(tester.getTopLeft(title).dx),
      );
      expect(find.text('Rename'), findsNothing);
      final play = find.byKey(const Key('game-details-start'));
      await tester.ensureVisible(play);
      await tester.tap(play);
      await tester.pump();
      expect(calls.lastWhere((call) => call.method == 'open').arguments, {
        'path': path,
        'runtime': 'onscripter',
        'defaultGameScaling': 'linear',
        'pluginLoadMode': 'krkrsdl3',
      });
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'game detail preferences persist and override the app during native playback',
    (tester) async {
      gameRenderScaling = 'linear';
      gameFileOutputResolution = '2k';
      await const ShellData(
        playback: (
          scaling: GameScaling.linear,
          outputResolution: GameOutputResolution.fourK,
          frameEnhancement: FrameEnhancementSettings.off,
          touchControls: false,
          keyboardOpacity: 1,
        ),
        games: [
          GameEntry(path: path, title: 'ONS fixture', runtime: 'onscripter'),
          GameEntry(
            path: '/test/alice',
            title: 'Other game',
            runtime: 'system3',
          ),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Manage game').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();

      Future<void> tapVisible(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> choose(String key, String value) async {
        await tapVisible(find.byKey(Key(key)));
        await tapVisible(find.text(value).last);
      }

      await tapVisible(find.text('Graphics & rendering'));
      expect(find.text('Game file (Linear)'), findsOneWidget);
      expect(find.text('Game file (2K)'), findsOneWidget);
      expect(
        calls
            .singleWhere((call) => call.method == 'gameRenderSettings')
            .arguments,
        {'path': path},
      );
      await choose('game-output-resolution', 'Original');
      await choose('game-output-resolution', 'Game file (2K)');
      expect(
        tester
            .widget<DropdownButton<String>>(
              find.byKey(const Key('game-output-resolution')),
            )
            .value,
        '',
      );
      await choose('game-output-resolution', '1080p');
      await choose('game-scaling-filter', 'MetalFX Spatial');
      await tapVisible(find.text('Game controls'));
      await choose('game-touch-controls', 'Show');
      await choose('game-control-layout', 'Action keys');
      final slider = tester.widget<Slider>(
        find.byKey(const Key('game-keyboard-opacity')),
      );
      slider.onChanged!(0.55);
      await tester.pump(const Duration(milliseconds: 210));
      await tester.pumpAndSettle();
      final library = await ShellData.load();
      expect(library.games.first.playback, (
        scaling: GameScaling.metalFxSpatial,
        outputResolution: GameOutputResolution.fullHd,
        frameEnhancement: null,
        touchControls: true,
        keyboardOpacity: 0.55,
        controlLayout: GameControlLayout.actions,
      ));
      expect(library.games.last.playback, emptyGamePlayback);
      expect(library.playback.touchControls, isFalse);

      await tapVisible(find.byKey(const Key('clear-game-cache')));
      expect(
        calls.lastWhere((call) => call.method == 'clearGameCache').arguments,
        {'path': path},
      );
      expect(find.text('0 B'), findsOneWidget);
      expect(
        calls.where((call) => call.method == 'clearRuntimeCache'),
        isEmpty,
      );

      final start = find.byKey(const Key('game-details-start'));
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pump();
      final player = tester.widget<RuntimePlayerPage>(
        find.byType(RuntimePlayerPage),
      );
      expect(
        player.preferences,
        library.games.first.playback.resolve(library.playback),
      );
      expect(player.controlLayout, GameControlLayout.actions);
      expect(player.scalingOverride, GameScaling.metalFxSpatial);
      expect(player.outputResolutionOverride, GameOutputResolution.fullHd);
      final arguments =
          calls.lastWhere((call) => call.method == 'open').arguments as Map;
      expect(arguments['gameScalingOverride'], 'metalfx_spatial');
      expect(arguments['gameOutputResolutionOverride'], '1080p');
      expect(arguments.containsKey('defaultGameOutputResolution'), isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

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
    await tester.ensureVisible(change);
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

    await tester.tap(detailBack);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(playButton));
    await tester.pump();
    expect(calls.lastWhere((call) => call.method == 'open').arguments, {
      'path': path,
      'bookmark': 'opaque-bookmark',
      'launchFile': 'Script.HCB',
      'runtime': 'rfvp',
      'defaultGameScaling': 'linear',
      'pluginLoadMode': 'krkrsdl3',
    });

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    await details();
    await tester.ensureVisible(find.text('Restore auto-detection'));
    await tester.tap(find.text('Restore auto-detection'));
    await tester.pumpAndSettle();
    expect(find.text('Detect automatically'), findsOneWidget);
    expect((await ShellData.load()).games.single.launchFile, '');

    await tester.tap(detailBack);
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
      final section = find.text('Cover');
      await tester.ensureVisible(section);
      await tester.tap(section);
      await tester.pumpAndSettle();
    }

    await openDetails();
    await tester.ensureVisible(find.text('Set cover'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set cover'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Browse local files'));
    await tester.pumpAndSettle();
    expect(currentImage(), cover);
    expect(calls.lastWhere((call) => call.method == 'saveCover').arguments, {
      'path': path,
      'bookmark': 'opaque-bookmark',
      'sourcePath': '/photos/new.png',
      'sourceBookmark': 'image-bookmark',
    });
    await tester.tap(detailBack);
    await tester.pumpAndSettle();
    expect(currentImage(), cover);

    await openDetails();
    await tester.ensureVisible(find.text('Clear cover'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear cover'));
    await tester.pumpAndSettle();
    expect(image, findsNothing);
    await tester.tap(detailBack);
    await tester.pumpAndSettle();
    expect(image, findsNothing);
  });

  testWidgets(
    'iOS offers local files, VNDB search and the photo library as cover sources',
    (tester) async {
      await const ShellData(
        games: [
          GameEntry(
            path: path,
            title: 'Aether novel',
            runtime: 'onscripter',
            bookmark: 'opaque-bookmark',
          ),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Manage game'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Cover'));
      await tester.tap(find.text('Cover'));
      await tester.pumpAndSettle();

      Future<void> showSources() async {
        final setCover = find.text('Set cover');
        await tester.ensureVisible(setCover);
        await tester.tap(setCover);
        await tester.pumpAndSettle();
      }

      await showSources();
      expect(find.text('Browse local files'), findsOneWidget);
      expect(find.text('Browse photos'), findsOneWidget);
      expect(calls.where((call) => call.method == 'chooseCover'), isEmpty);
      await tester.tap(find.text('Search VNDB'));
      await tester.pumpAndSettle();
      final query = tester.widget<TextField>(
        find.byKey(const Key('vndb-cover-query')),
      );
      expect(query.controller?.text, 'Aether novel');
      expect(find.text('Search'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await showSources();
      await tester.tap(find.text('Browse photos'));
      await tester.pumpAndSettle();
      expect(find.text('No cover set'), findsOneWidget);
      photoPicked = true;
      await showSources();
      await tester.tap(find.text('Browse photos'));
      await tester.pumpAndSettle();
      expect(find.text('Clear cover'), findsOneWidget);
      expect(
        calls.lastWhere((call) => call.method == 'chooseCoverPhoto').arguments,
        {'path': path, 'bookmark': 'opaque-bookmark'},
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'iOS auto sync confirms enabling and keeps the previous setting on failure',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final changes = <Map<Object?, Object?>>[];
      final enabling = Completer<bool>();
      messenger.setMockMethodCallHandler(saveSyncChannel, (call) async {
        if (call.method == 'enabled') return false;
        changes.add(call.arguments as Map<Object?, Object?>);
        if (changes.length == 1) return enabling.future;
        return changes.last['enabled'];
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(saveSyncChannel, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GameSaveActions(
              game: const GameEntry(
                path: path,
                title: 'Game',
                runtime: 'onscripter',
                bookmark: 'game-bookmark',
              ),
              busy: false,
              onBusyChanged: (_) {},
              recordSaveBackup: (_) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('automatic-save-sync'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(changes, isEmpty);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enable sync'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
      expect(changes.single, {
        'path': path,
        'bookmark': 'game-bookmark',
        'title': 'Game',
        'runtime': 'onscripter',
        'enabled': true,
      });
      enabling.completeError(PlatformException(code: 'save_sync_failed'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not change automatic sync. Try again.'),
        findsOneWidget,
      );
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enable sync'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(changes.last['enabled'], isFalse);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'iOS auto sync reloads after changing the launch entry',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final automatic = Completer<bool>();
      final explicit = Completer<bool>();
      messenger.setMockMethodCallHandler(saveSyncChannel, (call) {
        expect(call.method, 'enabled');
        final arguments = call.arguments as Map<Object?, Object?>;
        return arguments['launchFile'] == 'data.xp3'
            ? explicit.future
            : automatic.future;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(saveSyncChannel, null),
      );

      Widget details(String? launchFile) => MaterialApp(
        home: Scaffold(
          body: GameSaveActions(
            game: GameEntry(
              path: path,
              title: 'Mixed game',
              runtime: 'kirikiri',
              launchFile: launchFile,
            ),
            busy: false,
            onBusyChanged: (_) {},
            recordSaveBackup: (_) async => true,
          ),
        ),
      );

      final toggle = find.byKey(const Key('automatic-save-sync'));
      await tester.pumpWidget(details(null));
      await tester.pumpWidget(details('data.xp3'));
      explicit.complete(true);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);

      automatic.complete(false);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);

      await tester.pumpWidget(details(null));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'can cancel a launch while iCloud saves are being prepared',
    (tester) async {
      final opening = Completer<Map<String, int>>();
      pendingOpen = opening.future;
      final results = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: RuntimePlayerPage(
            game: const GameEntry(
              path: path,
              title: 'Game',
              runtime: 'onscripter',
            ),
            onStarted: () => fail('The pending game should never start'),
            onFinished: results.add,
          ),
        ),
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      await messenger.handlePlatformMessage(
        runtimeChannel.name,
        runtimeChannel.codec.encodeMethodCall(
          const MethodCall('saveSyncPreparing'),
        ),
        (_) {},
      );
      await tester.pump();
      expect(find.text('Preparing iCloud saves…'), findsOneWidget);
      expect(
        calls.singleWhere((call) => call.method == 'open').arguments,
        containsPair('runtime', 'onscripter'),
      );
      await tester.tap(find.byKey(const Key('cancel-sync-launch')));
      await tester.pump();
      expect(calls.where((call) => call.method == 'close'), hasLength(1));
      opening.completeError(PlatformException(code: 'launch_cancelled'));
      await tester.pump();
      expect(results, [null]);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'Android shows local saves only when linked and recovers the native backup ID',
    (tester) async {
      await const ShellData(
        games: [
          GameEntry(path: path, title: 'ONS fixture', runtime: 'onscripter'),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      Future<void> openDetails() async {
        await tester.tap(find.byTooltip('Manage game'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Game details'));
        await tester.pumpAndSettle();
      }

      await openDetails();
      expect(find.text('Export saves'), findsNothing);
      expect(
        calls.where((call) => call.method == 'previousSaveBackup'),
        isEmpty,
      );

      await tester.tap(detailBack);
      await tester.pumpAndSettle();
      androidSaveArchives = true;
      previousAndroidBackup = 'retained-by-the-android-host';
      await openDetails();
      expect(find.text('Export saves'), findsOneWidget);
      expect(find.text('Restore from backup'), findsOneWidget);
      expect(find.text('Recover legacy saves'), findsNothing);
      expect(find.text('Export previous saves'), findsOneWidget);
      expect(find.text('iCloud Drive'), findsNothing);
      expect(
        calls
            .singleWhere((call) => call.method == 'previousSaveBackup')
            .arguments,
        {'path': path},
      );
      expect(
        (await ShellData.load()).games.single.lastSaveBackup,
        previousAndroidBackup,
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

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

      await tester.tap(detailBack);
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

  testWidgets(
    'recovers Minori saves only after confirmation and reports the native outcome',
    (tester) async {
      androidSaveArchives = true;
      final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
      if (isIOS) {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(saveSyncChannel, (call) async {
          expect(call.method, 'enabled');
          return true;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(saveSyncChannel, null);
        });
      }
      await const ShellData(
        games: [
          GameEntry(
            path: path,
            title: 'Minori fixture',
            runtime: 'minori',
            bookmark: 'game-bookmark',
          ),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Manage game'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Game details'));
      await tester.pumpAndSettle();

      Future<void> openRecovery() async {
        final recovery = find.text('Recover legacy saves');
        await tester.ensureVisible(recovery);
        await tester.tap(recovery);
        await tester.pumpAndSettle();
        expect(find.text('Recover legacy saves?'), findsOneWidget);
        expect(
          find.textContaining('those saves belong to Minori fixture'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Existing iCloud saves can replace'),
          isIOS ? findsOneWidget : findsNothing,
        );
      }

      await openRecovery();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'recoverLegacyMinoriSaves'),
        isEmpty,
      );

      await openRecovery();
      await tester.tap(find.text('Choose folder'));
      await tester.pumpAndSettle();
      expect(find.text('Legacy saves recovered.'), findsNothing);
      expect(find.text('Recover legacy saves'), findsOneWidget);

      minoriRecovery = Future.value({'error': 'target_not_empty', 'count': 0});
      await openRecovery();
      await tester.tap(find.text('Choose folder'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('already has local save data'),
        findsOneWidget,
      );

      final pending = Completer<Map<String, Object?>?>();
      minoriRecovery = pending.future;
      await openRecovery();
      await tester.tap(find.text('Choose folder'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        calls
            .lastWhere((call) => call.method == 'recoverLegacyMinoriSaves')
            .arguments,
        {
          'path': path,
          'bookmark': 'game-bookmark',
          'runtime': 'minori',
          'title': 'Minori fixture',
        },
      );
      expect(find.text('Recovering legacy saves…'), findsOneWidget);
      expect(find.text('Legacy saves recovered.'), findsNothing);
      pending.complete({'error': '', 'count': 2});
      await tester.pumpAndSettle();
      expect(find.text('Legacy saves recovered.'), findsOneWidget);
      expect((await ShellData.load()).games.single.lastSaveBackup, isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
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
    'merges an archive into a game directory and retains the direct card grant',
    (tester) async {
      const shared = '/managed/Shared System 4';
      const alias = '$shared/archive.a';
      final isAndroid = defaultTargetPlatform == TargetPlatform.android;
      androidGameArchives = isAndroid;
      archiveInspection = Completer<Map<String, Object?>>()
        ..complete({
          'status': 0,
          'format': 'zip',
          'entries': 1,
          'canStrip': true,
        });
      archiveExtraction = {
        'status': 0,
        'gamePath': alias,
        'directFile': 'archive.a',
        if (!isAndroid) 'bookmark': 'verified-parent-grant',
      };
      await const ShellData(
        games: [
          GameEntry(
            path: shared,
            title: 'Shared install',
            runtime: 'xsystem4',
            bookmark: 'directory-grant',
          ),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Compressed archive'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import location'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shared install').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SwitchListTile>(
              find.widgetWithText(
                SwitchListTile,
                'Remove the archive’s outer folder',
              ),
            )
            .value,
        isTrue,
      );

      final policy = find.text('Keep both');
      await tester.ensureVisible(policy);
      await tester.tap(policy);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replace existing files').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Extract and import'));
      await tester.pumpAndSettle();
      expect(find.text('Replace existing files?'), findsOneWidget);
      expect(calls.where((call) => call.method == 'extractArchive'), isEmpty);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'extractArchive'), isEmpty);
      expect(find.text('Shared install').last, findsOneWidget);
      await tester.tap(find.text('Extract and import'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replace files'));
      await tester.pumpAndSettle();
      expect(
        calls.singleWhere((call) => call.method == 'extractArchive').arguments,
        containsPair('destinationPath', shared),
      );
      expect(
        calls.singleWhere((call) => call.method == 'extractArchive').arguments,
        allOf(
          containsPair('destinationBookmark', 'directory-grant'),
          defaultTargetPlatform == TargetPlatform.iOS
              ? containsPair('destinationFromLibrary', 'true')
              : isNot(contains('destinationFromLibrary')),
          containsPair('layout', 'strip'),
          containsPair('conflict', 'replace'),
        ),
      );
      expect(calls.lastWhere((call) => call.method == 'inspect').arguments, {
        'path': alias,
        'directFile': 'archive.a',
        if (!isAndroid) 'bookmark': 'verified-parent-grant',
      });
      final games = (await ShellData.load()).games;
      expect(games.map((game) => game.path), unorderedEquals([shared, alias]));
      final imported = games.singleWhere((game) => game.path == alias);
      expect(imported.runtime, 'xsystem4');
      expect(imported.directFile, 'archive.a');
      expect(imported.launchFile, isNull);
      expect(imported.bookmark, isAndroid ? null : 'verified-parent-grant');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'Android archive import preserves the folder choice and one card per document',
    (tester) async {
      androidGameArchives = true;
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      Future<void> selectArchive() async {
        await tester.tap(find.byKey(importButton));
        await tester.pumpAndSettle();
        expect(find.text('Game folder'), findsOneWidget);
        await tester.tap(find.text('Compressed archive'));
        await tester.pumpAndSettle();
      }

      await selectArchive();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect((await ShellData.load()).games, isEmpty);
      expect(
        calls
            .singleWhere((call) => call.method == 'discardGameArchive')
            .arguments,
        'selected-document',
      );

      for (var attempt = 0; attempt < 2; attempt++) {
        failArchiveDiscard = attempt == 1;
        await selectArchive();
        await tester.enterText(
          find.widgetWithText(TextField, 'Archive password'),
          'test password',
        );
        await tester.tap(find.text('Extract and import'));
        await tester.pumpAndSettle();
        final imported = (await ShellData.load()).games.single;
        expect(imported.path, '/managed/archive-canonical');
        expect(
          imported.title,
          attempt == 0 ? 'The KiriKiri Game' : 'Renamed KiriKiri Game',
        );
        expect(imported.runtime, 'kirikiri');
        if (attempt == 0) {
          await tester.tap(find.byTooltip('Manage game'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Game details'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Rename'));
          await tester.tap(find.text('Rename'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.widgetWithText(TextField, 'Title'),
            'Renamed KiriKiri Game',
          );
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await tester.pumpAndSettle();
          await tester.tap(detailBack);
          await tester.pumpAndSettle();
        }
      }
      expect(
        calls
            .where((call) => call.method == 'extractArchive')
            .map((call) => call.arguments),
        List.filled(2, {
          'path': 'The KiriKiri Game.zip',
          'archiveToken': 'selected-document',
          'password': 'test password',
        }),
      );
      expect(
        calls.where((call) => call.method == 'discardGameArchive'),
        hasLength(3),
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android displays a split archive as one import and keeps its shared name',
    (tester) async {
      androidGameArchives = true;
      archiveVolumeCount = 3;
      archiveInspection = Completer<Map<String, Object?>>()
        ..complete({
          'status': 0,
          'format': 'zip',
          'entries': 3,
          'archiveName': 'The KiriKiri Game',
        });
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();
      expect(
        find.text('For a split archive, select all parts together.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Compressed archive'));
      await tester.pumpAndSettle();
      expect(find.text('The KiriKiri Game'), findsOneWidget);
      expect(find.text('3 archive parts'), findsOneWidget);
      await tester.tap(find.text('Extract and import'));
      await tester.pumpAndSettle();
      expect((await ShellData.load()).games.single.title, 'The KiriKiri Game');
      expect(
        calls.singleWhere((call) => call.method == 'extractArchive').arguments,
        containsPair('archiveToken', 'selected-document'),
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android cancels a pending archive read and releases its selection',
    (tester) async {
      androidGameArchives = true;
      archiveInspection = Completer();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Compressed archive'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Reading archive…'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Import archive'), findsNothing);
      expect((await ShellData.load()).games, isEmpty);
      expect(
        calls.where((call) => call.method == 'cancelArchive'),
        hasLength(1),
      );
      expect(
        calls.where((call) => call.method == 'discardGameArchive'),
        hasLength(1),
      );
      expect(calls.where((call) => call.method == 'extractArchive'), isEmpty);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android without archive support can import a folder or Godot game cards',
    (tester) async {
      androidGameArchives = false;
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(importButton));
      await tester.pumpAndSettle();
      expect(find.text('Compressed archive'), findsNothing);
      expect(find.text('Godot game cards'), findsOneWidget);
      await tester.tap(find.text('Game folder'));
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'chooseFolder'),
        hasLength(1),
      );
      expect((await ShellData.load()).games.single.path, path);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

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
      expect(find.byType(AlertDialog), findsNothing);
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
      expect(find.text('Link copied.'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'shows bundle version and copies the visible diagnostics summary',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(402, 874));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      final settings = find.byKey(const Key('nav-settings'));
      final back = find.byKey(const Key('settings-back'));
      await tester.tap(settings);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-about')));
      await tester.pumpAndSettle();
      expect(find.text('0.1.0 (7)'), findsOneWidget);
      await tester.tap(back);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings-diagnostics')));
      await tester.pumpAndSettle();
      final text = tester
          .widget<SelectableText>(
            find.byKey(const Key('settings-diagnostics-summary')),
          )
          .data;
      expect(text, startsWith('Aether 0.1.0 (7)'));
      expect(text, contains('AliceSoft System 3.5/3.9'));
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
      await tester.tap(find.byKey(const Key('settings-copy-diagnostics')));
      await tester.pumpAndSettle();
      expect(copied, {'text': text});
      expect(find.text('Diagnostics copied.'), findsOneWidget);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.text('Diagnostics copied.'), findsNothing);

      await tester.tap(find.byKey(const Key('settings-storage')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-open-library')));
      await tester.pumpAndSettle();
      expect(find.byKey(importButton), findsOneWidget);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-open-library')), findsOneWidget);
    },
  );

  testWidgets(
    'applies preferences immediately and retains the settings page after switching tabs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.byKey(const Key('save-settings')), findsNothing);
      final dark = find.byKey(const Key('theme-dark'));
      await tester.tap(dark);
      await tester.pump();
      expect(Theme.of(tester.element(dark)).brightness, Brightness.dark);
      expect(stored, isNull);
      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        Theme.of(tester.element(find.byKey(importButton))).brightness,
        Brightness.dark,
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect((await ShellData.load()).appearance.dark, isTrue);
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
      final background = find.byKey(const Key('background-effects'));
      expect(tester.widget<CupertinoSwitch>(background).value, isTrue);
      await tester.tap(background);
      await tester.pumpAndSettle();
      expect(tester.widget<CupertinoSwitch>(background).value, isFalse);

      expect(find.byType(NavigationBar), findsNothing);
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
      final bar = find.byType(NavigationBar);
      expect(tester.widget<NavigationBar>(bar).selectedIndex, 3);
      expect(find.byKey(const Key('settings-appearance')), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-appearance')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-back')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 250));
      expect((await ShellData.load()).appearance.backgroundEffects, isFalse);
      expect(tester.widget<NavigationBar>(bar).selectedIndex, 3);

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

  testWidgets('keeps cache cleanup running across tabs and retries failure', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(402, 874));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final measurement = Completer<int>();
    measureCache = () => measurement.future;
    final cleanup = Completer<int>();
    clearCache = () => cleanup.future;
    final settings = find.byKey(const Key('nav-settings'));
    final clear = find.byKey(const Key('clear-runtime-cache'));
    final retry = find.byKey(const Key('retry-runtime-cache'));
    await tester.pumpWidget(const AetherPlayerApp());
    await tester.pumpAndSettle();
    await tester.tap(settings);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-storage')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Calculating usage…'), findsOneWidget);
    expect(clear, findsNothing);

    measurement.complete(2048);
    await tester.pumpAndSettle();
    expect(find.text('2.0 KiB'), findsOneWidget);
    await tester.tap(clear);
    await tester.pump();
    expect(find.text('Clearing cache…'), findsOneWidget);
    expect(find.text('0 B'), findsNothing);

    await tester.tap(find.byKey(const Key('settings-back')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.byKey(const Key('nav-games')));
    await tester.pumpAndSettle();
    expect(find.byKey(importButton), findsOneWidget);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-storage')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Clearing cache…'), findsOneWidget);
    expect(calls.where((call) => call.method == 'cacheUsage'), hasLength(1));
    expect(
      calls.where((call) => call.method == 'clearRuntimeCache'),
      hasLength(1),
    );

    cleanup.completeError(PlatformException(code: 'cache_file_access'));
    await tester.pumpAndSettle();
    expect(find.text('Could not clear the cache.'), findsOneWidget);
    expect(find.text('0 B'), findsNothing);
    clearCache = () => 0;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('0 B'), findsOneWidget);
    expect(retry, findsNothing);
    expect(
      calls.where((call) => call.method == 'clearRuntimeCache'),
      hasLength(2),
    );
  });

  testWidgets(
    'serializes preference and library writes and retries the latest preference',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final firstSave = Completer<void>();
      var attempts = 0;
      beforeShellSave = () async {
        attempts++;
        if (attempts == 1) await firstSave.future;
        if (attempts == 3) throw PlatformException(code: 'shell_storage');
      };
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      final settings = find.byKey(const Key('nav-settings'));
      await tester.tap(settings);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('theme-dark')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(attempts, 1);

      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('library-view-list')));
      await tester.pumpAndSettle();
      await tester.tap(settings);
      await tester.pumpAndSettle();
      final background = find.byKey(const Key('background-effects'));
      await tester.tap(background);
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.widget<CupertinoSwitch>(background).value, isFalse);
      expect(attempts, 1);

      firstSave.complete();
      await tester.pumpAndSettle();
      final retry = find.byKey(const Key('retry-settings'));
      expect(retry, findsOneWidget);
      expect(tester.widget<CupertinoSwitch>(background).value, isFalse);
      expect((await ShellData.load()).cards, isFalse);
      expect((await ShellData.load()).appearance.backgroundEffects, isTrue);

      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(retry, findsNothing);
      final data = await ShellData.load();
      expect(data.cards, isFalse);
      expect(data.appearance.dark, isTrue);
      expect(data.appearance.backgroundEffects, isFalse);
    },
  );

  testWidgets(
    'offers MetalFX on Apple and preserves an explicit Android selection',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(402, 874));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final apple = defaultTargetPlatform != TargetPlatform.android;
      const metalFx = Key('game-scaling-metalfx_spatial');
      final metalFxChoice = find.byKey(metalFx);
      const game = GameEntry(path: path, title: 'ONS', runtime: 'onscripter');

      Future<void> openSettings() async {
        await tester.pumpWidget(const AetherPlayerApp());
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('nav-settings')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings-display')));
        await tester.pumpAndSettle();
      }

      await const ShellData(games: [game]).save();
      await openSettings();
      if (apple) {
        expect(metalFxChoice, findsOneWidget);
        await tester.ensureVisible(metalFxChoice);
        await tester.tap(metalFxChoice);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
      } else {
        expect(metalFxChoice, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        stored = jsonEncode({
          'gameScaling': 'metalfx_spatial',
          'games': [game.toJson()],
        });
        await openSettings();
        expect(metalFxChoice, findsOneWidget);
        // Saving an unrelated preference retains the imported mode.
        final resolution = find.byKey(
          const Key('default-game-output-resolution'),
        );
        await tester.ensureVisible(resolution);
        tester
            .widget<DropdownButton<GameOutputResolution>>(resolution)
            .onChanged!(GameOutputResolution.fullHd);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
      }
      expect(
        (await ShellData.load()).playback.scaling,
        GameScaling.metalFxSpatial,
      );
      expect(jsonDecode(stored!)['gameScaling'], 'metalfx_spatial');
      await tester.tap(find.byKey(const Key('settings-back')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(playButton));
      await tester.pump();
      final arguments =
          calls.lastWhere((call) => call.method == 'open').arguments as Map;
      expect(arguments['defaultGameScaling'], 'metalfx_spatial');
      expect(arguments.containsKey('gameScalingOverride'), isFalse);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'applies saved scaling and touch control preferences to gameplay',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(402, 874));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await const ShellData(
        games: [GameEntry(path: path, title: 'ONS', runtime: 'onscripter')],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('nav-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-display')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('game-scaling-nearest')));
      await tester.pumpAndSettle();
      final resolution = find.byKey(
        const Key('default-game-output-resolution'),
      );
      await tester.ensureVisible(resolution);
      await tester.tap(resolution);
      await tester.pumpAndSettle();
      await tester.tap(find.text('4K').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<DropdownButton<GameOutputResolution>>(resolution).value,
        GameOutputResolution.fourK,
      );
      await tester.tap(find.byKey(const Key('settings-back')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-appearance')));
      await tester.pumpAndSettle();

      final opacity = find.byKey(const Key('keyboard-opacity'));
      await tester.ensureVisible(opacity);
      final changeOpacity = tester.widget<Slider>(opacity).onChanged!;
      changeOpacity(0.4);
      changeOpacity(0.7);
      changeOpacity(0.55);
      await tester.pump();
      expect(tester.widget<Slider>(opacity).value, 0.55);
      expect(find.text('55%'), findsOneWidget);

      final toggle = find.byKey(const Key('touch-controls-enabled'));
      await tester.tap(toggle);
      await tester.pump(const Duration(milliseconds: 250));
      expect(opacity, findsNothing);
      expect((await ShellData.load()).playback.touchControls, isFalse);
      await tester.tap(toggle);
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.widget<Slider>(opacity).value, 0.55);
      expect((await ShellData.load()).playback, (
        scaling: GameScaling.nearest,
        outputResolution: GameOutputResolution.fourK,
        frameEnhancement: FrameEnhancementSettings.off,
        touchControls: true,
        keyboardOpacity: 0.55,
      ));

      await tester.tap(find.byKey(const Key('settings-back')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('nav-games')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(playButton));
      await tester.pump();
      final arguments =
          calls.lastWhere((call) => call.method == 'open').arguments as Map;
      expect(arguments['defaultGameOutputResolution'], '4k');
      expect(arguments.containsKey('gameOutputResolutionOverride'), isFalse);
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
      expect(
        tester.widget<Texture>(find.byType(Texture)).filterQuality,
        FilterQuality.none,
      );
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<GameControlPad>(find.byType(GameControlPad)).opacity,
        0.55,
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );
}
