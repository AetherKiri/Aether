import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

String tr(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

const _iconDir = 'packages/aether_assets/ui/astryx/';

class AstryxPalette {
  const AstryxPalette(this.dark);

  factory AstryxPalette.of(BuildContext context) =>
      AstryxPalette(Theme.of(context).brightness == Brightness.dark);

  final bool dark;

  // The neutral palette comes from apps/shared_assets/lib/ui/astryx/tokens.json.
  Color get canvas => Color(dark ? 0xFF1B1B1B : 0xFFF1F1F1);
  Color get surface => Color(dark ? 0xFF262626 : 0xFFFFFFFF);
  Color get subtle => Color(dark ? 0x1AFFFFFF : 0x0F000000);
  Color get selected => Color(dark ? 0xFF474747 : 0xFFD4D4D4);
  Color get ink => dark ? Colors.white : Colors.black;
  Color get secondary => Color(dark ? 0xFF9E9E9E : 0xFF474747);
  Color get border => Color(dark ? 0x1AFFFFFF : 0x14000000);
  Color get inputBorder => Color(dark ? 0xFF525252 : 0xFFD4D4D4);
  Color get accent => Color(dark ? 0xFFF1F1F1 : 0xFF1B1B1B);
  Color get onAccent => Color(dark ? 0xFF111111 : 0xFFFFFFFF);
  Color get focus => Color(dark ? 0xFF6D9CFE : 0xFF0074E2);

  ThemeData theme() => ThemeData(
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: dark ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: accent,
          onPrimary: onAccent,
          surface: surface,
          onSurface: ink,
          onSurfaceVariant: secondary,
          outline: inputBorder,
        ),
    scaffoldBackgroundColor: canvas,
    fontFamily: 'Figtree',
    splashFactory: NoSplash.splashFactory,
    dividerTheme: DividerThemeData(color: border, thickness: 1, space: 1),
  );
}

class AstryxIcon extends StatelessWidget {
  const AstryxIcon(this.name, {super.key, this.size = 24, this.color});
  final String name;
  final double size;
  final Color? color;

  static Future<Uint8List> tabImage(String name) async {
    final source = await vg.loadPicture(
      SvgAssetLoader('$_iconDir$name.svg'),
      null,
    );
    // UIKit receives a 24 pt template image at 3x.
    const pixels = 72;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..scale(pixels / source.size.width, pixels / source.size.height)
      ..drawPicture(source.picture);
    final picture = recorder.endRecording();
    source.picture.dispose();
    final image = await picture.toImage(pixels, pixels);
    picture.dispose();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) throw StateError('Could not rasterize $name.');
    return png.buffer.asUint8List();
  }

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
    '$_iconDir$name.svg',
    width: size,
    height: size,
    colorFilter: ColorFilter.mode(
      color ?? AstryxPalette.of(context).ink,
      BlendMode.srcIn,
    ),
    excludeFromSemantics: true,
  );
}

class AstryxButton extends StatelessWidget {
  const AstryxButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.primary = false,
    this.background = Colors.transparent,
    this.height = 44,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
    this.label,
    this.selected = false,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final bool primary;
  final Color background;
  final double height;
  final EdgeInsets padding;
  final String? label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = AstryxPalette.of(context);
    final button = TextButton(
      onPressed: onPressed,
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return palette.secondary;
          return primary ? palette.onAccent : palette.ink;
        }),
        backgroundColor: WidgetStatePropertyAll(
          primary ? palette.accent : background,
        ),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return palette.focus.withValues(alpha: 0.16);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.pressed)) {
            return (primary ? palette.onAccent : palette.ink).withValues(
              alpha: 0.09,
            );
          }
          return Colors.transparent;
        }),
        side: WidgetStateProperty.resolveWith(
          (states) => BorderSide(
            color: states.contains(WidgetState.focused)
                ? palette.focus
                : Colors.transparent,
            width: 2,
          ),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        minimumSize: WidgetStatePropertyAll(Size(0, height)),
        padding: WidgetStatePropertyAll(padding),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontFamily: 'Figtree',
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      child: child,
    );
    final semanticButton = Semantics(selected: selected, child: button);
    return label == null
        ? semanticButton
        : Tooltip(message: label!, child: semanticButton);
  }
}

Widget astryxChoice(
  BuildContext context, {
  required List<(String, Widget)> options,
  required String value,
  required ValueChanged<String> onChanged,
  double height = 44,
  required String keyPrefix,
}) {
  final palette = AstryxPalette.of(context);
  return CupertinoSlidingSegmentedControl<String>(
    groupValue: value,
    proportionalWidth: true,
    backgroundColor: palette.subtle,
    thumbColor: palette.surface,
    padding: const EdgeInsets.all(2),
    onValueChanged: (choice) {
      if (choice != null) onChanged(choice);
    },
    children: {
      for (final (id, child) in options)
        id: SizedBox(
          key: Key('$keyPrefix-$id'),
          height: height - 4,
          child: Center(
            widthFactor: 1,
            child: DefaultTextStyle.merge(
              style: TextStyle(
                color: palette.ink,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                fontFamily: 'Figtree',
              ),
              child: child,
            ),
          ),
        ),
    },
  );
}

class AstryxBackdrop extends StatefulWidget {
  const AstryxBackdrop({super.key});

  @override
  State<AstryxBackdrop> createState() => _AstryxBackdropState();
}

class _AstryxBackdropState extends State<AstryxBackdrop>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 48),
  )..repeat();

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _GlyphPainter(
            AstryxPalette.of(context).ink,
            reducedMotion ? const AlwaysStoppedAnimation(0.0) : _motion,
          ),
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.color, this.motion) : super(repaint: motion);
  final Color color;
  final Animation<double> motion;

  @override
  void paint(Canvas canvas, Size size) {
    final random = math.Random(27);
    final count = (size.width * size.height ~/ 22000).clamp(12, 36);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    for (var index = 0; index < count; index++) {
      final x = 0.04 + 0.92 * random.nextDouble();
      final progress = (motion.value + random.nextDouble()) % 1.0;
      final radius = 7.0 + 6.0 * random.nextDouble();
      final theta = math.pi * 2 * progress;
      final fade = math.min(1.0, math.min(progress, 1 - progress) * 10);
      paint
        ..color = color.withValues(alpha: 0.09 * fade)
        ..strokeWidth = radius * 0.3;
      canvas.save();
      canvas.translate(
        size.width * x + 10 * math.sin(theta),
        (1 - progress) * (size.height + 52) - 26,
      );
      canvas.rotate(0.2 * math.cos(theta));
      switch (index % 4) {
        case 0:
          canvas.drawCircle(Offset.zero, radius * 0.85, paint);
        case 1:
          canvas.drawPath(
            Path()
              ..moveTo(0, -radius)
              ..lineTo(radius * 0.9, radius * 0.7)
              ..lineTo(-radius * 0.9, radius * 0.7)
              ..close(),
            paint,
          );
        case 2:
          final arm = radius * .78;
          canvas.drawLine(Offset(-arm, -arm), Offset(arm, arm), paint);
          canvas.drawLine(Offset(-arm, arm), Offset(arm, -arm), paint);
        case 3:
          canvas.drawRect(
            Rect.fromCenter(
              center: Offset.zero,
              width: radius * 1.6,
              height: radius * 1.6,
            ),
            paint,
          );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.motion != motion;
}
