import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const system4FrameSmoke = bool.fromEnvironment('AETHER_EXPECT_XSYSTEM4_FRAME');

Future<void> writeSystem4Fixture(
  Directory game, {
  bool waitForReturn = false,
}) async {
  const push = 0x00, jump = 0x2c, ifZero = 0x2d, ifNonzero = 0x2e;
  const pushString = 0x41, popString = 0x42, callHll = 0x5a;
  const function = 0x61, callSystem = 0x63;
  const exit = 0x00, globalSave = 0x01, globalLoad = 0x02;
  const messageBox = 0x07, saveExists = 0x10, yesNoBox = 0x12;
  const strings = [
    'checkpoint.asd',
    'Aether System 4 smoke',
    'Write a checkpoint? &+%',
    'Checkpoint saved',
    'Checkpoint restored',
  ];

  final code = BytesBuilder();
  final labels = <String, int>{};
  final branches = <(int, String)>[];
  void emit(int opcode, [List<int> arguments = const []]) =>
      code.add(_instruction(opcode, arguments));
  void branch(int opcode, String label) {
    branches.add((code.length + 2, label));
    emit(opcode, [0]);
  }

  void requireSuccess() {
    emit(ifNonzero, [code.length + 12]);
    emit(callSystem, [0xffff]);
  }

  void showMessage(int index) {
    emit(pushString, [index]);
    emit(callSystem, [messageBox]);
    emit(popString);
  }

  emit(function, [0]);
  emit(pushString, [0]);
  emit(callSystem, [saveExists]);
  branch(ifNonzero, 'restore');
  emit(pushString, [2]);
  emit(callSystem, [yesNoBox]);
  branch(ifZero, 'exit');
  emit(pushString, [1]);
  emit(pushString, [0]);
  emit(callSystem, [globalSave]);
  requireSuccess();
  if (system4FrameSmoke) {
    emit(callHll, [0, 0]); // vmSurface.New
    emit(callHll, [1, 0]); // vmGraph.GetMainSurface
    for (final value in [0, 0, 320, 240, 35, 62, 86, 255]) {
      emit(push, [value]);
    }
    emit(callHll, [1, 1]); // vmGraph.Fill
    for (final value in [0, 0, 320, 240]) {
      emit(push, [value]);
    }
    emit(callHll, [1, 2]); // vmGraph.Update
    if (waitForReturn) {
      const peek = 0x14, sleep = 0x15, keyIsDown = 0x80000000;
      labels['waitForReturn'] = code.length;
      emit(push, [16]);
      emit(callSystem, [sleep]);
      emit(callSystem, [peek]);
      emit(push, [0x0d]); // VK_RETURN
      emit(callSystem, [keyIsDown]);
      branch(ifZero, 'waitForReturn');
    }
  }
  showMessage(3);
  branch(jump, 'exit');
  labels['restore'] = code.length;
  emit(pushString, [1]);
  emit(pushString, [0]);
  emit(callSystem, [globalLoad]);
  requireSuccess();
  showMessage(4);
  labels['exit'] = code.length;
  emit(push, [0]);
  emit(callSystem, [exit]);

  final instructions = code.takeBytes();
  final targets = ByteData.sublistView(instructions);
  for (final (offset, label) in branches) {
    targets.setUint32(offset, labels[label]!, Endian.little);
  }

  final ain = BytesBuilder();
  void integer(int value) => ain.add(_integers([value]));
  void tag(String value, int count) {
    ain.add(ascii.encode(value));
    integer(count);
  }

  void name(String value) => ain.add([...ascii.encode(value), 0]);

  tag('VERS', 6);
  tag('CODE', instructions.length);
  ain.add(instructions);
  tag('FUNC', 1);
  integer(6); // main starts after FUNC.
  name('main');
  ain.add(
    _integers([0, 10, -1, 0, 0, 0]),
  ); // Integer return, no arguments or locals.
  tag('MAIN', 0);
  for (final empty in ['GLOB', 'GSET', 'STRT', 'MSG0', 'SWI0', 'FNAM']) {
    tag(empty, 0);
  }
  tag('STR0', strings.length);
  for (final text in strings) {
    name(text);
  }
  void hll(String function, int resultType, int argCount) {
    name(function);
    ain.add(_integers([resultType, argCount]));
    for (var index = 0; index < argCount; index++) {
      name('arg$index');
      integer(10); // AIN_INT
    }
  }

  tag('HLL0', system4FrameSmoke ? 2 : 0);
  if (system4FrameSmoke) {
    name('vmSurface');
    integer(1);
    hll('New', 0, 0);
    name('vmGraph');
    integer(3);
    hll('GetMainSurface', 10, 0);
    hll('Fill', 0, 9);
    hll('Update', 0, 4);
  }
  tag('MSGF', -1);
  final bytes = ain.takeBytes();
  final compressed = zlib.encode(bytes);
  // AI2 v6 is a zlib-wrapped AIN. The scenario and image are generated here.
  await File('${game.path}/fixture.ain').writeAsBytes([
    ...ascii.encode('AI2'),
    ...List.filled(5, 0),
    ..._integers([bytes.length, compressed.length]),
    ...compressed,
  ]);
  await File('${game.path}/System40.ini').writeAsString(
    'GameName = "Aether System 4 smoke"\n'
    'CodeName = "fixture.ain"\nViewWidth = 320\nViewHeight = 240\n',
  );
}

Uint8List _instruction(int opcode, List<int> arguments) =>
    Uint8List.fromList([opcode, opcode >> 8, ..._integers(arguments)]);

Uint8List _integers(List<int> values) {
  final data = ByteData(values.length * 4);
  for (var index = 0; index < values.length; index++) {
    data.setInt32(index * 4, values[index], Endian.little);
  }
  return data.buffer.asUint8List();
}

Future<void> exerciseSystem4Playback(
  WidgetTester tester, {
  bool waitForReturn = false,
  Future<void> Function()? verifyFrame,
}) async {
  final game = await Directory.systemTemp.createTemp('aether-system4-');
  addTearDown(() async {
    try {
      await runtimeChannel.invokeMethod<void>('close');
    } finally {
      await game.delete(recursive: true);
    }
  });
  await writeSystem4Fixture(game, waitForReturn: waitForReturn);
  final savedShell = await ShellData.load();
  addTearDown(savedShell.save);
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));
  final importGame = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  await _waitFor(tester, importGame.hitTestable());
  await tester.tap(importGame);
  final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
  await _waitFor(tester, play);
  expect((await ShellData.load()).games.single.runtime, 'xsystem4');
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains('xsystem4'),
  );

  final writeDialog = find.text('Write a checkpoint? &+%');
  final texture = find.byType(Texture);
  final no = find.widgetWithText(TextButton, 'No').hitTestable();
  final yes = find.widgetWithText(FilledButton, 'Yes').hitTestable();
  final ok = find.widgetWithText(FilledButton, 'OK').hitTestable();
  final saved = find.text('Checkpoint saved');
  final restored = find.text('Checkpoint restored');
  final saveRoot = Directory('${game.path}/savedata/xsystem4');
  Future<void> acknowledge() async {
    await _waitFor(tester, ok);
    await tester.tap(ok);
    await _waitFor(tester, play);
    expect(texture, findsNothing);
  }

  await tester.tap(play);
  await _waitFor(tester, writeDialog);
  expect(texture, findsNothing);
  await _waitFor(tester, no);
  await tester.tap(no);
  await _waitFor(tester, play);
  final bank = await saveRoot
      .list()
      .where((entry) => entry is Directory)
      .single;
  final checkpoint = File('${bank.path}/checkpoint.asd');
  expect(await checkpoint.exists(), isFalse);

  await tester.tap(play);
  await _waitFor(tester, writeDialog);
  await _waitFor(tester, yes);
  await tester.tap(yes);
  if (waitForReturn) {
    await _waitFor(tester, texture);
    expect(saved, findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
  }
  await _waitFor(tester, saved);
  if (waitForReturn) await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
  expect(await checkpoint.length(), greaterThan(0));
  if (system4FrameSmoke) {
    await _waitFor(tester, texture);
    expect(tester.getSize(texture).aspectRatio, closeTo(320 / 240, 0.001));
    await verifyFrame?.call();
  }
  await acknowledge();

  await tester.tap(play);
  await _waitFor(tester, restored);
  await acknowledge();
  expect(find.textContaining('runtime requested termination'), findsNothing);
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 35)) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  final messages = tester
      .widgetList<Text>(find.byType(Text))
      .map((v) => v.data);
  expect(
    finder,
    findsOneWidget,
    reason: 'Visible text: ${messages.join(" / ")}',
  );
}
