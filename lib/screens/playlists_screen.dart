import 'package:flutter/material.dart';

import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';
import 'import_sync_screen.dart';
import 'liked_songs_screen.dart';
import 'playlist_detail_screen.dart';

class PlaylistsScreen extends StatefulWidget {
  final MuseController controller;

  const PlaylistsScreen({super.key, required this.controller});

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  bool _syncingAll = false;

  Future<void> _confirmDelete(BuildContext context, String name) async {
    final ok = await showConfirmDeleteDialog(
      context,
      title: 'Delete playlist?',
      message: 'Removes "$name". Downloaded audio files stay in your library.',
    );
    if (ok) {
      await widget.controller.deletePlaylist(name);
    }
  }

  Future<void> _syncAll(BuildContext context) async {
    if (_syncingAll) return;
    setState(() => _syncingAll = true);
    showMuseSnackBar(context, 'Syncing linked playlists...');
    try {
      final res = await widget.controller.syncAllLinkedPlaylists();
      if (!context.mounted) return;
      showMuseSnackBar(
        context,
        res.failedCount > 0
            ? 'Synced ${res.syncedCount} playlists (+${res.addedTracks} new tracks, ${res.failedCount} failed).'
            : 'Synced ${res.syncedCount} playlists (+${res.addedTracks} new tracks).',
      );
    } finally {
      if (mounted) setState(() => _syncingAll = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final p = context.muse;
        final width = MediaQuery.sizeOf(context).width;
        final isWide = width >= 900;
        final compactHeader = width < 420;
        final hPad = isWide ? 24.0 : 16.0;
        final playlists = controller.playlists;

        return Scaffold(
          backgroundColor: p.canvas,
          body: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1080),
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        hPad,
                        isWide ? 22 : 14,
                        hPad,
                        16,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                'Playlists',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineMedium,
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (controller.hasLinkedPlaylists) ...[
                              IconButton(
                                tooltip: _syncingAll
                                    ? 'Syncing...'
                                    : 'Sync all linked playlists',
                                visualDensity: compactHeader
                                    ? VisualDensity.compact
                                    : null,
                                constraints: width < 380
                                    ? const BoxConstraints(
                                        minWidth: 36,
                                        minHeight: 36,
                                      )
                                    : null,
                                padding: width < 380
                                    ? const EdgeInsets.all(6)
                                    : null,
                                style: width < 380
                                    ? const ButtonStyle(
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      )
                                    : null,
                                icon: _syncingAll
                                    ? SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: p.tealOffline,
                                        ),
                                      )
                                    : Icon(
                                        Icons.sync_rounded,
                                        color: p.tealOffline,
                                      ),
                                onPressed: _syncingAll
                                    ? null
                                    : () => _syncAll(context),
                              ),
                            ],
                            OutlinedButton.icon(
                              style: compactHeader
                                  ? OutlinedButton.styleFrom(
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      padding: EdgeInsets.symmetric(
                                        horizontal: width < 380 ? 9 : 11,
                                        vertical: 8,
                                      ),
                                    )
                                  : null,
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      ImportSyncScreen(controller: controller),
                                ),
                              ),
                              icon: const Icon(
                                Icons.download_rounded,
                                size: 17,
                              ),
                              label: const Text('Import'),
                            ),
                            SizedBox(width: compactHeader ? 6 : 8),
                            FilledButton.icon(
                              style: compactHeader
                                  ? FilledButton.styleFrom(
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      padding: EdgeInsets.symmetric(
                                        horizontal: width < 380 ? 10 : 12,
                                        vertical: 8,
                                      ),
                                    )
                                  : null,
                              onPressed: () =>
                                  showCreatePlaylistDialog(context, controller),
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('New'),
                            ),
                          ],
                        ),
                      ),
                    ),

                    // Featured Liked Songs Card
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 20),
                      sliver: SliverToBoxAdapter(
                        child: ScaleOnPress(
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  LikedSongsScreen(controller: controller),
                            ),
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  p.coralLiked.withValues(
                                    alpha: p.isDark ? 0.30 : 0.18,
                                  ),
                                  p.surface,
                                ],
                              ),
                              borderRadius: BorderRadius.circular(
                                MuseRadius.pane,
                              ),
                            ),
                            child: Row(
                              children: [
                                const LikedHeartIconBox(
                                  size: 56,
                                  radius: 10,
                                  iconSize: 28,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Liked songs',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${controller.likedSongs.length} saved tracks',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                if (controller.likedSongs.isNotEmpty)
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: p.amberAccent,
                                      foregroundColor: p.inkOnAccent,
                                      shape: const CircleBorder(),
                                      padding: const EdgeInsets.all(12),
                                    ),
                                    onPressed: () => controller.playLikedAll(),
                                    child: const Icon(Icons.play_arrow_rounded),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    if (playlists.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: MuseStatusView(
                          icon: Icons.queue_music_rounded,
                          title: 'No custom playlists yet',
                          message: 'Group your favorite tracks by mood, commute, or workout.',
                          actionLabel: 'Create first playlist',
                          onAction: () =>
                              showCreatePlaylistDialog(context, controller),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: isWide ? 220 : 196,
                                mainAxisExtent: isWide ? 240 : 220,
                                crossAxisSpacing: 14,
                                mainAxisSpacing: 14,
                              ),
                          delegate: SliverChildBuilderDelegate((ctx, i) {
                            final name = playlists[i];
                            final tracks = controller.tracksForPlaylist(name);
                            return _PlaylistGridCard(
                              controller: controller,
                              name: name,
                              tracks: tracks,
                              onDelete: () => _confirmDelete(ctx, name),
                            );
                          }, childCount: playlists.length),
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
  }
}

class _PlaylistGridCard extends StatefulWidget {
  final MuseController controller;
  final String name;
  final List<String> tracks;
  final VoidCallback onDelete;

  const _PlaylistGridCard({
    required this.controller,
    required this.name,
    required this.tracks,
    required this.onDelete,
  });

  @override
  State<_PlaylistGridCard> createState() => _PlaylistGridCardState();
}

class _PlaylistGridCardState extends State<_PlaylistGridCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final c = widget.controller;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: ScaleOnPress(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                PlaylistDetailScreen(controller: c, playlistName: widget.name),
          ),
        ),
        child: AnimatedContainer(
          duration: MuseMotion.fast,
          curve: MuseMotion.easeOut,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _hovered ? p.surfaceElevated : p.surface,
            borderRadius: BorderRadius.circular(MuseRadius.pane),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (_, box) => Stack(
                    children: [
                      Center(
                        child: PlaylistMosaic(
                          name: widget.name,
                          trackPaths: widget.tracks,
                          controller: c,
                          size: box.biggest.shortestSide,
                          radius: MuseRadius.tile,
                        ),
                      ),
                      if (widget.tracks.isNotEmpty)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: IgnorePointer(
                            ignoring: !_hovered,
                            child: AnimatedOpacity(
                              opacity: _hovered ? 1.0 : 0.0,
                              duration: MuseMotion.fast,
                              child: GestureDetector(
                                onTap: () => c.playLocalTrack(
                                  widget.tracks.first,
                                  queue: widget.tracks,
                                  index: 0,
                                ),
                                child: Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                    color: p.amberAccent,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: 0.36,
                                        ),
                                        blurRadius: 10,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                                  ),
                                  child: Icon(
                                    Icons.play_arrow_rounded,
                                    color: p.inkOnAccent,
                                    size: 22,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          '${widget.tracks.length} songs'
                          '${c.playlistSourceUrl(widget.name) != null ? ' · Synced' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Playlist options',
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 18,
                      color: p.inkMuted,
                    ),
                    onSelected: (val) {
                      if (val == 'rename') {
                        showRenamePlaylistDialog(context, c, widget.name);
                      } else if (val == 'delete') {
                        widget.onDelete();
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'rename',
                        child: Text('Rename'),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          'Delete',
                          style: TextStyle(color: p.danger),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
