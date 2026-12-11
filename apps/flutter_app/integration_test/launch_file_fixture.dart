import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/shell_model.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> exerciseLaunchFileSelection() async {
  final scratch = await Directory.systemTemp.createTemp('aether-entry-');
  addTearDown(() => scratch.delete(recursive: true));
  final game = await Directory('${scratch.path}/Game with spaces ').create();
  final subdirectory = await Directory('${game.path}/nested').create();
  final disc = await File('${subdirectory.path}/Trial.XP3').create();
  const outsideName = 'Outside.EXE';
  await File('${scratch.path}/$outsideName').create();
  final hcb = ByteData(24)
    ..setUint32(0, 8, Endian.little)
    ..setUint32(8, 4, Endian.little)
    ..setUint8(18, 1);
  for (final name in ['Script.HCB', 'Alternate.hcb', 'Invalid.hcb']) {
    await File(
      '${game.path}/$name',
    ).writeAsBytes(name == 'Invalid.hcb' ? const [] : hcb.buffer.asUint8List());
  }
  final options = await runtimeChannel.invokeMapMethod<String, Object?>(
    'launchFileOptions',
    {'path': game.path},
  );
  expect(options, {
    'canSelect': true,
    'suggestions': ['Alternate.hcb', 'Script.HCB'],
  });
  Future<Map<String, Object?>?> validate(Map<String, String> selected) =>
      runtimeChannel.invokeMapMethod('validateLaunchFile', {
        'path': game.path,
        ...selected,
      });
  expect(await validate({'suggestion': 'Script.HCB'}), {
    'reason': '',
    'launchFile': 'Script.HCB',
  });
  expect(await validate({'selectedPath': disc.path}), {
    'reason': '',
    'launchFile': 'nested/Trial.XP3',
  });
  expect(await validate({'selectedPath': '${scratch.path}/$outsideName'}), {
    'reason': 'entry_outside_game',
    'launchFile': '',
  });
}
