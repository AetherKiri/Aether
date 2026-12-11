import 'dart:convert';
import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart';
import 'runtime_frame_fixture.dart';

Future<Directory> writeGame({bool managed = false}) async {
  const fixture = String.fromEnvironment('AETHER_KAGUYA_FIXTURE');
  expect(fixture, isNotEmpty);
  final library = managed
      ? Directory('${Directory.systemTemp.parent.path}/Documents/Games')
      : Directory.systemTemp;
  await library.create(recursive: true);
  final game = await library.createTemp('aether-kaguya-');
  addTearDown(() => game.delete(recursive: true));
  final files =
      jsonDecode(utf8.decode(zlib.decode(base64Decode(fixture))))
          as Map<String, Object?>;
  for (final entry in files.entries) {
    await File(
      '${game.path}/${entry.key}',
    ).writeAsBytes(base64Decode(entry.value as String));
  }
  return game;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  const expected = String.fromEnvironment('AETHER_EXPECT_KAGUYA');

  testWidgets(
    'KaGuYa is optional and leaves existing saves in place',
    (tester) async {
      final game = await writeGame();
      final saves = await Directory('${game.path}/Save').create();
      final save = await File(
        '${saves.path}/qsave01.dat',
      ).writeAsString('legacy');
      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers, isNot(contains('kaguya')));
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(details, containsPair('runtime', 'kirikiri'));
      expect(details, containsPair('canPlay', false));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', {'path': game.path}),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'native_session_unavailable'),
          ),
        ),
      );
      expect(await save.readAsString(), 'legacy');
    },
    skip: !Platform.isIOS || expected != 'false',
  );

  testWidgets(
    'KaGuYa cancels and reopens its command menu, then saves',
    (tester) async {
      final game = await writeGame(managed: true);
      final originalLibrary = await ShellData.load();
      addTearDown(() async {
        await runtimeChannel.invokeMethod<void>('close');
        await originalLibrary.save();
      });
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('kaguya'),
      );
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final import = find
          .byWidgetPredicate(
            (widget) =>
                widget is AstryxButton &&
                widget.key == const Key('import-game') &&
                widget.onPressed != null,
          )
          .hitTestable();
      await waitFor(tester, import);
      await tester.tap(import);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await waitFor(tester, play);
      final entry = (await ShellData.load()).games.single;
      expect(entry.runtime, 'kaguya');

      final texture = find.byType(Texture);
      Offset point(double x, double y) {
        final bounds = tester.getRect(texture);
        return bounds.topLeft +
            Offset(bounds.width * x / 800, bounds.height * y / 600);
      }

      Future<void> start() async {
        await tester.tap(play);
        await waitFor(tester, texture);
        await expectRuntimeFrameColor(binding, tester, 'kaguya-title', (
          18,
          31,
          56,
        ));
        await tester.tapAt(point(230, 186));
        await tester.pump(const Duration(milliseconds: 300));
      }

      final menu = find.byType(SimpleDialog);
      Future<void> openMenu() async {
        await tester.tapAt(point(712, 496));
        await waitFor(tester, menu);
      }

      Future<void> command(String label) async {
        final file = find.descendant(
          of: menu,
          matching: find.textContaining('File'),
        );
        await tester.tap(file.hitTestable());
        final item = find.text(label).hitTestable();
        await waitFor(tester, item);
        await tester.tap(item);
        await tester.pumpAndSettle();
        expect(menu, findsNothing);
      }

      await start();
      await openMenu();
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
      await openMenu();
      await command('Quick save');
      await exitGame(tester);

      final backup = await runtimeChannel.invokeMapMethod<String, Object?>(
        'createSaveArchive',
        {...entry.folder, 'runtime': entry.runtime, 'title': entry.title},
      );
      expect(backup?['count'], greaterThan(0));
      addTearDown(
        () => runtimeChannel.invokeMethod<void>(
          'discardSaveExport',
          backup!['archiveId'],
        ),
      );
      final archive = File(backup!['archivePath'] as String);
      expect(
        latin1.decode(await archive.readAsBytes()),
        contains('qsave01.dat'),
      );

      await start();
      await openMenu();
      await command('Quick load');
      await exitGame(tester);
    },
    skip: !Platform.isIOS || expected != 'true',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
