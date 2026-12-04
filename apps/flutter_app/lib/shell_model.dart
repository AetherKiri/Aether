import 'dart:convert';

import 'package:flutter/services.dart';

const runtimeChannel = MethodChannel('aether/runtime_player');

typedef Appearance = ({bool dark, bool backgroundEffects, String language});

const defaultAppearance = (dark: false, backgroundEffects: true, language: '');

class GameEntry {
  const GameEntry({
    required this.path,
    required this.title,
    required this.runtime,
    this.bookmark,
    this.lastPlayed = 0,
  });

  final String path;
  final String title;
  final String runtime;
  final String? bookmark;
  final int lastPlayed;

  String get engineLabel => switch (runtime) {
    'onscripter' => 'ONScripterYuri',
    'system3' => 'AliceSoft System 1–3',
    _ => runtime,
  };

  Map<String, String> get folder => {'path': path, 'bookmark': ?bookmark};

  Map<String, Object> toJson() => {
    ...folder,
    'title': title,
    'runtime': runtime,
    'lastPlayed': lastPlayed,
  };

  GameEntry played() =>
      copyWith(lastPlayed: DateTime.now().millisecondsSinceEpoch);

  GameEntry copyWith({String? title, int? lastPlayed}) => GameEntry(
    path: path,
    title: title ?? this.title,
    runtime: runtime,
    bookmark: bookmark,
    lastPlayed: lastPlayed ?? this.lastPlayed,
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
        lastPlayed: switch (value['lastPlayed']) {
          final int lastPlayed => lastPlayed,
          _ => 0,
        },
      );
    }
    return null;
  }
}

class ShellData {
  const ShellData({
    this.appearance = defaultAppearance,
    this.cards = true,
    this.games = const [],
  });

  final Appearance appearance;
  final bool cards;
  final List<GameEntry> games;

  ShellData copyWith({
    Appearance? appearance,
    bool? cards,
    List<GameEntry>? games,
  }) => ShellData(
    appearance: appearance ?? this.appearance,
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
      'cards': cards,
      'games': games.map((game) => game.toJson()).toList(),
    }),
  );
}
