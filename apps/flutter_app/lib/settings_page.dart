import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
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
    required this.value,
    required this.changed,
    required this.dirty,
    required this.busy,
    required this.save,
    required this.cancel,
    required this.games,
    required this.bottomInset,
  });

  final Appearance value;
  final ValueChanged<Appearance> changed;
  final bool dirty;
  final bool busy;
  final VoidCallback save;
  final VoidCallback cancel;
  final int games;
  final double bottomInset;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _detailKey = ValueKey('settings-detail');
  static const _menuLabelStyle = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w400,
  );
  final _navigator = GlobalKey<NavigatorState>();
  _Section _section = _Section.appearance;
  bool _details = false;
  String? _editor;

  double get _scrollInset => widget.dirty ? 0.0 : widget.bottomInset;

  String _t(String en, String zh) => tr(context, en, zh);
  String _label(_Section item) => _t(item.english, item.chinese);
  bool get _iosPreview => Theme.of(context).platform == TargetPlatform.iOS;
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
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_t('Could not open link', '无法打开链接')),
        content: SelectableText(link.url),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(_t('Close', '关闭')),
          ),
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link.url));
              if (dialogContext.mounted) Navigator.pop(dialogContext);
            },
            child: Text(_t('Copy link', '复制链接')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            MediaQuery.orientationOf(context) == Orientation.landscape &&
            MediaQuery.sizeOf(context).height < 500 &&
            constraints.maxWidth >= 480;
        final narrow = !compact && constraints.maxWidth <= 768;
        final menu = _menu(narrow, compact);
        if (narrow) {
          return Column(
            children: [
              Expanded(
                child: NavigatorPopHandler<Object?>(
                  onPopWithResult: (_) => _navigator.currentState?.maybePop(),
                  child: Navigator(
                    key: _navigator,
                    pages: [
                      MaterialPage<void>(
                        key: const ValueKey('settings-menu'),
                        child: menu,
                      ),
                      if (_details)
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
                                _detail(narrow, compact),
                              ],
                            ),
                          ),
                        ),
                    ],
                    onDidRemovePage: (page) {
                      if (page.key != _detailKey) return;
                      setState(() {
                        _details = false;
                        _editor = null;
                      });
                    },
                  ),
                ),
              ),
              if (widget.dirty) _footer(),
            ],
          );
        }
        return Row(
          children: [
            SizedBox(width: compact ? 164 : 256, child: menu),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              child: Column(
                children: [
                  Expanded(child: _detail(narrow, compact)),
                  if (widget.dirty) _footer(),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _menu(bool narrow, bool compact) {
    final palette = AstryxPalette.of(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(
        compact ? 8 : (narrow ? 20 : 12),
        compact ? 12 : (narrow ? 24 : 16),
        compact ? 8 : (narrow ? 20 : 12),
        16 + _scrollInset,
      ),
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
          child: Text(
            _t('Settings', '设置'),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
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
            onPressed: () => setState(() {
              _section = item;
              _details = true;
              _editor = null;
            }),
            child: Row(
              children: [
                AstryxIcon(item.icon),
                SizedBox(width: compact ? 10 : 16),
                Expanded(child: Text(_label(item), style: _menuLabelStyle)),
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
                      style: _menuLabelStyle,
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
    key: ValueKey(_section),
    padding: EdgeInsets.fromLTRB(16, compact ? 12 : 16, 16, 32 + _scrollInset),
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
          Text(
            _label(_section),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      const SizedBox(height: 16),
      ...switch (_section) {
        _Section.appearance => _appearance(),
        _Section.display => [
          _heading(_t('Graphics & rendering', '画面与渲染')),
          _row(
            _t('Rendering backend', '渲染后端'),
            _t('Native frame · Flutter texture', '原生帧 · Flutter 纹理'),
          ),
          _row(
            _t('Aspect ratio', '画面比例'),
            _t('Fit window, preserve original aspect ratio', '适配窗口并保留游戏原始比例'),
          ),
        ],
        _Section.compatibility => [
          _heading(_t('Runtime compatibility', '运行时兼容性')),
          _row(
            _t('Game detection', '游戏识别方式'),
            _iosPreview ? _t('Pending', '待接入') : _t('Native', '原生'),
          ),
          _row(
            _t('Available runtimes', '已接入的引擎'),
            _iosPreview
                ? _t('Interface preview', '界面预览')
                : 'ONScripterYuri · AliceSoft System 1–3',
          ),
        ],
        _Section.storage => [
          _heading(_t('Storage', '存储')),
          _row(
            _t('Game library', '游戏库'),
            _t('${widget.games} folders', '${widget.games} 个文件夹'),
          ),
          _row(
            _t('Imported files', '导入文件'),
            _t('Game files stay in their original folders.', '游戏文件保留在原文件夹。'),
          ),
        ],
        _Section.diagnostics => [
          _heading(_t('Diagnostics & logs', '诊断与日志')),
          _row(
            _t('Runtime log', '运行时日志'),
            _t(
              _iosPreview
                  ? 'Playback diagnostics will be available with the iOS player.'
                  : 'Launch decisions and runtime errors appear in the macOS Console.',
              _iosPreview
                  ? '接入 iOS 播放器后可使用运行时诊断。'
                  : '启动路由和运行时错误可在 macOS「控制台」中查看。',
            ),
          ),
        ],
        _Section.about => [
          _heading('Aether'),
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

  List<Widget> _appearance() {
    final value = widget.value;
    final palette = AstryxPalette.of(context);
    final language = switch (value.language) {
      'zh' => '简体中文',
      'en' => 'English',
      _ => _t('System', '跟随系统'),
    };
    return [
      _heading(
        _t('Appearance', '外观'),
        _t(
          'Make every story feel at home with an interface that suits you.',
          '选择适合你的界面，让每一段故事都有舒适的开始。',
        ),
      ),
      _editable(
        'theme',
        _t('Theme', '主题'),
        value.dark ? 'Dark' : 'Light',
        astryxChoice(
          context,
          keyPrefix: 'theme',
          value: value.dark ? 'dark' : 'light',
          height: 36,
          options: const [('light', Text('Light')), ('dark', Text('Dark'))],
          onChanged: (mode) => widget.changed((
            dark: mode == 'dark',
            backgroundEffects: value.backgroundEffects,
            language: value.language,
          )),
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
              onChanged: (enabled) => widget.changed((
                dark: value.dark,
                backgroundEffects: enabled,
                language: value.language,
              )),
            ),
          ),
        ),
      ),
      _editable(
        'language',
        _t('Language', '界面语言'),
        language,
        DropdownButton<String>(
          key: const Key('language-select'),
          value: value.language,
          items: [
            DropdownMenuItem(value: '', child: Text(_t('System', '跟随系统'))),
            const DropdownMenuItem(value: 'zh', child: Text('简体中文')),
            const DropdownMenuItem(value: 'en', child: Text('English')),
          ],
          onChanged: (language) {
            if (language == null) return;
            widget.changed((
              dark: value.dark,
              backgroundEffects: value.backgroundEffects,
              language: language,
            ));
          },
        ),
      ),
      _row(_t('Interface version', '界面版本'), 'Astryx'),
    ];
  }

  Widget _heading(String title, [String? summary]) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
        if (summary != null) ...[const SizedBox(height: 4), _summary(summary)],
      ],
    ),
  );

  Widget _summary(String summary) => Text(
    summary,
    style: TextStyle(fontSize: 14, color: AstryxPalette.of(context).secondary),
  );

  Widget _row(
    String title,
    String? summary, {
    Widget? action,
    Widget? editor,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (summary != null) _summary(summary),
                    ],
                  ),
                ),
                if (action != null) ...[const SizedBox(width: 16), action],
              ],
            ),
            if (editor != null) ...[const SizedBox(height: 16), editor],
          ],
        ),
      ),
      const Divider(),
    ],
  );

  Widget _editable(String id, String title, String summary, Widget editor) {
    final expanded = id == _editor;
    return _row(
      title,
      expanded ? null : summary,
      editor: expanded ? editor : null,
      action: AstryxButton(
        key: Key('edit-$id'),
        onPressed: () => setState(() => _editor = expanded ? null : id),
        child: Text(expanded ? _t('Close', '收起') : _t('Edit', '编辑')),
      ),
    );
  }

  Widget _footer() => ColoredBox(
    color: AstryxPalette.of(context).surface,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + widget.bottomInset),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              AstryxButton(
                key: const Key('cancel-settings'),
                background: AstryxPalette.of(context).subtle,
                onPressed: widget.busy
                    ? null
                    : () {
                        setState(() => _editor = null);
                        widget.cancel();
                      },
                child: Text(_t('Cancel', '取消')),
              ),
              const SizedBox(width: 12),
              AstryxButton(
                key: const Key('save-settings'),
                primary: true,
                onPressed: widget.busy ? null : widget.save,
                child: Text(_t('Save changes', '保存更改')),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
