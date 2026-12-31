import 'dart:math' as math;
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';

/// Tactile GPU-painted 3-layer acoustic waveform scrubber (played, buffered,
/// and unbuffered matte tracks) with A-B loop markers and live drag timestamp
/// preview. Repaints directly on [positionNotifier] and
/// [bufferedFractionNotifier] without rebuilding ancestor screens.
class MuseWaveformScrubber extends StatefulWidget {
  final MuseController controller;
  final double height;
  final bool showTimestamps;
  final int barCount;

  const MuseWaveformScrubber({
    super.key,
    required this.controller,
    this.height = 40,
    this.showTimestamps = true,
    this.barCount = 56,
  });

  @override
  State<MuseWaveformScrubber> createState() => _MuseWaveformScrubberState();
}

class _MuseWaveformScrubberState extends State<MuseWaveformScrubber>
    with WidgetsBindingObserver {
  double? _dragFraction;
  double? _hoverFraction;
  bool _hovered = false;
  int? _activePointer;
  Offset? _downPos;
  bool _pointerScrubbing = false;
  bool _dragAxisLocked = false;
  String? _dragTrackKey;
  String? _cachedSeed;
  int _cachedCount = 0;
  List<double> _cachedBars = const [];
  late Listenable _repaintListenable;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repaintListenable = _buildRepaintListenable(widget.controller);
  }

  Listenable _buildRepaintListenable(MuseController c) =>
      Listenable.merge([c.positionNotifier, c.bufferedFractionNotifier]);

  @override
  void didUpdateWidget(MuseWaveformScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _repaintListenable = _buildRepaintListenable(widget.controller);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _clearInteractionState() {
    final hadVisualState =
        _hovered || _hoverFraction != null || _dragFraction != null;
    _activePointer = null;
    _downPos = null;
    _pointerScrubbing = false;
    _dragAxisLocked = false;
    _dragTrackKey = null;
    if (hadVisualState && mounted) {
      setState(() {
        _hovered = false;
        _hoverFraction = null;
        _dragFraction = null;
      });
    } else {
      _hovered = false;
      _hoverFraction = null;
      _dragFraction = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _clearInteractionState();
    }
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state == ViewFocusState.unfocused) {
      _clearInteractionState();
    }
  }

  List<double> _barsFor(String seed, int count) {
    if (_cachedSeed == seed &&
        _cachedCount == count &&
        _cachedBars.isNotEmpty) {
      return _cachedBars;
    }
    _cachedSeed = seed;
    _cachedCount = count;
    _cachedBars = _buildEnvelope(seed, count);
    return _cachedBars;
  }

  List<double> _buildEnvelope(String seed, int count) {
    if (count <= 0) return const [];
    int h = 2166136261;
    for (final unit in seed.codeUnits) {
      h ^= unit;
      h = (h * 16777619) & 0x7fffffff;
    }
    final phaseA = (h % 100) / 15.0;
    final phaseB = ((h >> 7) % 100) / 11.0;

    return List<double>.generate(count, (i) {
      final t = count <= 1 ? 0.5 : i / (count - 1);
      final taper = math.sin(t * math.pi).clamp(0.26, 1.0);
      final macro = 0.55 + 0.45 * math.sin(t * 9.5 + phaseA);
      final micro = 0.5 + 0.5 * math.cos(t * 27.0 + phaseB);
      h = (h * 1103515245 + 12345) & 0x7fffffff;
      final jitter = ((h >> 16) % 100) / 100.0;
      return (0.18 +
              0.82 * taper * (0.45 * macro + 0.30 * micro + 0.25 * jitter))
          .clamp(0.18, 1.0);
    });
  }

  void _seekFraction(double frac) {
    final durMs = widget.controller.duration.inMilliseconds;
    if (durMs > 0) {
      widget.controller.seek(Duration(milliseconds: (durMs * frac).round()));
    }
  }

  void _handlePointerDown(PointerDownEvent e, double width) {
    if (_activePointer != null) return;
    if (width <= 0 ||
        !widget.controller.hasTrack ||
        widget.controller.duration <= Duration.zero) {
      return;
    }
    if (e.kind == PointerDeviceKind.mouse &&
        (e.buttons & kPrimaryMouseButton) == 0) {
      return;
    }
    _activePointer = e.pointer;
    _downPos = e.localPosition;
    _pointerScrubbing = true;
    _dragAxisLocked = e.kind != PointerDeviceKind.touch;
    _dragTrackKey = widget.controller.nowPlayingPath;
    if (e.kind == PointerDeviceKind.touch) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _dragFraction = (e.localPosition.dx / width).clamp(0.0, 1.0);
    });
  }

  void _handlePointerMove(PointerMoveEvent e, double width) {
    if (width <= 0 || !_pointerScrubbing || e.pointer != _activePointer) {
      return;
    }
    if (!_dragAxisLocked && _downPos != null) {
      final dx = (e.localPosition.dx - _downPos!.dx).abs();
      final dy = (e.localPosition.dy - _downPos!.dy).abs();
      if (dy > 14 && dy > dx * 1.4) {
        // Vertical scroll gesture on mobile: release scrub cleanly.
        _activePointer = null;
        _downPos = null;
        _pointerScrubbing = false;
        _dragTrackKey = null;
        setState(() => _dragFraction = null);
        return;
      }
      if (dx > 10) {
        _dragAxisLocked = true;
      }
    }
    setState(() {
      _dragFraction = (e.localPosition.dx / width).clamp(0.0, 1.0);
    });
  }

  void _handlePointerUp(PointerUpEvent e, double width) {
    if (!_pointerScrubbing || e.pointer != _activePointer) return;
    final frac = width > 0
        ? (e.localPosition.dx / width).clamp(0.0, 1.0)
        : (_dragFraction ?? 0.0);
    final dragTrackKey = _dragTrackKey;
    _activePointer = null;
    _downPos = null;
    _pointerScrubbing = false;
    _dragAxisLocked = false;
    _dragTrackKey = null;
    final c = widget.controller;
    if (c.hasTrack &&
        c.duration > Duration.zero &&
        c.nowPlayingPath == dragTrackKey) {
      if (e.kind == PointerDeviceKind.touch) {
        HapticFeedback.selectionClick();
      }
      _seekFraction(frac);
    }
    if (mounted) {
      setState(() {
        _dragFraction = null;
        if (_hovered) {
          _hoverFraction = frac;
        }
      });
    }
  }

  void _handlePointerCancel(PointerCancelEvent e) {
    if (e.pointer != _activePointer) return;
    _activePointer = null;
    _downPos = null;
    _pointerScrubbing = false;
    _dragAxisLocked = false;
    _dragTrackKey = null;
    if (mounted) {
      setState(() => _dragFraction = null);
    }
  }

  Duration _displayPosFor(Duration livePos, int durMs) {
    if (_dragFraction != null && durMs > 0) {
      return Duration(milliseconds: (durMs * _dragFraction!).round());
    }
    return livePos;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = context.muse;
    final seed = c.nowPlayingTitle ?? 'muse_idle';
    final bars = _barsFor(seed, widget.barCount);
    final durMs = c.duration.inMilliseconds;
    final previewFraction = _dragFraction ?? (_hovered ? _hoverFraction : null);
    final tooltipPos = previewFraction != null && durMs > 0
        ? Duration(milliseconds: (durMs * previewFraction).round())
        : null;

    final loopStartFrac = (c.loopStart != null && durMs > 0)
        ? (c.loopStart!.inMilliseconds / durMs).clamp(0.0, 1.0)
        : null;
    final loopEndFrac = (c.loopEnd != null && durMs > 0)
        ? (c.loopEnd!.inMilliseconds / durMs).clamp(0.0, 1.0)
        : null;

    final scrubber = LayoutBuilder(
      builder: (_, box) {
        final w = box.maxWidth;
        final canScrub = c.hasTrack && durMs > 0;
        return Semantics(
          slider: true,
          label: 'Playback position',
          value: formatDuration(_displayPosFor(c.position, durMs)),
          child: MouseRegion(
            cursor: canScrub
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: (e) {
              if (!canScrub || w <= 0) return;
              setState(() {
                _hovered = true;
                _hoverFraction = (e.localPosition.dx / w).clamp(0.0, 1.0);
              });
            },
            onHover: (e) {
              if (!canScrub || w <= 0 || _dragFraction != null) return;
              final next = (e.localPosition.dx / w).clamp(0.0, 1.0);
              if (_hoverFraction == null ||
                  (next - _hoverFraction!).abs() >= 0.004) {
                setState(() => _hoverFraction = next);
              }
            },
            onExit: (_) => setState(() {
              _hovered = false;
              _hoverFraction = null;
            }),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: canScrub ? (e) => _handlePointerDown(e, w) : null,
              onPointerMove: (e) => _handlePointerMove(e, w),
              onPointerUp: (e) => _handlePointerUp(e, w),
              onPointerCancel: _handlePointerCancel,
              child: SizedBox(
                height: math.max(widget.height, 28),
                width: double.infinity,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: math.max(0.0, (28 - widget.height) / 2),
                        ),
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _WaveformPainter(
                              repaintListenable: _repaintListenable,
                              positionNotifier: c.positionNotifier,
                              bufferedFractionNotifier:
                                  c.bufferedFractionNotifier,
                              durationMs: durMs,
                              dragProgress: _dragFraction,
                              bars: bars,
                              activeColor: p.amberAccent,
                              bufferedColor: p.amberAccent.withValues(
                                alpha: _hovered
                                    ? (p.isDark ? 0.36 : 0.32)
                                    : (p.isDark ? 0.28 : 0.24),
                              ),
                              inactiveColor: p.ink.withValues(
                                alpha: _hovered
                                    ? (p.isDark ? 0.22 : 0.20)
                                    : 0.13,
                              ),
                              loopColor: p.tealOffline,
                              loopStart: loopStartFrac,
                              loopEnd: loopEndFrac,
                              hoverProgress: _dragFraction == null
                                  ? _hoverFraction
                                  : null,
                              showNeedle: _dragFraction != null || _hovered,
                              isDragging: _dragFraction != null,
                              isDark: p.isDark,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (previewFraction != null && tooltipPos != null)
                      Positioned(
                        left: ((previewFraction * w) - 30).clamp(
                          0.0,
                          math.max(0.0, w - 60),
                        ),
                        top: widget.showTimestamps ? -26 : -22,
                        child: IgnorePointer(
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 52),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: p.surfaceElevated.withValues(
                                alpha: _dragFraction != null ? 1.0 : 0.94,
                              ),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: p.amberAccent.withValues(
                                  alpha: _dragFraction != null ? 0.65 : 0.35,
                                ),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              formatDuration(tooltipPos),
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: p.ink,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    final tsStyle = Theme.of(context).textTheme.labelSmall
        ?.copyWith(fontSize: 11);

    Widget elapsedText({TextAlign? align}) => ValueListenableBuilder<Duration>(
      valueListenable: c.positionNotifier,
      builder: (_, pos, _) => Text(
        formatDuration(_displayPosFor(pos, durMs)),
        textAlign: align,
        maxLines: 1,
        softWrap: false,
        style: tsStyle,
      ),
    );

    if (!widget.showTimestamps) {
      return Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44),
            child: elapsedText(align: TextAlign.right),
          ),
          const SizedBox(width: 10),
          Expanded(child: scrubber),
          const SizedBox(width: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44),
            child: Text(
              formatDuration(c.duration),
              maxLines: 1,
              softWrap: false,
              style: tsStyle,
            ),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        scrubber,
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            elapsedText(),
            if (c.hasActiveLoop)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    'Loop ${formatDuration(c.loopStart!)} - ${formatDuration(c.loopEnd!)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tsStyle?.copyWith(color: p.tealOffline),
                  ),
                ),
              )
            else if (c.hasLoopStart)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    'Loop A (${formatDuration(c.loopStart!)})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tsStyle?.copyWith(color: p.tealOffline),
                  ),
                ),
              ),
            Text(
              formatDuration(c.duration),
              maxLines: 1,
              softWrap: false,
              style: tsStyle,
            ),
          ],
        ),
      ],
    );
  }
}

class _WaveformPainter extends CustomPainter {
  final ValueListenable<Duration> positionNotifier;
  final ValueListenable<double> bufferedFractionNotifier;
  final int durationMs;
  final double? dragProgress;
  final List<double> bars;
  final Color activeColor;
  final Color bufferedColor;
  final Color inactiveColor;
  final Color loopColor;
  final double? loopStart;
  final double? loopEnd;
  final double? hoverProgress;
  final bool showNeedle;
  final bool isDragging;
  final bool isDark;

  _WaveformPainter({
    required Listenable repaintListenable,
    required this.positionNotifier,
    required this.bufferedFractionNotifier,
    required this.durationMs,
    required this.dragProgress,
    required this.bars,
    required this.activeColor,
    required this.bufferedColor,
    required this.inactiveColor,
    required this.loopColor,
    required this.loopStart,
    required this.loopEnd,
    required this.hoverProgress,
    required this.showNeedle,
    required this.isDragging,
    required this.isDark,
  }) : super(repaint: repaintListenable);

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty || size.width < 4 || size.height < 4) return;

    final liveProgress = durationMs > 0
        ? (positionNotifier.value.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;
    final progress = (dragProgress ?? liveProgress).clamp(0.0, 1.0);
    final rawBuffered = bufferedFractionNotifier.value;
    final buffered = rawBuffered.isFinite ? rawBuffered.clamp(0.0, 1.0) : 0.0;

    if (loopStart != null && loopEnd != null && loopEnd! > loopStart!) {
      final bandRect = Rect.fromLTWH(
        loopStart! * size.width,
        2,
        (loopEnd! - loopStart!) * size.width,
        size.height - 4,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(bandRect, const Radius.circular(6)),
        Paint()..color = loopColor.withValues(alpha: 0.16),
      );
    }

    final n = bars.length;
    final step = size.width / n;
    final barWidth = (step * 0.52).clamp(1.8, 3.4);
    final playedPaint = Paint()..color = activeColor;
    final hoverFillPaint = Paint()
      ..color = activeColor.withValues(alpha: isDark ? 0.54 : 0.50);
    final bufferedPaint = Paint()..color = bufferedColor;
    final unplayedPaint = Paint()..color = inactiveColor;
    final centerY = size.height / 2;
    final maxBarH = size.height * 0.82;
    final hp = hoverProgress;

    for (int i = 0; i < n; i++) {
      final frac = (i + 0.5) / n;
      final h = (bars[i] * maxBarH).clamp(3.0, maxBarH);
      final x = i * step + (step - barWidth) / 2;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, centerY - h / 2, barWidth, h),
        Radius.circular(barWidth / 2),
      );
      final Paint paint;
      if (frac <= progress) {
        paint = playedPaint;
      } else if (hp != null && frac <= hp) {
        paint = hoverFillPaint;
      } else if (buffered > 0 && frac <= buffered) {
        paint = bufferedPaint;
      } else {
        paint = unplayedPaint;
      }
      canvas.drawRRect(rect, paint);
    }

    if (hp != null) {
      final hx = (hp * size.width).clamp(1.0, size.width - 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(hx - 0.9, 1, 1.8, size.height - 2),
          const Radius.circular(2),
        ),
        Paint()..color = activeColor.withValues(alpha: 0.62),
      );
    }

    if (showNeedle && progress >= 0) {
      final px = (progress * size.width).clamp(1.5, size.width - 1.5);
      if (isDragging && isDark) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(px - 3.0, 0, 6.0, size.height),
            const Radius.circular(3),
          ),
          Paint()..color = activeColor.withValues(alpha: 0.22),
        );
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(px - 1.25, 1, 2.5, size.height - 2),
          const Radius.circular(2),
        ),
        Paint()..color = activeColor,
      );
    }

    if (loopStart != null) {
      final ax = (loopStart! * size.width).clamp(1.0, size.width - 1.0);
      canvas.drawRect(
        Rect.fromLTWH(ax - 1, 0, 2, size.height),
        Paint()..color = loopColor,
      );
    }
    if (loopEnd != null) {
      final bx = (loopEnd! * size.width).clamp(1.0, size.width - 1.0);
      canvas.drawRect(
        Rect.fromLTWH(bx - 1, 0, 2, size.height),
        Paint()..color = loopColor,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) =>
      old.positionNotifier != positionNotifier ||
      old.bufferedFractionNotifier != bufferedFractionNotifier ||
      old.durationMs != durationMs ||
      old.dragProgress != dragProgress ||
      old.bars != bars ||
      old.activeColor != activeColor ||
      old.bufferedColor != bufferedColor ||
      old.inactiveColor != inactiveColor ||
      old.loopColor != loopColor ||
      old.loopStart != loopStart ||
      old.loopEnd != loopEnd ||
      old.hoverProgress != hoverProgress ||
      old.showNeedle != showNeedle ||
      old.isDragging != isDragging ||
      old.isDark != isDark;
}
