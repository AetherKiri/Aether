import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'archive_fixture.dart';
import 'cover_fixture.dart';
import 'launch_file_fixture.dart';
import 'save_transfer_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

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
