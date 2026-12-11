import 'dart:async';

import 'package:aether_ios_tab_bar/aether_ios_tab_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'astryx.dart';
import 'archive_import_dialog.dart';
import 'game_details_page.dart';
import 'library_page.dart';
import 'runtime_player.dart';
import 'settings_page.dart';
import 'shell_model.dart';
import 'media_library_page.dart';

void main() => runApp(const AetherPlayerApp());

class AetherPlayerApp extends StatefulWidget {
  const AetherPlayerApp({super.key, this.chooseFolder});

  final Future<String?> Function()? chooseFolder;

  @override
  State<AetherPlayerApp> createState() => _AetherPlayerAppState();
}

class _AetherPlayerAppState extends State<AetherPlayerApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _coverRevisions = <String, int>{};
  ShellData _data = const ShellData();
  Appearance _appearance = defaultAppearance;
  late Future<void> _saveTail;
  int _appearanceRevision = 0;
  List<String> _nativeSessions = const [];
  ShellPage _page = ShellPage.games;
  GameEntry? _playing;
  bool _railExpanded = false;
  bool _settingsDetailsOpen = false;
  bool _loading = true;
  bool _busy = false;
  bool _nativeGlassAvailable = false;
  bool _frontCameraOnRight = false;
  StreamSubscription<bool>? _cameraPosition;
  List<Uint8List>? _tabImages;

  @override
  void initState() {
    super.initState();
    _saveTail = _load();
    unawaited(_loadNativeSessions());
    unawaited(_loadTabImages());
  }

  @override
  void dispose() {
    unawaited(_cameraPosition?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await ShellData.load();
      if (mounted) {
        setState(() {
          _data = data;
          if (_appearanceRevision == 0) _appearance = data.appearance;
        });
      }
    } on PlatformException catch (error) {
      _notify(error.message ?? error.code);
    } on FormatException {
      _notify('The stored library settings could not be read.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadTabImages() async {
    if (!await IosTabBar.isAvailable() || !mounted) return;
    setState(() => _nativeGlassAvailable = true);
    _cameraPosition = IosTabBar.frontCameraOnRight.listen((onRight) {
      if (_frontCameraOnRight != onRight) {
        setState(() => _frontCameraOnRight = onRight);
      }
    });
    try {
      final icons = await Future.wait([
        for (final page in ShellPage.values) AstryxIcon.tabImage(page.icon),
        for (final page in ShellPage.values)
          AstryxIcon.tabImage('${page.icon}_selected'),
      ]);
      if (mounted) setState(() => _tabImages = icons);
    } catch (error) {
      debugPrint('Could not prepare the iOS tab bar icons: $error');
    }
  }

  Future<void> _loadNativeSessions() async {
    try {
      final sessions = await runtimeChannel.invokeListMethod<String>(
        'nativeSessions',
      );
      if (mounted && sessions != null) {
        setState(() => _nativeSessions = sessions);
      }
    } on MissingPluginException {
      // Native sessions are introduced independently on each platform.
    } on PlatformException catch (error) {
      debugPrint('Could not read the available game sessions: ${error.code}');
    }
  }

  void _notify(String message, {SnackBarAction? action}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _messenger.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message), action: action));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<bool> _navigate(ShellPage page) async {
    if (_page != page) {
      setState(() {
        _page = page;
        _settingsDetailsOpen = false;
      });
    }
    return true;
  }

  Future<bool> _confirm(
    BuildContext context,
    String title,
    String body,
    String action,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr(context, 'Cancel', '取消')),
            ),
            AstryxButton(
              primary: true,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _import(BuildContext context) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      Map<String, String>? folder;
      if (widget.chooseFolder case final choose?) {
        final path = await choose();
        folder = path == null ? null : {'path': path};
      } else {
        final archive = await showDialog<bool>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(tr(context, 'Import game', '导入游戏')),
            children: [
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, false),
                child: Text(tr(context, 'Game folder', '游戏目录')),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, true),
                child: Text(tr(context, 'Compressed archive', '压缩包')),
              ),
            ],
          ),
        );
        if (archive == null || !mounted) return;
        folder = await runtimeChannel.invokeMapMethod<String, String>(
          archive ? 'chooseArchive' : 'chooseFolder',
        );
        if (archive && folder != null && context.mounted) {
          final selection = folder;
          folder = await showDialog<Map<String, String>>(
            context: context,
            barrierDismissible: false,
            builder: (context) => ArchiveImportDialog(selection: selection),
          );
        }
      }
      if (folder == null || !mounted || folder['path'] == null) return;
      final details = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspect',
        folder,
      );
      if (details == null || !mounted) return;
      final path = folder['path']!;
      final old = _data.games.where((game) => game.path == path).firstOrNull;
      final game = GameEntry.fromJson({
        ...details,
        ...folder,
        'lastPlayed': old?.lastPlayed ?? 0,
        'title': ?old?.title,
        'launchFile': ?old?.launchFile,
        'lastSaveBackup': ?old?.lastSaveBackup,
      });
      if (game == null) {
        if (context.mounted) {
          _notify(
            tr(context, 'Could not read the game information.', '无法读取游戏信息。'),
          );
        }
        return;
      }
      final saved = await _save(
        (current) => current.copyWith(
          games: [
            for (final entry in current.games)
              if (entry.path != path) entry,
            game,
          ],
        ),
      );
      if (saved && old != null) _coverChanged(path);
      if (saved && details['canPlay'] == false && context.mounted) {
        _notify(
          tr(
            context,
            'Added to the library. The player for this game is unavailable in this build.',
            '已加入游戏库。当前构建暂未提供此游戏的播放器。',
          ),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) _notify(error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _save(
    ShellData Function(ShellData) update, {
    bool notifyOnFailure = true,
  }) {
    // The library and preferences share a document. Compute the next write
    // only after the preceding write has settled.
    final write = _saveTail.then((_) async {
      try {
        final next = update(_data);
        if (identical(next, _data)) return true;
        await next.save();
        _data = next;
        if (mounted) setState(() {});
        return true;
      } on PlatformException catch (error) {
        if (notifyOnFailure) _notify(error.message ?? error.code);
        return false;
      }
    });
    _saveTail = write.then<void>((_) {});
    return write;
  }

  Future<void> _changeDisplay(bool cards) async {
    if (_busy || _data.cards == cards) return;
    setState(() => _busy = true);
    await _save((current) => current.copyWith(cards: cards));
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _remove(BuildContext context, GameEntry game) async {
    if (_busy) return;
    final confirmed = await _confirm(
      context,
      tr(context, 'Remove from library?', '从游戏库移除？'),
      tr(
        context,
        'The original files in “${game.title}” will be kept.',
        '「${game.title}」的原文件会保留。',
      ),
      tr(context, 'Remove', '移除'),
    );
    if (!mounted || !confirmed || _busy) return;
    setState(() => _busy = true);
    await _save(
      (current) => current.copyWith(
        games: current.games.where((entry) => entry.path != game.path).toList(),
      ),
    );
    if (mounted) setState(() => _busy = false);
  }

  void _coverChanged(String path) {
    if (!mounted) return;
    setState(
      () => _coverRevisions.update(
        path,
        (revision) => revision + 1,
        ifAbsent: () => 1,
      ),
    );
  }

  void _showGameDetails(BuildContext context, GameEntry game) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => GameDetailsPage(
          game: game,
          coverChanged: () => _coverChanged(game.path),
          rename: (title) =>
              _updateGame(game, (current) => current.copyWith(title: title)),
          recordSaveBackup: (id) => _updateGame(
            game,
            (current) => current.copyWith(lastSaveBackup: id),
          ),
          setLaunchFile: (file) => _updateGame(
            game,
            (current) => current.copyWith(launchFile: file),
          ),
        ),
      ),
    );
  }

  Future<bool> _updateGame(
    GameEntry game,
    GameEntry Function(GameEntry) update,
  ) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      return await _save(
        (current) => current.copyWith(
          games: current.games
              .map((entry) => entry.path == game.path ? update(entry) : entry)
              .toList(),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recordPlay(GameEntry game) async {
    await _updateGame(game, (entry) => entry.played());
  }

  void _changeAppearance(Appearance value) {
    if (value == _appearance) return;
    setState(() => _appearance = value);
    unawaited(_persistAppearance(value, ++_appearanceRevision));
  }

  Future<void> _persistAppearance(Appearance value, int revision) async {
    final saved = await _save((current) {
      if (revision != _appearanceRevision || current.appearance == value) {
        return current;
      }
      return current.copyWith(appearance: value);
    }, notifyOnFailure: false);
    final messengerContext = _messenger.currentContext;
    if (saved ||
        revision != _appearanceRevision ||
        messengerContext == null ||
        !messengerContext.mounted) {
      return;
    }
    _notify(
      tr(messengerContext, 'Could not save settings.', '无法保存设置。'),
      action: SnackBarAction(
        label: tr(messengerContext, 'Retry', '重试'),
        onPressed: () => unawaited(_persistAppearance(value, revision)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appearance = _appearance;
    return MaterialApp(
      title: 'Aether Flutter Preview',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messenger,
      supportedLocales: const [Locale('en'), Locale('zh')],
      locale: appearance.language.isEmpty ? null : Locale(appearance.language),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: AstryxPalette(appearance.dark).theme(),
      themeAnimationDuration: Duration.zero,
      home: Builder(
        builder: (context) {
          final game = _playing;
          return Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: game != null,
                child: TickerMode(
                  enabled: game == null,
                  child: _shell(context, appearance),
                ),
              ),
              if (game != null)
                RuntimePlayerPage(
                  key: ValueKey(game.path),
                  game: game,
                  onStarted: () => unawaited(_recordPlay(game)),
                  onFinished: (message) {
                    setState(() => _playing = null);
                    if (message != null) _notify(message);
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _shell(BuildContext context, Appearance appearance) {
    final palette = AstryxPalette.of(context);
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final landscape =
        Theme.of(context).platform == TargetPlatform.iOS &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    // iPhones report matching side insets even when the camera is on the right.
    const clearEdgeMargin = 18.0;
    final clearLeftEdge =
        landscape &&
        _frontCameraOnRight &&
        MediaQuery.viewPaddingOf(context).left > clearEdgeMargin;
    final showBackdrop = appearance.backgroundEffects && !reduceMotion;
    final shell = Scaffold(
      backgroundColor: palette.surface,
      body: SafeArea(
        left: !clearLeftEdge,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final phone = !landscape && constraints.maxWidth < 700;
            final tabImages = _tabImages;
            final glass = phone && tabImages != null;
            final showGlass = glass && !keyboardVisible;
            final hideBottomBar =
                phone && _page == ShellPage.settings && _settingsDetailsOpen;
            final bottomInset = showGlass
                ? (hideBottomBar
                      ? MediaQuery.paddingOf(context).bottom
                      : IosTabBar.height)
                : 0.0;
            final bottomBarDuration = reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 180);
            final content = _page == ShellPage.settings
                ? SettingsPage(
                    value: appearance,
                    changed: _changeAppearance,
                    games: _data.games.length,
                    nativeSessions: _nativeSessions,
                    bottomInset: bottomInset,
                    detailsOpen: _settingsDetailsOpen,
                    onDetailsChanged: (open) {
                      if (_page == ShellPage.settings &&
                          open != _settingsDetailsOpen) {
                        setState(() => _settingsDetailsOpen = open);
                      }
                    },
                  )
                : _page == ShellPage.videos || _page == ShellPage.flash
                ? MediaLibraryPage(
                    key: ValueKey(_page),
                    kind: _page == ShellPage.flash
                        ? MediaLibraryKind.flash
                        : MediaLibraryKind.video,
                    bottomInset: bottomInset,
                  )
                : LibraryPage(
                    page: _page,
                    games: _data.games,
                    bottomInset: bottomInset,
                    cards: _data.cards,
                    busy: _busy || _loading,
                    importGame: () => unawaited(_import(context)),
                    changeDisplay: (value) => unawaited(_changeDisplay(value)),
                    play: (game) => setState(() => _playing = game),
                    details: (game) => _showGameDetails(context, game),
                    coverRevision: (game) => _coverRevisions[game.path] ?? 0,
                    remove: (game) => unawaited(_remove(context, game)),
                  );
            final pane = ClipRRect(
              borderRadius: BorderRadius.circular(phone || landscape ? 0 : 28),
              child: ColoredBox(
                color: landscape ? Colors.transparent : palette.surface,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (showBackdrop && !landscape) const AstryxBackdrop(),
                    AnimatedSwitcher(
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      switchInCurve: Curves.easeOutCubic,
                      layoutBuilder: (current, _) =>
                          current ?? const SizedBox.shrink(),
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation.drive(Tween(begin: 0.65, end: 1.0)),
                        child: SlideTransition(
                          position: animation.drive(
                            Tween(
                              begin: const Offset(0, 0.012),
                              end: Offset.zero,
                            ),
                          ),
                          child: child,
                        ),
                      ),
                      child: KeyedSubtree(key: ValueKey(_page), child: content),
                    ),
                  ],
                ),
              ),
            );
            if (glass) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  pane,
                  if (showGlass)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        ignoring: hideBottomBar,
                        child: ExcludeSemantics(
                          excluding: hideBottomBar,
                          child: AnimatedSlide(
                            offset: hideBottomBar
                                ? const Offset(0, 1)
                                : Offset.zero,
                            duration: bottomBarDuration,
                            curve: Curves.easeOutCubic,
                            child: IosTabBar(
                              labels: [
                                for (final page in ShellPage.values)
                                  page.title(context),
                              ],
                              icons: tabImages
                                  .take(ShellPage.values.length)
                                  .toList(),
                              selectedIcons: tabImages
                                  .skip(ShellPage.values.length)
                                  .toList(),
                              selectedIndex: _page.index,
                              dark: palette.dark,
                              deferSelection: false,
                              onSelected: (index) =>
                                  _navigate(ShellPage.values[index]),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            }
            if (landscape) {
              return SafeArea(
                top: false,
                left: false,
                right: false,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (showBackdrop) const AstryxBackdrop(),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: EdgeInsetsDirectional.fromSTEB(
                            clearLeftEdge ? clearEdgeMargin : 6,
                            8,
                            14,
                            8,
                          ),
                          child: Align(
                            widthFactor: 1,
                            child: _rail(context, palette, landscape: true),
                          ),
                        ),
                        Expanded(child: pane),
                      ],
                    ),
                  ],
                ),
              );
            }
            // UIKit accounts for the bottom safe area when the glass bar is
            // hosted at the window edge. The Flutter layout uses SafeArea.
            return SafeArea(
              top: false,
              left: false,
              right: false,
              child: phone
                  ? Column(
                      children: [
                        Expanded(child: pane),
                        if (!hideBottomBar) _bottomNav(context),
                      ],
                    )
                  : ColoredBox(
                      color: palette.canvas,
                      child: Row(
                        children: [
                          _rail(context, palette),
                          Expanded(child: pane),
                        ],
                      ),
                    ),
            );
          },
        ),
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: shell,
    );
  }

  Widget _rail(
    BuildContext context,
    AstryxPalette palette, {
    bool landscape = false,
  }) => TweenAnimationBuilder<double>(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 240),
    curve: Curves.easeInOutCubic,
    tween: Tween(end: _railExpanded ? (landscape ? 196.0 : 260.0) : 64.0),
    builder: (context, width, _) =>
        _railContents(context, palette, width, landscape),
  );

  Widget _railContents(
    BuildContext context,
    AstryxPalette palette,
    double width,
    bool landscape,
  ) {
    final edgePadding = landscape ? 8.0 : 10.0;
    final gap = landscape ? 6.0 : 8.0;
    final logoSize = landscape ? 36.0 : 40.0;
    final labelOpacity = ((width - 96) / 40).clamp(0.0, 1.0);
    final buttons = ListView(
      shrinkWrap: landscape,
      padding: EdgeInsets.all(edgePadding),
      children: [
        AstryxButton(
          key: const Key('toggle-sidebar'),
          label: _railExpanded
              ? tr(context, 'Collapse sidebar', '收起侧栏')
              : tr(context, 'Expand sidebar', '展开侧栏'),
          height: landscape ? 48 : 56,
          padding: EdgeInsets.symmetric(horizontal: landscape ? 4 : 2),
          onPressed: () => setState(() => _railExpanded = !_railExpanded),
          child: Row(
            children: [
              Image.asset(
                '../godot_app/assets/icons/astryx/${palette.dark ? 'dark/' : ''}icon_80x80.png',
                width: logoSize,
                height: logoSize,
              ),
              if (labelOpacity > 0) ...[
                const SizedBox(width: 14),
                Expanded(
                  child: Opacity(
                    opacity: labelOpacity,
                    child: const Text(
                      'Aether',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 20),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        for (final page in ShellPage.values) ...[
          SizedBox(height: gap),
          AstryxButton(
            key: Key('nav-${page.name}'),
            label: page.title(context),
            selected: page == _page,
            background: page == _page ? palette.subtle : Colors.transparent,
            padding: EdgeInsets.symmetric(horizontal: landscape ? 12 : 10),
            onPressed: () => unawaited(_navigate(page)),
            child: Row(
              children: [
                AstryxIcon(
                  page.icon,
                  color: page == _page ? palette.ink : palette.secondary,
                ),
                if (labelOpacity > 0) ...[
                  SizedBox(width: landscape ? 14 : 22),
                  Expanded(
                    child: Opacity(
                      opacity: labelOpacity,
                      child: Text(
                        page.title(context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: page == _page
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
    return SizedBox(
      width: width,
      child: !landscape
          ? buttons
          : Stack(
              children: [
                Positioned.fill(
                  child: _nativeGlassAvailable
                      ? IosGlassSurface(dark: palette.dark)
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: palette.canvas,
                            borderRadius: BorderRadius.circular(22),
                          ),
                        ),
                ),
                buttons,
              ],
            ),
    );
  }

  Widget _bottomNav(BuildContext context) {
    final palette = AstryxPalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
          child: NavigationBar(
            height: 44,
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 200),
            backgroundColor: palette.surface,
            elevation: 0,
            indicatorColor: Colors.transparent,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
            selectedIndex: _page.index,
            onDestinationSelected: (index) =>
                unawaited(_navigate(ShellPage.values[index])),
            destinations: [
              for (final page in ShellPage.values)
                NavigationDestination(
                  key: Key('nav-${page.name}'),
                  label: page.title(context),
                  icon: AstryxIcon(page.icon),
                  selectedIcon: AstryxIcon('${page.icon}_selected'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
