import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../services/dj_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'tactile_widgets.dart';

Future<String> _saveBoundaryAsPng(GlobalKey key, String filePrefix) async {
  final boundary =
      key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (boundary == null) {
    throw Exception('Card preview is not ready yet.');
  }
  final image = await boundary.toImage(pixelRatio: 3.0);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  if (byteData == null) {
    throw Exception('Failed to encode PNG image.');
  }

  Directory outDir;
  if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) {
      outDir = Directory(
        '$home${Platform.pathSeparator}Pictures${Platform.pathSeparator}Muse',
      );
    } else {
      final docs = await getApplicationDocumentsDirectory();
      outDir = Directory('${docs.path}${Platform.pathSeparator}MuseCards');
    }
  } else {
    final docs = await getApplicationDocumentsDirectory();
    outDir = Directory('${docs.path}${Platform.pathSeparator}MuseCards');
  }

  if (!await outDir.exists()) {
    await outDir.create(recursive: true);
  }
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final outPath =
      '${outDir.path}${Platform.pathSeparator}${filePrefix}_$stamp.png';
  final part = File('$outPath.part');
  await part.writeAsBytes(byteData.buffer.asUint8List());
  await safeReplaceFile(part, outPath);
  return outPath;
}

/// Opens a shareable Obsidian Studio Track / Lyric Quote poster card modal.
Future<void> showShareTrackCardSheet(
  BuildContext context,
  MuseController controller, {
  String? lyricLine,
}) async {
  final rawTitle = controller.nowPlayingTitle;
  if (!controller.hasTrack || rawTitle == null) return;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => _ShareTrackCardSheet(
      parentContext: context,
      controller: controller,
      rawTitle: rawTitle,
      initialQuote: lyricLine ?? '',
    ),
  );
}

class _ShareTrackCardSheet extends StatefulWidget {
  final BuildContext parentContext;
  final MuseController controller;
  final String rawTitle;
  final String initialQuote;

  const _ShareTrackCardSheet({
    required this.parentContext,
    required this.controller,
    required this.rawTitle,
    required this.initialQuote,
  });

  @override
  State<_ShareTrackCardSheet> createState() => _ShareTrackCardSheetState();
}

class _ShareTrackCardSheetState extends State<_ShareTrackCardSheet> {
  final GlobalKey _cardKey = GlobalKey();
  late final TextEditingController _quoteCtrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _quoteCtrl = TextEditingController(text: widget.initialQuote);
  }

  @override
  void dispose() {
    _quoteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final parsed = splitTrackArtistTitle(widget.rawTitle);
    final meta = widget.controller.trackMetadataFor(widget.rawTitle);
    final quote = _quoteCtrl.text.trim();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetHandle(),
              const SizedBox(height: 14),
              Text(
                'Share studio card',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 14),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: RepaintBoundary(
                  key: _cardKey,
                  child: _StudioTrackPoster(
                    controller: widget.controller,
                    title: parsed.title,
                    artist: parsed.artist.isNotEmpty
                        ? parsed.artist
                        : (widget.controller.nowPlayingArtist ??
                              'Offline library'),
                    album: meta?.album,
                    quote: quote,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _quoteCtrl,
                maxLines: 2,
                maxLength: 120,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Optional lyric or note on card',
                  hintText: 'Add a favorite line from this track...',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final text = quote.isNotEmpty
                            ? '"$quote" - ${parsed.title} (${parsed.artist})'
                            : 'Listening to ${songDisplayName(widget.rawTitle)} on Muse';
                        Clipboard.setData(ClipboardData(text: text));
                        if (widget.parentContext.mounted) {
                          showMuseSnackBar(
                            widget.parentContext,
                            'Copied track quote to clipboard',
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_rounded, size: 17),
                      label: const Text('Copy text'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _saving
                          ? null
                          : () async {
                              setState(() => _saving = true);
                              try {
                                final saved = await _saveBoundaryAsPng(
                                  _cardKey,
                                  'muse_track',
                                );
                                if (context.mounted) {
                                  Navigator.pop(context);
                                }
                                if (widget.parentContext.mounted) {
                                  showMuseSnackBar(
                                    widget.parentContext,
                                    'Saved PNG card to $saved',
                                  );
                                }
                              } catch (e) {
                                if (widget.parentContext.mounted) {
                                  showMuseSnackBar(
                                    widget.parentContext,
                                    'Could not save card: $e',
                                    isError: true,
                                  );
                                }
                              } finally {
                                if (mounted) {
                                  setState(() => _saving = false);
                                }
                              }
                            },
                      icon: _saving
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: p.inkOnAccent,
                              ),
                            )
                          : const Icon(Icons.download_rounded, size: 18),
                      label: Text(_saving ? 'Saving...' : 'Save PNG'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens a shareable Muse Pulse listening stats PNG poster card.
Future<void> showSharePulseCardSheet(
  BuildContext context,
  MuseController controller,
) async {
  final cardKey = GlobalKey();
  bool saving = false;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => StatefulBuilder(
      builder: (ctx, setSheetState) {
        final p = ctx.muse;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SheetHandle(),
                  const SizedBox(height: 14),
                  Text(
                    'Share Muse Pulse card',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 14),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: RepaintBoundary(
                      key: cardKey,
                      child: _StudioPulsePoster(controller: controller),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              setSheetState(() => saving = true);
                              try {
                                final saved = await _saveBoundaryAsPng(
                                  cardKey,
                                  'muse_pulse',
                                );
                                if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                                if (context.mounted) {
                                  showMuseSnackBar(
                                    context,
                                    'Saved Muse Pulse card to $saved',
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  showMuseSnackBar(
                                    context,
                                    'Could not save card: $e',
                                    isError: true,
                                  );
                                }
                              } finally {
                                if (ctx.mounted) {
                                  setSheetState(() => saving = false);
                                }
                              }
                            },
                      icon: saving
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: p.inkOnAccent,
                              ),
                            )
                          : const Icon(Icons.download_rounded, size: 18),
                      label: Text(saving ? 'Saving...' : 'Save Pulse PNG'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _StudioTrackPoster extends StatelessWidget {
  final MuseController controller;
  final String title;
  final String artist;
  final String? album;
  final String quote;

  const _StudioTrackPoster({
    required this.controller,
    required this.title,
    required this.artist,
    this.album,
    required this.quote,
  });

  @override
  Widget build(BuildContext context) {
    final tint = controller.artPrimary;
    return Container(
      width: 312,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(const Color(0xFF0E0F14), tint, 0.30)!,
            const Color(0xFF0A0B0F),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ArtworkTile(
                cachedArtPath: controller.nowPlayingArtPath,
                networkUrl:
                    controller.currentStreamVideo?.thumbnails.highResUrl,
                size: 72,
                radius: 10,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: MuseFonts.display,
                        color: Color(0xFFF8F8FA),
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        artist,
                        if (album != null && album!.isNotEmpty) album!,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: MuseFonts.body,
                        color: Color(0xFFA8A8B6),
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (quote.isNotEmpty) ...[
            const SizedBox(height: 18),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFFF5B73B).withValues(alpha: 0.30),
                ),
              ),
              child: Text(
                '"$quote"',
                style: const TextStyle(
                  fontFamily: MuseFonts.display,
                  color: Color(0xFFF8F8FA),
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          // Signature miniature acoustic bar accent
          Row(
            children: List.generate(26, (i) {
              final h = 6.0 + 14.0 * ((math.sin(i * 0.65) + 1) / 2);
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1.5),
                  child: Container(
                    height: h,
                    decoration: BoxDecoration(
                      color: i < 14
                          ? const Color(0xFFF5B73B)
                          : Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const MuseBrandMark(size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Muse Studio',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: MuseFonts.display,
                    color: Color(0xFFF8F8FA),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  controller.isDjActive && controller.currentDjSet != null
                      ? 'DJ: ${controller.djPersona.displayName}'
                      : 'Offline-first',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontFamily: MuseFonts.body,
                    color: Color(0xFFF5B73B),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StudioPulsePoster extends StatelessWidget {
  final MuseController controller;

  const _StudioPulsePoster({required this.controller});

  @override
  Widget build(BuildContext context) {
    final stats = controller.listeningStats;
    final maxBucket = stats.hourBuckets.fold<int>(0, math.max);

    return Container(
      width: 312,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1B1612), Color(0xFF0C0D12), Color(0xFF0E1918)],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'MUSE PULSE',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: MuseFonts.body,
                    color: Color(0xFFF5B73B),
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  stats.peakPeriodLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontFamily: MuseFonts.body,
                    color: Color(0xFF34D399),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${stats.totalPlays}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: MuseFonts.display,
                        color: Color(0xFFF8F8FA),
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Text(
                      'Total plays',
                      style: TextStyle(
                        color: Color(0xFF9B9BA8),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stats.totalListenSeconds > 0
                          ? stats.formattedListenTime
                          : '${stats.uniqueTracksPlayed}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: MuseFonts.display,
                        color: Color(0xFFF5B73B),
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      stats.totalListenSeconds > 0
                          ? 'Listen time'
                          : 'Unique tracks',
                      style: const TextStyle(
                        color: Color(0xFF9B9BA8),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 36,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (int h = 0; h < 24; h++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1),
                      child: FractionallySizedBox(
                        heightFactor: maxBucket > 0
                            ? (0.16 + 0.84 * (stats.hourBuckets[h] / maxBucket))
                                  .clamp(0.16, 1.0)
                            : 0.16,
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          decoration: BoxDecoration(
                            color: maxBucket > 0 && h == stats.peakHour
                                ? const Color(0xFFF5B73B)
                                : Colors.white.withValues(
                                    alpha: stats.hourBuckets[h] > 0
                                        ? 0.48
                                        : 0.16,
                                  ),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (stats.topArtists.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text(
              'TOP ARTISTS',
              style: TextStyle(
                color: Color(0xFF9B9BA8),
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.9,
              ),
            ),
            const SizedBox(height: 6),
            for (int i = 0; i < stats.topArtists.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2.5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 18,
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(
                          color: i == 0
                              ? const Color(0xFFF5B73B)
                              : const Color(0xFF9B9BA8),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        stats.topArtists[i].artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFF8F8FA),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${stats.topArtists[i].plays}',
                      style: const TextStyle(
                        color: Color(0xFF9B9BA8),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 16),
          const Row(
            children: [
              MuseBrandMark(size: 22),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Muse Studio',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: MuseFonts.display,
                    color: Color(0xFFF8F8FA),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              SizedBox(width: 8),
              Flexible(
                child: Text(
                  '100% On-Device',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    color: Color(0xFF34D399),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
