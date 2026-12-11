import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'runtime_diagnostics.dart';
import 'shell_model.dart';

class GameSaveActions extends StatefulWidget {
  const GameSaveActions({
    super.key,
    required this.game,
    this.diagnostics,
    required this.busy,
    required this.onBusyChanged,
    required this.recordSaveBackup,
  });

  final GameEntry game;
  final RuntimeDiagnostics? diagnostics;
  final bool busy;
  final ValueChanged<bool> onBusyChanged;
  final Future<bool> Function(String) recordSaveBackup;

  @override
  State<GameSaveActions> createState() => _GameSaveActionsState();
}

class _GameSaveActionsState extends State<GameSaveActions> {
  String? _saveOperation;
  bool? _autoSyncEnabled;
  bool _syncUpdating = false;
  String? _syncReadError;
  int _syncRead = 0;
  late String? _previousSave = defaultTargetPlatform == TargetPlatform.android
      ? null
      : widget.game.lastSaveBackup;

  bool get _transferringSaves => _saveOperation != null;

  bool get _saveActionsBusy =>
      widget.busy || _transferringSaves || _syncUpdating;

  bool get _canRecoverMinoriSaves =>
      !kIsWeb &&
      widget.game.runtime == 'minori' &&
      const {
        TargetPlatform.macOS,
        TargetPlatform.iOS,
        TargetPlatform.android,
      }.contains(defaultTargetPlatform);

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.iOS) unawaited(_loadAutoSync());
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_recoverPreviousAndroidBackup());
    }
  }

  @override
  void didUpdateWidget(GameSaveActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        _syncRoute(oldWidget.game) != _syncRoute(widget.game)) {
      _autoSyncEnabled = null;
      _syncReadError = null;
      unawaited(_loadAutoSync());
    }
  }

  static Object _syncRoute(GameEntry game) => (
    game.path,
    game.bookmark,
    game.directFile,
    game.launchFile,
    game.runtime,
  );

  Future<void> _recoverPreviousAndroidBackup() async {
    try {
      final id = await runtimeChannel.invokeMethod<String>(
        'previousSaveBackup',
        {'path': widget.game.path},
      );
      if (mounted && !_transferringSaves && id != null) {
        if (id == widget.game.lastSaveBackup) {
          setState(() => _previousSave = id);
        } else {
          await _rememberSaveBackup(id);
        }
      }
    } on MissingPluginException {
      if (mounted) _recordFailure('read_previous_backup', 'host_unavailable');
    } on PlatformException catch (error) {
      if (mounted) _recordFailure('read_previous_backup', error.code);
    }
  }

  void _recordFailure(String operation, String code) {
    widget.diagnostics?.record(
      'storage',
      'save_failed',
      failed: true,
      data: {
        'runtime': widget.game.runtime,
        'operation': operation,
        'code': code,
      },
    );
  }

  Future<void> _loadAutoSync() async {
    final read = ++_syncRead;
    try {
      final enabled = await saveSyncChannel.invokeMethod<bool>(
        'enabled',
        _saveArguments,
      );
      if (mounted && read == _syncRead) {
        setState(() {
          _autoSyncEnabled = enabled;
          _syncReadError = null;
        });
      }
    } on MissingPluginException {
      // A build without an automatic sync host can still exchange ZIP backups.
    } on PlatformException catch (error) {
      if (mounted && read == _syncRead) {
        _recordFailure('read_icloud_sync', error.code);
        setState(() => _syncReadError = error.code);
      }
    }
  }

  Future<void> _setAutoSync(bool enabled) async {
    if (_saveActionsBusy) return;
    final route = _syncRoute(widget.game);
    final arguments = _saveArguments;
    if (enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            tr(context, 'Enable automatic iCloud sync?', '开启 iCloud 自动同步？'),
          ),
          content: Text(
            tr(
              context,
              'If iCloud already has saves for this game, its saves will replace this game’s local saves. Otherwise this game’s local saves will be uploaded.',
              '如果 iCloud 已有此游戏的存档，云端存档会替换本地存档。否则会把此游戏的本地存档上传到 iCloud。',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr(context, 'Cancel', '取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr(context, 'Enable sync', '开启同步')),
            ),
          ],
        ),
      );
      if (!mounted ||
          confirmed != true ||
          _saveActionsBusy ||
          route != _syncRoute(widget.game)) {
        return;
      }
    }
    _syncRead++;
    setState(() => _syncUpdating = true);
    try {
      final stored = await saveSyncChannel.invokeMethod<bool>('setEnabled', {
        ...arguments,
        'enabled': enabled,
      });
      if (stored != enabled) throw PlatformException(code: 'save_sync_failed');
      if (mounted && route == _syncRoute(widget.game)) {
        setState(() => _autoSyncEnabled = stored);
      }
    } on PlatformException catch (error) {
      if (mounted && route == _syncRoute(widget.game)) {
        _recordFailure('configure_icloud_sync', error.code);
        _notice(_saveError(error));
      }
    } on MissingPluginException {
      if (mounted && route == _syncRoute(widget.game)) {
        _recordFailure('configure_icloud_sync', 'host_unavailable');
        _notice(tr(context, 'Automatic sync is unavailable.', '当前无法使用自动同步。'));
      }
    } finally {
      if (mounted) setState(() => _syncUpdating = false);
    }
  }

  void _notice(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Map<String, String> get _saveArguments => {
    ...widget.game.launchArguments,
    'title': widget.game.title,
    'runtime': widget.game.runtime,
  };

  String get _missingGameMessage => tr(
    context,
    'Game folder not found. Import the game again to access its saves.',
    '找不到游戏目录。请重新导入游戏后再操作存档。',
  );

  String _saveError(
    PlatformException error, {
    String? operation,
  }) => switch (error.code) {
    'game_directory_missing' => _missingGameMessage,
    'no_saves' when operation == 'recover_minori_legacy' => tr(
      context,
      'No Minori legacy saves were found. Choose the old data folder that contains the save subfolder.',
      '没有找到 Minori 旧版存档。请选择包含 save 子目录的旧版数据文件夹。',
    ),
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
    'target_not_empty' => tr(
      context,
      'This game already has local save data. Legacy recovery requires an empty save folder.',
      '此游戏已有本地存档数据。恢复旧版存档需要空的存档目录。',
    ),
    'launch_required' => tr(
      context,
      'Launch and close this game once before restoring saves.',
      '请先启动游戏并退出一次，再恢复存档。',
    ),
    'ambiguous_save_location' => tr(
      context,
      'Could not identify which legacy saves belong to this game.',
      '无法确定哪份旧存档属于此游戏。',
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
    'save_sync_busy' => tr(
      context,
      'Wait for the current save operation to finish.',
      '请等当前存档操作完成。',
    ),
    'save_sync_failed' =>
      error.message ??
          tr(
            context,
            'Could not change automatic sync. Try again.',
            '无法更改自动同步设置，请重试。',
          ),
    _ when operation == 'recover_minori_legacy' =>
      error.message ??
          tr(context, 'Could not recover the legacy saves.', '无法恢复旧版存档。'),
    _ =>
      error.message ??
          tr(context, 'Could not transfer the save backup.', '无法传输存档备份。'),
  };

  Future<void> _rememberSaveBackup(String? id) async {
    if (id == null) return;
    await widget.recordSaveBackup(id);
    if (mounted) setState(() => _previousSave = id);
  }

  Future<void> _transferSaves(
    String operation,
    Future<void> Function() transfer,
  ) async {
    if (_saveActionsBusy) return;
    setState(() => _saveOperation = operation);
    widget.onBusyChanged(true);
    try {
      await transfer();
    } on PlatformException catch (error) {
      if (error.details case {'archiveId': final String id} when mounted) {
        await _rememberSaveBackup(id);
      }
      if (mounted) {
        _recordFailure(operation, error.code);
        _notice(_saveError(error, operation: operation));
      }
    } on MissingPluginException {
      if (mounted) {
        _recordFailure(operation, 'host_unavailable');
        _notice(tr(context, 'Save transfer is unavailable.', '当前无法传输存档。'));
      }
    } finally {
      if (mounted) {
        setState(() => _saveOperation = null);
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
    'export_backup',
    () => _usingSaveExport((id) => _presentSave(id, previous: false)),
  );

  Future<void> _uploadSaves() => _transferSaves(
    'icloud_drive_upload',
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

  Future<void> _restoreSaves() => _transferSaves('restore_backup', () async {
    final picked = await runtimeChannel.invokeMapMethod<String, String>(
      'chooseSaveArchive',
    );
    if (!mounted || picked == null) return;
    await _confirmRestore(picked['path'], bookmark: picked['bookmark']);
  });

  Future<void> _recoverMinoriSaves() async {
    if (_saveActionsBusy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'Recover legacy saves?', '恢复旧版存档？')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(
              tr(
                context,
                'Choose the old data folder containing the save subfolder. Only continue if those saves belong to ${widget.game.title}. The originals will be kept.',
                '请选择包含 save 子目录的旧版数据文件夹，并确认这些存档属于「${widget.game.title}」。原存档会保留。',
              ),
            ),
            if (_autoSyncEnabled == true)
              Text(
                tr(
                  context,
                  'Automatic iCloud sync is on. Existing iCloud saves can replace the recovered saves when you start the game.',
                  'iCloud 自动同步已开启。启动游戏时，已有的云端存档可能会替换这次恢复的存档。',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr(context, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'Choose folder', '选择文件夹')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _transferSaves('recover_minori_legacy', () async {
      final result = await runtimeChannel.invokeMapMethod<String, Object?>(
        'recoverLegacyMinoriSaves',
        _saveArguments,
      );
      if (!mounted || result == null) return;
      if (result['error'] case final String code when code.isNotEmpty) {
        throw PlatformException(code: code);
      }
      if (result['count'] case final int count when count > 0) {
        _notice(tr(context, 'Legacy saves recovered.', '旧版存档已恢复。'));
      } else {
        throw PlatformException(code: 'write_failed');
      }
    });
  }

  Future<void> _downloadSaves() =>
      _transferSaves('icloud_drive_restore', () async {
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
    final palette = AstryxPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(
          tr(context, 'Only this game’s saves are included.', '仅处理当前游戏的存档。'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        AstryxButton(
          background: palette.subtle,
          onPressed: _saveActionsBusy ? null : _exportSaves,
          child: Text(tr(context, 'Export saves', '导出存档')),
        ),
        if (_autoSyncEnabled case final enabled?)
          SwitchListTile.adaptive(
            key: const Key('automatic-save-sync'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              tr(context, 'Automatic iCloud sync', 'iCloud 自动同步'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            subtitle: Text(
              _syncUpdating
                  ? tr(context, 'Updating sync settings…', '正在更新同步设置…')
                  : tr(
                      context,
                      'Sync this game’s saves during play and when you exit.',
                      '游玩期间和退出游戏时同步存档。',
                    ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            value: enabled,
            onChanged: _saveActionsBusy
                ? null
                : (value) => unawaited(_setAutoSync(value)),
          ),
        if (_syncReadError case final code?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              code == 'game_directory_missing'
                  ? _missingGameMessage
                  : tr(
                      context,
                      'Could not read automatic sync settings.',
                      '无法读取自动同步设置。',
                    ),
            ),
            trailing: TextButton(
              onPressed: _loadAutoSync,
              child: Text(tr(context, 'Retry', '重试')),
            ),
          ),
        AstryxButton(
          background: palette.subtle,
          onPressed: _saveActionsBusy ? null : _restoreSaves,
          child: Text(tr(context, 'Restore from backup', '从备份恢复')),
        ),
        if (_canRecoverMinoriSaves)
          AstryxButton(
            background: palette.subtle,
            onPressed: _saveActionsBusy ? null : _recoverMinoriSaves,
            child: Text(
              _saveOperation == 'recover_minori_legacy'
                  ? tr(context, 'Recovering legacy saves…', '正在恢复旧版存档…')
                  : tr(context, 'Recover legacy saves', '恢复旧版存档'),
            ),
          ),
        if (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS)
          MenuAnchor(
            menuChildren: [
              MenuItemButton(
                onPressed: _uploadSaves,
                child: Text(
                  tr(context, 'Back up to iCloud Drive', '备份到 iCloud Drive'),
                ),
              ),
              MenuItemButton(
                onPressed: _downloadSaves,
                child: Text(
                  tr(context, 'Restore from iCloud Drive', '从 iCloud Drive 恢复'),
                ),
              ),
            ],
            builder: (_, controller, _) => SizedBox(
              width: double.infinity,
              child: AstryxButton(
                background: palette.subtle,
                onPressed: _saveActionsBusy ? null : controller.open,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Flexible(child: Text('iCloud Drive')),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.keyboard_arrow_down,
                      size: 18,
                      color: palette.secondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (backup != null)
          AstryxButton(
            background: palette.subtle,
            onPressed: _saveActionsBusy
                ? null
                : () => _transferSaves(
                    'export_previous_backup',
                    () => _presentSave(backup, previous: true),
                  ),
            child: Text(tr(context, 'Export previous saves', '导出恢复前的存档')),
          ),
        if (_transferringSaves || _syncUpdating)
          const LinearProgressIndicator(),
      ],
    );
  }
}
