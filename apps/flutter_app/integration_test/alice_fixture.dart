import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<void> writeSystem3Fixture(Directory directory) async {
  // A one-page DRI archive with UTF-8 dialogue and a native save/load slot.
  // System 3 bytecode expressions end at 0x7f. Small literals add 0x40.
  final page = <int>[
    2, 0,
    ...'L'.codeUnits, 0x41, 0x7f, // Load slot 1 when it already exists.
    ...'P'.codeUnits, 0x41, 0x7f, 0x40, 0x7f, 0x4f, 0x7f, 0x40, 0x7f,
    ...'Z'.codeUnits,
    0x41,
    0x7f,
    0x41,
    0x7f, // Dialogue uses green palette slot 1.
    ...utf8.encode("'系统三游戏'A"), // Wait for the first click.
    ...'Q'.codeUnits,
    0x41,
    0x7f, // Save slot 1, including the next instruction.
    ...'P'.codeUnits, 0x41, 0x7f, 0x4f, 0x7f, 0x40, 0x7f, 0x40, 0x7f,
    ...utf8.encode("'已恢复存档'A"),
    ...'F'.codeUnits, // Loop to the loaded state after another click.
  ];
  final archive = Uint8List(768)
    ..[0] = 2
    ..[2] = 3
    ..[4] = 4
    ..[256] = 1
    ..[257] = 1
    ..setRange(512, 512 + page.length, page);
  await File('${directory.path}/aDiSk.DaT').writeAsBytes(archive);
  await File('${directory.path}/aCg.Dat').create();
  await File(
    '${directory.path}/system3.ini',
  ).writeAsString('[config]\ngame=system3_generic\nencoding=utf8\n');
}

const system35InlineInitialText = 'AetherInlineBase';

Future<void> writeSystem35Fixture(
  Directory directory, {
  bool system39 = false,
  bool numberPrompt = false,
  bool promptAtLaunch = false,
  bool inlineTextInput = false,
}) async {
  final program = <int>[];
  void command(String name, List<int> arguments) {
    program.addAll(name.codeUnits);
    for (final value in arguments) {
      if (value < 0x37) {
        program.add(0x40 + value);
      } else {
        program.addAll([value >> 8, value & 0xff]);
      }
      program.add(0x7f);
    }
  }

  command('WW', [640, 480, 8]); // An 8-bit world with palette-based colors.
  command('LD', [1]); // Continue from the slot if present.
  command('PS', [1, 0, 255, 0]);
  command('CF', [0, 0, 640, 480, 1]);
  if (!promptAtLaunch) command('A', []); // Wait for input.
  if (numberPrompt || promptAtLaunch) {
    // NI takes a variable reference followed by the initial/min/max values.
    program.addAll([
      ...'NI'.codeUnits,
      0x81,
      0x7f,
      0x42,
      0x7f,
      0x41,
      0x7f,
      0x46,
      0x7f,
    ]);
  }
  if (inlineTextInput) {
    command('MS', [1]);
    program.addAll('$system35InlineInitialText:'.codeUnits);
    command('MJ', [1, 96, 118, 24, 20]);
  }
  command('QD', [1]); // The saved program counter points to the red frame.
  const headerSize = 16;
  final restoreAddress = headerSize + program.length;
  command('PS', [1, 255, 0, 0]);
  command('CF', [0, 0, 640, 480, 1]);
  command('A', []);
  program.addAll([
    0x40,
    restoreAddress,
    0,
    0,
    0,
  ]); // Jump back to the red frame.

  // System 3.8 and 3.9 use the S380 page header.
  final page = Uint8List(headerSize + program.length)
    ..setRange(0, 4, (system39 ? 'S380' : 'S350').codeUnits)
    ..setRange(headerSize, headerSize + program.length, program);
  ByteData.sublistView(page)
    ..setUint32(4, headerSize, Endian.little)
    ..setUint32(8, page.length, Endian.little);
  final archive = Uint8List(1024)
    ..[0] = 1
    ..[3] = 2
    ..[6] = 2
    ..[256] = 1
    ..[257] = 2
    ..[512] = 16
    ..[516] = page.length
    ..setRange(528, 528 + page.length, page);
  await File('${directory.path}/ADISK.ALD').writeAsBytes(archive);
}
