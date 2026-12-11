import 'dart:async';
import 'dart:convert';

import 'package:aether_player/runtime_player.dart';
import 'package:aether_player/shell_model.dart';
import 'package:aether_player/xsystem_modifier_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _asset = 'assets/xsystem_modifiers.json';
const _pollInterval = Duration(milliseconds: 500);

class _ModifierAssetBundle extends CachingAssetBundle {
  _ModifierAssetBundle(this.schema);
  final String schema;

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<String> loadString(String key, {bool cache = true}) => key == _asset
      ? Future.value(schema)
      : rootBundle.loadString(key, cache: cache);
}

class _ModifierHost {
  _ModifierHost(this.state);
  Map<String, Object?> state;
  final requests = <Map<String, Object?>>[];
  Completer<void>? firstLock;

  Future<Object?> call(MethodCall call) async {
    if (call.method != 'xsystemModifier') return null;
    final args = Map<String, Object?>.from(call.arguments as Map);
    requests.add(args);
    switch (args['operation']) {
      case 'open' || 'read':
        return {'ok': true, 'state': state};
      case 'locks':
        if (firstLock case final wait?) {
          firstLock = null;
          await wait.future;
        }
        state = {...state, 'locks': int.parse(args['payload'] as String)};
      case 'action':
        final action = args['payload'] as String;
        if (action.startsWith('{')) {
          final values = jsonDecode(action) as Map;
          if (values['r01Gold'] case final int gold) {
            state = {...state, 'gold': gold};
          }
        }
    }
    return {'ok': true};
  }

  Iterable<Map<String, Object?>> operations(String name) =>
      requests.where((request) => request['operation'] == name);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(runtimeChannel, null));

  Future<AssetBundle> preload(WidgetTester tester) async =>
      _ModifierAssetBundle(
        (await tester.runAsync(() => rootBundle.loadString(_asset)))!,
      );

  Future<void> openDialog(
    WidgetTester tester,
    String runtime,
    _ModifierHost host,
  ) async {
    final bundle = await preload(tester);
    await tester.binding.setSurfaceSize(const Size(850, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    messenger.setMockMethodCallHandler(runtimeChannel, host.call);
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: bundle,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) =>
                      XSystemModifierDialog(session: 11, runtime: runtime),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('the bundled schema covers both original runtimes', (
    tester,
  ) async {
    final data = await tester.runAsync(() => rootBundle.loadString(_asset));
    final profiles = (jsonDecode(data!) as Map)['games'] as List;
    expect(
      profiles.where((game) => game['engine'] == 'xsystem4'),
      hasLength(34),
    );
    expect(
      profiles.where((game) => game['engine'] == 'xsystem35'),
      hasLength(6),
    );
    expect(profiles.map((game) => game['id']).toSet(), hasLength(40));
  });

  testWidgets('serializes successive lock intents and stops reading on close', (
    tester,
  ) async {
    final blocked = Completer<void>();
    final host = _ModifierHost({
      'game': 'rance01',
      'inGame': false,
      'locks': 0,
      'gold': 40,
    })..firstLock = blocked;
    await openDialog(tester, 'xsystem4', host);
    expect(find.text('Modifier · Rance 01'), findsOneWidget);
    expect(find.textContaining('Enter the game'), findsOneWidget);
    Finder actionButton(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    final funds = actionButton('金钱 +1 万');
    await tester.scrollUntilVisible(
      find.text('金钱 +1 万'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<FilledButton>(funds).onPressed, isNull);
    final gallery = actionButton('解锁鉴赏');
    await tester.scrollUntilVisible(
      find.text('解锁鉴赏'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<FilledButton>(gallery).onPressed, isNotNull);

    await tester.scrollUntilVisible(
      find.text('锁定满 HP'),
      -130,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('锁定满 HP'));
    await tester.pump();
    await tester.tap(find.text('敌方 1 HP'));
    await tester.pump();
    expect(host.operations('locks').map((r) => r['payload']), ['1']);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '敌方 1 HP'),
          )
          .value,
      isTrue,
    );
    blocked.complete();
    await tester.pumpAndSettle();
    expect(host.operations('locks').map((r) => r['payload']), ['1', '3']);
    expect(host.operations('locks').map((r) => r['profile']), [
      'rance01',
      'rance01',
    ]);
    expect(host.state['locks'], 3);

    await tester.tap(find.text('Done'));
    await tester.pump();
    expect(host.operations('close').single['session'], 11);
    await tester.pumpAndSettle();
    expect(host.operations('close').single['session'], 11);
    final reads = host.operations('read').length;
    await tester.pump(_pollInterval * 2);
    expect(host.operations('read'), hasLength(reads));
  });

  testWidgets(
    'live polling keeps a numeric draft and only submits changed fields',
    (tester) async {
      final host = _ModifierHost({
        'game': 'rance01',
        'inGame': true,
        'locks': 0,
        'gold': 40,
        'level': 5,
      });
      await openDialog(tester, 'xsystem4', host);
      final resources = find.text('数值与芯片');
      await tester.scrollUntilVisible(
        resources,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(resources);
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('r01Gold'));
      await tester.scrollUntilVisible(
        input,
        75,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<TextField>(input).controller!.text, '40');
      await tester.enterText(input, '2147483648');
      host.state = {...host.state, 'gold': 50};
      await tester.pump(_pollInterval);
      await tester.pump();
      expect(tester.widget<TextField>(input).controller!.text, '2147483648');

      final apply = find.text('Apply changes');
      final list = find.byType(Scrollable).first;
      Future<void> show(Finder target, double delta) async {
        await tester.scrollUntilVisible(
          target.hitTestable(),
          delta,
          scrollable: list,
        );
        await tester.pumpAndSettle();
      }

      await show(apply, 150);
      await tester.tap(apply.hitTestable());
      await tester.pump();
      expect(host.operations('action'), isEmpty);
      await show(input, -100);
      expect(find.text('Enter a 32-bit signed integer.'), findsOneWidget);

      await tester.enterText(input, '77');
      await tester.pumpAndSettle();
      await show(apply, 125);
      await tester.tap(apply.hitTestable());
      await tester.pumpAndSettle();
      expect(
        jsonDecode(host.operations('action').single['payload'] as String),
        {'r01Gold': 77},
      );
      expect(host.state['gold'], 77);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('System 3.5 uses its original string action payload', (
    tester,
  ) async {
    final host = _ModifierHost({
      'game': 'kichikuou',
      'inGame': true,
      'locks': 0,
    });
    await openDialog(tester, 'xsystem35', host);
    await tester.tap(find.text('资金 +1000'));
    await tester.pumpAndSettle();
    expect(host.operations('action').single['payload'], 'kr_gold_add=1000');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'normal player opens the modifier for its actual AliceSoft route',
    (tester) async {
      final bundle = await preload(tester);
      final host = _ModifierHost({
        'game': 'unknown-title',
        'inGame': false,
        'locks': 0,
      });
      messenger.setMockMethodCallHandler(runtimeChannel, (call) {
        if (call.method == 'open') {
          return Future.value({
            'session': 24,
            'textureId': 9,
            'route': {'runtime': 'xsystem35', 'host': 'native'},
          });
        }
        return host.call(call);
      });
      await tester.pumpWidget(
        DefaultAssetBundle(
          bundle: bundle,
          child: MaterialApp(
            home: RuntimePlayerPage(
              game: const GameEntry(
                path: '/test/alice',
                title: 'Alice',
                runtime: 'xsystem35',
              ),
              onStarted: () {},
              onFinished: (_) {},
            ),
          ),
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      final data = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('frameSize', {'width': 640, 'height': 480}),
      );
      await messenger.handlePlatformMessage(runtimeChannel.name, data, (_) {});
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('xsystem-modifier')));
      await tester.pumpAndSettle();
      expect(find.text('This game has no modifier profile.'), findsOneWidget);
      expect(host.operations('open').single['session'], 24);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(host.operations('close').single['session'], 24);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
