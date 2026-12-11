import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'runtime_platform.dart';
import 'shell_model.dart';

typedef DiagnosticEvent = ({
  int sequence,
  DateTime time,
  String area,
  String name,
  bool failed,
  Map<String, Object> data,
});

class RuntimeDiagnostics extends ChangeNotifier {
  static const capacity = 240;
  static final _identifier = RegExp(r'^[A-Za-z0-9_.-]{1,80}$');
  final _events = ListQueue<DiagnosticEvent>();
  int _sequence = 0;
  int _discarded = 0;

  Iterable<DiagnosticEvent> get events => _events;
  int get discarded => _discarded;

  void record(
    String area,
    String name, {
    bool failed = false,
    Map<String, Object?> data = const {},
  }) {
    if (_events.length == capacity) {
      _events.removeFirst();
      _discarded++;
    }
    _events.add((
      sequence: ++_sequence,
      time: DateTime.now().toUtc(),
      area: area,
      name: name,
      failed: failed,
      // Only structured values enter the report. Native error messages, paths,
      // bookmarks and user input belong to the operation that owns them.
      data: Map.unmodifiable({
        for (final entry in data.entries)
          if (_safeValue(entry.value)) entry.key: entry.value!,
      }),
    ));
    notifyListeners();
  }

  static bool _safeValue(Object? value) => switch (value) {
    bool() => true,
    num() => value.isFinite,
    String() => _identifier.hasMatch(value),
    _ => false,
  };

  static Map<String, String> route(Object? reply) => {
    if (reply is Map)
      for (final key in const ['runtime', 'host', 'reason'])
        if (reply[key] case final String value when _identifier.hasMatch(value))
          key: value,
  };

  Future<bool> export({
    String? appVersion,
    required List<String> runtimes,
  }) async {
    final report = const JsonEncoder.withIndent('  ').convert({
      'format': 'aether-flutter-diagnostics',
      'version': 1,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'appVersion': ?appVersion,
      'platform': runtimeOperatingSystem,
      'osVersion': runtimeOperatingSystemVersion,
      'runtimes': runtimes.where(_identifier.hasMatch).toList(),
      'discardedEvents': _discarded,
      'events': [
        for (final event in _events)
          {
            'sequence': event.sequence,
            'time': event.time.toIso8601String(),
            'area': event.area,
            'event': event.name,
            'level': event.failed ? 'warning' : 'info',
            'data': event.data,
          },
      ],
    });
    return await runtimeChannel.invokeMethod<bool>(
          'exportDiagnostics',
          report,
        ) ??
        false;
  }
}
