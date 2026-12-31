import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/muse_theme.dart';

/// Restrained, GPU-painted studio acoustic aura behind Now Playing artwork.
/// Gently breathes and shifts harmonics strictly while audio is playing,
/// painting directly off the AnimationController with zero widget rebuilds
/// and respecting reduced-motion accessibility settings.
class AmbientStageVisualizer extends StatefulWidget {
  final bool isPlaying;
  final Color primaryColor;
  final Color secondaryColor;
  final double size;

  const AmbientStageVisualizer({
    super.key,
    required this.isPlaying,
    required this.primaryColor,
    required this.secondaryColor,
    required this.size,
  });

  @override
  State<AmbientStageVisualizer> createState() => _AmbientStageVisualizerState();
}

class _AmbientStageVisualizerState extends State<AmbientStageVisualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4200),
    );
  }

  void _syncTicker() {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final shouldRun = widget.isPlaying && !reduce;
    if (shouldRun && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!shouldRun && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTicker();
  }

  @override
  void didUpdateWidget(AmbientStageVisualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce || !widget.isPlaying) {
      return IgnorePointer(
        child: SizedBox(width: widget.size, height: widget.size),
      );
    }
    final isDark = context.muse.isDark;
    return IgnorePointer(
      child: RepaintBoundary(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: CustomPaint(
            painter: _AmbientRingPainter(
              animation: _ctrl,
              primary: widget.primaryColor,
              secondary: widget.secondaryColor,
              isDark: isDark,
            ),
          ),
        ),
      ),
    );
  }
}

class _AmbientRingPainter extends CustomPainter {
  final Animation<double> animation;
  final Color primary;
  final Color secondary;
  final bool isDark;
  final Path _ringPath = Path();
  final Paint _strokePaint = Paint()..style = PaintingStyle.stroke;

  _AmbientRingPainter({
    required this.animation,
    required this.primary,
    required this.secondary,
    required this.isDark,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final phase = animation.value * 2 * math.pi;
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = math.min(size.width, size.height) * 0.44;

    for (int ring = 0; ring < 3; ring++) {
      _ringPath.reset();
      final rBase = baseR + ring * 10.0;
      const samples = 48;
      for (int i = 0; i <= samples; i++) {
        final theta = (i / samples) * 2 * math.pi;
        final harmonic =
            math.sin(theta * (3 + ring) + phase * (ring.isEven ? 1 : -1)) *
                4.0 +
            math.cos(theta * 5 - phase * 1.5) * 2.5;
        final r = rBase + harmonic;
        final dx = center.dx + r * math.cos(theta);
        final dy = center.dy + r * math.sin(theta);
        if (i == 0) {
          _ringPath.moveTo(dx, dy);
        } else {
          _ringPath.lineTo(dx, dy);
        }
      }
      _ringPath.close();

      final color = Color.lerp(
        primary,
        secondary,
        isDark ? ring / 2.5 : ring / 4.0,
      )!;
      final baseAlpha = isDark ? 0.25 : 0.21;
      final stepAlpha = isDark ? 0.06 : 0.05;
      _strokePaint
        ..strokeWidth = ring == 0 ? 1.6 : 1.1
        ..color = color.withValues(
          alpha: (baseAlpha - ring * stepAlpha).clamp(0.05, 0.35),
        );
      canvas.drawPath(_ringPath, _strokePaint);
    }
  }

  @override
  bool shouldRepaint(_AmbientRingPainter old) =>
      old.animation != animation ||
      old.primary != primary ||
      old.secondary != secondary ||
      old.isDark != isDark;
}
