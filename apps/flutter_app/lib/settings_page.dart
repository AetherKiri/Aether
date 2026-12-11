import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'game_controls.dart';
import 'game_frame_enhancement_editor.dart';
import 'game_playback_settings.dart'
    show gameOutputResolutionLabel, gameScalingLabel;
import 'runtime_cache.dart';
import 'runtime_diagnostics.dart';
import 'runtime_diagnostics_page.dart';
import 'runtime_platform.dart';
import 'shell_model.dart';

enum _Section {
  appearance('interface', 'Interface', '界面'),
  display('render', 'Display', '画面'),
  compatibility('compatibility', 'Compatibility', '兼容性'),
  storage('folder', 'Storage', '存储'),
  diagnostics('diagnostics', 'Diagnostics', '诊断'),
  about('about', 'About', '关于');

  const _Section(this.icon, this.english, this.chinese);
  final String icon;
  final String english;
  final String chinese;
}

enum _AboutLink {
  qq(
    'community',
    'Join QQ group',
    '加入 QQ 群',
    'https://aetherkiri.github.io/qq/',
  ),
  telegram(
    'telegram',
    'Join Telegram',
    '加入 Telegram',
    'https://t.me/+dMcISRvOwx42MzQ1',
  ),
  review(
    'star',
    'Rate Aether',
    '为 Aether 评分',
    'https://apps.apple.com/app/id6796580469?action=write-review',
  );

  const _AboutLink(this.icon, this.english, this.chinese, this.url);

  final String icon;
  final String english;
  final String chinese;
  final String url;
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.active,
    required this.detailsOpen,
    required this.onDetailsChanged,
    required this.value,
    required this.playback,
    required this.pluginLoadMode,
    required this.changed,
    required this.loading,
    required this.retryLoad,
    required this.retrySave,
    required this.storage,
    required this.appVersion,
    required this.diagnostics,
    required this.showLibrary,
    required this.runtimeCache,
    required this.runCacheOperation,
    required this.notify,
    required this.games,
    required this.nativeSessions,
    required this.bottomInset,
    this.frameEnhancementCapabilities = const FrameEnhancementCapabilities(),
  });

  final bool active;
  final bool detailsOpen;
  final ValueChanged<bool> onDetailsChanged;
  final Appearance value;
  final PlaybackPreferences playback;
  final KiriKiriPluginLoadMode pluginLoadMode;
  final void Function({
    bool? dark,
    bool? backgroundEffects,
    String? language,
    GameScaling? scaling,
    GameOutputResolution? outputResolution,
    FrameEnhancementSettings? frameEnhancement,
    bool? touchControls,
    double? keyboardOpacity,
    KiriKiriPluginLoadMode? pluginLoadMode,
  })?
  changed;
  final bool loading;
  final VoidCallback? retryLoad;
  final VoidCallback? retrySave;
  final PageStorageBucket storage;
  final String? appVersion;
  final RuntimeDiagnostics diagnostics;
  final VoidCallback showLibrary;
  final RuntimeCacheStatus runtimeCache;
  final ValueChanged<RuntimeCacheOperation> runCacheOperation;
  final void Function(String, {SnackBarAction? action}) notify;
  final int games;
  final List<String> nativeSessions;
  final double bottomInset;
  final FrameEnhancementCapabilities frameEnhancementCapabilities;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _detailKey = ValueKey('settings-detail');
  static const _locationKey = ValueKey('settings-location');
  final _navigator = GlobalKey<NavigatorState>();
  late _Section _section;

  @override
  void initState() {
    super.initState();
    final section = widget.storage.readState(context, identifier: _locationKey);
    _section = section is _Section ? section : _Section.appearance;
    if (_section == _Section.storage && widget.detailsOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.detailsOpen && _section == _Section.storage) {
          _refreshCache();
        }
      });
    }
  }

  void _select(_Section section, {required bool details}) {
    setState(() => _section = section);
    widget.storage.writeState(context, section, identifier: _locationKey);
    if (widget.detailsOpen != details) widget.onDetailsChanged(details);
    if (section == _Section.storage && details) _refreshCache();
  }

  void _refreshCache() {
    if (widget.runtimeCache.failed == null) {
      widget.runCacheOperation(RuntimeCacheOperation.measure);
    }
  }

  String _t(String en, String zh) => tr(context, en, zh);
  String _label(_Section item) => _t(item.english, item.chinese);
  String get _availableRuntimes => widget.nativeSessions.isEmpty
      ? _t('No runtimes reported', '未报告可用引擎')
      : widget.nativeSessions.map(runtimeDisplayName).join(' · ');
  Iterable<_AboutLink> get _aboutLinks {
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.iOS || platform == TargetPlatform.macOS
        ? _AboutLink.values
        : const [_AboutLink.qq, _AboutLink.telegram];
  }

  Future<void> _openAboutLink(_AboutLink link) async {
    bool opened;
    try {
      opened =
          await runtimeChannel.invokeMethod<bool>(
            'openExternalUrl',
            link.url,
          ) ??
          false;
    } on PlatformException {
      opened = false;
    } on MissingPluginException {
      opened = false;
    }
    if (opened || !mounted) return;
    final copied = _t('Link copied.', '链接已复制。');
    widget.notify(
      _t('Could not open link', '无法打开链接'),
      action: SnackBarAction(
        label: _t('Copy link', '复制链接'),
        onPressed: () => unawaited(_copy(link.url, copied)),
      ),
    );
  }

  Future<void> _copy(String value, String success) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } on PlatformException {
      if (mounted) {
        widget.notify(
          _t('Could not copy to the clipboard.', '无法复制到剪贴板。'),
          action: SnackBarAction(
            label: _t('Retry', '重试'),
            onPressed: () => unawaited(_copy(value, success)),
          ),
        );
      }
      return;
    }
    if (mounted) widget.notify(success);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (widget.loading)
        LinearProgressIndicator(
          semanticsLabel: _t('Loading settings', '正在读取设置'),
        )
      else if (widget.retryLoad != null || widget.retrySave != null)
        MaterialBanner(
          content: Text(
            widget.retryLoad != null
                ? _t(
                    'Could not load settings and the game library.',
                    '无法读取设置和游戏库。',
                  )
                : _t(
                    'Could not save settings. Your changes are still active.',
                    '无法保存设置，本次修改仍然生效。',
                  ),
          ),
          actions: [
            TextButton(
              key: const Key('retry-settings'),
              onPressed: widget.retryLoad ?? widget.retrySave,
              child: Text(_t('Retry', '重试')),
            ),
          ],
        ),
      Expanded(child: _layout()),
    ],
  );

  Widget _layout() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            MediaQuery.orientationOf(context) == Orientation.landscape &&
            MediaQuery.sizeOf(context).height < 500 &&
            constraints.maxWidth >= 480;
        final narrow = !compact && constraints.maxWidth <= 768;
        final menu = _menu(narrow, compact);
        if (narrow) {
          return NavigatorPopHandler<Object?>(
            enabled: widget.active,
            onPopWithResult: widget.active
                ? (_) => _navigator.currentState?.maybePop()
                : null,
            child: Navigator(
              key: _navigator,
              pages: [
                MaterialPage<void>(
                  key: const ValueKey('settings-menu'),
                  child: PageStorage(bucket: widget.storage, child: menu),
                ),
                if (widget.detailsOpen)
                  MaterialPage<void>(
                    key: _detailKey,
                    child: ColoredBox(
                      color: AstryxPalette.of(context).surface,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (widget.value.backgroundEffects &&
                              !MediaQuery.disableAnimationsOf(context))
                            const AstryxBackdrop(),
                          PageStorage(
                            bucket: widget.storage,
                            child: _detail(narrow, compact),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              onDidRemovePage: (page) {
                if (page.key != _detailKey) return;
                _select(_section, details: false);
              },
            ),
          );
        }
        return Row(
          children: [
            SizedBox(
              width: compact ? 164 : 256,
              child: PageStorage(bucket: widget.storage, child: menu),
            ),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              child: PageStorage(
                bucket: widget.storage,
                child: _detail(narrow, compact),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _menu(bool narrow, bool compact) {
    final palette = AstryxPalette.of(context);
    final typography = Theme.of(context).textTheme;
    return ListView(
      key: const PageStorageKey('settings-menu-list'),
      primary: false,
      padding: EdgeInsets.fromLTRB(
        compact ? 8 : (narrow ? 20 : 12),
        compact ? 12 : (narrow ? 24 : 16),
        compact ? 8 : (narrow ? 20 : 12),
        16 + widget.bottomInset,
      ),
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
          child: Semantics(
            header: true,
            child: Text(_t('Settings', '设置'), style: typography.headlineSmall),
          ),
        ),
        SizedBox(height: compact ? 10 : 16),
        for (final item in _Section.values) ...[
          if (item == _Section.about)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(),
            ),
          AstryxButton(
            key: Key('settings-${item.name}'),
            height: compact ? 44 : 56,
            padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
            selected: !narrow && _section == item,
            background: !narrow && _section == item
                ? palette.selected
                : Colors.transparent,
            onPressed: () => _select(item, details: true),
            child: Row(
              children: [
                AstryxIcon(item.icon),
                SizedBox(width: compact ? 10 : 16),
                Expanded(
                  child: Text(_label(item), style: typography.bodyLarge),
                ),
                if (narrow)
                  AstryxIcon(
                    'chevron_right',
                    size: 20,
                    color: palette.secondary,
                  ),
              ],
            ),
          ),
          SizedBox(height: compact ? 4 : 8),
        ],
        for (final link in _aboutLinks)
          Padding(
            padding: EdgeInsets.only(bottom: compact ? 4 : 8),
            child: AstryxButton(
              key: Key('settings-link-${link.name}'),
              height: compact ? 44 : 56,
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
              onPressed: () => unawaited(_openAboutLink(link)),
              child: Row(
                children: [
                  AstryxIcon(link.icon),
                  SizedBox(width: compact ? 10 : 16),
                  Expanded(
                    child: Text(
                      _t(link.english, link.chinese),
                      style: typography.bodyLarge,
                    ),
                  ),
                  if (!compact)
                    Icon(Icons.open_in_new, size: 18, color: palette.secondary),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _detail(bool narrow, bool compact) => ListView(
    key: PageStorageKey('settings-${_section.name}-list'),
    primary: false,
    padding: EdgeInsets.fromLTRB(
      16,
      compact ? 12 : 16,
      16,
      32 + widget.bottomInset,
    ),
    children: [
      Row(
        children: [
          if (narrow) ...[
            AstryxButton(
              key: const Key('settings-back'),
              label: _t('Back to settings', '返回设置'),
              onPressed: () => _navigator.currentState?.maybePop(),
              child: const AstryxIcon('back', size: 20),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                _label(_section),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      ...switch (_section) {
        _Section.appearance => _appearance(),
        _Section.display => _display(),
        _Section.compatibility => _compatibility(),
        _Section.storage => [
          _heading(_t('Storage', '存储')),
          _cacheRow(),
          _row(
            _t('Game library', '游戏库'),
            _t(
              widget.games == 1 ? '1 game' : '${widget.games} games',
              '${widget.games} 部游戏',
            ),
          ),
          _row(
            _t('Imported files', '导入文件'),
            kIsWeb
                ? _t(
                    'Imported folders and saves are stored in this browser.',
                    '导入的目录和存档会保存在此浏览器中。',
                  )
                : runtimeIsAndroid
                ? _t(
                    'Imported folders and new saves are stored in the app’s private game library.',
                    '导入的目录和新存档会保存在应用的专用游戏库。',
                  )
                : _t(
                    'The app opens imported folders in place and extracts archives to its Games folder.',
                    '目录导入会使用原文件夹，压缩包会解压到应用的 Games 文件夹。',
                  ),
          ),
          if (!kIsWeb && !runtimeIsAndroid)
            _row(
              _t('Save backups', '存档备份'),
              _t(
                'Open a game’s details to export or restore its saves, including from iCloud Drive.',
                '在游戏详情中导出或恢复存档，也可以使用 iCloud Drive。',
              ),
              action: TextButton(
                key: const Key('settings-open-library'),
                onPressed: widget.showLibrary,
                child: Text(_t('Open library', '打开游戏库')),
              ),
            ),
        ],
        _Section.diagnostics => _diagnostics(),
        _Section.about => [
          _heading('Aether'),
          if (widget.appVersion case final version?)
            _row(_t('App version', '应用版本'), version),
          _row(
            _t('Interface', '界面版本'),
            _t('Astryx · Flutter preview', 'Astryx · Flutter 预览版'),
          ),
          _heading(_t('Community & support', '社区与支持')),
          for (final link in _aboutLinks)
            _row(
              _t(link.english, link.chinese),
              switch (link) {
                _AboutLink.qq => _t(
                  'Open the QQ group invite',
                  '打开 Aether QQ 群邀请',
                ),
                _AboutLink.telegram => _t(
                  'Get updates and chat with other players',
                  '获取更新、反馈问题并和其他玩家交流',
                ),
                _AboutLink.review => _t(
                  'Share your experience on the App Store',
                  '前往 App Store 分享你的使用体验',
                ),
              },
              action: TextButton(
                key: Key('about-link-${link.name}'),
                onPressed: () => unawaited(_openAboutLink(link)),
                child: Text(
                  link == _AboutLink.review
                      ? _t('Rate', '评分')
                      : _t('Join', '加入'),
                ),
              ),
            ),
        ],
      },
    ],
  );

  List<Widget> _compatibility() {
    final changed = widget.changed;
    final label = _t('KiriKiri plugin load mode', 'KiriKiri 插件加载模式');
    return [
      _heading(_t('Runtime compatibility', '运行时兼容性')),
      _row(_t('Game detection', '游戏识别方式'), _t('Native', '原生')),
      if (supportsKiriKiriPluginLoadMode &&
          (defaultTargetPlatform != TargetPlatform.linux ||
              widget.nativeSessions.contains('kirikiri')))
        _row(
          label,
          _t(
            'Core loads common plugins. Full uses legacy full registration. '
                'Applies the next time you launch a KiriKiri game.',
            '核心兼容加载常用插件。完整兼容使用旧版全量注册。下次启动 KiriKiri 游戏时生效。',
          ),
          editor: Semantics(
            container: true,
            identifier: 'kirikiri-plugin-load-mode',
            label: label,
            child: DropdownButton<KiriKiriPluginLoadMode>(
              key: const Key('plugin-load-mode'),
              isExpanded: true,
              value: widget.pluginLoadMode,
              items: [
                DropdownMenuItem(
                  value: KiriKiriPluginLoadMode.core,
                  child: Text(_t('Core Compatibility', '核心兼容')),
                ),
                DropdownMenuItem(
                  value: KiriKiriPluginLoadMode.full,
                  child: Text(_t('Full Compatibility', '完整兼容')),
                ),
              ],
              onChanged: changed == null
                  ? null
                  : (mode) => changed(pluginLoadMode: mode),
            ),
          ),
        ),
      _row(_t('Available runtimes', '已接入的引擎'), _availableRuntimes),
    ];
  }

  List<Widget> _appearance() {
    final value = widget.value;
    final palette = AstryxPalette.of(context);
    final changed = widget.changed;
    return [
      _heading(_t('Appearance', '外观')),
      _row(
        _t('Theme', '主题'),
        null,
        editor: astryxChoice(
          context,
          keyPrefix: 'theme',
          value: value.dark ? 'dark' : 'light',
          options: [
            ('light', Text(_t('Light', '浅色'))),
            ('dark', Text(_t('Dark', '深色'))),
          ],
          onChanged: changed == null
              ? null
              : (mode) => changed(dark: mode == 'dark'),
        ),
      ),
      _row(
        _t('Background effects', '背景特效'),
        _t(
          'Gently float shapes that match your theme behind the interface',
          '让随主题配色的几何图形在背景中缓缓上浮',
        ),
        action: Semantics(
          label: _t('Background effects', '背景特效'),
          child: SizedBox(
            height: 44,
            child: CupertinoSwitch(
              key: const Key('background-effects'),
              value: value.backgroundEffects,
              activeTrackColor: palette.accent,
              inactiveTrackColor: palette.inputBorder,
              thumbColor: palette.onAccent,
              inactiveThumbColor: palette.surface,
              focusColor: palette.focus,
              onChanged: changed == null
                  ? null
                  : (enabled) => changed(backgroundEffects: enabled),
            ),
          ),
        ),
      ),
      _row(
        _t('Language', '界面语言'),
        null,
        action: DropdownButton<String>(
          key: const Key('language-select'),
          value: value.language,
          items: [
            DropdownMenuItem(value: '', child: Text(_t('System', '跟随系统'))),
            const DropdownMenuItem(value: 'zh', child: Text('简体中文')),
            const DropdownMenuItem(value: 'en', child: Text('English')),
          ],
          onChanged: changed == null
              ? null
              : (language) {
                  if (language == null) return;
                  changed(language: language);
                },
        ),
      ),
      _row(_t('Interface version', '界面版本'), 'Astryx'),
      if (usesTouchGameControls(context)) ..._gameControls(),
    ];
  }

  List<Widget> _gameControls() {
    final value = widget.playback;
    final changed = widget.changed;
    final palette = AstryxPalette.of(context);
    final opacity = '${(value.keyboardOpacity * 100).round()}%';
    final label = _t('Virtual keyboard opacity', '虚拟键盘不透明度');
    return [
      _heading(_t('Game controls', '游戏控制')),
      _row(
        _t('Game controls button', '游戏按键入口'),
        _t(
          'Show the button for on-screen keys during gameplay.',
          '游玩时显示可打开虚拟键盘的按键入口。',
        ),
        action: Semantics(
          label: _t('Game controls button', '游戏按键入口'),
          child: CupertinoSwitch(
            key: const Key('touch-controls-enabled'),
            value: value.touchControls,
            activeTrackColor: palette.accent,
            inactiveTrackColor: palette.inputBorder,
            thumbColor: palette.onAccent,
            inactiveThumbColor: palette.surface,
            focusColor: palette.focus,
            onChanged: changed == null
                ? null
                : (enabled) => changed(touchControls: enabled),
          ),
        ),
      ),
      if (value.touchControls)
        _row(
          label,
          null,
          action: Text(opacity),
          editor: Semantics(
            label: label,
            child: Slider(
              key: const Key('keyboard-opacity'),
              min: 0.2,
              max: 1.0,
              divisions: 16,
              value: value.keyboardOpacity,
              label: opacity,
              onChanged: changed == null
                  ? null
                  : (opacity) => changed(keyboardOpacity: opacity),
            ),
          ),
        ),
    ];
  }

  List<Widget> _display() {
    final changed = widget.changed;
    final scaling = widget.playback.scaling;
    final enhancement = widget.playback.frameEnhancement;
    return [
      _heading(_t('Graphics & rendering', '画面与渲染')),
      if (supportsNativeGameOutputResolution)
        _row(
          _t('Output resolution', '输出分辨率'),
          _t(
            'Default for games without their own resolution setting.',
            '用于未指定输出分辨率的游戏。',
          ),
          editor: Semantics(
            label: _t('Output resolution', '输出分辨率'),
            child: DropdownButton<GameOutputResolution>(
              key: const Key('default-game-output-resolution'),
              isExpanded: true,
              value: widget.playback.outputResolution,
              items: [
                for (final mode in GameOutputResolution.values)
                  DropdownMenuItem(
                    value: mode,
                    child: Text(gameOutputResolutionLabel(context, mode)),
                  ),
              ],
              onChanged: changed == null
                  ? null
                  : (mode) => changed(outputResolution: mode),
            ),
          ),
        ),
      _row(
        _t('Game scaling', '游戏画面缩放算法'),
        _t(
          'Use nearest-neighbor scaling to retain hard pixel edges.',
          '最近邻缩放会保留像素画的硬边。',
        ),
        editor: astryxChoice(
          context,
          keyPrefix: 'game-scaling',
          value: scaling.settingsChoice.id,
          options: [
            for (final mode in GameScaling.values)
              if (mode.isOffered(scaling))
                (mode.id, Text(gameScalingLabel(context, mode))),
          ],
          onChanged: changed == null
              ? null
              : (mode) => changed(scaling: GameScaling.fromId(mode)),
        ),
      ),
      if (showsFrameEnhancement(
        widget.frameEnhancementCapabilities,
        enhancement,
      ))
        _row(
          _t('Frame enhancement', '画面增强'),
          _t(
            'Default for games that inherit this setting.',
            '用于跟随应用画面增强设置的游戏。',
          ),
          editor: GameFrameEnhancementEditor(
            keyPrefix: 'default-frame-enhancement',
            value: enhancement,
            capabilities: widget.frameEnhancementCapabilities,
            onChanged: changed == null
                ? null
                : (value) => changed(frameEnhancement: value),
          ),
        ),
      _row(
        _t('Rendering backend', '渲染后端'),
        _t('Native frame · Flutter texture', '原生帧 · Flutter 纹理'),
      ),
      _row(
        _t('Aspect ratio', '画面比例'),
        _t('Fit window, preserve original aspect ratio', '适配窗口并保留游戏原始比例'),
      ),
    ];
  }

  List<Widget> _diagnostics() {
    final version = widget.appVersion ?? _t('Version unavailable', '无法读取版本');
    final summary = [
      'Aether $version',
      '$runtimeOperatingSystem $runtimeOperatingSystemVersion',
      _availableRuntimes,
    ].join('\n');
    return [
      _heading(_t('Diagnostics & logs', '诊断与日志')),
      _row(
        _t('Diagnostics summary', '诊断摘要'),
        null,
        editor: SelectableText(
          summary,
          key: const Key('settings-diagnostics-summary'),
        ),
        action: TextButton(
          key: const Key('settings-copy-diagnostics'),
          onPressed: () =>
              unawaited(_copy(summary, _t('Diagnostics copied.', '诊断摘要已复制。'))),
          child: Text(_t('Copy', '复制')),
        ),
      ),
      _row(
        _t('Diagnostic logs', '诊断日志'),
        _t(
          'View and export recent import and playback events from this run.',
          '查看并导出本次运行的导入和播放事件。',
        ),
        action: TextButton(
          key: const Key('settings-open-diagnostics'),
          onPressed: () =>
              Navigator.of(context, rootNavigator: true).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => RuntimeDiagnosticsPage(
                    log: widget.diagnostics,
                    appVersion: widget.appVersion,
                    runtimes: widget.nativeSessions,
                  ),
                ),
              ),
          child: Text(_t('Open logs', '查看日志')),
        ),
      ),
    ];
  }

  Widget _cacheRow() {
    final (
      bytes: bytes,
      running: running,
      failed: failed,
      errorCode: errorCode,
    ) = widget.runtimeCache;
    final status = runtimeCacheText(context, widget.runtimeCache);
    final Widget? action;
    if (running != null) {
      action = const SizedBox.square(
        dimension: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (failed != null && errorCode != 'unavailable') {
      action = TextButton(
        key: const Key('retry-runtime-cache'),
        onPressed: () => widget.runCacheOperation(failed),
        child: Text(_t('Retry', '重试')),
      );
    } else if (bytes != null && bytes > 0) {
      action = TextButton(
        key: const Key('clear-runtime-cache'),
        onPressed: () => widget.runCacheOperation(RuntimeCacheOperation.clear),
        child: Text(_t('Clear cache', '清理缓存')),
      );
    } else {
      action = null;
    }
    return Semantics(
      liveRegion: true,
      child: _row(_t('Game cache', '游戏运行缓存'), status, action: action),
    );
  }

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 4),
    child: Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
    ),
  );

  Widget _summary(String summary) =>
      Text(summary, style: Theme.of(context).textTheme.bodySmall);

  Widget _row(String title, String? summary, {Widget? action, Widget? editor}) {
    final style = Theme.of(context).textTheme.titleMedium!;
    final stackAction =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) > 22;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: style),
        if (summary != null) _summary(summary),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              if (action == null || stackAction)
                label
              else
                Row(
                  spacing: 16,
                  children: [
                    Expanded(child: label),
                    action,
                  ],
                ),
              if (action != null && stackAction) action,
              ?editor,
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }
}
