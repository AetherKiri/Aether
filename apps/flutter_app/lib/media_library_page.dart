import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'flash_player_page.dart';
import 'shell_model.dart';
import 'video_player_page.dart';

const flashChannel = MethodChannel('aether/flash_library');

enum MediaLibraryKind { video, flash }

class _Entry {
  _Entry(Map<Object?, Object?> entry)
    : source = entry['source'] as String,
      relative = entry['relative'] as String,
      name = entry['name'] as String,
      fileName = entry['fileName'] as String,
      directory = entry['isDirectory'] == true,
      removable = entry['removable'] == true;

  final String source;
  final String relative;
  final String name;
  final String fileName;
  final bool directory;
  final bool removable;

  Map<String, String> get location => {'source': source, 'relative': relative};
}

class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({
    super.key,
    required this.bottomInset,
    this.kind = MediaLibraryKind.video,
    this.playback = defaultPlaybackPreferences,
    this.active = true,
  });

  final double bottomInset;
  final MediaLibraryKind kind;
  final PlaybackPreferences playback;
  final bool active;

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage> {
  final _search = TextEditingController();
  final _folders = <_Entry>[];
  late final AppLifecycleListener _lifecycle;
  List<_Entry> _entries = const [];
  Timer? _debounce;
  int _request = 0;
  bool _available = true;
  bool? _canPlay;
  bool _loading = true;
  bool _busy = false;
  bool _searchPending = false;
  String? _loadError;

  bool get _flash => widget.kind == MediaLibraryKind.flash;
  MethodChannel get _channel => _flash ? flashChannel : videoChannel;
  bool get _canImportLegacy =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.iOS ||
        TargetPlatform.macOS ||
        TargetPlatform.android => true,
        _ => false,
      };

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_refresh()));
    unawaited(_refresh());
    unawaited(_loadPlaybackAvailability());
  }

  Future<void> _loadPlaybackAvailability() async {
    try {
      final available = await _channel.invokeMethod<bool>('playbackAvailable');
      if (mounted) setState(() => _canPlay = available ?? false);
    } on MissingPluginException {
      // The catalog can be available without a playback adapter.
      if (mounted) setState(() => _canPlay = false);
    } on PlatformException catch (error) {
      debugPrint('Could not query media playback availability: ${error.code}');
      if (mounted) setState(() => _canPlay = false);
    }
  }

  @override
  void didUpdateWidget(covariant MediaLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) unawaited(_refresh());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    _debounce?.cancel();
    final request = ++_request;
    try {
      final entries = await _channel.invokeListMethod<Map<Object?, Object?>>(
        'list',
        {
          if (_folders.isNotEmpty) ..._folders.last.location,
          'query': _search.text,
        },
      );
      if (!mounted || request != _request) return;
      setState(() {
        _entries = entries?.map(_Entry.new).toList() ?? const [];
        _loadError = null;
        _loading = false;
        _searchPending = false;
      });
    } on MissingPluginException {
      if (!mounted || request != _request) return;
      setState(() {
        _available = false;
        _loading = false;
        _searchPending = false;
      });
    } on PlatformException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _entries = const [];
        _loadError = error.code;
        _loading = false;
        _searchPending = false;
      });
    }
  }

  void _queryChanged() {
    _debounce?.cancel();
    _request++;
    setState(() {
      _searchPending = true;
      _loadError = null;
    });
    _debounce = Timer(const Duration(milliseconds: 180), _refresh);
  }

  void _clearSearch() {
    _search.clear();
    _queryChanged();
    unawaited(_refresh());
  }

  void _changeFolder(_Entry? entry) {
    _debounce?.cancel();
    setState(() {
      if (entry == null) {
        _folders.removeLast();
      } else {
        _folders.add(entry);
      }
      _search.clear();
      _entries = const [];
      _searchPending = false;
      _loading = true;
      _loadError = null;
    });
    unawaited(_refresh());
  }

  Future<void> _run(String method, [Map<String, String>? location]) async {
    setState(() => _busy = true);
    try {
      final result = await _channel.invokeMethod<Object?>(method, location);
      if (!mounted) return;
      await _refresh();
      if (mounted &&
          result == true &&
          (method == 'importLegacyMedia' ||
              method == 'importLegacyMediaBackup')) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                context,
                'Legacy records loaded. To grant access again, import the original files or folder.',
                '已载入旧版记录。如需重新授权，请导入原来的文件或目录。',
              ),
            ),
          ),
        );
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_message(error.code))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(String code) => switch (code) {
    'legacy_media_unavailable' => tr(
      context,
      'Choose a valid media backup file or a folder of legacy records.',
      '请选择有效的媒体备份文件或包含旧版记录的目录。',
    ),
    'unsupported_flash' => tr(
      context,
      'Choose a Flash SWF file.',
      '请选择 Flash SWF 文件。',
    ),
    'unsupported_video' => tr(
      context,
      'Choose a supported video file.',
      '请选择受支持的视频文件。',
    ),
    'video_location_unavailable' => tr(
      context,
      'The selected file or folder could not be opened.',
      '无法打开所选文件或目录。',
    ),
    _ =>
      _flash
          ? tr(
              context,
              'The Flash library could not be opened.',
              '无法打开 Flash 库。',
            )
          : tr(context, 'The video library could not be opened.', '无法打开视频库。'),
  };

  Widget _importMenu() => PopupMenuButton<String>(
    key: Key(_flash ? 'import-flash' : 'import-video'),
    enabled: !_busy,
    tooltip: tr(context, 'Import', '导入'),
    onSelected: (action) => unawaited(_run(action)),
    itemBuilder: (context) => [
      PopupMenuItem(
        value: 'importFile',
        child: Text(_flash ? 'Flash SWF' : tr(context, 'Video file', '视频文件')),
      ),
      PopupMenuItem(
        value: 'importFolder',
        child: Text(tr(context, 'Folder', '目录')),
      ),
      if (_canImportLegacy) ...[
        PopupMenuItem(
          value: 'importLegacyMediaBackup',
          child: Text(tr(context, 'Import media backup', '导入媒体备份')),
        ),
        PopupMenuItem(
          value: 'importLegacyMedia',
          child: Text(tr(context, 'Import legacy records', '导入旧版记录')),
        ),
      ],
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AstryxIcon('plus', size: 18),
          const SizedBox(width: 6),
          Text(
            tr(context, 'Import', '导入'),
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ],
      ),
    ),
  );

  Widget _searchField() => astryxSearchField(
    context,
    key: Key(_flash ? 'search-flash' : 'search-videos'),
    controller: _search,
    hint: _flash
        ? tr(context, 'Search Flash games…', '搜索 Flash 游戏…')
        : tr(context, 'Search videos…', '搜索视频…'),
    onChanged: (_) => _queryChanged(),
    onSubmitted: (_) {
      if (_debounce?.isActive == true) unawaited(_refresh());
    },
    onClear: _clearSearch,
  );

  Widget _entryTile(_Entry entry) => ListTile(
    leading: entry.directory
        ? const Icon(Icons.folder_outlined)
        : AstryxIcon(_flash ? 'flash' : 'video', size: 22),
    title: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: entry.directory
        ? null
        : Text(entry.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
    onTap: entry.directory
        ? () => _changeFolder(entry)
        : _canPlay == true
        ? () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => _flash
                  ? FlashPlayerPage(
                      channel: flashChannel,
                      title: entry.name,
                      location: entry.location,
                      preferences: widget.playback,
                    )
                  : VideoPlayerPage(
                      title: entry.name,
                      location: entry.location,
                    ),
            ),
          )
        : null,
    trailing: entry.removable
        ? PopupMenuButton<bool>(
            enabled: !_busy,
            tooltip: _flash
                ? tr(context, 'Manage Flash game', '管理 Flash 游戏')
                : tr(context, 'Manage video', '管理视频'),
            onSelected: (_) => unawaited(_run('remove', entry.location)),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: true,
                child: Text(tr(context, 'Remove from library', '从库中移除')),
              ),
            ],
          )
        : const Icon(Icons.chevron_right),
  );

  Widget _empty() {
    final searching = _search.text.trim().isNotEmpty;
    final error = _loadError;
    final description = !_available
        ? _flash
              ? tr(
                  context,
                  'The Flash library is unavailable on this platform.',
                  '此平台暂未接入 Flash 库。',
                )
              : tr(
                  context,
                  'Videos are unavailable on this platform.',
                  '此平台暂未接入视频库。',
                )
        : error != null
        ? _message(error)
        : searching
        ? _flash
              ? tr(context, 'No matching Flash games.', '没有匹配的 Flash 游戏。')
              : tr(context, 'No matching videos.', '没有匹配的视频。')
        : _flash
        ? tr(context, 'No Flash games yet.', '尚未添加 Flash 游戏。')
        : tr(context, 'No videos yet.', '尚未添加视频。');
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Text(
              description,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (error != null)
              TextButton(
                onPressed: () {
                  setState(() => _loading = true);
                  unawaited(_refresh());
                },
                child: Text(tr(context, 'Retry', '重试')),
              )
            else if (searching)
              TextButton(
                onPressed: _clearSearch,
                child: Text(tr(context, 'Clear search', '清空搜索')),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact =
        MediaQuery.orientationOf(context) == Orientation.landscape &&
        MediaQuery.sizeOf(context).height < 500;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: compact ? 8 : 12,
          ),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    _flash ? 'Flash' : tr(context, 'Videos', '视频'),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
              ),
              if (_available) ...[
                IconButton(
                  tooltip: _flash
                      ? tr(context, 'Refresh Flash games', '刷新 Flash 游戏')
                      : tr(context, 'Refresh videos', '刷新视频'),
                  onPressed: _busy ? null : _refresh,
                  icon: const Icon(Icons.refresh, size: 20),
                ),
                _importMenu(),
              ],
            ],
          ),
        ),
        const Divider(),
        if (_available && !_loading && _canPlay == false)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              _flash
                  ? tr(
                      context,
                      'Flash playback is unavailable in this preview.',
                      '此预览暂未提供 Flash 播放。',
                    )
                  : tr(
                      context,
                      'Video playback is unavailable in this build.',
                      '此构建暂未提供视频播放。',
                    ),
            ),
          ),
        if (_available)
          Padding(
            padding: EdgeInsets.fromLTRB(16, compact ? 8 : 12, 16, 4),
            child: _searchField(),
          ),
        if (_searchPending)
          LinearProgressIndicator(
            semanticsLabel: tr(context, 'Searching', '正在搜索'),
          ),
        if (_folders.isNotEmpty)
          Row(
            children: [
              BackButton(onPressed: () => _changeFolder(null)),
              Expanded(
                child: Text(
                  _folders.map((folder) => folder.name).join(' / '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _entries.isEmpty
              ? (_searchPending ? const SizedBox.shrink() : _empty())
              : ListView.builder(
                  primary: false,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.only(bottom: widget.bottomInset + 16),
                  itemCount: _entries.length,
                  itemBuilder: (context, index) => _entryTile(_entries[index]),
                ),
        ),
      ],
    );
  }
}
