import 'package:flutter/material.dart';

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
  });

  final Appearance value;
  final ValueChanged<Appearance> changed;
  final bool dirty;
  final bool busy;
  final VoidCallback save;
  final VoidCallback cancel;
  final int games;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  _Section _section = _Section.appearance;
  bool _details = false;
  String? _editor;

  String _t(String en, String zh) => tr(context, en, zh);
  String _label(_Section item) => _t(item.english, item.chinese);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth <= 768;
        final menu = _menu(narrow);
        final details = _detail(narrow);
        if (narrow) {
          return Column(
            children: [
              Expanded(child: _details ? details : menu),
              if (widget.dirty) _footer(),
            ],
          );
        }
        return Row(
          children: [
            SizedBox(width: 256, child: menu),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              child: Column(
                children: [
                  Expanded(child: details),
                  if (widget.dirty) _footer(),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _menu(bool narrow) {
    final palette = AstryxPalette.of(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(
        narrow ? 20 : 12,
        narrow ? 24 : 16,
        narrow ? 20 : 12,
        16,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            _t('Settings', '设置'),
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 16),
        for (final item in _Section.values) ...[
          if (item == _Section.about)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(),
            ),
          AstryxButton(
            key: Key('settings-${item.name}'),
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 16),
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
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    _label(item),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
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
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _detail(bool narrow) => ListView(
    key: ValueKey(_section),
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
    children: [
      Row(
        children: [
          if (narrow) ...[
            AstryxButton(
              key: const Key('settings-back'),
              label: _t('Back to settings', '返回设置'),
              onPressed: () => setState(() {
                _details = false;
                _editor = null;
              }),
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
          _row(_t('Game detection', '游戏识别方式'), _t('Native', '原生')),
          _row(
            _t('Available runtimes', '已接入的引擎'),
            'ONScripterYuri · AliceSoft System 1–3',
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
              'Launch decisions and runtime errors appear in the macOS Console.',
              '启动路由和运行时错误可在 macOS「控制台」中查看。',
            ),
          ),
        ],
        _Section.about => [
          _heading('Aether'),
          _row(
            _t('Interface', '界面版本'),
            _t('Astryx · Flutter preview', 'Astryx · Flutter 预览版'),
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
          iconPrefix: 'theme',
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
          toggled: value.backgroundEffects,
          child: AstryxButton(
            key: const Key('background-effects'),
            padding: const EdgeInsets.symmetric(horizontal: 2),
            onPressed: () => widget.changed((
              dark: value.dark,
              backgroundEffects: !value.backgroundEffects,
              language: value.language,
            )),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 125),
              width: 44,
              height: 26,
              padding: const EdgeInsets.all(3),
              alignment: value.backgroundEffects
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: value.backgroundEffects
                    ? palette.accent
                    : palette.inputBorder,
                borderRadius: BorderRadius.circular(13),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: value.backgroundEffects
                      ? palette.onAccent
                      : palette.surface,
                  shape: BoxShape.circle,
                ),
                child: const SizedBox.square(dimension: 20),
              ),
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
          padding: const EdgeInsets.all(16),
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
