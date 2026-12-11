import 'package:aether_player/game_frame_enhancement_editor.dart';
import 'package:aether_player/game_playback_settings.dart';
import 'package:aether_player/main.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _capabilities = FrameEnhancementCapabilities(
  presets: ['chain_soft', 'chain_basic'],
  stages: [
    'anime4k_upscale_s',
    'bicubic',
    'anime4k_restore_soft_s',
    'fsr1_rcas',
    'fxaa',
  ],
);

Finder _control(String name) => find.byKey(Key('enhancement-$name'));

Future<void> _showEditor(
  WidgetTester tester,
  List<FrameEnhancementSettings?> changes, {
  FrameEnhancementSettings? value,
  FrameEnhancementSettings? inherited,
  bool inheritsGameFile = false,
  FrameEnhancementCapabilities capabilities = _capabilities,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: StatefulBuilder(
            builder: (context, setState) => GameFrameEnhancementEditor(
              keyPrefix: 'enhancement',
              value: value,
              inherited: inherited,
              inheritsGameFile: inheritsGameFile,
              capabilities: capabilities,
              onChanged: (updated) {
                changes.add(updated);
                setState(() => value = updated);
              },
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String control, String title) async {
  await _tap(tester, _control(control));
  await _tap(tester, find.text(title).last);
}

void main() {
  testWidgets(
    'Picture and Game Details save enhancement once per edit and pass inheritance to playback',
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      dispatcher.localeTestValue = const Locale('en');
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      addTearDown(dispatcher.clearLocaleTestValue);
      await tester.binding.setSurfaceSize(const Size(402, 874));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final portable = FrameEnhancementSettings(
        kind: FrameEnhancementKind.preset,
        mode: 'chain_basic',
      );
      String? stored;
      var saves = 0;
      Map<Object?, Object?>? launched;
      messenger.setMockMethodCallHandler(runtimeChannel, (call) async {
        switch (call.method) {
          case 'loadShell':
            return stored;
          case 'saveShell':
            stored = call.arguments as String;
            saves++;
            return null;
          case 'nativeSessions':
            return ['onscripter'];
          case 'frameEnhancementCapabilities':
            return {
              'presets': _capabilities.presets,
              'stages': _capabilities.stages,
            };
          case 'gameRenderSettings':
            return {'frameEnhancement': portable.toJson()};
          case 'launchFileOptions':
            return {'canSelect': false};
          case 'open':
            launched = call.arguments as Map<Object?, Object?>;
            return {'textureId': 1, 'session': 1};
          default:
            return null;
        }
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(runtimeChannel, null),
      );
      await const ShellData(
        games: [
          GameEntry(
            path: '/test/enhancement-game',
            title: 'Test game',
            runtime: 'onscripter',
          ),
        ],
      ).save();
      final seeded = saves;

      Future<void> selectKind(String control, String title) async {
        await _tap(tester, find.byKey(Key('$control-frame-enhancement-kind')));
        await _tap(tester, find.text(title).last);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(const AetherPlayerApp());
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const Key('nav-settings')));
      await _tap(tester, find.byKey(const Key('settings-display')));
      await selectKind('default', 'Preset');
      final app = (await ShellData.load()).playback.frameEnhancement;
      expect(app.kind, FrameEnhancementKind.preset);
      expect(app.mode, 'chain_soft');
      expect(saves, seeded + 1);

      await _tap(tester, find.byKey(const Key('nav-games')));
      await _tap(tester, find.byTooltip('Manage game'));
      await _tap(tester, find.text('Game details'));
      await _tap(tester, find.text('Graphics & rendering'));
      expect(
        find.text('Game file · Basic Enhancement (Lowest Load)'),
        findsOneWidget,
      );
      await selectKind('game', 'Off');
      expect(
        (await ShellData.load()).games.single.playback.frameEnhancement?.kind,
        FrameEnhancementKind.off,
      );
      expect(saves, seeded + 2);

      await selectKind('game', 'Inherit');
      expect(
        (await ShellData.load()).games.single.playback.frameEnhancement,
        isNull,
      );
      expect(saves, seeded + 3);
      final start = find.byKey(const Key('game-details-start'));
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pump();
      expect(launched?['frameEnhancement'], isNull);
      expect(launched?['appFrameEnhancement'], app.toJson());
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets('offers supported presets and applies each selection once', (
    tester,
  ) async {
    final changes = <FrameEnhancementSettings?>[];
    await _showEditor(tester, changes, value: FrameEnhancementSettings.off);

    await _choose(tester, 'kind', 'Preset');
    expect(changes.single?.mode, 'chain_soft');
    expect(changes.single?.kind, FrameEnhancementKind.preset);
    final preset = tester.widget<DropdownButton<String>>(_control('preset'));
    expect(preset.items!.map((choice) => choice.value), [
      'chain_soft',
      'chain_basic',
    ]);
    await _choose(tester, 'preset', 'Basic Enhancement (Lowest Load)');
    expect(changes, hasLength(2));
    expect(changes.last?.mode, 'chain_basic');
  });

  testWidgets(
    'inherit and explicit off are distinct, and custom steps can repeat or be empty',
    (tester) async {
      final changes = <FrameEnhancementSettings?>[];
      await _showEditor(
        tester,
        changes,
        inherited: FrameEnhancementSettings(
          kind: FrameEnhancementKind.custom,
          customChain: ['fxaa', 'fxaa'],
        ),
        inheritsGameFile: true,
      );

      expect(find.text('Game file · Custom (2 steps)'), findsOneWidget);
      await _choose(tester, 'kind', 'Off');
      expect(changes.single?.kind, FrameEnhancementKind.off);
      expect(find.text('Game file · Custom (2 steps)'), findsNothing);
      await _choose(tester, 'kind', 'Inherit');
      expect(changes.last, isNull);
      await _choose(tester, 'kind', 'Custom');
      expect(changes.last?.customChain, ['fxaa', 'fxaa']);

      await _choose(tester, 'step-0', 'FSR1 RCAS');
      expect(changes.last?.customChain, ['fsr1_rcas', 'fxaa']);
      await _tap(tester, _control('down-0'));
      expect(changes.last?.customChain, ['fxaa', 'fsr1_rcas']);
      await _tap(tester, _control('remove-0'));
      await _tap(tester, _control('remove-0'));
      expect(changes.last?.kind, FrameEnhancementKind.custom);
      expect(changes.last?.customChain, isEmpty);
      expect(find.text('No algorithms added.'), findsOneWidget);

      await _tap(tester, _control('add'));
      await _tap(tester, _control('add'));
      expect(changes.last?.customChain, [
        'anime4k_upscale_s',
        'anime4k_upscale_s',
      ]);
    },
  );

  testWidgets('an unavailable saved preset stays visible and can be cleared', (
    tester,
  ) async {
    final changes = <FrameEnhancementSettings?>[];
    await _showEditor(
      tester,
      changes,
      value: FrameEnhancementSettings(
        kind: FrameEnhancementKind.preset,
        mode: 'chain_4k_max',
      ),
      capabilities: const FrameEnhancementCapabilities(),
    );

    expect(find.text('Selected enhancement unavailable'), findsOneWidget);
    final preset = tester.widget<DropdownButton<String>>(_control('preset'));
    expect(preset.value, 'chain_4k_max');
    expect(preset.onChanged, isNull);
    await _choose(tester, 'kind', 'Off');
    expect(changes.single?.kind, FrameEnhancementKind.off);
  });

  testWidgets('disables adding past the custom chain limit', (tester) async {
    await _showEditor(
      tester,
      [],
      value: FrameEnhancementSettings(
        kind: FrameEnhancementKind.custom,
        customChain: List.filled(FrameEnhancementSettings.maximumSteps, 'fxaa'),
      ),
    );
    expect(tester.widget<OutlinedButton>(_control('add')).onPressed, isNull);
  });

  testWidgets(
    'changing another game graphic preference preserves the chain',
    (tester) async {
      final enhancement = FrameEnhancementSettings(
        kind: FrameEnhancementKind.custom,
        customChain: ['fxaa', 'fsr1_rcas', 'fxaa'],
      );
      final changes = <GamePlaybackOverrides>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Builder(
                builder: (context) => gameGraphicsSettings(
                  context,
                  (
                    scaling: null,
                    outputResolution: null,
                    frameEnhancement: enhancement,
                    touchControls: null,
                    keyboardOpacity: null,
                    controlLayout: null,
                  ),
                  changes.add,
                  frameEnhancementCapabilities: _capabilities,
                ),
              ),
            ),
          ),
        ),
      );
      await _tap(tester, find.byKey(const Key('game-scaling-filter')));
      await _tap(tester, find.text('Nearest').last);
      expect(changes.single.scaling, GameScaling.nearest);
      expect(changes.single.frameEnhancement, enhancement);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );
}
