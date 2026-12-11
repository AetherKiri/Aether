import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Endian;
import 'dart:ui' as ui;

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'alice_fixture.dart';
import 'entisgls_fixture.dart';
import 'system4_fixture.dart';
import 'systemnnn_fixture.dart';

const _expectRfvp = bool.fromEnvironment('AETHER_EXPECT_RFVP');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  testWidgets(
    'Android Flutter renders ONS and reloads the game save',
    (tester) async {
      const encodedScript = String.fromEnvironment('AETHER_ONS_INTERACTIVE');
      expect(
        encodedScript,
        isNotEmpty,
        reason: 'Pass the ONS interactive fixture',
      );
      final scratch = await Directory.systemTemp.createTemp('aether-android-');
      addTearDown(() => scratch.delete(recursive: true));
      final game = await Directory('${scratch.path}/ONS').create();
      await File(
        '${game.path}/0.txt',
      ).writeAsBytes(base64Decode(encodedScript));
      await File('${game.path}/ons_args').writeAsString('--enc:utf8\n');

      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('onscripter'),
      );
      final availableRoute = await runtimeChannel
          .invokeMapMethod<String, Object?>('inspect', {'path': game.path});
      expect(availableRoute, containsPair('canPlay', true));

      final play = await _importGame(tester, game);
      final texture = await _playGame(tester, play, 640 / 480);
      await binding.convertFlutterSurfaceToImage();
      await _expectGameColor(tester, binding, 'ons-first-frame', (r, g, b) {
        return r > 240 && g > 240 && b > 240;
      });

      final pause = find.byKey(const Key('pause-game'));
      await tester.tap(pause);
      await _waitFor(
        tester,
        find.descendant(of: pause, matching: find.byIcon(Icons.play_arrow)),
      );
      final save = File('${game.path}/savedata/save1.dat');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 150));
      expect(await save.exists(), isFalse);
      await tester.tap(pause);
      await _waitFor(
        tester,
        find.descendant(of: pause, matching: find.byIcon(Icons.pause)),
      );
      await tester.tap(texture);
      final watch = Stopwatch()..start();
      while (!await save.exists() &&
          watch.elapsed < const Duration(seconds: 10)) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await save.length(), greaterThan(0));
      bool isRed(int r, int g, int b) => r > 240 && g < 20 && b < 20;
      await _expectGameColor(tester, binding, 'ons-after-touch', isRed);

      await _exit(tester);
      await _playGame(tester, play, 640 / 480);
      await _expectGameColor(tester, binding, 'ons-reopened-save', isRed);
      await _exit(tester);
    },
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Android RFVP follows provider availability and reloads the selected HCB save',
    (tester) async {
      const encodedScript = String.fromEnvironment('AETHER_RFVP_SMOKE_HCB');
      if (_expectRfvp) {
        expect(
          encodedScript,
          isNotEmpty,
          reason: 'Pass the authored HCB fixture',
        );
      }
      final cache = Directory.systemTemp;
      expect(
        cache.uri.pathSegments.where((part) => part.isNotEmpty).last,
        'cache',
      );
      final library = Directory('${cache.parent.path}/files/games');
      expect(await library.exists(), isTrue);
      final game = await library.createTemp('RFVP 中文 ');
      addTearDown(() => game.delete(recursive: true));
      const automatic = 'A-Default.HCB';
      const selected = 'input.hcb';
      final marker = ByteData(24)
        ..setUint32(0, 8, Endian.little)
        ..setUint32(8, 4, Endian.little)
        ..setUint8(18, 1);
      final bytes = encodedScript.isEmpty
          ? marker.buffer.asUint8List()
          : base64Decode(encodedScript);
      await File('${game.path}/$automatic').writeAsBytes(bytes);
      await File('${game.path}/$selected').writeAsBytes(bytes);

      final providers = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      expect(providers!.contains('rfvp'), _expectRfvp);
      final route = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(route, containsPair('runtime', 'rfvp'));
      expect(route, containsPair('canPlay', _expectRfvp));
      if (!_expectRfvp) {
        expect(route, containsPair('routeReason', 'provider_missing'));
        await expectLater(
          runtimeChannel.invokeMethod<Object?>('open', {
            'path': game.path,
            'launchFile': selected,
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.details,
              'route',
              containsPair('reason', 'provider_missing'),
            ),
          ),
        );
        return;
      }

      final play = await _importGame(tester, game);
      await _waitFor(tester, play.hitTestable());
      expect((await ShellData.load()).games.single.launchFile, automatic);
      await tester.tap(find.byTooltip('Manage game'));
      await _waitFor(tester, find.text('Game details').hitTestable());
      await tester.tap(find.text('Game details'));
      final change = find.text('Change launch file');
      await _waitFor(tester, change);
      await tester.ensureVisible(change);
      await _waitFor(tester, change.hitTestable());
      await tester.tap(change);
      await _waitFor(tester, find.text(selected).hitTestable());
      await tester.tap(find.text(selected).hitTestable());
      await _waitFor(
        tester,
        find.descendant(
          of: find.byKey(const PageStorageKey('game-details-scroll')),
          matching: find.text(selected),
        ),
      );
      final back = find.byTooltip('Back to games');
      await _waitFor(tester, back.hitTestable());
      await tester.tap(back);
      await _waitFor(tester, play.hitTestable());
      expect((await ShellData.load()).games.single.launchFile, selected);

      const tile = Offset(210 / 1024, 210 / 640);
      Future<void> expectTile(
        String name,
        bool Function(int, int, int) color,
      ) => _expectGameColor(tester, binding, name, color, gamePosition: tile);
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(key);
        await tester.pump(const Duration(milliseconds: 120));
        await tester.sendKeyUpEvent(key);
      }

      final texture = await _playGame(tester, play, 1024 / 640);
      await binding.convertFlutterSurfaceToImage();
      await expectTile('rfvp-first-frame', _white);
      final rect = tester.getRect(texture);
      await tester.tapAt(
        rect.topLeft + Offset(rect.width * 200 / 1024, rect.height * 200 / 640),
      );
      await expectTile('rfvp-after-touch', _black);
      await press(LogicalKeyboardKey.f5);
      final save = File(
        '${game.path}/savedata/rfvp/03039d9aee24b3a8/save/rfvp_s000.bin',
      );
      final deadline = Stopwatch()..start();
      while (!await save.exists() &&
          deadline.elapsed < const Duration(seconds: 10)) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await save.length(), greaterThan(16000));
      await _exit(tester);

      await _playGame(tester, play, 1024 / 640);
      await expectTile('rfvp-reopened-before-load', _white);
      await press(LogicalKeyboardKey.f9);
      await expectTile('rfvp-reopened-after-load', _black);
      await _exit(tester);
    },
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Android System 1–3 displays dialogue and reloads its save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('System 3 - 中文 - ');
      addTearDown(() => game.delete(recursive: true));
      await writeSystem3Fixture(game);
      await _expectRoute(game, 'system3', 'system3-dat');

      final play = await _importGame(tester, game);
      final texture = await _playGame(tester, play, 640 / 400);
      await binding.convertFlutterSurfaceToImage();
      await _expectGameColor(
        tester,
        binding,
        'system3-initial',
        _green,
        ink: 15,
      );

      final touch = await tester.startGesture(tester.getCenter(texture));
      await tester.pump(const Duration(milliseconds: 100));
      await touch.up();
      await _expectGameColor(
        tester,
        binding,
        'system3-after-touch',
        _red,
        ink: 15,
      );
      final saves = Directory('${game.path}/savedata/system3');
      final slot = await _savedSlot(
        saves,
        (file) => file.path.endsWith('/ASLEEP_A.DAT'),
      );
      expect(await slot.length(), 9510);
      expect(await File('${game.path}/ASLEEP_A.DAT').exists(), isFalse);
      await _exit(tester);

      await _playGame(tester, play, 640 / 400);
      await _expectGameColor(
        tester,
        binding,
        'system3-reopened',
        _red,
        ink: 15,
      );
      expect(
        (await _savedSlot(
          saves,
          (file) => file.path.endsWith('/ASLEEP_A.DAT'),
        )).path,
        slot.path,
      );
      await _exit(tester);
    },
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Android System 3.5/3.9 displays a frame and reloads its save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('System 3.5 - ');
      addTearDown(() => game.delete(recursive: true));
      await writeSystem35Fixture(game);
      await _expectRoute(game, 'xsystem35', 'system35-scenario-ald');

      final play = await _importGame(tester, game);
      await _playGame(tester, play, 640 / 480);
      await binding.convertFlutterSurfaceToImage();
      await _expectGameColor(tester, binding, 'system35-initial', _green);

      await tester.tap(find.byTooltip('Show game controls'));
      final enter = find.byTooltip('Enter');
      await _waitFor(tester, enter.hitTestable());
      final key = await tester.startGesture(tester.getCenter(enter));
      await tester.pump(const Duration(milliseconds: 100));
      await key.up();
      await _expectGameColor(tester, binding, 'system35-after-key', _red);
      final saves = Directory('${game.path}/savedata/xsystem35');
      final slot = await _savedSlot(
        saves,
        (file) => file.path.toLowerCase().endsWith('.asd'),
      );
      final savedBytes = await slot.readAsBytes();
      expect(savedBytes, isNotEmpty);
      await _exit(tester);

      await _playGame(tester, play, 640 / 480);
      await _expectGameColor(tester, binding, 'system35-reopened', _red);
      expect(await slot.readAsBytes(), savedBytes);
      await _exit(tester);
    },
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Android System 4 renders and answers its scoped checkpoint dialogs',
    (tester) async {
      expect(
        system4FrameSmoke,
        isTrue,
        reason: 'Enable the System 4 frame fixture.',
      );
      await exerciseSystem4Playback(
        tester,
        verifyFrame: () async {
          final dialog = tester.element(find.text('Checkpoint saved'));
          final barrier = ModalRoute.of(dialog)?.barrierColor;
          final color = Color.alphaBlend(
            barrier ?? Colors.transparent,
            const Color.fromARGB(255, 35, 62, 86),
          ).toARGB32();
          final expectedRed = (color >> 16) & 255;
          final expectedGreen = (color >> 8) & 255;
          final expectedBlue = color & 255;
          await binding.convertFlutterSurfaceToImage();
          await _expectGameColor(
            tester,
            binding,
            'system4-checkpoint-frame',
            (r, g, b) =>
                (r - expectedRed).abs() <= 4 &&
                (g - expectedGreen).abs() <= 4 &&
                (b - expectedBlue).abs() <= 4,
            ink: 100,
          );
        },
      );
    },
    skip:
        !Platform.isAndroid ||
        !const bool.fromEnvironment('AETHER_EXPECT_XSYSTEM4'),
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Android SystemNNN plays its startup movie and reloads a PC save',
    (tester) async {
      await exerciseSystemNnnPlayback(
        tester,
        verifyPausedMovie: () async {
          await binding.convertFlutterSurfaceToImage();
          await _expectGameColor(
            tester,
            binding,
            'systemnnn-startup-movie',
            (r, g, b) =>
                r >= 34 && r <= 86 && (r - g).abs() <= 2 && (r - b).abs() <= 2,
          );
        },
      );
    },
    skip:
        !Platform.isAndroid ||
        !const bool.fromEnvironment('AETHER_EXPECT_SYSTEMNNN'),
    timeout: const Timeout(Duration(minutes: 2)),
  );

  const n2SaveScript = String.fromEnvironment('AETHER_N2SYSTEM_SAVE_SCRIPT');
  testWidgets(
    'Android N2System renders Vulkan frames and reopens an NSS save',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('N2System - ');
      addTearDown(() => game.delete(recursive: true));
      final scripts = await Directory('${game.path}/nss').create();
      await File(
        '${scripts.path}/boot.nss',
      ).writeAsBytes(base64Decode(n2SaveScript));
      await File('${game.path}/aether-n2system.json').writeAsString(
        jsonEncode({
          'product.name': 'Android NSS fixture',
          'designResolution': '320x180',
          'dev.useUtf8': true,
        }),
      );
      await _expectRoute(game, 'n2system', 'n2system-profile-or-npa');

      final play = await _importGame(tester, game);
      final texture = await _playGame(tester, play, 320 / 180);
      await binding.convertFlutterSurfaceToImage();
      await _expectGameColor(tester, binding, 'n2system-initial', (r, g, b) {
        return r < 20 && g < 20 && b > 240;
      });

      final touch = await tester.startGesture(tester.getCenter(texture));
      await tester.pump(const Duration(milliseconds: 100));
      await touch.up();
      await _expectGameColor(tester, binding, 'n2system-after-touch', _red);
      final slot = await _savedSlot(
        Directory('${game.path}/savedata/AetherN2System'),
        (file) => file.path.endsWith('/0001/0001.sav'),
      );
      final saved = await slot.readAsBytes();
      expect(ascii.decode(saved.take(8).toList()), 'AN2SSAV1');

      await _exit(tester);
      await _playGame(tester, play, 320 / 180);
      await _expectGameColor(tester, binding, 'n2system-reopened', _red);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await _expectGameColor(tester, binding, 'n2system-after-enter', (
        r,
        g,
        b,
      ) {
        return r < 20 && (g - 128).abs() < 20 && b < 20;
      });
      expect(await slot.readAsBytes(), saved);
      await _exit(tester);
    },
    skip: !Platform.isAndroid || n2SaveScript.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  const entisGls = String.fromEnvironment('AETHER_EXPECT_ENTISGLS');
  testWidgets(
    'Android EntisGLS saves and reloads a Witch scene from the library',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('EntisGLS - ');
      addTearDown(() => game.delete(recursive: true));
      await writeEntisGlsFixture(game);
      final saves = await Directory('${game.path}/savedata').create();
      final existing = await File(
        '${saves.path}/existing.dat',
      ).writeAsString('preexisting data');
      final slot = File('${saves.path}/witch-slot-0.json');
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        contains('entisgls'),
      );
      final route = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(route, containsPair('runtime', 'entisgls'));
      expect(route, containsPair('canPlay', true));

      final play = await _importGame(tester, game);
      final texture = await _playGame(tester, play, 320 / 180);
      await binding.convertFlutterSurfaceToImage();

      Future<void> tap(int x, int y) async {
        final bounds = tester.getRect(texture);
        final position = Offset(
          bounds.left + x * bounds.width / 320,
          bounds.top + y * bounds.height / 180,
        );
        final touch = await tester.startGesture(position);
        await tester.pump(const Duration(milliseconds: 100));
        await touch.up();
      }

      Future<void> color(String state, int red, int green, int blue) =>
          _expectGameColor(tester, binding, 'entisgls-$state', (r, g, b) {
            return (r - red).abs() < 20 &&
                (g - green).abs() < 20 &&
                (b - blue).abs() < 20;
          });

      await color('title', 208, 64, 32);
      await tap(64, 146);
      await color('first-line', 255, 255, 255);
      await _expectGameColor(tester, binding, 'entisgls-dialogue', (r, g, b) {
        return r < 75 && g > 125 && g < 195 && b > 195;
      }, ink: 15);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await color('second-line', 0, 0, 0);
      await tap(256, 146);
      await color('save-menu', 48, 80, 192);
      await tap(160, 90);
      final watch = Stopwatch()..start();
      while (!await slot.exists() && watch.elapsed.inSeconds < 10) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final saved = await slot.readAsString();
      final saveState = jsonDecode(saved) as Map<String, dynamic>;
      expect(saveState, containsPair('format', 'aether-witch-1'));
      expect(saveState['message'], containsPair('text', 'Saved fixture line'));

      await _exit(tester);
      await _playGame(tester, play, 320 / 180);
      await color('reopened-title', 208, 64, 32);
      await tap(256, 146);
      await color('load-menu', 48, 160, 192);
      await tap(160, 90);
      await color('load-confirm', 224, 160, 32);
      await tap(160, 90);
      await color('restored-line', 0, 0, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await color('next-line', 255, 255, 255);
      expect(await slot.readAsString(), saved);
      expect(await existing.readAsString(), 'preexisting data');
      await _exit(tester);
    },
    skip: !Platform.isAndroid || entisGls != 'true',
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Android EntisGLS opt-out preserves the existing game route',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('EntisGLS off - ');
      addTearDown(() => game.delete(recursive: true));
      await writeEntisGlsFixture(game);
      expect(
        await runtimeChannel.invokeListMethod<String>('nativeSessions'),
        isNot(contains('entisgls')),
      );
      final route = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        {'path': game.path},
      );
      expect(route, containsPair('runtime', 'kirikiri'));
      expect(route, containsPair('canPlay', false));
      expect(route, containsPair('routeReason', 'native_session_unavailable'));
      final play = await _importGame(tester, game);
      await _waitFor(tester, play.hitTestable());
      final entry = (await ShellData.load()).games.single;
      expect(entry.runtime, 'kirikiri');
      expect(find.byType(Texture), findsNothing);
    },
    skip: !Platform.isAndroid || entisGls != 'false',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _expectRoute(Directory game, String runtime, String signal) async {
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains(runtime),
  );
  final route = await runtimeChannel.invokeMapMethod<String, Object?>(
    'inspect',
    {'path': game.path},
  );
  expect(route, containsPair('runtime', runtime));
  expect(route, containsPair('canPlay', true));
  expect(route, containsPair('metadataSignals', [signal]));
}

Future<Finder> _importGame(WidgetTester tester, Directory game) async {
  final savedShell = await ShellData.load();
  addTearDown(savedShell.save);
  addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => game.path));
  final import = find.byWidgetPredicate(
    (widget) =>
        widget is AstryxButton &&
        widget.key == const Key('import-game') &&
        widget.onPressed != null,
  );
  await _waitFor(tester, import.hitTestable());
  await tester.tap(import);
  return find.byKey(ValueKey('play-${game.path}'));
}

Future<Finder> _playGame(WidgetTester tester, Finder play, double ratio) async {
  await _waitFor(tester, play.hitTestable());
  await tester.tap(play);
  final texture = find.byType(Texture);
  await _waitFor(tester, texture);
  expect(tester.getSize(texture).aspectRatio, closeTo(ratio, 0.001));
  return texture;
}

Future<File> _savedSlot(Directory root, bool Function(File) matches) async {
  final slots = await root
      .list(recursive: true)
      .where((file) => file is File && matches(file))
      .cast<File>()
      .toList();
  return slots.single;
}

bool _red(int r, int g, int b) => r > 160 && g < 60 && b < 60;
bool _green(int r, int g, int b) => r < 60 && g > 160 && b < 60;
bool _white(int r, int g, int b) => r > 240 && g > 240 && b > 240;
bool _black(int r, int g, int b) => r < 20 && g < 20 && b < 20;

Future<void> _exit(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('exit-game')));
  final confirm = find.byKey(const Key('confirm-exit'));
  await _waitFor(tester, confirm.hitTestable());
  await tester.tap(confirm);
  final watch = Stopwatch()..start();
  while (find.byType(Texture).evaluate().isNotEmpty &&
      watch.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.byType(Texture), findsNothing);
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final watch = Stopwatch()..start();
  while (finder.evaluate().isEmpty &&
      watch.elapsed < const Duration(seconds: 35)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(finder, findsOneWidget);
}

Future<void> _expectGameColor(
  WidgetTester tester,
  IntegrationTestWidgetsFlutterBinding binding,
  String name,
  bool Function(int, int, int) matches, {
  int? ink,
  Offset? gamePosition,
}) async {
  final watch = Stopwatch()..start();
  List<int> color = [];
  while (watch.elapsed < const Duration(seconds: 5)) {
    await tester.pump(const Duration(milliseconds: 50));
    final screenshot = await binding.takeScreenshot(name);
    final codec = await ui.instantiateImageCodec(
      Uint8List.fromList(screenshot),
    );
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    final pixels = (await image.toByteData())!;
    final area = tester.getRect(find.byType(Texture));
    final logicalSize = tester.view.physicalSize / tester.view.devicePixelRatio;
    final scaleX = image.width / logicalSize.width;
    final scaleY = image.height / logicalSize.height;
    final width = image.width;
    final sample = gamePosition == null
        ? Offset(image.width / 2, image.height / 2)
        : Offset(
            (area.left + area.width * gamePosition.dx) * scaleX,
            (area.top + area.height * gamePosition.dy) * scaleY,
          );
    final pixel = (sample.dy.floor() * width + sample.dx.floor()) * 4;
    image.dispose();
    color = List.generate(3, (index) => pixels.getUint8(pixel + index));
    if (ink == null) {
      if (matches(color[0], color[1], color[2])) return;
      continue;
    }
    var colored = 0;
    for (
      var y = (area.top * scaleY).ceil();
      y < (area.bottom * scaleY).floor();
      y += 2
    ) {
      for (
        var x = (area.left * scaleX).ceil();
        x < (area.right * scaleX).floor();
        x += 2
      ) {
        final at = (y * width + x) * 4;
        if (matches(
              pixels.getUint8(at),
              pixels.getUint8(at + 1),
              pixels.getUint8(at + 2),
            ) &&
            ++colored >= ink) {
          return;
        }
      }
    }
  }
  fail('$name rendered RGB $color');
}
