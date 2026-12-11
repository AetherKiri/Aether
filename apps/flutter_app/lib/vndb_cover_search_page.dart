import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';
import 'vndb_cover.dart';

class VndbCoverSearchPage extends StatefulWidget {
  const VndbCoverSearchPage({super.key, required this.game});

  final GameEntry game;

  @override
  State<VndbCoverSearchPage> createState() => _VndbCoverSearchPageState();
}

class _VndbCoverSearchPageState extends State<VndbCoverSearchPage> {
  late final _query = TextEditingController(text: widget.game.title);
  VndbCoverClient? _searchClient;
  VndbCoverClient? _downloadClient;
  final _thumbnails = <Uri, Future<Uint8List?>>{};
  List<VndbCover> _results = const [];
  bool _searching = false;
  bool _saving = false;
  String? _downloading;
  String? _message;

  @override
  void dispose() {
    _query.dispose();
    _searchClient?.close();
    _downloadClient?.close();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _query.text.trim();
    if (query.isEmpty || _saving) return;
    FocusScope.of(context).unfocus();
    _searchClient?.close();
    _downloadClient?.close();
    _downloadClient = null;
    final client = _searchClient = VndbCoverClient();
    setState(() {
      _thumbnails.clear();
      _results = const [];
      _downloading = null;
      _message = null;
      _searching = true;
    });
    try {
      final results = await client.search(query);
      if (!mounted || _searchClient != client) return;
      setState(() {
        _results = results;
        if (results.isEmpty) {
          _message = tr(
            context,
            'No covers found. Try another title.',
            '没有找到封面，请尝试其他名称。',
          );
        }
      });
    } catch (_) {
      if (!mounted || _searchClient != client) return;
      setState(
        () => _message = tr(context, 'Search failed. Try again.', '搜索失败，请重试。'),
      );
    } finally {
      if (mounted && _searchClient == client) {
        setState(() => _searching = false);
      }
    }
  }

  Future<Uint8List?> _thumbnail(VndbCover cover) async {
    try {
      return await _searchClient?.image(cover.thumbnail, thumbnail: true);
    } catch (_) {
      return null;
    }
  }

  Future<void> _select(VndbCover cover) async {
    if (_saving || _downloading == cover.id) return;
    _downloadClient?.close();
    final client = _downloadClient = VndbCoverClient();
    setState(() {
      _downloading = cover.id;
      _message = null;
    });
    try {
      final bytes = await client.image(cover.image);
      if (!mounted || _downloadClient != client) return;
      setState(() => _saving = true);
      await runtimeChannel.invokeMethod<void>('saveCoverImage', {
        ...widget.game.folder,
        'imageData': bytes,
        'vndbId': cover.id,
      });
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted || _downloadClient != client) return;
      setState(() {
        _message = error is PlatformException || error is MissingPluginException
            ? tr(
                context,
                'Could not save this cover. Retry or select another.',
                '无法保存封面，请重试或选择其他结果。',
              )
            : tr(
                context,
                'Could not download this cover. Try again.',
                '封面下载失败，请重试。',
              );
      });
    } finally {
      if (_downloadClient == client) {
        client.close();
        _downloadClient = null;
        if (mounted) {
          setState(() {
            _downloading = null;
            _saving = false;
          });
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: palette.surface,
        appBar: AppBar(title: Text(tr(context, 'Search VNDB', 'VNDB 搜索'))),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('vndb-cover-query'),
                            controller: _query,
                            maxLength: 160,
                            decoration: InputDecoration(
                              labelText: tr(
                                context,
                                'Game title or VNDB ID',
                                '游戏名称或 VNDB ID',
                              ),
                              border: const OutlineInputBorder(),
                              counterText: '',
                            ),
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) => _search(),
                          ),
                        ),
                        const SizedBox(width: 12),
                        FilledButton(
                          onPressed: _saving || _query.text.trim().isEmpty
                              ? null
                              : _search,
                          child: Text(tr(context, 'Search', '搜索')),
                        ),
                      ],
                    ),
                  ),
                  if (_searching || _downloading != null)
                    const LinearProgressIndicator(),
                  if (_message case final String message)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Semantics(liveRegion: true, child: Text(message)),
                    ),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      itemCount: _results.length,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      separatorBuilder: (_, _) => const Divider(),
                      itemBuilder: (context, index) {
                        final cover = _results[index];
                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 8,
                          ),
                          leading: SizedBox(
                            width: 54,
                            height: 72,
                            child: FutureBuilder<Uint8List?>(
                              future: _thumbnails.putIfAbsent(
                                cover.thumbnail,
                                () => _thumbnail(cover),
                              ),
                              builder: (context, snapshot) =>
                                  switch (snapshot.data) {
                                    final bytes? => Image.memory(
                                      bytes,
                                      fit: BoxFit.contain,
                                      cacheWidth: 144,
                                      excludeFromSemantics: true,
                                      errorBuilder: (_, _, _) =>
                                          const Icon(Icons.image_outlined),
                                    ),
                                    _ => const Icon(Icons.image_outlined),
                                  },
                            ),
                          ),
                          title: Text(cover.title),
                          subtitle: Text(cover.id),
                          trailing: _downloading == cover.id
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.chevron_right),
                          minTileHeight: 92,
                          onTap: _saving ? null : () => _select(cover),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
