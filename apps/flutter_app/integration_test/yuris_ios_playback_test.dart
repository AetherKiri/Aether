import 'dart:convert';
import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart';
import 'runtime_frame_fixture.dart';

const _enabled = String.fromEnvironment('AETHER_EXPECT_YURIS');
const _movie = String.fromEnvironment('AETHER_YURIS_MOVIE');
const _flash = String.fromEnvironment('AETHER_YURIS_FLASH');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'YU-RIS off keeps the detected game unavailable',
    (tester) async {
      final game = await _game(_story);
      final location = {'path': game.path};
      final saves = await Directory('${game.path}/savedata').create();
      final slot = File('${saves.path}/checkpoint.sd');
      const bytes = [0x34, 0x12, 0x00, 0x00];
      await slot.writeAsBytes(bytes);
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('yuris')),
      );
      expect(
        await runtimeChannel.invokeMapMethod<String, Object?>(
          'inspect',
          location,
        ),
        containsPair('canPlay', false),
      );
      await expectLater(
        runtimeChannel.invokeMethod<void>('open', location),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'native_session_unavailable'),
          ),
        ),
      );
      expect(await slot.readAsBytes(), bytes);
    },
    skip: !Platform.isIOS || _enabled != 'false',
  );

  testWidgets(
    'YU-RIS resolves modal results, accepts input, and reopens the same save bank',
    (tester) async {
      final game = await _game(_story);
      final play = await _import(tester, game);
      final texture = find.byType(Texture);
      final slot = File('${game.path}/savedata/checkpoint.sd');

      await tester.tap(play);
      await waitFor(tester, texture);
      for (final (message, button) in [
        ('Confirm + continue & save', 'Yes'),
        ('Choose\tNo = 2', 'No'),
      ]) {
        await waitFor(tester, find.text(message));
        await tester.tap(find.text(button));
      }
      await waitFor(tester, find.text('Dismiss this dialog'));
      await tester.tapAt(const Offset(8, 8));
      await waitFor(tester, find.text('Name the checkpoint'));
      final text = find.byType(TextField).hitTestable();
      expect(tester.widget<TextField>(text).controller?.text, 'starlight');
      await tester.enterText(text, 'nova');
      await tester.tap(find.text('OK'));
      await expectRuntimeFrameColor(binding, tester, 'yuris-ready', (
        0x14,
        0x86,
        0x4b,
      ));

      final pause = find.byKey(const Key('pause-game'));
      await tester.tap(pause);
      await waitFor(tester, find.byTooltip('Resume'));
      await tester.tap(pause);
      await waitFor(tester, find.byTooltip('Pause'));
      await tester.tapAt(tester.getCenter(texture));
      await waitFor(tester, play);
      final saved = await slot.readAsBytes();
      expect(saved, isNotEmpty);

      await tester.tap(play);
      await waitFor(tester, texture);
      await expectRuntimeFrameColor(binding, tester, 'yuris-restored', (
        0x18,
        0x2d,
        0x54,
      ));
      await exitGame(tester);
      expect(await slot.readAsBytes(), saved);
    },
    skip: !Platform.isIOS || _enabled != 'true',
  );

  testWidgets(
    'YU-RIS uses the native movie frame inside the player',
    (tester) async {
      final game = await _game(_cinema);
      await File(
        '${game.path}/system/data/intro.mp4',
      ).writeAsBytes(base64Decode(_movie));
      final play = await _import(tester, game);
      await tester.tap(play);
      final texture = find.byType(Texture);
      await waitFor(tester, texture);
      await expectRuntimeFrameColor(binding, tester, 'yuris-movie', (
        0xeb,
        0x51,
        0x38,
      ));
      await tester.tapAt(tester.getCenter(texture));
      await expectRuntimeFrameColor(binding, tester, 'yuris-after-movie', (
        0x14,
        0x86,
        0x4b,
      ));
      await exitGame(tester);
    },
    skip: !Platform.isIOS || _enabled != 'true' || _movie.isEmpty,
  );

  testWidgets(
    'YU-RIS composites Flash and resumes after a missing clip',
    (tester) async {
      final game = await _game(_flashStory);
      await File(
        '${game.path}/observatory.swf',
      ).writeAsBytes(base64Decode(_flash));
      final play = await _import(tester, game);
      await tester.tap(play);
      final texture = find.byType(Texture);
      await waitFor(tester, texture);
      await expectRuntimeFrameColor(binding, tester, 'yuris-flash-red', (
        0xe8,
        0x2b,
        0x34,
      ));
      await expectRuntimeFrameColor(binding, tester, 'yuris-flash-amber', (
        0xe7,
        0xaf,
        0x18,
      ));
      await tester.tapAt(tester.getCenter(texture));
      await expectRuntimeFrameColor(binding, tester, 'yuris-flash-stopped', (
        0x17,
        0x36,
        0x54,
      ));
      await tester.tapAt(tester.getCenter(texture));
      await expectRuntimeFrameColor(
        binding,
        tester,
        'yuris-flash-error-handled',
        (0x2a, 0xaa, 0x37),
      );
      await exitGame(tester);
    },
    skip: !Platform.isIOS || _enabled != 'true' || _flash.isEmpty,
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
  expect((await ShellData.load()).games.single.runtime, 'yuris');
  return play;
}

Future<Directory> _game(String script) async {
  final root = await Directory.systemTemp.createTemp('aether-yuris-');
  addTearDown(() => root.delete(recursive: true));
  for (final entry in {
    'system/yu-ris.exe': 'Synthetic fixture marker',
    'system/YSCom/YSCom.ycd': 'YSCD',
    'system/ysconfig.txt': 'PROJECTFOLDER[PROJECTFOLDER="./data"]\n',
    'system/data/config/projectconfig.txt':
        'SX=320\nSY=180\nSOUND=0\nSCRIPTFILEEXT="yst"\n',
    'system/data/script/system_start.yst': script,
  }.entries) {
    final file = File('${root.path}/${entry.key}');
    await file.parent.create(recursive: true);
    await file.writeAsString(entry.value);
  }
  return root;
}

const _story = r'''
G_INT[@checkpoint=0]
G_INT[@yes=7]
G_INT[@no=7]
G_INT[@dismiss=7]
#SYSTEM_START
FILEINFO[FILE=($_SAVE_PATH+"checkpoint.sd") EXIST=1 LET=@slot]
IF[@slot>0]
LOAD[FILE=checkpoint.sd DNO=1 LET=@checkpoint]
IFEND[]
IF[@checkpoint==61]
CG[ID=color X=0 Y=0 SX=320 SY=180 COLOR=0x182d54]
ELSE[]
DIALOG[CAPTION="YU-RIS" STR="Confirm + continue & save" YESNO=1 LET=@yes]
IF[@yes==1]
DIALOG[CAPTION="YU-RIS" STR="Choose	No = 2" YESNOCANCEL=1 LET=@no]
IF[@no==2]
DIALOG[CAPTION="YU-RIS" STR="Dismiss this dialog" OKCANCEL=1 LET=@dismiss]
IF[@dismiss==0]
DIALOG[CAPTION="YU-RIS" STR="Name the checkpoint" DEFSTR="starlight" INPUT=1 LETSTR=$answer]
IF[$answer=="nova"]
CG[ID=color X=0 Y=0 SX=320 SY=180 COLOR=0x14864b]
IFEND[]
IFEND[]
IFEND[]
IFEND[]
IFEND[]
LOOP[]
IF[@_MOUSE_L>0]
IF[@checkpoint==0 && @yes==1 && @no==2 && @dismiss==0 && $answer=="nova"]
@checkpoint=61
SAVE[FILE=checkpoint.sd DNO=1 SET=@checkpoint]
END[]
IFEND[]
IFEND[]
WAIT[FRAME=1]
LOOPEND[]
''';

const _cinema = '''
#SYSTEM_START
MOVIE[ID="INTRO" FILE="intro.mp4" PLAY=1]
LOOP[]
IF[@_MOUSE_L>0]
MOVIEEND[ID="INTRO"]
IFEND[]
MOVIEINFO[ID="INTRO" PLAY=1 LET=@playing]
IF[@playing==0]
LOOPBREAK[]
IFEND[]
WAIT[FRAME=1]
LOOPEND[]
CG[ID=color X=0 Y=0 SX=320 SY=180 COLOR=0x14864b]
LOOP[]
WAIT[FRAME=1]
LOOPEND[]
''';

const _flashStory = '''
G_INT[@phase=0]
#SYSTEM_START
CG[ID=color X=0 Y=0 SX=320 SY=180 COLOR=0x173654]
FLASH[FILE="observatory.swf" X=80 Y=45 SX=160 SY=90 A=0 LOOP=0 END=60000]
LOOP[]
IF[@phase==0 && @_MOUSE_L>0]
FLASHEND[]
@phase=1
IFEND[]
IF[@phase==1 && @_MOUSE_L==0]
@phase=2
IFEND[]
IF[@phase==2 && @_MOUSE_L>0]
FLASH[FILE="missing.swf" X=80 Y=45 SX=160 SY=90 A=0 LOOP=0 END=60000]
@phase=3
IFEND[]
IF[@phase==3]
FLASHINFO[PLAY=1 LET=@playing]
IF[@playing==0]
CG[ID=color X=0 Y=0 SX=320 SY=180 COLOR=0x2aaa37]
@phase=4
IFEND[]
IFEND[]
WAIT[FRAME=1]
LOOPEND[]
''';
