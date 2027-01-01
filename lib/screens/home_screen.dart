import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/dj_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/onboarding_sheet.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';
import 'import_sync_screen.dart';
import 'liked_songs_screen.dart';
import 'playlist_detail_screen.dart';
import 'settings_screen.dart';

enum _HomeFilter { all, offline, playlists, artists }

class HomeScreen extends StatefulWidget {
  final MuseController controller;
  final void Function(int tabIndex, {bool focusSearch}) onNavigate;

  const HomeScreen({
    super.key,
    required this.controller,
    required this.onNavigate,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  _HomeFilter _filter = _HomeFilter.all;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final p = context.muse;
        final width = MediaQuery.sizeOf(context).width;
        final isCompact = width < 680;
        final isWide = width >= 960;
        final (greeting, wash1) = p.timeOfDayAtmosphere();
        final hPad = isWide ? 24.0 : 16.0;

        final topArtists = controller.topArtists;
        final activeFilter =
            (_filter == _HomeFilter.artists && topArtists.isEmpty)
            ? _HomeFilter.all
            : _filter;
        final mostPlayed = controller.mostPlayedTracks;
        final dailyMixes = controller.dailyMixes;
        final hasOffline = controller.librarySongs.isNotEmpty;
        final likedPreview = controller.likedSongs.take(12).toList();
        final ambientTint = controller.hasTrack ? controller.artPrimary : wash1;

        final showQuickShelf = activeFilter == _HomeFilter.all;
        final showDailyMixes =
            dailyMixes.isNotEmpty && activeFilter == _HomeFilter.all;
        final showArtists =
            topArtists.isNotEmpty &&
            (activeFilter == _HomeFilter.all ||
                activeFilter == _HomeFilter.artists);
        final showRecent =
            controller.recentlyPlayed.isNotEmpty &&
            activeFilter == _HomeFilter.all;
        final showMostPlayed =
            mostPlayed.length >= 2 && activeFilter == _HomeFilter.all;
        final showPlaylistsGrid = activeFilter == _HomeFilter.playlists;
        final showCollection =
            activeFilter == _HomeFilter.all ||
            activeFilter == _HomeFilter.offline;

        final collectionEntries = activeFilter == _HomeFilter.offline
            ? controller.librarySongs.map((f) => f.path).toList()
            : hasOffline
            ? controller.librarySongs.take(10).map((f) => f.path).toList()
            : likedPreview;
        final isOfflineCollection =
            activeFilter == _HomeFilter.offline || hasOffline;

        return Scaffold(
          backgroundColor: p.canvas,
          body: CustomScrollView(
            slivers: [
              // Clean vertical ambient header + studio filter pills
              SliverToBoxAdapter(
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        ambientTint.withValues(alpha: p.isDark ? 0.24 : 0.14),
                        p.canvas,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        hPad,
                        isCompact ? 14 : 22,
                        hPad,
                        14,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (isCompact) ...[
                                const MuseBrandMark(size: 30),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: Text(
                                  greeting,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .displaySmall
                                      ?.copyWith(
                                        fontSize: width < 430
                                            ? 21
                                            : (isCompact ? 24 : 30),
                                      ),
                                ),
                              ),
                              if (controller.hasSleepTimer)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: StudioPillButton(
                                    icon: Icons.bedtime_outlined,
                                    label: controller.sleepEndOfTrack
                                        ? 'End'
                                        : '${controller.sleepMinutesLeft}m',
                                    active: true,
                                    onTap: () => showSleepTimerSheet(
                                      context,
                                      controller,
                                    ),
                                  ),
                                ),
                              IconButton(
                                tooltip: 'Muse Pulse stats',
                                visualDensity: VisualDensity.compact,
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
                                icon: Icon(
                                  Icons.insights_rounded,
                                  color: p.inkMuted,
                                  size: 20,
                                ),
                                onPressed: () => showListeningPulseSheet(
                                  context,
                                  controller,
                                ),
                              ),
                              if (isCompact) ...[
                                IconButton(
                                  tooltip: 'Import & Sync',
                                  visualDensity: VisualDensity.compact,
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
                                  icon: Icon(
                                    Icons.sync_rounded,
                                    color: p.tealOffline,
                                    size: 21,
                                  ),
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => ImportSyncScreen(
                                        controller: controller,
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Studio Settings',
                                  visualDensity: VisualDensity.compact,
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
                                  icon: Icon(
                                    Icons.settings_outlined,
                                    color: p.inkMuted,
                                    size: 20,
                                  ),
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => SettingsScreen(
                                        controller: controller,
                                      ),
                                    ),
                                  ),
                                ),
                                ThemeToggleButton(
                                  controller: controller,
                                  iconSize: 20,
                                  compact: true,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 14),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                StudioPillButton(
                                  label: 'All',
                                  active: activeFilter == _HomeFilter.all,
                                  onTap: () =>
                                      setState(() => _filter = _HomeFilter.all),
                                ),
                                const SizedBox(width: 8),
                                StudioPillButton(
                                  label: 'Offline',
                                  active: activeFilter == _HomeFilter.offline,
                                  activeColor: p.tealOffline,
                                  onTap: () => setState(
                                    () => _filter = _HomeFilter.offline,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                StudioPillButton(
                                  label: 'Playlists',
                                  active: activeFilter == _HomeFilter.playlists,
                                  onTap: () => setState(
                                    () => _filter = _HomeFilter.playlists,
                                  ),
                                ),
                                if (topArtists.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  StudioPillButton(
                                    label: 'Artists',
                                    active: activeFilter == _HomeFilter.artists,
                                    onTap: () => setState(
                                      () => _filter = _HomeFilter.artists,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Muse DJ Hero Card (personal on-device session host)
              if (showQuickShelf)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                  sliver: SliverToBoxAdapter(
                    child: _MuseDjBanner(controller: controller),
                  ),
                ),

              // 10-second Day-1 Taste Onboarding prompt for brand-new empty libraries
              if (showQuickShelf && controller.showDayOneOnboarding)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                  sliver: SliverToBoxAdapter(
                    child: _DayOneOnboardingCard(controller: controller),
                  ),
                ),

              // Compact flush-art Quick-Access Grid (Liked, Playlists, Offline Library)
              if (showQuickShelf)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 24),
                  sliver: SliverToBoxAdapter(
                    child: LayoutBuilder(
                      builder: (ctx, box) {
                        final cols = box.maxWidth >= 700 ? 3 : 2;
                        final cards = <Widget>[
                          _QuickAccessTile(
                            leading: const LikedHeartIconBox(
                              size: 56,
                              radius: 0,
                              iconSize: 24,
                            ),
                            title: 'Liked songs',
                            subtitle: '${controller.likedSongs.length} tracks',
                            onTap: () => Navigator.of(ctx).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    LikedSongsScreen(controller: controller),
                              ),
                            ),
                            onQuickPlay: controller.likedSongs.isNotEmpty
                                ? () => controller.playLikedAll()
                                : null,
                          ),
                          for (final pl in controller.playlists.take(5))
                            _QuickAccessTile(
                              leading: PlaylistMosaic(
                                name: pl,
                                trackPaths: controller.tracksForPlaylist(pl),
                                controller: controller,
                                size: 56,
                                radius: 0,
                              ),
                              title: pl,
                              subtitle:
                                  '${controller.tracksForPlaylist(pl).length} tracks',
                              onTap: () => Navigator.of(ctx).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => PlaylistDetailScreen(
                                    controller: controller,
                                    playlistName: pl,
                                  ),
                                ),
                              ),
                              onQuickPlay:
                                  controller.tracksForPlaylist(pl).isNotEmpty
                                  ? () {
                                      final tr = controller.tracksForPlaylist(
                                        pl,
                                      );
                                      controller.playLocalTrack(
                                        tr.first,
                                        queue: tr,
                                        index: 0,
                                      );
                                    }
                                  : null,
                            ),
                          _QuickAccessTile(
                            leading: Container(
                              width: 56,
                              height: 56,
                              color: p.tealOffline.withValues(
                                alpha: p.isDark ? 0.22 : 0.14,
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.library_music_rounded,
                                color: p.tealOffline,
                                size: 24,
                              ),
                            ),
                            title: 'Offline library',
                            subtitle: '${controller.librarySongs.length} local',
                            onTap: () => widget.onNavigate(2),
                            onQuickPlay: controller.librarySongs.isNotEmpty
                                ? () {
                                    final paths = controller.librarySongs
                                        .map((f) => f.path)
                                        .toList();
                                    controller.playLocalTrack(
                                      paths.first,
                                      queue: paths,
                                      index: 0,
                                    );
                                  }
                                : null,
                          ),
                          if (controller.playlists.length < 2)
                            _QuickAccessTile(
                              leading: Container(
                                width: 56,
                                height: 56,
                                color: p.amberAccent.withValues(
                                  alpha: p.isDark ? 0.20 : 0.14,
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.explore_rounded,
                                  color: p.amberAccent,
                                  size: 24,
                                ),
                              ),
                              title: 'Browse moods',
                              subtitle: 'Discover music',
                              onTap: () => widget.onNavigate(1),
                            ),
                        ];

                        final visible = cards.take(6).toList();
                        final rows = <Widget>[];
                        for (int i = 0; i < visible.length; i += cols) {
                          final slice = visible.sublist(
                            i,
                            (i + cols).clamp(0, visible.length),
                          );
                          rows.add(
                            Row(
                              children: [
                                for (int j = 0; j < cols; j++) ...[
                                  Expanded(
                                    child: j < slice.length
                                        ? slice[j]
                                        : const SizedBox.shrink(),
                                  ),
                                  if (j < cols - 1) const SizedBox(width: 8),
                                ],
                              ],
                            ),
                          );
                          if (i + cols < visible.length) {
                            rows.add(const SizedBox(height: 8));
                          }
                        }
                        return Column(children: rows);
                      },
                    ),
                  ),
                ),

              // Made for you (Auto-generated local Daily Mixes)
              if (showDailyMixes)
                SliverToBoxAdapter(
                  child: _DailyMixesRail(
                    mixes: dailyMixes,
                    controller: controller,
                    hPad: hPad,
                  ),
                ),

              // Jump back in (recently played album cards with hover play button)
              if (showRecent)
                SliverToBoxAdapter(
                  child: _HorizontalTrackRail(
                    title: 'Jump back in',
                    tracks: controller.recentlyPlayed.take(12).toList(),
                    controller: controller,
                    hPad: hPad,
                  ),
                ),

              // Your Top Artists (circular artwork avatars derived from real collection)
              if (showArtists)
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        child: Text(
                          'Your artists',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height:
                            146 +
                            (MediaQuery.textScalerOf(context)
                                        .scale(1.0)
                                        .clamp(1.0, 1.6) -
                                    1.0) *
                                48,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.symmetric(horizontal: hPad),
                          itemCount: topArtists.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 16),
                          itemBuilder: (ctx, i) {
                            final item = topArtists[i];
                            final (c1, c2) = p.sleeveColorsFor(item.artist);
                            final trimmedArtist = item.artist.trim();
                            final initial = trimmedArtist.isEmpty
                                ? '?'
                                : trimmedArtist.substring(0, 1).toUpperCase();
                            final cachedArt = item.tracks
                                .map(controller.cachedArtPathFor)
                                .firstWhere(
                                  (e) => e != null,
                                  orElse: () => null,
                                );
                            return ScaleOnPress(
                              onTap: () => showArtistMixSheet(
                                ctx,
                                controller,
                                artist: item.artist,
                                tracks: item.tracks,
                              ),
                              semanticLabel:
                                  '${item.artist}, ${item.tracks.length} tracks',
                              child: SizedBox(
                                width: 100,
                                child: Column(
                                  children: [
                                    Container(
                                      width: 92,
                                      height: 92,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: LinearGradient(
                                          begin: Alignment.topLeft,
                                          end: Alignment.bottomRight,
                                          colors: [c1, c2],
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: p.isDark ? 0.30 : 0.10,
                                            ),
                                            blurRadius: 12,
                                            offset: const Offset(0, 4),
                                          ),
                                        ],
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      alignment: Alignment.center,
                                      child: cachedArt != null
                                          ? ArtworkTile(
                                              cachedArtPath: cachedArt,
                                              size: 92,
                                              radius: 46,
                                            )
                                          : Text(
                                              initial,
                                              style: const TextStyle(
                                                fontFamily: MuseFonts.display,
                                                color: Colors.white,
                                                fontSize: 30,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      item.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: p.ink,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      '${item.tracks.length} ${item.tracks.length == 1 ? 'track' : 'tracks'}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(ctx).textTheme.labelSmall
                                          ?.copyWith(fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 22),
                    ],
                  ),
                ),

              // Most Played (real play counts only)
              if (showMostPlayed)
                SliverToBoxAdapter(
                  child: _HorizontalTrackRail(
                    title: 'Most played',
                    tracks: mostPlayed,
                    controller: controller,
                    hPad: hPad,
                  ),
                ),

              // Playlists filter full view (all custom playlists + empty state)
              if (showPlaylistsGrid)
                if (controller.playlists.isEmpty)
                  SliverToBoxAdapter(
                    child: MuseStatusView(
                      icon: Icons.queue_music_rounded,
                      title: 'No custom playlists yet',
                      message: 'Create a playlist or import from a CSV file or public playlist link.',
                      actionLabel: 'Import playlists',
                      onAction: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              ImportSyncScreen(controller: controller),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: isWide ? 240 : 210,
                        mainAxisExtent:
                            64 +
                            (MediaQuery.textScalerOf(context)
                                        .scale(1.0)
                                        .clamp(1.0, 1.6) -
                                    1.0) *
                                20,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                      ),
                      delegate: SliverChildBuilderDelegate((ctx, i) {
                        final pl = controller.playlists[i];
                        final tracks = controller.tracksForPlaylist(pl);
                        return _QuickAccessTile(
                          leading: PlaylistMosaic(
                            name: pl,
                            trackPaths: tracks,
                            controller: controller,
                            size: 56,
                            radius: 0,
                          ),
                          title: pl,
                          subtitle: '${tracks.length} tracks',
                          onTap: () => Navigator.of(ctx).push(
                            MaterialPageRoute<void>(
                              builder: (_) => PlaylistDetailScreen(
                                controller: controller,
                                playlistName: pl,
                              ),
                            ),
                          ),
                          onQuickPlay: tracks.isNotEmpty
                              ? () => controller.playLocalTrack(
                                  tracks.first,
                                  queue: tracks,
                                  index: 0,
                                )
                              : null,
                        );
                      }, childCount: controller.playlists.length),
                    ),
                  ),

              // Main Collection Track Table (Offline or Liked preview)
              if (showCollection) ...[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
                  sliver: SliverToBoxAdapter(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            activeFilter == _HomeFilter.offline || hasOffline
                                ? 'Offline library'
                                : likedPreview.isNotEmpty
                                ? 'Liked songs'
                                : 'Your library',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        if (hasOffline)
                          TextButton(
                            onPressed: () => widget.onNavigate(2),
                            child: const Text('See all'),
                          )
                        else if (activeFilter != _HomeFilter.offline &&
                            likedPreview.isNotEmpty)
                          TextButton(
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    LikedSongsScreen(controller: controller),
                              ),
                            ),
                            child: const Text('Open all'),
                          ),
                      ],
                    ),
                  ),
                ),
                if (controller.libraryLoading && collectionEntries.isEmpty)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(36),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  )
                else if (collectionEntries.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                      child: MuseStatusView(
                        icon: Icons.download_for_offline_outlined,
                        title: activeFilter == _HomeFilter.offline
                            ? 'No offline downloads yet'
                            : 'Build your music library',
                        message: activeFilter == _HomeFilter.offline
                            ? 'Tap Download on any song or playlist to play without internet.'
                            : 'Search for any song, scan local folders, or import playlists via CSV or public link.',
                        actionLabel: 'Search songs',
                        onAction: () => widget.onNavigate(1, focusSearch: true),
                        iconColor: p.tealOffline,
                      ),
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
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                    sliver: SliverList.builder(
                      itemCount: collectionEntries.length,
                      itemBuilder: (ctx, i) {
                        final entry = collectionEntries[i];
                        return TrackListRow(
                          controller: controller,
                          entry: entry,
                          index: i + 1,
                          showAlbumColumn: true,
                          onTap: () {
                            final queue = isOfflineCollection
                                ? controller.librarySongs
                                      .map((f) => f.path)
                                      .toList()
                                : controller.likedSongs.toList();
                            controller.playLocalTrack(
                              entry,
                              queue: queue,
                              index: i,
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }
}

class _MuseDjBanner extends StatelessWidget {
  final MuseController controller;

  const _MuseDjBanner({required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final djSet = controller.currentDjSet;
    final isActive = controller.isDjActive && djSet != null;
    final loading = controller.djLoading;
    final feedback = controller.currentDjFeedback;

    return LayoutBuilder(
      builder: (ctx, box) {
        final narrow = box.maxWidth < 460;
        final bgStart = Color.lerp(
          p.surface,
          p.amberAccent,
          p.isDark ? 0.13 : 0.08,
        )!;
        final bgEnd = Color.lerp(
          p.surfaceElevated,
          p.coralLiked,
          p.isDark ? 0.10 : 0.05,
        )!;

        final actionBtn = FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size(44, 38),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
          onPressed: loading
              ? null
              : () => triggerMuseDjWithFeedback(
                  ctx,
                  controller,
                  startFresh: !isActive,
                ),
          icon: loading
              ? SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.amberAccent,
                  ),
                )
              : Icon(
                  isActive
                      ? Icons.auto_awesome_rounded
                      : Icons.play_arrow_rounded,
                  size: 18,
                ),
          label: Text(
            loading ? 'Mixing...' : (isActive ? 'Switch vibe' : 'Start DJ'),
          ),
        );

        return Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(MuseRadius.card),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => showMuseDjSheet(ctx, controller),
            borderRadius: BorderRadius.circular(MuseRadius.card),
            child: Ink(
              padding: EdgeInsets.symmetric(
                horizontal: narrow ? 14 : 16,
                vertical: 13,
              ),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [bgStart, bgEnd],
                ),
                borderRadius: BorderRadius.circular(MuseRadius.card),
                border: Border.all(
                  color: isActive
                      ? p.amberAccent.withValues(alpha: 0.45)
                      : p.border,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      DjAvatarRing(
                        persona: controller.djPersona,
                        size: 52,
                        isLive: isActive,
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isActive
                                  ? '${controller.djPersona.displayName.toUpperCase()} LIVE · SET #${controller.djSetNumber}'
                                  : '${controller.djPersona.displayName.toUpperCase()} · MUSE DJ',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.amberAccent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.85,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isActive ? djSet.title : 'Personal Studio DJ',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.titleMedium
                                  ?.copyWith(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              isActive
                                  ? (controller.currentDjTrackReason != null
                                        ? '${controller.currentDjTrackReason} · ${djSet.commentary}'
                                        : djSet.commentary)
                                  : controller.djPersona.bio,
                              maxLines: narrow ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      if (!narrow) ...[
                        if (isActive && box.maxWidth >= 560) ...[
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'More like this',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              feedback == true
                                  ? Icons.thumb_up_alt_rounded
                                  : Icons.thumb_up_alt_outlined,
                              size: 18,
                              color: p.tealOffline,
                            ),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              controller.giveDjFeedback(positive: true).then((
                                msg,
                              ) {
                                if (ctx.mounted) showMuseSnackBar(ctx, msg);
                              });
                            },
                          ),
                          IconButton(
                            tooltip: 'Less like this',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              feedback == false
                                  ? Icons.thumb_down_alt_rounded
                                  : Icons.thumb_down_alt_outlined,
                              size: 18,
                              color: feedback == false
                                  ? p.coralLiked
                                  : p.inkMuted,
                            ),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              controller.giveDjFeedback(positive: false).then((
                                msg,
                              ) {
                                if (ctx.mounted) showMuseSnackBar(ctx, msg);
                              });
                            },
                          ),
                        ],
                        const SizedBox(width: 8),
                        actionBtn,
                      ],
                    ],
                  ),
                  if (narrow) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        actionBtn,
                        if (isActive && controller.hasTrack) ...[
                          StudioPillButton(
                            icon: feedback == true
                                ? Icons.thumb_up_alt_rounded
                                : Icons.thumb_up_alt_outlined,
                            label: feedback == true ? 'Liked' : 'More',
                            active: feedback == true,
                            activeColor: p.tealOffline,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            onTap: () {
                              HapticFeedback.lightImpact();
                              controller.giveDjFeedback(positive: true).then((
                                msg,
                              ) {
                                if (ctx.mounted) showMuseSnackBar(ctx, msg);
                              });
                            },
                          ),
                          StudioPillButton(
                            icon: feedback == false
                                ? Icons.thumb_down_alt_rounded
                                : Icons.thumb_down_alt_outlined,
                            label: 'Less',
                            active: feedback == false,
                            activeColor: p.coralLiked,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            onTap: () {
                              HapticFeedback.lightImpact();
                              controller.giveDjFeedback(positive: false).then((
                                msg,
                              ) {
                                if (ctx.mounted) showMuseSnackBar(ctx, msg);
                              });
                            },
                          ),
                        ],
                        TextButton(
                          onPressed: () => showMuseDjSheet(ctx, controller),
                          child: const Text('Pick vibe'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DailyMixesRail extends StatelessWidget {
  final List<DailyMix> mixes;
  final MuseController controller;
  final double hPad;

  const _DailyMixesRail({
    required this.mixes,
    required this.controller,
    required this.hPad,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          child: Text(
            'Curated mixes',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height:
              206 +
              (MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.6) -
                      1.0) *
                  48,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: mixes.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (ctx, i) {
              final mix = mixes[i];
              return ScaleOnPress(
                onTap: () => controller.playLocalTrack(
                  mix.tracks.first,
                  queue: mix.tracks,
                  index: 0,
                ),
                semanticLabel: 'Play ${mix.title}',
                child: SizedBox(
                  width: 152,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Stack(
                          children: [
                            PlaylistMosaic(
                              name: mix.seedTag,
                              trackPaths: mix.tracks,
                              controller: controller,
                              size: 136,
                              radius: 8,
                            ),
                            Positioned(
                              left: 8,
                              top: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.72),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: const Text(
                                  'MIX',
                                  style: TextStyle(
                                    color: Color(0xFFF5B73B),
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.8,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          mix.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.ink,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          mix.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(ctx).textTheme.bodySmall
                              ?.copyWith(fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 22),
      ],
    );
  }
}

class _HorizontalTrackRail extends StatelessWidget {
  final String title;
  final List<String> tracks;
  final MuseController controller;
  final double hPad;

  const _HorizontalTrackRail({
    required this.title,
    required this.tracks,
    required this.controller,
    required this.hPad,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          child: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height:
              206 +
              (MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.6) -
                      1.0) *
                  48,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: tracks.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (ctx, i) => _AlbumCardItem(
              controller: controller,
              entry: tracks[i],
              onTap: () =>
                  controller.playLocalTrack(tracks[i], queue: tracks, index: i),
            ),
          ),
        ),
        const SizedBox(height: 22),
      ],
    );
  }
}

class _AlbumCardItem extends StatefulWidget {
  final MuseController controller;
  final String entry;
  final VoidCallback onTap;

  const _AlbumCardItem({
    required this.controller,
    required this.entry,
    required this.onTap,
  });

  @override
  State<_AlbumCardItem> createState() => _AlbumCardItemState();
}

class _AlbumCardItemState extends State<_AlbumCardItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final animDur = reduce ? Duration.zero : MuseMotion.fast;
    final c = widget.controller;
    final entry = widget.entry;
    final isStream = entry.startsWith('TITLE:') || isTempStreamCachePath(entry);
    final parsed = splitTrackArtistTitle(entry);
    final isCurrent =
        c.nowPlayingPath == entry ||
        (isStream && c.nowPlayingTitle == songDisplayName(entry));

    void handleTap() {
      if (isCurrent) {
        c.togglePlayPause();
      } else {
        widget.onTap();
      }
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: ScaleOnPress(
        onTap: handleTap,
        semanticLabel: isCurrent && c.isPlaying
            ? 'Pause ${parsed.title}'
            : 'Play ${parsed.title}',
        child: AnimatedContainer(
          duration: animDur,
          curve: MuseMotion.easeOut,
          width: 152,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: _hovered ? p.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(MuseRadius.pane),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  ArtworkTile(
                    cachedArtPath: c.cachedArtPathFor(entry),
                    size: 136,
                    radius: 8,
                    highlightActive: isCurrent,
                    isPlaying: isCurrent && c.isPlaying,
                  ),
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: AnimatedOpacity(
                      opacity: _hovered || isCurrent ? 1.0 : 0.0,
                      duration: animDur,
                      child: AnimatedSlide(
                        offset: _hovered || isCurrent
                            ? Offset.zero
                            : const Offset(0, 0.2),
                        duration: animDur,
                        curve: MuseMotion.easeOut,
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: p.amberAccent,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.36),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Icon(
                            isCurrent && c.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: p.inkOnAccent,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                parsed.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isCurrent ? p.amberAccent : p.ink,
                  fontSize: 13.5,
                  fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
              if (parsed.artist.isNotEmpty)
                Text(
                  parsed.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontSize: 11.5),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickAccessTile extends StatefulWidget {
  final Widget leading;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onQuickPlay;

  const _QuickAccessTile({
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onQuickPlay,
  });

  @override
  State<_QuickAccessTile> createState() => _QuickAccessTileState();
}

class _QuickAccessTileState extends State<_QuickAccessTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final animDur = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : MuseMotion.fast;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered ? p.surfaceElevated : p.surface,
        borderRadius: BorderRadius.circular(MuseRadius.tile),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Stack(
              children: [
                Row(
                  children: [
                    widget.leading,
                    const SizedBox(width: 11),
                    Expanded(
                      child: AnimatedPadding(
                        duration: animDur,
                        curve: MuseMotion.easeOut,
                        padding: EdgeInsets.only(
                          top: 4,
                          bottom: 4,
                          right: (widget.onQuickPlay != null && _hovered)
                              ? 46
                              : 10,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontSize: 13.5),
                            ),
                            Text(
                              widget.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (widget.onQuickPlay != null)
                  Positioned(
                    right: 8,
                    top: 11,
                    child: IgnorePointer(
                      ignoring: !_hovered,
                      child: AnimatedOpacity(
                        opacity: _hovered ? 1.0 : 0.0,
                        duration: animDur,
                        child: ScaleOnPress(
                          onTap: widget.onQuickPlay,
                          semanticLabel: 'Play ${widget.title}',
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: p.amberAccent,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.36),
                                  blurRadius: 10,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              color: p.inkOnAccent,
                              size: 20,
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
      ),
    );
  }
}

class _DayOneOnboardingCard extends StatelessWidget {
  final MuseController controller;

  const _DayOneOnboardingCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(MuseRadius.card),
        border: Border.all(color: p.tealOffline.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_fix_high_rounded, size: 18, color: p.tealOffline),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Tune your studio in 10 seconds',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Dismiss setup card',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, size: 18, color: p.inkMuted),
                onPressed: controller.dismissOnboarding,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Pick a few genres or artists so Muse DJ starts playing music you love right away, or import your existing playlists.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => showTasteOnboardingSheet(context, controller),
                icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                label: const Text('Pick taste'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ImportSyncScreen(controller: controller),
                  ),
                ),
                icon: const Icon(Icons.sync_rounded, size: 17),
                label: const Text('Import playlists'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
