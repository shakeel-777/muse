import 'dart:io';

import 'package:flutter/material.dart';

import '../services/audio_fx_service.dart';
import '../services/dj_ai_host.dart';
import '../services/dj_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/desktop_player_dock.dart';
import '../widgets/jam_sheet.dart';
import '../widgets/mini_player.dart';
import '../widgets/onboarding_sheet.dart';
import '../widgets/sheets.dart';
import '../widgets/tactile_widgets.dart';

/// Complete Obsidian Studio Settings, Audio FX, Storage & Local Folder Manager.
class SettingsScreen extends StatefulWidget {
  final MuseController controller;

  const SettingsScreen({super.key, required this.controller});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  StorageUsageReport? _storage;
  bool _loadingStorage = true;
  bool _clearingCache = false;

  @override
  void initState() {
    super.initState();
    _refreshStorage();
  }

  Future<void> _refreshStorage() async {
    if (!mounted) return;
    setState(() => _loadingStorage = true);
    final report = await widget.controller.computeStorageUsage();
    if (!mounted) return;
    setState(() {
      _storage = report;
      _loadingStorage = false;
    });
  }

  Future<void> _promptAddFolder(BuildContext context) async {
    final added = await showDialog<String>(
      context: context,
      builder: (_) => const _AddFolderDialog(),
    );
    if (added == null || added.isEmpty) return;
    final ok = await widget.controller.addExtraMusicFolder(added);
    if (!context.mounted) return;
    showMuseSnackBar(
      context,
      ok
          ? 'Added folder and scanned local audio (.flac, .wav, .opus, .mp3, .m4a, .ogg)'
          : 'Folder does not exist or is already added',
      isError: !ok,
    );
    _refreshStorage();
  }

  String _eqPresetDisplayLabel(NativeEqState eq) {
    if (eq.activePresetId == 'custom') return 'Custom';
    for (final preset in EqPreset.studioPresets) {
      if (preset.id == eq.activePresetId) return preset.label;
    }
    return 'Custom';
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final isWide = MediaQuery.sizeOf(context).width >= 680;
    return AnimatedBuilder(
      animation: c,
      builder: (ctx, _) {
        final p = ctx.muse;
        final eq = c.eqState;

        return Scaffold(
          backgroundColor: p.canvas,
          appBar: AppBar(title: const Text('Studio Settings')),
          bottomNavigationBar: isWide
              ? DesktopPlayerDock(controller: c)
              : MiniPlayer(controller: c, safeBottom: true),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 36),
                children: [
                  // 1. Audio & Playback
                  _SectionHeading(label: 'Audio & Playback'),
                  _SettingsCard(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Streaming quality',
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Target bitrate for progressive streams.',
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final q in StreamQuality.values)
                                  StudioPillButton(
                                    label: q.label,
                                    active: c.streamQuality == q,
                                    onTap: () => c.setStreamQuality(q),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: p.border),
                      SwitchListTile(
                        dense: true,
                        title: const Text('Adaptive stream resilience'),
                        subtitle: const Text(
                          'Steps down bitrate on weak connections to prevent stalls.',
                        ),
                        value: c.adaptiveQualityEnabled,
                        onChanged: (_) => c.toggleAdaptiveQuality(),
                      ),
                      Divider(height: 1, color: p.border),
                      SwitchListTile(
                        dense: true,
                        title: const Text('Pre-buffer next track'),
                        subtitle: const Text(
                          'Warms the next song in RAM for gapless transitions.',
                        ),
                        value: c.prebufferNextEnabled,
                        onChanged: (_) => c.togglePrebufferNext(),
                      ),
                      Divider(height: 1, color: p.border),
                      SwitchListTile(
                        dense: true,
                        title: const Text('Stream volume balance'),
                        subtitle: const Text(
                          'Balances stream gain to match offline files smoothly.',
                        ),
                        value: c.loudnessNormEnabled,
                        onChanged: (_) => c.toggleLoudnessNorm(),
                      ),
                      Divider(height: 1, color: p.border),
                      ListTile(
                        leading: Icon(
                          Icons.waves_rounded,
                          color: p.tealOffline,
                        ),
                        title: const Text('Crossfade duration'),
                        subtitle: const Text(
                          'Smooth overlap between offline tracks and pre-resolved streams.',
                        ),
                        trailing: Text(
                          c.crossfadeEnabled ? '${c.crossfadeSeconds}s' : 'Off',
                          style: TextStyle(
                            color: p.amberAccent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        onTap: () => showCrossfadeSheet(ctx, c),
                      ),
                      Divider(height: 1, color: p.border),
                      ListTile(
                        leading: Icon(
                          Icons.equalizer_rounded,
                          color: eq.enabled && eq.supported
                              ? p.amberAccent
                              : p.inkMuted,
                        ),
                        title: const Text('Hardware Equalizer & Bass Boost'),
                        subtitle: Text(
                          eq.supported
                              ? (eq.enabled
                                    ? 'Active preset: ${_eqPresetDisplayLabel(eq)}'
                                    : 'Off (native 5-band Android audio DSP)')
                              : 'Native hardware EQ runs on Android; desktop uses system audio DSP',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => showEqualizerSheet(ctx, c),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // 2. Muse DJ 2.0 & Wi-Fi Jam
                  _SectionHeading(label: 'Muse DJ & Party'),
                  _SettingsCard(
                    children: [
                      ListTile(
                        leading: DjAvatarRing(
                          persona: c.djPersona,
                          size: 36,
                          isLive: c.isDjActive,
                        ),
                        title: Text('DJ Studio (${c.djPersona.displayName})'),
                        subtitle: Text(
                          '${c.djPersona.role} · Discovery ${(c.djDiscoveryLevel * 100).round()}%',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => showMuseDjSheet(ctx, c),
                      ),
                      Divider(height: 1, color: p.border),
                      ListTile(
                        leading: Icon(
                          Icons.psychology_alt_outlined,
                          color: c.djAiConfig.isConfigured
                              ? p.tealOffline
                              : p.inkMuted,
                        ),
                        title: const Text('Optional AI Host (Ollama / BYOK)'),
                        subtitle: Text(c.djAiConfig.provider.label),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => showDjAiSettingsSheet(ctx, c),
                      ),
                      Divider(height: 1, color: p.border),
                      ListTile(
                        leading: Icon(
                          Icons.group_rounded,
                          color: c.wifiJam.isRunning
                              ? p.tealOffline
                              : p.amberAccent,
                        ),
                        title: const Text('Wi-Fi Jam Session'),
                        subtitle: Text(
                          c.wifiJam.isRunning
                              ? 'Live at ${c.wifiJam.primaryUrl} (PIN ${c.wifiJam.pin})'
                              : 'Zero-install browser party queue for friends on your Wi-Fi',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => showWifiJamSheet(ctx, c),
                      ),
                      Divider(height: 1, color: p.border),
                      ListTile(
                        leading: Icon(
                          Icons.auto_fix_high_rounded,
                          color: p.amberAccent,
                        ),
                        title: const Text('Taste Onboarding'),
                        subtitle: const Text(
                          'Pick favorite genres & artists to seed Muse DJ instantly.',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => showTasteOnboardingSheet(ctx, c),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // 3. Local Library, Lossless FLAC Folders & Storage
                  _SectionHeading(label: 'Local Library & Storage'),
                  _SettingsCard(
                    children: [
                      ListTile(
                        leading: Icon(
                          Icons.create_new_folder_outlined,
                          color: p.tealOffline,
                        ),
                        title: const Text('Scan extra music folders'),
                        subtitle: const Text(
                          'Supports lossless .flac/.wav plus .opus, .mp3, .m4a, and .ogg.',
                        ),
                        trailing: TextButton(
                          onPressed: () => _promptAddFolder(ctx),
                          child: const Text('Add'),
                        ),
                      ),
                      if (c.extraMusicFolders.isNotEmpty) ...[
                        Divider(height: 1, color: p.border),
                        for (final folder in c.extraMusicFolders)
                          ListTile(
                            dense: true,
                            leading: Icon(
                              Icons.folder_outlined,
                              size: 18,
                              color: p.inkMuted,
                            ),
                            title: Text(
                              folder,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                            trailing: IconButton(
                              tooltip: 'Remove folder',
                              icon: Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: p.inkMuted,
                              ),
                              onPressed: () async {
                                await c.removeExtraMusicFolder(folder);
                                if (!mounted) return;
                                _refreshStorage();
                              },
                            ),
                          ),
                      ],
                      Divider(height: 1, color: p.border),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: _loadingStorage || _storage == null
                            ? const Center(
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Storage usage',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(ctx)
                                              .textTheme
                                              .titleMedium,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        StorageUsageReport.formatBytes(
                                          _storage!.totalBytes,
                                        ),
                                        style: TextStyle(
                                          color: p.amberAccent,
                                          fontWeight: FontWeight.w700,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Offline downloads: ${StorageUsageReport.formatBytes(_storage!.offlineBytes)} · '
                                    'Stream cache: ${StorageUsageReport.formatBytes(_storage!.streamCacheBytes)} · '
                                    'Cover art: ${StorageUsageReport.formatBytes(_storage!.artCacheBytes)} · '
                                    '${_storage!.cachedVideoIdCount} instant IDs cached',
                                    style: Theme.of(ctx).textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: 10),
                                  OutlinedButton.icon(
                                    onPressed: _clearingCache
                                        ? null
                                        : () async {
                                            setState(
                                              () => _clearingCache = true,
                                            );
                                            try {
                                              final freed = await c
                                                  .clearStreamCache();
                                              if (!mounted) return;
                                              await _refreshStorage();
                                              if (ctx.mounted) {
                                                showMuseSnackBar(
                                                  ctx,
                                                  'Cleared ${StorageUsageReport.formatBytes(freed)} of stream cache',
                                                );
                                              }
                                            } finally {
                                              if (mounted) {
                                                setState(
                                                  () => _clearingCache = false,
                                                );
                                              }
                                            }
                                          },
                                    icon: _clearingCache
                                        ? const SizedBox(
                                            width: 15,
                                            height: 15,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.cleaning_services_outlined,
                                            size: 17,
                                          ),
                                    label: Text(
                                      _clearingCache
                                          ? 'Clearing cache...'
                                          : 'Clear temporary stream cache',
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // 4. Appearance & About
                  _SectionHeading(label: 'Appearance & About'),
                  _SettingsCard(
                    children: [
                      SwitchListTile(
                        title: const Text('Obsidian Studio dark theme'),
                        subtitle: Text(
                          c.themeMode == ThemeMode.dark
                              ? 'Active: Obsidian Studio'
                              : 'Active: Alabaster Daylight',
                        ),
                        value: c.themeMode == ThemeMode.dark,
                        onChanged: (_) => c.toggleThemeMode(),
                      ),
                      Divider(height: 1, color: p.border),
                      const ListTile(
                        leading: MuseBrandMark(size: 30),
                        title: Text('Muse Studio v1.0.0'),
                        subtitle: Text(
                          'MIT Open Source · Offline-first · Zero accounts · Zero telemetry',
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
    );
  }
}

class _AddFolderDialog extends StatefulWidget {
  const _AddFolderDialog();

  @override
  State<_AddFolderDialog> createState() => _AddFolderDialogState();
}

class _AddFolderDialogState extends State<_AddFolderDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _ctrl.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add local music folder'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'Folder path',
          hintText: Platform.isWindows
              ? r'D:\Music\FLAC'
              : Platform.isAndroid
              ? '/storage/emulated/0/Music'
              : '/path/to/Music',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Add folder')),
      ],
    );
  }
}

/// Hardware Equalizer & Bass Boost bottom sheet (native 5-band Android DSP).
Future<void> showEqualizerSheet(
  BuildContext context,
  MuseController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => AnimatedBuilder(
      animation: controller,
      builder: (ctx, _) {
        final p = ctx.muse;
        final eq = controller.eqState;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Center(child: SheetHandle()),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Equalizer & Bass Boost',
                              style: Theme.of(ctx).textTheme.titleLarge,
                            ),
                            Text(
                              eq.supported
                                  ? 'Real-time native hardware audio DSP'
                                  : 'Hardware EQ is active on Android devices',
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      if (eq.supported)
                        Switch(
                          value: eq.enabled,
                          onChanged: controller.setEqEnabled,
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (!eq.supported)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated,
                        borderRadius: BorderRadius.circular(MuseRadius.pane),
                        border: Border.all(color: p.border),
                      ),
                      child: Text(
                        'Hardware 5-band Equalizer and Bass Boost run directly through Android AudioEffect DSP on phones and tablets. On Linux, Windows, and macOS, use Stream volume balance, Crossfade, or your OS audio mixer (EasyEffects / Equalizer APO).',
                        style: Theme.of(ctx).textTheme.bodySmall
                            ?.copyWith(height: 1.45),
                      ),
                    )
                  else ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final preset in EqPreset.studioPresets)
                          StudioPillButton(
                            label: preset.label,
                            active:
                                eq.enabled && eq.activePresetId == preset.id,
                            onTap: () => controller.applyEqPreset(preset),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    for (int i = 0; i < eq.bandLevels.length; i++)
                      Row(
                        children: [
                          SizedBox(
                            width: 54,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                i < eq.bandFreqsHz.length
                                    ? (eq.bandFreqsHz[i] >= 1000
                                          ? '${(eq.bandFreqsHz[i] / 1000).toStringAsFixed(1)}k'
                                          : '${eq.bandFreqsHz[i]}Hz')
                                    : 'B${i + 1}',
                                maxLines: 1,
                                softWrap: false,
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              value: eq.bandLevels[i]
                                  .clamp(eq.minLevel, eq.maxLevel)
                                  .toDouble(),
                              min: eq.minLevel.toDouble(),
                              max: eq.maxLevel.toDouble(),
                              onChanged: eq.enabled
                                  ? (v) =>
                                        controller.setEqBandLevel(i, v.round())
                                  : null,
                            ),
                          ),
                          SizedBox(
                            width: 50,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(
                                '${(eq.bandLevels[i] / 100).toStringAsFixed(1)}dB',
                                maxLines: 1,
                                softWrap: false,
                                textAlign: TextAlign.right,
                                style: Theme.of(ctx).textTheme.labelSmall,
                              ),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        SizedBox(
                          width: 54,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Bass',
                              maxLines: 1,
                              softWrap: false,
                              style: Theme.of(ctx).textTheme.labelSmall,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: eq.bassStrength.toDouble(),
                            min: 0,
                            max: 1000,
                            onChanged: eq.enabled
                                ? (v) => controller.setEqBassBoost(v.round())
                                : null,
                          ),
                        ),
                        SizedBox(
                          width: 50,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              '${(eq.bassStrength / 10).round()}%',
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.right,
                              style: Theme.of(ctx).textTheme.labelSmall,
                            ),
                          ),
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
    ),
  );
}

class _SectionHeading extends StatelessWidget {
  final String label;
  const _SectionHeading({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        label.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(letterSpacing: 0.85, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  final List<Widget> children;
  const _SettingsCard({required this.children});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(MuseRadius.card),
        side: BorderSide(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}
