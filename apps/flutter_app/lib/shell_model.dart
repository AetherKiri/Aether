import 'dart:convert';
import 'dart:ui' show FilterQuality;

import 'package:flutter/services.dart';

const runtimeChannel = MethodChannel('aether/runtime_player');
const saveSyncChannel = MethodChannel('aether/save_sync');

typedef Appearance = ({bool dark, bool backgroundEffects, String language});

const defaultAppearance = (dark: false, backgroundEffects: true, language: '');

enum GameScaling {
  linear(FilterQuality.low),
  nearest(FilterQuality.none);

  const GameScaling(this.filter);

  final FilterQuality filter;
}

typedef PlaybackPreferences = ({
  GameScaling scaling,
  bool touchControls,
  double keyboardOpacity,
});

const defaultPlaybackPreferences = (
  scaling: GameScaling.linear,
  touchControls: true,
  keyboardOpacity: 1.0,
);

enum GameControlLayout { standard, directions, actions }

typedef GamePlaybackOverrides = ({
  GameScaling? scaling,
  bool? touchControls,
  double? keyboardOpacity,
  GameControlLayout? controlLayout,
});

const emptyGamePlayback = (
  scaling: null,
  touchControls: null,
  keyboardOpacity: null,
  controlLayout: null,
);

extension GamePlaybackSettings on GamePlaybackOverrides {
  PlaybackPreferences resolve(PlaybackPreferences app) => (
    scaling: scaling ?? app.scaling,
    touchControls: touchControls ?? app.touchControls,
    keyboardOpacity: keyboardOpacity ?? app.keyboardOpacity,
  );

  Map<String, Object> toJson() => {
    'scaling': ?scaling?.name,
    'touchControls': ?touchControls,
    'keyboardOpacity': ?keyboardOpacity,
    'controlLayout': ?controlLayout?.name,
  };
}

GamePlaybackOverrides _readGamePlayback(Object? data) {
  if (data is! Map) return emptyGamePlayback;
  return (
    scaling: GameScaling.values
        .where((value) => value.name == data['scaling'])
        .firstOrNull,
    touchControls: data['touchControls'] is bool
        ? data['touchControls'] as bool
        : null,
    keyboardOpacity: switch (data['keyboardOpacity']) {
      final num value when value.isFinite => value.toDouble().clamp(0.2, 1.0),
      _ => null,
    },
    controlLayout: GameControlLayout.values
        .where((value) => value.name == data['controlLayout'])
        .firstOrNull,
  );
}

typedef ShellPreferences = ({
  Appearance appearance,
  PlaybackPreferences playback,
});

String runtimeDisplayName(String runtime) => switch (runtime) {
  'artemis' => 'Artemis',
  'catsystem2' => 'CatSystem2',
  'escude' => 'Escu:de / ACPX',
  'onscripter' => 'ONScripterYuri',
  'system3' => 'AliceSoft System 1–3',
  'systemc' => 'SystemC',
  'yuris' => 'YU-RIS',
  'xsystem35' => 'AliceSoft System 3.5/3.9',
  'tyranoscript' => 'TyranoScript',
  'majiro' => 'Majiro',
  'renpy' => 'Ren’Py',
  _ => runtime,
};

class GameEntry {
  const GameEntry({
    required this.path,
    required this.title,
    required this.runtime,
    this.bookmark,
    this.launchFile,
    this.lastSaveBackup,
    this.metadataSignals = const [],
    this.lastPlayed = 0,
    this.playDurationSeconds = 0,
    this.playback = emptyGamePlayback,
  });

  final String path;
  final String title;
  final String runtime;
  final String? bookmark;
  final String? launchFile;
  final String? lastSaveBackup;
  final List<String> metadataSignals;
  final int lastPlayed;
  final int playDurationSeconds;
  final GamePlaybackOverrides playback;

  String get engineLabel => runtimeDisplayName(runtime);

  Map<String, String> get folder => {'path': path, 'bookmark': ?bookmark};
  Map<String, String> get launchArguments => {
    ...folder,
    'launchFile': ?launchFile,
  };

  Map<String, Object> toJson() => {
    ...launchArguments,
    'title': title,
    'runtime': runtime,
    'lastSaveBackup': ?lastSaveBackup,
    if (metadataSignals.isNotEmpty) 'metadataSignals': metadataSignals,
    'lastPlayed': lastPlayed,
    if (playDurationSeconds > 0) 'playDurationSeconds': playDurationSeconds,
    if (playback != emptyGamePlayback) 'playback': playback.toJson(),
  };

  GameEntry played() =>
      copyWith(lastPlayed: DateTime.now().millisecondsSinceEpoch);

  GameEntry copyWith({
    String? title,
    int? lastPlayed,
    int? playDurationSeconds,
    String? launchFile,
    String? lastSaveBackup,
    GamePlaybackOverrides? playback,
  }) => GameEntry(
    path: path,
    title: title ?? this.title,
    runtime: runtime,
    bookmark: bookmark,
    launchFile: launchFile ?? this.launchFile,
    lastSaveBackup: lastSaveBackup ?? this.lastSaveBackup,
    metadataSignals: metadataSignals,
    lastPlayed: lastPlayed ?? this.lastPlayed,
    playDurationSeconds: playDurationSeconds ?? this.playDurationSeconds,
    playback: playback ?? this.playback,
  );

  static GameEntry? fromJson(Object? value) {
    if (value case {
      'path': final String path,
      'title': final String title,
      'runtime': final String runtime,
    }) {
      return GameEntry(
        path: path,
        title: title,
        runtime: runtime,
        bookmark: switch (value['bookmark']) {
          final String bookmark => bookmark,
          _ => null,
        },
        launchFile: switch (value['launchFile']) {
          final String path => path,
          _ => null,
        },
        lastSaveBackup: switch (value['lastSaveBackup']) {
          final String id => id,
          _ => null,
        },
        metadataSignals: switch (value['metadataSignals']) {
          final List<Object?> signals => signals.whereType<String>().toList(),
          _ => const [],
        },
        lastPlayed: switch (value['lastPlayed']) {
          final int lastPlayed => lastPlayed,
          _ => 0,
        },
        playDurationSeconds: switch (value['playDurationSeconds']) {
          final int seconds when seconds > 0 => seconds,
          _ => 0,
        },
        playback: _readGamePlayback(value['playback']),
      );
    }
    return null;
  }
}

class ShellData {
  const ShellData({
    this.appearance = defaultAppearance,
    this.playback = defaultPlaybackPreferences,
    this.cards = true,
    this.games = const [],
  });

  final Appearance appearance;
  final PlaybackPreferences playback;
  final bool cards;
  final List<GameEntry> games;
  ShellPreferences get preferences =>
      (appearance: appearance, playback: playback);

  ShellData copyWith({
    ShellPreferences? preferences,
    bool? cards,
    List<GameEntry>? games,
  }) => ShellData(
    appearance: preferences?.appearance ?? appearance,
    playback: preferences?.playback ?? playback,
    cards: cards ?? this.cards,
    games: games ?? this.games,
  );

  static Future<ShellData> load() async {
    final raw = await runtimeChannel.invokeMethod<String>('loadShell');
    if (raw == null) return const ShellData();
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Expected an Astryx shell settings object.');
    }
    final games = data['games'];
    return ShellData(
      appearance: (
        dark: data['dark'] == true,
        backgroundEffects: data['backgroundEffects'] != false,
        language: switch (data['language']) {
          'zh' => 'zh',
          'en' => 'en',
          _ => '',
        },
      ),
      playback: (
        scaling: data['gameScaling'] == 'nearest'
            ? GameScaling.nearest
            : GameScaling.linear,
        touchControls: data['touchControls'] != false,
        keyboardOpacity: switch (data['keyboardOpacity']) {
          final num opacity when opacity.isFinite => opacity.toDouble().clamp(
            0.2,
            1.0,
          ),
          _ => defaultPlaybackPreferences.keyboardOpacity,
        },
      ),
      cards: data['cards'] != false,
      games: games is List
          ? games.map(GameEntry.fromJson).nonNulls.toList()
          : const [],
    );
  }

  Future<void> save() => runtimeChannel.invokeMethod<void>(
    'saveShell',
    jsonEncode({
      'dark': appearance.dark,
      'backgroundEffects': appearance.backgroundEffects,
      'language': appearance.language,
      'gameScaling': playback.scaling.name,
      'touchControls': playback.touchControls,
      'keyboardOpacity': playback.keyboardOpacity,
      'cards': cards,
      'games': games.map((game) => game.toJson()).toList(),
    }),
  );
}
