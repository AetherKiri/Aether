import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

/// Resolves an archive selection to the managed game's path and access grant.
class ArchiveImportDialog extends StatefulWidget {
  const ArchiveImportDialog({super.key, required this.selection});

  final Map<String, String> selection;

  @override
  State<ArchiveImportDialog> createState() => _ArchiveImportDialogState();
}

class _ArchiveImportDialogState extends State<ArchiveImportDialog> {
  final _password = TextEditingController();
  Map<String, Object?>? _catalog;
  String? _error;
  String? _destination;
  Timer? _poll;
  double? _progress;
  bool _working = true;
  bool _extracting = false;
  bool _cancelling = false;
  bool _needsPassword = false;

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
    if (_working) return;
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
        {...widget.selection, 'password': _password.text},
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
              onPressed: _working ? null : _extract,
              child: Text(tr(context, 'Extract and import', '解压并导入')),
            ),
        ],
      ),
    );
  }
}
