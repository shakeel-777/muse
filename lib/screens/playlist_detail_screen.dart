import 'package:flutter/material.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/desktop_player_dock.dart';
import '../widgets/mini_player.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';

class PlaylistDetailScreen extends StatefulWidget {
  final MuseController controller;
  final String playlistName;

  const PlaylistDetailScreen({
    super.key,
    required this.controller,
    required this.playlistName,
  });

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  bool _syncing = false;
  bool _reordering = false;
  bool _showSearch = false;
  TrackSortOrder _sort = TrackSortOrder.added;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.controller.pruneMissingTracks(widget.playlistName);
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _syncFromSource() async {
    setState(() => _syncing = true);
    try {
      final added = await widget.controller.syncPlaylist(widget.playlistName);
      if (!mounted) return;
      showMuseSnackBar(
        context,
        added > 0
            ? 'Synced +$added new tracks from source.'
            : 'Playlist is already up to date.',
      );
    } catch (e) {
      if (!mounted) return;
      showMuseSnackBar(context, 'Sync failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _removeWithUndo(int origIndex, String track) {
    final c = widget.controller;
    final title = splitTrackArtistTitle(track).title;
    c.removeSongFromPlaylist(widget.playlistName, origIndex);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Removed "$title"'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () =>
              c.insertSongIntoPlaylist(widget.playlistName, origIndex, track),
        ),
      ),
    );
  }

  Future<void> _showAddSongsPicker(BuildContext context) async {
    final c = widget.controller;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.72,
        minChildSize: 0.4,
        maxChildSize: 0.92,
        expand: false,
        builder: (_, scrollCtrl) => AnimatedBuilder(
          animation: c,
          builder: (sheetCtx, _) {
            final p = sheetCtx.muse;
            final existing = c.tracksForPlaylist(widget.playlistName).toSet();
            final seen = <String>{};
            final candidates = <String>[
              for (final p in c.librarySongs.map((f) => f.path))
                if (seen.add(p)) p,
              for (final s in c.likedSongs)
                if (seen.add(s)) s,
            ];

            return Column(
              children: [
                const SizedBox(height: 12),
                const SheetHandle(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Add songs',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(sheetCtx).textTheme.titleLarge,
                        ),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(sheetCtx),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: p.border),
                if (candidates.isEmpty)
                  const Expanded(
                    child: MuseStatusView(
                      icon: Icons.library_music_outlined,
                      title: 'No tracks available',
                      message:
                          'Like or download songs first, then add them here.',
                    ),
                  )
                else
                  Expanded(
                    child: ListView.builder(
                      controller: scrollCtrl,
                      itemCount: candidates.length,
                      itemBuilder: (_, i) {
                        final entry = candidates[i];
                        final parsed = splitTrackArtistTitle(entry);
                        final added = existing.contains(entry);
                        return ListTile(
                          leading: ArtworkTile(
                            cachedArtPath: c.cachedArtPathFor(entry),
                            size: 44,
                            radius: 6,
                          ),
                          title: Text(
                            parsed.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: parsed.artist.isNotEmpty
                              ? Text(
                                  parsed.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                )
                              : null,
                          trailing: added
                              ? Icon(
                                  Icons.check_circle_rounded,
                                  color: p.tealOffline,
                                )
                              : Icon(
                                  Icons.add_circle_outline_rounded,
                                  color: p.inkMuted,
                                ),
                          onTap: () {
                            if (!added) {
                              c.addSongToPlaylist(widget.playlistName, entry);
                            }
                          },
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final isWide = MediaQuery.sizeOf(context).width >= 680;
    final hPad = isWide ? 28.0 : 16.0;

    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final p = context.muse;
        final exists = c.playlists.contains(widget.playlistName);
        final tracks = exists
            ? c.tracksForPlaylist(widget.playlistName)
            : const <String>[];
        final filteredPairs = <({int origIndex, String path})>[];
        for (int i = 0; i < tracks.length; i++) {
          if (_query.isEmpty ||
              songDisplayName(tracks[i]).toLowerCase().contains(_query)) {
            filteredPairs.add((origIndex: i, path: tracks[i]));
          }
        }
        if (!_reordering && _sort != TrackSortOrder.added) {
          filteredPairs.sort(
            (a, b) => compareTrackEntries(a.path, b.path, _sort),
          );
        }

        final filteredQueue = filteredPairs.map((e) => e.path).toList();
        final sourceUrl = exists
            ? c.playlistSourceUrl(widget.playlistName)
            : null;
        final pendingOfflineCount = tracks
            .where((t) => t.startsWith('TITLE:') || isTempStreamCachePath(t))
            .length;
        final (c1, _) = p.sleeveColorsFor(widget.playlistName);
        final totalDurText = formatTotalDuration(c.totalDurationFor(tracks));
        final reorderCounts = <String, int>{};
        final reorderKeys = _reordering
            ? [
                for (final t in tracks)
                  'reorder_${t}_${reorderCounts[t] = (reorderCounts[t] ?? 0) + 1}',
              ]
            : const <String>[];

        return Scaffold(
          backgroundColor: p.canvas,
          bottomNavigationBar: isWide
              ? DesktopPlayerDock(controller: c)
              : MiniPlayer(controller: c, safeBottom: true),
          body: Column(
            children: [
              BatchDownloadBanner(controller: c),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverAppBar(
                      pinned: true,
                      expandedHeight: isWide ? 228 : 206,
                      backgroundColor: p.canvas,
                      actions: [
                        if (exists)
                          IconButton(
                            tooltip: 'Add songs',
                            icon: const Icon(Icons.add_rounded),
                            onPressed: () => _showAddSongsPicker(context),
                          ),
                      ],
                      flexibleSpace: LayoutBuilder(
                        builder: (ctx, box) {
                          final collapsed =
                              box.biggest.height <=
                              kToolbarHeight +
                                  MediaQuery.paddingOf(ctx).top +
                                  24;
                          return FlexibleSpaceBar(
                            titlePadding: const EdgeInsetsDirectional.only(
                              start: 56,
                              end: 56,
                              bottom: 16,
                            ),
                            title: AnimatedOpacity(
                              opacity: collapsed ? 1.0 : 0.0,
                              duration: MuseMotion.fast,
                              child: Text(
                                widget.playlistName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            background: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    c1.withValues(
                                      alpha: p.isDark ? 0.42 : 0.22,
                                    ),
                                    p.canvas,
                                  ],
                                ),
                              ),
                              child: SafeArea(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    hPad,
                                    52,
                                    hPad,
                                    18,
                                  ),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Container(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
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
                                        child: PlaylistMosaic(
                                          name: widget.playlistName,
                                          trackPaths: tracks,
                                          controller: c,
                                          size: isWide ? 132 : 104,
                                          radius: 12,
                                        ),
                                      ),
                                      const SizedBox(width: 20),
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.end,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              widget.playlistName,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .displaySmall
                                                  ?.copyWith(
                                                    fontSize: isWide ? 34 : 25,
                                                  ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              [
                                                '${tracks.length} songs',
                                                if (totalDurText.isNotEmpty)
                                                  totalDurText,
                                                if (sourceUrl != null)
                                                  'Linked sync',
                                              ].join(' · '),
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    if (tracks.isNotEmpty)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 10),
                        sliver: SliverToBoxAdapter(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  ScaleOnPress(
                                    onTap: filteredQueue.isEmpty
                                        ? null
                                        : () => c.playLocalTrack(
                                            filteredQueue.first,
                                            queue: filteredQueue,
                                            index: 0,
                                          ),
                                    semanticLabel: 'Play playlist',
                                    child: Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: filteredQueue.isEmpty
                                            ? p.surfaceElevated
                                            : p.amberAccent,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        Icons.play_arrow_rounded,
                                        color: filteredQueue.isEmpty
                                            ? p.inkMuted
                                            : p.inkOnAccent,
                                        size: 28,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Shuffle play',
                                    icon: Icon(
                                      Icons.shuffle_rounded,
                                      color: p.inkMuted,
                                      size: 23,
                                    ),
                                    onPressed: filteredQueue.isEmpty
                                        ? null
                                        : () {
                                            final shuffled = List<String>.from(
                                              filteredQueue,
                                            )..shuffle();
                                            c.playLocalTrack(
                                              shuffled.first,
                                              queue: shuffled,
                                              index: 0,
                                            );
                                          },
                                  ),
                                  StudioPillButton(
                                    icon: Icons.auto_awesome_rounded,
                                    label:
                                        c.djLoading &&
                                            c.djPendingSeedPlaylist ==
                                                widget.playlistName
                                        ? 'Mixing...'
                                        : 'DJ Mix',
                                    active:
                                        c.isDjActive &&
                                        c.djSeedPlaylist == widget.playlistName,
                                    activeColor: p.amberAccent,
                                    onTap: c.djLoading
                                        ? null
                                        : () => triggerPlaylistDjWithFeedback(
                                            context,
                                            c,
                                            widget.playlistName,
                                          ),
                                  ),
                                  if (sourceUrl != null)
                                    StudioPillButton(
                                      icon: Icons.sync_rounded,
                                      label: _syncing
                                          ? 'Syncing...'
                                          : 'Sync now',
                                      active: _syncing,
                                      activeColor: p.tealOffline,
                                      onTap: _syncing ? null : _syncFromSource,
                                    ),
                                  if (pendingOfflineCount > 0)
                                    StudioPillButton(
                                      icon: Icons.download_for_offline_outlined,
                                      label:
                                          'Download offline ($pendingOfflineCount)',
                                      onTap: c.batchDownload.active
                                          ? null
                                          : () => c.downloadPlaylistOffline(
                                              widget.playlistName,
                                            ),
                                    ),
                                  if (_query.isEmpty)
                                    IconButton(
                                      tooltip: _reordering
                                          ? 'Finish reordering'
                                          : 'Reorder tracks',
                                      icon: Icon(
                                        Icons.drag_indicator_rounded,
                                        color: _reordering
                                            ? p.amberAccent
                                            : p.inkMuted,
                                        size: 21,
                                      ),
                                      onPressed: () => setState(() {
                                        _reordering = !_reordering;
                                        if (_reordering) {
                                          _sort = TrackSortOrder.added;
                                        }
                                      }),
                                    ),
                                  if (!_reordering)
                                    PopupMenuButton<TrackSortOrder>(
                                      tooltip: 'Sort playlist',
                                      icon: Icon(
                                        Icons.sort_rounded,
                                        color: _sort != TrackSortOrder.added
                                            ? p.amberAccent
                                            : p.inkMuted,
                                        size: 21,
                                      ),
                                      onSelected: (v) =>
                                          setState(() => _sort = v),
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: TrackSortOrder.added,
                                          child: Text('Custom order'),
                                        ),
                                        PopupMenuItem(
                                          value: TrackSortOrder.titleAsc,
                                          child: Text('Title (A-Z)'),
                                        ),
                                        PopupMenuItem(
                                          value: TrackSortOrder.artistAsc,
                                          child: Text('Artist (A-Z)'),
                                        ),
                                      ],
                                    ),
                                  if (tracks.length >= 6)
                                    IconButton(
                                      tooltip: 'Filter playlist',
                                      icon: Icon(
                                        _showSearch || _query.isNotEmpty
                                            ? Icons.search_off_rounded
                                            : Icons.search_rounded,
                                        color: _showSearch || _query.isNotEmpty
                                            ? p.amberAccent
                                            : p.inkMuted,
                                        size: 21,
                                      ),
                                      onPressed: () => setState(() {
                                        _showSearch = !_showSearch;
                                        if (!_showSearch) {
                                          _searchCtrl.clear();
                                          _query = '';
                                        } else {
                                          _reordering = false;
                                        }
                                      }),
                                    ),
                                ],
                              ),
                              if (_showSearch) ...[
                                const SizedBox(height: 10),
                                InlineFilterField(
                                  controller: _searchCtrl,
                                  query: _query,
                                  hintText: 'Filter tracks in playlist',
                                  onChanged: (v) => setState(
                                    () => _query = v.trim().toLowerCase(),
                                  ),
                                  onClear: () {
                                    _searchCtrl.clear();
                                    setState(() => _query = '');
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    if (!exists)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: MuseStatusView(
                          icon: Icons.playlist_remove_rounded,
                          title: 'Playlist unavailable',
                          message: 'This playlist was renamed or removed from your library.',
                          actionLabel: 'Go back',
                          onAction: () => Navigator.of(context).maybePop(),
                        ),
                      )
                    else if (tracks.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: MuseStatusView(
                          icon: Icons.music_note_rounded,
                          title: 'This playlist is empty',
                          message: 'Add songs from your offline library or Liked songs to start listening.',
                          actionLabel: 'Add songs',
                          onAction: () => _showAddSongsPicker(context),
                        ),
                      )
                    else if (filteredPairs.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: MuseStatusView(
                          icon: Icons.search_off_rounded,
                          title: 'No matching tracks',
                          message: 'No songs in this playlist match "$_query".',
                          actionLabel: 'Clear filter',
                          onAction: () {
                            _searchCtrl.clear();
                            setState(() {
                              _query = '';
                              _showSearch = false;
                            });
                          },
                        ),
                      )
                    else if (_reordering)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                        sliver: SliverReorderableList(
                          itemCount: tracks.length,
                          onReorderItem: (oldIndex, newIndex) {
                            c.reorderPlaylistTrack(
                              widget.playlistName,
                              oldIndex,
                              newIndex,
                            );
                          },
                          itemBuilder: (ctx, i) {
                            final entry = tracks[i];
                            return Material(
                              key: ValueKey(reorderKeys[i]),
                              color: Colors.transparent,
                              child: TrackListRow(
                                controller: c,
                                entry: entry,
                                index: i + 1,
                                showLikeButton: false,
                                showMoreMenu: false,
                                trailing: ReorderableDragStartListener(
                                  index: i,
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Icon(
                                      Icons.drag_handle_rounded,
                                      color: p.inkMuted,
                                    ),
                                  ),
                                ),
                                onTap: () => c.playLocalTrack(
                                  entry,
                                  queue: tracks,
                                  index: i,
                                ),
                              ),
                            );
                          },
                        ),
                      )
                    else ...[
                      SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        sliver: const SliverToBoxAdapter(
                          child: TrackTableHeader(showAlbum: true),
                        ),
                      ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                        sliver: SliverList.builder(
                          itemCount: filteredPairs.length,
                          itemBuilder: (ctx, i) {
                            final item = filteredPairs[i];
                            return Dismissible(
                              key: ValueKey('${item.path}_${item.origIndex}'),
                              direction: DismissDirection.endToStart,
                              onDismissed: (_) =>
                                  _removeWithUndo(item.origIndex, item.path),
                              background: Container(
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 20),
                                decoration: BoxDecoration(
                                  color: p.danger,
                                  borderRadius: BorderRadius.circular(
                                    MuseRadius.tile,
                                  ),
                                ),
                                child: const Icon(
                                  Icons.remove_circle_outline_rounded,
                                  color: Colors.white,
                                ),
                              ),
                              child: TrackListRow(
                                controller: c,
                                entry: item.path,
                                index: i + 1,
                                showAlbumColumn: true,
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: 'More options',
                                      visualDensity: isWide
                                          ? VisualDensity.compact
                                          : null,
                                      constraints: BoxConstraints(
                                        minWidth: isWide ? 34 : 40,
                                        minHeight: isWide ? 34 : 40,
                                      ),
                                      icon: Icon(
                                        Icons.more_horiz_rounded,
                                        color: p.inkMuted.withValues(
                                          alpha: 0.7,
                                        ),
                                        size: 19,
                                      ),
                                      onPressed: () => showTrackOptionsSheet(
                                        context,
                                        c,
                                        entry: item.path,
                                        onPlay: () => c.playLocalTrack(
                                          item.path,
                                          queue: filteredQueue,
                                          index: i,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Remove from playlist',
                                      visualDensity: isWide
                                          ? VisualDensity.compact
                                          : null,
                                      constraints: BoxConstraints(
                                        minWidth: isWide ? 34 : 40,
                                        minHeight: isWide ? 34 : 40,
                                      ),
                                      icon: Icon(
                                        Icons.close_rounded,
                                        color: p.inkMuted.withValues(
                                          alpha: 0.7,
                                        ),
                                        size: 18,
                                      ),
                                      onPressed: () => _removeWithUndo(
                                        item.origIndex,
                                        item.path,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: () => c.playLocalTrack(
                                  item.path,
                                  queue: filteredQueue,
                                  index: i,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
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
