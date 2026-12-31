import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'sheets.dart';
import 'tactile_widgets.dart';
import 'waveform_scrubber.dart';

/// Full-width bottom console dock for desktop & tablet screens (>= 680px).
class DesktopPlayerDock extends StatelessWidget {
  final MuseController controller;

  const DesktopPlayerDock({super.key, required this.controller});

  void _openStage(BuildContext context) {
    if (!controller.hasTrack) return;
    openNowPlayingStage(context, controller);
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final p = context.muse;
        final width = MediaQuery.sizeOf(context).width;
        final isCompact = width < 960;
        final canInspect = width >= 1180;
        final dockBtnConstraints = isCompact
            ? const BoxConstraints(minWidth: 34, minHeight: 34)
            : null;
        final dockBtnPadding = isCompact ? const EdgeInsets.all(5) : null;
        final dockBtnStyle = isCompact
            ? const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap)
            : null;
        final hasTrack = c.hasTrack;
        final parsed = hasTrack
            ? splitTrackArtistTitle(c.nowPlayingTitle!)
            : (title: '', artist: '');
        final artistLabel = parsed.artist.isNotEmpty
            ? parsed.artist
            : (c.nowPlayingArtist ?? 'Offline library');

        return Container(
          height: 82,
          color: p.frame,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              // Left: Active track identity (clean square art, Title + clickable Artist, Heart)
              Expanded(
                flex: isCompact ? 4 : 3,
                child: hasTrack
                    ? Row(
                        children: [
                          ScaleOnPress(
                            onTap: () => _openStage(context),
                            semanticLabel: 'Open Now Playing stage',
                            child: Hero(
                              tag: 'album_art_${c.nowPlayingPath ?? "empty"}',
                              child: ArtworkTile(
                                cachedArtPath: c.nowPlayingArtPath,
                                networkUrl:
                                    c.currentStreamVideo?.thumbnails.lowResUrl,
                                size: 52,
                                radius: 7,
                                highlightActive: true,
                                isPlaying: c.isPlaying,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: () => _openStage(context),
                                    child: Text(
                                      parsed.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(fontSize: 13.5),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Expanded(
                                      child: MouseRegion(
                                        cursor:
                                            parsed.artist.isNotEmpty &&
                                                c
                                                    .tracksForArtist(
                                                      parsed.artist
                                                          .split(',')
                                                          .first
                                                          .trim(),
                                                    )
                                                    .isNotEmpty
                                            ? SystemMouseCursors.click
                                            : SystemMouseCursors.basic,
                                        child: GestureDetector(
                                          onTap: () => openArtistMixIfAvailable(
                                            context,
                                            c,
                                            parsed.artist,
                                          ),
                                          child: Text(
                                            artistLabel,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodySmall
                                                ?.copyWith(
                                                  fontSize: 12,
                                                  color: p.inkMuted,
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (c.streamHealthLabel.isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: width < 820
                                              ? 74
                                              : (isCompact ? 96 : 156),
                                        ),
                                        child: StudioSignalBadge(
                                          controller: c,
                                          compact: true,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: c.isCurrentLiked
                                ? 'Unlike (L)'
                                : 'Like (L)',
                            visualDensity: VisualDensity.compact,
                            constraints: dockBtnConstraints,
                            padding: dockBtnPadding,
                            style: dockBtnStyle,
                            icon: Icon(
                              c.isCurrentLiked
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              color: c.isCurrentLiked
                                  ? p.coralLiked
                                  : p.inkMuted,
                              size: 19,
                            ),
                            onPressed: c.toggleLikeCurrent,
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: p.surface,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Icon(
                              Icons.album_outlined,
                              color: p.inkMuted,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Ready to listen',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
              ),

              // Center: Transport + Acoustic Waveform Scrubber
              Expanded(
                flex: isCompact ? 5 : 4,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            tooltip: 'Shuffle (S)',
                            visualDensity: VisualDensity.compact,
                            constraints: dockBtnConstraints,
                            padding: dockBtnPadding,
                            style: dockBtnStyle,
                            icon: Icon(
                              Icons.shuffle_rounded,
                              color: c.shuffle ? p.amberAccent : p.inkMuted,
                              size: 18,
                            ),
                            onPressed: c.toggleShuffle,
                          ),
                          IconButton(
                            tooltip: 'Previous (Shift+Left)',
                            visualDensity: VisualDensity.compact,
                            constraints: dockBtnConstraints,
                            padding: dockBtnPadding,
                            style: dockBtnStyle,
                            icon: Icon(
                              Icons.skip_previous_rounded,
                              color: hasTrack ? p.ink : p.inkMuted,
                              size: 24,
                            ),
                            onPressed: hasTrack ? c.playPrev : null,
                          ),
                          const SizedBox(width: 4),
                          Tooltip(
                            message: c.isPlaying
                                ? 'Pause (Space)'
                                : 'Play (Space)',
                            child: ScaleOnPress(
                              onTap: hasTrack ? c.togglePlayPause : null,
                              semanticLabel: c.isPlaying ? 'Pause' : 'Play',
                              child: Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: hasTrack
                                      ? p.amberAccent
                                      : p.surfaceElevated,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: AnimatedSwitcher(
                                  duration: MuseMotion.fast,
                                  child: c.isBuffering
                                      ? SizedBox(
                                          key: const ValueKey('buf'),
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: p.inkOnAccent,
                                          ),
                                        )
                                      : Icon(
                                          c.isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          key: ValueKey(
                                            c.isPlaying ? 'pause' : 'play',
                                          ),
                                          color: hasTrack
                                              ? p.inkOnAccent
                                              : p.inkMuted,
                                          size: 22,
                                        ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: 'Next (Shift+Right)',
                            visualDensity: VisualDensity.compact,
                            constraints: dockBtnConstraints,
                            padding: dockBtnPadding,
                            style: dockBtnStyle,
                            icon: Icon(
                              Icons.skip_next_rounded,
                              color: hasTrack ? p.ink : p.inkMuted,
                              size: 24,
                            ),
                            onPressed: hasTrack ? c.playNext : null,
                          ),
                          IconButton(
                            tooltip: 'Repeat (R)',
                            visualDensity: VisualDensity.compact,
                            constraints: dockBtnConstraints,
                            padding: dockBtnPadding,
                            style: dockBtnStyle,
                            icon: Icon(
                              Icons.repeat_rounded,
                              color: c.repeat ? p.amberAccent : p.inkMuted,
                              size: 18,
                            ),
                            onPressed: c.toggleRepeat,
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      MuseWaveformScrubber(
                        controller: c,
                        height: 22,
                        showTimestamps: false,
                        barCount: isCompact ? 38 : 54,
                      ),
                    ],
                  ),
                ),
              ),

              // Right: Muse DJ, Speed, Lyrics, Queue, Studio Panel, Sleep, Volume
              Expanded(
                flex: isCompact ? 3 : 4,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (c.isDjActive && width >= 1380)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: StudioPillButton(
                          icon: Icons.auto_awesome_rounded,
                          label: c.djLoading ? 'Mixing' : 'Switch',
                          active: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          onTap: c.djLoading
                              ? null
                              : () => triggerMuseDjWithFeedback(context, c),
                        ),
                      )
                    else if (c.isDjActive)
                      IconButton(
                        tooltip: 'Switch DJ vibe (Shift+J)',
                        visualDensity: VisualDensity.compact,
                        constraints: dockBtnConstraints,
                        padding: dockBtnPadding,
                        style: dockBtnStyle,
                        icon: Icon(
                          Icons.auto_awesome_rounded,
                          color: p.amberAccent,
                          size: 18,
                        ),
                        onPressed: c.djLoading
                            ? null
                            : () => triggerMuseDjWithFeedback(context, c),
                      )
                    else if (width >= 1220)
                      IconButton(
                        tooltip: 'Muse DJ (J)',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.auto_awesome_outlined,
                          color: p.inkMuted,
                          size: 18,
                        ),
                        onPressed: () => showMuseDjSheet(context, c),
                      ),
                    if (!isCompact)
                      Tooltip(
                        message: 'Playback speed',
                        child: TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(38, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            foregroundColor: c.playbackRate != 1.0
                                ? p.amberAccent
                                : p.inkMuted,
                          ),
                          onPressed: () => showPlaybackSpeedSheet(context, c),
                          child: Text(
                            '${c.playbackRate}x',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Full Stage & Lyrics (F)',
                      visualDensity: VisualDensity.compact,
                      constraints: dockBtnConstraints,
                      padding: dockBtnPadding,
                      style: dockBtnStyle,
                      icon: Icon(
                        Icons.lyrics_outlined,
                        color: hasTrack
                            ? p.inkMuted
                            : p.inkMuted.withValues(alpha: 0.4),
                        size: 19,
                      ),
                      onPressed: hasTrack ? () => _openStage(context) : null,
                    ),
                    IconButton(
                      tooltip: 'Up Next Queue (Q)',
                      visualDensity: VisualDensity.compact,
                      constraints: dockBtnConstraints,
                      padding: dockBtnPadding,
                      style: dockBtnStyle,
                      icon: Icon(
                        Icons.queue_music_rounded,
                        color:
                            canInspect && c.showInspector && c.inspectorTab == 2
                            ? p.amberAccent
                            : p.inkMuted,
                        size: 19,
                      ),
                      onPressed: () {
                        if (canInspect) {
                          if (c.showInspector && c.inspectorTab == 2) {
                            c.toggleInspector();
                          } else {
                            c.setInspectorTab(2);
                          }
                        } else {
                          showUpNextSheet(context, c);
                        }
                      },
                    ),
                    if (canInspect)
                      IconButton(
                        tooltip: c.showInspector
                            ? 'Hide Studio Panel (I)'
                            : 'Show Studio Panel (I)',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.view_sidebar_outlined,
                          color: c.showInspector ? p.amberAccent : p.inkMuted,
                          size: 19,
                        ),
                        onPressed: c.toggleInspector,
                      ),
                    if (width >= 1140)
                      IconButton(
                        tooltip: c.sleepEndOfTrack
                            ? 'Sleep at end of track'
                            : (c.sleepMinutesLeft > 0
                                  ? 'Sleep timer: ${c.sleepMinutesLeft}m left'
                                  : 'Sleep timer'),
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Icons.bedtime_outlined,
                          color: c.hasSleepTimer ? p.amberAccent : p.inkMuted,
                          size: 18,
                        ),
                        onPressed: () => showSleepTimerSheet(context, c),
                      ),
                    Listener(
                      onPointerSignal: (event) {
                        if (event is PointerScrollEvent) {
                          final delta = event.scrollDelta.dy < 0 ? 0.05 : -0.05;
                          c.setVolume(c.rawVolume + delta);
                        }
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: c.isMuted ? 'Unmute (M)' : 'Mute (M)',
                            visualDensity: VisualDensity.compact,
                            constraints: dockBtnConstraints,
                            padding: dockBtnPadding,
                            style: dockBtnStyle,
                            icon: Icon(
                              c.isMuted || c.volume == 0
                                  ? Icons.volume_off_rounded
                                  : c.volume < 0.5
                                  ? Icons.volume_down_rounded
                                  : Icons.volume_up_rounded,
                              color: p.inkMuted,
                              size: 19,
                            ),
                            onPressed: c.toggleMute,
                          ),
                          if (!isCompact)
                            SizedBox(
                              width: 82,
                              child: SliderTheme(
                                data: Theme.of(context).sliderTheme.copyWith(
                                  trackHeight: 3,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 4.5,
                                  ),
                                  overlayShape: const RoundSliderOverlayShape(
                                    overlayRadius: 10,
                                  ),
                                ),
                                child: Slider(
                                  value: c.volume,
                                  min: 0,
                                  max: 1,
                                  onChanged: c.setVolume,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
