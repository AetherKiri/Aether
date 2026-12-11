import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:aether_player/shell_model.dart';
import 'package:aether_player/media_library_page.dart';
import 'package:aether_player/video_player_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'archive_fixture.dart';
import 'cover_fixture.dart';
import 'launch_file_fixture.dart';
import 'save_transfer_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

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
    'iOS Flash plays in Flutter, maps touch and writes saves',
    (tester) async {
      const interactive = String.fromEnvironment('AETHER_FLASH_SMOKE_TOUCH');
      const storage = String.fromEnvironment('AETHER_FLASH_SMOKE_SAVE');
      expect(interactive, isNotEmpty);
      expect(storage, isNotEmpty);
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
          await tester.pump();
          final screenshot = await binding.takeScreenshot(
            green ? 'flash-button-pressed' : 'flash-button-ready',
          );
          final codec = await ui.instantiateImageCodec(
            Uint8List.fromList(screenshot),
          );
          final image = (await codec.getNextFrame()).image;
          final bytes = (await image.toByteData())!;
          final dpr = tester.view.devicePixelRatio;
          final x =
              (point.dx * dpr * image.width / tester.view.physicalSize.width)
                  .round();
          final y =
              (point.dy * dpr * image.height / tester.view.physicalSize.height)
                  .round();
          final index = (y * image.width + x) * 4;
          rgb = (
            bytes.getUint8(index),
            bytes.getUint8(index + 1),
            bytes.getUint8(index + 2),
          );
          image.dispose();
          codec.dispose();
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
    expect(details, containsPair('canPlay', false));
    expect(details, containsPair('routeReason', 'player_unavailable'));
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
    expect(details, containsPair('routeReason', 'player_unavailable'));
  });
}
