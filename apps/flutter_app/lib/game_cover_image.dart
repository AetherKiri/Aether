import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'astryx.dart';
import 'shell_model.dart';

Future<Uint8List?> readGameCover(GameEntry game, {bool small = false}) async {
  try {
    return await runtimeChannel.invokeMethod<Uint8List>('coverPreview', {
      ...game.folder,
      if (small) 'small': '1',
    });
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

class GameCoverImage extends StatefulWidget {
  const GameCoverImage({
    super.key,
    required this.game,
    required this.iconSize,
    this.small = false,
    this.revision = 0,
  });

  final GameEntry game;
  final double iconSize;
  final bool small;
  final int revision;

  @override
  State<GameCoverImage> createState() => _GameCoverImageState();
}

class _GameCoverImageState extends State<GameCoverImage> {
  late Future<Uint8List?> _preview = readGameCover(
    widget.game,
    small: widget.small,
  );

  @override
  void didUpdateWidget(GameCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.game.path != widget.game.path ||
        oldWidget.game.bookmark != widget.game.bookmark ||
        oldWidget.small != widget.small ||
        oldWidget.revision != widget.revision) {
      _preview = readGameCover(widget.game, small: widget.small);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    final placeholder = ColoredBox(
      color: palette.subtle,
      child: Center(
        child: AstryxIcon(
          'library',
          size: widget.iconSize,
          color: palette.secondary,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: FutureBuilder<Uint8List?>(
        key: ObjectKey(_preview),
        future: _preview,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          return bytes == null || bytes.isEmpty
              ? placeholder
              : Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => placeholder,
                );
        },
      ),
    );
  }
}
