import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  const enabled = bool.fromEnvironment('AETHER_EXPECT_CATSYSTEM2');
  const fallback = bool.fromEnvironment('AETHER_EXPECT_CATSYSTEM2_FALLBACK');
  final canPlay = (Platform.isMacOS || Platform.isIOS) && enabled && !fallback;

  testWidgets(
    'Unavailable iOS CatSystem2 leaves its detected game and saves intact',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('aether-catsystem2-');
      addTearDown(() => root.delete(recursive: true));
      await _writeFixture(root, story: true);
      final savedata = await Directory('${root.path}/savedata').create();
      final slot = await File(
        '${savedata.path}/slot0.aecs2',
      ).writeAsString('previous save');
      final sessions = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(sessions, isNot(contains('catsystem2')));
      if (fallback) expect(sessions, contains('kirikiri'));
      final location = {'path': root.path};
      final inspected = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        location,
      );
      expect(inspected, containsPair('runtime', 'catsystem2'));
      expect(inspected, containsPair('canPlay', false));
      await expectLater(
        runtimeChannel.invokeMethod<void>('open', location),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'provider_missing'),
          ),
        ),
      );
      expect(await slot.readAsString(), 'previous save');
    },
    skip: !Platform.isIOS || canPlay,
  );

  testWidgets(
    'CatSystem2 plays its FES title and restores its native settings',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('aether-catsystem2-');
      addTearDown(() => root.delete(recursive: true));
      await _writeFixture(root);
      final play = await _importGame(tester, root);
      final texture = find.byType(Texture);
      final settings = find.text('系统设置');
      final volume = find.byKey(const ValueKey('runtime-setting-vol_bgm'));
      final apply = find.widgetWithText(FilledButton, '应用').hitTestable();
      final cancel = find.widgetWithText(TextButton, '取消').hitTestable();
      final profile = File('${root.path}/savedata/configuration.aecfg');

      Future<void> showSettings() async {
        await tester.tap(texture);
        await _waitFor(tester, settings);
        expect(volume, findsOneWidget);
      }

      await _open(tester, play);
      await showSettings();
      final before = tester
          .widget<DropdownButtonFormField<int>>(volume)
          .initialValue!;
      final updated = before == 100 ? 99 : before + 1;
      await tester.ensureVisible(volume);
      await tester.tap(volume);
      final option = find.text('$updated%').hitTestable();
      await _waitFor(tester, option);
      await tester.tap(option);
      await _waitFor(tester, apply);
      await tester.tap(apply);
      await _waitFor(tester, settings, absent: true);
      await _exit(tester, play);
      expect(await profile.readAsString(), contains('vol_bgm=$updated'));

      await _open(tester, play);
      await showSettings();
      expect(
        tester.widget<DropdownButtonFormField<int>>(volume).initialValue,
        updated,
      );
      await _waitFor(tester, cancel);
      await tester.tap(cancel);
      await _waitFor(tester, settings, absent: true);
      await _exit(tester, play);
      expect(await profile.readAsString(), contains('vol_bgm=$updated'));
    },
    skip: !canPlay,
  );

  testWidgets(
    'CatSystem2 advances and restores a story slot through game input',
    (tester) async {
      final root = await Directory.systemTemp.createTemp('aether-catsystem2-');
      addTearDown(() => root.delete(recursive: true));
      await _writeFixture(root, story: true);
      final play = await _importGame(tester, root);
      final slot = File('${root.path}/savedata/slot0.aecs2');

      await _open(tester, play);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await _waitForSlot(slot, 'Aether second scene');
      // Dart's File.lastModified() loses subsecond precision on macOS.
      final savedAt = (await slot.stat()).modified;
      await _exit(tester, play);

      await _open(tester, play);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await _waitForSlot(slot, 'Aether second scene', writtenAfter: savedAt);
      await _exit(tester, play);
    },
    skip: !canPlay,
  );
}

Future<Finder> _importGame(WidgetTester tester, Directory root) async {
  final previous = await ShellData.load();
  addTearDown(previous.save);
  addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains('catsystem2'),
  );
  final inspected = await runtimeChannel.invokeMapMethod<String, Object?>(
    'inspect',
    {'path': root.path},
  );
  expect(inspected, containsPair('runtime', 'catsystem2'));
  expect(inspected, containsPair('canPlay', true));
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => root.path));
  final import = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  await _waitFor(tester, import.hitTestable());
  await tester.tap(import);
  return find.byKey(ValueKey('play-${root.path}')).hitTestable();
}

Future<void> _open(WidgetTester tester, Finder play) async {
  await _waitFor(tester, play);
  await tester.tap(play);
  final texture = find.byType(Texture);
  await _waitFor(tester, texture);
  expect(tester.getSize(texture).aspectRatio, closeTo(16 / 9, 0.001));
}

Future<void> _exit(WidgetTester tester, Finder play) async {
  await tester.tap(find.byKey(const Key('exit-game')));
  final confirm = find.byKey(const Key('confirm-exit')).hitTestable();
  await _waitFor(tester, confirm);
  await tester.tap(confirm);
  await _waitFor(tester, play);
  expect(find.byType(Texture), findsNothing);
}

Future<void> _waitForSlot(
  File slot,
  String message, {
  DateTime? writtenAfter,
}) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 10)) {
    if (await slot.exists() &&
        (writtenAfter == null ||
            (await slot.stat()).modified.isAfter(writtenAfter)) &&
        (await slot.readAsString()).contains(message)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  fail('The story checkpoint for "$message" was not written.');
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  bool absent = false,
}) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 40));
    if (finder.evaluate().isEmpty == absent) break;
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  final visibleText = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .join(' / ');
  expect(
    finder,
    absent ? findsNothing : findsOneWidget,
    reason: 'Visible text: $visibleText',
  );
}

Future<void> _writeFixture(Directory root, {bool story = false}) async {
  await File('${root.path}/cs2.exe').writeAsString('Aether fixture marker');
  final script = ascii.encode('''
#DEFINE
PLANE stage
CIMAGE initial
CIMAGE changed
#OBJECT
stage 1280,720 10000 0 128,887
initial 0xff314f85 128,128 1 10 stage
changed 0xffcf7626 128,128 0 11 stage
#START
next WAIT
#WAIT
if (_CLICK_L_!=0)
initial disp 0
changed disp 1
config_open
next WAIT
endif
''');
  final entry = story ? 'marker.txt' : 'flow2.fes';
  final payload = story ? [0] : script;
  const headerSize = 80;
  final archive = Uint8List(headerSize + payload.length)
    ..setAll(0, ascii.encode('KIF\u0000'))
    ..setAll(8, ascii.encode(entry))
    ..setAll(headerSize, payload);
  ByteData.sublistView(archive)
    ..setUint32(4, 1, Endian.little)
    ..setUint32(72, headerSize, Endian.little)
    ..setUint32(76, payload.length, Endian.little);
  await File('${root.path}/fes.int').writeAsBytes(archive);
  if (!story) return;

  final records = [
    [0, 0x20, ...ascii.encode('Aether first scene'), 0],
    [0, 0x02, 0],
    [0, 0x20, ...ascii.encode('Aether second scene'), 0],
    [0, 0x02, 0],
  ];
  final tableSize = records.length * 4;
  final recordsSize = records.fold(0, (size, record) => size + record.length);
  final scene = Uint8List(32 + tableSize + recordsSize)
    ..setAll(0, ascii.encode('CatScene'));
  final words = ByteData.sublistView(scene)
    ..setUint32(12, scene.length - 16, Endian.little)
    ..setUint32(28, tableSize, Endian.little);
  var offset = 0;
  for (final (index, record) in records.indexed) {
    words.setUint32(32 + index * 4, offset, Endian.little);
    scene.setAll(32 + tableSize + offset, record);
    offset += record.length;
  }
  await File('${root.path}/start.cst').writeAsBytes(scene);
}
