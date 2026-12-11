import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

class GameSaveActions extends StatefulWidget {
  const GameSaveActions({
    super.key,
    required this.game,
    required this.busy,
    required this.onBusyChanged,
    required this.recordSaveBackup,
  });

  final GameEntry game;
  final bool busy;
  final ValueChanged<bool> onBusyChanged;
  final Future<bool> Function(String) recordSaveBackup;

  @override
  State<GameSaveActions> createState() => _GameSaveActionsState();
}

class _GameSaveActionsState extends State<GameSaveActions> {
  bool _transferringSaves = false;
  late String? _previousSave = widget.game.lastSaveBackup;

  void _notice(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Map<String, String> get _saveArguments => {
    ...widget.game.folder,
    'title': widget.game.title,
    'runtime': widget.game.runtime,
    'launchFile': ?widget.game.launchFile,
  };

  String _saveError(PlatformException error) => switch (error.code) {
    'no_saves' => tr(
      context,
      'This game has no saves to export.',
      '此游戏还没有可导出的存档。',
    ),
    'different_game' => tr(
      context,
      'This backup belongs to a different game or runtime.',
      '此备份的游戏名称或引擎不匹配。',
    ),
    'invalid_archive' => tr(
      context,
      'The save backup is invalid or damaged.',
      '存档备份无效或已损坏。',
    ),
    'launch_required' => tr(
      context,
      'Launch and close this game once before restoring saves.',
      '请先启动游戏并退出一次，再恢复存档。',
    ),
    'unsafe_path' ||
    'save_location_unavailable' ||
    'save_location_changed' => tr(
      context,
      'Could not access this game’s save directory.',
      '无法访问此游戏的存档目录。',
    ),
    'rollback_failed' => tr(
      context,
      'Restore did not finish. Use the backup of your previous saves.',
      '恢复未完成，请使用保留的旧存档备份。',
    ),
    'not_icloud' => tr(
      context,
      'Choose a folder in iCloud Drive for save backups.',
      '请选择 iCloud Drive 中的存档备份文件夹。',
    ),
    'not_found' => tr(
      context,
      'No iCloud backup was found for this game.',
      'iCloud Drive 中没有找到此游戏的存档备份。',
    ),
    'save_busy' => tr(
      context,
      'Close the game before transferring saves.',
      '请先退出游戏再传输存档。',
    ),
    _ =>
      error.message ??
          tr(context, 'Could not transfer the save backup.', '无法传输存档备份。'),
  };

  Future<void> _rememberSaveBackup(String? id) async {
    if (id == null) return;
    await widget.recordSaveBackup(id);
    if (mounted) setState(() => _previousSave = id);
  }

  Future<void> _transferSaves(Future<void> Function() transfer) async {
    if (widget.busy) return;
    setState(() => _transferringSaves = true);
    widget.onBusyChanged(true);
    try {
      await transfer();
    } on PlatformException catch (error) {
      if (error.details case {'archiveId': final String id} when mounted) {
        await _rememberSaveBackup(id);
      }
      if (mounted) _notice(_saveError(error));
    } on MissingPluginException {
      if (mounted) {
        _notice(tr(context, 'Save transfer is unavailable.', '当前无法传输存档。'));
      }
    } finally {
      if (mounted) {
        setState(() => _transferringSaves = false);
        widget.onBusyChanged(false);
      }
    }
  }

  Future<void> _presentSave(String archiveId, {required bool previous}) async {
    final exported = await runtimeChannel.invokeMethod<bool>(
      'presentSaveArchive',
      {'archiveId': archiveId, 'previous': previous},
    );
    if (mounted && exported == true) {
      _notice(tr(context, 'Save backup exported.', '存档备份已导出。'));
    }
  }

  Future<void> _usingSaveExport(Future<void> Function(String) use) async {
    final result = await runtimeChannel.invokeMapMethod<String, Object?>(
      'createSaveArchive',
      _saveArguments,
    );
    if (result case {'archiveId': final String id}) {
      try {
        if (mounted) await use(id);
      } finally {
        await runtimeChannel.invokeMethod<void>('discardSaveExport', id);
      }
    }
  }

  Future<void> _exportSaves() => _transferSaves(
    () => _usingSaveExport((id) => _presentSave(id, previous: false)),
  );

  Future<void> _uploadSaves() => _transferSaves(
    () => _usingSaveExport((id) async {
      final copied = await runtimeChannel.invokeMethod<bool>(
        'uploadSaveArchiveToICloud',
        {'archiveId': id, 'title': widget.game.title},
      );
      if (mounted && copied == true) {
        _notice(
          tr(context, 'Backup saved to iCloud Drive.', '备份已存入 iCloud Drive。'),
        );
      }
    }),
  );

  Future<void> _restoreSaves() => _transferSaves(() async {
    final picked = await runtimeChannel.invokeMapMethod<String, String>(
      'chooseSaveArchive',
    );
    if (!mounted || picked == null) return;
    await _confirmRestore(picked['path'], bookmark: picked['bookmark']);
  });

  Future<void> _downloadSaves() => _transferSaves(() async {
    final downloaded = await runtimeChannel.invokeMapMethod<String, String>(
      'downloadSaveArchiveFromICloud',
      {'title': widget.game.title},
    );
    if (downloaded case {
      'archiveId': final String id,
      'archivePath': final String path,
    }) {
      try {
        if (mounted) await _confirmRestore(path);
      } finally {
        await runtimeChannel.invokeMethod<void>('discardSaveExport', id);
      }
    }
  });

  Future<void> _confirmRestore(String? path, {String? bookmark}) async {
    if (path == null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'Restore saves?', '恢复存档？')),
        content: Text(
          tr(
            context,
            'Matching save files will be replaced. A backup of your current saves will be kept.',
            '备份中的同名存档会替换当前文件。应用会保留恢复前的存档备份。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr(context, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'Restore', '恢复')),
          ),
        ],
      ),
    );
    if (!mounted || confirm != true) return;
    final result = await runtimeChannel.invokeMapMethod<String, Object?>(
      'restoreSaveArchive',
      {..._saveArguments, 'archivePath': path, 'archiveBookmark': ?bookmark},
    );
    if (result == null || !mounted) return;
    await _rememberSaveBackup(result['archiveId'] as String?);
    if (mounted) _notice(tr(context, 'Saves restored.', '存档已恢复。'));
  }

  @override
  Widget build(BuildContext context) {
    final backup = _previousSave;
    return Card(
      color: AstryxPalette.of(context).surface,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                tr(context, 'Saves', '存档'),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: widget.busy ? null : _exportSaves,
                  child: Text(tr(context, 'Export saves', '导出存档')),
                ),
                TextButton(
                  onPressed: widget.busy ? null : _restoreSaves,
                  child: Text(tr(context, 'Restore from backup', '从备份恢复')),
                ),
                MenuAnchor(
                  menuChildren: [
                    MenuItemButton(
                      onPressed: _uploadSaves,
                      child: Text(
                        tr(
                          context,
                          'Back up to iCloud Drive',
                          '备份到 iCloud Drive',
                        ),
                      ),
                    ),
                    MenuItemButton(
                      onPressed: _downloadSaves,
                      child: Text(
                        tr(
                          context,
                          'Restore from iCloud Drive',
                          '从 iCloud Drive 恢复',
                        ),
                      ),
                    ),
                  ],
                  builder: (_, controller, _) => TextButton(
                    onPressed: widget.busy ? null : controller.open,
                    child: const Text('iCloud Drive'),
                  ),
                ),
                if (backup != null)
                  TextButton(
                    onPressed: widget.busy
                        ? null
                        : () => _transferSaves(
                            () => _presentSave(backup, previous: true),
                          ),
                    child: Text(
                      tr(context, 'Export previous saves', '导出恢复前的存档'),
                    ),
                  ),
              ],
            ),
            if (_transferringSaves) const LinearProgressIndicator(),
          ],
        ),
      ),
    );
  }
}
