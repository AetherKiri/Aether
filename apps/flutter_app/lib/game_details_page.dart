import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'game_cover_image.dart';
import 'game_save_actions.dart';
import 'shell_model.dart';

class GameDetailsPage extends StatefulWidget {
  const GameDetailsPage({
    super.key,
    required this.game,
    required this.rename,
    required this.setLaunchFile,
    required this.coverChanged,
    required this.recordSaveBackup,
  });

  final GameEntry game;
  final Future<bool> Function(String) rename;
  final Future<bool> Function(String) setLaunchFile;
  final VoidCallback coverChanged;
  final Future<bool> Function(String) recordSaveBackup;

  @override
  State<GameDetailsPage> createState() => _GameDetailsPageState();
}

class _GameDetailsPageState extends State<GameDetailsPage> {
  late String _title = widget.game.title;
  late String _launchFile = widget.game.launchFile ?? '';
  bool _saving = false;
  int _coverRevision = 0;
  bool _canSelectLaunchFile = false;
  List<String> _suggestions = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadLaunchFileOptions());
  }

  Future<void> _loadLaunchFileOptions() async {
    try {
      final options = await runtimeChannel.invokeMapMethod<String, Object?>(
        'launchFileOptions',
        widget.game.folder,
      );
      if (options == null || !mounted) return;
      setState(() {
        _canSelectLaunchFile = options['canSelect'] == true;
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
        final args = widget.game.folder;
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

  Future<void> _changeCover({required bool clear}) async {
    setState(() => _saving = true);
    try {
      final args = widget.game.folder;
      if (!clear) {
        final picked = await runtimeChannel.invokeMapMethod<String, String>(
          'chooseCover',
          args,
        );
        if (picked == null || !mounted) return;
        if (picked['path'] case final path?) args['sourcePath'] = path;
        if (picked['bookmark'] case final bookmark?) {
          args['sourceBookmark'] = bookmark;
        }
      }
      await runtimeChannel.invokeMethod<void>(
        clear ? 'clearCover' : 'saveCover',
        args,
      );
      widget.coverChanged();
      if (mounted) setState(() => _coverRevision++);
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
      if (mounted) setState(() => _saving = false);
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

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: Text(tr(context, 'Game details', '游戏详情'))),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              children: [
                Card(
                  color: palette.surface,
                  elevation: 0,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      children: [
                        ListTile(
                          title: Text(
                            _title,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          subtitle: Text(widget.game.engineLabel),
                          trailing: TextButton(
                            onPressed: _saving ? null : _rename,
                            child: Text(tr(context, 'Rename', '重命名')),
                          ),
                        ),
                        const Divider(indent: 16, endIndent: 16),
                        ListTile(
                          title: Text(tr(context, 'Location', '位置')),
                          subtitle: SelectableText(widget.game.path),
                        ),
                        ListTile(
                          title: Text(tr(context, 'Launch file', '启动文件')),
                          subtitle: Text(
                            _launchFile.isEmpty
                                ? tr(context, 'Detect automatically', '目录自动检测')
                                : _launchFile,
                          ),
                        ),
                        if (_canSelectLaunchFile)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Wrap(
                                children: [
                                  TextButton(
                                    onPressed: _saving
                                        ? null
                                        : () => _changeLaunchFile(reset: false),
                                    child: Text(
                                      tr(
                                        context,
                                        'Change launch file',
                                        '切换启动文件',
                                      ),
                                    ),
                                  ),
                                  if (_launchFile.isNotEmpty)
                                    TextButton(
                                      onPressed: _saving
                                          ? null
                                          : () =>
                                                _changeLaunchFile(reset: true),
                                      child: Text(
                                        tr(
                                          context,
                                          'Restore auto-detection',
                                          '恢复自动检测',
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (defaultTargetPlatform == TargetPlatform.macOS ||
                    defaultTargetPlatform == TargetPlatform.iOS)
                  GameSaveActions(
                    game: widget.game.copyWith(
                      title: _title,
                      launchFile: _launchFile,
                    ),
                    busy: _saving,
                    onBusyChanged: (busy) => setState(() => _saving = busy),
                    recordSaveBackup: widget.recordSaveBackup,
                  ),
                Card(
                  color: palette.surface,
                  elevation: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: _saving
                                  ? null
                                  : () => _changeCover(clear: false),
                              child: Text(tr(context, 'Set cover', '设置封面')),
                            ),
                            TextButton(
                              onPressed: _saving
                                  ? null
                                  : () => _changeCover(clear: true),
                              child: Text(tr(context, 'Clear cover', '清除封面')),
                            ),
                          ],
                        ),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 280),
                          child: AspectRatio(
                            aspectRatio: 5 / 4,
                            child: GameCoverImage(
                              game: widget.game,
                              iconSize: 42,
                              revision: _coverRevision,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RenameGameDialog extends StatefulWidget {
  const _RenameGameDialog({required this.title});

  final String title;

  @override
  State<_RenameGameDialog> createState() => _RenameGameDialogState();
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
