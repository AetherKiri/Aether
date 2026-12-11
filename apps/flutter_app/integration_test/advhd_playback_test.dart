import 'dart:io';

import 'package:aether_player/astryx.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _fixtures = String.fromEnvironment('AETHER_ADVHD_FIXTURES');
const _fixtureAssets = String.fromEnvironment('AETHER_ADVHD_FIXTURE_ASSETS');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  final enabled =
      (Platform.isMacOS && _fixtures.isNotEmpty) ||
      (Platform.isIOS && _fixtureAssets.isNotEmpty);

  testWidgets(
    'ADVHD saves and reloads through the standalone Flutter player',
    (tester) async {
      final root = await _copyFixture('story');
      final play = await _importGame(tester, root);
      final texture = find.byType(Texture);
      final profile = File('${root.path}/savedata/system.advstate');
      final slot = File('${root.path}/savedata/0-1.advsave');
      expect(await slot.exists(), isFalse);

      await _open(tester, play);
      final bounds = tester.getRect(texture);
      expect(bounds.size.aspectRatio, closeTo(4 / 3, 0.001));
      await tester.tapAt(
        bounds.topLeft + Offset(bounds.width * .09, bounds.height * .45),
      );
      await _waitFor(
        tester,
        () async => await slot.exists() && await slot.length() > 0,
      );
      if (Platform.isMacOS) {
        await _waitFor(
          tester,
          () async =>
              tester.getSize(texture) == tester.getSize(find.byType(Scaffold)),
        );
      }
      expect(await profile.length(), greaterThan(0));
      await _exit(tester, play);

      await _open(tester, play);
      final reopened = tester.getRect(texture);
      await tester.tapAt(reopened.center);
      await tester.pump(const Duration(milliseconds: 150));
      expect(texture, findsOneWidget);
      expect(await slot.length(), greaterThan(0));
      await _exit(tester, play);

      if (Platform.isIOS) {
        final marker = File('${slot.parent.path}/.aether-advhd-migrated');
        expect(await marker.exists(), isFalse);
        final originalSlot = await slot.readAsBytes();
        final godot = Directory.systemTemp.uri.resolve('../Documents/');
        final bank = Directory.fromUri(
          godot.resolve('advhd-${_fixtureGameHash()}/'),
        );
        expect(await bank.exists(), isFalse);
        await bank.create();
        addTearDown(() => bank.delete(recursive: true));
        final original = await File(
          '${bank.path}/0-1.advsave',
        ).writeAsBytes(originalSlot);
        await slot.parent.delete(recursive: true);

        await _open(tester, play);
        expect(await slot.readAsBytes(), orderedEquals(originalSlot));
        expect(await marker.exists(), isTrue);
        expect(await original.readAsBytes(), orderedEquals(originalSlot));
        await _exit(tester, play);
      }
    },
    skip: !enabled,
  );

  testWidgets('ADVHD opens its E-mote model through the standalone provider', (
    tester,
  ) async {
    final root = await _copyFixture('model');
    final play = await _importGame(tester, root);
    await _open(tester, play);
    expect(
      tester.getSize(find.byType(Texture)).aspectRatio,
      closeTo(4 / 3, .001),
    );
    await _exit(tester, play);
  }, skip: !enabled);
}

BigInt _fixtureGameHash() {
  var hash = BigInt.parse('14695981039346656037');
  final prime = BigInt.from(1099511628211);
  for (final byte in 'synthetic'.codeUnits) {
    hash = ((hash ^ BigInt.from(byte)) * prime).toUnsigned(64);
  }
  return hash;
}

Future<Directory> _copyFixture(String name) async {
  final game = await Directory.systemTemp.createTemp('aether-advhd-$name-');
  addTearDown(() => game.delete(recursive: true));
  if (Platform.isIOS) {
    final prefix = '$_fixtureAssets/$name/';
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final files = manifest.listAssets().where(
      (path) => path.startsWith(prefix),
    );
    expect(files, isNotEmpty);
    for (final file in files) {
      final data = await rootBundle.load(file);
      await File('${game.path}/${file.substring(prefix.length)}').writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }
    return game;
  }
  final source = Directory('$_fixtures/$name');
  await for (final entry in source.list()) {
    if (entry is File && !entry.path.endsWith('.log')) {
      await entry.copy('${game.path}/${entry.uri.pathSegments.last}');
    }
  }
  return game;
}

Future<Finder> _importGame(WidgetTester tester, Directory root) async {
  final previous = await ShellData.load();
  addTearDown(previous.save);
  addTearDown(() => runtimeChannel.invokeMethod<void>('close'));
  await const ShellData(
    appearance: (dark: false, backgroundEffects: false, language: 'en'),
  ).save();
  expect(
    await runtimeChannel.invokeListMethod<String>('nativeSessions'),
    contains('advhd'),
  );
  final inspected = await runtimeChannel.invokeMapMethod<String, Object?>(
    'inspect',
    {'path': root.path},
  );
  expect(inspected, containsPair('runtime', 'advhd'));
  expect(inspected, containsPair('canPlay', true));
  await tester.pumpWidget(AetherPlayerApp(chooseFolder: () async => root.path));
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
  return find.byKey(ValueKey('play-${root.path}')).hitTestable();
}

Future<void> _open(WidgetTester tester, Finder play) async {
  await _waitFor(tester, () async => play.evaluate().isNotEmpty);
  await tester.tap(play);
  await _waitFor(
    tester,
    () async => find.byType(Texture).evaluate().isNotEmpty,
  );
}

Future<void> _exit(WidgetTester tester, Finder play) async {
  await tester.tap(find.byKey(const Key('exit-game')));
  final confirm = find.byKey(const Key('confirm-exit')).hitTestable();
  await _waitFor(tester, () async => confirm.evaluate().isNotEmpty);
  await tester.tap(confirm);
  await _waitFor(tester, () async => play.evaluate().isNotEmpty);
  expect(find.byType(Texture), findsNothing);
}

Future<void> _waitFor(
  WidgetTester tester,
  Future<bool> Function() ready,
) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 20)) {
    await tester.pump(const Duration(milliseconds: 40));
    if (await ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  final text = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>();
  fail('ADVHD state did not arrive. Visible text: ${text.join(' / ')}');
}
