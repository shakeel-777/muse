import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/lyrics_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'tactile_widgets.dart';

/// Single source of truth for synced karaoke lyrics across NowPlayingScreen
/// and StudioInspectorPanel. Uses SingleChildScrollView + Column + GlobalKey
/// (never ListView.builder) so Scrollable.ensureVisible always works cleanly.
class SyncedLyricsView extends StatefulWidget {
  final MuseController controller;
  final bool compact;

  const SyncedLyricsView({
    super.key,
    required this.controller,
    this.compact = false,
  });

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  bool _loading = false;
  LyricsResult _lyrics = const LyricsResult();
  final ScrollController _scroll = ScrollController();
  final List<GlobalKey> _lineKeys = [];
  int _activeLine = -1;
  String? _loadedFor;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.controller.positionNotifier.addListener(_onPositionChanged);
    _maybeLoadLyrics(widget.controller.nowPlayingTitle);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.controller.positionNotifier.removeListener(_onPositionChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final title = widget.controller.nowPlayingTitle;
    if (title == null || title.isEmpty) {
      if (_loadedFor != null || _lyrics.hasSynced || _lyrics.hasPlain) {
        setState(() {
          _loadedFor = null;
          _loading = false;
          _lyrics = const LyricsResult();
          _lineKeys.clear();
          _activeLine = -1;
        });
      }
      return;
    }
    if (title != _loadedFor) {
      _maybeLoadLyrics(title);
    }
  }

  void _onPositionChanged() {
    if (!mounted || !_lyrics.hasSynced) return;
    final idx = _computeLineIndex();
    if (idx != _activeLine) {
      setState(() => _activeLine = idx);
      _scrollToLine(idx);
    }
  }

  Future<void> _maybeLoadLyrics(String? title) async {
    if (title == null || title.isEmpty) return;
    _loadedFor = title;

    final cached = LyricsService.peekCache(title);
    if (cached != null) {
      _applyLyrics(cached);
      return;
    }

    if (mounted) {
      setState(() {
        _loading = true;
        _lyrics = const LyricsResult();
        _lineKeys.clear();
        _activeLine = -1;
      });
    }
    final res = await LyricsService.fetchLyrics(title);
    if (!mounted || _loadedFor != title) return;
    _applyLyrics(res);
  }

  void _applyLyrics(LyricsResult res) {
    final idx = res.hasSynced ? _computeLineIndexFor(res) : -1;
    setState(() {
      _lyrics = res;
      _loading = false;
      _activeLine = idx;
      _lineKeys
        ..clear()
        ..addAll(List.generate(res.synced.length, (_) => GlobalKey()));
    });
    if (res.hasSynced) {
      _scrollToLine(idx);
    }
  }

  int _computeLineIndex() => _computeLineIndexFor(_lyrics);

  int _computeLineIndexFor(LyricsResult lyrics) {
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

  void _scrollToLine(int idx) {
    if (idx < 0 || idx >= _lineKeys.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || idx < 0 || idx >= _lineKeys.length) return;
      final ctx = _lineKeys[idx].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 280),
          alignment: 0.35,
          curve: MuseMotion.easeOut,
        );
      }
    });
  }

  void _copyLyrics() {
    final text = _lyrics.hasSynced
        ? _lyrics.synced
              .map((l) => l.text)
              .where((t) => t.isNotEmpty)
              .join('\n')
        : _lyrics.plain;
    if (text.trim().isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    showMuseSnackBar(context, 'Copied lyrics to clipboard');
  }

  Widget _buildSkeleton() {
    final hPad = widget.compact ? 18.0 : 28.0;
    final widths = [0.72, 0.56, 0.84, 0.48, 0.78, 0.62, 0.70];
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 28, hPad, 24),
      child: LayoutBuilder(
        builder: (_, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final f in widths)
              Padding(
                padding: EdgeInsets.symmetric(
                  vertical: widget.compact ? 9 : 12,
                ),
                child: StudioSkeletonBox(
                  width: (box.maxWidth * f).clamp(80.0, 420.0),
                  height: widget.compact ? 16 : 22,
                  radius: 6,
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = context.muse;

    if (!c.hasTrack) {
      return const MuseStatusView(
        icon: Icons.lyrics_outlined,
        title: 'No track active',
        message: 'Play a song to follow synced karaoke lyrics live here.',
      );
    }
    if (_loading) {
      return _buildSkeleton();
    }
    if (_lyrics.error != null) {
      return MuseStatusView(
        icon: Icons.lyrics_outlined,
        title: 'Lyrics unavailable',
        message: _lyrics.error!,
        actionLabel: 'Retry',
        onAction: () => _maybeLoadLyrics(c.nowPlayingTitle),
      );
    }

    Widget content;
    if (_lyrics.hasSynced) {
      final currentIdx = _activeLine < 0 ? _computeLineIndex() : _activeLine;
      final hPad = widget.compact ? 16.0 : 26.0;
      content = RepaintBoundary(
        child: ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0.0, 0.08, 0.88, 1.0],
          ).createShader(bounds),
          blendMode: BlendMode.dstIn,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(
              hPad,
              widget.compact ? 20 : 28,
              hPad,
              widget.compact ? 120 : 160,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: List.generate(_lyrics.synced.length, (i) {
                final line = _lyrics.synced[i];
                final isActive = i == currentIdx;
                final isPast = i < currentIdx;
                return InkWell(
                  key: _lineKeys.length > i ? _lineKeys[i] : null,
                  borderRadius: BorderRadius.circular(MuseRadius.tile),
                  onTap: () => c.seek(Duration(milliseconds: line.timeMs)),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: widget.compact ? 6 : 8,
                      vertical: widget.compact ? 7 : 9,
                    ),
                    child: AnimatedDefaultTextStyle(
                      duration: MuseMotion.fast,
                      curve: MuseMotion.easeOut,
                      style: TextStyle(
                        fontFamily: !widget.compact && isActive
                            ? MuseFonts.display
                            : MuseFonts.body,
                        color: isActive
                            ? p.amberAccent
                            : isPast
                            ? p.inkMuted.withValues(alpha: 0.42)
                            : p.ink.withValues(alpha: 0.74),
                        fontSize: widget.compact
                            ? (isActive ? 17.5 : 14.5)
                            : (isActive ? 26 : 19.5),
                        fontWeight: isActive
                            ? FontWeight.w800
                            : FontWeight.w500,
                        height: 1.38,
                      ),
                      child: Text(line.text.isEmpty ? '...' : line.text),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      );
    } else if (_lyrics.hasPlain) {
      content = SingleChildScrollView(
        padding: EdgeInsets.all(widget.compact ? 16 : 26),
        child: SelectableText(
          _lyrics.plain,
          style: TextStyle(
            color: p.ink.withValues(alpha: 0.88),
            fontSize: widget.compact ? 14.5 : 17.5,
            height: 1.8,
          ),
        ),
      );
    } else {
      return const MuseStatusView(
        icon: Icons.lyrics_outlined,
        title: 'No lyrics found',
        message: 'This track may be instrumental or missing from LRCLIB.',
      );
    }

    return Stack(
      children: [
        Positioned.fill(child: content),
        Positioned(
          top: 8,
          right: 8,
          child: Material(
            color: p.surfaceElevated.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: IconButton(
              tooltip: 'Copy lyrics',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.copy_rounded, size: 17, color: p.inkMuted),
              onPressed: _copyLyrics,
            ),
          ),
        ),
      ],
    );
  }
}
