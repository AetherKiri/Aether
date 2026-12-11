import 'dart:convert';
import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/runtime_text_editor.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _startup = '''
var window = new Window();
var saved = "savedata/canvas.bmp";
class SmokeCanvas extends Layer {
    function SmokeCanvas(owner) {
        super.Layer(owner, null);
        setSize(320, 180);
        setImageSize(320, 180);
        if (Storages.isExistentStorage(global.saved)) {
            loadImages(global.saved);
            saveLayerImage("savedata/reopened.bmp", "bmp");
        } else {
            fillRect(0, 0, 320, 180, 0xCF5030);
        }
        visible = true;
    }
    function onMouseDown(x, y, button, flags) {
        fillRect(0, 0, 320, 180, 0x30CF50);
        saveLayerImage(global.saved, "bmp");
    }
}
var canvas = new SmokeCanvas(window);
window.setInnerSize(320, 180);
window.visible = true;
''';

Future<Directory> _createGame(String prefix) async {
  if (!Platform.isAndroid) return Directory.systemTemp.createTemp(prefix);

  // Model an Android folder import under files/games. KiriKiri's Android
  // file lookup lowercases paths, while createTemp uses uppercase suffixes.
  final library = '${Directory.systemTemp.parent.path}/files/games';
  final suffix = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  return Directory('$library/$prefix$suffix').create(recursive: true);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'A provider-off build recognizes KiriKiri and leaves its saves alone',
    (tester) async {
      final game = await _createGame('aether-kirikiri-off-');
      addTearDown(() => game.delete(recursive: true));
      await File('${game.path}/startup.tjs').writeAsString(_startup);
      final saved = File('${game.path}/savedata/legacy-slot');
      await saved.parent.create();
      await saved.writeAsString('existing save');
      final arguments = {'path': game.path, 'runtime': 'kirikiri'};
      final runtimes = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(runtimes, isNot(contains('kirikiri')));
      final metadata = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        arguments,
      );
      expect(metadata, containsPair('runtime', 'kirikiri'));
      expect(metadata, containsPair('canPlay', false));
      await expectLater(
        runtimeChannel.invokeMethod<Object?>('open', arguments),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.details,
            'launch route',
            containsPair('reason', 'native_session_unavailable'),
          ),
        ),
      );
      expect(await saved.readAsString(), 'existing save');
      expect(await saved.parent.list().length, 1);
    },
    skip: !const bool.fromEnvironment('AETHER_EXPECT_KIRIKIRI_OFF'),
  );

  testWidgets(
    'KiriKiri imports, plays and reopens the saved canvas',
    (tester) async {
      final game = await _createGame('aether-kirikiri-');
      final previous = await ShellData.load();
      addTearDown(() async {
        try {
          await runtimeChannel.invokeMethod<void>('close');
          await previous.save();
        } finally {
          await game.delete(recursive: true);
        }
      });
      await File('${game.path}/startup.tjs').writeAsString(_startup);
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('kirikiri'),
      );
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
      await _waitFor(tester, () async => import.evaluate().isNotEmpty);
      await tester.tap(import);
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(tester, () async => play.evaluate().isNotEmpty);
      expect((await ShellData.load()).games.single.runtime, 'kirikiri');

      final texture = find.byType(Texture);
      Future<void> start() async {
        await tester.tap(play);
        await _waitFor(tester, () async => texture.evaluate().isNotEmpty);
        expect(tester.getSize(texture).aspectRatio, closeTo(320 / 180, 0.001));
      }

      await start();
      await tester.tapAt(tester.getCenter(texture));
      final saved = File('${game.path}/savedata/canvas.bmp');
      await _waitFor(
        tester,
        () async =>
            await saved.exists() && await saved.length() > 320 * 180 * 3,
      );
      final bytes = await saved.readAsBytes();
      expect(bytes.length, greaterThan(320 * 180 * 3));
      await tester.tap(find.byKey(const Key('exit-game')));
      final confirmExit = find.byKey(const Key('confirm-exit')).hitTestable();
      await _waitFor(tester, () async => confirmExit.evaluate().isNotEmpty);
      await tester.tap(confirmExit);
      await _waitFor(tester, () async => play.evaluate().isNotEmpty);

      await start();
      final reopened = File('${game.path}/savedata/reopened.bmp');
      await _waitFor(
        tester,
        () async =>
            await reopened.exists() && await reopened.length() == bytes.length,
      );
      expect(await reopened.readAsBytes(), orderedEquals(bytes));
    },
    skip: !const bool.fromEnvironment('AETHER_EXPECT_KIRIKIRI'),
  );

  const assets = String.fromEnvironment('AETHER_KIRIKIRI_TEXT_FIXTURE');
  testWidgets(
    'KiriKiri commits composed text to the focused game editor',
    (tester) async {
      final game = await _createGame('aether-kirikiri-ime-');
      final fixture = (jsonDecode(assets) as Map).cast<String, String>();
      for (final name in ['startup.tjs', 'KAGLayer.tjs', 'EditLayer.tjs']) {
        final localName = Platform.isAndroid ? name.toLowerCase() : name;
        await File(
          '${game.path}/$localName',
        ).writeAsBytes(base64Decode(fixture[name]!));
      }
      final previous = await ShellData.load();
      addTearDown(() async {
        await runtimeChannel.invokeMethod<void>('close');
        await previous.save();
        await game.delete(recursive: true);
      });
      await ShellData(
        games: [
          GameEntry(
            path: game.path,
            title: 'KiriKiri IME',
            runtime: 'kirikiri',
          ),
        ],
      ).save();
      if (!tester.testTextInput.isRegistered) {
        tester.testTextInput.register();
        addTearDown(tester.testTextInput.unregister);
      }

      await tester.pumpWidget(const AetherPlayerApp());
      final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
      await _waitFor(tester, () async => play.evaluate().isNotEmpty);
      await tester.tap(play);
      final editor = find.byType(RuntimeTextEditor);
      await _waitFor(tester, () async => editor.evaluate().isNotEmpty);
      RuntimeTextInputState gameText() =>
          tester.widget<RuntimeTextEditor>(editor).input;
      expect(
        gameText().editingValue,
        const TextEditingValue(
          text: 'A😀漢Z',
          selection: TextSelection(baseOffset: 4, extentOffset: 1),
        ),
      );
      await _waitFor(tester, () async => tester.testTextInput.hasAnyClients);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'AにZ',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 1, end: 2),
        ),
      );
      await tester.pump(const Duration(milliseconds: 64));
      expect(gameText().editingValue?.text, 'A😀漢Z');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'A日本Z',
          selection: TextSelection.collapsed(offset: 3),
        ),
      );
      await _waitFor(
        tester,
        () async => gameText().editingValue?.text == 'A日本Z',
      );
      expect(
        gameText().editingValue?.selection,
        const TextSelection.collapsed(offset: 3),
      );
    },
    skip: assets.isEmpty,
  );
}

Future<void> _waitFor(
  WidgetTester tester,
  Future<bool> Function() ready,
) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 20)) {
    await tester.pump(const Duration(milliseconds: 32));
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('The game did not reach the expected state.');
}
