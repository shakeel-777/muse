import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../services/discovery_service.dart';
import '../services/dj_ai_host.dart';
import '../services/dj_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'share_card.dart';
import 'tactile_widgets.dart';

part 'sheets_dj.dart';

enum TrackSortOrder { added, titleAsc, artistAsc }

/// Compares two track entries by [TrackSortOrder].
int compareTrackEntries(String a, String b, TrackSortOrder order) {
  if (order == TrackSortOrder.titleAsc) {
    return splitTrackArtistTitle(a).title
        .toLowerCase()
        .compareTo(splitTrackArtistTitle(b).title.toLowerCase());
  }
  if (order == TrackSortOrder.artistAsc) {
    return splitTrackArtistTitle(a).artist
        .toLowerCase()
        .compareTo(splitTrackArtistTitle(b).artist.toLowerCase());
  }
  return 0;
}

/// Sorts track entries by default collection order, track title, or artist name.
List<String> sortTrackEntries(List<String> source, TrackSortOrder order) {
  if (order == TrackSortOrder.added) return source;
  final copy = List<String>.from(source);
  copy.sort((a, b) => compareTrackEntries(a, b, order));
  return copy;
}

/// Opens the Artist Mix sheet if the collection contains tracks for [rawArtist].
bool openArtistMixIfAvailable(
  BuildContext context,
  MuseController controller,
  String rawArtist,
) {
  final primary = rawArtist.split(',').first.trim();
  if (primary.isEmpty) return false;
  final tracks = controller.tracksForArtist(primary);
  if (tracks.isEmpty) return false;
  showArtistMixSheet(context, controller, artist: primary, tracks: tracks);
  return true;
}

/// Downloads a single streaming `TITLE:` entry offline with consistent SnackBar feedback.
Future<void> downloadTrackWithFeedback(
  BuildContext context,
  MuseController controller,
  String entry,
) async {
  final parsed = splitTrackArtistTitle(entry);
  final res = await controller.downloadSingleTrackEntry(entry);
  if (!context.mounted || res == 'ALREADY_DOWNLOADING') return;
  final isErr = res.startsWith('ERROR:');
  showMuseSnackBar(
    context,
    isErr ? res : 'Saved "${parsed.title}" for offline listening',
    isError: isErr,
  );
}

/// Downloads the currently playing stream track offline with consistent SnackBar feedback.
Future<void> downloadCurrentTrackWithFeedback(
  BuildContext context,
  MuseController controller,
) async {
  final title = controller.nowPlayingTitle != null
      ? splitTrackArtistTitle(controller.nowPlayingTitle!).title
      : 'track';
  final res = await controller.downloadCurrentTrack();
  if (!context.mounted || res == 'ALREADY_DOWNLOADING') return;
  final isErr = res.startsWith('ERROR:');
  showMuseSnackBar(
    context,
    isErr ? res : 'Saved "$title" for offline listening',
    isError: isErr,
  );
}

/// Downloads a YouTube [Video] offline with consistent SnackBar feedback.
Future<void> downloadVideoWithFeedback(
  BuildContext context,
  MuseController controller,
  Video video,
) async {
  final title = cleanDisplayTitle(video.title);
  final res = await controller.downloadVideo(video);
  if (!context.mounted) return;
  final isErr = res.startsWith('ERROR:');
  showMuseSnackBar(
    context,
    isErr ? res : 'Saved "$title" for offline listening',
    isError: isErr,
  );
}

/// Consistent destructive confirmation dialog across playlists and offline library.
Future<bool> showConfirmDeleteDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Delete',
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: ctx.muse.danger,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

Future<void> showSleepTimerSheet(
  BuildContext context,
  MuseController controller,
) async {
  double customMins = controller.sleepMinutesLeft > 0
      ? controller.sleepMinutesLeft.toDouble()
      : 30;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final p = ctx.muse;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SheetHandle(),
                const SizedBox(height: 18),
                Text('Sleep timer', style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 6),
                Text(
                  'Audio fades out gently before pausing when the countdown ends.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('End of track'),
                      selected: controller.sleepEndOfTrack,
                      selectedColor: p.tealOffline,
                      labelStyle: TextStyle(
                        color: controller.sleepEndOfTrack
                            ? p.inkOnAccent
                            : p.ink,
                        fontWeight: FontWeight.w700,
                      ),
                      onSelected: (_) {
                        controller.setSleepEndOfTrack(true);
                        Navigator.pop(ctx);
                      },
                    ),
                    for (final mins in [5, 15, 30, 45, 60])
                      ChoiceChip(
                        label: Text('${mins}m'),
                        selected:
                            !controller.sleepEndOfTrack &&
                            controller.sleepMinutesLeft == mins,
                        selectedColor: p.amberAccent,
                        labelStyle: TextStyle(
                          color:
                              (!controller.sleepEndOfTrack &&
                                  controller.sleepMinutesLeft == mins)
                              ? p.inkOnAccent
                              : p.ink,
                          fontWeight: FontWeight.w700,
                        ),
                        onSelected: (_) {
                          controller.startSleepTimer(mins);
                          Navigator.pop(ctx);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Divider(color: p.border),
                const SizedBox(height: 12),
                Text(
                  'Custom duration: ${customMins.toInt()} minutes',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
                Slider(
                  value: customMins,
                  min: 1,
                  max: 120,
                  divisions: 119,
                  onChanged: (v) => setSheetState(() => customMins = v),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () {
                      controller.startSleepTimer(customMins.toInt());
                      Navigator.pop(ctx);
                    },
                    child: const Text('Start sleep timer'),
                  ),
                ),
                if (controller.hasSleepTimer) ...[
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () {
                      controller.startSleepTimer(0);
                      Navigator.pop(ctx);
                    },
                    style: TextButton.styleFrom(foregroundColor: p.danger),
                    child: const Text('Cancel active timer'),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Reusable reorderable Up Next queue list (shared by bottom sheet and desktop stage).
class UpNextQueueList extends StatelessWidget {
  final MuseController controller;
  final ScrollController? scrollController;
  final VoidCallback? onJump;
  final String emptyTitle;
  final String emptyMessage;

  const UpNextQueueList({
    super.key,
    required this.controller,
    this.scrollController,
    this.onJump,
    this.emptyTitle = 'Queue is empty',
    this.emptyMessage = 'Play a playlist, album, or search result to build your listening queue.',
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (ctx, _) {
        final p = ctx.muse;
        final isStream =
            controller.localQueue.isEmpty && controller.streamQueue.isNotEmpty;
        final upcomingLocal = controller.upcomingLocalTracks;
        final upcomingStream = controller.upcomingStreamTracks;
        final count = isStream ? upcomingStream.length : upcomingLocal.length;

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
              child: Row(
                children: [
                  StudioPillButton(
                    icon: Icons.all_inclusive_rounded,
                    label: controller.autoplayEnabled
                        ? 'Autoplay on'
                        : 'Autoplay off',
                    active: controller.autoplayEnabled,
                    activeColor: p.tealOffline,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    onTap: controller.toggleAutoplay,
                  ),
                  const Spacer(),
                  if (count > 0) ...[
                    IconButton(
                      tooltip: 'Save queue as playlist',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.playlist_add_rounded,
                        size: 20,
                        color: p.inkMuted,
                      ),
                      onPressed: () async {
                        final saved = await showDialog<String>(
                          context: ctx,
                          builder: (_) => _PlaylistNameDialog(
                            title: 'Save queue as playlist',
                            labelText: 'Playlist name',
                            hintText: 'Queue mix',
                            actionLabel: 'Save',
                            onSubmit: (name) async {
                              if (name.isEmpty) return 'Enter a playlist name';
                              final ok = await controller.saveQueueAsPlaylist(
                                name,
                              );
                              return ok ? null : 'Name already exists';
                            },
                          ),
                        );
                        if (saved != null && ctx.mounted) {
                          showMuseSnackBar(ctx, 'Saved queue to "$saved"');
                        }
                      },
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(44, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: controller.clearUpcomingQueue,
                      child: const Text('Clear'),
                    ),
                  ],
                ],
              ),
            ),
            Divider(height: 1, color: p.border),
            if (count == 0)
              Expanded(
                child: MuseStatusView(
                  icon: Icons.queue_music_rounded,
                  title: emptyTitle,
                  message: emptyMessage,
                ),
              )
            else
              Expanded(
                child: Builder(
                  builder: (_) {
                    final streamKeyCounts = <String, int>{};
                    final streamKeys = isStream
                        ? [
                            for (final v in upcomingStream)
                              'stream_${v.id.value}_${streamKeyCounts[v.id.value] = (streamKeyCounts[v.id.value] ?? 0) + 1}',
                          ]
                        : const <String>[];
                    final localKeyCounts = <String, int>{};
                    final localKeys = !isStream
                        ? [
                            for (final pth in upcomingLocal)
                              'local_${pth}_${localKeyCounts[pth] = (localKeyCounts[pth] ?? 0) + 1}',
                          ]
                        : const <String>[];

                    return ReorderableListView.builder(
                      scrollController: scrollController,
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: count,
                      onReorderItem: controller.reorderUpcomingQueue,
                      itemBuilder: (_, i) {
                        final trailing = Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Remove from queue',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                Icons.close_rounded,
                                color: p.inkMuted,
                                size: 17,
                              ),
                              onPressed: () => controller.removeUpcomingAt(i),
                            ),
                            ReorderableDragStartListener(
                              index: i,
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Icon(
                                  Icons.drag_handle_rounded,
                                  size: 18,
                                  color: p.inkMuted,
                                ),
                              ),
                            ),
                          ],
                        );

                        if (isStream) {
                          final v = upcomingStream[i];
                          return ListTile(
                            key: ValueKey(streamKeys[i]),
                            dense: true,
                            leading: ArtworkTile(
                              networkUrl: v.thumbnails.lowResUrl,
                              size: 42,
                              radius: 6,
                            ),
                            title: Text(
                              cleanDisplayTitle(v.title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              v.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                            trailing: trailing,
                            onTap: () {
                              controller.jumpToUpcomingAt(i);
                              onJump?.call();
                            },
                          );
                        }

                        final path = upcomingLocal[i];
                        final isTitleStream = path.startsWith('TITLE:');
                        final parsed = splitTrackArtistTitle(path);
                        return ListTile(
                          key: ValueKey(localKeys[i]),
                          dense: true,
                          leading: ArtworkTile(
                            cachedArtPath: controller.cachedArtPathFor(path),
                            size: 42,
                            radius: 6,
                          ),
                          title: Text(
                            parsed.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                          subtitle: Text(
                            parsed.artist.isNotEmpty
                                ? parsed.artist
                                : (isTitleStream
                                      ? 'Streaming'
                                      : 'Offline library'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                          trailing: trailing,
                          onTap: () {
                            controller.jumpToUpcomingAt(i);
                            onJump?.call();
                          },
                        );
                      },
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

Future<void> showUpNextSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => DraggableScrollableSheet(
      initialChildSize: 0.65,
      minChildSize: 0.35,
      maxChildSize: 0.92,
      expand: false,
      builder: (ctx, scrollCtrl) {
        final p = ctx.muse;
        return Column(
          children: [
            const SizedBox(height: 12),
            const SheetHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Up next', style: Theme.of(ctx).textTheme.titleLarge),
                  AnimatedBuilder(
                    animation: controller,
                    builder: (_, _) {
                      final isStream =
                          controller.localQueue.isEmpty &&
                          controller.streamQueue.isNotEmpty;
                      final count = isStream
                          ? controller.upcomingStreamTracks.length
                          : controller.upcomingLocalTracks.length;
                      return Text(
                        '$count tracks',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      );
                    },
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: p.border),
            Expanded(
              child: UpNextQueueList(
                controller: controller,
                scrollController: scrollCtrl,
                onJump: () => Navigator.pop(sheetCtx),
              ),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> showRadioSheet(
  BuildContext context,
  MuseController controller,
  String seedTitle,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      expand: false,
      builder: (_, ctrl) => RadioPanel(
        controller: controller,
        seedTitle: seedTitle,
        scrollController: ctrl,
        onTrackSelected: () => Navigator.pop(ctx),
        showHandle: true,
      ),
    ),
  );
}

/// Reusable Similar Radio panel (used in both mobile sheet and desktop split stage).
class RadioPanel extends StatefulWidget {
  final MuseController controller;
  final String seedTitle;
  final ScrollController? scrollController;
  final VoidCallback? onTrackSelected;
  final bool showHandle;

  const RadioPanel({
    super.key,
    required this.controller,
    required this.seedTitle,
    this.scrollController,
    this.onTrackSelected,
    this.showHandle = false,
  });

  @override
  State<RadioPanel> createState() => _RadioPanelState();
}

class _RadioPanelState extends State<RadioPanel> {
  List<Video> _results = [];
  bool _loading = true;
  String? _error;
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(RadioPanel old) {
    super.didUpdateWidget(old);
    if (old.seedTitle != widget.seedTitle) {
      _load();
    }
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await YouTubeService.searchRadio(widget.seedTitle);
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _results = res;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error =
            'Could not fetch similar songs. Check your internet connection.';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHandle) ...[
          const SizedBox(height: 12),
          const Center(child: SheetHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
            child: Text(
              'Radio: ${widget.seedTitle}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          Divider(height: 1, color: p.border),
        ],
        if (_loading)
          Expanded(
            child: TrackListSkeleton(
              controller: widget.scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              itemCount: 7,
              artSize: 48,
              artRadius: 8,
            ),
          )
        else if (_error != null)
          Expanded(
            child: MuseStatusView(
              icon: Icons.wifi_off_rounded,
              title: 'Radio unavailable',
              message: _error!,
              actionLabel: 'Retry',
              onAction: _load,
              iconColor: p.cobaltStream,
            ),
          )
        else if (_results.isEmpty)
          Expanded(
            child: MuseStatusView(
              icon: Icons.radio_rounded,
              title: 'No similar tracks found',
              message: 'Try searching for another artist or song directly.',
              iconColor: p.cobaltStream,
            ),
          )
        else
          Expanded(
            child: AnimatedBuilder(
              animation: widget.controller,
              builder: (ctx, _) => ListView.builder(
                controller: widget.scrollController,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: _results.length,
                itemBuilder: (_, i) {
                  final v = _results[i];
                  final prog = widget.controller.downloadProgress[v.id.value];
                  final downloaded =
                      widget.controller.isVideoDownloaded(v) ||
                      (prog != null && prog >= 1.0);
                  final downloading = prog != null && prog < 1.0;

                  return ListTile(
                    leading: ArtworkTile(
                      networkUrl: v.thumbnails.lowResUrl,
                      size: 48,
                      radius: 8,
                    ),
                    title: Text(
                      cleanDisplayTitle(v.title),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${v.author}  ${v.duration != null ? formatDuration(v.duration!) : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    trailing: downloading
                        ? SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              value: prog < 0.02 ? null : prog,
                              strokeWidth: 2.4,
                              color: p.tealOffline,
                            ),
                          )
                        : downloaded
                        ? Icon(Icons.check_circle_rounded, color: p.tealOffline)
                        : IconButton(
                            tooltip: 'Download for offline',
                            icon: Icon(
                              Icons.download_for_offline_outlined,
                              color: p.inkMuted,
                            ),
                            onPressed: () => downloadVideoWithFeedback(
                              ctx,
                              widget.controller,
                              v,
                            ),
                          ),
                    onTap: () {
                      if (downloaded) {
                        widget.controller.playLocalTrack(
                          widget.controller.localPathForVideo(v),
                        );
                      } else {
                        widget.controller.playStreamTrack(
                          v,
                          queue: _results,
                          index: i,
                        );
                      }
                      widget.onTrackSelected?.call();
                    },
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> showAddToPlaylistSheet(
  BuildContext context,
  MuseController controller,
  String songPath,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: AnimatedBuilder(
        animation: controller,
        builder: (sheetCtx, _) {
          final p = sheetCtx.muse;
          final playlists = controller.playlists;
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 12),
                const SheetHandle(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Add to playlist',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(sheetCtx).textTheme.titleLarge,
                        ),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('New'),
                        onPressed: () async {
                          final created = await showCreatePlaylistDialog(
                            sheetCtx,
                            controller,
                          );
                          if (created != null && sheetCtx.mounted) {
                            await controller.addSongToPlaylist(
                              created,
                              songPath,
                            );
                            if (sheetCtx.mounted) {
                              Navigator.pop(sheetCtx);
                            }
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Added to $created')),
                              );
                            }
                          }
                        },
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: p.border),
                if (playlists.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      'No custom playlists yet. Tap New to create one.',
                      style: Theme.of(sheetCtx).textTheme.bodySmall,
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: playlists.length,
                      itemBuilder: (_, i) {
                        final name = playlists[i];
                        final tracks = controller.tracksForPlaylist(name);
                        final alreadyIn = tracks.contains(songPath);
                        return ListTile(
                          leading: PlaylistMosaic(
                            name: name,
                            trackPaths: tracks,
                            controller: controller,
                            size: 44,
                            radius: 8,
                          ),
                          title: Text(name),
                          subtitle: Text(
                            '${tracks.length} songs',
                            style: Theme.of(sheetCtx).textTheme.bodySmall,
                          ),
                          trailing: alreadyIn
                              ? Icon(Icons.check_rounded, color: p.tealOffline)
                              : null,
                          onTap: () async {
                            await controller.addSongToPlaylist(name, songPath);
                            if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    alreadyIn
                                        ? 'Already in $name'
                                        : 'Added to $name',
                                  ),
                                ),
                              );
                            }
                          },
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 12),
              ],
            ),
          );
        },
      ),
    ),
  );
}

class _PlaylistNameDialog extends StatefulWidget {
  final String title;
  final String labelText;
  final String? hintText;
  final String actionLabel;
  final String initialValue;
  final Future<String?> Function(String trimmed) onSubmit;

  const _PlaylistNameDialog({
    required this.title,
    required this.labelText,
    required this.actionLabel,
    required this.onSubmit,
    this.hintText,
    this.initialValue = '',
  });

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final TextEditingController _textCtrl;
  String? _errorText;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final trimmed = _textCtrl.text.trim();
    final err = await widget.onSubmit(trimmed);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _submitting = false;
        _errorText = err;
      });
      return;
    }
    Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _textCtrl,
        autofocus: true,
        enabled: !_submitting,
        decoration: InputDecoration(
          labelText: widget.labelText,
          hintText: widget.hintText,
          errorText: _errorText,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: Text(widget.actionLabel),
        ),
      ],
    );
  }
}

Future<String?> showCreatePlaylistDialog(
  BuildContext context,
  MuseController controller,
) {
  return showDialog<String>(
    context: context,
    builder: (_) => _PlaylistNameDialog(
      title: 'New playlist',
      labelText: 'Playlist name',
      hintText: 'Late night drive',
      actionLabel: 'Create',
      onSubmit: (name) async {
        if (name.isEmpty) return 'Enter a playlist name';
        final ok = await controller.createPlaylist(name);
        return ok ? null : 'A playlist with this name exists';
      },
    ),
  );
}

Future<void> showRenamePlaylistDialog(
  BuildContext context,
  MuseController controller,
  String oldName,
) async {
  await showDialog<String>(
    context: context,
    builder: (_) => _PlaylistNameDialog(
      title: 'Rename playlist',
      labelText: 'Playlist name',
      actionLabel: 'Save',
      initialValue: oldName,
      onSubmit: (newName) async {
        if (newName.isEmpty) return 'Enter a name';
        if (newName == oldName) return null;
        final ok = await controller.renamePlaylist(oldName, newName);
        return ok ? null : 'Name already taken';
      },
    ),
  );
}

Future<void> showPlaybackSpeedSheet(
  BuildContext context,
  MuseController controller,
) async {
  const presets = [0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 2.0];
  await showModalBottomSheet<void>(
    context: context,
    builder: (_) => AnimatedBuilder(
      animation: controller,
      builder: (ctx, _) {
        final p = ctx.muse;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SheetHandle(),
                const SizedBox(height: 16),
                Text(
                  'Playback speed',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  'Adjust tempo without leaving your queue.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final rate in presets)
                      ChoiceChip(
                        label: Text('${rate}x'),
                        selected: (controller.playbackRate - rate).abs() < 0.02,
                        selectedColor: p.amberAccent,
                        labelStyle: TextStyle(
                          color: (controller.playbackRate - rate).abs() < 0.02
                              ? p.inkOnAccent
                              : p.ink,
                          fontWeight: FontWeight.w700,
                        ),
                        onSelected: (_) {
                          controller.setPlaybackRate(rate);
                          Navigator.pop(ctx);
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Future<void> showArtistMixSheet(
  BuildContext context,
  MuseController controller, {
  required String artist,
  required List<String> tracks,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => DraggableScrollableSheet(
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      expand: false,
      builder: (_, scrollCtrl) => AnimatedBuilder(
        animation: controller,
        builder: (ctx, _) {
          final p = ctx.muse;
          final liveTracks = controller.tracksForArtist(artist);
          return Column(
            children: [
              const SizedBox(height: 12),
              const SheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.titleLarge,
                          ),
                          Text(
                            '${liveTracks.length} tracks in your collection',
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: liveTracks.isEmpty
                          ? null
                          : () {
                              controller.playLocalTrack(
                                liveTracks.first,
                                queue: liveTracks,
                                index: 0,
                              );
                              Navigator.pop(ctx);
                            },
                      icon: const Icon(Icons.play_arrow_rounded, size: 19),
                      label: const Text('Play mix'),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: p.border),
              Expanded(
                child: liveTracks.isEmpty
                    ? const MuseStatusView(
                        icon: Icons.music_off_rounded,
                        title: 'No tracks remaining',
                        message: 'Tracks by this artist were removed.',
                      )
                    : ListView.builder(
                        controller: scrollCtrl,
                        padding: const EdgeInsets.fromLTRB(10, 6, 10, 24),
                        itemCount: liveTracks.length,
                        itemBuilder: (_, i) {
                          final entry = liveTracks[i];
                          return TrackListRow(
                            controller: controller,
                            entry: entry,
                            index: i + 1,
                            onTap: () {
                              controller.playLocalTrack(
                                entry,
                                queue: liveTracks,
                                index: i,
                              );
                              Navigator.pop(ctx);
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

/// Complete cross-platform Track Options bottom sheet (mobile long-press & More button).
Future<void> showTrackOptionsSheet(
  BuildContext context,
  MuseController controller, {
  required String entry,
  VoidCallback? onPlay,
  VoidCallback? onDelete,
}) async {
  final parsed = splitTrackArtistTitle(entry);
  final display = songDisplayName(entry);
  final isStream = entry.startsWith('TITLE:') || isTempStreamCachePath(entry);
  final primaryArtist = parsed.artist.split(',').first.trim();
  final hasArtistTracks =
      primaryArtist.isNotEmpty &&
      controller.tracksForArtist(primaryArtist).isNotEmpty;
  final meta = controller.trackMetadataFor(entry);

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => SafeArea(
      child: AnimatedBuilder(
        animation: controller,
        builder: (ctx, _) {
          final p = ctx.muse;
          final isLiked = controller.likedSongs.contains(entry);
          final isDownloading = controller.isEntryDownloading(entry);
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SheetHandle(),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      ArtworkTile(
                        cachedArtPath: controller.cachedArtPathFor(entry),
                        size: 52,
                        radius: 8,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              parsed.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (parsed.artist.isNotEmpty) parsed.artist,
                                if (meta?.album?.isNotEmpty == true)
                                  meta!.album!,
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Divider(height: 1, color: p.border),
                  const SizedBox(height: 4),
                  if (onPlay != null)
                    ListTile(
                      leading: Icon(
                        Icons.play_arrow_rounded,
                        color: p.amberAccent,
                      ),
                      title: const Text('Play now'),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onPlay();
                      },
                    ),
                  ListTile(
                    leading: Icon(Icons.playlist_play_rounded, color: p.ink),
                    title: const Text('Play next'),
                    onTap: () {
                      controller.queueLocalNext(entry);
                      Navigator.pop(sheetCtx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Playing "${parsed.title}" next'),
                        ),
                      );
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.queue_music_rounded, color: p.ink),
                    title: const Text('Add to queue'),
                    onTap: () {
                      controller.addToQueueEnd(entry);
                      Navigator.pop(sheetCtx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Added "${parsed.title}" to queue'),
                        ),
                      );
                    },
                  ),
                  if (isStream)
                    ListTile(
                      leading: isDownloading
                          ? SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: p.tealOffline,
                              ),
                            )
                          : Icon(
                              Icons.download_for_offline_outlined,
                              color: p.tealOffline,
                            ),
                      title: Text(
                        isDownloading
                            ? 'Downloading...'
                            : 'Download for offline',
                      ),
                      onTap: isDownloading
                          ? null
                          : () {
                              Navigator.pop(sheetCtx);
                              downloadTrackWithFeedback(
                                context,
                                controller,
                                entry,
                              );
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
                      isLiked
                          ? 'Remove from Liked songs'
                          : 'Save to Liked songs',
                    ),
                    onTap: () {
                      controller.toggleLike(entry);
                      Navigator.pop(sheetCtx);
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.playlist_add_rounded, color: p.ink),
                    title: const Text('Add to playlist'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      showAddToPlaylistSheet(context, controller, entry);
                    },
                  ),
                  if (hasArtistTracks)
                    ListTile(
                      leading: Icon(Icons.person_outline_rounded, color: p.ink),
                      title: Text('Go to $primaryArtist'),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        openArtistMixIfAvailable(
                          context,
                          controller,
                          primaryArtist,
                        );
                      },
                    ),
                  ListTile(
                    leading: Icon(
                      Icons.auto_awesome_rounded,
                      color: p.amberAccent,
                    ),
                    title: const Text('Start Muse DJ from track'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      controller.startDjFromTrack(entry).then((djSet) {
                        if (context.mounted) {
                          showMuseSnackBar(
                            context,
                            djSet != null
                                ? '${controller.djPersona.displayName} started "${djSet.title}"'
                                : 'Add more songs or connect online to start track DJ.',
                            isError: djSet == null,
                          );
                        }
                      });
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.radio_rounded, color: p.ink),
                    title: const Text('Start similar radio'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      showRadioSheet(context, controller, display);
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.copy_rounded, color: p.inkMuted),
                    title: const Text('Copy track name'),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: display));
                      Navigator.pop(sheetCtx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Copied "$display"')),
                      );
                    },
                  ),
                  if (onDelete != null)
                    ListTile(
                      leading: Icon(
                        Icons.delete_outline_rounded,
                        color: p.danger,
                      ),
                      title: Text(
                        'Delete from device',
                        style: TextStyle(color: p.danger),
                      ),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        onDelete();
                      },
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

/// Configurable crossfade duration selector (Off / 3s / 5s / 8s / 12s).
Future<void> showCrossfadeSheet(
  BuildContext context,
  MuseController controller,
) async {
  const presets = [0, 3, 5, 8, 12];
  await showModalBottomSheet<void>(
    context: context,
    builder: (_) => AnimatedBuilder(
      animation: controller,
      builder: (ctx, _) {
        final p = ctx.muse;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SheetHandle(),
                const SizedBox(height: 16),
                Text('Crossfade', style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 6),
                Text(
                  'Smoothly overlap consecutive offline tracks.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final sec in presets)
                      ChoiceChip(
                        label: Text(sec == 0 ? 'Off' : '${sec}s'),
                        selected: controller.crossfadeSeconds == sec,
                        selectedColor: p.tealOffline,
                        labelStyle: TextStyle(
                          color: controller.crossfadeSeconds == sec
                              ? p.inkOnAccent
                              : p.ink,
                          fontWeight: FontWeight.w700,
                        ),
                        onSelected: (_) {
                          controller.setCrossfadeSeconds(sec);
                          Navigator.pop(ctx);
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
