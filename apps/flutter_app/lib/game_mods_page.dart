import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

class GameModsPage extends StatefulWidget {
  const GameModsPage({super.key, required this.game});

  final GameEntry game;

  @override
  State<GameModsPage> createState() => _GameModsPageState();
}

class _GameModsPageState extends State<GameModsPage> {
  List<({String id, String name})>? _mods;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run('xsystemMods', {'operation': 'list'}));
  }

  Future<void> _run(String method, Map<String, Object> arguments) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final reply = await runtimeChannel.invokeMapMethod<String, Object?>(
        method,
        {...widget.game.folder, 'runtime': widget.game.runtime, ...arguments},
      );
      if (!mounted || reply == null) return;
      if (reply case {'ok': true, 'mods': final List<Object?> mods}) {
        setState(() {
          _mods = [
            for (final item in mods)
              if (item case {'id': final String id, 'name': final String name})
                (id: id, name: name),
          ];
        });
      } else {
        setState(() => _error = reply['error'] as String? ?? 'io_failed');
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.code);
    } on MissingPluginException {
      if (mounted) setState(() => _error = 'unsupported_platform');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(String error) => switch (error) {
    'mod_busy' => tr(
      context,
      'Wait for the current game operation to finish.',
      '请等待当前游戏操作完成。',
    ),
    'source_overlaps_game' => tr(
      context,
      'Select a MOD outside the game folder.',
      '请选择游戏目录以外的 MOD。',
    ),
    'no_assets' => tr(
      context,
      'No installable game assets were found.',
      '所选内容没有可安装的游戏资源。',
    ),
    'unsafe_path' => tr(
      context,
      'The MOD contains unsafe paths or file links.',
      '此 MOD 含有不安全的路径或文件链接。',
    ),
    'invalid_archive' => tr(
      context,
      'Cannot open this archive. Extract it and choose the folder.',
      '无法打开压缩包，请先解压后选择文件夹。',
    ),
    'invalid_manifest' || 'recovery_failed' => tr(
      context,
      'MOD backups could not be read or restored. Keep the .aether-mods folder.',
      'MOD 备份记录无法读取或恢复，请保留 .aether-mods 目录。',
    ),
    'file_conflict' => tr(
      context,
      'The MOD contains duplicate files or a folder conflict.',
      'MOD 中存在重复文件或目录冲突。',
    ),
    'invalid_source' => tr(
      context,
      'Cannot read the selected item. Please select it again.',
      '无法读取所选内容，请重新选择。',
    ),
    'too_large' => tr(
      context,
      'The MOD exceeds the file count or extraction size limit.',
      'MOD 文件数量或解压大小超过限制。',
    ),
    'unsupported_platform' || 'unsupported_game' => tr(
      context,
      'MOD management is unavailable for this game.',
      '当前游戏无法使用 MOD 管理。',
    ),
    'invalid_game' => tr(
      context,
      'The game directory is unavailable. Import it again to renew access.',
      '无法访问游戏目录，请重新导入以恢复访问权限。',
    ),
    _ => tr(
      context,
      'Operation failed. Check free space and folder permissions.',
      '操作未完成，请检查可用空间和目录读写权限。',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'MOD manager', 'MOD 管理'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              tr(
                context,
                'Later MODs take priority. Removing a MOD restores the previous files.',
                '后安装的 MOD 优先。移除 MOD 后会恢复原有文件。',
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _run('installXsystemMod', {'folder': false}),
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(
                    tr(context, 'Choose file or archive', '选择文件或压缩包'),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _run('installXsystemMod', {'folder': true}),
                  icon: const Icon(Icons.folder_open_outlined),
                  label: Text(tr(context, 'Choose folder', '选择文件夹')),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_busy)
              LinearProgressIndicator(
                semanticsLabel: tr(context, 'Processing MODs', '正在处理 MOD'),
              ),
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              Text(_message(error), style: TextStyle(color: colors.error)),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () => _run('xsystemMods', {'operation': 'list'}),
                  child: Text(tr(context, 'Refresh list', '刷新列表')),
                ),
              ),
            ],
            if (_mods case final mods?) ...[
              if (mods.isEmpty)
                Text(tr(context, 'No MODs installed', '尚未安装 MOD')),
              for (final mod in mods)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(mod.name),
                  trailing: TextButton(
                    onPressed: _busy
                        ? null
                        : () => _run('xsystemMods', {
                            'operation': 'uninstall',
                            'modId': mod.id,
                          }),
                    child: Text(tr(context, 'Remove', '移除')),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
