import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<(int, int, int) Function(Offset)> sampleScreen(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
  String name,
) async {
  await tester.pump();
  final screenshot = await binding.takeScreenshot(name);
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(screenshot));
  final image = (await codec.getNextFrame()).image;
  final bytes = (await image.toByteData())!;
  final width = image.width;
  final dpr = tester.view.devicePixelRatio;
  final scaleX = dpr * width / tester.view.physicalSize.width;
  final scaleY = dpr * image.height / tester.view.physicalSize.height;
  image.dispose();
  codec.dispose();
  return (point) {
    final index =
        ((point.dy * scaleY).round() * width + (point.dx * scaleX).round()) * 4;
    return (
      bytes.getUint8(index),
      bytes.getUint8(index + 1),
      bytes.getUint8(index + 2),
    );
  };
}

Future<void> expectRuntimeFrameColor(
  IntegrationTestWidgetsFlutterBinding binding,
  WidgetTester tester,
  String name,
  (int, int, int) expected,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  late (int, int, int) rgb;
  do {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final sample = await sampleScreen(binding, tester, name);
    rgb = sample(tester.getCenter(find.byType(Texture)));
    if ((rgb.$1 - expected.$1).abs() < 25 &&
        (rgb.$2 - expected.$2).abs() < 25 &&
        (rgb.$3 - expected.$3).abs() < 25) {
      return;
    }
  } while (DateTime.now().isBefore(deadline));
  fail('$name expected RGB $expected, got $rgb.');
}
