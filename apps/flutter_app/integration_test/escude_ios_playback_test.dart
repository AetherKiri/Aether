import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart';
import 'runtime_frame_fixture.dart';

const _mode = String.fromEnvironment('AETHER_EXPECT_ESCUDE');
const _movie = String.fromEnvironment('AETHER_ESCUDE_MOVIE');
const _initialSave = [0x12, 0x34, 0x56, 0x78];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'Escu:de off leaves the game unavailable and its existing save intact',
    (tester) async {
      final game = await _game(_story);
      final source = await File('${game.path}/main.c').readAsBytes();
      final save = File('${game.path}/savedata/game_data.sys');
      final location = {'path': game.path};
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('escude')),
      );
      expect(
        await runtimeChannel.invokeMapMethod<String, Object?>(
          'inspect',
          location,
        ),
        containsPair('canPlay', false),
      );
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', location),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'native_session_unavailable'),
          ),
        ),
      );
      expect(await save.readAsBytes(), _initialSave);
      expect(await File('${game.path}/main.c').readAsBytes(), source);
    },
    skip: !Platform.isIOS || _mode != 'false',
  );

  testWidgets(
    'Escu:de resumes both dialog results, saves, and reopens on iOS',
    (tester) async {
      final game = await _game(_story);
      final play = await _import(tester, game);
      final texture = find.byType(Texture);
      final save = File('${game.path}/savedata/game_data.sys');
      final dialog = find.byType(AlertDialog);

      Future<void> start() async {
        await tester.tap(play);
        await waitFor(tester, texture);
      }

      await start();
      await expectRuntimeFrameColor(binding, tester, 'escude-old-save', (
        0x12,
        0x34,
        0x56,
      ));
      expect(await save.readAsBytes(), _initialSave);
      final pause = find.byKey(const Key('pause-game'));
      await tester.tap(pause);
      await waitFor(tester, find.byTooltip('Resume'));
      await tester.tap(pause);
      await waitFor(tester, find.byTooltip('Pause'));

      await tester.tapAt(tester.getCenter(texture));
      await waitFor(tester, dialog);
      expect(find.text('Escu:de + ACPX?'), findsOneWidget);
      expect(find.text('Continue & save = yes?'), findsOneWidget);
      expect(await save.readAsBytes(), _initialSave);
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      await expectRuntimeFrameColor(binding, tester, 'escude-dismissed', (
        0x98,
        0x45,
        0x34,
      ));
      expect(await save.readAsBytes(), _initialSave);

      // Find the same prompt after the dismissal actually resumed the script.
      await tester.tapAt(tester.getCenter(texture));
      await waitFor(tester, dialog);
      await tester.tap(find.text('Yes'));
      await waitFor(tester, play);
      expect(await save.readAsBytes(), [0x2a, 0, 0, 0]);
      expect(await Directory('${game.path}/save').exists(), false);

      await start();
      await expectRuntimeFrameColor(binding, tester, 'escude-reopened-save', (
        0xab,
        0xcd,
        0xef,
      ));
      await exitGame(tester);
      expect(await save.readAsBytes(), [0x2a, 0, 0, 0]);
    },
    skip: !Platform.isIOS || _mode != 'true',
  );

  testWidgets(
    'Escu:de presents an H.264 movie and returns to its script on iOS',
    (tester) async {
      final game = await _game(_movieScript);
      await File('${game.path}/intro.mp4').writeAsBytes(base64Decode(_movie));
      final play = await _import(tester, game);
      await tester.tap(play);
      final texture = find.byType(Texture);
      await waitFor(tester, texture);
      await expectRuntimeFrameColor(binding, tester, 'escude-movie', (
        0xeb,
        0x51,
        0x38,
      ));
      await tester.tapAt(tester.getCenter(texture));
      await expectRuntimeFrameColor(binding, tester, 'escude-after-movie', (
        0x12,
        0x34,
        0x56,
      ));
      await exitGame(tester);
    },
    skip: !Platform.isIOS || _mode != 'true' || _movie.isEmpty,
  );
}

Future<Finder> _import(WidgetTester tester, Directory game) async {
  final previous = await ShellData.load();
  addTearDown(() async {
    await runtimeChannel.invokeMethod<void>('close');
    await previous.save();
  });
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));
  final import = find
      .byWidgetPredicate(
        (widget) =>
            widget is AstryxButton &&
            widget.key == const Key('import-game') &&
            widget.onPressed != null,
      )
      .hitTestable();
  await waitFor(tester, import);
  await tester.tap(import);
  final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
  await waitFor(tester, play);
  expect((await ShellData.load()).games.single.runtime, 'escude');
  return play;
}

Future<Directory> _game(String script) async {
  final root = await Directory.systemTemp.createTemp('aether-escude-');
  addTearDown(() => root.delete(recursive: true));
  final saves = await Directory('${root.path}/savedata').create();
  await File('${saves.path}/game_data.sys').writeAsBytes(_initialSave);
  await File(
    '${root.path}/acpx.h',
  ).writeAsString('// Synthetic ACPX fixture.\n');
  await File('${root.path}/main.c').writeAsString(script);
  await File('${root.path}/tone.wav').writeAsBytes(_tone());
  return root;
}

Uint8List _tone() {
  const rate = 16000;
  const frames = 6400;
  final wav = ByteData(44 + frames * 2);
  wav.setUint32(0, 0x52494646); // RIFF
  wav.setUint32(4, wav.lengthInBytes - 8, Endian.little);
  wav.setUint32(8, 0x57415645); // WAVE
  wav.setUint32(12, 0x666d7420); // fmt
  wav.setUint32(16, 16, Endian.little);
  wav.setUint16(20, 1, Endian.little);
  wav.setUint16(22, 1, Endian.little);
  wav.setUint32(24, rate, Endian.little);
  wav.setUint32(28, rate * 2, Endian.little);
  wav.setUint16(32, 2, Endian.little);
  wav.setUint16(34, 16, Endian.little);
  wav.setUint32(36, 0x64617461); // data
  wav.setUint32(40, frames * 2, Endian.little);
  for (var frame = 0; frame < frames; frame++) {
    final sample = (12000 * sin(2 * pi * 440 * frame / rate)).round();
    wav.setInt16(44 + frame * 2, sample, Endian.little);
  }
  return wav.buffer.asUint8List();
}

const _drawing = '''
#trap int galloc(p,w,h,b);
#trap int gclear(p,r,c);
#trap int update(r);
#trap int getmouse(p);
''';

const _story =
    '''
$_drawing
#trap int snd_load(slot,path);
#trap int snd_setgargle(slot,values);
#trap int snd_setvol(slot,volume);
#trap int snd_play(slot,loop);
#trap int sysfile(path,data,size);
#trap int sysio(write);
#trap int mbox(style,title,message);
int main() {
    int state;
    int mouse[4];
    int effects[2] = {40, 1};
    int answer;
    sysfile("save/game_data.sys", &state, 4);
    galloc(0,64,48,24);
    if (state == 42) gclear(0,0,0xabcdef);
    else if (state == 0x78563412) gclear(0,0,0x123456);
    snd_load(0,"tone.wav");
    snd_setgargle(0,effects);
    snd_setvol(0,35);
    snd_play(0,1);
    while (1) {
        getmouse(mouse);
        if (mouse[3] & 0x10000) {
            answer = mbox(4,"Escu:de + ACPX?","Continue & save = yes?");
            if (answer == 6) {
                state = 42;
                sysio(1);
                return 0;
            }
            if (answer == 7) gclear(0,0,0x984534);
        }
        update(0);
    }
    return 0;
}
''';

const _movieScript =
    '''
$_drawing
#trap int media_open(path);
#trap int media_play();
#trap int media_close();
int main() {
    int mouse[4];
    galloc(0,64,48,24);
    gclear(0,0,0x123456);
    if (media_open("intro.mp4")) media_play();
    while (1) {
        getmouse(mouse);
        if (mouse[3] & 0x10000) media_close();
        update(0);
    }
    return 0;
}
''';
