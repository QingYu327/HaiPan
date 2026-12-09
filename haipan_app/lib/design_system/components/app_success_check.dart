import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../tokens/app_motion.dart';

/// 成功勾选：圆环收拢 + 勾线描边，切到 false 时反向收回。
class AppSuccessCheck extends StatelessWidget {
  const AppSuccessCheck({
    super.key,
    required this.checked,
    this.size = 44,
    this.color,
  });

  final bool checked;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final reduce = AppMotion.reduced(context);
    final paintColor = color ?? Theme.of(context).colorScheme.primary;
    return SizedBox(
      width: size,
      height: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: checked ? 1 : 0),
        duration: reduce
            ? Duration.zero
            : AppMotion.scaled(context, AppMotion.long1),
        curve: AppMotion.curveOrLinear(context, Curves.easeOutCubic),
        builder: (context, t, _) =>
            CustomPaint(painter: _CheckPainter(t, paintColor)),
      ),
    );
  }
}

class _CheckPainter extends CustomPainter {
  const _CheckPainter(this.progress, this.color);

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final stroke = size.shortestSide * 0.075;

    final ring = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;

    final ringT = (progress / 0.55).clamp(0.0, 1.0);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius - stroke / 2),
      -math.pi / 2,
      2 * math.pi * ringT,
      false,
      ring,
    );

    final checkT = ((progress - 0.45) / 0.55).clamp(0.0, 1.0);
    if (checkT <= 0) return;

    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.28, h * 0.52)
      ..lineTo(w * 0.44, h * 0.68)
      ..lineTo(w * 0.72, h * 0.36);
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * checkT),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_CheckPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
