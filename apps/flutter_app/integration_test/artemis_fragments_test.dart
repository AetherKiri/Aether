import 'dart:io';
import 'dart:ui' as ui;

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'runtime_frame_fixture.dart';

const _config = '''
[WINDOWS]
WIDTH=320
HEIGHT=180
BOOT=system/first.iet
SAVEPATH=frame-proof
''';

const _story = r'''
[lyshader id="tint" file="effect.frag"]
[lyc id="0" color="ff0000ff" width="320" height="180"]
[lyc id="1" color="ffff0000" width="320" height="180"]
[flip]
[takess]
[savess file="unshaded.png"]
@
[lyprop id="1" shader="tint" shaderconstant="strength" strength="0.25,0.5" shadertexture="noise" noise="0" colormultiply="ff80ffff"]
[flip]
[takess]
[savess file="initial-shader.png"]
@
[lyprop id="1" shaderconstant="strength" strength="0.75,1.0"]
[flip]
[takess]
[savess file="updated-shader.png"]
@
[exit]
''';

const _shader = '''
#version 100
precision mediump float;
uniform sampler2D textureFore;
uniform sampler2D noise;
uniform sampler2D textureMask;
uniform float strength[2];
uniform float alpha;
uniform vec3 colorMultiply;
varying vec2 resultCoord0;
varying vec2 resultCoord1;
void main() {
    vec4 foreground = texture2D(textureFore, resultCoord0);
    vec4 supplied = texture2D(noise, resultCoord1);
    vec4 missing = texture2D(textureMask, resultCoord0);
    gl_FragData[0] = vec4(
        missing.r, foreground.r * strength[1] * colorMultiply.r,
        supplied.b * strength[0], alpha * missing.a);
}
''';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;

  for (final runtime in ['artemis', 'kirikiri']) {
    testWidgets(
      '$runtime import renders an authored Artemis fragment shader',
      (tester) async {
        final game = await Directory.systemTemp.createTemp(
          'aether-artemis-shader-',
        );
        final previous = await ShellData.load();
        addTearDown(() async {
          try {
            await runtimeChannel.invokeMethod<void>('close');
            await previous.save();
          } finally {
            await game.delete(recursive: true);
          }
        });
        await Directory('${game.path}/system').create();
        await File('${game.path}/system.ini').writeAsString(
          runtime == 'artemis' ? '; Artemis shader fixture\n$_config' : _config,
        );
        await File('${game.path}/system/first.iet').writeAsString(_story);
        await File('${game.path}/effect.frag').writeAsString(_shader);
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
        await _wait(tester, import);
        await tester.tap(import);
        final play = find.byKey(ValueKey('play-${game.path}')).hitTestable();
        await _wait(tester, play);
        expect((await ShellData.load()).games.single.runtime, runtime);
        await tester.tap(play);

        final texture = find.byType(Texture);
        final frameDirectory = Directory('${game.path}/frame-proof');
        Future<void> expectFrame(
          String label,
          String file,
          (int, int, int) rgb,
        ) {
          if (Platform.isMacOS) {
            return _expectGameScreenshot(
              tester,
              File('${frameDirectory.path}/$file.png'),
              rgb,
            );
          }
          return expectRuntimeFrameColor(binding, tester, label, rgb);
        }

        await _wait(tester, texture);
        expect(tester.getSize(texture).aspectRatio, closeTo(320 / 180, 0.001));
        await expectFrame('unshaded', 'unshaded', (255, 0, 0));
        await tester.tapAt(tester.getCenter(texture));
        await expectFrame('initial shader', 'initial-shader', (0, 64, 64));
        await tester.tapAt(tester.getCenter(texture));
        await expectFrame('updated shader', 'updated-shader', (0, 128, 191));
        await tester.tapAt(tester.getCenter(texture));
        await _wait(tester, play);
        expect(texture, findsNothing);
        if (Platform.isMacOS) {
          await File('${frameDirectory.path}/unshaded.png').delete();
        }
        await tester.tap(play);
        await _wait(tester, texture);
        await expectFrame('reopened game', 'unshaded', (255, 0, 0));
      },
      skip:
          !(Platform.isMacOS || Platform.isIOS) ||
          !const bool.fromEnvironment('AETHER_EXPECT_ARTEMIS_FRAGMENTS'),
    );
  }
}

Future<void> _wait(WidgetTester tester, Finder finder) async {
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(seconds: 22)) {
    await tester.pump(const Duration(milliseconds: 32));
    if (finder.evaluate().isNotEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for $finder');
}

Future<void> _expectGameScreenshot(
  WidgetTester tester,
  File file,
  (int, int, int) expected,
) async {
  // The macOS integration_test plugin lacks texture screenshot support.
  // Read the built-in Artemis script capture of the composed game frame.
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!await file.exists()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for ${file.path}');
    }
    await tester.pump(const Duration(milliseconds: 32));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  final image = (await codec.getNextFrame()).image;
  try {
    expect((image.width, image.height), (320, 180));
    final pixels = (await image.toByteData())!;
    final center = (image.width * (image.height ~/ 2) + image.width ~/ 2) * 4;
    expect(
      (
        pixels.getUint8(center),
        pixels.getUint8(center + 1),
        pixels.getUint8(center + 2),
      ),
      expected,
      reason: file.path,
    );
  } finally {
    image.dispose();
    codec.dispose();
  }
}
