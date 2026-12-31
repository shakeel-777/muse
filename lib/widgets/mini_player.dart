import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'tactile_widgets.dart';

/// Mobile floating frosted MiniPlayer (single purposeful glass accent per DESIGN.md)
/// with crisp 2-line Title/Artist, inline Like, progress hairline, and swipe gestures.
class MiniPlayer extends StatelessWidget {
  final MuseController controller;
  final bool safeBottom;

  const MiniPlayer({
    super.key,
    required this.controller,
    this.safeBottom = false,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final rawTitle = controller.nowPlayingTitle;
        if (rawTitle == null) return const SizedBox.shrink();

        final p = context.muse;
        final isPlaying = controller.isPlaying;
        final durMs = controller.duration.inMilliseconds;
        final parsed = splitTrackArtistTitle(rawTitle);

        Widget card = GestureDetector(
          onTap: () => openNowPlayingStage(context, controller),
          onHorizontalDragEnd: (details) {
            final vx = details.primaryVelocity ?? 0;
            if (vx < -280) {
              controller.playNext();
            } else if (vx > 280) {
              controller.playPrev();
            }
          },
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) < -300) {
              openNowPlayingStage(context, controller);
            }
          },
          child: Container(
            margin: const EdgeInsets.fromLTRB(10, 4, 10, 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(MuseRadius.pane),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: p.isDark ? 0.40 : 0.14),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(MuseRadius.pane),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: Platform.isAndroid
                          // Skip expensive full-frame BackdropFilter saveLayer on Android
                          // to keep list scrolling locked at 60/120fps on mid-range GPUs.
                          ? DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color.lerp(
                                  p.surfaceElevated,
                                  controller.artPrimary,
                                  p.isDark ? 0.16 : 0.08,
                                )!.withValues(alpha: p.isDark ? 0.96 : 0.98),
                                borderRadius: BorderRadius.circular(
                                  MuseRadius.pane,
                                ),
                                border: Border.all(color: p.bezelHighlight),
                              ),
                            )
                          : BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Color.lerp(
                                    p.surfaceElevated,
                                    controller.artPrimary,
                                    p.isDark ? 0.14 : 0.08,
                                  )!.withValues(alpha: p.isDark ? 0.90 : 0.94),
                                  borderRadius: BorderRadius.circular(
                                    MuseRadius.pane,
                                  ),
                                  border: Border.all(color: p.bezelHighlight),
                                ),
                              ),
                            ),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                        child: Row(
                          children: [
                            RepaintBoundary(
                              child: Hero(
                                tag:
                                    'album_art_${controller.nowPlayingPath ?? "empty"}',
                                child: ArtworkTile(
                                  cachedArtPath: controller.nowPlayingArtPath,
                                  networkUrl: controller
                                      .currentStreamVideo
                                      ?.thumbnails
                                      .lowResUrl,
                                  size: 42,
                                  radius: 7,
                                  highlightActive: true,
                                  isPlaying: isPlaying,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    parsed.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontSize: 13.5),
                                  ),
                                  const SizedBox(height: 1),
                                  Row(
                                    children: [
                                      if (controller.isDjActive) ...[
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          margin: const EdgeInsets.only(
                                            right: 5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: p.amberAccent.withValues(
                                              alpha: p.isDark ? 0.22 : 0.13,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              4,
                                            ),
                                          ),
                                          child: Text(
                                            'DJ',
                                            style: TextStyle(
                                              color: p.amberAccent,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ] else if (!controller.isStreamMode &&
                                          !controller.isBuffering) ...[
                                        Icon(
                                          Icons.check_circle_rounded,
                                          size: 12,
                                          color: p.tealOffline,
                                        ),
                                        const SizedBox(width: 4),
                                      ],
                                      Expanded(
                                        child: Text(
                                          controller.waitingForNetwork
                                              ? 'Waiting for network...'
                                              : controller.isRecoveringStream
                                              ? 'Reconnecting...'
                                              : controller.isBuffering
                                              ? 'Buffering...'
                                              : (parsed.artist.isNotEmpty
                                                    ? parsed.artist
                                                    : (controller
                                                              .nowPlayingArtist ??
                                                          'Offline library')),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                fontSize: 11.5,
                                                color:
                                                    (controller.isBuffering ||
                                                        controller
                                                            .isRecoveringStream ||
                                                        controller
                                                            .waitingForNetwork)
                                                    ? p.cobaltStream
                                                    : p.inkMuted,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: controller.isCurrentLiked
                                  ? 'Unlike'
                                  : 'Like',
                              constraints: const BoxConstraints(
                                minWidth: 42,
                                minHeight: 42,
                              ),
                              icon: Icon(
                                controller.isCurrentLiked
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_border_rounded,
                                color: controller.isCurrentLiked
                                    ? p.coralLiked
                                    : p.inkMuted,
                                size: 20,
                              ),
                              onPressed: controller.toggleLikeCurrent,
                            ),
                            SizedBox(
                              width: 44,
                              height: 44,
                              child: AnimatedSwitcher(
                                duration: MuseMotion.fast,
                                child: controller.isBuffering
                                    ? IconButton(
                                        key: const ValueKey('buf'),
                                        tooltip: 'Cancel buffering',
                                        constraints: const BoxConstraints(
                                          minWidth: 44,
                                          minHeight: 44,
                                        ),
                                        icon: SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.2,
                                            color: p.amberAccent,
                                          ),
                                        ),
                                        onPressed: controller.togglePlayPause,
                                      )
                                    : IconButton(
                                        key: ValueKey(
                                          isPlaying ? 'pause' : 'play',
                                        ),
                                        tooltip: isPlaying ? 'Pause' : 'Play',
                                        constraints: const BoxConstraints(
                                          minWidth: 44,
                                          minHeight: 44,
                                        ),
                                        icon: Icon(
                                          isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          color: p.ink,
                                          size: 27,
                                        ),
                                        onPressed: controller.togglePlayPause,
                                      ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Next track',
                              constraints: const BoxConstraints(
                                minWidth: 42,
                                minHeight: 42,
                              ),
                              icon: Icon(
                                Icons.skip_next_rounded,
                                color: p.inkMuted,
                                size: 22,
                              ),
                              onPressed: controller.playNext,
                            ),
                          ],
                        ),
                      ),
                      RepaintBoundary(
                        child: _MiniBufferedProgressBar(
                          controller: controller,
                          durationMs: durMs,
                          isBuffering: controller.isBuffering,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        if (safeBottom) {
          card = SafeArea(top: false, child: card);
        }
        return card;
      },
    );
  }
}

/// Zero-rebuild 2-layer progress hairline (buffered track underneath played bar).
class _MiniBufferedProgressBar extends StatefulWidget {
  final MuseController controller;
  final int durationMs;
  final bool isBuffering;

  const _MiniBufferedProgressBar({
    required this.controller,
    required this.durationMs,
    required this.isBuffering,
  });

  @override
  State<_MiniBufferedProgressBar> createState() =>
      _MiniBufferedProgressBarState();
}

class _MiniBufferedProgressBarState extends State<_MiniBufferedProgressBar> {
  late Listenable _repaintListenable;

  @override
  void initState() {
    super.initState();
    _repaintListenable = Listenable.merge([
      widget.controller.positionNotifier,
      widget.controller.bufferedFractionNotifier,
    ]);
  }

  @override
  void didUpdateWidget(_MiniBufferedProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _repaintListenable = Listenable.merge([
        widget.controller.positionNotifier,
        widget.controller.bufferedFractionNotifier,
      ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final painter = _MiniProgressPainter(
      repaintListenable: _repaintListenable,
      positionNotifier: widget.controller.positionNotifier,
      bufferedFractionNotifier: widget.controller.bufferedFractionNotifier,
      durationMs: widget.durationMs,
      trackColor: p.ink.withValues(alpha: 0.08),
      bufferedColor: p.amberAccent.withValues(alpha: p.isDark ? 0.34 : 0.28),
      playedColor: p.amberAccent,
      drawPlayed: !widget.isBuffering,
    );

    if (widget.isBuffering) {
      return SizedBox(
        height: 2.5,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(painter: painter),
            LinearProgressIndicator(
              value: null,
              backgroundColor: Colors.transparent,
              valueColor: AlwaysStoppedAnimation<Color>(p.amberAccent),
            ),
          ],
        ),
      );
    }

    return SizedBox(
      height: 2.5,
      width: double.infinity,
      child: CustomPaint(painter: painter),
    );
  }
}

class _MiniProgressPainter extends CustomPainter {
  final ValueListenable<Duration> positionNotifier;
  final ValueListenable<double> bufferedFractionNotifier;
  final int durationMs;
  final Color trackColor;
  final Color bufferedColor;
  final Color playedColor;
  final bool drawPlayed;

  _MiniProgressPainter({
    required Listenable repaintListenable,
    required this.positionNotifier,
    required this.bufferedFractionNotifier,
    required this.durationMs,
    required this.trackColor,
    required this.bufferedColor,
    required this.playedColor,
    required this.drawPlayed,
  }) : super(repaint: repaintListenable);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    canvas.drawRect(Offset.zero & size, Paint()..color = trackColor);

    final rawBuf = bufferedFractionNotifier.value;
    final buffered = rawBuf.isFinite ? rawBuf.clamp(0.0, 1.0) : 0.0;
    if (buffered > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width * buffered, size.height),
        Paint()..color = bufferedColor,
      );
    }

    if (drawPlayed && durationMs > 0) {
      final progress = (positionNotifier.value.inMilliseconds / durationMs)
          .clamp(0.0, 1.0);
      if (progress > 0) {
        canvas.drawRect(
          Rect.fromLTWH(0, 0, size.width * progress, size.height),
          Paint()..color = playedColor,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_MiniProgressPainter old) =>
      old.positionNotifier != positionNotifier ||
      old.bufferedFractionNotifier != bufferedFractionNotifier ||
      old.durationMs != durationMs ||
      old.trackColor != trackColor ||
      old.bufferedColor != bufferedColor ||
      old.playedColor != playedColor ||
      old.drawPlayed != drawPlayed;
}
