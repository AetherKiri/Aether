import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  const dialog = String.fromEnvironment('AETHER_SOFTPAL_DIALOG_FIXTURE');
  const save = String.fromEnvironment('AETHER_SOFTPAL_SAVE_FIXTURE');
  const editor = String.fromEnvironment('AETHER_SOFTPAL_EDITOR_FIXTURE');
  const http = String.fromEnvironment('AETHER_SOFTPAL_HTTP_FIXTURE');
  const httpPort = int.fromEnvironment('AETHER_SOFTPAL_HTTP_PORT');

  testWidgets(
    'SoftPal displays native requests and returns to the library',
    (tester) async {
      final (_, play) = await _import(tester, dialog);
      await tester.tap(play);
      await _waitFor(tester, find.text('Continue playback?'));
      await _waitFor(tester, find.byType(Texture, skipOffstage: false));
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await _waitFor(tester, find.text('Choose a response'));
      expect(find.widgetWithText(TextButton, 'Yes'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'No'));
      await _waitFor(tester, play);
      expect(find.byType(Texture), findsNothing);
    },
    skip: !Platform.isMacOS || dialog.isEmpty,
  );

  testWidgets(
    'SoftPal reloads an existing local checkpoint on reopen',
    (tester) async {
      final (game, play) = await _import(tester, save);
      final slot = File('${game.path}/savedata/softpal/save000.dat');
      final yes = find.widgetWithText(TextButton, 'Yes');
      final no = find.widgetWithText(TextButton, 'No');
      await tester.tap(play);
      await _waitFor(tester, find.text('Start a new game?'));
      await tester.tap(yes);
      await _waitFor(tester, find.text('Write the current checkpoint?'));
      await tester.tap(yes);
      await _waitFor(tester, find.text('Slot written'));
      final original = await slot.readAsBytes();
      expect(original, isNotEmpty);
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await _waitFor(tester, play);

      await tester.tap(play);
      await _waitFor(tester, find.text('Start a new game?'));
      await tester.tap(no);
      await _waitFor(tester, find.text('Write the current checkpoint?'));
      await tester.tap(no);
      await _waitFor(tester, play);
      expect(await slot.readAsBytes(), original);
      expect(find.byType(Texture), findsNothing);
    },
    skip: !Platform.isMacOS || save.isEmpty,
  );

  testWidgets(
    'SoftPal accepts edits from both in-game text fields',
    (tester) async {
      final (_, play) = await _import(tester, editor);
      await tester.tap(play);
      final name = find.byKey(const Key('softpal-name-editor'));
      await _waitFor(tester, name);
      await tester.enterText(name, '新しい');
      expect(tester.widget<TextField>(name).controller!.text, '新し');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await _waitFor(tester, find.text('Stand Text Editor'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.enterText(find.byKey(const Key('softpal-stand-name')), '春花');
      await tester.enterText(find.byKey(const Key('softpal-stand-text')), '入稿');
      await tester.tap(find.byKey(const Key('softpal-stand-confirm')));
      await _waitFor(tester, find.text('Editor changes accepted'));
      expect(name, findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await _waitFor(tester, play);
    },
    skip: !Platform.isMacOS || editor.isEmpty,
  );

  testWidgets(
    'SoftPal reads a redirected HTTP response and rejects a large body',
    (tester) async {
      final server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        httpPort,
      );
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((request) {
        requests.add(request.uri.toString());
        final response = request.response;
        switch (request.uri.path) {
          case '/redirect':
            if (request.uri.queryParameters['fixture'] == '1') {
              unawaited(response.redirect(Uri.parse('/text')));
              return;
            }
            response.statusCode = HttpStatus.badRequest;
          case '/text':
            response.write('Response from SoftPal fixture');
          case '/oversize':
            response.add(List<int>.filled(2047, 65));
          default:
            response.statusCode = HttpStatus.notFound;
        }
        unawaited(response.close());
      });
      final (_, play) = await _import(tester, http);
      final ok = find.widgetWithText(TextButton, 'OK');
      await tester.tap(play);
      await _waitFor(tester, find.text('Response from SoftPal fixture'));
      await tester.tap(ok);
      await _waitFor(tester, find.text('Oversize response rejected'));
      await tester.tap(ok);
      await _waitFor(tester, play);
      expect(requests, ['/redirect?fixture=1', '/text', '/oversize']);
    },
    skip: !Platform.isMacOS || http.isEmpty || httpPort == 0,
  );
}

Future<(Directory, Finder)> _import(WidgetTester tester, String fixture) async {
  final game = await Directory.systemTemp.createTemp('aether-softpal-');
  final previous = await ShellData.load();
  addTearDown(() async {
    try {
      await runtimeChannel.invokeMethod<void>('close');
      await previous.save();
    } finally {
      await game.delete(recursive: true);
    }
  });
  await File('${game.path}/data.pac').writeAsBytes(base64Decode(fixture));
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains('softpal'),
  );
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));
  final import = find
      .byWidgetPredicate(
        (widget) =>
            widget is AstryxButton &&
            widget.key == const Key('import-game') &&
            widget.onPressed != null,
      )
      .hitTestable();
  await _waitFor(tester, import);
  await tester.tap(import);
  final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
  await _waitFor(tester, play);
  expect((await ShellData.load()).games.single.runtime, 'softpal');
  return (game, play);
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 32));
    if (finder.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 24));
  }
  expect(finder, findsOneWidget);
}
