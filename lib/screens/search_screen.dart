import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../services/import_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';
import 'import_sync_screen.dart';

class _MoodTile {
  final String title;
  final String query;
  final IconData icon;
  final Color color;

  const _MoodTile({
    required this.title,
    required this.query,
    required this.icon,
    required this.color,
  });
}

const _browseMoods = [
  _MoodTile(
    title: 'Late Night',
    query: 'late night chill r&b vibes',
    icon: Icons.nights_stay_outlined,
    color: Color(0xFF2B468B),
  ),
  _MoodTile(
    title: 'Focus & Lo-Fi',
    query: 'lofi beats study instrumental',
    icon: Icons.headphones_outlined,
    color: Color(0xFF1B5E58),
  ),
  _MoodTile(
    title: 'Workout',
    query: 'high energy workout hip hop',
    icon: Icons.bolt_rounded,
    color: Color(0xFF8C3B2B),
  ),
  _MoodTile(
    title: 'Chill Acoustic',
    query: 'acoustic indie chill songs',
    icon: Icons.music_note_outlined,
    color: Color(0xFF365535),
  ),
  _MoodTile(
    title: 'Indie & Alt',
    query: 'indie alternative hits',
    icon: Icons.album_outlined,
    color: Color(0xFF7D2E4B),
  ),
  _MoodTile(
    title: 'Throwbacks',
    query: '2000s classic r&b pop hits',
    icon: Icons.history_rounded,
    color: Color(0xFF8A5D18),
  ),
];

class SearchScreen extends StatefulWidget {
  final MuseController controller;
  final FocusNode? searchFocusNode;
  final ValueNotifier<String?>? externalQuery;

  const SearchScreen({
    super.key,
    required this.controller,
    this.searchFocusNode,
    this.externalQuery,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctrl = TextEditingController();
  List<Video> _results = [];
  List<String> _history = [];
  bool _loading = false;
  String? _error;
  Timer? _debounce;
  int _searchGen = 0;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    widget.externalQuery?.addListener(_onExternalQuery);
  }

  @override
  void dispose() {
    widget.externalQuery?.removeListener(_onExternalQuery);
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _setQueryText(String text) {
    _ctrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _onExternalQuery() {
    final q = widget.externalQuery?.value?.trim();
    if (q == null || q.isEmpty || !mounted) return;
    _setQueryText(q);
    setState(() {});
    _search(q);
    widget.externalQuery?.value = null;
  }

  Future<void> _loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() => _history = prefs.getStringList('search_history') ?? []);
    } catch (_) {}
  }

  Future<void> _saveHistory(String q) async {
    _history.remove(q);
    _history.insert(0, q);
    if (_history.length > 15) _history = _history.sublist(0, 15);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('search_history', _history);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  void _onChanged(String q) {
    setState(() {});
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty ||
        ImportService.isSpotifyUrl(trimmed) ||
        ImportService.isYouTubePlaylistUrl(trimmed)) {
      _searchGen++;
      setState(() {
        _results = [];
        _error = null;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 550), () => _search(q));
  }

  Future<void> _search(String q) async {
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty ||
        ImportService.isSpotifyUrl(trimmed) ||
        ImportService.isYouTubePlaylistUrl(trimmed)) {
      _searchGen++;
      if (mounted) {
        setState(() {
          _results = [];
          _error = null;
          _loading = false;
        });
      }
      return;
    }

    final gen = ++_searchGen;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final results = await YouTubeService.searchMusic(trimmed);
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = results;
        _loading = false;
      });
      _saveHistory(trimmed);
    } catch (_) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _loading = false;
        _error =
            'Search could not reach YouTube. Check your connection and retry.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 900;
    final hPad = isWide ? 24.0 : 16.0;

    return Scaffold(
      backgroundColor: p.canvas,
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    hPad,
                    isWide ? 22 : 14,
                    hPad,
                    12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Search',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _ctrl,
                        focusNode: widget.searchFocusNode,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText:
                              'Songs, artists, or paste a public playlist link',
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            color: p.inkMuted,
                          ),
                          suffixIcon: _ctrl.text.isNotEmpty
                              ? IconButton(
                                  tooltip: 'Clear search',
                                  icon: Icon(
                                    Icons.close_rounded,
                                    color: p.inkMuted,
                                  ),
                                  onPressed: () {
                                    _ctrl.clear();
                                    _onChanged('');
                                  },
                                )
                              : null,
                        ),
                        onChanged: _onChanged,
                        onSubmitted: _search,
                      ),
                    ],
                  ),
                ),
                if (_loading && _results.isNotEmpty)
                  LinearProgressIndicator(
                    minHeight: 2,
                    color: p.amberAccent,
                    backgroundColor: Colors.transparent,
                  ),
                Expanded(
                  child: _ctrl.text.trim().isEmpty
                      ? _buildDiscoverHub(hPad)
                      : _buildResults(hPad),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDiscoverHub(double hPad) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final p = context.muse;
        final artists = widget.controller.topArtists.take(10).toList();

        return ListView(
          padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 28),
          children: [
            if (_history.isNotEmpty) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Recent searches',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  TextButton(
                    onPressed: () async {
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.remove('search_history');
                      if (mounted) setState(() => _history = []);
                    },
                    child: const Text('Clear'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (int i = 0; i < _history.length; i++)
                    InputChip(
                      avatar: Icon(
                        Icons.history_rounded,
                        size: 15,
                        color: p.inkMuted,
                      ),
                      label: Text(_history[i]),
                      backgroundColor: p.surface,
                      side: BorderSide.none,
                      onPressed: () {
                        final q = _history[i];
                        _setQueryText(q);
                        setState(() {});
                        _search(q);
                      },
                      onDeleted: () async {
                        if (i < 0 || i >= _history.length) return;
                        setState(() => _history.removeAt(i));
                        final snapshot = List<String>.from(_history);
                        try {
                          final prefs = await SharedPreferences.getInstance();
                          await prefs.setStringList('search_history', snapshot);
                        } catch (_) {}
                      },
                    ),
                ],
              ),
              const SizedBox(height: 22),
            ],
            Text(
              'Browse by mood',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (ctx, box) {
                final cols = box.maxWidth >= 640 ? 3 : 2;
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _browseMoods.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisExtent: 78,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemBuilder: (_, i) {
                    final m = _browseMoods[i];
                    return ScaleOnPress(
                      onTap: () {
                        _setQueryText(m.query);
                        setState(() {});
                        _search(m.query);
                      },
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              m.color,
                              Color.lerp(m.color, Colors.black, 0.35)!,
                            ],
                          ),
                          borderRadius: BorderRadius.circular(MuseRadius.pane),
                        ),
                        child: Stack(
                          children: [
                            Align(
                              alignment: Alignment.topLeft,
                              child: Text(
                                m.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: MuseFonts.display,
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.bottomRight,
                              child: Icon(
                                m.icon,
                                color: Colors.white.withValues(alpha: 0.32),
                                size: 28,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
            if (artists.isNotEmpty) ...[
              const SizedBox(height: 24),
              Text(
                'Quick search your artists',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final a in artists)
                    StudioPillButton(
                      label: a.artist,
                      onTap: () {
                        _setQueryText(a.artist);
                        setState(() {});
                        _search(a.artist);
                      },
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildSearchSkeletons(double hPad) {
    return TrackListSkeleton(
      padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 24),
      itemCount: 8,
      artSize: 46,
      artRadius: 6,
    );
  }

  Widget _buildResults(double hPad) {
    final p = context.muse;
    final rawText = _ctrl.text.trim();
    final isImportLink =
        ImportService.isSpotifyUrl(rawText) ||
        ImportService.isYouTubePlaylistUrl(rawText);

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final localMatches = widget.controller.searchLocalCollection(rawText);
        final localQueue = localMatches.map((m) => m.entry).toList();

        if (!isImportLink &&
            localMatches.isEmpty &&
            _loading &&
            _results.isEmpty) {
          return _buildSearchSkeletons(hPad);
        }
        if (!isImportLink && localMatches.isEmpty && _error != null) {
          return MuseStatusView(
            icon: Icons.wifi_off_rounded,
            title: 'Search unavailable',
            message: _error!,
            actionLabel: 'Retry search',
            onAction: () => _search(_ctrl.text),
            iconColor: p.cobaltStream,
          );
        }
        if (!isImportLink &&
            localMatches.isEmpty &&
            !_loading &&
            _results.isEmpty) {
          return MuseStatusView(
            icon: Icons.search_off_rounded,
            title: 'No matching tracks',
            message: 'Try a different song title or include the artist name.',
            iconColor: p.inkMuted,
          );
        }

        return ListView(
          padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 24),
          children: [
            if (isImportLink) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: p.tealOffline.withValues(
                    alpha: p.isDark ? 0.14 : 0.10,
                  ),
                  borderRadius: BorderRadius.circular(MuseRadius.pane),
                ),
                child: Row(
                  children: [
                    Icon(Icons.link_rounded, color: p.tealOffline),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Public playlist link detected',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            'Import all tracks in one click with zero manual downloading.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => ImportSyncScreen(
                            controller: widget.controller,
                            initialUrl: rawText,
                          ),
                        ),
                      ),
                      child: const Text('Import'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (localMatches.isNotEmpty) ...[
              Text(
                'In your collection (${localMatches.length})',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 6),
              for (int i = 0; i < localMatches.length && i < 8; i++)
                TrackListRow(
                  controller: widget.controller,
                  entry: localMatches[i].entry,
                  sourceLabelOverride: localMatches[i].source,
                  onTap: () => widget.controller.playLocalTrack(
                    localMatches[i].entry,
                    queue: localQueue,
                    index: i,
                  ),
                ),
              const SizedBox(height: 16),
            ],
            if (_results.isNotEmpty) ...[
              Text(
                'YouTube results',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 6),
              for (int i = 0; i < _results.length; i++)
                _buildYouTubeResultRow(context, _results[i], i),
            ] else if (_loading)
              for (int i = 0; i < 4; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      const StudioSkeletonBox(width: 46, height: 46, radius: 6),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            StudioSkeletonBox(
                              width: 140.0 + (i % 3) * 32.0,
                              height: 13,
                            ),
                            const SizedBox(height: 6),
                            StudioSkeletonBox(
                              width: 90.0 + (i % 2) * 28.0,
                              height: 11,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: p.inkMuted, fontSize: 13),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _showResultActionsSheet(
    BuildContext ctx,
    Video v,
    String cleanTitle,
    String entryKey,
    bool isLiked,
    bool isDownloaded,
  ) async {
    final p = ctx.muse;
    await showModalBottomSheet<void>(
      context: ctx,
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetHandle(),
              const SizedBox(height: 12),
              Text(
                cleanTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(sheetCtx).textTheme.titleMedium,
              ),
              const SizedBox(height: 10),
              Divider(height: 1, color: p.border),
              ListTile(
                leading: Icon(Icons.playlist_play_rounded, color: p.ink),
                title: const Text('Play next'),
                onTap: () {
                  widget.controller.queueStreamNext(v);
                  Navigator.pop(sheetCtx);
                  showMuseSnackBar(ctx, 'Playing "$cleanTitle" next');
                },
              ),
              ListTile(
                leading: Icon(
                  isLiked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: isLiked ? p.coralLiked : p.ink,
                ),
                title: Text(
                  isLiked ? 'Remove from Liked songs' : 'Save to Liked songs',
                ),
                onTap: () {
                  widget.controller.toggleLike(entryKey);
                  Navigator.pop(sheetCtx);
                },
              ),
              ListTile(
                leading: Icon(Icons.playlist_add_rounded, color: p.ink),
                title: const Text('Add to playlist'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  showAddToPlaylistSheet(ctx, widget.controller, entryKey);
                },
              ),
              ListTile(
                leading: Icon(Icons.radio_rounded, color: p.ink),
                title: const Text('Start similar radio'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  showRadioSheet(ctx, widget.controller, cleanTitle);
                },
              ),
              if (!isDownloaded)
                ListTile(
                  leading: Icon(
                    Icons.download_for_offline_outlined,
                    color: p.tealOffline,
                  ),
                  title: const Text('Download for offline'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    downloadVideoWithFeedback(ctx, widget.controller, v);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildYouTubeResultRow(BuildContext ctx, Video v, int i) {
    final p = ctx.muse;
    final compact = MediaQuery.sizeOf(ctx).width < 600;
    final id = v.id.value;
    final prog = widget.controller.downloadProgress[id];
    final isDownloading = prog != null && prog < 1.0;
    final isDownloaded =
        (prog != null && prog >= 1.0) || widget.controller.isVideoDownloaded(v);
    final isCurrent = widget.controller.currentStreamVideo?.id.value == id;
    final cleanTitle = cleanDisplayTitle(v.title);
    final entryKey = isDownloaded
        ? widget.controller.localPathForVideo(v)
        : formatVideoTitleEntry(v);
    final isLiked = widget.controller.likedSongs.contains(entryKey);

    return Material(
      color: isCurrent
          ? p.amberAccent.withValues(alpha: p.isDark ? 0.11 : 0.09)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(MuseRadius.tile),
      child: InkWell(
        borderRadius: BorderRadius.circular(MuseRadius.tile),
        hoverColor: p.surfaceElevated.withValues(alpha: 0.72),
        onTap: () {
          if (isDownloaded) {
            widget.controller.playLocalTrack(
              widget.controller.localPathForVideo(v),
            );
          } else {
            widget.controller.playStreamTrack(v, queue: _results, index: i);
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              ArtworkTile(
                networkUrl: v.thumbnails.lowResUrl,
                size: 46,
                radius: 6,
                highlightActive: isCurrent,
                isPlaying: isCurrent && widget.controller.isPlaying,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cleanTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isCurrent ? p.amberAccent : p.ink,
                        fontWeight: isCurrent
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      compact && v.duration != null
                          ? '${v.author} · ${formatDuration(v.duration!)}'
                          : v.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (!compact && v.duration != null) ...[
                const SizedBox(width: 8),
                Text(
                  formatDuration(v.duration!),
                  style: Theme.of(ctx).textTheme.labelSmall,
                ),
                const SizedBox(width: 6),
              ],
              if (!compact) ...[
                IconButton(
                  tooltip: isLiked ? 'Unlike' : 'Like',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    isLiked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: isLiked ? p.coralLiked : p.inkMuted,
                    size: 19,
                  ),
                  onPressed: () => widget.controller.toggleLike(entryKey),
                ),
                IconButton(
                  tooltip: 'Add to playlist',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.playlist_add_rounded,
                    color: p.inkMuted,
                    size: 20,
                  ),
                  onPressed: () =>
                      showAddToPlaylistSheet(ctx, widget.controller, entryKey),
                ),
                IconButton(
                  tooltip: 'Play next',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.playlist_play_rounded,
                    color: p.inkMuted,
                    size: 20,
                  ),
                  onPressed: () {
                    widget.controller.queueStreamNext(v);
                    showMuseSnackBar(ctx, 'Playing "$cleanTitle" next');
                  },
                ),
              ],
              if (isDownloading)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      value: prog < 0.02 ? null : prog,
                      color: p.tealOffline,
                      strokeWidth: 2.2,
                    ),
                  ),
                )
              else if (isDownloaded)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Tooltip(
                    message: 'Saved offline',
                    child: Icon(
                      Icons.check_circle_rounded,
                      color: p.tealOffline,
                      size: 20,
                    ),
                  ),
                )
              else
                IconButton(
                  tooltip: 'Download for offline',
                  visualDensity: compact ? null : VisualDensity.compact,
                  icon: Icon(
                    Icons.download_for_offline_outlined,
                    color: p.tealOffline,
                    size: 20,
                  ),
                  onPressed: () =>
                      downloadVideoWithFeedback(ctx, widget.controller, v),
                ),
              if (compact)
                IconButton(
                  tooltip: 'More options',
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    color: p.inkMuted,
                    size: 20,
                  ),
                  onPressed: () => _showResultActionsSheet(
                    ctx,
                    v,
                    cleanTitle,
                    entryKey,
                    isLiked,
                    isDownloaded,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
