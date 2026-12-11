import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

typedef _ArchiveDestination = ({
  String path,
  String? bookmark,
  String title,
  bool fromLibrary,
});

enum _ArchiveConflict { keep, skip, stop, replace }

/// Resolves an archive selection to a game path and its access grant.
class ArchiveImportDialog extends StatefulWidget {
  const ArchiveImportDialog({
    super.key,
    required this.selection,
    this.games = const [],
  });

  final Map<String, String> selection;
  final List<GameEntry> games;

  @override
  State<ArchiveImportDialog> createState() => _ArchiveImportDialogState();
}

class _ArchiveImportDialogState extends State<ArchiveImportDialog> {
  final _password = TextEditingController();
  Map<String, Object?>? _catalog;
  String? _error;
  String? _destination;
  _ArchiveDestination? _target;
  _ArchiveConflict _conflict = _ArchiveConflict.keep;
  bool _strip = false;
  Timer? _poll;
  double? _progress;
  bool _working = true;
  bool _extracting = false;
  bool _cancelling = false;
  bool _needsPassword = false;
  bool _choosingFolder = false;

  bool get _canChooseFolder =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  bool get _supportsExistingFolder =>
      _canChooseFolder || defaultTargetPlatform == TargetPlatform.android;

  bool get _canStrip =>
      _catalog?['canStrip'] == true || _catalog?['requiresPassword'] == true;

  @override
  void initState() {
    super.initState();
    unawaited(_inspect());
  }

  Future<void> _inspect() async {
    try {
      final catalog = await runtimeChannel.invokeMapMethod<String, Object?>(
        'inspectArchive',
        widget.selection,
      );
      if (!mounted) return;
      if (catalog?['cancelled'] == true) {
        Navigator.pop(context);
        return;
      }
      setState(() {
        _catalog = catalog;
        _needsPassword =
            catalog?['requiresPassword'] == true ||
            catalog?['encrypted'] == true;
        if (catalog?['status'] != 0 && catalog?['requiresPassword'] != true) {
          _error = _message(catalog);
        }
        _working = false;
      });
    } on PlatformException catch (error) {
      _finishWithError(error.message ?? error.code);
    }
  }

  Future<void> _extract() async {
    if (_working || _choosingFolder) return;
    final target = _target;
    if (target != null && _conflict == _ArchiveConflict.replace) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr(context, 'Replace existing files?', '替换已有文件？')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(target.path),
              Text(
                tr(
                  context,
                  'Files with the same name will be replaced. This can overwrite game files or saves.',
                  '同名文件会被替换，包括压缩包内含有的游戏文件或存档。',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr(context, 'Cancel', '取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr(context, 'Replace files', '替换文件')),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      _working = true;
      _extracting = true;
      _progress = null;
      _error = null;
    });
    _poll = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => unawaited(_updateProgress()),
    );
    try {
      final archive = await runtimeChannel.invokeMapMethod<String, Object?>(
        'extractArchive',
        {
          ...widget.selection,
          'password': _password.text,
          if (target != null) ...{
            'destinationPath': target.path,
            'destinationBookmark': ?target.bookmark,
            if (defaultTargetPlatform == TargetPlatform.iOS &&
                target.fromLibrary)
              'destinationFromLibrary': 'true',
            'layout': _strip ? 'strip' : 'direct',
            'conflict': _conflict.name,
          },
        },
      );
      if (!mounted) return;
      if (archive?['cancelled'] == true) {
        Navigator.pop(context);
      } else if (archive?['status'] == 0) {
        if (archive?['gamePath'] case final String path when path.isNotEmpty) {
          Navigator.pop(context, {
            'path': path,
            if (archive?['title'] case final String title) 'title': title,
            if (archive?['bookmark'] case final String bookmark)
              'bookmark': bookmark,
            if (archive?['directFile'] case final String file)
              'directFile': file,
          });
        } else {
          setState(() {
            _destination = archive?['destination'] as String? ?? '';
            _working = false;
            _cancelling = false;
          });
        }
      } else {
        if (archive?['requiresPassword'] == true) _needsPassword = true;
        _finishWithError(_message(archive));
      }
    } on PlatformException catch (error) {
      _finishWithError(error.message ?? error.code);
    } finally {
      _poll?.cancel();
    }
  }

  Future<void> _chooseDestination() async {
    final games = <String, _ArchiveDestination>{};
    for (final game in widget.games) {
      final separator = game.path.lastIndexOf('/');
      final path = game.directFile == null
          ? game.path
          : separator > 0
          ? game.path.substring(0, separator)
          : '/';
      if (path.isNotEmpty) {
        games.putIfAbsent(
          path,
          () => (
            path: path,
            bookmark: game.bookmark,
            title: game.title,
            fromLibrary: true,
          ),
        );
      }
    }
    // The empty string selects the normal library destination.
    const chooseFolder = 'choose-folder';
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(tr(context, 'Import location', '导入位置')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ''),
            child: Text(tr(context, 'New game folder', '新建游戏目录')),
          ),
          for (final game in games.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, game.path),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(game.title),
                  Text(
                    game.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          if (_canChooseFolder)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, chooseFolder),
              child: Text(tr(context, 'Choose a folder…', '选择目录…')),
            ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    var target = games[choice];
    if (choice == chooseFolder) {
      setState(() => _choosingFolder = true);
      try {
        final folder = await runtimeChannel.invokeMapMethod<String, String>(
          'chooseFolder',
        );
        if (!mounted || folder?['path'] == null) return;
        final path = folder!['path']!;
        target = (
          path: path,
          bookmark: folder['bookmark'],
          fromLibrary: false,
          title:
              path.split('/').where((part) => part.isNotEmpty).lastOrNull ??
              path,
        );
      } on PlatformException catch (error) {
        _finishWithError(error.message ?? error.code);
        return;
      } finally {
        if (mounted) setState(() => _choosingFolder = false);
      }
    }
    if (target == _target) return;
    setState(() {
      _target = target;
      _strip = _canStrip;
      _conflict = _ArchiveConflict.keep;
      _error = null;
    });
  }

  String _conflictLabel(_ArchiveConflict conflict) => switch (conflict) {
    _ArchiveConflict.keep => tr(context, 'Keep both', '保留两份'),
    _ArchiveConflict.skip => tr(context, 'Skip existing files', '跳过同名文件'),
    _ArchiveConflict.stop => tr(context, 'Stop on conflict', '有冲突时停止'),
    _ArchiveConflict.replace => tr(context, 'Replace existing files', '替换同名文件'),
  };

  Future<void> _updateProgress() async {
    try {
      final progress = await runtimeChannel.invokeMethod<int>(
        'archiveProgress',
      );
      if (!mounted || !_working || progress == null || progress < 0) return;
      setState(() => _progress = progress.clamp(0, 1000) / 1000);
    } on PlatformException {
      // Extraction still reports its result if progress is unavailable.
    }
  }

  Future<void> _cancel() async {
    if (_cancelling) return;
    if (!_working) {
      Navigator.pop(context);
      return;
    }
    setState(() => _cancelling = true);
    try {
      await runtimeChannel.invokeMethod<void>('cancelArchive');
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _cancelling = false;
          _error = error.message ?? error.code;
        });
      }
    }
  }

  String _message(Map<String, Object?>? archive) {
    final message = archive?['message'];
    return message is String && message.isNotEmpty
        ? message
        : tr(context, 'Could not read the archive.', '无法读取压缩包。');
  }

  void _finishWithError(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _working = false;
      _cancelling = false;
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final volumeCount =
        int.tryParse(widget.selection['volumeCount'] ?? '') ?? 1;
    final archiveName = _catalog?['archiveName'];
    final name =
        volumeCount > 1 && archiveName is String && archiveName.isNotEmpty
        ? archiveName
        : widget.selection['path']!.split('/').last;
    final format = _catalog?['format'];
    final entries = _catalog?['entries'];
    final done = _destination != null;
    final canExtract = !done && (_catalog?['status'] == 0 || _needsPassword);

    return PopScope(
      canPop: !_working,
      child: AlertDialog(
        title: Text(tr(context, 'Import archive', '导入压缩包')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name),
            if (volumeCount > 1)
              Text(
                tr(context, '$volumeCount archive parts', '$volumeCount 个分卷'),
              ),
            if (format is String && format.isNotEmpty && entries is int)
              Text(
                tr(
                  context,
                  '$format · $entries entries',
                  '$format · $entries 项',
                ),
              ),
            if (_working) ...[
              const SizedBox(height: 12),
              Text(
                _extracting
                    ? tr(context, 'Extracting…', '正在解压…')
                    : tr(context, 'Reading archive…', '正在读取压缩包…'),
              ),
              LinearProgressIndicator(value: _progress),
            ],
            if (_needsPassword && !_working && !done)
              TextField(
                controller: _password,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: tr(context, 'Archive password', '压缩包密码'),
                ),
              ),
            if (canExtract &&
                !_working &&
                _supportsExistingFolder &&
                (_canChooseFolder || widget.games.isNotEmpty)) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr(context, 'Import location', '导入位置')),
                subtitle: Text(
                  _target?.title ?? tr(context, 'New game folder', '新建游戏目录'),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _choosingFolder ? null : _chooseDestination,
              ),
              if (_target != null) ...[
                if (_canStrip)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      tr(
                        context,
                        'Remove the archive’s outer folder',
                        '去掉压缩包最外层目录',
                      ),
                    ),
                    value: _strip,
                    onChanged: (value) => setState(() => _strip = value),
                  ),
                DropdownButtonFormField<_ArchiveConflict>(
                  key: ValueKey(_target!.path),
                  initialValue: _conflict,
                  decoration: InputDecoration(
                    labelText: tr(context, 'On file conflict', '文件重名时'),
                  ),
                  items: [
                    for (final conflict in _ArchiveConflict.values)
                      DropdownMenuItem(
                        value: conflict,
                        child: Text(_conflictLabel(conflict)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _conflict = value);
                  },
                ),
              ],
            ],
            if (done)
              Text(
                tr(
                  context,
                  'Extracted to ${_destination!}. No game was found to add.',
                  '已解压到 ${_destination!}，未找到可加入游戏库的游戏。',
                ),
              ),
            if (_error case final error?) Text(error),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _cancelling ? null : _cancel,
            child: Text(
              done ? tr(context, 'Close', '关闭') : tr(context, 'Cancel', '取消'),
            ),
          ),
          if (canExtract)
            FilledButton(
              onPressed: _working || _choosingFolder ? null : _extract,
              child: Text(tr(context, 'Extract and import', '解压并导入')),
            ),
        ],
      ),
    );
  }
}
