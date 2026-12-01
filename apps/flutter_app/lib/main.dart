import 'dart:async';

import 'package:aether_ios_tab_bar/aether_ios_tab_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'astryx.dart';
import 'game_details_page.dart';
import 'library_page.dart';
import 'runtime_player.dart';
import 'settings_page.dart';
import 'shell_model.dart';

void main() => runApp(const AetherPlayerApp());

class AetherPlayerApp extends StatefulWidget {
  const AetherPlayerApp({super.key, this.chooseFolder});

  final Future<String?> Function()? chooseFolder;

  @override
  State<AetherPlayerApp> createState() => _AetherPlayerAppState();
}

class _AetherPlayerAppState extends State<AetherPlayerApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  ShellData _data = const ShellData();
  Appearance? _draft;
  ShellPage _page = ShellPage.games;
  GameEntry? _playing;
  bool _railExpanded = false;
  bool _loading = true;
  bool _busy = false;
  bool _confirmingNavigation = false;
  bool _nativeGlassAvailable = false;
  bool _frontCameraOnRight = false;
  StreamSubscription<bool>? _cameraPosition;
  List<Uint8List>? _tabImages;

  bool get _dirty => _draft != null && _draft != _data.appearance;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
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
      if (mounted) setState(() => _data = data);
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

  void _notify(String message) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _messenger.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<bool> _navigate(BuildContext context, ShellPage page) async {
    if (_page == page) return true;
    if (_busy || _confirmingNavigation) return false;
    if (_dirty) {
      _confirmingNavigation = true;
      try {
        final confirmed = await _confirm(
          context,
          tr(context, 'Discard changes?', '放弃更改？'),
          tr(context, 'Your unsaved settings will be lost.', '尚未保存的设置将丢失。'),
          tr(context, 'Discard', '放弃'),
        );
        if (!mounted || !confirmed) return false;
      } finally {
        _confirmingNavigation = false;
      }
    }
    setState(() {
      _draft = null;
      _page = page;
    });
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

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final Map<String, String>? folder;
      if (widget.chooseFolder case final choose?) {
        final path = await choose();
        folder = path == null ? null : {'path': path};
      } else {
        folder = await runtimeChannel.invokeMapMethod<String, String>(
          'chooseFolder',
        );
      }
      if (folder == null || !mounted) return;
      final details = await runtimeChannel.invokeMapMethod<String, String>(
        'inspect',
        folder,
      );
      if (details == null || !mounted) return;
      final path = folder['path']!;
      final old = _data.games.where((game) => game.path == path).firstOrNull;
      final game = GameEntry(
        path: path,
        title: old?.title ?? details['title']!,
        runtime: details['runtime']!,
        bookmark: folder['bookmark'],
        lastPlayed: old?.lastPlayed ?? 0,
      );
      await _save(
        ShellData(
          appearance: _data.appearance,
          cards: _data.cards,
          games: [
            for (final entry in _data.games)
              if (entry.path != path) entry,
            game,
          ],
        ),
      );
    } on PlatformException catch (error) {
      if (mounted) _notify(error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _save(ShellData next) async {
    try {
      await next.save();
      if (mounted) setState(() => _data = next);
      return true;
    } on PlatformException catch (error) {
      _notify(error.message ?? error.code);
      return false;
    }
  }

  Future<void> _changeDisplay(bool cards) async {
    if (_busy || _data.cards == cards) return;
    setState(() => _busy = true);
    await _save(
      ShellData(appearance: _data.appearance, cards: cards, games: _data.games),
    );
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
    if (!mounted || !confirmed) return;
    setState(() => _busy = true);
    await _save(
      ShellData(
        appearance: _data.appearance,
        cards: _data.cards,
        games: _data.games.where((entry) => entry.path != game.path).toList(),
      ),
    );
    if (mounted) setState(() => _busy = false);
  }

  void _showGameDetails(BuildContext context, GameEntry game) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) => GameDetailsPage(
          game: game,
          rename: (title) =>
              _updateGame(game, (current) => current.copyWith(title: title)),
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
        ShellData(
          appearance: _data.appearance,
          cards: _data.cards,
          games: _data.games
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

  Future<void> _saveAppearance(BuildContext context, Appearance draft) async {
    if (_busy) return;
    setState(() => _busy = true);
    if (await _save(
          ShellData(appearance: draft, cards: _data.cards, games: _data.games),
        ) &&
        context.mounted) {
      _notify(tr(context, 'Settings saved', '设置已保存'));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final appearance = _draft ?? _data.appearance;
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
            final bottomInset = showGlass ? IosTabBar.height : 0.0;
            final content = _page == ShellPage.settings
                ? SettingsPage(
                    value: appearance,
                    changed: (value) => setState(() => _draft = value),
                    dirty: _dirty,
                    busy: _busy,
                    save: () => unawaited(_saveAppearance(context, appearance)),
                    cancel: () => setState(() => _draft = null),
                    games: _data.games.length,
                    bottomInset: bottomInset,
                  )
                : LibraryPage(
                    page: _page,
                    games: _data.games,
                    bottomInset: bottomInset,
                    cards: _data.cards,
                    busy: _busy || _loading,
                    importGame: () => unawaited(_import()),
                    changeDisplay: (value) => unawaited(_changeDisplay(value)),
                    play: (game) => setState(() => _playing = game),
                    details: (game) => _showGameDetails(context, game),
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
                      child: IosTabBar(
                        labels: [
                          for (final page in ShellPage.values)
                            page.title(context),
                        ],
                        icons: tabImages.take(ShellPage.values.length).toList(),
                        selectedIcons: tabImages
                            .skip(ShellPage.values.length)
                            .toList(),
                        selectedIndex: _page.index,
                        dark: palette.dark,
                        deferSelection: _busy || _dirty,
                        onSelected: (index) =>
                            _navigate(context, ShellPage.values[index]),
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
                        _bottomNav(context),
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
            onPressed: () => unawaited(_navigate(context, page)),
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
                unawaited(_navigate(context, ShellPage.values[index])),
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
