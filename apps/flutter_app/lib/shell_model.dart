import 'dart:convert';
import 'dart:ui' show FilterQuality;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'frame_enhancement_settings.dart';

export 'frame_enhancement_settings.dart';

const runtimeChannel = MethodChannel('aether/runtime_player');
const saveSyncChannel = MethodChannel('aether/save_sync');
const gameImportChannel = MethodChannel('aether/game_import');

typedef Appearance = ({bool dark, bool backgroundEffects, String language});

const defaultAppearance = (dark: false, backgroundEffects: true, language: '');

enum GameScaling {
  linear('linear', FilterQuality.low),
  nearest('nearest', FilterQuality.none),
  bicubic('bicubic', FilterQuality.low, usesViewport: true),
  lanczos('lanczos', FilterQuality.low, usesViewport: true),
  metalFxSpatial('metalfx_spatial', FilterQuality.low, usesViewport: true);

  const GameScaling(this.id, this.filter, {this.usesViewport = false});

  final String id;
  final FilterQuality filter;
  final bool usesViewport;

  GameScaling get availableMode =>
      !usesViewport || supportsNativeGameOutputResolution ? this : linear;

  GameScaling get settingsChoice =>
      this == metalFxSpatial ? this : availableMode;

  bool isOffered(GameScaling? selected) => switch (this) {
    metalFxSpatial =>
      selected == this ||
          (!kIsWeb &&
              const {
                TargetPlatform.macOS,
                TargetPlatform.iOS,
              }.contains(defaultTargetPlatform)),
    _ => availableMode == this,
  };

  static GameScaling? fromId(Object? id) =>
      values.where((mode) => mode.id == id).firstOrNull;
}

enum GameOutputResolution {
  original('original'),
  fullHd('1080p'),
  twoK('2k'),
  fourK('4k');

  const GameOutputResolution(this.id);

  final String id;

  static GameOutputResolution? fromId(Object? id) =>
      values.where((mode) => mode.id == id).firstOrNull;
}

bool get supportsNativeGameOutputResolution =>
    !kIsWeb &&
    const {
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }.contains(defaultTargetPlatform);

typedef PlaybackPreferences = ({
  GameScaling scaling,
  GameOutputResolution outputResolution,
  FrameEnhancementSettings frameEnhancement,
  bool touchControls,
  double keyboardOpacity,
});

const defaultPlaybackPreferences = (
  scaling: GameScaling.linear,
  outputResolution: GameOutputResolution.original,
  frameEnhancement: FrameEnhancementSettings.off,
  touchControls: true,
  keyboardOpacity: 1.0,
);

enum GameControlLayout { standard, directions, actions }

typedef GamePlaybackOverrides = ({
  GameScaling? scaling,
  GameOutputResolution? outputResolution,
  FrameEnhancementSettings? frameEnhancement,
  bool? touchControls,
  double? keyboardOpacity,
  GameControlLayout? controlLayout,
});

const emptyGamePlayback = (
  scaling: null,
  outputResolution: null,
  frameEnhancement: null,
  touchControls: null,
  keyboardOpacity: null,
  controlLayout: null,
);

extension GamePlaybackSettings on GamePlaybackOverrides {
  PlaybackPreferences resolve(PlaybackPreferences app) => (
    scaling: scaling ?? app.scaling,
    outputResolution: outputResolution ?? app.outputResolution,
    frameEnhancement: frameEnhancement ?? app.frameEnhancement,
    touchControls: touchControls ?? app.touchControls,
    keyboardOpacity: keyboardOpacity ?? app.keyboardOpacity,
  );

  Map<String, Object> toJson() => {
    'scaling': ?scaling?.id,
    'outputResolution': ?outputResolution?.id,
    'frameEnhancement': ?frameEnhancement?.toJson(),
    'touchControls': ?touchControls,
    'keyboardOpacity': ?keyboardOpacity,
    'controlLayout': ?controlLayout?.name,
  };
}

GamePlaybackOverrides _readGamePlayback(Object? data) {
  if (data is! Map) return emptyGamePlayback;
  return (
    scaling: GameScaling.fromId(data['scaling']),
    outputResolution: GameOutputResolution.fromId(data['outputResolution']),
    frameEnhancement: FrameEnhancementSettings.fromJson(
      data['frameEnhancement'],
    ),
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

enum KiriKiriPluginLoadMode {
  core('krkrsdl3'),
  full('aether_all');

  const KiriKiriPluginLoadMode(this.id);

  final String id;

  static KiriKiriPluginLoadMode fromId(Object? id) =>
      values.where((mode) => mode.id == id).firstOrNull ?? core;
}

bool get supportsKiriKiriPluginLoadMode =>
    !kIsWeb &&
    const {
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.linux,
    }.contains(defaultTargetPlatform);

typedef ShellPreferences = ({
  Appearance appearance,
  PlaybackPreferences playback,
  KiriKiriPluginLoadMode pluginLoadMode,
});

String runtimeDisplayName(String runtime) => switch (runtime) {
  'artemis' => 'Artemis',
  'avg32' => 'AVG32',
  'catsystem2' => 'CatSystem2',
  'nexas' => 'NeXAS',
  'escude' => 'Escu:de / ACPX',
  'onscripter' => 'ONScripterYuri',
  'qlie' => 'QLIE',
  'system3' => 'AliceSoft System 1–3',
  'systemc' => 'SystemC',
  'yuris' => 'YU-RIS',
  'xsystem35' => 'AliceSoft System 3.5/3.9',
  'tyranoscript' => 'TyranoScript',
  'majiro' => 'Majiro',
  'renpy' => 'Ren’Py',
  'reallive' => 'RealLive',
  'uk2' => 'UK2',
  _ => runtime,
};

/// An empty path selects startup.s. A null result is an invalid archive path.
String? normalizeQlieStartupScript(String value) {
  final path = value.trim().replaceAll('\\', '/');
  if (path.isEmpty) return '';
  if (path.contains(':') ||
      path.contains('\u0000') ||
      path
          .split('/')
          .any((part) => part.isEmpty || part == '.' || part == '..')) {
    return null;
  }
  return path;
}

class GameEntry {
  const GameEntry({
    required this.path,
    required this.title,
    required this.runtime,
    this.bookmark,
    this.launchFile,
    this.startupScript = '',
    this.directFile,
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
  final String startupScript;
  // A direct card stores the file path with the containing folder's grant.
  final String? directFile;
  final String? lastSaveBackup;
  final List<String> metadataSignals;
  final int lastPlayed;
  final int playDurationSeconds;
  final GamePlaybackOverrides playback;

  String get engineLabel => runtimeDisplayName(runtime);

  Map<String, String> get folder => {
    'path': path,
    'bookmark': ?bookmark,
    'directFile': ?directFile,
  };
  Map<String, String> get launchArguments => {
    ...folder,
    if (directFile == null) ...{
      if (runtime != 'qlie') 'launchFile': ?launchFile,
      if (startupScript.isNotEmpty) 'startupScript': startupScript,
    },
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
    String? runtime,
    String? bookmark,
    int? lastPlayed,
    int? playDurationSeconds,
    String? launchFile,
    String? startupScript,
    String? directFile,
    String? lastSaveBackup,
    GamePlaybackOverrides? playback,
  }) => GameEntry(
    path: path,
    title: title ?? this.title,
    runtime: runtime ?? this.runtime,
    bookmark: bookmark ?? this.bookmark,
    launchFile: launchFile ?? this.launchFile,
    startupScript: startupScript ?? this.startupScript,
    directFile: directFile ?? this.directFile,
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
        startupScript: switch (value['startupScript']) {
          final String script => normalizeQlieStartupScript(script) ?? '',
          _ => '',
        },
        directFile: switch (value['directFile']) {
          final String file when file.isNotEmpty => file,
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
    this.pluginLoadMode = KiriKiriPluginLoadMode.core,
    this.cards = true,
    this.games = const [],
  });

  final Appearance appearance;
  final PlaybackPreferences playback;
  final KiriKiriPluginLoadMode pluginLoadMode;
  final bool cards;
  final List<GameEntry> games;
  ShellPreferences get preferences => (
    appearance: appearance,
    playback: playback,
    pluginLoadMode: pluginLoadMode,
  );

  ShellData copyWith({
    ShellPreferences? preferences,
    bool? cards,
    List<GameEntry>? games,
  }) => ShellData(
    appearance: preferences?.appearance ?? appearance,
    playback: preferences?.playback ?? playback,
    pluginLoadMode: preferences?.pluginLoadMode ?? pluginLoadMode,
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
        scaling:
            GameScaling.fromId(data['gameScaling']) ??
            defaultPlaybackPreferences.scaling,
        outputResolution:
            GameOutputResolution.fromId(data['gameOutputResolution']) ??
            defaultPlaybackPreferences.outputResolution,
        frameEnhancement:
            FrameEnhancementSettings.fromJson(data['gameFrameEnhancement']) ??
            defaultPlaybackPreferences.frameEnhancement,
        touchControls: data['touchControls'] != false,
        keyboardOpacity: switch (data['keyboardOpacity']) {
          final num opacity when opacity.isFinite => opacity.toDouble().clamp(
            0.2,
            1.0,
          ),
          _ => defaultPlaybackPreferences.keyboardOpacity,
        },
      ),
      pluginLoadMode: KiriKiriPluginLoadMode.fromId(data['pluginLoadMode']),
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
      'gameScaling': playback.scaling.id,
      'gameOutputResolution': playback.outputResolution.id,
      if (playback.frameEnhancement != FrameEnhancementSettings.off)
        'gameFrameEnhancement': playback.frameEnhancement.toJson(),
      'touchControls': playback.touchControls,
      'keyboardOpacity': playback.keyboardOpacity,
      'pluginLoadMode': pluginLoadMode.id,
      'cards': cards,
      'games': games.map((game) => game.toJson()).toList(),
    }),
  );
}
