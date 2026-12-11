import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'runtime_diagnostics.dart';

class RuntimeDiagnosticsPage extends StatefulWidget {
  const RuntimeDiagnosticsPage({
    super.key,
    required this.log,
    required this.appVersion,
    required this.runtimes,
  });

  final RuntimeDiagnostics log;
  final String? appVersion;
  final List<String> runtimes;

  @override
  State<RuntimeDiagnosticsPage> createState() => _RuntimeDiagnosticsPageState();
}

class _RuntimeDiagnosticsPageState extends State<RuntimeDiagnosticsPage> {
  bool _warningsOnly = false;
  bool _exporting = false;

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final saved = await widget.log.export(
        appVersion: widget.appVersion,
        runtimes: widget.runtimes,
      );
      if (mounted && saved) {
        _notice(tr(context, 'Diagnostics exported.', '诊断日志已导出。'));
      }
    } on PlatformException {
      if (mounted) _exportFailed();
    } on MissingPluginException {
      if (mounted) _exportFailed();
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _exportFailed() => _notice(
    tr(context, 'Could not export diagnostics.', '无法导出诊断日志。'),
    action: SnackBarAction(
      label: tr(context, 'Retry', '重试'),
      onPressed: () => unawaited(_export()),
    ),
  );

  void _notice(String message, {SnackBarAction? action}) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: action,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  String _title(String name) => switch (name) {
    'import_started' => tr(context, 'Import started', '开始导入'),
    'import_completed' => tr(context, 'Game added to library', '已添加到游戏库'),
    'import_failed' => tr(context, 'Game import failed', '游戏导入失败'),
    'launch_requested' => tr(context, 'Launch requested', '请求启动'),
    'session_opened' => tr(context, 'Game session opened', '游戏会话已打开'),
    'pause_failed' => tr(context, 'Could not change pause state', '无法切换暂停状态'),
    'close_failed' => tr(context, 'Could not close the game', '无法退出游戏'),
    'route_resolved' => tr(context, 'Launch route resolved', '已解析启动路由'),
    'first_frame' => tr(context, 'First frame received', '已收到首帧'),
    'frame_resized' => tr(context, 'Frame size changed', '画面尺寸变化'),
    'frame_enhancement_active' => tr(
      context,
      'Frame enhancement active',
      '画面增强已生效',
    ),
    'frame_enhancement_fallback' => tr(
      context,
      'Frame enhancement bypassed',
      '已回退到普通画面输出',
    ),
    'launch_failed' => tr(context, 'Game launch failed', '游戏启动失败'),
    'launch_cancelled' => tr(context, 'Launch cancelled', '已取消启动'),
    'paused' => tr(context, 'Game paused', '游戏已暂停'),
    'resumed' => tr(context, 'Game resumed', '游戏已继续'),
    'exited' => tr(context, 'Game exited', '已退出游戏'),
    'session_failed' => tr(context, 'Game session failed', '游戏会话异常退出'),
    'sync_preparing' => tr(context, 'Preparing cloud saves', '准备云端存档'),
    'sync_warning' => tr(context, 'Cloud save warning', '云存档警告'),
    'issue_marked' => tr(context, 'Issue marked', '已标记问题'),
    'library_read_failed' => tr(context, 'Could not read library', '无法读取游戏库'),
    'library_write_failed' => tr(context, 'Could not save library', '无法保存游戏库'),
    'save_failed' => tr(context, 'Save operation failed', '存档操作失败'),
    'cache_failed' => tr(context, 'Cache operation failed', '缓存操作失败'),
    _ => name,
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(context, 'Diagnostic logs', '诊断日志')),
        actions: [
          IconButton(
            key: const Key('export-diagnostics'),
            tooltip: tr(context, 'Export diagnostics', '导出诊断日志'),
            onPressed: _exporting ? null : _export,
            icon: const Icon(Icons.file_download_outlined),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_exporting)
              LinearProgressIndicator(
                semanticsLabel: tr(
                  context,
                  'Exporting diagnostics',
                  '正在导出诊断日志',
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilterChip(
                  label: Text(tr(context, 'Warnings only', '仅警告与错误')),
                  selected: _warningsOnly,
                  onSelected: (selected) =>
                      setState(() => _warningsOnly = selected),
                ),
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: widget.log,
                builder: (context, child) {
                  final events = widget.log.events
                      .where((event) => !_warningsOnly || event.failed)
                      .toList()
                      .reversed
                      .toList();
                  if (events.isEmpty) {
                    return Center(
                      child: Text(
                        _warningsOnly
                            ? tr(
                                context,
                                'No warnings in this run',
                                '本次运行暂无警告或错误',
                              )
                            : tr(context, 'No events in this run', '本次运行暂无事件'),
                      ),
                    );
                  }
                  final discarded = widget.log.discarded;
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: events.length + (discarded > 0 ? 1 : 0),
                    separatorBuilder: (_, _) => const Divider(),
                    itemBuilder: (context, index) {
                      if (index == events.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            tr(
                              context,
                              '$discarded older events replaced',
                              '已覆盖 $discarded 条较早记录',
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        );
                      }
                      final event = events[index];
                      final time = event.time
                          .toLocal()
                          .toIso8601String()
                          .substring(11, 19);
                      return ListTile(
                        key: ValueKey(event.sequence),
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          event.failed
                              ? Icons.warning_amber_outlined
                              : Icons.info_outline,
                        ),
                        title: Text(_title(event.name)),
                        subtitle: SelectableText(
                          [
                            '#${event.sequence} · $time · ${event.area}',
                            if (event.data.isNotEmpty)
                              event.data.entries
                                  .map((entry) => '${entry.key}=${entry.value}')
                                  .join(' · '),
                          ].join('\n'),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
