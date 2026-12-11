import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart' show waitFor;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'WA2 plays a movie and updates the existing game-local flags',
    (tester) async {
      const encodedMovie = String.fromEnvironment('AETHER_WA2_MOVIE');
      final game = await Directory.systemTemp.createTemp('aether-wa2-');
      final originalLibrary = await ShellData.load();
      addTearDown(() async {
        await runtimeChannel.invokeMethod<void>('close');
        await originalLibrary.save();
        await game.delete(recursive: true);
      });
      await _writeGame(game, base64Decode(encodedMovie));
      final flags = await _writeExistingFlags(game);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();

      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
      final importGame = find
          .byWidgetPredicate(
            (widget) =>
                widget is AstryxButton &&
                widget.key == const Key('import-game') &&
                widget.onPressed != null,
          )
          .hitTestable();
      if (Platform.isLinux) {
        await waitFor(tester, importGame);
      } else {
        await _waitFor(
          tester,
          () => importGame.evaluate().isNotEmpty,
          'Import',
        );
      }
      await tester.tap(importGame);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(
        tester,
        () => play.evaluate().isNotEmpty,
        'WA2 play button',
      );
      expect((await ShellData.load()).games.single.runtime, 'wa2');
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('wa2'),
      );

      await tester.tap(play);
      final texture = find.byType(Texture);
      bool hasAspect(double value) =>
          texture.evaluate().isNotEmpty &&
          (tester.getSize(texture).aspectRatio - value).abs() < 0.01;
      await _waitFor(tester, () => hasAspect(1280 / 720), 'WA2 title');
      final title = tester.getRect(texture);
      await tester.tapAt(
        Offset(
          title.left + title.width * 600 / 1280,
          title.top + title.height * 380 / 720,
        ),
      );
      await _waitFor(tester, () => hasAspect(160 / 120), 'movie frame');
      await _waitFor(tester, () => hasAspect(1280 / 720), 'story after movie');
      await _waitFor(tester, () async {
        final values = ByteData.sublistView(await flags.readAsBytes(), 16);
        return values.getUint32(11 * 4, Endian.little) == 42;
      }, 'the script to update the existing flags');
      final saved = await flags.readAsBytes();
      expect(saved.take(8), orderedEquals(ascii.encode('LTTTSYS1')));
      final values = ByteData.sublistView(saved, 16);
      expect(values.getUint32(11 * 4, Endian.little), 42);
      expect(values.getUint32(18 * 4, Endian.little), 7);
    },
    skip: const String.fromEnvironment('AETHER_WA2_MOVIE').isEmpty,
  );
}

Future<void> _writeGame(Directory game, Uint8List movie) async {
  await File('${game.path}/WA2.exe').create();
  await File('${game.path}/BGM.PAK').writeAsBytes([0x4c, 0x41, 0x43, 0]);
  await File('${game.path}/script.pak').writeAsBytes([
    ...ascii.encode('KCAP'),
    ..._words([0, 0, 0]),
  ]);
  final script = await Directory('${game.path}/script').create();
  await File('${script.path}/LFScriptFuncEx.fnc').writeAsBytes([
    ..._words([193]),
    ..._command('SetMovie', [5, 3]),
    ..._command('SetGameFlag', [3, 3]),
  ]);
  await File('${script.path}/Global.vrb').writeAsString('3,Flag,0\n');
  await File('${script.path}/1001.txt').writeAsString('teaser,');
  await File('${script.path}/1001.bnr').writeAsBytes([
    ...ascii.encode('LSCR'),
    ..._words([20, 1, 0, 28, 0, 0]),
    ..._words([
      3, 0, 5, 3, 201, 4, 193, 6, 30, // SetMovie("teaser", 201)
      5, 3, 11, 5, 3, 42, 4, 194, 6, 30, // SetGameFlag(11, 42)
      0, 1, 0, 0,
    ]),
  ]);
  await File('${game.path}/teaser0.pak').writeAsBytes(movie);
}

List<int> _command(String name, List<int> argumentTypes) {
  final record = Uint8List(120);
  record.setAll(0, ascii.encode(name));
  record[32] = argumentTypes.length;
  record[36] = 3;
  record.setAll(40, argumentTypes);
  return [...record, ...List.filled(argumentTypes.length, 0x2c)];
}

Future<File> _writeExistingFlags(Directory game) async {
  final flags = File('${game.path}/savedata/wa2/sysflags.bin');
  await flags.parent.create(recursive: true);
  final initial = [
    ...ascii.encode('LTTTSYS1'),
    ..._words([
      1,
      1024,
      ...List.generate(1024, (index) => index == 18 ? 7 : 0),
    ]),
  ];
  var checksum = 2166136261;
  for (final byte in initial) {
    checksum = ((checksum ^ byte) * 16777619) & 0xffffffff;
  }
  return flags.writeAsBytes([
    ...initial,
    ..._words([checksum]),
  ]);
}

Uint8List _words(List<int> words) {
  final bytes = ByteData(words.length * 4);
  for (var index = 0; index < words.length; index++) {
    bytes.setUint32(index * 4, words[index], Endian.little);
  }
  return bytes.buffer.asUint8List();
}

Future<void> _waitFor(
  WidgetTester tester,
  FutureOr<bool> Function() ready,
  String description,
) async {
  final watch = Stopwatch()..start();
  while (!await ready() && watch.elapsed < const Duration(seconds: 20)) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(await ready(), isTrue, reason: 'Timed out waiting for $description');
}
