import 'dart:convert';
import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> exerciseGameText() async {
  final root = await Directory.systemTemp.createTemp('aether-game-text-');
  addTearDown(() => root.delete(recursive: true));
  final game = await Directory('${root.path}/Game').create();
  final config = File('${game.path}/aether_config.json');
  final args = {'path': game.path};
  Future<Map<String, Object?>?> settings(
    String method, [
    Map<String, String> fields = const {},
  ]) => runtimeChannel.invokeMapMethod<String, Object?>(method, {
    ...args,
    ...fields,
  });

  expect(await settings('gameTextSettings'), {
    'encoding': '',
    'fontName': '',
    'fontAvailable': true,
    'encodings': ['', 'CP932', 'GBK', 'BIG5', 'CP949', 'UTF-8'],
  });
  await config.writeAsString(
    '{"rendering":{"output_resolution":"2k"},"text":{"encoding":"GBK","font_file":"lost.otf","other":42}}',
  );
  expect(
    await settings('gameTextSettings'),
    containsPair('fontAvailable', false),
  );
  expect(await settings('resetGameFont'), containsPair('fontName', ''));
  expect(
    await settings('setGameEncoding', {'encoding': 'UTF-8'}),
    containsPair('encoding', 'UTF-8'),
  );

  final inputFont = await rootBundle.load(
    '../godot_app/assets/fonts/Figtree-Regular.ttf',
  );
  final source = await File('${root.path}/Game font.ttf').writeAsBytes(
    inputFont.buffer.asUint8List(
      inputFont.offsetInBytes,
      inputFont.lengthInBytes,
    ),
  );
  final imported = await settings('importGameFont', {
    'sourcePath': source.path,
  });
  expect(imported, containsPair('fontName', 'Game font.ttf'));
  final document = jsonDecode(await config.readAsString()) as Map;
  final relative = document['text']['font_file'] as String;
  expect(
    relative,
    matches(RegExp(r'^aether_fonts/[0-9a-f]{64}/Game font[.]ttf$')),
  );
  expect(document['rendering'], {'output_resolution': '2k'});
  expect(document['text']['other'], 42);
  await source.delete();
  expect(
    await runtimeChannel.invokeMethod<Uint8List>('gameFontPreview', args),
    inputFont.buffer.asUint8List(
      inputFont.offsetInBytes,
      inputFont.lengthInBytes,
    ),
  );
  final invalid = await File(
    '${root.path}/invalid.ttf',
  ).writeAsString('Not a font');
  await expectLater(
    settings('importGameFont', {'sourcePath': invalid.path}),
    throwsA(
      isA<PlatformException>().having(
        (error) => error.code,
        'code',
        'text_font_invalid',
      ),
    ),
  );
  expect(jsonDecode(await config.readAsString()), document);
  await config.writeAsString('{"text":false}');
  await expectLater(
    settings('resetGameFont'),
    throwsA(
      isA<PlatformException>().having(
        (error) => error.code,
        'code',
        'text_config_invalid',
      ),
    ),
  );
  expect(await config.readAsString(), '{"text":false}');
}
