import 'package:flutter/material.dart';

import 'astryx.dart';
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
    required this.page,
    required this.games,
    required this.bottomInset,
    required this.cards,
    required this.busy,
    required this.importGame,
    required this.changeDisplay,
    required this.play,
    required this.details,
    required this.remove,
  });

  final ShellPage page;
  final List<GameEntry> games;
  final double bottomInset;
  final bool cards;
  final bool busy;
  final VoidCallback importGame;
  final ValueChanged<bool> changeDisplay;
  final ValueChanged<GameEntry> play;
  final ValueChanged<GameEntry> details;
  final ValueChanged<GameEntry> remove;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  final _search = TextEditingController();
  bool _recent = false;

  bool get _shortLandscape =>
      MediaQuery.orientationOf(context) == Orientation.landscape &&
      MediaQuery.sizeOf(context).height < 500;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _import({Key? key}) {
    final palette = AstryxPalette.of(context);
    return AstryxButton(
      key: key,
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

  Widget _searchBox() {
    final palette = AstryxPalette.of(context);
    final edge = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: palette.inputBorder),
    );
    return SizedBox(
      height: 44,
      child: TextField(
        key: const Key('search-games'),
        controller: _search,
        onChanged: (_) => setState(() {}),
        cursorColor: palette.ink,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: tr(context, 'Search games…', '搜索游戏…'),
          hintStyle: TextStyle(color: palette.secondary, fontSize: 14),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 12,
          ),
          enabledBorder: edge,
          focusedBorder: edge.copyWith(
            borderSide: BorderSide(color: palette.focus, width: 2),
          ),
          suffixIcon: _search.text.isEmpty
              ? Center(
                  widthFactor: 1,
                  child: AstryxIcon(
                    'search',
                    size: 20,
                    color: palette.secondary,
                  ),
                )
              : IconButton(
                  tooltip: tr(context, 'Clear search', '清空搜索'),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(_search.clear),
                ),
        ),
      ),
    );
  }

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
    onChanged: (id) => widget.changeDisplay(id == 'cards'),
  );

  Widget _empty(
    String title,
    String description,
    String icon, {
    Widget? action,
  }) {
    final palette = AstryxPalette.of(context);
    final gap = _shortLandscape ? 10.0 : 16.0;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: _shortLandscape ? 16 : 48,
      ),
      child: Column(
        children: [
          AstryxIcon(
            icon,
            size: _shortLandscape ? 36 : 44,
            color: palette.secondary,
          ),
          SizedBox(height: gap),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
          SizedBox(height: gap),
          Text(
            description,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: palette.secondary),
          ),
          if (action != null) ...[SizedBox(height: gap), action],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    final gamesPage = widget.page == ShellPage.games;
    final query = _search.text.trim().toLowerCase();
    final games = widget.games.where((game) {
      final matches =
          game.title.toLowerCase().contains(query) ||
          game.engineLabel.toLowerCase().contains(query);
      return matches && (!_recent || game.lastPlayed > 0);
    }).toList();
    if (_recent) {
      games.sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 636;
        final shortLandscape = _shortLandscape;
        final inlineSearch =
            gamesPage &&
            shortLandscape &&
            constraints.maxWidth >= 500 &&
            MediaQuery.textScalerOf(context).scale(24) <= 30;
        final gutter = compact ? 20.0 : 24.0;
        final verticalGutter = shortLandscape ? 12.0 : gutter;
        final title = Text(
          widget.page.title(context),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 16,
                vertical: shortLandscape ? 10 : 16,
              ),
              child: Row(
                children: [
                  if (inlineSearch) ...[
                    title,
                    const SizedBox(width: 16),
                    Expanded(child: _searchBox()),
                    const SizedBox(width: 12),
                  ] else
                    Expanded(child: title),
                  if (gamesPage) ...[
                    _displayChoice(compact),
                    SizedBox(width: compact ? 8 : 12),
                    _import(key: const Key('import-game')),
                  ],
                ],
              ),
            ),
            const Divider(),
            if (gamesPage && !inlineSearch)
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, verticalGutter, gutter, 0),
                child: _searchBox(),
              ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  verticalGutter,
                  gutter,
                  (shortLandscape ? 20 : 32) + widget.bottomInset,
                ),
                children: [
                  if (gamesPage) ...[
                    Row(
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
                                  labelStyle: TextStyle(
                                    color: palette.ink,
                                    fontFamily: 'Figtree',
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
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
                                  labelPadding: const EdgeInsets.symmetric(
                                    vertical: 2,
                                  ),
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (_) =>
                                      setState(() => _recent = recent),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          tr(
                            context,
                            '${games.length} games',
                            '${games.length} 部游戏',
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.secondary,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: shortLandscape ? 12 : (compact ? 24 : 32)),
                    if (games.isEmpty)
                      if (query.isNotEmpty)
                        _empty(
                          tr(context, 'No matches found', '未找到匹配内容'),
                          tr(
                            context,
                            'Try another keyword or clear the search field',
                            '请尝试其他关键词或清空搜索框',
                          ),
                          'search',
                        )
                      else if (_recent)
                        _empty(
                          tr(context, 'Your next story awaits', '尚未开始游玩'),
                          tr(
                            context,
                            'Games you play will appear here.',
                            '开始一个游戏后，会在这里找到它。',
                          ),
                          'library',
                        )
                      else
                        _empty(
                          tr(context, 'No games added yet', '尚未添加任何游戏'),
                          tr(
                            context,
                            'Tap Import to choose a visual novel folder',
                            '点击「导入」选择视觉小说目录',
                          ),
                          'library',
                          action: _import(),
                        )
                    else if (widget.cards)
                      _gameGrid(games, compact)
                    else
                      for (final game in games) _gameTile(game, card: false),
                  ] else
                    _empty(
                      widget.page.title(context),
                      tr(
                        context,
                        'Playback is unavailable in this preview.',
                        '当前预览版暂未接入此类媒体的播放。',
                      ),
                      widget.page.icon,
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _gameGrid(List<GameEntry> games, bool compact) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth ~/ (compact ? 154 : 206)).clamp(
          1,
          5,
        );
        final width = (constraints.maxWidth - 12 * (columns - 1)) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final game in games)
              SizedBox(width: width, child: _gameTile(game, card: true)),
          ],
        );
      },
    );
  }

  Widget _gameTile(GameEntry game, {required bool card}) {
    final palette = AstryxPalette.of(context);
    final cover = DecoratedBox(
      decoration: BoxDecoration(
        color: palette.subtle,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Center(
        child: AstryxIcon(
          'library',
          size: card ? 44 : 24,
          color: palette.secondary,
        ),
      ),
    );
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          game.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 2),
        Text(
          game.engineLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: palette.secondary),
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
                      AspectRatio(aspectRatio: 5 / 4, child: cover),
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
