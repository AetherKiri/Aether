import 'dart:async';
import 'dart:convert';

import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _ios = TargetPlatformVariant({TargetPlatform.iOS});
const _import = Key('import-game');
const _folder = '/private/Containers/Documents/Games/The Garden.XP3';
const _xp3 = '/private/Containers/Documents/Games/Stories/春 Story.XP3';
const _hcb = '/private/Containers/Documents/Games/Imported/Script.HCB';
const _ain = '/private/Containers/Documents/Games/Imported/Start.AIN';
const _zip = '/private/Containers/Documents/Games/incoming/Sample.zip';
const _unpacked = '/private/Containers/Documents/Games/Sample';
const _playing = '/private/Containers/Documents/Games/Playing';

Map<String, String> _copied(String path, {String? directFile}) => {
  'status': 'complete',
  'path': path,
  'directFile': ?directFile,
};

void main() {
  final launches = <MethodCall>[];
  final onInspect = <Map<String, String>>[];
  final events = <Map<String, String>>[];
  final acknowledgements = <String>[];
  final savedAtAcknowledgement = <String, String?>{};
  final archiveCalls = <MethodCall>[];
  late TestDefaultBinaryMessenger messenger;
  String? stored;
  bool failSave = false;
  bool failInspect = false;
  bool failAck = false;
  int takes = 0;
  Completer<String?>? initialLoad;
  Completer<List<Map<String, String>>>? takeReply;
  Completer<String?>? choosingFolder;

  Future<void> signal(MethodChannel channel, MethodCall call) =>
      messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(call),
        (_) {},
      );

  Future<void> notifyFiles() =>
      signal(gameImportChannel, const MethodCall('gameImportAvailable'));

  void resume(WidgetTester tester) =>
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    binding.platformDispatcher.localeTestValue = const Locale('en');
    stored = null;
    failSave = false;
    failInspect = false;
    failAck = false;
    takes = 0;
    initialLoad = null;
    takeReply = null;
    choosingFolder = null;
    for (final items in [
      launches,
      onInspect,
      events,
      acknowledgements,
      archiveCalls,
    ]) {
      items.clear();
    }
    savedAtAcknowledgement.clear();
    messenger.setMockMethodCallHandler(gameImportChannel, (call) async {
      switch (call.method) {
        case 'takeGameImportEvents':
          takes++;
          if (takeReply case final reply?) {
            takeReply = null;
            return reply.future;
          }
          return List.of(events);
        case 'ackGameImportEvent':
          if (failAck) throw PlatformException(code: 'game_import_ack');
          final path = call.arguments as String;
          acknowledgements.add(path);
          savedAtAcknowledgement[path] = stored;
          events.removeWhere((event) => event['path'] == path);
          return null;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
      switch (call.method) {
        case 'loadShell':
          if (initialLoad case final loading?) return loading.future;
          return stored;
        case 'saveShell':
          if (failSave) throw PlatformException(code: 'shell_storage');
          stored = call.arguments as String;
          return null;
        case 'nativeSessions':
          return ['onscripter', 'kirikiri', 'rfvp', 'xsystem4'];
        case 'inspect':
          final fields = (call.arguments as Map).cast<String, String>();
          onInspect.add(fields);
          if (failInspect) throw PlatformException(code: 'game_import_failed');
          final runtime = switch (fields['directFile']) {
            '春 Story.XP3' => 'kirikiri',
            'Script.HCB' => 'rfvp',
            'Start.AIN' => 'xsystem4',
            _ => 'onscripter',
          };
          return {'title': fields['path']!.split('/').last, 'runtime': runtime};
        case 'inspectArchive':
          archiveCalls.add(call);
          return {'status': 0, 'format': 'zip', 'entries': 2};
        case 'extractArchive':
          archiveCalls.add(call);
          return {'status': 0, 'gamePath': _unpacked};
        case 'open':
          launches.add(call);
          return {
            'textureId': 7,
            'session': 1,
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
      messenger.setMockMethodCallHandler(gameImportChannel, null);
      messenger.setMockMethodCallHandler(runtimeChannel, null);
      binding.platformDispatcher.clearAccessibilityFeaturesTestValue();
      binding.platformDispatcher.clearLocaleTestValue();
    });
  });

  testWidgets('Files copy status leaves the library actions available', (
    tester,
  ) async {
    events.add({'status': 'progress', 'active': 'true'});
    await tester.pumpWidget(const AetherPlayerApp());
    for (var step = 0; step < 4; step++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Copying from Files…'), findsOneWidget);
    expect(find.byKey(_import).hitTestable(), findsOneWidget);
    events.single['active'] = 'false';
    await notifyFiles();
    await tester.pumpAndSettle();
    expect(find.text('Copying from Files…'), findsNothing);
  }, variant: _ios);

  testWidgets(
    'drains cold Files copies after library load and saves before ack',
    (tester) async {
      resume(tester);
      const original = GameEntry(
        path: _playing,
        title: 'Renamed',
        runtime: 'onscripter',
        bookmark: 'stored-grant',
        launchFile: 'chosen.txt',
        lastSaveBackup: 'my-backup',
        lastPlayed: 22,
        playDurationSeconds: 67,
        playback: (
          scaling: GameScaling.nearest,
          outputResolution: null,
          frameEnhancement: null,
          touchControls: false,
          keyboardOpacity: null,
          controlLayout: null,
        ),
      );
      await const ShellData(games: [original]).save();
      initialLoad = Completer<String?>();
      events.addAll([
        {'status': 'progress', 'name': 'Spring stories'},
        _copied(_playing),
        _copied(_folder),
        _copied(_xp3, directFile: '春 Story.XP3'),
        _copied(_hcb, directFile: 'Script.HCB'),
        _copied(_ain, directFile: 'Start.AIN'),
      ]);
      await tester.pumpWidget(const AetherPlayerApp());
      await notifyFiles();
      await tester.pump();
      expect(takes, 0);
      expect(onInspect, isEmpty);

      initialLoad!.complete(stored);
      initialLoad = null;
      await tester.pumpAndSettle();

      expect(acknowledgements, [_playing, _folder, _xp3, _hcb, _ain]);
      expect(onInspect, [
        {'path': _folder},
        {'path': _xp3, 'directFile': '春 Story.XP3'},
        {'path': _hcb, 'directFile': 'Script.HCB'},
        {'path': _ain, 'directFile': 'Start.AIN'},
      ]);
      for (final path in acknowledgements) {
        final snapshot = jsonDecode(savedAtAcknowledgement[path]!) as Map;
        expect(
          (snapshot['games'] as List).any((game) => game['path'] == path),
          isTrue,
        );
      }
      final games = (await ShellData.load()).games;
      expect(
        games.singleWhere((game) => game.path == _playing).toJson(),
        original.toJson(),
      );
      expect(
        games.singleWhere((game) => game.path == _folder).directFile,
        isNull,
      );
      expect(
        games.singleWhere((game) => game.path == _xp3).directFile,
        '春 Story.XP3',
      );
      expect(launches, isEmpty);
    },
    variant: _ios,
  );

  testWidgets(
    'a Files signal during playback waits until the native game closes',
    (tester) async {
      resume(tester);
      await const ShellData(
        games: [
          GameEntry(
            path: _playing,
            title: 'Active game',
            runtime: 'onscripter',
          ),
        ],
      ).save();
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('play-$_playing')));
      await tester.pump();
      await signal(
        runtimeChannel,
        const MethodCall('frameSize', {'width': 640, 'height': 480}),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);
      final previousTakes = takes;

      events.add(_copied(_folder));
      await notifyFiles();
      await notifyFiles();
      await tester.pumpAndSettle();
      expect(takes, previousTakes);
      expect(acknowledgements, isEmpty);
      expect(onInspect, isEmpty);
      expect(find.byType(Texture), findsOneWidget);

      await tester.tap(find.byKey(const Key('exit-game')));
      await tester.pumpAndSettle();
      expect(takes, previousTakes);
      await tester.tap(find.widgetWithText(FilledButton, 'Exit Game'));
      await tester.pumpAndSettle();
      expect(acknowledgements, [_folder]);
      expect(launches, hasLength(1));
      expect(find.byType(Texture), findsNothing);
    },
    variant: _ios,
  );

  testWidgets('holds an in-flight Files reply until the user import finishes', (
    tester,
  ) async {
    resume(tester);
    await tester.pumpWidget(
      AetherPlayerApp(chooseFolder: () => choosingFolder!.future),
    );
    await tester.pumpAndSettle();
    final reply = takeReply = Completer<List<Map<String, String>>>();
    final previousTakes = takes;
    await notifyFiles();
    await tester.pumpAndSettle();
    expect(takes, greaterThan(previousTakes));

    choosingFolder = Completer<String?>();
    await tester.tap(find.byKey(_import));
    final copied = _copied(_folder);
    events.add(copied);
    reply.complete([copied]);
    await tester.pumpAndSettle();
    expect(onInspect, isEmpty);
    expect(acknowledgements, isEmpty);
    choosingFolder!.complete(null);
    await tester.pumpAndSettle();
    expect(onInspect, [
      {'path': _folder},
    ]);
    expect(acknowledgements, [_folder]);
  }, variant: _ios);

  testWidgets(
    'a failed archive card save stays unacked and retries without re-extracting',
    (tester) async {
      resume(tester);
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      events.add({..._copied(_zip), 'archive': 'true'});
      await notifyFiles();
      await tester.pumpAndSettle();
      expect(find.text('Import archive'), findsOneWidget);
      expect(archiveCalls.single.arguments, {'path': _zip});

      failSave = true;
      await tester.tap(find.text('Extract and import'));
      await tester.pumpAndSettle();
      expect(acknowledgements, isEmpty);
      expect(archiveCalls.map((call) => call.method), [
        'inspectArchive',
        'extractArchive',
      ]);
      expect((await ShellData.load()).games, isEmpty);

      failSave = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(archiveCalls, hasLength(2));
      expect(acknowledgements, [_zip]);
      expect((await ShellData.load()).games.single.path, _unpacked);
    },
    variant: _ios,
  );

  testWidgets(
    'retries a failed acknowledgement without inspecting or saving twice',
    (tester) async {
      resume(tester);
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();

      failAck = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      final previousTakes = takes;
      events.add(_copied(_folder));
      await notifyFiles();
      await tester.pumpAndSettle();
      expect(takes, previousTakes);
      resume(tester);
      await tester.pumpAndSettle();
      expect(acknowledgements, isEmpty);
      expect((await ShellData.load()).games.single.path, _folder);
      expect(onInspect, hasLength(1));

      failAck = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(acknowledgements, [_folder]);
      expect(onInspect, hasLength(1));
      expect((await ShellData.load()).games.single.path, _folder);
    },
    variant: _ios,
  );

  testWidgets(
    'reports an unreadable copy, then handles and acknowledges a cancelled archive',
    (tester) async {
      resume(tester);
      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      failInspect = true;
      events.addAll([
        _copied(_folder),
        {..._copied(_zip), 'archive': 'true'},
      ]);
      await notifyFiles();
      await tester.pumpAndSettle();
      expect(acknowledgements, [_folder]);
      expect(find.text('Import archive'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(acknowledgements, [_folder, _zip]);
      expect(archiveCalls.map((call) => call.method), ['inspectArchive']);
      expect((await ShellData.load()).games, isEmpty);
    },
    variant: _ios,
  );
}
