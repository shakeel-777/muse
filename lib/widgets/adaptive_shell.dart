import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../screens/home_screen.dart';
import '../screens/import_sync_screen.dart';
import '../screens/library_screen.dart';
import '../screens/liked_songs_screen.dart';
import '../screens/playlist_detail_screen.dart';
import '../screens/playlists_screen.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../services/dj_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'command_palette.dart';
import 'desktop_player_dock.dart';
import 'jam_sheet.dart';
import 'mini_player.dart';
import 'sheets.dart';
import 'studio_inspector_panel.dart';
import 'tactile_widgets.dart';

class AdaptiveShell extends StatefulWidget {
  final MuseController controller;
  final bool enableConnectivityBanner;

  const AdaptiveShell({
    super.key,
    required this.controller,
    this.enableConnectivityBanner = true,
  });

  @override
  State<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<AdaptiveShell> {
  int _index = 0;
  final GlobalKey _pagesKey = GlobalKey();
  final FocusNode _shellFocusNode = FocusNode();
  final FocusNode _searchFocusNode = FocusNode();
  final ValueNotifier<String?> _externalSearchQuery = ValueNotifier(null);

  @override
  void dispose() {
    _shellFocusNode.dispose();
    _searchFocusNode.dispose();
    _externalSearchQuery.dispose();
    super.dispose();
  }

  DateTime? _lastLibraryTabLoad;

  void _navigateTo(
    int tabIndex, {
    bool focusSearch = false,
    String? initialQuery,
  }) {
    setState(() => _index = tabIndex);
    if (tabIndex == 2) {
      final now = DateTime.now();
      final stale =
          _lastLibraryTabLoad == null ||
          now.difference(_lastLibraryTabLoad!) > const Duration(seconds: 60);
      if (widget.controller.librarySongs.isEmpty || stale) {
        _lastLibraryTabLoad = now;
        widget.controller.loadLibrary();
      }
    }
    if (tabIndex == 1 && initialQuery != null && initialQuery.isNotEmpty) {
      _externalSearchQuery.value = initialQuery;
    }
    if (focusSearch && tabIndex == 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  void _openPalette() {
    showCommandPalette(context, widget.controller, onNavigate: _navigateTo);
  }

  bool get _isTypingInTextField {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    final ctx = focus.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool get _isInteractiveControlFocused {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    final w = ctx.widget;
    if (w is ButtonStyleButton ||
        w is Slider ||
        w is Switch ||
        w is Checkbox ||
        w is InkWell) {
      return true;
    }
    return ctx.findAncestorWidgetOfExactType<ButtonStyleButton>() != null ||
        ctx.findAncestorWidgetOfExactType<Slider>() != null ||
        ctx.findAncestorWidgetOfExactType<Switch>() != null;
  }

  KeyEventResult _handleGlobalKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final isTopRoute = ModalRoute.of(context)?.isCurrent ?? true;
    final key = event.logicalKey;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    if (ctrl && !alt && key == LogicalKeyboardKey.keyK && isTopRoute) {
      _openPalette();
      return KeyEventResult.handled;
    }

    if (!isTopRoute || ctrl || alt || _isTypingInTextField) {
      return KeyEventResult.ignored;
    }

    final c = widget.controller;
    final canInspect = MediaQuery.sizeOf(context).width >= 1180;
    if (key == LogicalKeyboardKey.slash) {
      _navigateTo(1, focusSearch: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyI && canInspect) {
      c.toggleInspector();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyQ && canInspect) {
      if (c.showInspector && c.inspectorTab == 2) {
        c.toggleInspector();
      } else {
        c.setInspectorTab(2);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF && c.hasTrack) {
      openNowPlayingStage(context, c);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space &&
        c.hasTrack &&
        !_isInteractiveControlFocused) {
      c.togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight && c.hasTrack) {
      if (shift) {
        c.playNext();
      } else {
        c.seekRelative(const Duration(seconds: 5));
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft && c.hasTrack) {
      if (shift) {
        c.playPrev();
      } else {
        c.seekRelative(const Duration(seconds: -5));
      }
      return KeyEventResult.handled;
    }
    if (shift && key == LogicalKeyboardKey.arrowUp) {
      c.setVolume(c.rawVolume + 0.05);
      return KeyEventResult.handled;
    }
    if (shift && key == LogicalKeyboardKey.arrowDown) {
      c.setVolume(c.rawVolume - 0.05);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      c.toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyL && c.hasTrack) {
      c.toggleLikeCurrent();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      c.toggleShuffle();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR) {
      c.toggleRepeat();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyJ) {
      if (shift) {
        triggerMuseDjWithFeedback(context, c, startFresh: !c.isDjActive);
      } else {
        showMuseDjSheet(context, c);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = context.muse;
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= 1040;
    final showRightPanel = width >= 1180;
    final isTablet = width >= 680 && width < 1040;
    final isMobile = width < 680;

    final pages = [
      HomeScreen(controller: c, onNavigate: _navigateTo),
      SearchScreen(
        controller: c,
        searchFocusNode: _searchFocusNode,
        externalQuery: _externalSearchQuery,
      ),
      LibraryScreen(controller: c, onNavigate: _navigateTo),
      PlaylistsScreen(controller: c),
    ];

    final mainContent = Column(
      children: [
        if (widget.enableConnectivityBanner) const _OfflineBanner(),
        BatchDownloadBanner(controller: c),
        AnimatedBuilder(
          animation: c,
          builder: (_, _) {
            final err = c.playbackError;
            if (err == null) return const SizedBox.shrink();
            return Material(
              color: p.danger.withValues(alpha: p.isDark ? 0.20 : 0.12),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      color: p.danger,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        err,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.ink,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: c.retryCurrentStream,
                      child: const Text('Retry'),
                    ),
                    IconButton(
                      tooltip: 'Dismiss',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 18, color: p.ink),
                      onPressed: c.clearPlaybackError,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        Expanded(
          child: IndexedStack(
            key: _pagesKey,
            index: _index,
            children: [
              for (int i = 0; i < pages.length; i++)
                TickerMode(enabled: _index == i, child: pages[i]),
            ],
          ),
        ),
      ],
    );

    if (isMobile) {
      return Focus(
        focusNode: _shellFocusNode,
        autofocus: true,
        onKeyEvent: _handleGlobalKey,
        child: Scaffold(
          backgroundColor: p.canvas,
          body: mainContent,
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MiniPlayer(controller: c),
              Container(
                decoration: BoxDecoration(
                  color: p.canvas,
                  border: Border(top: BorderSide(color: p.border)),
                ),
                child: SafeArea(
                  top: false,
                  child: NavigationBar(
                    height: 60,
                    backgroundColor: Colors.transparent,
                    surfaceTintColor: Colors.transparent,
                    indicatorColor: p.amberAccent.withValues(alpha: 0.16),
                    labelBehavior:
                        NavigationDestinationLabelBehavior.alwaysShow,
                    selectedIndex: _index,
                    onDestinationSelected: _navigateTo,
                    destinations: [
                      NavigationDestination(
                        icon: Icon(Icons.home_outlined, color: p.inkMuted),
                        selectedIcon: Icon(
                          Icons.home_rounded,
                          color: p.amberAccent,
                        ),
                        label: 'Home',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.search_rounded, color: p.inkMuted),
                        selectedIcon: Icon(
                          Icons.search_rounded,
                          color: p.amberAccent,
                        ),
                        label: 'Search',
                      ),
                      NavigationDestination(
                        icon: Icon(
                          Icons.library_music_outlined,
                          color: p.inkMuted,
                        ),
                        selectedIcon: Icon(
                          Icons.library_music_rounded,
                          color: p.amberAccent,
                        ),
                        label: 'Library',
                      ),
                      NavigationDestination(
                        icon: Icon(
                          Icons.queue_music_outlined,
                          color: p.inkMuted,
                        ),
                        selectedIcon: Icon(
                          Icons.queue_music_rounded,
                          color: p.amberAccent,
                        ),
                        label: 'Lists',
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Floating rounded multi-pane studio workspace
    return Focus(
      focusNode: _shellFocusNode,
      autofocus: true,
      onKeyEvent: _handleGlobalKey,
      child: Scaffold(
        backgroundColor: p.frame,
        body: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Row(
                  children: [
                    if (isDesktop) ...[
                      _DesktopSidebar(
                        controller: c,
                        selectedIndex: _index,
                        onSelectTab: _navigateTo,
                        onOpenPalette: _openPalette,
                      ),
                      const SizedBox(width: 8),
                    ] else if (isTablet) ...[
                      _CompactRail(
                        controller: c,
                        selectedIndex: _index,
                        onSelectTab: _navigateTo,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          color: p.canvas,
                          borderRadius: BorderRadius.circular(MuseRadius.pane),
                          border: Border.all(
                            color: p.border.withValues(alpha: 0.7),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: mainContent,
                      ),
                    ),
                    if (showRightPanel)
                      AnimatedBuilder(
                        animation: c,
                        builder: (_, _) => c.showInspector
                            ? Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: StudioInspectorPanel(controller: c),
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
              ),
            ),
            DesktopPlayerDock(controller: c),
          ],
        ),
      ),
    );
  }
}

class _OfflineBanner extends StatefulWidget {
  const _OfflineBanner();

  @override
  State<_OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<_OfflineBanner> {
  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  bool _isOffline = false;

  @override
  void initState() {
    super.initState();
    _initConnectivity();
  }

  Future<void> _initConnectivity() async {
    try {
      final initial = await _connectivity.checkConnectivity();
      if (!mounted) return;
      _applyResults(initial);
    } catch (_) {}

    if (!mounted) return;
    _sub = _connectivity.onConnectivityChanged.listen(
      _applyResults,
      onError: (_) {},
    );
  }

  void _applyResults(List<ConnectivityResult> results) {
    final offline =
        results.isNotEmpty &&
        results.every((r) => r == ConnectivityResult.none);
    if (mounted && offline != _isOffline) {
      setState(() => _isOffline = offline);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isOffline) return const SizedBox.shrink();
    final p = context.muse;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
      color: p.tealOffline.withValues(alpha: p.isDark ? 0.18 : 0.14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.cloud_off_rounded, size: 15, color: p.tealOffline),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              'Offline mode: downloaded library remains playable',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.ink,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  final MuseController controller;
  final int selectedIndex;
  final void Function(int) onSelectTab;
  final VoidCallback onOpenPalette;

  const _DesktopSidebar({
    required this.controller,
    required this.selectedIndex,
    required this.onSelectTab,
    required this.onOpenPalette,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Container(
      width: 228,
      decoration: BoxDecoration(
        color: p.canvas,
        borderRadius: BorderRadius.circular(MuseRadius.pane),
        border: Border.all(color: p.border.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 8, 10),
            child: Row(
              children: [
                const MuseBrandMark(size: 28),
                const SizedBox(width: 10),
                Text(
                  'Muse',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontSize: 18, letterSpacing: -0.5),
                ),
                const Spacer(),
                ThemeToggleButton(
                  controller: controller,
                  iconSize: 18,
                  compact: true,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: Material(
              color: p.surface,
              borderRadius: BorderRadius.circular(MuseRadius.tile),
              child: InkWell(
                borderRadius: BorderRadius.circular(MuseRadius.tile),
                onTap: onOpenPalette,
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded, size: 16, color: p.inkMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Quick jump',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.inkMuted, fontSize: 12.5),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          Platform.isMacOS ? '⌘K' : 'Ctrl+K',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(fontSize: 10),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              children: [
                _SidebarNavTile(
                  icon: Icons.home_rounded,
                  label: 'Home',
                  selected: selectedIndex == 0,
                  onTap: () => onSelectTab(0),
                ),
                _SidebarNavTile(
                  icon: Icons.search_rounded,
                  label: 'Search',
                  shortcut: '/',
                  selected: selectedIndex == 1,
                  onTap: () => onSelectTab(1),
                ),
                _SidebarNavTile(
                  icon: Icons.library_music_rounded,
                  label: 'Offline library',
                  selected: selectedIndex == 2,
                  onTap: () => onSelectTab(2),
                ),
                _SidebarNavTile(
                  icon: Icons.queue_music_rounded,
                  label: 'Playlists',
                  selected: selectedIndex == 3,
                  onTap: () => onSelectTab(3),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Divider(height: 1, color: p.border),
          Expanded(
            child: AnimatedBuilder(
              animation: controller,
              builder: (ctx, _) => ListView(
                padding: const EdgeInsets.fromLTRB(8, 10, 8, 12),
                children: [
                  _SidebarQuickTile(
                    leading: const LikedHeartIconBox(
                      size: 32,
                      radius: 6,
                      iconSize: 16,
                    ),
                    label: 'Liked songs',
                    count: controller.likedSongs.length,
                    onTap: () {
                      Navigator.of(ctx).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              LikedSongsScreen(controller: controller),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Playlists',
                          style: Theme.of(ctx).textTheme.labelSmall,
                        ),
                        IconButton(
                          tooltip: 'Create playlist',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 30,
                            minHeight: 30,
                          ),
                          padding: EdgeInsets.zero,
                          icon: Icon(
                            Icons.add_rounded,
                            size: 18,
                            color: p.inkMuted,
                          ),
                          onPressed: () =>
                              showCreatePlaylistDialog(ctx, controller),
                        ),
                      ],
                    ),
                  ),
                  if (controller.playlists.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Text(
                        'Create or import a playlist.',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    )
                  else
                    for (final name in controller.playlists)
                      _SidebarQuickTile(
                        leading: PlaylistMosaic(
                          name: name,
                          trackPaths: controller.tracksForPlaylist(name),
                          controller: controller,
                          size: 32,
                          radius: 6,
                        ),
                        label: name,
                        count: controller.tracksForPlaylist(name).length,
                        onTap: () {
                          Navigator.of(ctx).push(
                            MaterialPageRoute<void>(
                              builder: (_) => PlaylistDetailScreen(
                                controller: controller,
                                playlistName: name,
                              ),
                            ),
                          );
                        },
                      ),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: p.border),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
            child: AnimatedBuilder(
              animation: controller,
              builder: (ctx, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _SidebarNavTile(
                    icon: Icons.auto_awesome_rounded,
                    leadingOverride: DjAvatarRing(
                      persona: controller.djPersona,
                      size: 24,
                      isLive: controller.isDjActive,
                    ),
                    label: controller.isDjActive
                        ? '${controller.djPersona.displayName} (Live)'
                        : 'Muse DJ',
                    shortcut: 'J',
                    selected: controller.isDjActive,
                    onTap: () => showMuseDjSheet(ctx, controller),
                  ),
                  _SidebarNavTile(
                    icon: Icons.group_rounded,
                    label: controller.wifiJam.isRunning
                        ? 'Wi-Fi Jam (Live)'
                        : 'Wi-Fi Jam',
                    selected: controller.wifiJam.isRunning,
                    accentColor: controller.wifiJam.isRunning
                        ? p.tealOffline
                        : null,
                    onTap: () => showWifiJamSheet(ctx, controller),
                  ),
                  _SidebarNavTile(
                    icon: Icons.insights_rounded,
                    label: 'Muse Pulse',
                    selected: false,
                    onTap: () => showListeningPulseSheet(ctx, controller),
                  ),
                  _SidebarNavTile(
                    icon: Icons.sync_rounded,
                    label: 'Import & Sync',
                    selected: false,
                    onTap: () => Navigator.of(ctx).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            ImportSyncScreen(controller: controller),
                      ),
                    ),
                  ),
                  _SidebarNavTile(
                    icon: Icons.settings_outlined,
                    label: 'Settings',
                    selected: false,
                    onTap: () => Navigator.of(ctx).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SettingsScreen(controller: controller),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarNavTile extends StatelessWidget {
  final IconData icon;
  final Widget? leadingOverride;
  final String label;
  final String? shortcut;
  final bool selected;
  final Color? accentColor;
  final VoidCallback onTap;

  const _SidebarNavTile({
    required this.icon,
    this.leadingOverride,
    required this.label,
    required this.selected,
    required this.onTap,
    this.shortcut,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Material(
        color: selected ? p.surfaceElevated : Colors.transparent,
        borderRadius: BorderRadius.circular(MuseRadius.tile),
        child: InkWell(
          borderRadius: BorderRadius.circular(MuseRadius.tile),
          onTap: onTap,
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  leadingOverride ??
                      Icon(
                        icon,
                        size: 19,
                        color: selected
                            ? (accentColor ?? p.amberAccent)
                            : p.inkMuted,
                      ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? p.ink : p.inkMuted,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  if (shortcut != null)
                    Text(
                      shortcut!,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(fontSize: 10.5),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarQuickTile extends StatelessWidget {
  final Widget leading;
  final String label;
  final int count;
  final VoidCallback onTap;

  const _SidebarQuickTile({
    required this.leading,
    required this.label,
    required this.count,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(MuseRadius.tile),
      child: InkWell(
        borderRadius: BorderRadius.circular(MuseRadius.tile),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text('$count', style: Theme.of(context).textTheme.labelSmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _CompactRail extends StatelessWidget {
  final MuseController controller;
  final int selectedIndex;
  final void Function(int) onSelectTab;

  const _CompactRail({
    required this.controller,
    required this.selectedIndex,
    required this.onSelectTab,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Container(
      width: 74,
      decoration: BoxDecoration(
        color: p.canvas,
        borderRadius: BorderRadius.circular(MuseRadius.pane),
        border: Border.all(color: p.border.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          const SizedBox(height: 14),
          const MuseBrandMark(size: 30),
          const SizedBox(height: 12),
          Expanded(
            child: NavigationRail(
              backgroundColor: Colors.transparent,
              selectedIndex: selectedIndex,
              onDestinationSelected: onSelectTab,
              labelType: NavigationRailLabelType.all,
              indicatorColor: p.amberAccent.withValues(alpha: 0.16),
              selectedIconTheme: IconThemeData(color: p.amberAccent),
              unselectedIconTheme: IconThemeData(color: p.inkMuted),
              selectedLabelTextStyle: TextStyle(
                color: p.ink,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
              unselectedLabelTextStyle: TextStyle(
                color: p.inkMuted,
                fontSize: 10.5,
              ),
              destinations: const [
                NavigationRailDestination(
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home_rounded),
                  label: Text('Home'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.search_rounded),
                  selectedIcon: Icon(Icons.search_rounded),
                  label: Text('Search'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.library_music_outlined),
                  selectedIcon: Icon(Icons.library_music_rounded),
                  label: Text('Library'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.queue_music_outlined),
                  selectedIcon: Icon(Icons.queue_music_rounded),
                  label: Text('Lists'),
                ),
              ],
            ),
          ),
          Flexible(
            flex: 0,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 270),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedBuilder(
                      animation: controller,
                      builder: (ctx, _) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: controller.isDjActive
                                ? 'Muse DJ (Live)'
                                : 'Muse DJ (J)',
                            icon: Icon(
                              Icons.auto_awesome_rounded,
                              color: controller.isDjActive
                                  ? p.amberAccent
                                  : p.inkMuted,
                              size: 20,
                            ),
                            onPressed: () => showMuseDjSheet(ctx, controller),
                          ),
                          IconButton(
                            tooltip: controller.wifiJam.isRunning
                                ? 'Wi-Fi Jam (Live)'
                                : 'Wi-Fi Jam Session',
                            icon: Icon(
                              Icons.group_rounded,
                              color: controller.wifiJam.isRunning
                                  ? p.tealOffline
                                  : p.inkMuted,
                              size: 20,
                            ),
                            onPressed: () => showWifiJamSheet(ctx, controller),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Muse Pulse stats',
                      icon: Icon(
                        Icons.insights_rounded,
                        color: p.inkMuted,
                        size: 20,
                      ),
                      onPressed: () =>
                          showListeningPulseSheet(context, controller),
                    ),
                    IconButton(
                      tooltip: 'Import & Sync',
                      icon: Icon(
                        Icons.sync_rounded,
                        color: p.tealOffline,
                        size: 20,
                      ),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              ImportSyncScreen(controller: controller),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Studio Settings',
                      icon: Icon(
                        Icons.settings_outlined,
                        color: p.inkMuted,
                        size: 20,
                      ),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              SettingsScreen(controller: controller),
                        ),
                      ),
                    ),
                    ThemeToggleButton(controller: controller, iconSize: 19),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
