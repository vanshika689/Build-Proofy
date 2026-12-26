import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';

enum SealMark { none, check, gap }

// Ring of ticks that fills with progress and is stamped when confirmed
class ProofSeal extends StatelessWidget {
  const ProofSeal({
    super.key,
    required this.progress,
    required this.color,
    this.mark = SealMark.none,
    this.size = 112,
  });

  final double progress;
  final Color color;
  final SealMark mark;
  final double size;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: progress.clamp(0, 1)),
        duration: Duration(milliseconds: reduceMotion ? 0 : 500),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) => CustomPaint(
          size: Size.square(size),
          painter: _SealPainter(
            progress: value,
            color: color,
            track: context.colors.outlineVariant,
            mark: mark,
          ),
        ),
      ),
    );
  }
}

class _SealPainter extends CustomPainter {
  const _SealPainter({
    required this.progress,
    required this.color,
    required this.track,
    required this.mark,
  });

  static const _ticks = 48;

  final double progress;
  final Color color;
  final Color track;
  final SealMark mark;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2;
    final paint = Paint()
      ..strokeWidth = size.width * 0.026
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < _ticks; i++) {
      final direction = Offset.fromDirection(2 * pi * i / _ticks - pi / 2);
      paint.color = i < progress * _ticks ? color : track;
      canvas.drawLine(
        center + direction * radius * 0.8,
        center + direction * radius * 0.97,
        paint,
      );
    }

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.07
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    Offset at(double x, double y) => Offset(size.width * x, size.height * y);
    switch (mark) {
      case SealMark.check:
        canvas.drawPath(
          Path()..addPolygon([
            at(0.33, 0.52),
            at(0.45, 0.64),
            at(0.68, 0.38),
          ], false),
          stroke,
        );
      case SealMark.gap:
        canvas.drawLine(at(0.34, 0.5), at(0.42, 0.5), stroke);
        canvas.drawLine(at(0.58, 0.5), at(0.66, 0.5), stroke);
      case SealMark.none:
    }
  }

  @override
  bool shouldRepaint(_SealPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.track != track ||
      old.mark != mark;
}
