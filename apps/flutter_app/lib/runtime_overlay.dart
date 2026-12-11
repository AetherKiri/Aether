import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Draws native presentation layers in the coordinate system of the game.
class RuntimeOverlayView extends StatelessWidget {
  const RuntimeOverlayView({
    super.key,
    required this.overlay,
    this.fillFrame = false,
  });

  final Map<Object?, Object?> overlay;
  final bool fillFrame;

  static const fontFamily = 'Aether Runtime CJK';
  static Future<void>? _fontLoad;

  static Future<void> loadFont(String path) => _fontLoad ??= _loadFont(path);

  static Future<void> _loadFont(String path) async {
    try {
      await ui.loadFontFromList(
        await File(path).readAsBytes(),
        fontFamily: fontFamily,
      );
    } on FileSystemException {
      // Flutter can still render the text with its platform fonts.
    }
  }

  double _number(Map<Object?, Object?> record, String field) =>
      (record[field] as num).toDouble();

  Widget _label(Map<Object?, Object?> label, double scale) {
    final text = label['text'] as String;
    final visible = label['visible'] as int;
    final runes = text.runes.toList();
    final end = visible < 0 ? runes.length : math.min(visible, runes.length);
    final shown = String.fromCharCodes(runes.take(end));
    return Positioned(
      left: _number(label, 'x') * scale,
      top: _number(label, 'y') * scale,
      width: _number(label, 'width') * scale,
      height: _number(label, 'height') * scale,
      child: ClipRect(
        child: Text.rich(
          TextSpan(
            text: shown,
            children: [
              if (end < runes.length)
                TextSpan(
                  text: String.fromCharCodes(runes.skip(end)),
                  style: const TextStyle(color: Colors.transparent),
                ),
            ],
          ),
          semanticsLabel: shown,
          style: TextStyle(
            fontFamily: fontFamily,
            fontSize: _number(label, 'fontSize') * scale,
            color: Color(label['color'] as int),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = _number(overlay, 'width');
    final height = _number(overlay, 'height');
    final labels = (overlay['labels'] as List).cast<Map<Object?, Object?>>();
    final sprite = overlay['sprite'] as Map<Object?, Object?>?;
    Widget contents(double scale) => SizedBox(
      width: width * scale,
      height: height * scale,
      child: Stack(
        children: [
          for (final label in labels) _label(label, scale),
          if (sprite != null)
            _RuntimeSprite(
              path: sprite['path'] as String,
              center: Offset(
                _number(sprite, 'x') * scale,
                _number(sprite, 'y') * scale,
              ),
              scale: scale,
              frames: sprite['frames'] as int,
              frame: sprite['frame'] as int,
            ),
        ],
      ),
    );
    if (fillFrame) {
      // Scale the entire layer so its labels and sprites follow the same
      // horizontal and vertical transform as the texture.
      return IgnorePointer(
        child: FittedBox(fit: BoxFit.fill, child: contents(1)),
      );
    }
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = math.min(
            constraints.maxWidth / width,
            constraints.maxHeight / height,
          );
          return Center(child: contents(scale));
        },
      ),
    );
  }
}

class _RuntimeSprite extends StatefulWidget {
  const _RuntimeSprite({
    required this.path,
    required this.center,
    required this.scale,
    required this.frames,
    required this.frame,
  });

  final String path;
  final Offset center;
  final double scale;
  final int frames;
  final int frame;

  @override
  State<_RuntimeSprite> createState() => _RuntimeSpriteState();
}

class _RuntimeSpriteState extends State<_RuntimeSprite> {
  ui.Image? _image;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_RuntimeSprite oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    _image?.dispose();
    _image = null;
    try {
      // Providers can overwrite the same cache path for different games.
      final bytes = await File(widget.path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        if (!mounted || generation != _loadGeneration) {
          frame.image.dispose();
          return;
        }
        setState(() => _image = frame.image);
      } finally {
        codec.dispose();
      }
    } on Exception {
      // An unavailable wait sprite leaves the dialogue visible.
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null || image.width % widget.frames != 0) {
      return const SizedBox.shrink();
    }
    final sourceWidth = image.width / widget.frames;
    final width = sourceWidth * widget.scale;
    final height = image.height * widget.scale;
    return Positioned(
      left: widget.center.dx - width / 2,
      top: widget.center.dy - height / 2,
      width: width,
      height: height,
      child: CustomPaint(
        painter: _SpriteFrame(
          image,
          Rect.fromLTWH(
            sourceWidth * widget.frame,
            0,
            sourceWidth,
            image.height.toDouble(),
          ),
        ),
      ),
    );
  }
}

class _SpriteFrame extends CustomPainter {
  const _SpriteFrame(this.image, this.source);

  final ui.Image image;
  final Rect source;

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawImageRect(image, source, Offset.zero & size, Paint());

  @override
  bool shouldRepaint(_SpriteFrame oldDelegate) =>
      image != oldDelegate.image || source != oldDelegate.source;
}
