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
    'Escu:de returns the original dialog response IDs on macOS',
    (tester) async {
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('escude'),
      );
      final previous = await ShellData.load();
      final game = await Directory.systemTemp.createTemp(
        'aether-escude-dialog-',
      );
      addTearDown(() async {
        await runtimeChannel.invokeMethod<void>('close');
        await previous.save();
        await game.delete(recursive: true);
      });
      await Directory('${game.path}/savedata').create();
      await File(
        '${game.path}/acpx.h',
      ).writeAsString('// Synthetic ACPX fixture.\n');
      await File('${game.path}/main.c').writeAsString(_script);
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
      final frame = find.byType(Texture).hitTestable();
      await waitFor(tester, frame);
      await tester.tap(frame);

      await waitFor(tester, find.text('Dismiss the Abort dialog'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await waitFor(tester, find.text('Choose Abort'));
      await tester.tap(find.text('Abort'));
      await waitFor(tester, find.text('Cancel the unknown-style dialog'));
      await tester.tap(find.text('Cancel'));
      await waitFor(tester, find.text('Accept the unknown-style dialog'));
      await tester.tap(find.text('OK'));

      await waitFor(tester, play);
      final bytes = await File(
        '${game.path}/savedata/dialog_results.sys',
      ).readAsBytes();
      expect(bytes, [2, 0, 0, 0, 3, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0]);
    },
    skip:
        !Platform.isMacOS ||
        !const bool.fromEnvironment('AETHER_EXPECT_ESCUDE'),
  );
}

const _script = '''
#trap int galloc(p,w,h,b);
#trap int gclear(p,r,c);
#trap int update(r);
#trap int getmouse(p);
#trap int sysfile(path,data,size);
#trap int sysio(write);
#trap int mbox(style,title,message);
int answers[4];
int main() {
    int mouse[4];
    sysfile("save/dialog_results.sys", answers, 16);
    galloc(0,160,90,24);
    gclear(0,0,0x123456);
    while (1) {
        getmouse(mouse);
        if (mouse[3] & 0x10000) break;
        update(0);
    }
    answers[0] = mbox(2,"Escu:de","Dismiss the Abort dialog");
    answers[1] = mbox(2,"Escu:de","Choose Abort");
    answers[2] = mbox(7,"Escu:de","Cancel the unknown-style dialog");
    answers[3] = mbox(7,"Escu:de","Accept the unknown-style dialog");
    sysio(1);
    return 0;
}
''';
