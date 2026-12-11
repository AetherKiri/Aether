import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> exitGame(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('exit-game')));
  final confirm = find.byKey(const Key('confirm-exit')).hitTestable();
  await waitFor(tester, confirm);
  await tester.tap(confirm);
  await waitFor(tester, find.byKey(const Key('import-game')).hitTestable());
}

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  final deadline = Stopwatch()..start();
  while (finder.evaluate().isEmpty && deadline.elapsed.inSeconds < 35) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(finder, findsOneWidget);
}
