import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'dedicated_player_page.dart' show dedicatedPlayers;
import 'game_controls.dart';
import 'game_cover_image.dart';
import 'game_mods_page.dart';
import 'game_playback_settings.dart';
import 'game_save_actions.dart';
import 'game_text_settings_panel.dart';
import 'runtime_cache.dart';
import 'runtime_diagnostics.dart';
import 'shell_model.dart';
import 'vndb_cover_search_page.dart';

enum _CoverSource { local, vndb, photos }

class GameDetailsPage extends StatefulWidget {
  const GameDetailsPage({
    super.key,
    required this.game,
    this.diagnostics,
    required this.rename,
    required this.setLaunchFile,
    this.setStartupScript,
    required this.coverChanged,
    required this.recordSaveBackup,
    required this.backgroundEffects,
    required this.startGame,
    this.startQlieGame,
    required this.removeGame,
    required this.appPlayback,
    required this.changePlayback,
    this.frameEnhancementCapabilities = const FrameEnhancementCapabilities(),
  });

  final GameEntry game;
  final RuntimeDiagnostics? diagnostics;
  final Future<bool> Function(String) rename;
  final Future<bool> Function(String) setLaunchFile;
  final Future<bool> Function(String)? setStartupScript;
  final VoidCallback coverChanged;
  final Future<bool> Function(String) recordSaveBackup;
  final bool backgroundEffects;
  final ValueChanged<GameEntry>? startGame;
  final ValueChanged<GameEntry>? startQlieGame;
  final Future<bool> Function() removeGame;
  final PlaybackPreferences appPlayback;
  final ValueChanged<GamePlaybackOverrides> changePlayback;
  final FrameEnhancementCapabilities frameEnhancementCapabilities;

  @override
  State<GameDetailsPage> createState() => _GameDetailsPageState();
}

class _GameDetailsPageState extends State<GameDetailsPage> {
  late String _title = widget.game.title;
  late String _launchFile = widget.game.launchFile ?? '';
  late String _startupScript = widget.game.startupScript;
  late Future<Uint8List?> _cover = readGameCover(widget.game);
  late GamePlaybackOverrides _playback = widget.game.playback;
  GameScaling? _gameFileScaling;
  GameOutputResolution? _gameFileOutputResolution;
  FrameEnhancementSettings? _gameFileFrameEnhancement;
  bool _saving = false;
  bool _coverBusy = false;
  bool _canSelectLaunchFile = false;
  bool _detectedQlie = false;
  bool _canPlayWebRange = false;
  bool _androidSavesAvailable = false;
  Future<bool>? _modsAvailable;
  List<String> _suggestions = const [];

  bool get _usesQlieStartup =>
      !kIsWeb &&
      widget.game.directFile == null &&
      (widget.game.runtime == 'qlie' || _detectedQlie);

  ValueChanged<GameEntry>? get _startGame =>
      _usesQlieStartup ? widget.startQlieGame : widget.startGame;

  bool get _showsGraphicsSettings =>
      _startGame != null && !dedicatedPlayers.containsKey(widget.game.runtime);

  bool get _isWebRangeGame =>
      kIsWeb && widget.game.path.startsWith('/webgames/');

  Map<String, String> get _launchFolder => {
    ...widget.game.folder,
    if (kIsWeb) 'runtime': widget.game.runtime,
  };

  @override
  void initState() {
    super.initState();
    if (widget.game.directFile == null) unawaited(_loadLaunchFileOptions());
    if (_showsGraphicsSettings && supportsNativeGameOutputResolution) {
      unawaited(_loadGameRenderSettings());
    }
    if (!kIsWeb &&
        const {'xsystem4', 'xsystem35'}.contains(widget.game.runtime) &&
        const {
          TargetPlatform.macOS,
          TargetPlatform.iOS,
          TargetPlatform.android,
        }.contains(defaultTargetPlatform)) {
      _modsAvailable = _loadModsAvailability();
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_loadAndroidSaveArchives());
    }
  }

  Future<void> _loadGameRenderSettings() async {
    try {
      final settings = await runtimeChannel.invokeMapMethod<String, Object?>(
        'gameRenderSettings',
        widget.game.folder,
      );
      if (!mounted || settings == null) return;
      setState(() {
        _gameFileScaling = GameScaling.fromId(settings['scaling']);
        _gameFileOutputResolution = GameOutputResolution.fromId(
          settings['outputResolution'],
        );
        _gameFileFrameEnhancement = FrameEnhancementSettings.fromJson(
          settings['frameEnhancement'],
        );
      });
    } on MissingPluginException {
      try {
        final name = await runtimeChannel.invokeMethod<String>(
          'gameRenderScaling',
          widget.game.folder,
        );
        if (mounted) {
          setState(() => _gameFileScaling = GameScaling.fromId(name));
        }
      } on MissingPluginException {
        // Earlier hosts may have neither game render query.
      } on PlatformException {
        // The app preference remains available.
      }
    } on PlatformException {
      // An unreadable game config leaves the app preference in effect.
    }
  }

  Future<bool> _loadModsAvailability() async {
    try {
      return await runtimeChannel.invokeMethod<bool>('xsystemModsAvailable', {
            ...widget.game.folder,
            'runtime': widget.game.runtime,
          }) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> _loadAndroidSaveArchives() async {
    try {
      final supported = await runtimeChannel.invokeMethod<bool>(
        'saveArchivesAvailable',
      );
      if (mounted && supported == true) {
        setState(() => _androidSavesAvailable = true);
      }
    } on MissingPluginException {
      // Older Android hosts can still play and write saves normally.
    } on PlatformException catch (error) {
      debugPrint('Could not read archive availability: ${error.code}');
    }
  }

  Future<void> _loadLaunchFileOptions() async {
    try {
      final options = await runtimeChannel.invokeMapMethod<String, Object?>(
        'launchFileOptions',
        _launchFolder,
      );
      if (options == null || !mounted) return;
      setState(() {
        _canSelectLaunchFile = options['canSelect'] == true;
        _detectedQlie = options['canSetStartupScript'] == true;
        _canPlayWebRange = options['canPlay'] == true;
        _suggestions = (options['suggestions'] as List? ?? []).cast<String>();
      });
    } on MissingPluginException {
      // File selection is introduced independently on each platform.
    } on PlatformException catch (error) {
      debugPrint('Could not read launch file options: ${error.code}');
    }
  }

  String _selectionError(Object? reason) => switch (reason) {
    'entry_outside_game' => tr(
      context,
      'The launch file must be inside this game folder.',
      '启动文件必须位于当前游戏目录内。',
    ),
    'unsupported_entry' => tr(
      context,
      'Choose an EXE, XP3 or HCB file.',
      '请选择 EXE、XP3 或 HCB 文件。',
    ),
    'entry_missing' => tr(
      context,
      'The launch file no longer exists.',
      '启动文件不存在。',
    ),
    _ => tr(context, 'Could not read the launch file.', '无法读取启动文件。'),
  };

  void _showError(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _changeLaunchFile({required bool reset}) async {
    setState(() => _saving = true);
    try {
      var file = '';
      if (!reset) {
        final suggestion = _suggestions.isEmpty
            ? ''
            : await _chooseSuggestion();
        if (suggestion == null || !mounted) return;
        final args = _launchFolder;
        if (suggestion.isEmpty) {
          final selected = await runtimeChannel.invokeMethod<String>(
            'chooseLaunchFile',
            args,
          );
          if (selected == null || !mounted) return;
          args['selectedPath'] = selected;
        } else {
          args['suggestion'] = suggestion;
        }
        final selection = await runtimeChannel.invokeMapMethod<String, Object?>(
          'validateLaunchFile',
          args,
        );
        if (!mounted) return;
        if (selection case {
          'reason': '',
          'launchFile': final String relative,
        } when relative.isNotEmpty) {
          file = relative;
        } else {
          _showError(_selectionError(selection?['reason']));
          return;
        }
      }
      if (await widget.setLaunchFile(file) && mounted) {
        setState(() => _launchFile = file);
      }
    } on PlatformException catch (error) {
      if (mounted) _showError(error.message ?? _selectionError(null));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<String?> _chooseSuggestion() => showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(tr(context, 'Choose launch file', '选择启动文件')),
      children: [
        for (final file in _suggestions)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, file),
            child: Text(file),
          ),
        if (!kIsWeb)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: Text(tr(context, 'Browse files', '浏览文件')),
          ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(context),
          child: Text(tr(context, 'Cancel', '取消')),
        ),
      ],
    ),
  );

  Future<void> _changeStartupScript() async {
    final update = widget.setStartupScript;
    if (update == null) return;
    final script = await showDialog<String>(
      context: context,
      builder: (context) => _QlieStartupDialog(script: _startupScript),
    );
    if (script == null || !mounted) return;
    setState(() => _saving = true);
    try {
      if (await update(script) && mounted) {
        setState(() => _startupScript = script);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _chooseCoverSource() async {
    final source = await showModalBottomSheet<_CoverSource>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(
                  tr(context, 'Choose cover source', '选择封面来源'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final (source, icon, label) in [
                (
                  _CoverSource.local,
                  Icons.folder_outlined,
                  tr(context, 'Browse local files', '本地文件'),
                ),
                (
                  _CoverSource.vndb,
                  Icons.search,
                  tr(context, 'Search VNDB', 'VNDB 搜索'),
                ),
                if (defaultTargetPlatform == TargetPlatform.iOS)
                  (
                    _CoverSource.photos,
                    Icons.photo_library_outlined,
                    tr(context, 'Browse photos', '相册'),
                  ),
              ])
                ListTile(
                  leading: Icon(icon),
                  title: Text(label),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(context, source),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || source == null) return;
    if (source == _CoverSource.vndb) {
      final saved = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (context) =>
              VndbCoverSearchPage(game: widget.game.copyWith(title: _title)),
        ),
      );
      if (mounted && saved == true) _refreshCover();
    } else {
      await _changeCover(source);
    }
  }

  void _refreshCover() {
    widget.coverChanged();
    final preview = readGameCover(widget.game);
    setState(() {
      _cover = preview;
    });
  }

  Future<void> _changeCover([_CoverSource? source]) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _coverBusy = true;
    });
    try {
      final args = widget.game.folder;
      if (source == _CoverSource.photos) {
        final saved = await runtimeChannel.invokeMethod<bool>(
          'chooseCoverPhoto',
          args,
        );
        if (saved != true) return;
      } else if (source == _CoverSource.local) {
        final picked = await runtimeChannel.invokeMapMethod<String, String>(
          'chooseCover',
          args,
        );
        if (picked == null || !mounted) return;
        if (picked['path'] case final path?) args['sourcePath'] = path;
        if (picked['bookmark'] case final bookmark?) {
          args['sourceBookmark'] = bookmark;
        }
        await runtimeChannel.invokeMethod<void>('saveCover', args);
      } else {
        await runtimeChannel.invokeMethod<void>('clearCover', args);
      }
      if (mounted) _refreshCover();
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = switch (error.code) {
        'invalid_cover_image' => tr(
          context,
          'Choose a readable PNG, JPEG or WebP image.',
          '请选择可读取的 PNG、JPEG 或 WebP 图片。',
        ),
        'invalid_cover_config' => tr(
          context,
          'The game configuration could not be read.',
          '无法读取游戏配置。',
        ),
        'cover_photo_read' => tr(
          context,
          'Could not read this photo. Try another.',
          '无法读取这张照片，请试试其他照片。',
        ),
        'cover_photo_unavailable' => tr(
          context,
          'The photo picker is unavailable.',
          '相册选择器不可用。',
        ),
        _ =>
          error.message ??
              tr(
                context,
                'Could not save the cover in the game folder.',
                '无法将封面保存到游戏目录。',
              ),
      };
      _showError(message);
    } on MissingPluginException {
      if (mounted) {
        _showError(
          tr(context, 'The cover picker is unavailable.', '封面选择器不可用。'),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _coverBusy = false;
        });
      }
    }
  }

  Future<void> _rename() async {
    final next = await showDialog<String>(
      context: context,
      builder: (context) => _RenameGameDialog(title: _title),
    );
    if (next == null || next == _title || !mounted) return;
    setState(() => _saving = true);
    final saved = await widget.rename(next);
    if (!mounted) return;
    setState(() {
      if (saved) _title = next;
      _saving = false;
    });
  }

  Future<void> _remove() async {
    if (await widget.removeGame() && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    final size = MediaQuery.sizeOf(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: palette.surface,
        body: FutureBuilder<Uint8List?>(
          future: _cover,
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            final artwork = bytes != null && bytes.isNotEmpty
                ? MemoryImage(bytes)
                : null;
            return Stack(
              children: [
                if (widget.backgroundEffects && artwork != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 420,
                    child: ClipRect(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Opacity(
                            opacity: palette.dark ? 0.3 : 0.35,
                            child: ImageFiltered(
                              imageFilter: ui.ImageFilter.blur(
                                sigmaX: 22,
                                sigmaY: 22,
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  image: DecorationImage(
                                    image: artwork,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, palette.surface],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                SafeArea(
                  bottom: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: size.height < 500 ? 4 : 12,
                        ),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: AstryxButton(
                            label: tr(context, 'Back to games', '返回游戏库'),
                            onPressed: _saving
                                ? null
                                : () => Navigator.maybePop(context),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const AstryxIcon('back', size: 20),
                                const SizedBox(width: 8),
                                Text(tr(context, 'Games', '游戏库')),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const Divider(),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final width = math.min(
                              constraints.maxWidth,
                              1100.0,
                            );
                            final wide = width >= 708;
                            final gap = wide ? 24.0 : 20.0;
                            final contentWidth = width - 2 * gap;
                            final columnWidth = wide
                                ? (contentWidth - gap) / 2
                                : contentWidth;
                            final coverHeight = size.shortestSide < 600
                                ? size.height * 0.60
                                : math.max(160.0, size.height - 133);
                            final galleryHeight = artwork != null
                                ? coverHeight
                                : math.min(coverHeight, wide ? 280.0 : 200.0);
                            return SingleChildScrollView(
                              key: const PageStorageKey('game-details-scroll'),
                              padding: EdgeInsets.only(
                                top: gap,
                                bottom: gap + bottom,
                              ),
                              child: Center(
                                child: Flex(
                                  direction: wide
                                      ? Axis.horizontal
                                      : Axis.vertical,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: columnWidth,
                                      child: _gallery(
                                        artwork,
                                        galleryHeight,
                                        wide: wide,
                                      ),
                                    ),
                                    SizedBox(width: gap, height: gap),
                                    SizedBox(
                                      width: columnWidth,
                                      child: _information(artwork != null),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _gallery(
    MemoryImage? artwork,
    double maxHeight, {
    required bool wide,
  }) {
    final palette = AstryxPalette.of(context);
    return Center(
      child: ConstrainedBox(
        key: const Key('game-details-cover'),
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: artwork == null
              ? AspectRatio(
                  aspectRatio: wide ? 4 / 5 : 2,
                  child: ColoredBox(
                    color: palette.subtle,
                    child: Center(
                      child: AstryxIcon(
                        'library',
                        size: 40,
                        color: palette.secondary,
                      ),
                    ),
                  ),
                )
              : Image(
                  image: artwork,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                ),
        ),
      ),
    );
  }

  Widget _information(bool hasCover) {
    final palette = AstryxPalette.of(context);
    final typography = Theme.of(context).textTheme;
    final lastPlayed = widget.game.lastPlayed > 0
        ? MaterialLocalizations.of(context).formatShortDate(
            DateTime.fromMillisecondsSinceEpoch(widget.game.lastPlayed),
          )
        : null;
    final duration = widget.game.playDurationSeconds;
    final playHistory = [
      ?lastPlayed,
      if (duration > 0) _playDuration(duration),
    ];
    final start = !_isWebRangeGame || _canPlayWebRange ? _startGame : null;
    final selected = widget.game.copyWith(
      title: _title,
      runtime: _usesQlieStartup ? 'qlie' : null,
      startupScript: _startupScript,
      playback: _playback,
      launchFile: _launchFile == (widget.game.launchFile ?? '')
          ? null
          : _launchFile,
    );
    final appleHost =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            _title,
            key: const Key('game-details-title'),
            style: typography.headlineMedium,
          ),
        ),
        const SizedBox(height: 8),
        Semantics(
          label: tr(context, 'Play history', '游玩记录'),
          child: Text(
            playHistory.isEmpty
                ? tr(context, 'Never played', '尚未游玩')
                : playHistory.join(' · '),
            style: typography.bodySmall,
          ),
        ),
        const SizedBox(height: 20),
        AstryxButton(
          key: const Key('game-details-start'),
          primary: true,
          onPressed: _saving || start == null ? null : () => start(selected),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AstryxIcon(
                'play',
                size: 20,
                color: _saving || start == null
                    ? palette.secondary
                    : palette.onAccent,
              ),
              const SizedBox(width: 8),
              Flexible(child: Text(tr(context, 'Start game', '开始游戏'))),
            ],
          ),
        ),
        const SizedBox(height: 20),
        _section(
          'information',
          tr(context, 'Game information', '游戏信息'),
          _gameInformation(),
          initiallyExpanded: true,
        ),
        if (_showsGraphicsSettings)
          _section(
            'rendering',
            tr(context, 'Graphics & rendering', '画面与渲染'),
            gameGraphicsSettings(
              context,
              _playback,
              _changePlayback,
              gameFileScaling: _gameFileScaling,
              gameFileOutputResolution: _gameFileOutputResolution,
              appFrameEnhancement: widget.appPlayback.frameEnhancement,
              gameFileFrameEnhancement: _gameFileFrameEnhancement,
              frameEnhancementCapabilities: widget.frameEnhancementCapabilities,
            ),
          ),
        if (start != null &&
            (selected.runtime == 'tyranoscript' ||
                usesTouchGameControls(context)))
          _section(
            'controls',
            tr(context, 'Game controls', '游戏控制'),
            gameControlSettings(
              context,
              widget.appPlayback,
              _playback,
              _changePlayback,
            ),
          ),
        if (_modsAvailable case final availability?)
          FutureBuilder<bool>(
            future: availability,
            builder: (context, snapshot) => snapshot.data == true
                ? Column(
                    children: [
                      const Divider(),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          tr(context, 'MOD manager', 'MOD 管理'),
                          style: typography.titleLarge,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (context) => GameModsPage(game: selected),
                          ),
                        ),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        if (appleHost || _androidSavesAvailable)
          _section(
            'saves',
            tr(context, 'Saves', '存档'),
            GameSaveActions(
              game: selected,
              diagnostics: widget.diagnostics,
              busy: _saving,
              onBusyChanged: (busy) => setState(() => _saving = busy),
              recordSaveBackup: widget.recordSaveBackup,
            ),
            initiallyExpanded: true,
          ),
        if (appleHost && start != null)
          _section(
            'cache',
            tr(context, 'Cache', '缓存'),
            GameCacheActions(game: selected),
            initiallyExpanded: true,
          ),
        _section('cover', tr(context, 'Cover', '封面'), _coverActions(hasCover)),
        const Divider(),
      ],
    );
  }

  String _playDuration(int seconds) {
    if (seconds < 60) return tr(context, '${seconds}s', '$seconds 秒');
    final hours = seconds ~/ 3600;
    final minutes = (seconds ~/ 60) % 60;
    if (hours == 0) return tr(context, '${minutes}m', '$minutes 分钟');
    return minutes == 0
        ? tr(context, '${hours}h', '$hours 小时')
        : tr(context, '${hours}h ${minutes}m', '$hours 小时 $minutes 分钟');
  }

  void _changePlayback(GamePlaybackOverrides value) {
    if (_playback == value) return;
    setState(() => _playback = value);
    widget.changePlayback(value);
  }

  Widget _section(
    String id,
    String title,
    Widget body, {
    bool initiallyExpanded = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Divider(),
      ExpansionTile(
        key: PageStorageKey('game-details-$id'),
        initiallyExpanded: initiallyExpanded,
        maintainState: true,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: Text(title, style: Theme.of(context).textTheme.titleLarge),
        children: [body],
      ),
    ],
  );

  Widget _field(String title, String value, {Widget? action}) => LayoutBuilder(
    builder: (context, constraints) => Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(value, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        if (action != null) ...[
          const SizedBox(width: 12),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * .55),
            child: action,
          ),
        ],
      ],
    ),
  );

  Widget _gameInformation() {
    final palette = AstryxPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        _field(
          tr(context, 'Game name', '游戏名称'),
          _title,
          action: AstryxButton(
            onPressed: _saving ? null : _rename,
            child: Text(tr(context, 'Rename', '重命名')),
          ),
        ),
        _field(
          tr(context, 'Runtime', '游戏引擎'),
          _usesQlieStartup ? 'QLIE' : widget.game.engineLabel,
        ),
        if (_usesQlieStartup)
          _field(
            tr(context, 'QLIE startup script', 'QLIE 启动脚本'),
            _startupScript.isEmpty ? 'startup.s' : _startupScript,
            action: widget.setStartupScript == null
                ? null
                : AstryxButton(
                    onPressed: _saving ? null : _changeStartupScript,
                    child: Text(tr(context, 'Edit startup script', '编辑启动脚本')),
                  ),
          )
        else
          _field(
            tr(context, 'Launch file', '启动文件'),
            widget.game.directFile ??
                (_launchFile.isEmpty
                    ? tr(context, 'Detect automatically', '目录自动检测')
                    : _launchFile),
            action: _canSelectLaunchFile
                ? AstryxButton(
                    onPressed: _saving
                        ? null
                        : () => _changeLaunchFile(reset: false),
                    child: Text(tr(context, 'Change launch file', '切换启动文件')),
                  )
                : null,
          ),
        if (!_usesQlieStartup && _canSelectLaunchFile && _launchFile.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: AstryxButton(
              onPressed: _saving ? null : () => _changeLaunchFile(reset: true),
              child: Text(tr(context, 'Restore auto-detection', '恢复自动检测')),
            ),
          ),
        ExpansionTile(
          key: const PageStorageKey('game-details-location'),
          shape: const Border(),
          collapsedShape: const Border(),
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          visualDensity: VisualDensity.compact,
          title: Text(
            tr(context, 'Location', '位置'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          children: [
            SelectableText(
              widget.game.path,
              key: const PageStorageKey('game-details-location-text'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        if (widget.startGame != null &&
            !kIsWeb &&
            const {
              TargetPlatform.macOS,
              TargetPlatform.iOS,
              TargetPlatform.android,
            }.contains(defaultTargetPlatform))
          GameTextSettingsPanel(
            game: widget.game,
            busy: _saving,
            onBusyChanged: (busy) => setState(() => _saving = busy),
          ),
        AstryxButton(
          background: palette.subtle,
          onPressed: _saving ? null : _remove,
          child: Text(tr(context, 'Remove from library', '从游戏库移除')),
        ),
      ],
    );
  }

  Widget _coverActions(bool hasCover) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (!hasCover)
        Text(
          tr(context, 'No cover set', '未设置封面'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      AstryxButton(
        background: AstryxPalette.of(context).subtle,
        onPressed: _saving ? null : _chooseCoverSource,
        child: Text(tr(context, 'Set cover', '设置封面')),
      ),
      if (hasCover)
        AstryxButton(
          background: AstryxPalette.of(context).subtle,
          onPressed: _saving ? null : _changeCover,
          child: Text(tr(context, 'Clear cover', '清除封面')),
        ),
      if (_coverBusy) const LinearProgressIndicator(),
    ],
  );
}

class _RenameGameDialog extends StatefulWidget {
  const _RenameGameDialog({required this.title});

  final String title;

  @override
  State<_RenameGameDialog> createState() => _RenameGameDialogState();
}

class _QlieStartupDialog extends StatefulWidget {
  const _QlieStartupDialog({required this.script});

  final String script;

  @override
  State<_QlieStartupDialog> createState() => _QlieStartupDialogState();
}

class _QlieStartupDialogState extends State<_QlieStartupDialog> {
  late final _controller = TextEditingController(text: widget.script);
  bool _invalid = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final script = normalizeQlieStartupScript(_controller.text);
    if (script == null) {
      setState(() => _invalid = true);
    } else {
      Navigator.pop(context, script);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr(context, 'QLIE startup script', 'QLIE 启动脚本')),
    content: TextField(
      key: const Key('qlie-startup-script'),
      autofocus: true,
      controller: _controller,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        hintText: 'startup.s',
        helperText: tr(
          context,
          'Enter a path inside the game archive. Leave blank for startup.s.',
          '请输入游戏封包内的路径。留空时使用 startup.s。',
        ),
        helperMaxLines: 3,
        errorText: _invalid
            ? tr(
                context,
                'Enter a valid relative archive path.',
                '请输入有效的封包相对路径。',
              )
            : null,
      ),
      onChanged: (_) {
        if (_invalid) setState(() => _invalid = false);
      },
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr(context, 'Cancel', '取消')),
      ),
      FilledButton(onPressed: _submit, child: Text(tr(context, 'Save', '保存'))),
    ],
  );
}

class _RenameGameDialogState extends State<_RenameGameDialog> {
  late final _controller = TextEditingController(text: widget.title);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _controller.text.trim();
    if (title.isNotEmpty) Navigator.pop(context, title);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr(context, 'Rename game', '重命名游戏')),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: tr(context, 'Title', '名称')),
        textInputAction: TextInputAction.done,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr(context, 'Cancel', '取消')),
        ),
        FilledButton(
          onPressed: _controller.text.trim().isEmpty ? null : _submit,
          child: Text(tr(context, 'Save', '保存')),
        ),
      ],
    );
  }
}
