import 'dart:convert';
import 'dart:io';

import 'package:aether_player/media_library_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'runtime_frame_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'iOS Flash library restores a movie-scoped SharedObject',
    (tester) async {
      const swf = String.fromEnvironment('AETHER_FLASH_PERSISTENCE_FIXTURE');
      expect(swf, isNotEmpty, reason: 'Pass the generated AVM1 fixture.');
      final root = await Directory.fromUri(
        Directory.systemTemp.uri.resolve('../Documents/Flash/'),
      ).create(recursive: true);
      final folder = await root.createTemp('Flash persistence ');
      addTearDown(() => folder.delete(recursive: true));
      final folderName = folder.uri.pathSegments.reversed.skip(1).first;
      final bytes = base64Decode(swf);
      await File('${folder.path}/Stateful game.swf').writeAsBytes(bytes);
      await File('${folder.path}/Other game.swf').writeAsBytes(bytes);

      int? texture;
      addTearDown(() async {
        if (texture case final id?) {
          await flashChannel.invokeMethod<void>('closeFlash', id);
        }
      });
      Future<void> open(String title) async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        texture = tester.widget<Texture>(find.byType(Texture)).textureId;
      }

      Future<Map<String, Object?>?> state() =>
          flashChannel.invokeMapMethod<String, Object?>('flashState', texture);
      Future<void> close() async {
        await tester.tap(find.byTooltip('Back').last);
        await tester.pumpAndSettle();
        expect(await state(), isNull);
        texture = null;
      }

      Future<void> color(String name, (int, int, int) rgb) =>
          expectRuntimeFrameColor(binding, tester, name, rgb);

      expect(
        await flashChannel.invokeMethod<bool>('playbackAvailable'),
        isTrue,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MediaLibraryPage(
              bottomInset: 0,
              kind: MediaLibraryKind.flash,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(folderName));
      await tester.pumpAndSettle();
      await open('Stateful game');
      expect(await state(), containsPair('width', 160));
      expect(await state(), containsPair('height', 120));
      const blue = (38, 102, 218);
      await color('flash-first-open', blue);
      await tester.tap(find.byTooltip('Pause'));
      await tester.pumpAndSettle();
      expect(await state(), containsPair('paused', true));
      await tester.tap(find.byType(Texture));
      await color('flash-paused', blue);
      await tester.tap(find.byTooltip('Play'));
      await tester.pumpAndSettle();
      expect(await state(), containsPair('paused', false));
      await tester.tap(find.byType(Texture));
      await color('flash-after-input', (32, 185, 80));
      await close();

      final bank = Directory('${folder.path}/savedata/flash');
      expect(
        await bank
            .list(recursive: true)
            .any(
              (entry) =>
                  entry is File &&
                  entry.path.endsWith('/object.sol') &&
                  entry.lengthSync() > 0,
            ),
        isTrue,
      );
      await open('Stateful game');
      await color('flash-restored', (224, 78, 55));
      await close();
      await open('Other game');
      await color('flash-isolated', blue);
      await close();
    },
    skip: !Platform.isIOS,
  );
}
