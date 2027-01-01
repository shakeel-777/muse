import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/dj_service.dart';
import '../services/lyrics_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/ambient_visualizer.dart';
import '../widgets/share_card.dart';
import '../widgets/sheets.dart';
import '../widgets/synced_lyrics_view.dart';
import '../widgets/tactile_widgets.dart';
import '../widgets/waveform_scrubber.dart';

class NowPlayingScreen extends StatefulWidget {
  final MuseController controller;

  const NowPlayingScreen({super.key, required this.controller});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  bool _mobileShowLyrics = false;
  bool _mountedMobileLyrics = false;
  int _desktopTab = 0; // 0 = Lyrics, 1 = Up Next, 2 = Radio
  final Set<int> _mountedDesktopTabs = {0};

  bool _previewLoading = false;
  LyricsResult _previewLyrics = const LyricsResult();
  String? _loadedPreviewFor;
  final ValueNotifier<int> _previewLineIdxNotifier = ValueNotifier(-1);
  String _previewPlainLine = '';

  final ValueNotifier<({double dy, bool dragging})> _dismissDragNotifier =
      ValueNotifier((dy: 0.0, dragging: false));

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.controller.positionNotifier.addListener(_onPositionChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.sizeOf(context).width < 840) {
      final title = widget.controller.nowPlayingTitle;
      if (title != null && title != _loadedPreviewFor) {
        _maybeLoadPreviewLyrics(title);
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.controller.positionNotifier.removeListener(_onPositionChanged);
    _previewLineIdxNotifier.dispose();
    _dismissDragNotifier.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (MediaQuery.sizeOf(context).width >= 840) return;
    final title = widget.controller.nowPlayingTitle;
    if (title == null || title.isEmpty) {
      if (_loadedPreviewFor != null) {
        _previewLineIdxNotifier.value = -1;
        setState(() {
          _loadedPreviewFor = null;
          _previewLoading = false;
          _previewLyrics = const LyricsResult();
          _previewPlainLine = '';
        });
      }
      return;
    }
    if (title != _loadedPreviewFor) {
      _maybeLoadPreviewLyrics(title);
    }
  }

  void _onPositionChanged() {
    if (!mounted || !_previewLyrics.hasSynced) return;
    if (MediaQuery.sizeOf(context).width >= 840 || _mobileShowLyrics) return;
    final idx = _computePreviewLineIndex(_previewLyrics);
    if (idx != _previewLineIdxNotifier.value) {
      _previewLineIdxNotifier.value = idx;
    }
  }

  Future<void> _maybeLoadPreviewLyrics(String? title) async {
    if (title == null || title.isEmpty) return;
    _loadedPreviewFor = title;
    final cached = LyricsService.peekCache(title);
    if (cached != null) {
      _applyPreviewLyrics(cached);
      return;
    }
    if (mounted) {
      _previewLineIdxNotifier.value = -1;
      setState(() {
        _previewLoading = true;
        _previewLyrics = const LyricsResult();
        _previewPlainLine = '';
      });
    }
    final res = await LyricsService.fetchLyrics(title);
    if (!mounted || _loadedPreviewFor != title) return;
    _applyPreviewLyrics(res);
  }

  void _applyPreviewLyrics(LyricsResult res) {
    final plainLine = res.hasPlain
        ? res.plain
              .split('\n')
              .firstWhere(
                (l) => l.trim().isNotEmpty,
                orElse: () => 'View lyrics',
              )
        : '';
    _previewLineIdxNotifier.value = res.hasSynced
        ? _computePreviewLineIndex(res)
        : -1;
    setState(() {
      _previewLyrics = res;
      _previewLoading = false;
      _previewPlainLine = plainLine;
    });
  }

  int _computePreviewLineIndex(LyricsResult lyrics) {
    if (!lyrics.hasSynced) return -1;
    final posMs = widget.controller.position.inMilliseconds;
    int idx = 0;
    for (int i = 0; i < lyrics.synced.length; i++) {
      if (lyrics.synced[i].timeMs <= posMs) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  int get _currentPreviewLineIndex => _computePreviewLineIndex(_previewLyrics);

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.keyF): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (c.hasTrack) c.togglePlayPause();
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (c.hasTrack) c.seekRelative(const Duration(seconds: 5));
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (c.hasTrack) c.seekRelative(const Duration(seconds: -5));
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () {
          if (c.hasTrack) c.playNext();
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () {
          if (c.hasTrack) c.playPrev();
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            c.setVolume(c.rawVolume + 0.05),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            c.setVolume(c.rawVolume - 0.05),
        const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () =>
            c.setVolume(c.rawVolume + 0.05),
        const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () =>
            c.setVolume(c.rawVolume - 0.05),
        const SingleActivator(LogicalKeyboardKey.keyM): () => c.toggleMute(),
        const SingleActivator(LogicalKeyboardKey.keyL): () {
          if (c.hasTrack) c.toggleLikeCurrent();
        },
        const SingleActivator(LogicalKeyboardKey.keyS): () => c.toggleShuffle(),
        const SingleActivator(LogicalKeyboardKey.keyR): () => c.toggleRepeat(),
      },
      child: Focus(
        autofocus: true,
        child: AnimatedBuilder(
          animation: c,
          builder: (context, _) {
            final p = context.muse;
            final width = MediaQuery.sizeOf(context).width;
            final isDesktopStage = width >= 840;
            final reduceMotion = MediaQuery.disableAnimationsOf(context);

            final tint1 = Color.lerp(
              p.frame,
              c.artPrimary,
              p.isDark ? 0.34 : 0.18,
            )!;
            final tint2 = Color.lerp(
              p.frame,
              c.artSecondary,
              p.isDark ? 0.22 : 0.10,
            )!;

            return Scaffold(
              backgroundColor: p.frame,
              body: Stack(
                children: [
                  Positioned.fill(
                    child: AnimatedContainer(
                      duration: reduceMotion ? Duration.zero : MuseMotion.stage,
                      curve: MuseMotion.easeOut,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [tint1, tint2, p.frame],
                          stops: const [0.0, 0.55, 1.0],
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            center: isDesktopStage
                                ? const Alignment(-0.48, -0.20)
                                : const Alignment(0.0, -0.42),
                            radius: 0.90,
                            colors: [
                              c.artPrimary.withValues(
                                alpha: p.isDark ? 0.20 : 0.12,
                              ),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  SafeArea(
                    child: isDesktopStage
                        ? _buildDesktopSplit(context, c)
                        : _buildMobileStage(context, c),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildDesktopSplit(BuildContext context, MuseController c) {
    final p = context.muse;
    final width = MediaQuery.sizeOf(context).width;
    final tightTopBar = width < 1020;
    final rawTitle = c.nowPlayingTitle ?? 'Nothing playing';
    _mountedDesktopTabs.add(_desktopTab);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Close stage (Esc)',
                icon: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: p.ink,
                  size: 28,
                ),
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    if (c.isDjActive && c.currentDjSet != null) ...[
                      GestureDetector(
                        onTap: () => showMuseDjSheet(context, c),
                        child: DjAvatarRing(
                          persona: c.djPersona,
                          size: 28,
                          isLive: true,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: ScaleOnPress(
                          onTap: () => showMuseDjSheet(context, c),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: p.amberAccent.withValues(
                                alpha: p.isDark ? 0.20 : 0.14,
                              ),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: p.amberAccent.withValues(alpha: 0.42),
                              ),
                            ),
                            child: Text(
                              c.djLoading
                                  ? 'Mixing...'
                                  : '${c.djPersona.displayName}: ${c.currentDjSet!.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.amberAccent,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (tightTopBar)
                        IconButton(
                          tooltip: 'Switch DJ vibe (Shift+J)',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.auto_awesome_rounded,
                            color: p.amberAccent,
                            size: 19,
                          ),
                          onPressed: c.djLoading
                              ? null
                              : () => triggerMuseDjWithFeedback(context, c),
                        )
                      else
                        StudioPillButton(
                          label: 'Switch vibe',
                          onTap: c.djLoading
                              ? null
                              : () => triggerMuseDjWithFeedback(context, c),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              StudioPillButton(
                icon: Icons.speed_rounded,
                label: '${c.playbackRate}x',
                active: c.playbackRate != 1.0,
                onTap: () => showPlaybackSpeedSheet(context, c),
              ),
              const SizedBox(width: 6),
              ABLoopPillButton(controller: c),
              const SizedBox(width: 6),
              if (c.hasSleepTimer)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: StudioPillButton(
                    icon: Icons.bedtime_outlined,
                    label: c.sleepEndOfTrack ? 'End' : '${c.sleepMinutesLeft}m',
                    active: true,
                    onTap: () => showSleepTimerSheet(context, c),
                  ),
                )
              else
                IconButton(
                  tooltip: 'Sleep timer',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.bedtime_outlined, color: p.inkMuted),
                  onPressed: () => showSleepTimerSheet(context, c),
                ),
              StudioPillButton(
                icon: Icons.waves_rounded,
                label: c.crossfadeEnabled ? '${c.crossfadeSeconds}s' : 'Off',
                active: c.crossfadeEnabled,
                activeColor: p.tealOffline,
                onTap: () => showCrossfadeSheet(context, c),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Share studio card',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.ios_share_rounded,
                  color: p.inkMuted,
                  size: 20,
                ),
                onPressed: c.hasTrack
                    ? () => showShareTrackCardSheet(context, c)
                    : null,
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 6, 28, 24),
            child: Row(
              children: [
                // Left 46%: Artwork + Track Info + Waveform + Transport + Volume
                Expanded(
                  flex: 46,
                  child: LayoutBuilder(
                    builder: (ctx, box) {
                      final artSide = math
                          .min(box.maxWidth - 44, box.maxHeight * 0.48)
                          .clamp(170.0, 370.0);
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildHeroArtwork(c, artSide),
                                const SizedBox(height: 22),
                                _buildTrackHeaderRow(context, c, rawTitle),
                                if (c.hasTrack &&
                                    (c.streamHealthLabel.isNotEmpty ||
                                        c.currentDjTrackReason != null)) ...[
                                  const SizedBox(height: 8),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        if (c.streamHealthLabel.isNotEmpty)
                                          StudioSignalBadge(controller: c),
                                        if (c.isDjActive &&
                                            c.currentDjTrackReason != null)
                                          _DjCuratorReasonPill(
                                            reason: c.currentDjTrackReason!,
                                            onTap: () =>
                                                showMuseDjSheet(context, c),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 14),
                                _buildWaveformAndTransport(
                                  context,
                                  c,
                                  compact: false,
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    IconButton(
                                      tooltip: c.isMuted ? 'Unmute' : 'Mute',
                                      visualDensity: VisualDensity.compact,
                                      icon: Icon(
                                        c.isMuted || c.volume == 0
                                            ? Icons.volume_off_rounded
                                            : Icons.volume_up_rounded,
                                        size: 19,
                                        color: p.inkMuted,
                                      ),
                                      onPressed: c.toggleMute,
                                    ),
                                    Expanded(
                                      child: Slider(
                                        value: c.volume,
                                        min: 0,
                                        max: 1,
                                        onChanged: c.setVolume,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 28),
                // Right 54%: Translucent Lyrics / Up Next / Similar Radio stage
                Expanded(
                  flex: 54,
                  child: Material(
                    color: p.canvas.withValues(alpha: p.isDark ? 0.62 : 0.78),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(MuseRadius.sheet),
                      side: BorderSide(color: p.bezelHighlight),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                          child: Row(
                            children: [
                              _StageTabPill(
                                label: 'Lyrics',
                                selected: _desktopTab == 0,
                                onTap: () => setState(() => _desktopTab = 0),
                              ),
                              const SizedBox(width: 6),
                              _StageTabPill(
                                label: 'Up next',
                                selected: _desktopTab == 1,
                                onTap: () => setState(() => _desktopTab = 1),
                              ),
                              const SizedBox(width: 6),
                              _StageTabPill(
                                label: 'Similar radio',
                                selected: _desktopTab == 2,
                                onTap: () => setState(() => _desktopTab = 2),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: p.border),
                        Expanded(
                          child: IndexedStack(
                            index: _desktopTab,
                            children: [
                              SyncedLyricsView(controller: c, compact: false),
                              _mountedDesktopTabs.contains(1)
                                  ? UpNextQueueList(
                                      controller: c,
                                      emptyTitle: 'Nothing queued next',
                                      emptyMessage: 'Tracks from your playlist or search results appear here.',
                                    )
                                  : const SizedBox.shrink(),
                              _mountedDesktopTabs.contains(2)
                                  ? (c.hasTrack
                                        ? RadioPanel(
                                            controller: c,
                                            seedTitle: rawTitle,
                                          )
                                        : const MuseStatusView(
                                            icon: Icons.radio_rounded,
                                            title: 'Nothing playing',
                                            message: 'Play a track to generate similar radio.',
                                          ))
                                  : const SizedBox.shrink(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileStage(BuildContext context, MuseController c) {
    final p = context.muse;
    final rawTitle = c.nowPlayingTitle ?? 'Nothing playing';
    if (_mobileShowLyrics) _mountedMobileLyrics = true;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final feedbackBanner = c.djFeedbackBanner;

    void onDragStart(DragStartDetails _) {
      if (!_mobileShowLyrics) {
        _dismissDragNotifier.value = (dy: 0.0, dragging: true);
      }
    }

    void onDragUpdate(DragUpdateDetails details) {
      if (_mobileShowLyrics) return;
      final cur = _dismissDragNotifier.value.dy;
      final next = (cur + (details.primaryDelta ?? 0)).clamp(0.0, 320.0);
      _dismissDragNotifier.value = (dy: next, dragging: true);
    }

    void onDragEnd(DragEndDetails details) {
      if (_mobileShowLyrics) return;
      final vy = details.primaryVelocity ?? 0;
      if (vy > 420 || _dismissDragNotifier.value.dy > 110) {
        Navigator.of(context).pop();
      } else {
        _dismissDragNotifier.value = (dy: 0.0, dragging: false);
      }
    }

    void onDragCancel() {
      if (_dismissDragNotifier.value.dy != 0 ||
          _dismissDragNotifier.value.dragging) {
        _dismissDragNotifier.value = (dy: 0.0, dragging: false);
      }
    }

    return ValueListenableBuilder<({double dy, bool dragging})>(
      valueListenable: _dismissDragNotifier,
      builder: (_, drag, child) => TweenAnimationBuilder<double>(
        tween: Tween<double>(end: drag.dy),
        duration: (drag.dragging || reduceMotion)
            ? Duration.zero
            : MuseMotion.medium,
        curve: MuseMotion.easeOut,
        builder: (_, dy, inner) {
          final dragRatio = (dy / 260).clamp(0.0, 1.0);
          final dragScale = 1.0 - (dragRatio * 0.06);
          return Transform.translate(
            offset: Offset(0, dy),
            child: Transform.scale(
              scale: dragScale,
              child: ClipRRect(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(dragRatio * 28),
                ),
                child: inner,
              ),
            ),
          );
        },
        child: child,
      ),
      child: Column(
        children: [
          // Scope vertical dismiss gesture strictly to header + artwork stage
          // so dragging the waveform scrubber or horizontal pills never conflicts.
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragStart: onDragStart,
            onVerticalDragUpdate: onDragUpdate,
            onVerticalDragEnd: onDragEnd,
            onVerticalDragCancel: onDragCancel,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: p.ink,
                      size: 30,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: p.surface.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _StageTabPill(
                                label: 'Stage',
                                selected: !_mobileShowLyrics,
                                compact: true,
                                onTap: () =>
                                    setState(() => _mobileShowLyrics = false),
                              ),
                              const SizedBox(width: 2),
                              _StageTabPill(
                                label: 'Lyrics',
                                selected: _mobileShowLyrics,
                                compact: true,
                                onTap: () =>
                                    setState(() => _mobileShowLyrics = true),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Similar radio',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.radio_rounded,
                      color: c.hasTrack
                          ? p.ink
                          : p.inkMuted.withValues(alpha: 0.4),
                      size: 21,
                    ),
                    onPressed: c.hasTrack
                        ? () => showRadioSheet(context, c, rawTitle)
                        : null,
                  ),
                  IconButton(
                    tooltip: 'Up next queue',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.queue_music_rounded,
                      color: p.ink,
                      size: 21,
                    ),
                    onPressed: () => showUpNextSheet(context, c),
                  ),
                ],
              ),
            ),
          ),

          Expanded(
            child: IndexedStack(
              index: _mobileShowLyrics ? 1 : 0,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragStart: onDragStart,
                  onVerticalDragUpdate: onDragUpdate,
                  onVerticalDragEnd: onDragEnd,
                  onVerticalDragCancel: onDragCancel,
                  child: LayoutBuilder(
                    builder: (ctx, box) {
                      final showLyricPreview = box.maxHeight >= 210;
                      final reservedH = showLyricPreview ? 104.0 : 20.0;
                      final rawSide = math.min(
                        box.maxWidth - 56,
                        box.maxHeight - reservedH,
                      );
                      final artSide = rawSide.clamp(96.0, 336.0);
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _buildHeroArtwork(c, artSide),
                            if (showLyricPreview)
                              _buildCompactLyricPreview(context, c),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                _mountedMobileLyrics
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Container(
                          decoration: BoxDecoration(
                            color: p.canvas.withValues(
                              alpha: p.isDark ? 0.68 : 0.80,
                            ),
                            borderRadius: BorderRadius.circular(
                              MuseRadius.card,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: SyncedLyricsView(controller: c, compact: true),
                        ),
                      )
                    : const SizedBox.shrink(),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildTrackHeaderRow(context, c, rawTitle),
                if (c.hasTrack &&
                    (c.streamHealthLabel.isNotEmpty ||
                        c.currentDjTrackReason != null)) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (c.streamHealthLabel.isNotEmpty)
                          StudioSignalBadge(controller: c, compact: true),
                        if (c.isDjActive && c.currentDjTrackReason != null)
                          _DjCuratorReasonPill(
                            reason: c.currentDjTrackReason!,
                            compact: true,
                            onTap: () => showMuseDjSheet(context, c),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                _buildWaveformAndTransport(context, c, compact: true),
                if (feedbackBanner != null && feedbackBanner.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: p.tealOffline.withValues(
                        alpha: p.isDark ? 0.20 : 0.12,
                      ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: p.tealOffline.withValues(alpha: 0.42),
                      ),
                    ),
                    child: Text(
                      feedbackBanner,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: p.ink,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (c.isDjActive) ...[
                        StudioPillButton(
                          icon: Icons.graphic_eq_rounded,
                          label: c.djPersona.displayName,
                          active: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          onTap: () => showMuseDjSheet(context, c),
                        ),
                        const SizedBox(width: 6),
                        StudioPillButton(
                          icon: c.currentDjFeedback == true
                              ? Icons.thumb_up_alt_rounded
                              : Icons.thumb_up_alt_outlined,
                          label: c.currentDjFeedback == true ? 'Liked' : 'More',
                          active: c.currentDjFeedback == true,
                          activeColor: p.tealOffline,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          onTap: () {
                            HapticFeedback.lightImpact();
                            c.giveDjFeedback(positive: true);
                          },
                        ),
                        const SizedBox(width: 6),
                        StudioPillButton(
                          icon: c.currentDjFeedback == false
                              ? Icons.thumb_down_alt_rounded
                              : Icons.thumb_down_alt_outlined,
                          label: 'Less',
                          active: c.currentDjFeedback == false,
                          activeColor: p.coralLiked,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          onTap: () {
                            HapticFeedback.lightImpact();
                            c.giveDjFeedback(positive: false);
                          },
                        ),
                        const SizedBox(width: 6),
                        StudioPillButton(
                          icon: Icons.auto_awesome_rounded,
                          label: c.djLoading ? 'Mixing' : 'Switch DJ',
                          active: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          onTap: c.djLoading
                              ? null
                              : () => triggerMuseDjWithFeedback(context, c),
                        ),
                        const SizedBox(width: 6),
                      ],
                      StudioPillButton(
                        icon: Icons.speed_rounded,
                        label: '${c.playbackRate}x',
                        active: c.playbackRate != 1.0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        onTap: () => showPlaybackSpeedSheet(context, c),
                      ),
                      const SizedBox(width: 6),
                      ABLoopPillButton(controller: c),
                      const SizedBox(width: 6),
                      StudioPillButton(
                        icon: Icons.bedtime_outlined,
                        label: c.sleepEndOfTrack
                            ? 'End'
                            : (c.sleepMinutesLeft > 0
                                  ? '${c.sleepMinutesLeft}m'
                                  : 'Sleep'),
                        active: c.hasSleepTimer,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        onTap: () => showSleepTimerSheet(context, c),
                      ),
                      const SizedBox(width: 6),
                      StudioPillButton(
                        icon: Icons.waves_rounded,
                        label: c.crossfadeEnabled
                            ? 'Fade ${c.crossfadeSeconds}s'
                            : 'No fade',
                        active: c.crossfadeEnabled,
                        activeColor: p.tealOffline,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        onTap: () => showCrossfadeSheet(context, c),
                      ),
                      const SizedBox(width: 6),
                      StudioPillButton(
                        icon: Icons.ios_share_rounded,
                        label: 'Share',
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        onTap: c.hasTrack
                            ? () {
                                final idx = _currentPreviewLineIndex;
                                final line =
                                    (_previewLyrics.hasSynced &&
                                        idx >= 0 &&
                                        idx < _previewLyrics.synced.length)
                                    ? _previewLyrics.synced[idx].text
                                    : null;
                                showShareTrackCardSheet(
                                  context,
                                  c,
                                  lyricLine: line,
                                );
                              }
                            : null,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroArtwork(MuseController c, double size) {
    final p = context.muse;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Center(
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            OverflowBox(
              maxWidth: size + 48,
              maxHeight: size + 48,
              child: AmbientStageVisualizer(
                isPlaying: c.isPlaying,
                primaryColor: c.artPrimary,
                secondaryColor: c.artSecondary,
                size: size + 48,
              ),
            ),
            AnimatedScale(
              scale: c.isPlaying ? 1.0 : 0.94,
              duration: reduceMotion ? Duration.zero : MuseMotion.stage,
              curve: MuseMotion.drawer,
              child: Hero(
                tag: 'album_art_${c.nowPlayingPath ?? "empty"}',
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color: (c.isPlaying ? c.artPrimary : Colors.black)
                            .withValues(alpha: p.isDark ? 0.36 : 0.20),
                        blurRadius: 38,
                        spreadRadius: 1,
                        offset: const Offset(0, 18),
                      ),
                    ],
                  ),
                  child: ArtworkTile(
                    cachedArtPath: c.nowPlayingArtPath,
                    networkUrl: c.currentStreamVideo?.thumbnails.highResUrl,
                    size: size,
                    radius: 18,
                    fallbackIcon: Icons.music_note_rounded,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactLyricPreview(BuildContext context, MuseController c) {
    final p = context.muse;
    return ValueListenableBuilder<int>(
      valueListenable: _previewLineIdxNotifier,
      builder: (_, lineIdx, _) {
        String preview;
        if (_previewLoading) {
          preview = 'Loading lyrics...';
        } else if (_previewLyrics.hasSynced) {
          final idx = lineIdx < 0 ? _currentPreviewLineIndex : lineIdx;
          preview = (idx >= 0 && idx < _previewLyrics.synced.length)
              ? _previewLyrics.synced[idx].text
              : '';
          if (preview.isEmpty) preview = 'Instrumental break';
        } else if (_previewPlainLine.isNotEmpty) {
          preview = _previewPlainLine;
        } else {
          preview = 'Tap to open lyrics';
        }

        return ScaleOnPress(
          onTap: () => setState(() => _mobileShowLyrics = true),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: p.surface.withValues(alpha: p.isDark ? 0.65 : 0.80),
              borderRadius: BorderRadius.circular(MuseRadius.pane),
            ),
            child: Row(
              children: [
                Icon(Icons.lyrics_outlined, size: 17, color: p.amberAccent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.ink,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(Icons.open_in_full_rounded, size: 15, color: p.inkMuted),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTrackHeaderRow(
    BuildContext context,
    MuseController c,
    String rawTitle,
  ) {
    final p = context.muse;
    final parsed = splitTrackArtistTitle(rawTitle);
    final meta = c.trackMetadataFor(rawTitle);
    final streamVideo = c.currentStreamVideo;
    final prog = streamVideo != null
        ? c.downloadProgressFor(streamVideo.id.value)
        : null;
    final showDownloadBtn = c.canDownloadCurrentTrack;
    final isDownloading = c.isCurrentTrackDownloading;
    final playlistEntry = c.likeKeyForCurrent();
    final primaryArtist = parsed.artist.split(',').first.trim();
    final hasArtistTracks =
        primaryArtist.isNotEmpty && c.tracksForArtist(primaryArtist).isNotEmpty;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                parsed.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontSize: 22),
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
                    [
                      if (parsed.artist.isNotEmpty)
                        parsed.artist
                      else
                        (c.nowPlayingArtist ?? 'Offline library'),
                      if (meta?.album?.isNotEmpty == true) meta!.album!,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(fontSize: 13, color: p.inkMuted),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (showDownloadBtn)
          isDownloading
              ? Padding(
                  padding: const EdgeInsets.all(10),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      value: (prog != null && prog >= 0.02) ? prog : null,
                      strokeWidth: 2.2,
                      color: p.tealOffline,
                    ),
                  ),
                )
              : IconButton(
                  tooltip: 'Save for offline',
                  icon: Icon(
                    Icons.download_for_offline_outlined,
                    color: p.tealOffline,
                  ),
                  onPressed: () => downloadCurrentTrackWithFeedback(context, c),
                ),
        if (playlistEntry.isNotEmpty)
          IconButton(
            tooltip: 'Add to playlist',
            icon: Icon(Icons.playlist_add_rounded, color: p.inkMuted),
            onPressed: () => showAddToPlaylistSheet(context, c, playlistEntry),
          ),
        IconButton(
          tooltip: c.isCurrentLiked ? 'Unlike (L)' : 'Like (L)',
          icon: Icon(
            c.isCurrentLiked
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            color: c.hasTrack
                ? (c.isCurrentLiked ? p.coralLiked : p.inkMuted)
                : p.inkMuted.withValues(alpha: 0.4),
          ),
          onPressed: c.hasTrack ? c.toggleLikeCurrent : null,
        ),
      ],
    );
  }

  Widget _buildWaveformAndTransport(
    BuildContext context,
    MuseController c, {
    required bool compact,
  }) {
    final p = context.muse;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MuseWaveformScrubber(
          controller: c,
          height: compact ? 38 : 44,
          showTimestamps: true,
          barCount: compact ? 44 : 56,
        ),
        SizedBox(height: compact ? 10 : 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: 'Shuffle (S)',
              icon: Icon(
                Icons.shuffle_rounded,
                color: c.shuffle ? p.amberAccent : p.inkMuted,
                size: 22,
              ),
              onPressed: c.toggleShuffle,
            ),
            IconButton(
              tooltip: 'Previous (Shift+Left)',
              icon: Icon(
                Icons.skip_previous_rounded,
                color: c.hasTrack ? p.ink : p.inkMuted.withValues(alpha: 0.45),
                size: 34,
              ),
              onPressed: c.hasTrack ? c.playPrev : null,
            ),
            Tooltip(
              message: c.isPlaying ? 'Pause (Space)' : 'Play (Space)',
              child: ScaleOnPress(
                onTap: c.hasTrack ? c.togglePlayPause : null,
                semanticLabel: c.isPlaying ? 'Pause' : 'Play',
                child: Container(
                  width: compact ? 62 : 66,
                  height: compact ? 62 : 66,
                  decoration: BoxDecoration(
                    color: c.hasTrack ? p.amberAccent : p.surfaceElevated,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: AnimatedSwitcher(
                    duration: MuseMotion.fast,
                    child: c.isBuffering
                        ? SizedBox(
                            key: const ValueKey('buf'),
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.5,
                              color: p.inkOnAccent,
                            ),
                          )
                        : Icon(
                            c.isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            key: ValueKey(c.isPlaying ? 'pause' : 'play'),
                            color: c.hasTrack ? p.inkOnAccent : p.inkMuted,
                            size: 34,
                          ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Next (Shift+Right)',
              icon: Icon(
                Icons.skip_next_rounded,
                color: c.hasTrack ? p.ink : p.inkMuted.withValues(alpha: 0.45),
                size: 34,
              ),
              onPressed: c.hasTrack ? c.playNext : null,
            ),
            IconButton(
              tooltip: 'Repeat (R)',
              icon: Icon(
                Icons.repeat_rounded,
                color: c.repeat ? p.amberAccent : p.inkMuted,
                size: 22,
              ),
              onPressed: c.toggleRepeat,
            ),
          ],
        ),
      ],
    );
  }
}

class _StageTabPill extends StatelessWidget {
  final String label;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  const _StageTabPill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return ScaleOnPress(
      onTap: onTap,
      child: AnimatedContainer(
        duration: MuseMotion.fast,
        curve: MuseMotion.easeOut,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 15,
          vertical: compact ? 6 : 8,
        ),
        decoration: BoxDecoration(
          color: selected ? p.amberAccent : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? p.inkOnAccent : p.inkMuted,
            fontWeight: FontWeight.w700,
            fontSize: compact ? 12.5 : 13,
          ),
        ),
      ),
    );
  }
}

class _DjCuratorReasonPill extends StatelessWidget {
  final String reason;
  final bool compact;
  final VoidCallback onTap;

  const _DjCuratorReasonPill({
    required this.reason,
    required this.onTap,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return ScaleOnPress(
      onTap: onTap,
      semanticLabel: 'Muse DJ pick reason: $reason',
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: compact ? 220 : 280),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 10,
            vertical: compact ? 3 : 4,
          ),
          decoration: BoxDecoration(
            color: p.amberAccent.withValues(alpha: p.isDark ? 0.16 : 0.12),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: p.amberAccent.withValues(alpha: 0.34),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                size: compact ? 11.5 : 12.5,
                color: p.amberAccent,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  reason,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.amberAccent,
                    fontSize: compact ? 10.5 : 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
