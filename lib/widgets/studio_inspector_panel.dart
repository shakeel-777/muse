import 'package:flutter/material.dart';

import '../services/dj_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'sheets.dart';
import 'synced_lyrics_view.dart';
import 'tactile_widgets.dart';

/// Collapsible right-hand desktop Studio Panel (>= 1180px):
/// Artwork-first Now Playing spotlight, real-time synced karaoke lyrics, and Up Next queue.
class StudioInspectorPanel extends StatefulWidget {
  final MuseController controller;

  const StudioInspectorPanel({super.key, required this.controller});

  @override
  State<StudioInspectorPanel> createState() => _StudioInspectorPanelState();
}

class _StudioInspectorPanelState extends State<StudioInspectorPanel> {
  final Set<int> _mountedTabs = {0};

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final p = context.muse;
        final tab = c.inspectorTab;
        _mountedTabs.add(tab);

        return Container(
          width: 296,
          decoration: BoxDecoration(
            color: p.canvas,
            borderRadius: BorderRadius.circular(MuseRadius.pane),
            border: Border.all(color: p.border.withValues(alpha: 0.7)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 6, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: _InspectorTab(
                        label: 'Playing',
                        selected: tab == 0,
                        onTap: () => c.setInspectorTab(0),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _InspectorTab(
                        label: 'Lyrics',
                        selected: tab == 1,
                        onTap: () => c.setInspectorTab(1),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: _InspectorTab(
                        label: 'Queue',
                        selected: tab == 2,
                        onTap: () => c.setInspectorTab(2),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close panel (I)',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 34,
                        minHeight: 34,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 17,
                        color: p.inkMuted,
                      ),
                      onPressed: c.toggleInspector,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: p.border),
              Expanded(
                child: IndexedStack(
                  index: tab,
                  children: [
                    _buildNowPlayingTab(context, c),
                    _mountedTabs.contains(1)
                        ? SyncedLyricsView(controller: c, compact: true)
                        : const SizedBox.shrink(),
                    _mountedTabs.contains(2)
                        ? UpNextQueueList(
                            controller: c,
                            emptyTitle: 'Queue is empty',
                            emptyMessage: 'Start a playlist or Liked songs to manage upcoming tracks here.',
                          )
                        : const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildNowPlayingTab(BuildContext context, MuseController c) {
    final p = context.muse;
    if (!c.hasTrack) {
      return MuseStatusView(
        icon: Icons.album_outlined,
        title: 'Studio ready',
        message: 'Play any track to view artwork, synced lyrics, speed controls, and upcoming queue.',
        iconColor: p.amberAccent,
      );
    }

    final parsed = splitTrackArtistTitle(c.nowPlayingTitle!);
    final meta = c.trackMetadataFor(c.nowPlayingTitle);
    final nextLocal = c.upcomingLocalTracks.isNotEmpty
        ? c.upcomingLocalTracks.first
        : null;
    final nextStream = c.upcomingStreamTracks.isNotEmpty
        ? c.upcomingStreamTracks.first
        : null;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final canDownloadCurrent = c.canDownloadCurrentTrack;
    final isDownloading = c.isCurrentTrackDownloading;
    final primaryArtist = parsed.artist.split(',').first.trim();
    final hasArtistTracks =
        primaryArtist.isNotEmpty && c.tracksForArtist(primaryArtist).isNotEmpty;
    final djSet = c.currentDjSet;
    final djActive = c.isDjActive && djSet != null;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
      children: [
        if (djActive) ...[
          Container(
            padding: const EdgeInsets.all(11),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: Color.lerp(
                p.surface,
                p.amberAccent,
                p.isDark ? 0.14 : 0.09,
              ),
              borderRadius: BorderRadius.circular(MuseRadius.tile + 2),
              border: Border.all(color: p.amberAccent.withValues(alpha: 0.36)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    DjAvatarRing(persona: c.djPersona, size: 28, isLive: true),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${c.djPersona.displayName} · ${djSet.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.amberAccent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(6),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: c.djLoading
                            ? null
                            : () => triggerMuseDjWithFeedback(context, c),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: Text(
                            c.djLoading ? '...' : 'Switch vibe',
                            style: TextStyle(
                              color: p.ink,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  djSet.commentary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontSize: 11.5),
                ),
                if (c.currentDjTrackReason != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    c.currentDjTrackReason!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.amberAccent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        Center(
          child: AnimatedScale(
            scale: c.isPlaying ? 1.0 : 0.96,
            duration: reduceMotion ? Duration.zero : MuseMotion.medium,
            curve: MuseMotion.easeOut,
            child: GestureDetector(
              onTap: () => openNowPlayingStage(context, c),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: p.isDark ? 0.36 : 0.14,
                        ),
                        blurRadius: 22,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: ArtworkTile(
                    cachedArtPath: c.nowPlayingArtPath,
                    networkUrl: c.currentStreamVideo?.thumbnails.highResUrl,
                    size: 266,
                    radius: 12,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    parsed.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontSize: 17.5),
                  ),
                  const SizedBox(height: 3),
                  MouseRegion(
                    cursor: hasArtistTracks
                        ? SystemMouseCursors.click
                        : SystemMouseCursors.basic,
                    child: GestureDetector(
                      onTap: () =>
                          openArtistMixIfAvailable(context, c, primaryArtist),
                      child: Text(
                        parsed.artist.isNotEmpty
                            ? parsed.artist
                            : (c.nowPlayingArtist ?? 'Offline library'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                  if (meta?.album?.isNotEmpty == true) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta!.album!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: p.inkMuted.withValues(alpha: 0.78)),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: c.isCurrentLiked ? 'Unlike (L)' : 'Like (L)',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                c.isCurrentLiked
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                color: c.isCurrentLiked ? p.coralLiked : p.inkMuted,
                size: 21,
              ),
              onPressed: c.toggleLikeCurrent,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            StudioPillButton(
              icon: Icons.speed_rounded,
              label: '${c.playbackRate}x',
              active: c.playbackRate != 1.0,
              onTap: () => showPlaybackSpeedSheet(context, c),
            ),
            ABLoopPillButton(controller: c),
            if (canDownloadCurrent)
              StudioPillButton(
                icon: isDownloading
                    ? Icons.downloading_rounded
                    : Icons.download_for_offline_outlined,
                label: isDownloading ? 'Saving...' : 'Save',
                active: isDownloading,
                activeColor: p.tealOffline,
                onTap: isDownloading
                    ? null
                    : () => downloadCurrentTrackWithFeedback(context, c),
              ),
            StudioPillButton(
              icon: Icons.open_in_full_rounded,
              label: 'Stage',
              onTap: () => openNowPlayingStage(context, c),
            ),
          ],
        ),
        if (nextLocal != null || nextStream != null) ...[
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(MuseRadius.tile + 2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Next in queue',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(6),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => c.setInspectorTab(2),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: Text(
                            'Open queue',
                            style: TextStyle(
                              color: p.amberAccent,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Builder(
                  builder: (_) {
                    final nextTitle = nextLocal != null
                        ? splitTrackArtistTitle(nextLocal).title
                        : cleanDisplayTitle(nextStream!.title);
                    final nextArtist = nextLocal != null
                        ? splitTrackArtistTitle(nextLocal).artist
                        : nextStream!.author;
                    return Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(MuseRadius.tile),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(MuseRadius.tile),
                        onTap: () => c.jumpToUpcomingAt(0),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              ArtworkTile(
                                cachedArtPath: nextLocal != null
                                    ? c.cachedArtPathFor(nextLocal)
                                    : null,
                                networkUrl: nextStream?.thumbnails.lowResUrl,
                                size: 40,
                                radius: 6,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      nextTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.ink,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (nextArtist.isNotEmpty)
                                      Text(
                                        nextArtist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.play_arrow_rounded,
                                size: 20,
                                color: p.amberAccent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _InspectorTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _InspectorTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return ScaleOnPress(
      onTap: onTap,
      child: AnimatedContainer(
        duration: MuseMotion.fast,
        curve: MuseMotion.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? p.surfaceElevated : Colors.transparent,
          borderRadius: BorderRadius.circular(MuseRadius.tile),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: selected ? p.ink : p.inkMuted,
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
