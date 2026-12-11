import 'dart:convert';
import 'dart:io';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Two solid, original PNGs with different sizes.
const redCover =
    'iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAEElEQVR4nGP4ICICQQxwFgBG3AaR114hvAAAAABJRU5ErkJggg==';
const blueCover =
    'iVBORw0KGgoAAAANSUhEUgAAAAUAAAAECAIAAADJUWIXAAAAEUlEQVR4nGMQEfmAjBhI5AMAqy4V4TRuMy8AAAAASUVORK5CYII=';

const _redWebp = 'UklGRh4AAABXRUJQVlA4TBEAAAAvAkAAAAdQisKXov+BiOh/AAA=';
const _blueJpeg =
    '/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKAC'
    'AAQAAAABAAAABaADAAQAAAABAAAABAAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZ'
    'jwCyBOmACZjs+EJ+/8AAEQgABAAFAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIB'
    'AwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNE'
    'RUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfI'
    'ycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIB'
    'AgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpD'
    'REVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXG'
    'x8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMFBgUFBQUGCAYGBgYGCAoICAgICAgK'
    'CgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8PD//bAEMBAgICBAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ'
    'EBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEP/dAAQAAf/aAAwDAQACEQMRAD8A/LOiiiv9uD83P//Z';

Future<void> exerciseGameCover() async {
  final scratch = await Directory.systemTemp.createTemp('aether-cover-');
  addTearDown(() => scratch.delete(recursive: true));
  final game = await Directory('${scratch.path}/Game').create();
  final discovered = File('${game.path}/封面.WEBP');
  await discovered.writeAsBytes(base64Decode(_redWebp));
  final image = File('${scratch.path}/picked.jpeg');
  await image.writeAsBytes(base64Decode(_blueJpeg));
  final badImage = File('${scratch.path}/unreadable.png');
  await badImage.writeAsString('This file does not contain an image.');
  final config = File('${game.path}/aether_config.json');
  await config.writeAsString(
    '{"rendering":{"output_resolution":"2k"},"text":{"encoding":"CP932"}}',
  );

  final arguments = {'path': game.path};
  Future<Uint8List?> preview() =>
      runtimeChannel.invokeMethod<Uint8List>('coverPreview', arguments);
  Future<void> apply(File file) => runtimeChannel.invokeMethod<void>(
    'saveCover',
    {...arguments, 'sourcePath': file.path},
  );
  Future<({int width, int height})?> dimensions() async {
    final png = await preview();
    if (png == null) return null;
    final header = ByteData.sublistView(png);
    return (width: header.getUint32(16), height: header.getUint32(20));
  }

  expect(await dimensions(), (width: 3, height: 2));

  await expectLater(
    apply(badImage),
    throwsA(
      isA<PlatformException>().having(
        (error) => error.code,
        'code',
        'invalid_cover_image',
      ),
    ),
  );
  expect(await dimensions(), (width: 3, height: 2));

  // An existing explicit Godot cover takes precedence over discovered names.
  final authoredCover = File('${game.path}/Authored.png');
  await authoredCover.writeAsBytes(base64Decode(blueCover));
  await config.writeAsString(
    '{"cover":{"path":"Authored.png","source":"vndb","vndb_id":"v1"},"rendering":{"output_resolution":"2k"},"text":{"encoding":"CP932"}}',
  );
  expect(await dimensions(), (width: 5, height: 4));
  await authoredCover.delete();

  await apply(image);
  final document = jsonDecode(await config.readAsString()) as Map;
  final portable = document['cover']['path'] as String;
  expect(portable, matches(RegExp(r'^aether-cover-[0-9a-f]{16}\.png$')));
  expect(await File('${game.path}/$portable').exists(), isTrue);
  expect(document['cover']['source'], 'local');
  expect(document['rendering'], {'output_resolution': '2k'});
  expect(document['text'], {'encoding': 'CP932'});
  await image.delete();
  expect(await dimensions(), (width: 5, height: 4));

  Future<void> online(String id, Uint8List bytes) =>
      runtimeChannel.invokeMethod<void>('saveCoverImage', {
        ...arguments,
        'vndbId': id,
        'imageData': bytes,
      });
  await online('v33', base64Decode(redCover));
  final onlineDocument = jsonDecode(await config.readAsString()) as Map;
  expect(onlineDocument['cover']['source'], 'vndb');
  expect(onlineDocument['cover']['vndb_id'], 'v33');
  expect(onlineDocument['rendering'], document['rendering']);
  expect(await dimensions(), (width: 3, height: 2));
  for (final (id, bytes) in [
    ('invalid-id', base64Decode(blueCover)),
    ('v33', Uint8List.fromList([1, 2, 3])),
  ]) {
    await expectLater(
      online(id, bytes),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'invalid_cover_image',
        ),
      ),
    );
    expect(jsonDecode(await config.readAsString()), onlineDocument);
  }

  await runtimeChannel.invokeMethod<void>('clearCover', arguments);
  final cleared = jsonDecode(await config.readAsString()) as Map;
  expect(cleared['cover']['path'], '');
  expect(await preview(), isNull);
  expect(await discovered.exists(), isTrue);
}
