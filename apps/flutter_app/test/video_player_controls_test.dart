import 'dart:async';

import 'package:aether_player/video_player_page.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Player {
  int position = 4000;
  int duration = 30000;
  bool paused = false;
  bool seekable = true;
  bool ended = false;
  bool closed = false;
  int subtitle = 0;
  bool delaySeek = false;
  double? rate;
  bool delayRate = false;
  bool rejectRate = false;
  int polls = 0;
  final rates = <double>[];
  final rateReplies = <Completer<Object?>>[];
  final seeks = <int>[];
  final replies = <Completer<Object?>>[];

  Map<String, Object?> get snapshot => {
    'textureId': 12,
    'width': 64,
    'height': 48,
    'position': position,
    'duration': duration,
    'seekable': seekable,
    'paused': paused,
    if (rate != null) 'rate': rate,
    'ended': ended,
    'subtitleTrack': subtitle,
    'subtitleTracks': [
      {'id': 1, 'name': 'English', 'embedded': true},
    ],
    'caption': 'Scene caption',
  };

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments;
    switch (call.method) {
      case 'seekVideo':
        position = (args as Map)['position'] as int;
        seeks.add(position);
        if (delaySeek) {
          final reply = Completer<Object?>();
          replies.add(reply);
          return reply.future;
        }
      case 'setVideoRate':
        final arguments = args as Map;
        expect(arguments['textureId'], 12);
        final requested = arguments['rate'] as double;
        rates.add(requested);
        if (rejectRate) throw PlatformException(code: 'rate_unsupported');
        rate = requested;
        if (delayRate) {
          final reply = Completer<Object?>();
          rateReplies.add(reply);
          return reply.future;
        }
      case 'pauseVideo':
        paused = (args as Map)['paused'] as bool;
      case 'selectVideoSubtitle':
        subtitle = (args as Map)['track'] as int;
      case 'closeVideo':
        closed = true;
        return null;
      case 'videoState':
        polls++;
      case 'openVideo':
      case 'videoForeground':
        break;
      default:
        fail('Unexpected call ${call.method}');
    }
    return snapshot;
  }

  Future<void> open(WidgetTester tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(videoChannel, handle);
    addTearDown(() => messenger.setMockMethodCallHandler(videoChannel, null));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const VideoPlayerPage(
                    title: 'Movie',
                    location: {'source': 'test', 'relative': 'clip.mp4'},
                  ),
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> exit(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  }
}

void main() {
  testWidgets(
    'speed menu uses the native capability and honors the latest selection',
    (tester) async {
      final player = _Player()
        ..rate = 1.0
        ..delayRate = true;
      await player.open(tester);
      final menu = find.byTooltip('Playback speed');
      Future<void> select(double value) async {
        final item = find.byWidgetPredicate(
          (widget) =>
              widget is CheckedPopupMenuItem<double> && widget.value == value,
        );
        await tester.tapAt(tester.getCenter(item));
        await tester.pumpAndSettle();
      }

      await tester.tap(menu);
      await tester.pumpAndSettle();
      final items = tester.widgetList<CheckedPopupMenuItem<double>>(
        find.byType(CheckedPopupMenuItem<double>),
      );
      expect(items.map((item) => item.value), [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]);
      expect(items.singleWhere((item) => item.checked).value, 1.0);
      await tester.pump(const Duration(seconds: 4));
      expect(find.byType(Slider), findsOneWidget);
      await select(2.0);
      expect(find.text('2×'), findsOneWidget);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await select(0.5);
      expect(player.rates, [2.0, 0.5]);
      expect(find.text('0.5×'), findsOneWidget);
      player.rateReplies.last.complete(player.snapshot);
      await tester.pump();
      player.rateReplies.first.complete({...player.snapshot, 'rate': 2.0});
      await tester.pump();
      expect(find.text('0.5×'), findsOneWidget);
      await player.exit(tester);

      player.rate = 1.0;
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('1×'), findsOneWidget);
      expect(player.rates, [2.0, 0.5]);
      await player.exit(tester);
    },
  );

  testWidgets(
    'a rejected speed rolls back without interrupting playback and can be retried',
    (tester) async {
      final player = _Player()
        ..rate = 0.75
        ..rejectRate = true;
      await player.open(tester);
      Future<void> choose(double rate) async {
        await tester.tap(find.byTooltip('Playback speed'));
        await tester.pumpAndSettle();
        final item = find.byWidgetPredicate(
          (widget) =>
              widget is CheckedPopupMenuItem<double> && widget.value == rate,
        );
        await tester.tapAt(tester.getCenter(item));
        await tester.pumpAndSettle();
      }

      await choose(1.5);
      expect(find.byType(Texture), findsOneWidget);
      expect(find.text('0.75×'), findsOneWidget);
      expect(find.text('Could not change playback speed.'), findsOneWidget);
      final polls = player.polls;
      await tester.pump(const Duration(milliseconds: 250));
      expect(player.polls, greaterThan(polls));
      expect(player.closed, isFalse);
      player.rejectRate = false;
      await choose(1.5);
      expect(find.text('1.5×'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      player.delayRate = true;
      await choose(2.0);
      await choose(1.25);
      player.rateReplies.last.complete(player.snapshot);
      await tester.pump();
      player.rateReplies.first.completeError(
        PlatformException(code: 'rate_unsupported'),
      );
      await tester.pump();
      expect(find.text('1.25×'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(player.rates, [1.5, 1.5, 2.0, 1.25]);
      await player.exit(tester);
    },
  );

  testWidgets(
    'older hosts hide speed; touch seeks clamp and honor nonseekable clips',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final player = _Player();
      await player.open(tester);
      expect(find.byTooltip('Playback speed'), findsNothing);
      final back = find.byTooltip('Back 10 seconds');
      final forward = find.byTooltip('Forward 10 seconds');
      await tester.tap(back);
      await tester.pump();
      await tester.tap(forward);
      await tester.pump();
      expect(player.seeks, [0, 10000]);
      player.seekable = false;
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      await tester.tap(forward);
      await tester.tap(back);
      expect(player.seeks, [0, 10000]);
      expect(tester.takeException(), isNull);
      await player.exit(tester);
    },
  );

  testWidgets(
    'surface scrub previews a bounded relative seek and commits once',
    (tester) async {
      final player = _Player();
      await player.open(tester);
      final texture = find.byType(Texture);
      final originalFrame = tester.getRect(texture);
      final center = originalFrame.center;
      final width = tester.getSize(find.byType(Scaffold)).width;
      await tester.pump(const Duration(seconds: 3));
      expect(find.byType(Slider), findsNothing);
      expect(tester.getRect(texture), originalFrame);
      final tap = await tester.startGesture(center);
      await tap.moveBy(const Offset(13, 0));
      await tester.pump();
      expect(find.textContaining(' · '), findsNothing);
      await tap.moveTo(center + Offset(width / 4, 0));
      await tester.pump();
      expect(player.seeks, isEmpty);
      expect(find.byType(Slider), findsOneWidget);
      expect(tester.getRect(texture), originalFrame);
      expect(find.textContaining('+8s'), findsOneWidget);
      await tap.up();
      await tester.pump();
      expect(player.seeks, [11500]);

      final brush = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      await brush.moveBy(Offset(-width * 0.5, 0));
      await brush.up();
      await tester.pump();
      expect(player.seeks, [11500, 0]);

      final vertical = await tester.startGesture(center);
      await vertical.moveBy(const Offset(15, 80));
      await vertical.up();
      await tester.pump();
      expect(player.seeks, [11500, 0]);
      final cancel = await tester.startGesture(center);
      await cancel.moveBy(const Offset(80, 0));
      await cancel.cancel();
      await tester.pump();
      expect(player.seeks, [11500, 0]);
      await player.exit(tester);
    },
  );

  testWidgets(
    'playing controls hide, surface tap toggles, menu and pause keep them visible',
    (tester) async {
      final player = _Player();
      await player.open(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byTooltip('Pause'), findsNothing);
      expect(find.text('Scene caption'), findsOneWidget);
      await tester.tap(find.byType(Texture));
      await tester.pump();
      expect(find.byTooltip('Pause'), findsOneWidget);
      await tester.tap(find.byType(Texture));
      await tester.pump();
      expect(find.byType(Slider), findsNothing);
      final stylus = await tester.createGesture(kind: PointerDeviceKind.stylus);
      await stylus.addPointer(location: const Offset(360, 240));
      await stylus.moveTo(const Offset(380, 240));
      await tester.pump();
      expect(find.byType(Slider), findsNothing);
      await stylus.removePointer();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(380, 240));
      await mouse.moveTo(const Offset(390, 240));
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
      await mouse.removePointer();
      await tester.tap(find.byTooltip('Subtitles'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      expect(find.byType(Slider), findsOneWidget);
      await tester.tapAt(tester.getCenter(find.text('English (embedded)')));
      await tester.pumpAndSettle();
      expect(player.subtitle, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(player.paused, isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(find.byTooltip('Play'), findsOneWidget);
      await player.exit(tester);
    },
  );

  testWidgets(
    'keyboard seeks use the latest requested position even with late acknowledgements',
    (tester) async {
      final player = _Player()..delaySeek = true;
      await player.open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      expect(player.seeks, [14000, 24000, 30000, 20000]);
      player.replies.last.complete(player.snapshot);
      await tester.pump();
      for (var index = 0; index < player.replies.length - 1; index++) {
        player.replies[index].complete({
          ...player.snapshot,
          'position': player.seeks[index],
        });
      }
      await tester.pump();
      expect(find.text('00:20'), findsOneWidget);
      await player.exit(tester);
    },
  );

  testWidgets(
    'player shortcuts remain available after interacting with the slider',
    (tester) async {
      final player = _Player();
      await player.open(tester);
      final slider = find.byType(Slider);
      final focus = tester
          .widgetList<Focus>(
            find.descendant(of: slider, matching: find.byType(Focus)),
          )
          .firstWhere((widget) => widget.focusNode != null);
      focus.focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(player.seeks, [14000]);
      await player.exit(tester);
    },
  );

  testWidgets(
    'background and nonseekable input cannot commit surface gestures',
    (tester) async {
      final player = _Player();
      await player.open(tester);
      final center = tester.getCenter(find.byType(Texture));
      final pointer = await tester.startGesture(center);
      await pointer.moveBy(const Offset(80, 0));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      await pointer.up();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(player.seeks, isEmpty);
      player.seekable = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.dragFrom(center, const Offset(80, 0));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(player.seeks, isEmpty);
      await player.exit(tester);
    },
  );
}
