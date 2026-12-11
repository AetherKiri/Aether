import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> exercisePortableSaves() async {
  final scratch = await Directory.systemTemp.createTemp(
    'aether-save-transfer-',
  );
  addTearDown(() => scratch.delete(recursive: true));
  final game = await Directory('${scratch.path}/Game').create();
  final saves = await Directory('${game.path}/savedata').create();
  final sibling = await Directory('${scratch.path}/Another Game').create();
  final otherSave = await File(
    '${sibling.path}/slot.dat',
  ).writeAsString('other game');
  final config = {'path': game.path, 'title': '试玩档案', 'runtime': 'onscripter'};
  Matcher saveError(String code) => isA<PlatformException>().having(
    (exception) => exception.code,
    'code',
    code,
  );
  await expectLater(
    runtimeChannel.invokeMethod<bool>('uploadSaveArchiveToICloud', {
      'title': '试玩档案',
      'archiveId': 'invalid-local-id',
    }),
    throwsA(saveError('save_file_access')),
  );
  Future<Map<String, Object?>> create() async {
    return (await runtimeChannel.invokeMapMethod<String, Object?>(
      'createSaveArchive',
      config,
    ))!;
  }

  await expectLater(create(), throwsA(saveError('no_saves')));
  final first = await File(
    '${saves.path}/save1.dat',
  ).writeAsString('first checkpoint');
  final thumbnail = await File(
    '${saves.path}/中文.bin',
  ).writeAsBytes([0, 1, 128, 255]);
  final exported = await create();
  expect(exported, containsPair('count', 2));
  final archiveId = exported['archiveId'] as String;
  final archive = File(exported['archivePath'] as String);
  addTearDown(
    () => runtimeChannel.invokeMethod<void>('discardSaveExport', archiveId),
  );
  expect(await archive.length(), greaterThan(0));
  final chosenArchive = await archive.copy('${game.path}/Selected backup.zip');

  await first.writeAsString('more recent checkpoint');
  await thumbnail.delete();
  final separate = await File(
    '${saves.path}/save2.dat',
  ).writeAsString('keep this slot');
  Future<Map<String, Object?>> restore(String source, {String? title}) async {
    return (await runtimeChannel.invokeMapMethod<String, Object?>(
      'restoreSaveArchive',
      {...config, 'title': ?title, 'archivePath': source},
    ))!;
  }

  await expectLater(
    restore(chosenArchive.path, title: '另一个游戏'),
    throwsA(saveError('different_game')),
  );
  expect(await first.readAsString(), 'more recent checkpoint');
  expect(await thumbnail.exists(), isFalse);
  final restored = await restore(chosenArchive.path);
  expect(restored, containsPair('count', 2));
  expect(restored, containsPair('backedUp', true));
  final previous = File(restored['archivePath'] as String);
  addTearDown(() => previous.parent.delete(recursive: true));
  expect(await previous.length(), greaterThan(0));
  expect(await first.readAsString(), 'first checkpoint');
  expect(await thumbnail.readAsBytes(), [0, 1, 128, 255]);
  expect(await separate.readAsString(), 'keep this slot');
  expect(await otherSave.readAsString(), 'other game');

  final undone = await restore(previous.path);
  final secondBackup = File(undone['archivePath'] as String);
  addTearDown(() => secondBackup.parent.delete(recursive: true));
  expect(await first.readAsString(), 'more recent checkpoint');
  expect(await separate.readAsString(), 'keep this slot');
  expect(await otherSave.readAsString(), 'other game');
}
