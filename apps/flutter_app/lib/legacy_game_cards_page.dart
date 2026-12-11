import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart' show normalizeQlieStartupScript;

class LegacyGameCard {
  const LegacyGameCard({
    required this.title,
    required this.lastPlayed,
    required this.playDurationSeconds,
    this.locationName,
    this.launchFile,
    this.startupScript = '',
    this.directFile,
    this.invalidLaunchFile = false,
  });

  final String title;
  final String? locationName;
  final String? launchFile;
  final String startupScript;
  final String? directFile;
  final bool invalidLaunchFile;
  final int lastPlayed;
  final int playDurationSeconds;

  static LegacyGameCard? fromNative(Object? value) => switch (value) {
    {
      'title': final String title,
      'lastPlayed': final int lastPlayed,
      'playDurationSeconds': final int duration,
    }
        when title.isNotEmpty =>
      LegacyGameCard(
        title: title,
        lastPlayed: lastPlayed,
        playDurationSeconds: duration,
        locationName: switch (value['locationName']) {
          final String location => location,
          _ => null,
        },
        launchFile: switch (value['launchFile']) {
          final String entry => entry,
          _ => null,
        },
        startupScript: switch (value['startupScript']) {
          final String script => normalizeQlieStartupScript(script) ?? '',
          _ => '',
        },
        directFile: switch (value['directFile']) {
          final String file when file.isNotEmpty => file,
          _ => null,
        },
        invalidLaunchFile: value['invalidLaunchFile'] == true,
      ),
    _ => null,
  };
}

enum LegacyCardLink { cancelled, added, alreadyPresent }

class LegacyGameCardsPage extends StatefulWidget {
  const LegacyGameCardsPage({
    super.key,
    required this.cards,
    required this.linkCard,
  });

  final List<LegacyGameCard> cards;
  final Future<LegacyCardLink> Function(BuildContext, LegacyGameCard) linkCard;

  @override
  State<LegacyGameCardsPage> createState() => _LegacyGameCardsPageState();
}

class _LegacyGameCardsPageState extends State<LegacyGameCardsPage> {
  int? _linking;
  final _completed = <int, LegacyCardLink>{};
  final _errors = <int, String>{};

  Future<void> _link(int index) async {
    if (_linking != null) return;
    setState(() {
      _errors.remove(index);
      _linking = index;
    });
    try {
      final linked = await widget.linkCard(context, widget.cards[index]);
      if (!mounted || linked == LegacyCardLink.cancelled) return;
      setState(() => _completed[index] = linked);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _errors[index] = error.code);
    } finally {
      if (mounted) setState(() => _linking = null);
    }
  }

  String _error(String code) => switch (code) {
    'entry_missing' => tr(
      context,
      'The original launch file is missing from this folder.',
      '所选目录中缺少原来的启动文件。',
    ),
    'entry_outside_game' || 'unsupported_entry' => tr(
      context,
      'The original launch file is invalid for this folder.',
      '原来的启动文件在所选目录中无效。',
    ),
    'game_cards_save_failed' => tr(
      context,
      'Could not save the game card. Choose the folder again to retry.',
      '无法保存游戏卡片。重新选择目录可重试。',
    ),
    _ => tr(context, 'Could not read the selected game folder.', '无法读取所选游戏目录。'),
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr(context, 'Godot game cards', 'Godot 游戏卡片'))),
    body: SafeArea(
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 12),
        itemCount: widget.cards.length,
        separatorBuilder: (_, _) => const Divider(),
        itemBuilder: (context, index) {
          final card = widget.cards[index];
          final status = switch (_completed[index]) {
            LegacyCardLink.added => tr(context, 'Added to library', '已加入游戏库'),
            LegacyCardLink.alreadyPresent => tr(
              context,
              'Already in library',
              '已在游戏库中',
            ),
            _ => null,
          };
          return ListTile(
            title: Text(card.title),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (card.locationName case final location?
                    when location != card.title && location != card.directFile)
                  Text(location),
                if (card.directFile case final entry?) Text(entry),
                if (card.launchFile case final entry? when entry.isNotEmpty)
                  Text(entry),
                if (card.startupScript.isNotEmpty) Text(card.startupScript),
                if (status != null) Text(status),
                if (card.invalidLaunchFile) Text(_error('entry_outside_game')),
                if (_errors[index] case final code?) Text(_error(code)),
              ],
            ),
            trailing: _linking == index
                ? SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      semanticsLabel: tr(context, 'Adding game', '正在添加游戏'),
                    ),
                  )
                : status == null
                ? TextButton(
                    onPressed: _linking == null && !card.invalidLaunchFile
                        ? () => _link(index)
                        : null,
                    child: Text(
                      card.directFile == null
                          ? tr(context, 'Choose folder', '选择目录')
                          : tr(context, 'Choose containing folder', '选择文件所在目录'),
                    ),
                  )
                : const Icon(Icons.check),
          );
        },
      ),
    ),
  );
}
