import 'package:flutter/material.dart';

import '../screens/import_sync_screen.dart';
import '../services/dj_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import 'tactile_widgets.dart';

/// 10-second Day-1 Taste Onboarding sheet so brand-new users immediately
/// seed Taste Memory and launch a tailored Muse DJ session instead of staring
/// at an empty library.
Future<void> showTasteOnboardingSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => _TasteOnboardingSheet(controller: controller),
  );
}

class _TasteOnboardingSheet extends StatefulWidget {
  final MuseController controller;

  const _TasteOnboardingSheet({required this.controller});

  @override
  State<_TasteOnboardingSheet> createState() => _TasteOnboardingSheetState();
}

class _TasteOnboardingSheetState extends State<_TasteOnboardingSheet> {
  static const List<String> _genres = [
    'Electronic',
    'Indie',
    'Hip-Hop',
    'R&B / Soul',
    'Pop',
    'Synthwave',
    'Lo-Fi & Chill',
    'Rock',
    'Acoustic',
    'Jazz',
  ];

  static const List<String> _artists = [
    'Daft Punk',
    'The Weeknd',
    'Tame Impala',
    'Arctic Monkeys',
    'Billie Eilish',
    'Kendrick Lamar',
    'Frank Ocean',
    'Kavinsky',
    'Lana Del Rey',
    'Coldplay',
    'A. R. Rahman',
    'Fred again..',
  ];

  final Set<String> _selectedGenres = {};
  final Set<String> _selectedArtists = {};
  bool _launching = false;

  Future<void> _finish({required bool startDj}) async {
    setState(() => _launching = true);
    try {
      await widget.controller.applyOnboardingSeeds(
        genres: _selectedGenres.toList(),
        artists: _selectedArtists.toList(),
      );
      if (startDj &&
          (_selectedGenres.isNotEmpty || _selectedArtists.isNotEmpty)) {
        final prompt = _selectedArtists.isNotEmpty
            ? _selectedArtists.first
            : _selectedGenres.take(2).join(' ');
        await widget.controller.askMuseDj(prompt);
      }
      if (mounted) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        showMuseSnackBar(context, 'Could not finish setup: $e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _launching = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final totalPicked = _selectedGenres.length + _selectedArtists.length;

    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      minChildSize: 0.5,
      maxChildSize: 0.94,
      expand: false,
      builder: (_, scrollCtrl) => Column(
        children: [
          const SizedBox(height: 12),
          const SheetHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
            child: Row(
              children: [
                DjAvatarRing(
                  persona: widget.controller.djPersona,
                  size: 46,
                  isLive: true,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tune your Muse Studio',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        'Pick a few genres or artists so ${widget.controller.djPersona.displayName} knows your taste right away.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: p.border),
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
              children: [
                Text(
                  'Pick moods & genres',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final g in _genres)
                      StudioPillButton(
                        label: g,
                        active: _selectedGenres.contains(g),
                        activeColor: p.tealOffline,
                        onTap: () => setState(() {
                          if (!_selectedGenres.remove(g)) {
                            _selectedGenres.add(g);
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Text(
                  'Pick artists you enjoy',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final a in _artists)
                      StudioPillButton(
                        label: a,
                        active: _selectedArtists.contains(a),
                        activeColor: p.amberAccent,
                        onTap: () => setState(() {
                          if (!_selectedArtists.remove(a)) {
                            _selectedArtists.add(a);
                          }
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(MuseRadius.pane),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.sync_rounded, color: p.tealOffline, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Already have playlists or a CSV export?',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          final nav = Navigator.of(context);
                          nav.pop();
                          nav.push(
                            MaterialPageRoute<void>(
                              builder: (_) => ImportSyncScreen(
                                controller: widget.controller,
                              ),
                            ),
                          );
                        },
                        child: const Text('Import'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: p.border),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Row(
                children: [
                  TextButton(
                    onPressed: _launching
                        ? null
                        : () => _finish(startDj: false),
                    child: const Text('Skip'),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed: (_launching || totalPicked == 0)
                            ? null
                            : () => _finish(startDj: true),
                        icon: _launching
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.amberAccent,
                                ),
                              )
                            : const Icon(Icons.auto_awesome_rounded, size: 18),
                        label: Text(
                          totalPicked == 0
                              ? 'Pick at least 1'
                              : 'Launch Muse DJ ($totalPicked)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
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
