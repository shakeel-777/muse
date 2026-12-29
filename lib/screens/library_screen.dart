import 'dart:io';

import 'package:flutter/material.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';

class LibraryScreen extends StatefulWidget {
  final MuseController controller;
  final void Function(int tabIndex, {bool focusSearch})? onNavigate;

  const LibraryScreen({super.key, required this.controller, this.onNavigate});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _filterCtrl = TextEditingController();
  bool _showFilter = false;
  String _query = '';

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<bool> _confirmDeleteOnly(BuildContext context, File file) {
    final name = songDisplayName(file.path);
    return showConfirmDeleteDialog(
      context,
      title: 'Delete downloaded song?',
      message: 'This permanently removes "$name" from your offline library.',
    );
  }

  Future<void> _performDelete(File file) async {
    final name = songDisplayName(file.path);
    await widget.controller.deleteSong(file);
    if (mounted) {
      showMuseSnackBar(context, 'Removed "$name"');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final p = context.muse;
        final width = MediaQuery.sizeOf(context).width;
        final isWide = width >= 900;
        final hPad = isWide ? 24.0 : 16.0;

        final allSongs = c.librarySongs;
        final filtered = _query.isEmpty
            ? allSongs
            : allSongs
                  .where(
                    (f) =>
                        songDisplayName(f.path).toLowerCase().contains(_query),
                  )
                  .toList();

        return Scaffold(
          backgroundColor: p.canvas,
          body: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1080),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        hPad,
                        isWide ? 22 : 14,
                        hPad,
                        10,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Offline library',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineMedium,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${allSongs.length} local tracks',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(color: p.tealOffline),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: c.librarySort == LibrarySort.recent
                                    ? 'Sorted by recent (tap for A-Z)'
                                    : 'Sorted A-Z (tap for recent)',
                                icon: Icon(
                                  c.librarySort == LibrarySort.recent
                                      ? Icons.schedule_rounded
                                      : Icons.sort_by_alpha_rounded,
                                  color: p.inkMuted,
                                  size: 20,
                                ),
                                onPressed: () => c.setLibrarySort(
                                  c.librarySort == LibrarySort.recent
                                      ? LibrarySort.titleAsc
                                      : LibrarySort.recent,
                                ),
                              ),
                              IconButton(
                                tooltip: 'Refresh library',
                                icon: Icon(
                                  Icons.refresh_rounded,
                                  color: p.inkMuted,
                                  size: 20,
                                ),
                                onPressed: c.loadLibrary,
                              ),
                            ],
                          ),
                          if (allSongs.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                ScaleOnPress(
                                  onTap: () {
                                    final paths = filtered
                                        .map((f) => f.path)
                                        .toList();
                                    if (paths.isEmpty) return;
                                    c.playLocalTrack(
                                      paths.first,
                                      queue: paths,
                                      index: 0,
                                    );
                                  },
                                  semanticLabel: 'Play offline library',
                                  child: Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: p.amberAccent,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.play_arrow_rounded,
                                      color: p.inkOnAccent,
                                      size: 26,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                IconButton(
                                  tooltip: 'Shuffle play',
                                  icon: Icon(
                                    Icons.shuffle_rounded,
                                    color: p.inkMuted,
                                    size: 22,
                                  ),
                                  onPressed: () {
                                    final paths = filtered
                                        .map((f) => f.path)
                                        .toList();
                                    if (paths.isEmpty) return;
                                    paths.shuffle();
                                    c.playLocalTrack(
                                      paths.first,
                                      queue: paths,
                                      index: 0,
                                    );
                                  },
                                ),
                                const Spacer(),
                                IconButton(
                                  tooltip: 'Filter downloaded songs',
                                  icon: Icon(
                                    _showFilter || _query.isNotEmpty
                                        ? Icons.search_off_rounded
                                        : Icons.search_rounded,
                                    color: _showFilter || _query.isNotEmpty
                                        ? p.amberAccent
                                        : p.inkMuted,
                                    size: 21,
                                  ),
                                  onPressed: () => setState(() {
                                    _showFilter = !_showFilter;
                                    if (!_showFilter) {
                                      _filterCtrl.clear();
                                      _query = '';
                                    }
                                  }),
                                ),
                              ],
                            ),
                            if (_showFilter) ...[
                              const SizedBox(height: 10),
                              InlineFilterField(
                                controller: _filterCtrl,
                                query: _query,
                                hintText: 'Filter downloaded songs',
                                onChanged: (v) => setState(
                                  () => _query = v.trim().toLowerCase(),
                                ),
                                onClear: () {
                                  _filterCtrl.clear();
                                  setState(() => _query = '');
                                },
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                    if (filtered.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        child: const TrackTableHeader(showAlbum: true),
                      ),
                    Expanded(
                      child: c.libraryLoading && allSongs.isEmpty
                          ? const Center(child: CircularProgressIndicator())
                          : allSongs.isEmpty
                          ? MuseStatusView(
                              icon: Icons.library_music_outlined,
                              title: 'Your offline library is empty',
                              message: 'Download songs from Search or your playlists to listen anytime without internet.',
                              actionLabel: widget.onNavigate != null
                                  ? 'Search songs'
                                  : null,
                              onAction: widget.onNavigate != null
                                  ? () =>
                                        widget.onNavigate!(1, focusSearch: true)
                                  : null,
                              iconColor: p.tealOffline,
                            )
                          : filtered.isEmpty
                          ? MuseStatusView(
                              icon: Icons.filter_list_off_rounded,
                              title: 'No matching tracks',
                              message: 'No offline songs match "$_query".',
                              actionLabel: 'Clear filter',
                              onAction: () {
                                _filterCtrl.clear();
                                setState(() {
                                  _query = '';
                                  _showFilter = false;
                                });
                              },
                            )
                          : ListView.builder(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                              itemCount: filtered.length,
                              itemBuilder: (ctx, i) {
                                final f = filtered[i];
                                final isCurrent = c.nowPlayingPath == f.path;

                                return Dismissible(
                                  key: ValueKey(f.path),
                                  direction: DismissDirection.endToStart,
                                  dismissThresholds: const {
                                    DismissDirection.endToStart: 0.55,
                                  },
                                  confirmDismiss: (_) =>
                                      _confirmDeleteOnly(context, f),
                                  onDismissed: (_) => _performDelete(f),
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
                                      Icons.delete_outline_rounded,
                                      color: Colors.white,
                                    ),
                                  ),
                                  child: TrackListRow(
                                    controller: c,
                                    entry: f.path,
                                    index: i + 1,
                                    showAlbumColumn: true,
                                    onDelete: () async {
                                      if (await _confirmDeleteOnly(
                                            context,
                                            f,
                                          ) &&
                                          mounted) {
                                        await _performDelete(f);
                                      }
                                    },
                                    onTap: () {
                                      if (isCurrent) {
                                        c.togglePlayPause();
                                      } else {
                                        c.playLocalTrack(
                                          f.path,
                                          queue: filtered
                                              .map((e) => e.path)
                                              .toList(),
                                          index: i,
                                        );
                                      }
                                    },
                                  ),
                                );
                              },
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
