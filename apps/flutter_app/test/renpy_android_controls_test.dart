import 'dart:async';

import 'package:aether_player/dedicated_player_page.dart';
import 'package:aether_player/shell_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Android RenPy launches with the resolved controls and app locale',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('aether/renpy_player');
      final launches = <Object?>[];
      final afterPlayback = Completer<Object?>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'open') return null;
        launches.add(call.arguments);
        return afterPlayback.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: DedicatedPlayerPage(
            game: const GameEntry(
              path: '/fixture/Launch.exe',
              title: 'RenPy fixture',
              runtime: 'renpy',
              directFile: 'Launch.exe',
              bookmark: 'authorized-parent',
            ),
            onStarted: () {},
            onFinished: (_) {},
            savePlayTime: (_) async => true,
            onPlayTimeSaveFailure: (_) {},
            preferences: (
              scaling: GameScaling.linear,
              outputResolution: GameOutputResolution.original,
              frameEnhancement: FrameEnhancementSettings.off,
              touchControls: false,
              keyboardOpacity: .55,
            ),
            controlLayout: GameControlLayout.actions,
          ),
        ),
      );
      await tester.pump();
      expect(launches, [
        {
          'path': '/fixture',
          'bookmark': 'authorized-parent',
          'touchControls': false,
          'controlLayout': 'actions',
          'keyboardOpacity': .55,
          'chinese': true,
        },
      ]);
      await tester.pumpWidget(const SizedBox());
      afterPlayback.complete(null);
      await tester.pump();
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
