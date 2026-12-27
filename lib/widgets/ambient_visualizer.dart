import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Restrained, GPU-painted studio acoustic aura behind Now Playing artwork.
/// Gently breathes and shifts harmonics strictly while audio is playing,
/// respecting reduced-motion accessibility settings.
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
      return SizedBox(width: widget.size, height: widget.size);
    }
    return IgnorePointer(
      child: RepaintBoundary(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: _ctrl,
            builder: (_, _) => CustomPaint(
              painter: _AmbientRingPainter(
                phase: _ctrl.value * 2 * math.pi,
                primary: widget.primaryColor,
                secondary: widget.secondaryColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AmbientRingPainter extends CustomPainter {
  final double phase;
  final Color primary;
  final Color secondary;

  _AmbientRingPainter({
    required this.phase,
    required this.primary,
    required this.secondary,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = math.min(size.width, size.height) * 0.44;

    for (int ring = 0; ring < 3; ring++) {
      final path = Path();
      final rBase = baseR + ring * 10.0;
      const samples = 48;
      for (int i = 0; i <= samples; i++) {
        final theta = (i / samples) * 2 * math.pi;
        final harmonic =
            math.sin(theta * (3 + ring) + phase * (ring.isEven ? 1 : -1)) *
                4.0 +
            math.cos(theta * 5 - phase * 1.5) * 2.5;
        final r = rBase + harmonic;
        final pt = Offset(
          center.dx + r * math.cos(theta),
          center.dy + r * math.sin(theta),
        );
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      path.close();

      final color = Color.lerp(primary, secondary, ring / 2.5)!;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ring == 0 ? 1.6 : 1.1
        ..color = color.withValues(alpha: 0.24 - ring * 0.06);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_AmbientRingPainter old) =>
      old.phase != phase ||
      old.primary != primary ||
      old.secondary != secondary;
}
