import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../screens/now_playing_screen.dart';
import '../services/dj_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'sheets.dart';

/// Opens the full-screen Now Playing Stage with platform-appropriate motion
/// (slide-up drawer on mobile, smooth fade + micro-scale on desktop).
Future<void> openNowPlayingStage(
  BuildContext context,
  MuseController controller,
) {
  final isWide = MediaQuery.sizeOf(context).width >= 760;
  return Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) => NowPlayingScreen(controller: controller),
      transitionDuration: isWide ? MuseMotion.medium : MuseMotion.stage,
      reverseTransitionDuration: MuseMotion.medium,
      transitionsBuilder: (ctx, animation, _, child) {
        if (MediaQuery.disableAnimationsOf(ctx)) return child;
        if (isWide) {
          final curve = CurvedAnimation(
            parent: animation,
            curve: MuseMotion.easeOut,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curve,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.985, end: 1.0).animate(curve),
              child: child,
            ),
          );
        }
        final curve = CurvedAnimation(
          parent: animation,
          curve: MuseMotion.drawer,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(curve),
          child: child,
        );
      },
    ),
  );
}

/// Shared coral-gradient Liked Songs badge box reused across Home, Rail, and Lists.
class LikedHeartIconBox extends StatelessWidget {
  final double size;
  final double radius;
  final double? iconSize;

  const LikedHeartIconBox({
    super.key,
    this.size = 44,
    this.radius = MuseRadius.tile,
    this.iconSize,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.coralLiked, p.coralLiked.withValues(alpha: 0.65)],
        ),
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: Icon(
        Icons.favorite_rounded,
        color: Colors.white,
        size: iconSize ?? (size * 0.46).clamp(14.0, 56.0),
      ),
    );
  }
}

/// Shared pulsing skeleton list for async search and similar-radio panels,
/// driven by a single shared [AnimationController] instead of N*3 separate tickers.
class TrackListSkeleton extends StatefulWidget {
  final ScrollController? controller;
  final EdgeInsetsGeometry padding;
  final int itemCount;
  final double artSize;
  final double artRadius;
  final bool shrinkWrap;
  final ScrollPhysics? physics;

  const TrackListSkeleton({
    super.key,
    this.controller,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    this.itemCount = 7,
    this.artSize = 46,
    this.artRadius = 6,
    this.shrinkWrap = false,
    this.physics,
  });

  @override
  State<TrackListSkeleton> createState() => _TrackListSkeletonState();
}

class _TrackListSkeletonState extends State<TrackListSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce) {
      if (_ctrl.isAnimating) _ctrl.stop();
    } else if (!_ctrl.isAnimating) {
      _ctrl.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final reduce = MediaQuery.disableAnimationsOf(context);

    Widget box(double width, double height, {double radius = 6, Color? color}) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: color ?? p.surfaceElevated,
          borderRadius: BorderRadius.circular(radius),
        ),
      );
    }

    Widget buildList(Color color) {
      return ListView.builder(
        controller: widget.controller,
        padding: widget.padding,
        shrinkWrap: widget.shrinkWrap,
        physics: widget.physics,
        itemCount: widget.itemCount,
        itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              box(
                widget.artSize,
                widget.artSize,
                radius: widget.artRadius,
                color: color,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    box(144.0 + (i % 3) * 36.0, 13, color: color),
                    const SizedBox(height: 6),
                    box(92.0 + (i % 2) * 30.0, 11, color: color),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (reduce) {
      return buildList(p.surfaceElevated);
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, _) {
          final color = Color.lerp(
            p.surfaceElevated.withValues(alpha: 0.55),
            p.surfaceElevated,
            _ctrl.value,
          )!;
          return buildList(color);
        },
      ),
    );
  }
}

/// Restrained pulsing skeleton placeholder for async lists and lyrics loading.
class StudioSkeletonBox extends StatefulWidget {
  final double width;
  final double height;
  final double radius;

  const StudioSkeletonBox({
    super.key,
    required this.width,
    required this.height,
    this.radius = 6,
  });

  @override
  State<StudioSkeletonBox> createState() => _StudioSkeletonBoxState();
}

class _StudioSkeletonBoxState extends State<StudioSkeletonBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce) {
      if (_ctrl.isAnimating) _ctrl.stop();
    } else if (!_ctrl.isAnimating) {
      _ctrl.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce) {
      return Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: p.surfaceElevated,
          borderRadius: BorderRadius.circular(widget.radius),
        ),
      );
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, _) => Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: Color.lerp(
              p.surfaceElevated.withValues(alpha: 0.55),
              p.surfaceElevated,
              _ctrl.value,
            ),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        ),
      ),
    );
  }
}

/// Tactile press-scale feedback (subtle 0.97 on press, respects reduced motion).
class ScaleOnPress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final String? semanticLabel;

  const ScaleOnPress({
    super.key,
    required this.child,
    this.onTap,
    this.semanticLabel,
  });

  @override
  State<ScaleOnPress> createState() => _ScaleOnPressState();
}

class _ScaleOnPressState extends State<ScaleOnPress> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final enabled = widget.onTap != null;

    Widget content = AnimatedScale(
      scale: (_pressed && !reduce && enabled) ? 0.97 : 1.0,
      duration: MuseMotion.fast,
      curve: MuseMotion.easeOut,
      child: widget.child,
    );

    if (widget.semanticLabel != null) {
      content = Semantics(
        button: enabled,
        label: widget.semanticLabel,
        child: content,
      );
    }

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.onTap,
        child: content,
      ),
    );
  }
}

/// Muse identity motif: 3-bar acoustic meter that dances strictly while audio plays.
class AnimatedAcousticBars extends StatefulWidget {
  final bool isPlaying;
  final Color color;
  final double size;

  const AnimatedAcousticBars({
    super.key,
    required this.isPlaying,
    required this.color,
    this.size = 18,
  });

  @override
  State<AnimatedAcousticBars> createState() => _AnimatedAcousticBarsState();
}

class _AnimatedAcousticBarsState extends State<AnimatedAcousticBars>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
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
  void didUpdateWidget(AnimatedAcousticBars oldWidget) {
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
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: CustomPaint(
          painter: _AcousticBarsPainter(
            animation: null,
            active: false,
            color: widget.color,
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: CustomPaint(
          painter: _AcousticBarsPainter(
            animation: _ctrl,
            active: true,
            color: widget.color,
          ),
        ),
      ),
    );
  }
}

class _AcousticBarsPainter extends CustomPainter {
  final Animation<double>? animation;
  final bool active;
  final Color color;

  _AcousticBarsPainter({
    required this.animation,
    required this.active,
    required this.color,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final progress = animation?.value ?? 0.25;
    final barWidth = size.width * 0.22;
    final gap = (size.width - barWidth * 3) / 2;
    const phases = [0.0, 2.1, 4.2];
    const resting = [0.38, 0.72, 0.50];

    for (int i = 0; i < 3; i++) {
      final hFactor = active
          ? 0.28 +
                0.72 * ((math.sin(progress * 2 * math.pi + phases[i]) + 1) / 2)
          : resting[i];
      final h = size.height * hFactor;
      final left = i * (barWidth + gap);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, size.height - h, barWidth, h),
        Radius.circular(barWidth / 2),
      );
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(_AcousticBarsPainter old) =>
      old.animation != animation || old.active != active || old.color != color;
}

/// Framed square album artwork supporting local files, official cached covers,
/// network URLs, and a calm studio matte vinyl fallback.
class ArtworkTile extends StatelessWidget {
  final String? cachedArtPath;
  final String? networkUrl;
  final double size;
  final double radius;
  final bool highlightActive;
  final bool isPlaying;
  final IconData fallbackIcon;

  const ArtworkTile({
    super.key,
    this.cachedArtPath,
    this.networkUrl,
    this.size = 48,
    this.radius = MuseRadius.tile,
    this.highlightActive = false,
    this.isPlaying = false,
    this.fallbackIcon = Icons.music_note_rounded,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final decodePx = (size * dpr).round().clamp(32, 1024);
    final imgPath = (cachedArtPath != null && cachedArtPath!.isNotEmpty)
        ? cachedArtPath
        : null;

    Widget art;
    if (imgPath != null) {
      art = Image.file(
        File(imgPath),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: decodePx,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallback(p),
      );
    } else if (networkUrl != null && networkUrl!.isNotEmpty) {
      final reduce = MediaQuery.disableAnimationsOf(context);
      art = Image.network(
        networkUrl!,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: decodePx,
        gaplessPlayback: true,
        frameBuilder: (ctx, child, frame, wasSync) {
          if (wasSync || reduce) return child;
          return AnimatedOpacity(
            opacity: frame == null ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 160),
            curve: MuseMotion.easeOut,
            child: child,
          );
        },
        errorBuilder: (_, _, _) => _fallback(p),
      );
    } else {
      art = _fallback(p);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: size,
        height: size,
        color: p.surfaceElevated,
        child: Stack(
          fit: StackFit.expand,
          children: [
            art,
            if (highlightActive && isPlaying)
              Container(
                color: Colors.black.withValues(alpha: 0.48),
                alignment: Alignment.center,
                child: AnimatedAcousticBars(
                  isPlaying: true,
                  color: MusePalette.dark.amberAccent,
                  size: (size * 0.38).clamp(14.0, 26.0),
                ),
              ),
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: p.bezelHighlight, width: 0.75),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fallback(MusePalette p) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.surfaceElevated, p.surface],
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        fallbackIcon,
        color: highlightActive
            ? p.amberAccent
            : p.inkMuted.withValues(alpha: 0.72),
        size: (size * 0.42).clamp(16.0, 52.0),
      ),
    );
  }
}

/// 2x2 cover-art mosaic for playlists resolving BOTH offline cover art AND
/// cached official album art for imported `TITLE:` tracks.
class PlaylistMosaic extends StatelessWidget {
  final String name;
  final List<String> trackPaths;
  final MuseController? controller;
  final double size;
  final double radius;

  const PlaylistMosaic({
    super.key,
    required this.name,
    required this.trackPaths,
    this.controller,
    this.size = 64,
    this.radius = MuseRadius.tile,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final quadDecodePx = (size * 0.55 * dpr).round().clamp(32, 512);
    final fullDecodePx = (size * dpr).round().clamp(48, 1024);
    final artFiles = <File>[];
    final seenPaths = <String>{};

    for (final t in trackPaths) {
      final resolved = controller?.cachedArtPathFor(t);
      if (resolved != null && seenPaths.add(resolved)) {
        artFiles.add(File(resolved));
        if (artFiles.length == 4) break;
      }
    }

    Widget tileFallback(MusePalette palette) => Container(
      color: palette.surfaceElevated,
      alignment: Alignment.center,
      child: Icon(
        Icons.music_note_rounded,
        color: palette.inkMuted.withValues(alpha: 0.65),
        size: (size * 0.24).clamp(12.0, 24.0),
      ),
    );

    if (artFiles.length >= 4) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox(
          width: size,
          height: size,
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: Image.file(
                        artFiles[0],
                        fit: BoxFit.cover,
                        cacheWidth: quadDecodePx,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => tileFallback(p),
                      ),
                    ),
                    Expanded(
                      child: Image.file(
                        artFiles[1],
                        fit: BoxFit.cover,
                        cacheWidth: quadDecodePx,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => tileFallback(p),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: Image.file(
                        artFiles[2],
                        fit: BoxFit.cover,
                        cacheWidth: quadDecodePx,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => tileFallback(p),
                      ),
                    ),
                    Expanded(
                      child: Image.file(
                        artFiles[3],
                        fit: BoxFit.cover,
                        cacheWidth: quadDecodePx,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => tileFallback(p),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (artFiles.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.file(
          artFiles.first,
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: fullDecodePx,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _sleeveFallback(p),
        ),
      );
    }

    return _sleeveFallback(p);
  }

  Widget _sleeveFallback(MusePalette p) {
    final (c1, c2) = p.sleeveColorsFor(name);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [c1, c2],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              right: -size * 0.18,
              bottom: -size * 0.18,
              child: Container(
                width: size * 0.72,
                height: size * 0.72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14),
                    width: math.max(1.5, size * 0.04),
                  ),
                ),
              ),
            ),
            Center(
              child: Icon(
                Icons.queue_music_rounded,
                color: Colors.white.withValues(alpha: 0.9),
                size: (size * 0.42).clamp(18.0, 48.0),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Restrained matte pill button replacing raw bordered Material ActionChips.
class StudioPillButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool active;
  final Color? activeColor;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  const StudioPillButton({
    super.key,
    required this.label,
    this.icon,
    this.active = false,
    this.activeColor,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final tint = activeColor ?? p.amberAccent;
    final bg = active
        ? tint.withValues(alpha: p.isDark ? 0.20 : 0.14)
        : p.surfaceElevated;
    final fg = active ? tint : p.ink;

    return ScaleOnPress(
      onTap: onTap,
      child: AnimatedContainer(
        duration: reduce ? Duration.zero : MuseMotion.fast,
        curve: MuseMotion.easeOut,
        padding: padding,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: active
              ? Border.all(color: tint.withValues(alpha: 0.42))
              : null,
        ),
        child: LayoutBuilder(
          builder: (_, constraints) {
            final textWidget = Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            );
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 15, color: fg),
                  const SizedBox(width: 6),
                ],
                if (constraints.hasBoundedWidth)
                  Flexible(child: textWidget)
                else
                  textWidget,
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Hardware-style signal and buffer health pill with optional next-track ready dot.
/// Driven by [MuseController.streamHealthLabel] and [MuseController.isNextTrackReady].
class StudioSignalBadge extends StatelessWidget {
  final MuseController controller;
  final bool compact;

  const StudioSignalBadge({
    super.key,
    required this.controller,
    this.compact = false,
  });

  Color _accentFor(MusePalette p, String label) {
    if (controller.waitingForNetwork ||
        controller.isRecoveringStream ||
        controller.isBuffering) {
      return p.cobaltStream;
    }
    final lower = label.toLowerCase();
    if (!controller.isStreamMode || lower.startsWith('buffered')) {
      return p.tealOffline;
    }
    if (lower.contains('saver')) {
      return p.amberAccent;
    }
    return p.cobaltStream;
  }

  @override
  Widget build(BuildContext context) {
    if (!controller.hasTrack) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<double>(
      valueListenable: controller.bufferedFractionNotifier,
      builder: (context, _, _) {
        final label = controller.streamHealthLabel.trim();
        if (label.isEmpty) {
          return const SizedBox.shrink();
        }

        final p = context.muse;
        final accent = _accentFor(p, label);
        final showReadyDot =
            controller.isNextTrackReady &&
            !controller.waitingForNetwork &&
            !controller.isRecoveringStream;
        final dotSize = compact ? 5.5 : 6.0;

        return LayoutBuilder(
          builder: (_, constraints) {
            final textWidget = Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: accent,
                fontSize: compact ? 10.5 : 11.0,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.15,
                height: 1.15,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            );

            return Semantics(
              label: showReadyDot ? '$label, next track ready' : label,
              child: Container(
                padding: compact
                    ? const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5)
                    : const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: p.isDark ? 0.14 : 0.10),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: accent.withValues(alpha: p.isDark ? 0.32 : 0.28),
                    width: 0.9,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: dotSize,
                      height: dotSize,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                        boxShadow: p.isDark
                            ? [
                                BoxShadow(
                                  color: accent.withValues(alpha: 0.50),
                                  blurRadius: 4,
                                ),
                              ]
                            : null,
                      ),
                    ),
                    SizedBox(width: compact ? 5 : 6),
                    if (constraints.hasBoundedWidth)
                      Flexible(child: textWidget)
                    else
                      textWidget,
                    if (showReadyDot) ...[
                      SizedBox(width: compact ? 5 : 6),
                      Container(
                        width: 1,
                        height: compact ? 8 : 9,
                        color: accent.withValues(alpha: 0.28),
                      ),
                      SizedBox(width: compact ? 5 : 6),
                      Tooltip(
                        message: 'Next track pre-buffered and ready',
                        child: Container(
                          width: dotSize,
                          height: dotSize,
                          decoration: BoxDecoration(
                            color: p.tealOffline,
                            shape: BoxShape.circle,
                            boxShadow: p.isDark
                                ? [
                                    BoxShadow(
                                      color: p.tealOffline.withValues(
                                        alpha: 0.55,
                                      ),
                                      blurRadius: 4,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Shared light/dark theme toggle button isolated to [themeModeNotifier].
class ThemeToggleButton extends StatelessWidget {
  final MuseController controller;
  final double iconSize;
  final bool compact;

  const ThemeToggleButton({
    super.key,
    required this.controller,
    this.iconSize = 19,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final tight = compact && MediaQuery.sizeOf(context).width < 380;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: controller.themeModeNotifier,
      builder: (_, mode, _) => IconButton(
        tooltip: mode == ThemeMode.dark
            ? 'Switch to Alabaster Daylight'
            : 'Switch to Dark Studio',
        visualDensity: compact ? VisualDensity.compact : null,
        constraints: tight
            ? const BoxConstraints(minWidth: 36, minHeight: 36)
            : null,
        padding: tight ? const EdgeInsets.all(6) : null,
        style: tight
            ? const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap)
            : null,
        icon: Icon(
          mode == ThemeMode.dark
              ? Icons.light_mode_outlined
              : Icons.dark_mode_outlined,
          size: iconSize,
          color: p.inkMuted,
        ),
        onPressed: controller.toggleThemeMode,
      ),
    );
  }
}

/// Shared inline filter input used across Liked Songs, Playlists, and Library.
class InlineFilterField extends StatelessWidget {
  final TextEditingController controller;
  final String query;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  const InlineFilterField({
    super.key,
    required this.controller,
    required this.query,
    required this.hintText,
    required this.onChanged,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return TextField(
      controller: controller,
      autofocus: true,
      onChanged: onChanged,
      decoration: InputDecoration(
        hintText: hintText,
        prefixIcon: Icon(Icons.search_rounded, size: 19, color: p.inkMuted),
        suffixIcon: query.isNotEmpty
            ? IconButton(
                tooltip: 'Clear filter',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: onClear,
              )
            : null,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 10,
        ),
      ),
    );
  }
}

/// Shared A-B section loop pill button with immediate SnackBar feedback.
class ABLoopPillButton extends StatelessWidget {
  final MuseController controller;

  const ABLoopPillButton({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return StudioPillButton(
      icon: Icons.repeat_one_rounded,
      label: controller.hasActiveLoop
          ? 'Loop on'
          : controller.hasLoopStart
          ? 'Set B'
          : 'A-B',
      active: controller.hasLoopStart,
      activeColor: p.tealOffline,
      onTap: () {
        final msg = controller.toggleABLoop();
        if (msg != null) {
          showMuseSnackBar(context, msg, duration: const Duration(seconds: 2));
        }
      },
    );
  }
}

/// Desktop studio track table column header (# | Title | Album | Duration).
class TrackTableHeader extends StatelessWidget {
  final bool showAlbum;
  const TrackTableHeader({super.key, this.showAlbum = true});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final width = MediaQuery.sizeOf(context).width;
    if (width < 640) return const SizedBox.shrink();
    final albumVisible = showAlbum && width >= 820;
    final labelStyle = Theme.of(context).textTheme.labelSmall
        ?.copyWith(color: p.inkMuted, fontSize: 11, letterSpacing: 0.4);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 14, 8),
          child: Row(
            children: [
              SizedBox(
                width: 30,
                child: Center(child: Text('#', style: labelStyle)),
              ),
              const SizedBox(width: 56),
              Expanded(flex: 5, child: Text('TITLE', style: labelStyle)),
              if (albumVisible) ...[
                const SizedBox(width: 12),
                Expanded(flex: 3, child: Text('ALBUM', style: labelStyle)),
              ],
              const SizedBox(width: 8),
              SizedBox(
                width: 46,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Icon(
                    Icons.schedule_rounded,
                    size: 15,
                    color: p.inkMuted,
                  ),
                ),
              ),
              const SizedBox(width: 70),
            ],
          ),
        ),
        Divider(height: 1, color: p.border),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// Reusable empty, loading, and error states with clear next actions (R-27).
class MuseStatusView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Color? iconColor;

  const MuseStatusView({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(MuseRadius.card),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    icon,
                    size: 26,
                    color: iconColor ?? p.amberAccent,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontSize: 13.5, height: 1.45),
                ),
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: 18),
                  FilledButton(onPressed: onAction, child: Text(actionLabel!)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Consistent bottom-sheet drag indicator pill.
class SheetHandle extends StatelessWidget {
  const SheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 4,
      decoration: BoxDecoration(
        color: context.muse.border,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

/// Framed DJ persona portrait surrounded by a live reactive acoustic halo ring.
class DjAvatarRing extends StatefulWidget {
  final DjPersona persona;
  final double size;
  final bool isLive;

  const DjAvatarRing({
    super.key,
    required this.persona,
    this.size = 48,
    this.isLive = false,
  });

  @override
  State<DjAvatarRing> createState() => _DjAvatarRingState();
}

class _DjAvatarRingState extends State<DjAvatarRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
  }

  void _syncPulse() {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final active = widget.isLive && !reduce;
    if (active && !_pulseCtrl.isAnimating) {
      _pulseCtrl.repeat(reverse: true);
    } else if (!active && _pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(DjAvatarRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  Color _ringColor(MusePalette p) {
    switch (widget.persona) {
      case DjPersona.noir:
        return p.amberAccent;
      case DjPersona.pulse:
        return p.coralLiked;
      case DjPersona.echo:
        return p.tealOffline;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final accent = _ringColor(p);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final innerSize = (widget.size - 6).clamp(16.0, widget.size);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final decodePx = (innerSize * dpr).round().clamp(32, 512);

    Widget avatar = ClipOval(
      child: Image.asset(
        widget.persona.assetPath,
        width: innerSize,
        height: innerSize,
        fit: BoxFit.cover,
        cacheWidth: decodePx,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Container(
          width: innerSize,
          height: innerSize,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [accent, p.surfaceElevated],
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            widget.persona.displayName.substring(0, 1),
            style: TextStyle(
              fontFamily: MuseFonts.display,
              color: p.inkOnAccent,
              fontWeight: FontWeight.w800,
              fontSize: innerSize * 0.44,
            ),
          ),
        ),
      ),
    );

    if (reduce || !widget.isLive) {
      return Container(
        width: widget.size,
        height: widget.size,
        padding: const EdgeInsets.all(2.2),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: accent.withValues(alpha: widget.isLive ? 0.85 : 0.40),
            width: widget.isLive ? 2.0 : 1.4,
          ),
        ),
        child: avatar,
      );
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _pulseCtrl,
        builder: (_, child) {
          final t = _pulseCtrl.value;
          final glow = 8.0 + 6.0 * t;
          final alpha = 0.22 + 0.16 * t;
          return Container(
            width: widget.size,
            height: widget.size,
            padding: const EdgeInsets.all(2.2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: accent.withValues(alpha: 0.72 + 0.28 * t),
                width: 1.9,
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: alpha),
                  blurRadius: glow,
                  spreadRadius: 0.5 * t,
                ),
              ],
            ),
            child: child,
          );
        },
        child: avatar,
      ),
    );
  }
}

/// Brand mark loaded from assets/icon.jpg with clean rounded framing.
class MuseBrandMark extends StatelessWidget {
  final double size;
  const MuseBrandMark({super.key, this.size = 30});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final radius = size * 0.24;
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final decodePx = (size * dpr).round().clamp(32, 512);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: p.isDark
              ? Colors.white.withValues(alpha: 0.14)
              : Colors.black.withValues(alpha: 0.10),
          width: 0.75,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        'assets/icon.jpg',
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: decodePx,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Container(
          width: size,
          height: size,
          color: p.amberAccent,
          alignment: Alignment.center,
          child: Text(
            'M',
            style: TextStyle(
              color: p.inkOnAccent,
              fontWeight: FontWeight.w800,
              fontSize: size * 0.56,
            ),
          ),
        ),
      ),
    );
  }
}

/// Persistent compact banner showing active or finished batch offline downloads.
class BatchDownloadBanner extends StatelessWidget {
  final MuseController controller;

  const BatchDownloadBanner({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (ctx, _) {
        final state = controller.batchDownload;
        if (!state.active && !state.hasSummary) return const SizedBox.shrink();

        final p = ctx.muse;
        final accent = state.active ? p.amberAccent : p.tealOffline;
        final doneCount = state.completed + state.skipped;
        final subtitle = state.active
            ? (state.paused
                  ? 'Paused ($doneCount/${state.total})'
                  : 'Downloading ($doneCount/${state.total}): ${state.currentTrack}')
            : 'Saved ${state.completed} new, ${state.skipped} already offline'
                  '${state.failed.isNotEmpty ? ', ${state.failed.length} failed' : ''}';

        return Material(
          color: accent.withValues(alpha: p.isDark ? 0.14 : 0.10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(
                      state.active
                          ? Icons.downloading_rounded
                          : Icons.check_circle_outline_rounded,
                      color: accent,
                      size: 19,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            state.label.isEmpty
                                ? 'Batch download'
                                : state.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.ink,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.bodySmall
                                ?.copyWith(fontSize: 11.5),
                          ),
                        ],
                      ),
                    ),
                    if (state.active) ...[
                      IconButton(
                        tooltip: state.paused ? 'Resume' : 'Pause',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          state.paused
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          size: 20,
                          color: p.ink,
                        ),
                        onPressed: controller.togglePauseBatchDownload,
                      ),
                      IconButton(
                        tooltip: 'Cancel',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.close_rounded,
                          size: 19,
                          color: p.danger,
                        ),
                        onPressed: controller.cancelBatchDownload,
                      ),
                    ] else ...[
                      if (state.failed.isNotEmpty)
                        TextButton(
                          onPressed: controller.retryFailedBatchDownloads,
                          child: const Text('Retry failed'),
                        ),
                      IconButton(
                        tooltip: 'Dismiss',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.close_rounded, size: 19, color: p.ink),
                        onPressed: controller.dismissBatchDownloadSummary,
                      ),
                    ],
                  ],
                ),
              ),
              if (state.active)
                LinearProgressIndicator(
                  minHeight: 2.5,
                  value: state.progress > 0 ? state.progress : null,
                  backgroundColor: p.border,
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Subtle framed enclosure reserved strictly for primary focal stages (Now Playing, Command Palette).
class DoubleBezelFrame extends StatelessWidget {
  final Widget child;
  final double outerRadius;

  const DoubleBezelFrame({
    super.key,
    required this.child,
    this.outerRadius = MuseRadius.card + 4,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.ink.withValues(alpha: p.isDark ? 0.04 : 0.03),
        borderRadius: BorderRadius.circular(outerRadius),
        border: Border.all(color: p.bezelHighlight),
      ),
      child: child,
    );
  }
}

/// Borderless studio track row with real square artwork,
/// quiet offline check, optional Album & Duration columns, inline Like, single-track
/// offline download, desktop right-click menu, and mobile long-press / More sheet.
class TrackListRow extends StatefulWidget {
  final MuseController controller;
  final String entry;
  final int? index;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  final Widget? trailing;
  final bool showLikeButton;
  final bool showAlbumColumn;
  final bool showMoreMenu;
  final String? sourceLabelOverride;
  final String? curatorNote;

  const TrackListRow({
    super.key,
    required this.controller,
    required this.entry,
    required this.onTap,
    this.onDelete,
    this.index,
    this.trailing,
    this.showLikeButton = true,
    this.showAlbumColumn = false,
    this.showMoreMenu = true,
    this.sourceLabelOverride,
    this.curatorNote,
  });

  @override
  State<TrackListRow> createState() => _TrackListRowState();
}

class _TrackListRowState extends State<TrackListRow> {
  bool _hovered = false;

  Future<void> _showContextMenu(BuildContext context, Offset globalPos) async {
    final c = widget.controller;
    final p = context.muse;
    final entry = widget.entry;
    final parsed = splitTrackArtistTitle(entry);
    final isLiked = c.isLiked(entry);
    final isStream = entry.startsWith('TITLE:') || isTempStreamCachePath(entry);
    final display = songDisplayName(entry);
    final primaryArtist = parsed.artist.split(',').first.trim();
    final hasArtistTracks =
        primaryArtist.isNotEmpty && c.tracksForArtist(primaryArtist).isNotEmpty;

    final hostCtx = Scaffold.maybeOf(context)?.context ?? context;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPos & const Size(40, 40),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(value: 'play', child: Text('Play now')),
        const PopupMenuItem(value: 'next', child: Text('Play next')),
        const PopupMenuItem(value: 'queue', child: Text('Add to queue')),
        if (isStream)
          const PopupMenuItem(
            value: 'download',
            child: Text('Download for offline'),
          ),
        PopupMenuItem(
          value: 'like',
          child: Text(
            isLiked ? 'Remove from Liked songs' : 'Save to Liked songs',
          ),
        ),
        const PopupMenuItem(value: 'playlist', child: Text('Add to playlist')),
        if (hasArtistTracks)
          PopupMenuItem(value: 'artist', child: Text('Go to $primaryArtist')),
        const PopupMenuItem(
          value: 'dj',
          child: Text('Start Muse DJ from track'),
        ),
        const PopupMenuItem(value: 'radio', child: Text('Start similar radio')),
        const PopupMenuItem(value: 'copy', child: Text('Copy track name')),
        if (widget.onDelete != null)
          PopupMenuItem(
            value: 'delete',
            child: Text(
              'Delete from device',
              style: TextStyle(color: p.danger),
            ),
          ),
      ],
    );
    if (!hostCtx.mounted || action == null) return;
    switch (action) {
      case 'play':
        widget.onTap();
      case 'next':
        c.queueLocalNext(entry);
        ScaffoldMessenger.of(hostCtx).showSnackBar(
          SnackBar(content: Text('Playing "${parsed.title}" next')),
        );
      case 'queue':
        c.addToQueueEnd(entry);
        ScaffoldMessenger.of(hostCtx).showSnackBar(
          SnackBar(content: Text('Added "${parsed.title}" to queue')),
        );
      case 'download':
        await downloadTrackWithFeedback(hostCtx, c, entry);
      case 'like':
        c.toggleLike(entry);
      case 'playlist':
        showAddToPlaylistSheet(hostCtx, c, entry);
      case 'artist':
        openArtistMixIfAvailable(hostCtx, c, primaryArtist);
      case 'dj':
        final djSet = await c.startDjFromTrack(entry);
        if (hostCtx.mounted) {
          showMuseSnackBar(
            hostCtx,
            djSet != null
                ? '${c.djPersona.displayName} started "${djSet.title}"'
                : 'Add more songs or connect online to start track DJ.',
            isError: djSet == null,
          );
        }
      case 'radio':
        showRadioSheet(hostCtx, c, display);
      case 'copy':
        Clipboard.setData(ClipboardData(text: display));
        ScaffoldMessenger.of(hostCtx)
            .showSnackBar(SnackBar(content: Text('Copied "$display"')));
      case 'delete':
        widget.onDelete?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = context.muse;
    final entry = widget.entry;
    final isStream = entry.startsWith('TITLE:') || isTempStreamCachePath(entry);
    final rawName = songDisplayName(entry);
    final parsed = splitTrackArtistTitle(entry);
    final isCurrent =
        c.nowPlayingPath == entry ||
        (isStream && c.nowPlayingTitle == rawName) ||
        (c.nowPlayingTitle != null &&
            normalizeTrackKey(entry) == normalizeTrackKey(c.nowPlayingTitle!));
    final isPlaying = isCurrent && c.isPlaying;
    final isLiked = c.isLiked(entry);
    final isDownloading = c.isEntryDownloading(entry);
    final cachedArt = c.cachedArtPathFor(entry);
    final meta = c.trackMetadataFor(entry);
    final screenW = MediaQuery.sizeOf(context).width;
    final showIndex = widget.index != null && screenW >= 640;
    final showAlbum = widget.showAlbumColumn && screenW >= 820;
    final showDurationColumn = screenW >= 540;
    final tapTargetSize = screenW < 640 ? 44.0 : 36.0;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (d) => _showContextMenu(context, d.globalPosition),
        onLongPress: () {
          final hostCtx = Scaffold.maybeOf(context)?.context ?? context;
          showTrackOptionsSheet(
            hostCtx,
            c,
            entry: entry,
            onPlay: widget.onTap,
            onDelete: widget.onDelete,
          );
        },
        child: Material(
          color: isCurrent
              ? p.amberAccent.withValues(alpha: p.isDark ? 0.11 : 0.09)
              : _hovered
              ? p.surfaceElevated.withValues(alpha: 0.78)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(MuseRadius.tile),
          child: InkWell(
            borderRadius: BorderRadius.circular(MuseRadius.tile),
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  if (showIndex)
                    SizedBox(
                      width: 30,
                      child: Center(
                        child: isPlaying
                            ? AnimatedAcousticBars(
                                isPlaying: true,
                                color: p.amberAccent,
                                size: 14,
                              )
                            : _hovered
                            ? Icon(
                                Icons.play_arrow_rounded,
                                size: 19,
                                color: p.ink,
                              )
                            : Text(
                                '${widget.index}',
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: isCurrent
                                          ? p.amberAccent
                                          : p.inkMuted,
                                    ),
                              ),
                      ),
                    ),
                  ArtworkTile(
                    cachedArtPath: cachedArt,
                    size: 44,
                    radius: 6,
                    highlightActive: isCurrent,
                    isPlaying: !showIndex && isPlaying,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 5,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          parsed.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isCurrent ? p.amberAccent : p.ink,
                            fontSize: 14,
                            fontWeight: isCurrent
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            if (!isStream) ...[
                              Icon(
                                Icons.check_circle_rounded,
                                size: 13,
                                color: p.tealOffline,
                              ),
                              const SizedBox(width: 5),
                            ],
                            Expanded(
                              child: Text(
                                widget.sourceLabelOverride ??
                                    (parsed.artist.isNotEmpty
                                        ? parsed.artist
                                        : (meta?.artist?.isNotEmpty == true
                                              ? meta!.artist!
                                              : (isStream
                                                    ? 'Streaming'
                                                    : 'Offline library'))),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        if (widget.curatorNote != null &&
                            widget.curatorNote!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            widget.curatorNote!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.amberAccent.withValues(
                                alpha: p.isDark ? 0.88 : 0.92,
                              ),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (showAlbum) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 3,
                      child: Text(
                        meta?.album ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                  if (showDurationColumn) ...[
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 46,
                      child: meta?.duration != null
                          ? Text(
                              formatDuration(meta!.duration!),
                              textAlign: TextAlign.right,
                              maxLines: 1,
                              softWrap: false,
                              style: Theme.of(context).textTheme.labelSmall,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                  if (isDownloading)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.tealOffline,
                        ),
                      ),
                    ),
                  if (widget.showLikeButton)
                    IconButton(
                      tooltip: isLiked ? 'Unlike' : 'Like',
                      visualDensity: screenW < 640
                          ? null
                          : VisualDensity.compact,
                      constraints: BoxConstraints(
                        minWidth: tapTargetSize,
                        minHeight: tapTargetSize,
                      ),
                      icon: Icon(
                        isLiked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 18,
                        color: isLiked
                            ? p.coralLiked
                            : (_hovered
                                  ? p.inkMuted
                                  : p.inkMuted.withValues(alpha: 0.42)),
                      ),
                      onPressed: () => c.toggleLike(entry),
                    ),
                  if (widget.trailing != null)
                    widget.trailing!
                  else if (widget.showMoreMenu)
                    IconButton(
                      tooltip: 'More options',
                      visualDensity: screenW < 640
                          ? null
                          : VisualDensity.compact,
                      constraints: BoxConstraints(
                        minWidth: tapTargetSize,
                        minHeight: tapTargetSize,
                      ),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 19,
                        color: _hovered
                            ? p.ink
                            : p.inkMuted.withValues(alpha: 0.65),
                      ),
                      onPressed: () {
                        final hostCtx =
                            Scaffold.maybeOf(context)?.context ?? context;
                        showTrackOptionsSheet(
                          hostCtx,
                          c,
                          entry: entry,
                          onPlay: widget.onTap,
                          onDelete: widget.onDelete,
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
