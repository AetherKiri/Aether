import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'desktop_playback_test_support.dart' show waitFor;

Future<void> exerciseSystemNnnPlayback(
  WidgetTester tester, {
  Future<void> Function()? verifyPausedMovie,
}) async {
  final root = await Directory.systemTemp.createTemp('aether-systemnnn-');
  addTearDown(() async {
    try {
      await runtimeChannel.invokeMethod<void>('close');
    } finally {
      await root.delete(recursive: true);
    }
  });
  await writeSystemNnnFixture(root);

  final savedShell = await ShellData.load();
  addTearDown(savedShell.save);
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => root.path));

  final providers = await runtimeChannel.invokeListMethod<String>(
    'nativeSessions',
  );
  expect(providers, contains('systemnnn'));
  final details = await runtimeChannel.invokeMapMethod<String, Object?>(
    'inspect',
    {'path': root.path},
  );
  expect(details, containsPair('runtime', 'systemnnn'));
  expect(details, containsPair('canPlay', true));

  final import = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  final play = find.byKey(ValueKey('play-${root.path}'));
  final texture = find.byType(Texture);
  Future<void> tapGame(double x, double y) async {
    final stage = tester.getRect(texture);
    await tester.tapAt(
      Offset(stage.left + stage.width * x, stage.top + stage.height * y),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }

  Future<bool> frameRatio(double ratio) async =>
      texture.evaluate().isNotEmpty &&
      (tester.getSize(texture).aspectRatio - ratio).abs() < 0.001;

  Future<void> open() async {
    await _waitFor(
      tester,
      'Play button',
      () async => play.hitTestable().evaluate().isNotEmpty,
    );
    await tester.tap(play);
    // The synthetic 2:1 movie must pass through the provider's host media
    // callbacks before the 4:3 SDL title can render.
    await _waitFor(tester, 'SystemNNN startup movie', () => frameRatio(2));
  }

  Future<void> close() async {
    await tester.tap(find.byKey(const Key('exit-game')));
    final confirm = find.byKey(const Key('confirm-exit'));
    await _waitFor(
      tester,
      'Exit confirmation',
      () async => confirm.hitTestable().evaluate().isNotEmpty,
    );
    await tester.tap(confirm);
    await _waitFor(
      tester,
      'Game library',
      () async => texture.evaluate().isEmpty && play.evaluate().isNotEmpty,
    );
  }

  if (Platform.isLinux) {
    await waitFor(tester, import.hitTestable());
  } else {
    await _waitFor(
      tester,
      'Import button',
      () async => import.hitTestable().evaluate().isNotEmpty,
    );
  }
  await tester.tap(import);
  await open();

  final pause = find.byKey(const Key('pause-game'));
  final paused = find.descendant(
    of: pause,
    matching: find.byIcon(Icons.play_arrow),
  );
  await tester.tap(pause);
  await _waitFor(
    tester,
    'Paused SystemNNN player',
    () async => paused.evaluate().isNotEmpty,
  );
  await verifyPausedMovie?.call();
  await Future<void>.delayed(const Duration(seconds: 2));
  expect(
    await frameRatio(2),
    isTrue,
    reason: 'Paused startup movie stays visible',
  );
  await tester.tap(pause);
  await _waitFor(
    tester,
    'SystemNNN title after movie',
    () => frameRatio(4 / 3),
  );

  // Open the engine's settings and let it request desktop window modes.
  await tapGame(0.5, 0.5);
  await tapGame(0.45, 0.25);
  expect(texture, findsOneWidget);
  await tapGame(0.25, 0.25);
  expect(texture, findsOneWidget);
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pump(const Duration(milliseconds: 120));
  await Future<void>.delayed(const Duration(milliseconds: 120));

  // The fallback New game row sits just below the upper third of the stage.
  await tapGame(0.5, 0.33);
  final slot = File('${root.path}/SaV/data0.sav');
  await _waitFor(tester, 'PC quicksave in the existing SaV bank', () async {
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    return slot.exists();
  });
  final savedBytes = await slot.readAsBytes();
  expect(savedBytes, isNotEmpty);
  // Finish revealing the first line and advance it so read history changes.
  for (var press = 0; press < 2; press++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  await close();
  final progress = File('${root.path}/SaV/emberfall-sdl.progress');
  final progressBytes = await progress.readAsBytes();
  expect(progressBytes.take(4), ascii.encode('EGP2'));

  final lastSlot = File('${root.path}/SaV/.last-slot');
  final lastLoad = await lastSlot.lastModified();
  await open();
  await _waitFor(tester, 'Reopened SystemNNN title', () => frameRatio(4 / 3));
  await _waitFor(tester, 'PC quickload after restarting', () async {
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    return (await lastSlot.lastModified()).isAfter(lastLoad);
  });
  expect(await slot.readAsBytes(), savedBytes);
  expect(await progress.readAsBytes(), progressBytes);
  await close();

  await open();
  await _waitFor(
    tester,
    'SystemNNN title before exit',
    () => frameRatio(4 / 3),
  );
  await tapGame(0.5, 2 / 3);
  await _waitFor(
    tester,
    'Game library after the engine exits',
    () async => texture.evaluate().isEmpty && play.evaluate().isNotEmpty,
  );
  expect(find.textContaining('unavailable Android service'), findsNothing);
}

Future<void> _waitFor(
  WidgetTester tester,
  String description,
  Future<bool> Function() condition,
) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 12)) {
    await tester.pump(const Duration(milliseconds: 40));
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 35));
  }
  final visibleText = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .join(' / ');
  fail('Timed out waiting for $description. Visible text $visibleText');
}

Future<void> writeSystemNnnFixture(Directory root) async {
  final scripts = await Directory('${root.path}/spt').create();
  final init = await Directory('${root.path}/init').create();
  final movies = await Directory('${root.path}/movie').create();
  await Directory('${root.path}/SaV').create();
  await File('${scripts.path}/var.fxf').writeAsBytes(
    ascii.encode('fixture,').map((value) => value ^ 0xff).toList(),
  );
  await File('${init.path}/nothing.xtx').writeAsString('nextMode printMovie\n');
  await File('${init.path}/config.xtx').writeAsString('''
expRadioNumber 1
skipModeButtonExistFlag 0
autoModeButtonExistFlag 0
screen1Button1PrintX 140
screen1Button1PrintY 120
screen1Button1SizeX 120
screen1Button1SizeY 60
screen2Button1PrintX 300
screen2Button1PrintY 120
screen2Button1SizeX 120
screen2Button1SizeY 60
''');
  await File(
    '${init.path}/printMovie.xtx',
  ).writeAsString('movieFileName startup.y4m\nnextMode title\n');
  final clip = BytesBuilder()
    ..add(ascii.encode('YUV4MPEG2 W64 H32 F25:1 Ip A1:1 C420\n'));
  for (var i = 0; i < 40; i++) {
    clip.add(ascii.encode('FRAME\n'));
    clip.add(List.filled(64 * 32, 48 + i));
    clip.add(List.filled(64 * 32 ~/ 2, 128));
  }
  await File('${movies.path}/startup.y4m').writeAsBytes(clip.takeBytes());

  final words = List<int>.filled(32, 0, growable: true);
  words.setAll(0, [32, 0x66660001, 0x55550001]);
  words.setAll(12, [0x48545053, 0x45444145, 0x20203052, 0x00202020]);
  words.addAll([
    // Two dialogue instructions with distinct message IDs, followed by END.
    6, 0x66660006, 0x22220001, 0, 1, 0,
    6, 0x66660006, 0x22220001, 0, 2, 1,
    3, 0x66660002, 0x55560005,
  ]);
  void table(
    int field,
    int kind, {
    List<int> payload = const [],
    bool record = false,
  }) {
    words[field] = words.length + (record ? 0 : 4);
    words.addAll([
      4 + payload.length,
      0x66660001,
      0x55550002,
      kind,
      ...payload,
    ]);
  }

  table(9, 0x44440003);
  table(16, 0x44440003, record: true);
  table(17, 0x44440003, record: true);
  const lines = ['Aether first line', 'Aether second line'];
  final messages = List<int>.filled(lines.length, 0, growable: true);
  for (var i = 0; i < lines.length; i++) {
    messages[i] = words.length + 4 + messages.length;
    final text = ascii.encode(lines[i]);
    final packed = ByteData((text.length + 4) ~/ 4 * 4);
    packed.buffer.asUint8List().setAll(0, text);
    for (var offset = 0; offset < packed.lengthInBytes; offset += 4) {
      messages.add(packed.getUint32(offset, Endian.little));
    }
  }
  words[4] = lines.length;
  table(5, 0x44440002, payload: messages);
  table(7, 0x44440001);
  for (final (index, field) in [18, 20, 21, 22, 23].indexed) {
    table(field, 0x44440004 + index);
  }
  final script = ByteData(words.length * 4);
  for (var i = 0; i < words.length; i++) {
    script.setUint32(i * 4, words[i] ^ 0xffffffff, Endian.little);
  }
  await File(
    '${scripts.path}/sys.spt',
  ).writeAsBytes(script.buffer.asUint8List());
}
