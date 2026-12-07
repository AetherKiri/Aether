import 'package:flutter/material.dart';

import 'astryx.dart';
import 'shell_model.dart';

class GameDetailsPage extends StatefulWidget {
  const GameDetailsPage({super.key, required this.game, required this.rename});

  final GameEntry game;
  final Future<bool> Function(String) rename;

  @override
  State<GameDetailsPage> createState() => _GameDetailsPageState();
}

class _GameDetailsPageState extends State<GameDetailsPage> {
  late String _title = widget.game.title;
  bool _saving = false;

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
    return Scaffold(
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
                    ],
                  ),
                ),
              ),
            ],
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
