import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 40));
  }
  expect(condition(), isTrue);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  for (final packed in [false, true]) {
    final format = packed ? 'packed ASAR' : 'unpacked HTML';
    testWidgets(
      'TyranoScript $format imports, pauses, saves and reopens',
      (tester) => _exercisePlayback(tester, packed: packed),
    );
  }
}

Future<void> _exercisePlayback(
  WidgetTester tester, {
  required bool packed,
}) async {
  final root = await Directory.systemTemp.createTemp('aether-tyrano-');
  addTearDown(() => root.delete(recursive: true));
  final game = await Directory('${root.path}/Tyrano fixture').create();
  final project = '${game.path}/resources/app';
  final archive = File('${game.path}/resources/app.asar');
  const configPath = 'data/system/Config.tjs';
  final external = File('${archive.path}.unpacked/$configPath');

  Future<void> put(String relative, String contents) async {
    final file = File('$project/$relative');
    await file.parent.create(recursive: true);
    await file.writeAsString(contents);
  }

  final before = await ShellData.load();
  addTearDown(before.save);
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();

  const html = '''
<!DOCTYPE html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<body style="background:#203a52;color:white">
<p>中文存档</p><script src="tyrano/tyrano.js"></script>
''';
  if (packed) {
    await _writeAsar(archive, {'index.html': html});
  } else {
    await put('index.html', html);
  }
  final ordinary = await runtimeChannel.invokeMapMethod<String, Object?>(
    'inspect',
    {'path': game.path},
  );
  expect(ordinary?['runtime'], isNot('tyranoscript'));
  const script = '''
(async () => {
  const config = await (await fetch('data/system/Config.tjs')).text();
  if (!config.startsWith('fixture ')) throw new Error('resource read failed');
  window.TYRANO = {kag: {config: {projectID: 'aether-fixture'}, ftag: {array_tag: [{}]}}};
  localStorage.setItem('config', config);
  const launches = Number(localStorage.getItem('launches') || '0') + 1;
  localStorage.setItem('launches', String(launches));
  if (launches === 1) {
    localStorage.setItem('slot', '中文存档');
    let tick = 0;
    setInterval(() => localStorage.setItem('tick', String(++tick)), 100);
  } else {
    localStorage.setItem('restored', localStorage.getItem('slot'));
    setTimeout(() => window.close(), 900);
  }
})();
''';
  final files = {
    'index.html': html,
    configPath: 'fixture resource',
    'tyrano/plugins/kag/kag.js': '',
    'tyrano/tyrano.js': script,
  };
  if (packed) {
    await _writeAsar(archive, files, unpacked: {configPath});
    addTearDown(
      () => runtimeChannel.invokeMethod<void>('clearGameCache', {
        'path': game.path,
      }),
    );
  } else {
    for (final file in files.entries) {
      await put(file.key, file.value);
    }
  }

  final save = File('${game.path}/savedata/tyranoscript/local_storage.json');
  Map<String, dynamic> readSave() => save.existsSync()
      ? jsonDecode(save.readAsStringSync()) as Map<String, dynamic>
      : {};
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));
  final import = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  await _waitFor(tester, () => import.hitTestable().evaluate().isNotEmpty);
  await tester.tap(import);

  final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
  await _waitFor(tester, () => play.evaluate().isNotEmpty);
  final savedGame = (await ShellData.load()).games.single;
  expect(savedGame.runtime, 'tyranoscript');
  expect(
    savedGame.metadataSignals,
    contains(packed ? 'tyranoscript-asar-project' : 'tyranoscript-web-project'),
  );
  expect(
    await runtimeChannel.invokeMapMethod<String, Object?>('inspect', {
      'path': game.path,
    }),
    containsPair('canPlay', true),
  );
  await tester.tap(play);
  final pause = find.byTooltip('Pause').hitTestable();
  await _waitFor(tester, () {
    return pause.evaluate().isNotEmpty &&
        find.byKey(const Key('tyrano-loading')).evaluate().isEmpty &&
        readSave()['tick'] != null;
  });
  expect(readSave(), containsPair('slot', '中文存档'));
  expect(readSave(), containsPair('config', 'fixture resource'));
  if (packed) expect(File('$project/index.html').existsSync(), isFalse);
  expect(
    File('$project/savedata/tyranoscript/local_storage.json').existsSync(),
    isFalse,
  );
  await tester.tap(pause);
  final resume = find.byTooltip('Resume').hitTestable();
  await _waitFor(tester, () => resume.evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 250));
  final frozen = readSave()['tick'];
  await tester.pump(const Duration(milliseconds: 400));
  expect(readSave()['tick'], frozen);
  await tester.tap(resume);
  await _waitFor(tester, () => readSave()['tick'] != frozen);

  final exit = find.byKey(const Key('exit-tyrano-game'));
  await tester.tap(exit);
  final confirm = find.byKey(const Key('confirm-tyrano-exit')).hitTestable();
  await _waitFor(tester, () => confirm.evaluate().isNotEmpty);
  await tester.tap(confirm);
  await _waitFor(tester, () => play.evaluate().isNotEmpty);
  if (packed) await external.writeAsString('fixture updated!');
  await tester.tap(play);
  await _waitFor(tester, () => readSave()['restored'] == '中文存档');
  await _waitFor(tester, () => play.evaluate().isNotEmpty);
  expect(exit, findsNothing);
  expect(readSave()['launches'], '2');
  if (packed) {
    expect(readSave(), containsPair('config', 'fixture updated!'));
    if (Platform.isAndroid) {
      expect(
        await runtimeChannel.invokeMethod<int>('gameCacheUsage', game.path),
        greaterThan(0),
      );
      expect(
        await runtimeChannel.invokeMethod<int>('clearGameCache', game.path),
        0,
      );
      expect(readSave(), containsPair('restored', '中文存档'));
    }
  }
}

Future<void> _writeAsar(
  File archive,
  Map<String, String> files, {
  Set<String> unpacked = const {},
}) async {
  final index = <String, Object>{};
  final payload = BytesBuilder(copy: false);
  for (final file in files.entries) {
    var folder = index;
    final parts = file.key.split('/');
    for (final part in parts.take(parts.length - 1)) {
      final node =
          folder.putIfAbsent(part, () => {'files': <String, Object>{}})
              as Map<String, Object>;
      folder = node['files'] as Map<String, Object>;
    }
    final contents = utf8.encode(file.value);
    final member = <String, Object>{'size': contents.length};
    if (unpacked.contains(file.key)) {
      member['unpacked'] = true;
      final external = File('${archive.path}.unpacked/${file.key}');
      await external.parent.create(recursive: true);
      await external.writeAsBytes(contents);
    } else {
      member['offset'] = '${payload.length}';
      payload.add(contents);
    }
    folder[parts.last] = member;
  }
  final header = utf8.encode(jsonEncode({'files': index}));
  final padding = (4 - header.length % 4) % 4;
  final pickle = ByteData(16)
    ..setUint32(0, 4, Endian.little)
    ..setUint32(4, 8 + header.length + padding, Endian.little)
    ..setUint32(8, 4 + header.length + padding, Endian.little)
    ..setUint32(12, header.length, Endian.little);
  await archive.parent.create(recursive: true);
  await archive.writeAsBytes([
    ...pickle.buffer.asUint8List(),
    ...header,
    ...List.filled(padding, 0),
    ...payload.takeBytes(),
  ]);
}
