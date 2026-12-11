import 'package:flutter/material.dart';

import 'astryx.dart';
import 'game_cover_image.dart';
import 'shell_model.dart';

enum ShellPage {
  games('library', 'Games', '游戏库'),
  videos('video', 'Videos', '视频'),
  flash('flash', 'Flash', 'Flash'),
  settings('settings', 'Settings', '设置');

  const ShellPage(this.icon, this.english, this.chinese);
  final String icon;
  final String english;
  final String chinese;

  String title(BuildContext context) => tr(context, english, chinese);
}

enum _GameMenuAction { details, remove }

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.games,
    required this.bottomInset,
    required this.cards,
    required this.busy,
    required this.loading,
    required this.importing,
    this.copyingFromFiles = false,
    required this.folderOnlyImport,
    required this.retryLoad,
    required this.importGame,
    required this.changeDisplay,
    required this.play,
    required this.details,
    required this.coverRevision,
    required this.remove,
  });

  final List<GameEntry> games;
  final double bottomInset;
  final bool cards;
  final bool busy;
  final bool loading;
  final bool importing;
  final bool copyingFromFiles;
  final bool folderOnlyImport;
  final VoidCallback? retryLoad;
  final VoidCallback importGame;
  final ValueChanged<bool> changeDisplay;
  final ValueChanged<GameEntry> play;
  final ValueChanged<GameEntry> details;
  final int Function(GameEntry) coverRevision;
  final ValueChanged<GameEntry> remove;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _search = TextEditingController();
  final _results = ScrollController();
  bool _recent = false;

  bool get _shortLandscape =>
      MediaQuery.orientationOf(context) == Orientation.landscape &&
      MediaQuery.sizeOf(context).height < 500;

  @override
  void dispose() {
    _search.dispose();
    _results.dispose();
    super.dispose();
  }

  void _resetScroll() {
    if (_results.hasClients) _results.jumpTo(0);
  }

  void _clearSearch() {
    _search.clear();
    _resetScroll();
    setState(() {});
  }

  void _setRecent(bool value) {
    if (_recent == value) return;
    _resetScroll();
    setState(() => _recent = value);
  }

  Widget _import() {
    final palette = AstryxPalette.of(context);
    return AstryxButton(
      key: const Key('import-game'),
      primary: true,
      onPressed: widget.busy ? null : widget.importGame,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AstryxIcon('plus', size: 18, color: palette.onAccent),
          const SizedBox(width: 8),
          Text(tr(context, 'Import', '导入')),
        ],
      ),
    );
  }

  Widget _searchBox() => astryxSearchField(
    context,
    key: const Key('search-games'),
    controller: _search,
    hint: tr(context, 'Search games…', '搜索游戏…'),
    onChanged: (_) {
      _resetScroll();
      setState(() {});
    },
    onClear: _clearSearch,
  );

  Widget _displayChoice(bool compact) => astryxChoice(
    context,
    keyPrefix: 'library-view',
    value: widget.cards ? 'cards' : 'list',
    options: [
      for (final (id, label) in [
        ('cards', tr(context, 'Cards', '卡片')),
        ('list', tr(context, 'List', '列表')),
      ])
        (
          id,
          compact
              ? Tooltip(
                  message: label,
                  triggerMode: TooltipTriggerMode.manual,
                  child: AstryxIcon(id, size: 18),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AstryxIcon(id, size: 18),
                    const SizedBox(width: 8),
                    Text(label),
                  ],
                ),
        ),
    ],
    onChanged: widget.loading || widget.retryLoad != null
        ? null
        : (id) => widget.changeDisplay(id == 'cards'),
  );

  Widget _empty(
    String title,
    String description,
    String icon, {
    Widget? action,
  }) {
    final palette = AstryxPalette.of(context);
    final gap = _shortLandscape ? 8.0 : 12.0;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: _shortLandscape ? 12 : 36,
      ),
      child: Column(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: palette.subtle,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: EdgeInsets.all(_shortLandscape ? 10 : 16),
              child: AstryxIcon(
                icon,
                size: _shortLandscape ? 24 : 28,
                color: palette.secondary,
              ),
            ),
          ),
          SizedBox(height: gap),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          SizedBox(height: gap),
          Text(
            description,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (action != null) ...[SizedBox(height: gap), action],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final typography = Theme.of(context).textTheme;
    final query = _search.text.trim().toLowerCase();
    final retryLoad = widget.retryLoad;
    final games = widget.games.where((game) {
      final matches =
          game.title.toLowerCase().contains(query) ||
          game.engineLabel.toLowerCase().contains(query);
      return matches && (!_recent || game.lastPlayed > 0);
    }).toList();
    if (_recent) {
      games.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    }
    final positions = {
      for (final (index, game) in games.indexed) game.path: index,
    };
    int? gameIndex(Key key) => positions[(key as ValueKey<String>).value];

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 636;
        final shortLandscape = _shortLandscape;
        final scaler = MediaQuery.textScalerOf(context);
        final inlineSearch =
            shortLandscape &&
            constraints.maxWidth >= 500 &&
            scaler.scale(typography.headlineSmall!.fontSize!) <= 30;
        final gutter = compact ? 20.0 : 24.0;
        final verticalGutter = shortLandscape ? 10.0 : 14.0;
        final columns =
            ((constraints.maxWidth - 2 * gutter) ~/ (compact ? 154 : 206))
                .clamp(1, 5);
        final cardWidth =
            (constraints.maxWidth - 2 * gutter - 12 * (columns - 1)) / columns;
        final scaledTitle = scaler.scale(typography.titleMedium!.fontSize!);
        final scaledEngine = scaler.scale(typography.bodySmall!.fontSize!);
        final captionHeight =
            scaledTitle * typography.titleMedium!.height! +
            scaledEngine * typography.bodySmall!.height! +
            2;
        final title = Semantics(
          header: true,
          child: Text(
            ShellPage.games.title(context),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: typography.headlineSmall,
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: gutter,
                vertical: shortLandscape ? 10 : 16,
              ),
              child: Row(
                spacing: compact ? 8 : 12,
                children: [
                  if (inlineSearch) ...[
                    title,
                    Expanded(child: _searchBox()),
                  ] else
                    Expanded(child: title),
                  _displayChoice(compact),
                  _import(),
                ],
              ),
            ),
            const Divider(),
            if (!inlineSearch)
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, verticalGutter, gutter, 0),
                child: _searchBox(),
              ),
            if (widget.importing || widget.copyingFromFiles)
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, verticalGutter, gutter, 0),
                child: Column(
                  spacing: 8,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        widget.importing
                            ? tr(
                                context,
                                'Identifying and adding game…',
                                '正在识别并添加游戏…',
                              )
                            : tr(context, 'Copying from Files…', '正在从文件复制…'),
                        style: typography.bodySmall,
                      ),
                    ),
                    const LinearProgressIndicator(),
                  ],
                ),
              ),
            Expanded(
              child: CustomScrollView(
                controller: _results,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      verticalGutter,
                      gutter,
                      0,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: widget.loading
                          ? LinearProgressIndicator(
                              semanticsLabel: tr(
                                context,
                                'Loading game library',
                                '正在读取游戏库',
                              ),
                            )
                          : retryLoad != null
                          ? _empty(
                              tr(
                                context,
                                'Could not load the game library',
                                '无法读取游戏库',
                              ),
                              tr(
                                context,
                                'Try loading your games again.',
                                '请重新读取已添加的游戏。',
                              ),
                              'library',
                              action: TextButton(
                                onPressed: retryLoad,
                                child: Text(tr(context, 'Retry', '重试')),
                              ),
                            )
                          : Column(
                              children: [
                                _filters(games.length),
                                SizedBox(height: shortLandscape ? 8 : 14),
                                if (games.isEmpty &&
                                    !widget.importing &&
                                    !widget.copyingFromFiles)
                                  _emptyResults(query),
                              ],
                            ),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      0,
                      gutter,
                      (shortLandscape ? 20 : 32) + widget.bottomInset,
                    ),
                    sliver: widget.cards
                        ? SliverGrid.builder(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: columns,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                  mainAxisExtent:
                                      (cardWidth - 16) / 1.25 +
                                      20 +
                                      (captionHeight > 48 ? captionHeight : 48),
                                ),
                            findChildIndexCallback: gameIndex,
                            itemCount: games.length,
                            itemBuilder: (_, index) =>
                                _gameTile(games[index], card: true),
                          )
                        : SliverList.builder(
                            findChildIndexCallback: gameIndex,
                            itemCount: games.length,
                            itemBuilder: (_, index) =>
                                _gameTile(games[index], card: false),
                          ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _filters(int count) {
    final palette = AstryxPalette.of(context);
    final typography = Theme.of(context).textTheme;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final (recent, label) in [
                (false, tr(context, 'All games', '全部游戏')),
                (true, tr(context, 'Recently played', '最近游玩')),
              ])
                ChoiceChip(
                  label: Text(label),
                  labelStyle: typography.labelLarge,
                  selected: recent == _recent,
                  selectedColor: palette.subtle,
                  backgroundColor: Colors.transparent,
                  surfaceTintColor: Colors.transparent,
                  showCheckmark: false,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  side: BorderSide.none,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 2,
                  ),
                  onSelected: (_) => _setRecent(recent),
                ),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 96),
          child: Text(
            tr(context, count == 1 ? '1 game' : '$count games', '$count 部游戏'),
            style: typography.bodySmall,
            textAlign: TextAlign.end,
          ),
        ),
      ],
    );
  }

  Widget _emptyResults(String query) {
    if (query.isNotEmpty) {
      return _empty(
        tr(context, 'No matches found', '未找到匹配内容'),
        tr(context, 'Try searching by game name or engine.', '可以尝试搜索游戏名称或引擎。'),
        'search',
        action: TextButton(
          onPressed: _clearSearch,
          child: Text(tr(context, 'Clear search', '清空搜索')),
        ),
      );
    }
    if (_recent && widget.games.isNotEmpty) {
      return _empty(
        tr(context, 'No recently played games', '尚未开始游玩'),
        tr(context, 'Games you play will appear here.', '游玩过的游戏会显示在这里。'),
        'library',
        action: TextButton(
          onPressed: () => _setRecent(false),
          child: Text(tr(context, 'Show all games', '查看全部游戏')),
        ),
      );
    }
    return _empty(
      tr(context, 'No games added yet', '尚未添加任何游戏'),
      widget.folderOnlyImport
          ? tr(context, 'Use Import to add a game folder.', '可通过「导入」添加游戏目录。')
          : tr(
              context,
              'Use Import to add a game folder or archive.',
              '可通过「导入」添加游戏目录或压缩包。',
            ),
      'library',
    );
  }

  Widget _gameTile(GameEntry game, {required bool card}) {
    final palette = AstryxPalette.of(context);
    final cover = GameCoverImage(
      game: game,
      iconSize: card ? 44 : 24,
      small: !card,
      revision: widget.coverRevision(game),
    );
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          game.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 2),
        Text(
          game.engineLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
    final menu = PopupMenuButton<_GameMenuAction>(
      enabled: !widget.busy,
      tooltip: tr(context, 'Manage game', '管理游戏'),
      onSelected: (action) => switch (action) {
        _GameMenuAction.details => widget.details(game),
        _GameMenuAction.remove => widget.remove(game),
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: _GameMenuAction.details,
          child: Text(tr(context, 'Game details', '游戏详情')),
        ),
        PopupMenuItem(
          value: _GameMenuAction.remove,
          child: Text(tr(context, 'Remove from library', '从游戏库移除')),
        ),
      ],
      icon: const Icon(Icons.more_horiz, size: 20),
    );
    return Padding(
      key: ValueKey(game.path),
      padding: card ? EdgeInsets.zero : const EdgeInsets.only(bottom: 4),
      child: Material(
        color: palette.surface.withValues(alpha: 0.9),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: card ? palette.border : Colors.transparent),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('play-${game.path}'),
          onTap: widget.busy ? null : () => widget.play(game),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: card
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AspectRatio(
                        aspectRatio: 5 / 4,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            cover,
                            PositionedDirectional(
                              end: 8,
                              bottom: 8,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: palette.accent,
                                  shape: BoxShape.circle,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: AstryxIcon(
                                    'play',
                                    size: 14,
                                    color: palette.onAccent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(child: title),
                          menu,
                        ],
                      ),
                    ],
                  )
                : Row(
                    children: [
                      SizedBox.square(dimension: 48, child: cover),
                      const SizedBox(width: 12),
                      Expanded(child: title),
                      menu,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
