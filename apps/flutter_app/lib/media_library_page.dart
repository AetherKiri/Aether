import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'flash_player_page.dart';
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
  });

  final double bottomInset;
  final MediaLibraryKind kind;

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
  bool _canPlay = false;
  bool _loading = true;
  bool _busy = false;
  String? _loadError;

  bool get _flash => widget.kind == MediaLibraryKind.flash;
  MethodChannel get _channel => _flash ? flashChannel : videoChannel;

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
    } on PlatformException catch (error) {
      debugPrint('Could not query video playback availability: ${error.code}');
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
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
      });
    } on MissingPluginException {
      if (!mounted || request != _request) return;
      setState(() {
        _available = false;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _entries = const [];
        _loadError = error.code;
        _loading = false;
      });
    }
  }

  void _queryChanged() {
    _debounce?.cancel();
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: 180), _refresh);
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
      _loading = true;
      _loadError = null;
    });
    unawaited(_refresh());
  }

  Future<void> _run(String method, [Map<String, String>? location]) async {
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod<Object?>(method, location);
      if (mounted) await _refresh();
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
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AstryxIcon('plus', size: 18),
          const SizedBox(width: 6),
          Text(tr(context, 'Import', '导入')),
        ],
      ),
    ),
  );

  Widget _searchField() => TextField(
    key: Key(_flash ? 'search-flash' : 'search-videos'),
    controller: _search,
    onChanged: (_) => _queryChanged(),
    decoration: InputDecoration(
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      hintText: _flash
          ? tr(context, 'Search Flash games…', '搜索 Flash 游戏…')
          : tr(context, 'Search videos…', '搜索视频…'),
      prefixIcon: const Icon(Icons.search),
      suffixIcon: _search.text.isEmpty
          ? null
          : IconButton(
              tooltip: tr(context, 'Clear search', '清空搜索'),
              icon: const Icon(Icons.close),
              onPressed: () {
                _search.clear();
                _queryChanged();
              },
            ),
    ),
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
        : _canPlay
        ? () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => _flash
                  ? FlashPlayerPage(
                      channel: flashChannel,
                      title: entry.name,
                      location: entry.location,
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

  Widget _empty() => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Text(
        !_available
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
            : _loadError != null
            ? _message(_loadError!)
            : _search.text.trim().isNotEmpty
            ? _flash
                  ? tr(context, 'No matching Flash games.', '没有匹配的 Flash 游戏。')
                  : tr(context, 'No matching videos.', '没有匹配的视频。')
            : _flash
            ? tr(context, 'No Flash games yet.', '暂无 Flash 游戏。')
            : tr(context, 'No videos yet.', '暂无视频。'),
        textAlign: TextAlign.center,
        style: TextStyle(color: AstryxPalette.of(context).secondary),
      ),
    ),
  );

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
                child: Text(
                  _flash ? 'Flash' : tr(context, 'Videos', '视频'),
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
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
        if (_flash && _available && !_loading && !_canPlay)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              tr(
                context,
                'Flash playback is unavailable in this preview.',
                '此预览暂未提供 Flash 播放。',
              ),
            ),
          ),
        if (_available)
          Padding(
            padding: EdgeInsets.fromLTRB(16, compact ? 8 : 12, 16, 4),
            child: _searchField(),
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
              ? _empty()
              : ListView.builder(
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
