import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'desktop_playback_test_support.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'YU-RIS preserves dialog text and returns the selected choice',
    (tester) async {
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('yuris'),
      );
      final previous = await ShellData.load();
      final game = await Directory.systemTemp.createTemp(
        'aether-yuris-dialog-',
      );
      addTearDown(() async {
        await runtimeChannel.invokeMethod<void>('close');
        await previous.save();
        await game.delete(recursive: true);
      });
      await Directory(
        '${game.path}/system/data/config',
      ).create(recursive: true);
      await Directory('${game.path}/system/data/script').create();
      await Directory('${game.path}/system/YSCom').create();
      await File(
        '${game.path}/system/ysconfig.txt',
      ).writeAsString('PROJECTFOLDER[PROJECTFOLDER="./data"]\n');
      await File(
        '${game.path}/system/yu-ris.exe',
      ).writeAsString('Fixture marker');
      await File('${game.path}/system/YSCom/YSCom.ycd').writeAsString('YSCD');
      await File(
        '${game.path}/system/data/config/projectconfig.txt',
      ).writeAsString('SX=320\nSY=180\nSOUND=0\nSCRIPTFILEEXT="yst"\n');
      await File(
        '${game.path}/system/data/script/system_start.yst',
      ).writeAsString(_script);
      await const ShellData(
        appearance: (dark: false, backgroundEffects: false, language: 'en'),
      ).save();
      await tester.pumpWidget(
        AetherPlayerApp(chooseFolder: () async => game.path),
      );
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
      await tester.tap(play);
      await waitFor(tester, find.byType(Texture));

      Future<void> choose(String message, String button) async {
        await waitFor(tester, find.text(message).hitTestable());
        final choice = find.widgetWithText(TextButton, button).hitTestable();
        await waitFor(tester, choice);
        await tester.tap(choice);
      }

      await choose('Choose\tYes', 'Yes');
      await choose('Choose No', 'No');
      await choose('Choose Cancel', 'Cancel');
      await waitFor(tester, find.text('Dismiss this prompt').hitTestable());
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await choose('Accept the prompt', 'OK');
      await choose('All results matched', 'OK');
      await waitFor(tester, find.byKey(const Key('exit-game')).hitTestable());
      await exitGame(tester);
    },
    skip:
        !Platform.isMacOS || !const bool.fromEnvironment('AETHER_EXPECT_YURIS'),
  );
}

const _script = '''
G_INT[@yes=7]
G_INT[@no=7]
G_INT[@cancel=7]
G_INT[@dismiss=7]
G_INT[@ok=7]
#SYSTEM_START
CG[ID=color X=0 Y=0 SX=320 SY=180 COLOR=0x182d54]
DIALOG[CAPTION="Decision" STR="Choose\tYes" YESNO=1 LET=@yes]
IF[@yes==1]
DIALOG[CAPTION="Decision" STR="Choose No" YESNOCANCEL=1 LET=@no]
IF[@no==2]
DIALOG[CAPTION="Decision" STR="Choose Cancel" OKCANCEL=1 LET=@cancel]
IF[@cancel==0]
DIALOG[CAPTION="Decision" STR="Dismiss this prompt" OKCANCEL=1 LET=@dismiss]
IF[@dismiss==0]
DIALOG[CAPTION="Decision" STR="Accept the prompt" LET=@ok]
IF[@ok==1]
DIALOG[CAPTION="Result" STR="All results matched"]
IFEND[]
IFEND[]
IFEND[]
IFEND[]
IFEND[]
LOOP[]
WAIT[FRAME=1]
LOOPEND[]
''';
