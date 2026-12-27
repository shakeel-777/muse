import 'package:flutter/material.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/desktop_player_dock.dart';
import '../widgets/mini_player.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';

enum _LikedFilter { all, offline, stream }

class LikedSongsScreen extends StatefulWidget {
  final MuseController controller;

  const LikedSongsScreen({super.key, required this.controller});

  @override
  State<LikedSongsScreen> createState() => _LikedSongsScreenState();
}

class _LikedSongsScreenState extends State<LikedSongsScreen> {
  _LikedFilter _filter = _LikedFilter.all;
  TrackSortOrder _sort = TrackSortOrder.added;
  final TextEditingController _searchCtrl = TextEditingController();
  bool _showSearch = false;
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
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
        final all = c.likedSongs.toList();
        final pendingOfflineCount = all
            .where(
              (item) =>
                  item.startsWith('TITLE:') || isTempStreamCachePath(item),
            )
            .length;
        final filtered = sortTrackEntries(
          all.where((item) {
            final isStream =
                item.startsWith('TITLE:') || isTempStreamCachePath(item);
            if (_filter == _LikedFilter.offline && isStream) return false;
            if (_filter == _LikedFilter.stream && !isStream) return false;
            if (_query.isNotEmpty &&
                !songDisplayName(item).toLowerCase().contains(_query)) {
              return false;
            }
            return true;
          }).toList(),
          _sort,
        );
        final totalDurText = formatTotalDuration(c.totalDurationFor(all));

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
                              bottom: 16,
                            ),
                            title: AnimatedOpacity(
                              opacity: collapsed ? 1.0 : 0.0,
                              duration: MuseMotion.fast,
                              child: const Text('Liked songs'),
                            ),
                            background: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    p.coralLiked.withValues(
                                      alpha: p.isDark ? 0.34 : 0.20,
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
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            14,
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
                                        child: LikedHeartIconBox(
                                          size: isWide ? 132 : 104,
                                          radius: 14,
                                          iconSize: isWide ? 56 : 44,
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
                                              'Liked songs',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .displaySmall
                                                  ?.copyWith(
                                                    fontSize: isWide ? 36 : 26,
                                                  ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              [
                                                '${all.length} songs',
                                                if (totalDurText.isNotEmpty)
                                                  totalDurText,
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
                    if (all.isNotEmpty)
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
                                    onTap: filtered.isEmpty
                                        ? null
                                        : () => c.playLocalTrack(
                                            filtered.first,
                                            queue: filtered,
                                            index: 0,
                                          ),
                                    semanticLabel: 'Play liked songs',
                                    child: Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: filtered.isEmpty
                                            ? p.surfaceElevated
                                            : p.amberAccent,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        Icons.play_arrow_rounded,
                                        color: filtered.isEmpty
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
                                    onPressed: filtered.isEmpty
                                        ? null
                                        : () {
                                            final shuffled = List<String>.from(
                                              filtered,
                                            )..shuffle();
                                            c.playLocalTrack(
                                              shuffled.first,
                                              queue: shuffled,
                                              index: 0,
                                            );
                                          },
                                  ),
                                  if (pendingOfflineCount > 0)
                                    StudioPillButton(
                                      icon: Icons.download_for_offline_outlined,
                                      label:
                                          'Download offline ($pendingOfflineCount)',
                                      onTap: c.batchDownload.active
                                          ? null
                                          : () => c.downloadLikedOffline(),
                                    ),
                                  PopupMenuButton<TrackSortOrder>(
                                    tooltip: 'Sort tracks',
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
                                        child: Text('Date added'),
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
                                  IconButton(
                                    tooltip: 'Filter liked songs',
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
                                  hintText: 'Filter liked songs or artists',
                                  onChanged: (v) => setState(
                                    () => _query = v.trim().toLowerCase(),
                                  ),
                                  onClear: () {
                                    _searchCtrl.clear();
                                    setState(() => _query = '');
                                  },
                                ),
                              ],
                              const SizedBox(height: 10),
                              SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: [
                                    StudioPillButton(
                                      label: 'All',
                                      active: _filter == _LikedFilter.all,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 5,
                                      ),
                                      onTap: () => setState(
                                        () => _filter = _LikedFilter.all,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    StudioPillButton(
                                      label: 'Offline',
                                      active: _filter == _LikedFilter.offline,
                                      activeColor: p.tealOffline,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 5,
                                      ),
                                      onTap: () => setState(
                                        () => _filter = _LikedFilter.offline,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    StudioPillButton(
                                      label: 'Streaming',
                                      active: _filter == _LikedFilter.stream,
                                      activeColor: p.cobaltStream,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 5,
                                      ),
                                      onTap: () => setState(
                                        () => _filter = _LikedFilter.stream,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (all.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: MuseStatusView(
                          icon: Icons.favorite_border_rounded,
                          title: 'No liked songs yet',
                          message: 'Tap the heart icon on any track in your library or Now Playing to save it here.',
                          iconColor: p.coralLiked,
                        ),
                      )
                    else if (filtered.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: MuseStatusView(
                          icon: Icons.filter_list_off_rounded,
                          title: 'No matching liked songs',
                          message:
                              'Clear your filter or switch back to All tracks.',
                          actionLabel: 'Reset filters',
                          onAction: () {
                            _searchCtrl.clear();
                            setState(() {
                              _filter = _LikedFilter.all;
                              _query = '';
                              _showSearch = false;
                            });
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
                          itemCount: filtered.length,
                          itemBuilder: (ctx, i) {
                            final item = filtered[i];
                            return TrackListRow(
                              controller: c,
                              entry: item,
                              index: i + 1,
                              showAlbumColumn: true,
                              onTap: () => c.playLocalTrack(
                                item,
                                queue: filtered,
                                index: i,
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
