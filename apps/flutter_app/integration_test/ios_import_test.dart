import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:aether_player/media_library_page.dart';
import 'package:aether_player/video_player_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'alice_fixture.dart';
import 'archive_fixture.dart';
import 'cover_fixture.dart';
import 'launch_file_fixture.dart';
import 'save_transfer_fixture.dart';
import 'system4_fixture.dart';
import 'systemnnn_fixture.dart';
import 'text_settings_fixture.dart';

Future<(int, int, int) Function(Offset)> _sampleScreen(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
  String name,
) async {
  await tester.pump();
  final screenshot = await binding.takeScreenshot(name);
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(screenshot));
  final image = (await codec.getNextFrame()).image;
  final bytes = (await image.toByteData())!;
  final width = image.width;
  final dpr = tester.view.devicePixelRatio;
  final scaleX = dpr * width / tester.view.physicalSize.width;
  final scaleY = dpr * image.height / tester.view.physicalSize.height;
  image.dispose();
  codec.dispose();
  return (point) {
    final index =
        ((point.dy * scaleY).round() * width + (point.dx * scaleX).round()) * 4;
    return (
      bytes.getUint8(index),
      bytes.getUint8(index + 1),
      bytes.getUint8(index + 2),
    );
  };
}

Future<void> _openRuntimeGame(
  WidgetTester tester,
  Finder play,
  double aspectRatio,
) async {
  await tester.tap(play);
  final texture = find.byType(Texture);
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (texture.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await tester.pump();
  }
  expect(texture, findsOneWidget);
  await tester.pumpAndSettle();
  expect(tester.getSize(texture).aspectRatio, closeTo(aspectRatio, 0.001));
}

Future<void> _exitRuntimeGame(WidgetTester tester, Finder play) async {
  await tester.tap(find.byKey(const Key('exit-game')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('confirm-exit')));
  await tester.pumpAndSettle();
  expect(play, findsOneWidget);
}

Future<void> _expectRuntimeFrameColor(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
  String name,
  (int, int, int) expected,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  late (int, int, int) rgb;
  do {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final sample = await _sampleScreen(binding, tester, name);
    rgb = sample(tester.getCenter(find.byType(Texture)));
    if ((rgb.$1 - expected.$1).abs() < 25 &&
        (rgb.$2 - expected.$2).abs() < 25 &&
        (rgb.$3 - expected.$3).abs() < 25) {
      return;
    }
  } while (DateTime.now().isBefore(deadline));
  fail('$name expected RGB $expected, got $rgb.');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'iOS SystemNNN plays its startup movie and reloads a PC save',
    exerciseSystemNnnPlayback,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'System 4 opens an AIN, handles startup dialogs and reopens a save',
    exerciseSystem4Playback,
    skip: !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM4'),
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets('iOS discovers and hides Flash games separately from videos', (
    _,
  ) async {
    final flashFolder = await Directory.fromUri(
      Directory.systemTemp.uri.resolve('../Documents/Flash/'),
    ).create(recursive: true);
    final folder = await flashFolder.createTemp('Aether Flash ');
    addTearDown(() => folder.delete(recursive: true));
    final file = await File('${folder.path}/目录测试.SwF').writeAsString('fixture');
    await File('${folder.path}/目录测试.mp4').writeAsString('not a Flash game');
    final folderName = folder.uri.pathSegments.reversed.skip(1).first;
    final root = (await flashChannel.invokeListMethod<Map<Object?, Object?>>(
      'list',
    ))!;
    expect(
      root,
      contains(
        allOf(
          containsPair('name', folderName),
          containsPair('isDirectory', true),
        ),
      ),
    );

    Future<List<Map<Object?, Object?>>> search() async => (await flashChannel
        .invokeListMethod<Map<Object?, Object?>>('list', {'query': '目录测试'}))!;
    final match = (await search()).single;
    expect(match, containsPair('relative', '$folderName/目录测试.SwF'));
    final videoMatches = await videoChannel
        .invokeListMethod<Map<Object?, Object?>>('list', {'query': '目录测试'});
    expect(videoMatches, isEmpty);
    await flashChannel.invokeMethod<void>('remove', {
      'source': match['source'],
      'relative': match['relative'],
    });
    expect(await search(), isEmpty);
    expect(await file.exists(), isTrue);
  });

  testWidgets(
    'iOS Flash handles touch, on-screen keys, text and saves',
    (tester) async {
      const interactive = String.fromEnvironment('AETHER_FLASH_SMOKE_TOUCH');
      const storage = String.fromEnvironment('AETHER_FLASH_SMOKE_SAVE');
      const textMovie = String.fromEnvironment('AETHER_FLASH_SMOKE_TEXT');
      expect(interactive, isNotEmpty);
      expect(storage, isNotEmpty);
      expect(textMovie, isNotEmpty);
      final root = await Directory.fromUri(
        Directory.systemTemp.uri.resolve('../Documents/Flash/'),
      ).create(recursive: true);
      final folder = await root.createTemp('Aether Flash playback ');
      addTearDown(() => folder.delete(recursive: true));
      final folderName = folder.uri.pathSegments.reversed.skip(1).first;
      await File(
        '${folder.path}/Flash touch.swf',
      ).writeAsBytes(base64Decode(interactive));
      await File(
        '${folder.path}/Flash storage.swf',
      ).writeAsBytes(base64Decode(storage));
      await File(
        '${folder.path}/Flash edit field.swf',
      ).writeAsBytes(base64Decode(textMovie));

      int? texture;
      addTearDown(() async {
        if (texture case final id?) {
          await flashChannel.invokeMethod<void>('closeFlash', id);
        }
      });
      Future<Map<String, Object?>?> snapshot() =>
          flashChannel.invokeMapMethod<String, Object?>('flashState', texture);
      Future<void> open(String title) async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        texture = tester.widget<Texture>(find.byType(Texture)).textureId;
      }

      Future<void> close() async {
        await tester.tap(find.byTooltip('Back').last);
        await tester.pumpAndSettle();
        expect(await snapshot(), isNull);
        texture = null;
      }

      Future<void> expectButtonColor(
        Offset point, {
        required bool green,
      }) async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        (int, int, int)? rgb;
        do {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          final sample = await _sampleScreen(
            binding,
            tester,
            green ? 'flash-button-pressed' : 'flash-button-ready',
          );
          rgb = sample(point);
          if (rgb.$1 < 110 &&
              (green
                  ? rgb.$2 > 190 && rgb.$3 < 70
                  : rgb.$2 < 170 && rgb.$3 > 190)) {
            return;
          }
        } while (DateTime.now().isBefore(deadline));
        fail(
          'The Flash stage should show a ${green ? 'green' : 'blue'} button. '
          'Screenshot RGB at the Flash button was $rgb.',
        );
      }

      expect(
        await flashChannel.invokeMethod<bool>('playbackAvailable'),
        isTrue,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MediaLibraryPage(
              bottomInset: 0,
              kind: MediaLibraryKind.flash,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(folderName));
      await tester.pumpAndSettle();
      await open('Flash touch');
      expect(
        await snapshot(),
        allOf(containsPair('width', 550), containsPair('height', 400)),
      );
      // The Ruffle fixture changes the left button from blue to green on click.
      final stage = tester.getRect(find.byType(Texture));
      final button =
          stage.topLeft +
          Offset(stage.width * 150 / 550, stage.height * 275 / 400);
      await expectButtonColor(button, green: false);
      final touch = await tester.startGesture(button);
      await tester.pump();
      await touch.up();
      await expectButtonColor(button, green: true);

      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(await snapshot(), containsPair('paused', true));
      final firstTexture = texture;
      await tester.tap(find.byTooltip('Restart'));
      await tester.pumpAndSettle();
      texture = tester.widget<Texture>(find.byType(Texture)).textureId;
      expect(texture, isNot(firstTexture));
      expect(await snapshot(), containsPair('paused', false));
      await expectButtonColor(button, green: false);
      await close();

      await open('Flash edit field');
      // Ruffle's fixture focuses an input field containing "abcd". Twelve W's
      // move the final letters into this previously blank part of the stage.
      Future<int> inkInTextField(String name) async {
        final stage = tester.getRect(find.byType(Texture));
        final sample = await _sampleScreen(binding, tester, name);
        var ink = 0;
        for (var y = 2; y < 18; y++) {
          for (var x = 151; x < 162; x++) {
            final rgb = sample(
              stage.topLeft +
                  Offset(x * stage.width / 500, y * stage.height / 375),
            );
            if (rgb.$1 < 180 && rgb.$2 < 180 && rgb.$3 < 180) ink++;
          }
        }
        return ink;
      }

      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      expect(await inkInTextField('flash-input-initial'), 0);
      await tester.tap(find.byTooltip('Type text'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'WWWWWWWWWWWW');
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await inkInTextField('flash-input-committed'), greaterThan(5));
      await tester.tap(find.byTooltip('Backspace'));
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await inkInTextField('flash-input-backspace'), 0);
      await close();

      await open('Flash storage');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await close();
      final bank = Directory('${folder.path}/savedata/flash');
      expect(
        await bank
            .list(recursive: true)
            .any((entry) => entry.path.endsWith('/object.sol')),
        isTrue,
      );
    },
    timeout: const Timeout(Duration(seconds: 75)),
  );

  testWidgets(
    'iOS plays, captions and resumes a video from Files',
    (tester) async {
      const fixture = String.fromEnvironment('AETHER_VIDEO_SMOKE_CLIP');
      expect(
        fixture,
        isNotEmpty,
        reason: 'Pass tests/fixtures/video_playback/ios_resume.mp4',
      );
      final clipFolder = await Directory.fromUri(
        Directory.systemTemp.uri.resolve('../Documents/Video/'),
      ).create(recursive: true);
      final folder = await clipFolder.createTemp('Aether playback ');
      addTearDown(() => folder.delete(recursive: true));
      // The fixture has a 30-second H.264 color card, an AAC tone and two text tracks.
      const title = 'iOS video resume fixture';
      await File(
        '${folder.path}/$title.mp4',
      ).writeAsBytes(base64Decode(fixture));
      await File(
        '${folder.path}/$title.en.SRT',
      ).writeAsString('1\n00:00:04,000 --> 00:00:09,000\n外置字幕\n');
      final folderName = folder.uri.pathSegments.reversed.skip(1).first;
      int? texture;
      addTearDown(() async {
        if (texture case final id?) {
          await videoChannel.invokeMethod<void>('closeVideo', id);
        }
      });
      expect(
        await videoChannel.invokeMethod<bool>('playbackAvailable'),
        isTrue,
      );

      Future<Map<String, Object?>?> snapshot() =>
          videoChannel.invokeMapMethod<String, Object?>('videoState', texture);
      Future<Map<String, Object?>> pause() async =>
          (await videoChannel.invokeMapMethod<String, Object?>('pauseVideo', {
            'textureId': texture,
            'paused': true,
          }))!;
      Future<Map<String, Object?>> seek(int position) async =>
          (await videoChannel.invokeMapMethod<String, Object?>('seekVideo', {
            'textureId': texture,
            'position': position,
          }))!;
      Future<void> openVideo() async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        texture = tester.widget<Texture>(find.byType(Texture)).textureId;
      }

      Future<void> closeVideo() async {
        await tester.tap(find.byTooltip('Back').last);
        await tester.pumpAndSettle();
        expect(await snapshot(), isNull);
      }

      Future<void> expectCaption(String text) async {
        final caption = find.text(text);
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (caption.evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
        expect(caption, findsOneWidget);
      }

      Future<void> chooseSubtitle(String label) async {
        await tester.tap(find.byTooltip('Subtitles'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, label));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MediaLibraryPage(bottomInset: 0)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(folderName));
      await tester.pumpAndSettle();
      await openVideo();
      expect(
        await snapshot(),
        allOf(
          containsPair('width', 64),
          containsPair('height', 48),
          containsPair('duration', 30_000),
          containsPair('seekable', true),
        ),
      );
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      Map<String, Object?>? state;
      do {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        state = await snapshot();
      } while ((state?['position'] as int? ?? 0) < 150 &&
          DateTime.now().isBefore(deadline));
      expect(
        state?['position'],
        greaterThanOrEqualTo(150),
        reason: 'Advance the AAC audio clock',
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(await snapshot(), containsPair('paused', true));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(await snapshot(), containsPair('paused', false));
      expect(await pause(), containsPair('paused', true));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(await snapshot(), containsPair('paused', true));
      expect(await seek(5_000), containsPair('position', 5_000));
      expect(await snapshot(), containsPair('subtitleTrack', 1));
      await expectCaption('外置字幕');
      await chooseSubtitle('eng (embedded)');
      await expectCaption('Embedded English');
      await chooseSubtitle('Off');
      expect(await snapshot(), containsPair('subtitleTrack', 0));
      expect(find.text('Embedded English'), findsNothing);
      await closeVideo();

      await openVideo();
      final resumed = await pause();
      expect(resumed['position'], inInclusiveRange(5_000, 7_000));
      await seek(24_000);
      await closeVideo();

      await openVideo();
      expect((await pause())['position'], lessThan(2_000));
      await closeVideo();
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'iOS discovers and hides videos from Files without deleting them',
    (_) async {
      const channel = MethodChannel('aether/video_library');
      final clipFolder = await Directory.fromUri(
        Directory.systemTemp.uri.resolve('../Documents/Video/'),
      ).create(recursive: true);
      final album = await clipFolder.createTemp('Aether clips ');
      addTearDown(() => album.delete(recursive: true));
      final file = await File('${album.path}/番外篇.MP4').writeAsString('fixture');
      final relative =
          '${album.uri.pathSegments.reversed.skip(1).first}/番外篇.MP4';

      Future<List<Map<Object?, Object?>>> list(String query) async =>
          (await channel.invokeListMethod<Map<Object?, Object?>>('list', {
            'query': query,
          }))!;

      expect(
        await list(''),
        contains(
          allOf(
            containsPair('name', relative.split('/').first),
            containsPair('isDirectory', true),
          ),
        ),
      );
      final matches = await list('番外篇 mp4');
      expect(matches.single, containsPair('relative', relative));
      final location = {
        'source': matches.single['source'],
        'relative': relative,
      };
      await channel.invokeMethod<void>('remove', location);
      expect(await list('番外篇 mp4'), isEmpty);
      expect(await file.exists(), isTrue);
      await file.setLastModified(
        DateTime.now().subtract(const Duration(days: 1)),
      );
      expect(
        (await list('番外篇 mp4')).single,
        containsPair('relative', relative),
      );
    },
  );

  testWidgets(
    'iOS exports and restores game-scoped portable saves',
    (_) async {
      await exercisePortableSaves();
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );

  testWidgets('iOS discovers and edits a portable local cover', (_) async {
    await exerciseGameCover();
  });

  testWidgets('iOS reads and writes portable ONS text settings', (_) async {
    await exerciseGameText();
  });

  testWidgets('iOS uses shared validation for hand-picked launch files', (
    _,
  ) async {
    await exerciseLaunchFileSelection();
  });

  testWidgets('iOS imports a folder through the shared native detector', (
    tester,
  ) async {
    final scratch = await Directory.systemTemp.createTemp('aether-ios-import-');
    addTearDown(() => scratch.delete(recursive: true));
    final game = await Directory('${scratch.path}/ONS fixture').create();
    await File(
      '${game.path}/0.txt',
    ).writeAsString('*define\ngame\n*start\nend\n');

    final details = await runtimeChannel.invokeMapMethod<String, Object?>(
      'inspect',
      {'path': game.path},
    );
    expect(details, containsPair('title', 'ONS fixture'));
    expect(details, containsPair('runtime', 'onscripter'));
    expect(details, containsPair('metadataSignals', ['onscript-marker']));
    expect(details, containsPair('canPlay', true));
    expect(details, containsPair('routeReason', ''));
    await expectLater(
      runtimeChannel.invokeMethod<void>('inspect', {
        'path': '${scratch.path}/missing',
      }),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'game_import_failed',
        ),
      ),
    );
  });

  testWidgets('iOS extracts archives and retains access to the game', (
    tester,
  ) async {
    final scratch = await Directory.systemTemp.createTemp(
      'aether-ios-archive-',
    );
    addTearDown(() => scratch.delete(recursive: true));
    final archive = await writeOnsArchive(scratch);
    final input = {'path': archive.path};
    final catalog = await runtimeChannel.invokeMapMethod<String, Object?>(
      'inspectArchive',
      input,
    );
    expect(catalog, containsPair('status', 0));
    expect(catalog, containsPair('entries', 1));

    final extracted = (await runtimeChannel.invokeMapMethod<String, Object?>(
      'extractArchive',
      input,
    ))!;
    expect(extracted, containsPair('status', 0));
    final game = Directory(extracted['gamePath'] as String);
    expect(game.path, contains('/Documents/Games/'));
    addTearDown(() => game.delete(recursive: true));
    final bookmark = extracted['bookmark'] as String;
    expect(bookmark, isNotEmpty);
    final details = await runtimeChannel.invokeMapMethod<String, Object?>(
      'inspect',
      {'path': game.path, 'bookmark': bookmark},
    );
    expect(details, containsPair('runtime', 'onscripter'));
    expect(details, containsPair('canPlay', true));
    expect(details, containsPair('routeReason', ''));
  });

  testWidgets('iOS measures and clears the cache of one native session', (
    _,
  ) async {
    final scratch = await Directory.systemTemp.createTemp('aether-cache-game-');
    addTearDown(() => scratch.delete(recursive: true));
    final caches = Directory.fromUri(
      Directory.systemTemp.uri.resolve(
        '../Library/Application%20Support/Aether%20ONS%20Preview/cache/games/',
      ),
    );

    Future<Set<String>> paths() async => (await caches.exists())
        ? caches
              .list()
              .where((item) => item is Directory)
              .map((item) => item.path)
              .toSet()
        : {};

    Future<Map<String, String>> createGame(String name, int size) async {
      final game = await Directory('${scratch.path}/$name').create();
      await File(
        '${game.path}/0.txt',
      ).writeAsString('*define\ngame\n*start\nend\n');
      final previous = await paths();
      final arguments = {'path': game.path};
      final reply = await runtimeChannel.invokeMapMethod<String, Object?>(
        'open',
        {...arguments, 'runtime': 'onscripter'},
      );
      expect(reply?['textureId'], isA<int>());
      final created = (await paths()).difference(previous).single;
      await runtimeChannel.invokeMethod<void>('close');
      addTearDown(
        () => runtimeChannel.invokeMethod<void>('clearGameCache', arguments),
      );
      await File('$created/fixture.cache').writeAsBytes(List.filled(size, 0));
      return arguments;
    }

    addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
    final first = await createGame('First', 17);
    final second = await createGame('Second', 25);
    final save = await File(
      '${first['path']}/savedata/slot1',
    ).create(recursive: true);
    await save.writeAsString('save');
    expect(await runtimeChannel.invokeMethod<int>('gameCacheUsage', first), 17);
    expect(
      await runtimeChannel.invokeMethod<int>('gameCacheUsage', second),
      25,
    );
    expect(await runtimeChannel.invokeMethod<int>('clearGameCache', first), 0);
    expect(await runtimeChannel.invokeMethod<int>('gameCacheUsage', first), 0);
    expect(
      await runtimeChannel.invokeMethod<int>('gameCacheUsage', second),
      25,
    );
    expect(await save.readAsString(), 'save');
  });

  testWidgets('iOS backs up managed games after a sandbox move', (_) async {
    final library = await Directory.fromUri(
      Directory.systemTemp.uri.resolve('../Documents/Games/'),
    ).create(recursive: true);
    final game = await library.createTemp('存档测试 ');
    addTearDown(() async {
      if (await game.exists()) await game.delete(recursive: true);
    });
    final name = game.uri.pathSegments.where((part) => part.isNotEmpty).last;
    final arguments = {
      'path':
          '/private/var/mobile/Containers/Data/Application/'
          '10000000-0000-0000-0000-000000000000/Documents/Games/$name',
      'bookmark': 'expired-bookmark',
      'title': name,
      'runtime': 'onscripter',
    };
    final saves = await Directory('${game.path}/savedata').create();
    await File('${saves.path}/save1.dat').writeAsString('test checkpoint');
    final result = (await runtimeChannel.invokeMapMethod<String, Object?>(
      'createSaveArchive',
      arguments,
    ))!;
    addTearDown(
      () => runtimeChannel.invokeMethod<void>(
        'discardSaveExport',
        result['archiveId'],
      ),
    );
    expect(result, containsPair('count', 1));
    expect(
      await File(result['archivePath'] as String).length(),
      greaterThan(0),
    );

    await game.delete(recursive: true);
    final missingGame = isA<PlatformException>().having(
      (error) => error.code,
      'code',
      'game_directory_missing',
    );
    await expectLater(
      runtimeChannel.invokeMethod<void>('createSaveArchive', arguments),
      throwsA(missingGame),
    );
    await expectLater(
      saveSyncChannel.invokeMethod<bool>('enabled', arguments),
      throwsA(missingGame),
    );
  });

  testWidgets(
    'iOS ONS launches, responds to input and reads its existing save',
    (tester) async {
      const script = String.fromEnvironment('AETHER_ONS_INTERACTIVE_SCRIPT');
      expect(script, isNotEmpty);
      final root = await Directory.systemTemp.createTemp('aether-ios-ons-');
      addTearDown(() => root.delete(recursive: true));
      final game = await Directory('${root.path}/ONS Swift fixture').create();
      await File('${game.path}/0.txt').writeAsBytes(base64Decode(script));
      final save = File('${game.path}/savedata/save1.dat');
      final previousShell = await ShellData.load();
      addTearDown(previousShell.save);
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();

      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers, contains('onscripter'));
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-game')));
      await tester.pumpAndSettle();
      final play = find.byKey(ValueKey('play-${game.path}'));
      final texture = find.byType(Texture);

      await _openRuntimeGame(tester, play, 640 / 480);
      await _expectRuntimeFrameColor(binding, tester, 'ons-initial', (
        255,
        255,
        255,
      ));
      await expectLater(
        runtimeChannel.invokeMethod<void>('createSaveArchive', {
          'path': game.path,
          'title': 'ONS Swift fixture',
          'runtime': 'onscripter',
        }),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'save_busy',
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Resume'), findsOneWidget);
      await tester.tapAt(tester.getCenter(texture));
      expect(await save.exists(), isFalse);
      await tester.tap(find.byKey(const Key('pause-game')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Enter'));
      await _expectRuntimeFrameColor(binding, tester, 'ons-after-input', (
        255,
        0,
        0,
      ));
      expect(await save.length(), greaterThan(0));
      await _exitRuntimeGame(tester, play);

      await _openRuntimeGame(tester, play, 640 / 480);
      await _expectRuntimeFrameColor(binding, tester, 'ons-after-reopen', (
        255,
        0,
        0,
      ));
      expect(await save.length(), greaterThan(0));
      await _exitRuntimeGame(tester, play);
    },
    timeout: const Timeout(Duration(seconds: 65)),
  );

  testWidgets(
    'iOS System 3 renders UTF-8 dialogue, accepts touch and loads its local save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('System 3 - 中文 - ');
      addTearDown(() => game.delete(recursive: true));
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await writeSystem3Fixture(game);
      final previousShell = await ShellData.load();
      addTearDown(previousShell.save);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers, containsAll(['onscripter', 'system3']));
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(details, containsPair('runtime', 'system3'));
      expect(details, containsPair('metadataSignals', ['system3-dat']));
      expect(details, containsPair('canPlay', true));

      final play = find.byKey(ValueKey('play-${game.path}'));
      final texture = find.byType(Texture);
      final saves = Directory('${game.path}/savedata/system3');
      Future<List<File>> savedSlots() async => (await saves.exists())
          ? (await saves.list(recursive: true).toList())
                .whereType<File>()
                .where((file) => file.uri.pathSegments.last == 'ASLEEP_A.DAT')
                .toList()
          : [];

      Future<void> verifyDialogue(String name, {required bool green}) async {
        final stage = tester.getRect(texture);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        do {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          final sample = await _sampleScreen(binding, tester, name);
          var ink = 0;
          for (var y = 25; y < 400; y += 2) {
            for (var x = 0; x < 640; x += 2) {
              final rgb = sample(
                stage.topLeft +
                    Offset(x * stage.width / 640, y * stage.height / 400),
              );
              if (green
                  ? rgb.$1 < 60 && rgb.$2 > 160 && rgb.$3 < 60
                  : rgb.$1 > 160 && rgb.$2 < 60 && rgb.$3 < 60) {
                ink++;
              }
            }
          }
          if (ink > 15) return;
        } while (DateTime.now().isBefore(deadline));
        fail(
          'The System 3 texture did not display ${green ? 'green' : 'red'} dialogue.',
        );
      }

      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-game')));
      await tester.pumpAndSettle();
      await _openRuntimeGame(tester, play, 640 / 400);
      await verifyDialogue('system3-initial', green: true);

      final pause = find.byKey(const Key('pause-game'));
      await tester.tap(pause);
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(texture));
      expect(await savedSlots(), isEmpty);
      await tester.tap(pause);
      await tester.pumpAndSettle();
      final touch = await tester.startGesture(tester.getCenter(texture));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await touch.up();
      await verifyDialogue('system3-after-touch', green: false);
      final slot = (await savedSlots()).single;
      expect(await slot.length(), 9510);
      expect(await File('${game.path}/ASLEEP_A.DAT').exists(), isFalse);
      await _exitRuntimeGame(tester, play);

      await _openRuntimeGame(tester, play, 640 / 400);
      await verifyDialogue('system3-loaded', green: false);
      expect((await savedSlots()).single.path, slot.path);
      await _exitRuntimeGame(tester, play);
    },
    timeout: const Timeout(Duration(seconds: 65)),
  );

  testWidgets(
    'iOS System 3.5 accepts the on-screen key and restores its native save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('System 3.5 - ');
      addTearDown(() => game.delete(recursive: true));
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await writeSystem35Fixture(game);
      final previousShell = await ShellData.load();
      addTearDown(previousShell.save);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers, containsAll(['onscripter', 'system3', 'xsystem35']));
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(details, containsPair('runtime', 'xsystem35'));
      expect(
        details,
        containsPair('metadataSignals', ['system35-scenario-ald']),
      );
      expect(details, containsPair('canPlay', true));

      final play = find.byKey(ValueKey('play-${game.path}'));
      final saves = Directory('${game.path}/savedata/xsystem35');
      Future<List<File>> savedSlots() async => (await saves.exists())
          ? (await saves.list(recursive: true).toList())
                .whereType<File>()
                .where((file) => file.path.toLowerCase().endsWith('.asd'))
                .toList()
          : [];

      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-game')));
      await tester.pumpAndSettle();
      await _openRuntimeGame(tester, play, 640 / 480);
      await _expectRuntimeFrameColor(binding, tester, 'system35-initial', (
        0,
        255,
        0,
      ));
      expect(await savedSlots(), isEmpty);
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      final key = await tester.startGesture(
        tester.getCenter(find.byTooltip('Enter')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await key.up();
      await _expectRuntimeFrameColor(binding, tester, 'system35-after-input', (
        255,
        0,
        0,
      ));
      final slot = (await savedSlots()).single;
      final initialSave = await slot.readAsBytes();
      expect(initialSave, isNotEmpty);
      await _exitRuntimeGame(tester, play);

      await _openRuntimeGame(tester, play, 640 / 480);
      await _expectRuntimeFrameColor(binding, tester, 'system35-loaded', (
        255,
        0,
        0,
      ));
      expect(await slot.readAsBytes(), initialSave);
      await _exitRuntimeGame(tester, play);
    },
    timeout: const Timeout(Duration(seconds: 65)),
  );

  const n2Profile = String.fromEnvironment('AETHER_N2SYSTEM_SMOKE_PROFILE');
  const n2Script = String.fromEnvironment('AETHER_N2SYSTEM_SMOKE_SCRIPT');
  testWidgets(
    'iOS N2System accepts input and returns to the library on script exit',
    (tester) async {
      expect(n2Profile, isNotEmpty);
      expect(n2Script, isNotEmpty);
      final game = await Directory.systemTemp.createTemp('N2System - ');
      addTearDown(() => game.delete(recursive: true));
      addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
      await File(
        '${game.path}/aether-n2system.json',
      ).writeAsBytes(base64Decode(n2Profile));
      await Directory('${game.path}/nss').create();
      await File(
        '${game.path}/nss/boot.nss',
      ).writeAsBytes(base64Decode(n2Script));
      final previousShell = await ShellData.load();
      addTearDown(previousShell.save);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers, contains('n2system'));
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(details, containsPair('runtime', 'n2system'));
      expect(details, containsPair('canPlay', true));

      final play = find.byKey(ValueKey('play-${game.path}'));
      final texture = find.byType(Texture);
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-game')));
      await tester.pumpAndSettle();
      await _openRuntimeGame(tester, play, 320 / 180);
      await _expectRuntimeFrameColor(binding, tester, 'n2system-initial', (
        0,
        0,
        255,
      ));
      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();

      Future<void> pressEnter() async {
        final key = await tester.startGesture(
          tester.getCenter(find.byTooltip('Enter')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await key.up();
      }

      await pressEnter();
      await _expectRuntimeFrameColor(binding, tester, 'n2system-after-input', (
        255,
        0,
        0,
      ));
      await pressEnter();
      await _expectRuntimeFrameColor(binding, tester, 'n2system-before-exit', (
        0,
        128,
        0,
      ));
      await pressEnter();
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (play.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(play, findsOneWidget);
      expect(texture, findsNothing);
      expect(
        find.textContaining('runtime requested termination'),
        findsNothing,
      );
      expect(
        await Directory('${game.path}/savedata/AetherN2System').exists(),
        isTrue,
      );

      await _openRuntimeGame(tester, play, 320 / 180);
      await _expectRuntimeFrameColor(binding, tester, 'n2system-reopened', (
        0,
        0,
        255,
      ));
      await _exitRuntimeGame(tester, play);
    },
    skip: n2Profile.isEmpty && n2Script.isEmpty,
    timeout: const Timeout(Duration(seconds: 80)),
  );
}
