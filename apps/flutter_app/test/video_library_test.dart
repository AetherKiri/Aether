import 'dart:async';

import 'package:aether_player/media_library_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('aether/video_library');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  tearDown(() => messenger.setMockMethodCallHandler(flashChannel, null));

  testWidgets('uses the Flash catalog and import picker for SWF files', (
    tester,
  ) async {
    var imported = false;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(flashChannel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'playbackAvailable':
          return false;
        case 'importFile':
          imported = true;
          return true;
        case 'list':
          return imported
              ? [
                  {
                    'source': 'swf-id',
                    'relative': '',
                    'name': 'Flash demo',
                    'fileName': 'Flash demo.SwF',
                    'isDirectory': false,
                    'removable': true,
                  },
                ]
              : [];
        default:
          fail('Unexpected call ${call.method}');
      }
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MediaLibraryPage(bottomInset: 0, kind: MediaLibraryKind.flash),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No Flash games yet.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('import-flash')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, 'Flash SWF'));
    await tester.pumpAndSettle();
    expect(calls, contains('importFile'));
    final tile = find.widgetWithText(ListTile, 'Flash demo');
    expect(tester.widget<ListTile>(tile).onTap, isNull);
    expect(find.byKey(const Key('search-flash')), findsOneWidget);
  });

  testWidgets(
    'launches Flash, sends stage coordinates and releases the session',
    (tester) async {
      final inputs = <Map<Object?, Object?>>[];
      final closed = <int>[];
      var opens = 0;
      Map<String, Object> snapshot({bool paused = false}) => {
        'textureId': 30 + opens,
        'width': 320,
        'height': 240,
        'paused': paused,
      };
      messenger.setMockMethodCallHandler(flashChannel, (call) async {
        switch (call.method) {
          case 'playbackAvailable':
            return true;
          case 'list':
            return [
              {
                'source': 'flash-catalog',
                'relative': 'demo.swf',
                'name': 'Demo SWF',
                'fileName': 'demo.swf',
                'isDirectory': false,
                'removable': true,
              },
            ];
          case 'openFlash':
            expect(call.arguments, {
              'source': 'flash-catalog',
              'relative': 'demo.swf',
            });
            opens++;
            return snapshot();
          case 'flashState':
            return snapshot();
          case 'flashInput':
            inputs.add(call.arguments as Map<Object?, Object?>);
            return null;
          case 'flashForeground':
            return null;
          case 'pauseFlash':
            return snapshot(paused: (call.arguments as Map)['paused'] == true);
          case 'closeFlash':
            closed.add(call.arguments as int);
            return null;
          default:
            fail('Unexpected call ${call.method}');
        }
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: const Scaffold(
            body: MediaLibraryPage(
              bottomInset: 0,
              kind: MediaLibraryKind.flash,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Demo SWF'));
      await tester.pumpAndSettle();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 31);
      await tester.tapAt(tester.getCenter(find.byType(Texture)));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(
        inputs,
        contains(
          allOf(
            containsPair('textureId', 31),
            containsPair('kind', 4),
            containsPair('x', closeTo(160, 1)),
            containsPair('y', closeTo(120, 1)),
          ),
        ),
      );
      expect(
        inputs.map((input) => (input['kind'], input['code'])),
        containsAllInOrder([(1, 32), (2, 32)]),
      );
      inputs.clear();
      final center = tester.getCenter(find.byType(Texture));
      final primary = await tester.startGesture(center, pointer: 10);
      final secondary = await tester.startGesture(center, pointer: 11);
      await secondary.moveBy(const Offset(20, 0));
      await secondary.up();
      await primary.moveBy(const Offset(5, 0));
      await primary.up();
      await tester.pump();
      expect(inputs.map((event) => event['kind']), [3, 4, 3, 5]);

      await tester.tap(find.byTooltip('Show game controls'));
      await tester.pumpAndSettle();
      inputs.clear();
      final left = await tester.startGesture(
        tester.getCenter(find.byTooltip('Left')),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await left.up();
      await tester.pump();
      expect(inputs.map((input) => (input['kind'], input['code'])), [(1, 37)]);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(inputs.map((input) => (input['kind'], input['code'])), [
        (1, 37),
        (2, 37),
      ]);

      await tester.tap(find.byTooltip('Type text'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '中😀');
      expect(inputs.where((event) => event['kind'] == 7), isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pumpAndSettle();
      expect(
        inputs.where((event) => event['kind'] == 7).map((e) => e['unicode']),
        [0x4e2d, 0x1f600],
      );

      inputs.clear();
      final up = await tester.startGesture(
        tester.getCenter(find.byTooltip('Up')),
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      await up.up();
      expect(inputs.map((input) => (input['kind'], input['code'])), [
        (1, 38),
        (2, 38),
      ]);
      expect(find.byTooltip('Play'), findsOneWidget);
      await tester.tap(find.byTooltip('Restart'));
      await tester.pumpAndSettle();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 32);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(closed, [32]);
      expect(find.text('Demo SWF'), findsOneWidget);
    },
  );

  testWidgets('imports folders and delegates browsing, search and removal', (
    tester,
  ) async {
    const folder = {
      'source': 'folder-id',
      'relative': '',
      'name': 'Clips',
      'fileName': 'Clips',
      'isDirectory': true,
      'removable': true,
    };
    const video = {
      'source': 'folder-id',
      'relative': 'Episode 10.MP4',
      'name': 'Episode 10',
      'fileName': 'Episode 10.MP4',
      'isDirectory': false,
      'removable': true,
    };
    var imported = false;
    var removed = false;
    final queries = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'playbackAvailable':
          return false;
        case 'importFolder':
          imported = true;
          return true;
        case 'remove':
          expect(call.arguments, {
            'source': 'folder-id',
            'relative': 'Episode 10.MP4',
          });
          removed = true;
          return null;
        case 'list':
          final arguments = call.arguments as Map<Object?, Object?>;
          queries.add(arguments);
          if (arguments['source'] == 'folder-id') {
            return removed ? [] : [video];
          }
          return imported ? [folder] : [];
        default:
          fail('Unexpected call ${call.method}');
      }
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MediaLibraryPage(bottomInset: 0))),
    );
    await tester.pumpAndSettle();
    expect(find.text('No videos yet.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('import-video')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Folder'));
    await tester.pumpAndSettle();
    expect(find.text('Clips'), findsOneWidget);
    await tester.tap(find.text('Clips'));
    await tester.pumpAndSettle();
    expect(find.text('Episode 10'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('search-videos')),
      'Episode 10',
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(queries.last, {
      'query': 'Episode 10',
      'source': 'folder-id',
      'relative': '',
    });
    await tester.tap(find.byTooltip('Manage video'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from library'));
    await tester.pumpAndSettle();
    expect(find.text('No matching videos.'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(queries.last, {'query': ''});
    expect(find.text('Clips'), findsOneWidget);
  });

  testWidgets('imports legacy records and refreshes the media catalog', (
    tester,
  ) async {
    var restored = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'playbackAvailable':
          return true;
        case 'importLegacyMedia':
          expect(call.arguments, isNull);
          restored = true;
          return true;
        case 'list':
          return [
            if (restored)
              {
                'source': 'legacy',
                'relative': 'Episode.mp4',
                'name': 'Episode',
                'fileName': 'Episode.mp4',
                'isDirectory': false,
                'removable': true,
              },
          ];
        default:
          fail('Unexpected call ${call.method}');
      }
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MediaLibraryPage(bottomInset: 0))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-video')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import legacy records'));
    await tester.pumpAndSettle();
    expect(find.text('Episode'), findsOneWidget);
    expect(find.textContaining('Legacy records loaded'), findsOneWidget);
  });

  testWidgets('one media backup refreshes both libraries when opened', (
    tester,
  ) async {
    var imported = false;
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    for (final (library, title) in [
      (channel, 'Saved video'),
      (flashChannel, 'Saved Flash'),
    ]) {
      messenger.setMockMethodCallHandler(library, (call) async {
        switch (call.method) {
          case 'importLegacyMediaBackup':
            expect(library, channel);
            imported = true;
            return true;
          case 'playbackAvailable':
            return true;
          case 'list':
            return [
              if (imported)
                {
                  'source': title,
                  'relative': '',
                  'name': title,
                  'fileName': title,
                  'isDirectory': false,
                },
            ];
          default:
            fail('Unexpected call ${call.method}');
        }
      });
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: selected,
            builder: (context, tab, _) => IndexedStack(
              index: tab,
              children: [
                MediaLibraryPage(bottomInset: 0, active: tab == 0),
                MediaLibraryPage(
                  bottomInset: 0,
                  kind: MediaLibraryKind.flash,
                  active: tab == 1,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-video')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import media backup'));
    await tester.pumpAndSettle();
    expect(find.text('Saved video'), findsWidgets);
    selected.value = 1;
    await tester.pumpAndSettle();
    expect(find.text('Saved Flash'), findsWidgets);
  });

  testWidgets('ignores a stale media result during the search debounce', (
    tester,
  ) async {
    Map<String, Object> entry(String name) => {
      'source': 'videos',
      'relative': '$name.mp4',
      'name': name,
      'fileName': '$name.mp4',
      'isDirectory': false,
      'removable': false,
    };
    final stale = Completer<List<Map<String, Object>>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'playbackAvailable') return true;
      final query = (call.arguments as Map)['query'];
      return switch (query) {
        'old' => stale.future,
        'new' => [entry('Latest result')],
        _ => [entry('Existing video')],
      };
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MediaLibraryPage(bottomInset: 0))),
    );
    await tester.pumpAndSettle();
    final search = find.byKey(const Key('search-videos'));
    await tester.enterText(search, 'old');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(search, 'new');
    stale.complete([entry('Stale result')]);
    await tester.pump();
    expect(find.text('Stale result'), findsNothing);
    expect(find.text('Existing video'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('Latest result'), findsOneWidget);
    expect(find.text('Existing video'), findsNothing);
  });

  testWidgets('keeps video management available without playback', (
    tester,
  ) async {
    var imports = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'playbackAvailable':
          return false;
        case 'list':
          return [
            {
              'source': 'videos',
              'relative': 'Scene.mkv',
              'name': 'Scene',
              'fileName': 'Scene.mkv',
              'isDirectory': false,
              'removable': true,
            },
          ];
        case 'importFile':
          imports++;
          return null;
        default:
          fail('Unexpected video call ${call.method}');
      }
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MediaLibraryPage(bottomInset: 0))),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Video playback is unavailable in this build.'),
      findsOneWidget,
    );
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'Scene')).onTap,
      isNull,
    );
    await tester.tap(find.byKey(const Key('import-video')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Video file'));
    await tester.pumpAndSettle();
    expect(imports, 1);
  });

  testWidgets('opens a video by its catalog location and closes the texture', (
    tester,
  ) async {
    const entry = {
      'source': 'video-source',
      'relative': 'Demo.avi',
      'name': 'Demo',
      'fileName': 'Demo.avi',
      'isDirectory': false,
      'removable': true,
    };
    var paused = false;
    var foreground = true;
    var closed = false;
    final snapshot = {
      'textureId': 22,
      'width': 64,
      'height': 48,
      'position': 4000,
      'duration': 30_000,
      'seekable': true,
      'ended': false,
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'playbackAvailable':
          return true;
        case 'list':
          return [entry];
        case 'openVideo':
          expect(call.arguments, {
            'source': 'video-source',
            'relative': 'Demo.avi',
          });
          return {...snapshot, 'paused': paused};
        case 'pauseVideo':
          expect(call.arguments, {'textureId': 22, 'paused': true});
          paused = true;
          return {...snapshot, 'paused': paused};
        case 'videoForeground':
          final arguments = call.arguments as Map<Object?, Object?>;
          expect(arguments['textureId'], 22);
          foreground = arguments['active'] == true;
          return {...snapshot, 'paused': paused || !foreground};
        case 'videoState':
          expect(call.arguments, 22);
          return {...snapshot, 'paused': paused};
        case 'closeVideo':
          expect(call.arguments, 22);
          closed = true;
          return null;
        default:
          fail('Unexpected call ${call.method}');
      }
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MediaLibraryPage(bottomInset: 0))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Demo'));
    await tester.pumpAndSettle();
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 22);
    expect(find.text('00:04'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(foreground, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(foreground, isTrue);
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(paused, isTrue);
    expect(find.byTooltip('Play'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(find.text('Demo'), findsOneWidget);
  });
}
