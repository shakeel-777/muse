import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../screens/import_sync_screen.dart';
import '../screens/playlist_detail_screen.dart';
import '../screens/settings_screen.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'jam_sheet.dart';
import 'onboarding_sheet.dart';
import 'share_card.dart';
import 'sheets.dart';
import 'tactile_widgets.dart';

/// Instant zero-latency Command Palette (Ctrl+K) inspired by studio power tools.
/// Searches local library, liked songs, playlists, and studio actions.
Future<void> showCommandPalette(
  BuildContext context,
  MuseController controller, {
  required void Function(int tabIndex, {bool focusSearch, String? initialQuery})
  onNavigate,
}) async {
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Command palette',
    barrierColor: Colors.black.withValues(alpha: 0.56),
    transitionDuration: const Duration(milliseconds: 110),
    transitionBuilder: (ctx, animation, _, child) {
      if (MediaQuery.disableAnimationsOf(ctx)) return child;
      final curve = CurvedAnimation(
        parent: animation,
        curve: MuseMotion.easeOut,
      );
      return FadeTransition(
        opacity: curve,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(curve),
          child: child,
        ),
      );
    },
    pageBuilder: (dialogCtx, _, _) =>
        _CommandPaletteModal(controller: controller, onNavigate: onNavigate),
  );
}

class _PaletteAction {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color? accent;
  final String? badge;
  final VoidCallback onRun;

  const _PaletteAction({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onRun,
    this.accent,
    this.badge,
  });
}

class _CommandPaletteModal extends StatefulWidget {
  final MuseController controller;
  final void Function(int tabIndex, {bool focusSearch, String? initialQuery})
  onNavigate;

  const _CommandPaletteModal({
    required this.controller,
    required this.onNavigate,
  });

  @override
  State<_CommandPaletteModal> createState() => _CommandPaletteModalState();
}

class _CommandPaletteModalState extends State<_CommandPaletteModal> {
  final TextEditingController _queryCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  int _selectedIdx = 0;
  String? _cachedQuery;
  bool? _cachedCanInspect;
  bool? _cachedIsDark;
  List<_PaletteAction> _cachedItems = const [];

  @override
  void dispose() {
    _queryCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  double _itemExtent(BuildContext context) =>
      58.0 * MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.4);

  void _scrollToSelected(int idx) {
    if (!_scrollCtrl.hasClients) return;
    final itemExtent = _itemExtent(context);
    final targetTop = idx * itemExtent;
    final targetBottom = targetTop + itemExtent;
    final viewTop = _scrollCtrl.offset;
    final viewBottom = viewTop + _scrollCtrl.position.viewportDimension;
    if (targetTop < viewTop) {
      _scrollCtrl.animateTo(
        targetTop.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
        duration: MuseMotion.fast,
        curve: MuseMotion.easeOut,
      );
    } else if (targetBottom > viewBottom) {
      _scrollCtrl.animateTo(
        (targetBottom - _scrollCtrl.position.viewportDimension).clamp(
          0.0,
          _scrollCtrl.position.maxScrollExtent,
        ),
        duration: MuseMotion.fast,
        curve: MuseMotion.easeOut,
      );
    }
  }

  List<_PaletteAction> _buildItems(BuildContext context) {
    final c = widget.controller;
    final p = context.muse;
    final q = _queryCtrl.text.trim();
    final qLower = q.toLowerCase();
    final items = <_PaletteAction>[];

    // 1. Instant local collection track matches
    if (q.isNotEmpty) {
      final matches = c.searchLocalCollection(q).take(7).toList();
      final queue = matches.map((m) => m.entry).toList();
      for (int i = 0; i < matches.length; i++) {
        final m = matches[i];
        final parsed = splitTrackArtistTitle(m.entry);
        final isStream = m.entry.startsWith('TITLE:');
        items.add(
          _PaletteAction(
            title: parsed.title,
            subtitle: parsed.artist.isNotEmpty
                ? '${parsed.artist} · ${m.source}'
                : m.source,
            icon: isStream ? Icons.cloud_outlined : Icons.music_note_rounded,
            accent: isStream ? p.cobaltStream : p.tealOffline,
            badge: isStream ? 'Stream' : 'Offline',
            onRun: () {
              Navigator.of(context).pop();
              c.playLocalTrack(m.entry, queue: queue, index: i);
            },
          ),
        );
      }
    }

    // 2. Playlists matching query
    for (final name in c.playlists) {
      if (qLower.isEmpty || name.toLowerCase().contains(qLower)) {
        final count = c.tracksForPlaylist(name).length;
        items.add(
          _PaletteAction(
            title: name,
            subtitle: 'Open playlist · $count tracks',
            icon: Icons.queue_music_rounded,
            accent: p.amberAccent,
            onRun: () {
              final nav = Navigator.of(context);
              nav.pop();
              nav.push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      PlaylistDetailScreen(controller: c, playlistName: name),
                ),
              );
            },
          ),
        );
      }
    }

    // 3. Studio Quick Commands
    final commands = <_PaletteAction>[
      _PaletteAction(
        title: c.isDjActive ? 'Muse DJ: Switch vibe' : 'Start Muse DJ',
        subtitle: c.isDjActive && c.currentDjSet != null
            ? 'Current set: ${c.currentDjSet!.title} · Spin a fresh vibe'
            : 'Curated sets from your taste, time of day, and fresh picks',
        icon: Icons.auto_awesome_rounded,
        accent: p.amberAccent,
        badge: c.isDjActive ? 'Shift+J' : 'J',
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          triggerMuseDjWithFeedback(rootCtx, c, startFresh: !c.isDjActive);
        },
      ),
      _PaletteAction(
        title: 'Open Muse DJ Studio',
        subtitle:
            'Choose vibes (Heavy Rotation, Fresh Picks, Deep Cuts, Offline)',
        icon: Icons.tune_rounded,
        accent: p.amberAccent,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showMuseDjSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: c.wifiJam.isRunning
            ? 'Wi-Fi Jam Session (Live · PIN ${c.wifiJam.pin})'
            : 'Start Wi-Fi Jam Session',
        subtitle: 'Zero-install browser party queue for friends on your Wi-Fi',
        icon: Icons.group_rounded,
        accent: c.wifiJam.isRunning ? p.tealOffline : p.amberAccent,
        badge: c.wifiJam.isRunning ? 'Live' : 'Jam',
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showWifiJamSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: 'Studio Settings & Storage',
        subtitle: 'Streaming quality, stream volume balance, lossless folders, and cache',
        icon: Icons.settings_outlined,
        accent: p.inkMuted,
        onRun: () {
          final nav = Navigator.of(context);
          nav.pop();
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsScreen(controller: c),
            ),
          );
        },
      ),
      _PaletteAction(
        title: 'Hardware Equalizer & Bass Boost',
        subtitle: c.eqState.supported
            ? 'Native 5-band Android audio DSP and presets'
            : 'Audio DSP presets and system EQ guide',
        icon: Icons.equalizer_rounded,
        accent: c.eqState.enabled ? p.amberAccent : p.inkMuted,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showEqualizerSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: 'Taste Onboarding (10-second setup)',
        subtitle: 'Pick favorite genres and artists to seed Muse DJ right away',
        icon: Icons.auto_fix_high_rounded,
        accent: p.tealOffline,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showTasteOnboardingSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: 'Muse Pulse (Listening stats)',
        subtitle: 'Private on-device play counts, top artists, and rhythm',
        icon: Icons.insights_rounded,
        accent: p.tealOffline,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showListeningPulseSheet(rootCtx, c);
        },
      ),
      if (c.hasTrack)
        _PaletteAction(
          title: 'Share studio track card (PNG)',
          subtitle: 'Export a crisp Obsidian Studio track or lyric poster card',
          icon: Icons.ios_share_rounded,
          accent: p.amberAccent,
          onRun: () {
            final nav = Navigator.of(context);
            final rootCtx = nav.context;
            nav.pop();
            showShareTrackCardSheet(rootCtx, c);
          },
        ),
      _PaletteAction(
        title: 'Share Muse Pulse card (PNG)',
        subtitle: 'Export your top artists and listening rhythm poster card',
        icon: Icons.card_giftcard_rounded,
        accent: p.tealOffline,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showSharePulseCardSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: 'Import playlists (URL, CSV, or Wi-Fi)',
        subtitle: 'Sync playlists, liked songs, or Laptop <-> Phone Wi-Fi',
        icon: Icons.sync_rounded,
        accent: p.tealOffline,
        onRun: () {
          final nav = Navigator.of(context);
          nav.pop();
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => ImportSyncScreen(controller: c),
            ),
          );
        },
      ),
      if (c.hasTrack)
        _PaletteAction(
          title: 'Open Now Playing full stage',
          subtitle: 'Synced karaoke lyrics, waveform scrubber, A-B loop',
          icon: Icons.fullscreen_rounded,
          accent: p.amberAccent,
          badge: 'F',
          onRun: () {
            final nav = Navigator.of(context);
            final rootCtx = nav.context;
            nav.pop();
            openNowPlayingStage(rootCtx, c);
          },
        ),
      _PaletteAction(
        title: c.themeMode == ThemeMode.dark
            ? 'Switch to Alabaster Daylight theme'
            : 'Switch to Obsidian Studio theme',
        subtitle: 'Toggle light and dark studio modes',
        icon: c.themeMode == ThemeMode.dark
            ? Icons.light_mode_outlined
            : Icons.dark_mode_outlined,
        onRun: () {
          Navigator.of(context).pop();
          c.toggleThemeMode();
        },
      ),
      _PaletteAction(
        title: c.shuffle ? 'Disable Shuffle' : 'Enable Shuffle',
        subtitle: 'Randomize playback order in the active queue',
        icon: Icons.shuffle_rounded,
        accent: c.shuffle ? p.amberAccent : null,
        badge: 'S',
        onRun: () {
          Navigator.of(context).pop();
          c.toggleShuffle();
        },
      ),
      _PaletteAction(
        title: c.repeat ? 'Disable Repeat' : 'Enable Repeat',
        subtitle: 'Loop the current queue or track automatically',
        icon: Icons.repeat_rounded,
        accent: c.repeat ? p.amberAccent : null,
        badge: 'R',
        onRun: () {
          Navigator.of(context).pop();
          c.toggleRepeat();
        },
      ),
      _PaletteAction(
        title: c.autoplayEnabled
            ? 'Disable Autoplay similar tracks'
            : 'Enable Autoplay similar tracks',
        subtitle: 'Automatically queue similar music when your queue ends',
        icon: Icons.all_inclusive_rounded,
        accent: c.autoplayEnabled ? p.tealOffline : null,
        onRun: () {
          Navigator.of(context).pop();
          c.toggleAutoplay();
        },
      ),
      _PaletteAction(
        title: 'Playback speed (${c.playbackRate}x)',
        subtitle: 'Adjust tempo from 0.75x to 2.0x',
        icon: Icons.speed_rounded,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showPlaybackSpeedSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: c.sleepEndOfTrack
            ? 'Sleep timer (End of track)'
            : (c.sleepMinutesLeft > 0
                  ? 'Sleep timer (${c.sleepMinutesLeft}m remaining)'
                  : 'Set sleep timer'),
        subtitle: 'Pause automatically after a countdown',
        icon: Icons.bedtime_outlined,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showSleepTimerSheet(rootCtx, c);
        },
      ),
      _PaletteAction(
        title: c.crossfadeEnabled
            ? 'Crossfade (${c.crossfadeSeconds}s)'
            : 'Crossfade (Off)',
        subtitle: 'Choose Off, 3s, 5s, 8s, or 12s smooth track overlap',
        icon: Icons.waves_rounded,
        onRun: () {
          final nav = Navigator.of(context);
          final rootCtx = nav.context;
          nav.pop();
          showCrossfadeSheet(rootCtx, c);
        },
      ),
      if (MediaQuery.sizeOf(context).width >= 1180)
        _PaletteAction(
          title: c.showInspector
              ? 'Hide right Studio Panel'
              : 'Show right Studio Panel',
          subtitle: 'Live Now Playing, Lyrics & Queue sidebar on desktop',
          icon: Icons.view_sidebar_outlined,
          badge: 'I',
          onRun: () {
            Navigator.of(context).pop();
            c.toggleInspector();
          },
        ),
    ];

    for (final cmd in commands) {
      if (qLower.isEmpty ||
          cmd.title.toLowerCase().contains(qLower) ||
          cmd.subtitle.toLowerCase().contains(qLower)) {
        items.add(cmd);
      }
    }

    // 4. YouTube search jump when query is non-empty
    if (q.isNotEmpty) {
      items.add(
        _PaletteAction(
          title: 'Search YouTube for "$q"',
          subtitle: 'Stream or download new tracks from YouTube',
          icon: Icons.travel_explore_rounded,
          accent: p.cobaltStream,
          onRun: () {
            Navigator.of(context).pop();
            widget.onNavigate(1, focusSearch: false, initialQuery: q);
          },
        ),
      );
    }

    return items;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final canInspect = MediaQuery.sizeOf(context).width >= 1180;
    final q = _queryCtrl.text;
    if (_cachedQuery != q ||
        _cachedCanInspect != canInspect ||
        _cachedIsDark != p.isDark) {
      _cachedQuery = q;
      _cachedCanInspect = canInspect;
      _cachedIsDark = p.isDark;
      _cachedItems = _buildItems(context);
    }
    final items = _cachedItems;
    final safeSelected = items.isEmpty
        ? 0
        : _selectedIdx.clamp(0, items.length - 1);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () {
          if (items.isEmpty) return;
          final next = (safeSelected + 1) % items.length;
          setState(() => _selectedIdx = next);
          _scrollToSelected(next);
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp): () {
          if (items.isEmpty) return;
          final prev = (safeSelected - 1 + items.length) % items.length;
          setState(() => _selectedIdx = prev);
          _scrollToSelected(prev);
        },
      },
      child: Align(
        alignment: const Alignment(0, -0.35),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            MediaQuery.viewInsetsOf(context).bottom + 16,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620, maxHeight: 480),
            child: DoubleBezelFrame(
              outerRadius: MuseRadius.card + 4,
              child: Material(
                color: p.surface,
                borderRadius: BorderRadius.circular(MuseRadius.card),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.search_rounded,
                            color: p.amberAccent,
                            size: 22,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _queryCtrl,
                              autofocus: true,
                              style: Theme.of(context).textTheme.titleMedium,
                              decoration: InputDecoration(
                                hintText: 'Jump to any song, playlist, or studio command...',
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                              ),
                              onChanged: (_) =>
                                  setState(() => _selectedIdx = 0),
                              onSubmitted: (_) {
                                if (items.isNotEmpty) {
                                  items[safeSelected].onRun();
                                }
                              },
                            ),
                          ),
                          if (q.isNotEmpty)
                            IconButton(
                              tooltip: 'Clear query',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                Icons.close_rounded,
                                size: 17,
                                color: p.inkMuted,
                              ),
                              onPressed: () {
                                _queryCtrl.clear();
                                setState(() => _selectedIdx = 0);
                              },
                            ),
                          const SizedBox(width: 4),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => Navigator.of(context).pop(),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: p.surfaceElevated,
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(color: p.border),
                                ),
                                child: Text(
                                  'ESC',
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(fontSize: 10),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border),
                    Flexible(
                      child: items.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.all(28),
                              child: Text(
                                'No matching tracks or commands.',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            )
                          : ListView.builder(
                              controller: _scrollCtrl,
                              shrinkWrap: true,
                              itemExtent: _itemExtent(context),
                              padding: const EdgeInsets.symmetric(
                                vertical: 6,
                                horizontal: 6,
                              ),
                              itemCount: items.length,
                              itemBuilder: (ctx, i) {
                                final item = items[i];
                                final selected = i == safeSelected;
                                return Material(
                                  color: selected
                                      ? p.amberAccent.withValues(
                                          alpha: p.isDark ? 0.16 : 0.14,
                                        )
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(
                                    MuseRadius.tile,
                                  ),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(
                                      MuseRadius.tile,
                                    ),
                                    onTap: item.onRun,
                                    onHover: (hovering) {
                                      if (hovering && _selectedIdx != i) {
                                        setState(() => _selectedIdx = i);
                                      }
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 7,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            item.icon,
                                            size: 20,
                                            color:
                                                item.accent ??
                                                (selected
                                                    ? p.amberAccent
                                                    : p.inkMuted),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  item.title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: p.ink,
                                                    fontSize: 13.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                                Text(
                                                  item.subtitle,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(ctx)
                                                      .textTheme
                                                      .bodySmall
                                                      ?.copyWith(
                                                        fontSize: 11.5,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (item.badge != null)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 7,
                                                    vertical: 2,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: p.surfaceElevated,
                                                borderRadius:
                                                    BorderRadius.circular(5),
                                                border: Border.all(
                                                  color: p.border,
                                                ),
                                              ),
                                              child: Text(
                                                item.badge!,
                                                style: Theme.of(ctx)
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(fontSize: 10.5),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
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
        ),
      ),
    );
  }
}
