import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether_player/shell_model.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'runtime_frame_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'EntisGLS renders an original NOA scene and reopens the game',
    (tester) async {
      final game = await Directory.systemTemp.createTemp('aether-entisgls-');
      addTearDown(() => game.delete(recursive: true));
      await _writeGame(game);
      final save = await Directory('${game.path}/savedata').create();
      final slot = await File(
        '${save.path}/slot.dat',
      ).writeAsString('original');
      final arguments = {'path': game.path};
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        arguments,
      );
      expect(details, containsPair('runtime', 'entisgls'));
      expect(details, containsPair('canPlay', true));

      addTearDown(() async {
        runtimeChannel.setMethodCallHandler(null);
        await runtimeChannel.invokeMethod<void>('close');
      });
      for (var play = 0; play < 2; ++play) {
        final presented = Completer<void>();
        runtimeChannel.setMethodCallHandler((call) async {
          if (call.method == 'frameSize') {
            final frame = call.arguments as Map;
            if (frame['width'] == 320 && frame['height'] == 180) {
              if (!presented.isCompleted) presented.complete();
            }
          } else if (call.method == 'ended' && !presented.isCompleted) {
            presented.completeError(
              StateError('EntisGLS stopped: ${call.arguments}'),
            );
          }
          return null;
        });
        final opened = await runtimeChannel.invokeMapMethod<String, Object?>(
          'open',
          arguments,
        );
        expect(opened?['route'], containsPair('runtime', 'entisgls'));
        expect(opened?['route'], containsPair('host', 'native'));
        final textureId = opened?['textureId'] as int;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 320,
                height: 180,
                child: Texture(textureId: textureId),
              ),
            ),
          ),
        );
        await presented.future.timeout(const Duration(seconds: 20));
        if (Platform.isIOS) {
          await expectRuntimeFrameColor(
            binding,
            tester,
            'entisgls-title-$play',
            (208, 64, 32),
          );
        }

        await runtimeChannel.invokeMethod<void>('setPaused', true);
        await runtimeChannel.invokeMethod<void>('setPaused', false);
        await runtimeChannel.invokeMethod<void>('input', {
          'type': 5,
          'key': 13,
        });
        await runtimeChannel.invokeMethod<void>('input', {
          'type': 6,
          'key': 13,
        });
        await runtimeChannel.invokeMethod<void>('close');
        expect(await slot.readAsString(), 'original');
      }
    },
    skip: !const bool.fromEnvironment('AETHER_EXPECT_ENTISGLS'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _writeGame(Directory game) async {
  await File('${game.path}/entis-launcher.xml').writeAsString(r'''
<?xml version="1.0" encoding="utf-8"?>
<script>
  <archive path="story.noa"/>
  <file path="$(CURRENT)"/>
  <display caption="Aether EntisGLS preview fixture" width="320" height="180"/>
</script>
''');
  await _writeNoa(game, 'story.noa', 'main.srcxml', '''
<?xml version="1.0" encoding="utf-8"?>
<xscript><code><msg text="Hello from the fixture."/></code></xscript>
''');
  await _writeNoa(game, 'title-source.noa', 'system.inf', '''
<?xml version="1.0" encoding="utf-8"?>
<skin><page id="ID_TITLE_PAGE" width="320" height="180">
  <rectangle width="320" height="180" color="0xffd04020"/>
</page></skin>
''');
  await File('${game.path}/aether.lua').writeAsString('''
assert(aether.engine == 'entisgls')
aether.add_file('wm_title.noa', aether.read_file('title-source.noa'))
''');
  await _writeNoa(game, 'wm_window.noa', 'system.inf', '''
<?xml version="1.0" encoding="utf-8"?>
<skin/>
''');
}

// The fixture uses a single UTF-8 named, uncompressed member in each NOA.
Future<void> _writeNoa(
  Directory game,
  String archive,
  String member,
  String xml,
) async {
  final contents = utf8.encode(xml);
  final name = [...utf8.encode(member), 0];
  final indexSize = 44 + name.length;
  final bytes = ByteData(96 + indexSize + contents.length);
  final output = bytes.buffer.asUint8List();
  void text(int offset, List<int> value) => output.setAll(offset, value);
  void u32(int offset, int value) =>
      bytes.setUint32(offset, value, Endian.little);
  void u64(int offset, int value) =>
      bytes.setUint64(offset, value, Endian.little);
  text(0, [69, 110, 116, 105, 115, 26]);
  u32(8, 0x02000400);
  text(64, ascii.encode('DirEntry'));
  u64(72, indexSize);
  u32(80, 1);
  u64(84, contents.length);
  u32(92, 0x01000000);
  u64(100, 16 + indexSize);
  u32(120, name.length);
  text(124, name);
  text(80 + indexSize, ascii.encode('filedata'));
  u64(88 + indexSize, contents.length);
  text(96 + indexSize, contents);
  await File('${game.path}/$archive').writeAsBytes(output);
}
