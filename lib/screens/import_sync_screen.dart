import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/import_service.dart';
import '../services/lan_sync_service.dart';
import '../services/youtube_service.dart';
import '../state/muse_controller.dart';
import '../theme/muse_theme.dart';
import '../widgets/desktop_player_dock.dart';
import '../widgets/mini_player.dart';
import '../widgets/tactile_widgets.dart';

enum _ImportTarget { playlist, liked }

class ImportSyncScreen extends StatefulWidget {
  final MuseController controller;
  final int initialTab;
  final String? initialUrl;

  const ImportSyncScreen({
    super.key,
    required this.controller,
    this.initialTab = 0,
    this.initialUrl,
  });

  @override
  State<ImportSyncScreen> createState() => _ImportSyncScreenState();
}

class _ImportSyncScreenState extends State<ImportSyncScreen> {
  // Tab 1: URL import
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _urlPlaylistNameCtrl = TextEditingController();
  bool _urlLoading = false;
  String? _urlError;
  ImportBatchResult? _urlResult;
  _ImportTarget _urlTarget = _ImportTarget.playlist;
  bool _keepLinked = true;

  // Tab 2: CSV / Bulk list import
  final TextEditingController _csvPathCtrl = TextEditingController();
  final TextEditingController _bulkTextCtrl = TextEditingController();
  final TextEditingController _bulkPlaylistNameCtrl = TextEditingController(
    text: 'Imported Playlist',
  );
  List<File> _discoveredCsvs = [];
  List<ImportedTrack> _bulkTracks = [];
  String? _loadedCsvFileName;
  _ImportTarget _bulkTarget = _ImportTarget.playlist;
  String? _bulkError;

  // Tab 3: Laptop <-> Phone Wi-Fi & JSON Sync
  final TextEditingController _peerAddrCtrl = TextEditingController();
  final TextEditingController _peerPinCtrl = TextEditingController();
  final TextEditingController _jsonImportCtrl = TextEditingController();
  bool _transferAudioFiles = true;
  bool _lanSyncing = false;
  bool _importing = false;
  bool _togglingLanServer = false;
  bool _mergingJson = false;
  double _lanProgress = 0;
  String _lanStatus = '';
  String? _lanError;
  LanSyncReport? _lastReport;

  @override
  void initState() {
    super.initState();
    _scanDownloadCsvs();
    final preset = widget.initialUrl?.trim();
    if (preset != null && preset.isNotEmpty) {
      _urlCtrl.text = preset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fetchUrl();
      });
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _urlPlaylistNameCtrl.dispose();
    _csvPathCtrl.dispose();
    _bulkTextCtrl.dispose();
    _bulkPlaylistNameCtrl.dispose();
    _peerAddrCtrl.dispose();
    _peerPinCtrl.dispose();
    _jsonImportCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanDownloadCsvs() async {
    final dirs = <String>[];
    final sep = Platform.pathSeparator;
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) {
      dirs.add('$home${sep}Downloads');
      dirs.add('$home${sep}Music');
    }
    if (Platform.isAndroid) {
      dirs.add('/storage/emulated/0/Download');
    }

    final found = <({File file, DateTime modified})>[];
    final seen = <String>{};
    for (final d in dirs) {
      try {
        final dir = Directory(d);
        if (!await dir.exists()) continue;
        await for (final entity in dir.list()) {
          if (entity is File &&
              entity.path.toLowerCase().endsWith('.csv') &&
              seen.add(entity.path)) {
            DateTime modified = DateTime.fromMillisecondsSinceEpoch(0);
            try {
              modified = (await entity.stat()).modified;
            } catch (_) {}
            found.add((file: entity, modified: modified));
          }
        }
      } catch (_) {}
    }

    found.sort((a, b) => b.modified.compareTo(a.modified));

    if (mounted) {
      setState(
        () => _discoveredCsvs = found.take(8).map((e) => e.file).toList(),
      );
    }
  }

  Future<void> _fetchUrl() async {
    if (_urlLoading) return;
    final raw = _urlCtrl.text.trim();
    if (raw.isEmpty) return;
    setState(() {
      _urlLoading = true;
      _urlError = null;
      _urlResult = null;
    });
    try {
      final batch = await ImportService.importFromUrl(raw);
      if (!mounted) return;
      setState(() {
        _urlResult = batch;
        _urlPlaylistNameCtrl.text = batch.suggestedName;
        _urlLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _urlError = e.toString().replaceFirst(RegExp(r'^.*Exception:\s*'), '');
        _urlLoading = false;
      });
    }
  }

  Future<void> _commitTracksImport({
    required List<ImportedTrack> tracks,
    required _ImportTarget target,
    required String playlistName,
    required String fallbackPlaylistName,
    required bool downloadAll,
    String? sourceUrl,
  }) async {
    if (tracks.isEmpty || _importing) return;
    setState(() => _importing = true);
    final c = widget.controller;
    try {
      if (target == _ImportTarget.liked) {
        final added = await c.importTracksIntoLiked(tracks);
        if (downloadAll) {
          c.startBatchDownload(
            label: 'Liked songs',
            tracks: tracks,
            updateLiked: true,
          );
        }
        if (!mounted) return;
        _showSnack(
          downloadAll
              ? 'Added $added tracks to Liked songs. Downloading offline in background.'
              : 'Added $added tracks to Liked songs. Tap any track to stream instantly.',
        );
        return;
      }

      final name = playlistName.trim().isEmpty
          ? fallbackPlaylistName
          : playlistName.trim();
      final added = await c.importTracksIntoPlaylist(
        playlistName: name,
        tracks: tracks,
        sourceUrl: sourceUrl,
      );
      if (downloadAll) {
        c.startBatchDownload(label: name, tracks: tracks, playlistName: name);
      }
      if (!mounted) return;
      _showSnack(
        downloadAll
            ? 'Imported $added tracks into "$name". Downloading offline in background.'
            : 'Imported $added tracks into "$name". Ready to stream now.',
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _loadCsvFile(String path) async {
    final cleanPath = path.trim();
    if (cleanPath.isEmpty) return;
    try {
      final file = File(cleanPath);
      if (!await file.exists()) {
        if (!mounted) return;
        setState(() => _bulkError = 'File not found: $cleanPath');
        return;
      }
      final content = await file.readAsString();
      final parsed = ImportService.parseCsvOrText(content);
      final fileName = file.path.replaceAll('\\', '/').split('/').last;
      final baseName = fileName
          .replaceAll(RegExp(r'\.csv$', caseSensitive: false), '')
          .replaceAll('_', ' ')
          .trim();
      if (!mounted) return;
      setState(() {
        _csvPathCtrl.text = cleanPath;
        _loadedCsvFileName = fileName;
        // Keep text box untouched for large files so Parse list cannot truncate them.
        if (content.length <= 24000) {
          _bulkTextCtrl.text = content;
        } else {
          _bulkTextCtrl.clear();
        }
        _bulkTracks = parsed;
        if (baseName.isNotEmpty) _bulkPlaylistNameCtrl.text = baseName;
        _bulkError = parsed.isEmpty ? 'No tracks found in that file.' : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _bulkError = 'Could not read file: $e');
    }
  }

  void _parseBulkInput() {
    final parsed = ImportService.parseCsvOrText(_bulkTextCtrl.text);
    setState(() {
      _loadedCsvFileName = null;
      _bulkTracks = parsed;
      _bulkError = parsed.isEmpty
          ? 'No tracks detected. Paste Exportify CSV or one "Artist - Song" per line.'
          : null;
    });
  }

  void _applyPeerInput(String raw) {
    final parsed = LanSyncService.parsePeerInput(
      raw,
      rawPin: _peerPinCtrl.text,
    );
    _peerAddrCtrl.text = parsed.hostAndPort;
    if (parsed.extractedPin != null && parsed.extractedPin!.isNotEmpty) {
      _peerPinCtrl.text = parsed.extractedPin!;
    }
  }

  Future<void> _runLanSync() async {
    if (_lanSyncing) return;
    final parsed = LanSyncService.parsePeerInput(
      _peerAddrCtrl.text,
      rawPin: _peerPinCtrl.text,
    );
    final hostAndPort = parsed.hostAndPort;
    final pin = parsed.extractedPin ?? _peerPinCtrl.text.trim();
    if (!LanSyncService.isValidHostAndPort(hostAndPort)) {
      setState(() {
        _lanError =
            'Enter a valid Host IP:Port (for example 192.168.1.10:47892).';
      });
      return;
    }
    _peerAddrCtrl.text = hostAndPort;
    if (parsed.extractedPin != null && parsed.extractedPin!.isNotEmpty) {
      _peerPinCtrl.text = parsed.extractedPin!;
    }
    if (pin.length != 6) {
      setState(() {
        _lanError = 'Enter the exact 6-digit pairing PIN shown on the host.';
      });
      return;
    }

    setState(() {
      _lanSyncing = true;
      _lanProgress = 0;
      _lanStatus = 'Connecting...';
      _lanError = null;
      _lastReport = null;
    });

    try {
      final report = await widget.controller.syncWithLanPeer(
        hostAndPort: hostAndPort,
        pin: pin,
        transferAudioFiles: _transferAudioFiles,
        onProgress: (status, prog) {
          if (!mounted) return;
          setState(() {
            _lanStatus = status;
            _lanProgress = prog;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _lanSyncing = false;
        _lanProgress = 1.0;
        _lanStatus = 'Sync complete';
        _lastReport = report;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _lanSyncing = false;
        _lanError = e.toString().replaceFirst(RegExp(r'^.*Exception:\s*'), '');
      });
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    showMuseSnackBar(context, msg, isError: isError);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final isWide = MediaQuery.sizeOf(context).width >= 680;

    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTab.clamp(0, 2),
      child: AnimatedBuilder(
        animation: c,
        builder: (context, _) {
          final p = context.muse;
          return Scaffold(
            appBar: AppBar(
              title: const Text('Import & Sync'),
              bottom: TabBar(
                labelColor: p.amberAccent,
                unselectedLabelColor: p.inkMuted,
                indicatorColor: p.amberAccent,
                tabs: const [
                  Tab(icon: Icon(Icons.link_rounded), text: 'Playlist URL'),
                  Tab(
                    icon: Icon(Icons.table_chart_outlined),
                    text: 'CSV / List',
                  ),
                  Tab(icon: Icon(Icons.wifi_rounded), text: 'Device Sync'),
                ],
              ),
            ),
            bottomNavigationBar: isWide
                ? DesktopPlayerDock(controller: c)
                : MiniPlayer(controller: c, safeBottom: true),
            body: Column(
              children: [
                BatchDownloadBanner(controller: c),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 960),
                      child: TabBarView(
                        children: [
                          _buildUrlTab(context),
                          _buildCsvTab(context),
                          _buildDeviceSyncTab(context),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildUrlTab(BuildContext context) {
    final p = context.muse;
    final res = _urlResult;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _SectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Import from public playlist link',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Paste any public playlist, album, or track URL (Spotify or YouTube). No login or API key needed.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _urlCtrl,
                      decoration: InputDecoration(
                        hintText: 'https://open.spotify.com/playlist/...',
                        prefixIcon: const Icon(Icons.link_rounded),
                        suffixIcon: IconButton(
                          tooltip: 'Paste from clipboard',
                          icon: const Icon(Icons.content_paste_rounded),
                          onPressed: () async {
                            final data = await Clipboard.getData('text/plain');
                            if (!mounted || data?.text == null) return;
                            setState(() {
                              _urlCtrl.text = data!.text!.trim();
                              _urlError = null;
                            });
                          },
                        ),
                      ),
                      onSubmitted: (_) => _fetchUrl(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _urlLoading ? null : _fetchUrl,
                    child: _urlLoading
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.amberAccent,
                            ),
                          )
                        : const Text('Fetch'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Tip: For private liked-song collections, export a standard CSV (for example via exportify.net) and open the CSV / List tab.',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: p.amberAccent),
              ),
              if (_urlError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _urlError!,
                  style: TextStyle(
                    color: p.danger,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (res != null) ...[
          const SizedBox(height: 14),
          _ImportCommitCard(
            badgeLabel: res.sourceLabel,
            headline: '${res.tracks.length} tracks ready',
            tracks: res.tracks,
            target: _urlTarget,
            onTargetChanged: (t) => setState(() => _urlTarget = t),
            playlistNameController: _urlPlaylistNameCtrl,
            showKeepLinked: res.sourceUrl != null,
            keepLinked: _keepLinked,
            onKeepLinkedChanged: (v) => setState(() => _keepLinked = v),
            batchBusy: widget.controller.batchDownload.active || _importing,
            importing: _importing,
            onImportStream: () => _commitTracksImport(
              tracks: res.tracks,
              target: _urlTarget,
              playlistName: _urlPlaylistNameCtrl.text,
              fallbackPlaylistName: res.suggestedName,
              sourceUrl: _keepLinked ? res.sourceUrl : null,
              downloadAll: false,
            ),
            onImportDownload: () => _commitTracksImport(
              tracks: res.tracks,
              target: _urlTarget,
              playlistName: _urlPlaylistNameCtrl.text,
              fallbackPlaylistName: res.suggestedName,
              sourceUrl: _keepLinked ? res.sourceUrl : null,
              downloadAll: true,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCsvTab(BuildContext context) {
    final p = context.muse;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _SectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Exportify CSV or Bulk Song List',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Rescan Downloads folder',
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    onPressed: _scanDownloadCsvs,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Best for importing a large CSV export (500+ tracks) or plain Artist - Song tracklist in one shot.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_discoveredCsvs.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Detected CSV files in Downloads',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final f in _discoveredCsvs)
                      ActionChip(
                        avatar: Icon(
                          Icons.description_outlined,
                          size: 16,
                          color: p.tealOffline,
                        ),
                        label: Text(
                          f.path.replaceAll('\\', '/').split('/').last,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () => _loadCsvFile(f.path),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _csvPathCtrl,
                      decoration: InputDecoration(
                        hintText: Platform.isWindows
                            ? r'C:\Users\you\Downloads\liked_songs.csv'
                            : '/home/you/Downloads/liked_songs.csv',
                        labelText: 'CSV file path',
                      ),
                      onSubmitted: _loadCsvFile,
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () => _loadCsvFile(_csvPathCtrl.text),
                    child: const Text('Load'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _bulkTextCtrl,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Or paste Exportify CSV / Artist - Song lines',
                  alignLabelWithHint: true,
                  hintText:
                      'Daft Punk - Instant Crush\nThe Weeknd - Blinding Lights',
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      final data = await Clipboard.getData('text/plain');
                      if (!mounted || data?.text == null) return;
                      _bulkTextCtrl.text = data!.text!;
                      _parseBulkInput();
                    },
                    icon: const Icon(Icons.content_paste_rounded, size: 18),
                    label: const Text('Paste & parse'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _parseBulkInput,
                    icon: const Icon(Icons.checklist_rounded, size: 18),
                    label: const Text('Parse list'),
                  ),
                ],
              ),
              if (_bulkError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _bulkError!,
                  style: TextStyle(
                    color: p.danger,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (_bulkTracks.isNotEmpty) ...[
          const SizedBox(height: 14),
          _ImportCommitCard(
            badgeLabel: _loadedCsvFileName ?? 'Bulk list',
            headline: '${_bulkTracks.length} unique tracks parsed',
            tracks: _bulkTracks,
            target: _bulkTarget,
            onTargetChanged: (t) => setState(() => _bulkTarget = t),
            playlistNameController: _bulkPlaylistNameCtrl,
            showKeepLinked: false,
            keepLinked: false,
            onKeepLinkedChanged: (_) {},
            batchBusy: widget.controller.batchDownload.active || _importing,
            importing: _importing,
            onImportStream: () => _commitTracksImport(
              tracks: _bulkTracks,
              target: _bulkTarget,
              playlistName: _bulkPlaylistNameCtrl.text,
              fallbackPlaylistName: 'Imported Playlist',
              downloadAll: false,
            ),
            onImportDownload: () => _commitTracksImport(
              tracks: _bulkTracks,
              target: _bulkTarget,
              playlistName: _bulkPlaylistNameCtrl.text,
              fallbackPlaylistName: 'Imported Playlist',
              downloadAll: true,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDeviceSyncTab(BuildContext context) {
    final c = widget.controller;
    final p = context.muse;
    final width = MediaQuery.sizeOf(context).width;
    final isTwoCol = width >= 820;

    final hostCard = _SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.wifi_tethering_rounded, color: p.tealOffline),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Host Wi-Fi Sync Server',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Start on your laptop (or phone), then connect from the other device on the same Wi-Fi or hotspot.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 14),
          if (c.lanSync.isRunning) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: p.tealOffline.withValues(alpha: p.isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(MuseRadius.tile),
                border: Border.all(
                  color: p.tealOffline.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Server address',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    c.lanSync.address,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: p.tealOffline,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (c.lanSync.alternateAddresses.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    SelectableText(
                      'Other local IPs: ${c.lanSync.alternateAddresses.join(', ')}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    'Pairing PIN',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const SizedBox(height: 2),
                  SelectableText(
                    c.lanSync.pin,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: p.amberAccent,
                      letterSpacing: 3,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(
                        text: '${c.lanSync.address} PIN ${c.lanSync.pin}',
                      ),
                    );
                    _showSnack('Copied address and PIN');
                  },
                  icon: const Icon(Icons.copy_rounded, size: 17),
                  label: const Text('Copy details'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _togglingLanServer
                      ? null
                      : () async {
                          setState(() => _togglingLanServer = true);
                          try {
                            await c.stopLanSyncServer();
                          } finally {
                            if (mounted) {
                              setState(() => _togglingLanServer = false);
                            }
                          }
                        },
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('Stop server'),
                ),
              ],
            ),
          ] else
            FilledButton.icon(
              onPressed: _togglingLanServer
                  ? null
                  : () async {
                      setState(() => _togglingLanServer = true);
                      try {
                        await c.startLanSyncServer();
                      } catch (e) {
                        _showSnack('Could not start server: $e', isError: true);
                      } finally {
                        if (mounted) {
                          setState(() => _togglingLanServer = false);
                        }
                      }
                    },
              icon: const Icon(Icons.play_arrow_rounded, size: 20),
              label: Text(
                _togglingLanServer ? 'Starting...' : 'Start sync server',
              ),
            ),
        ],
      ),
    );

    final joinCard = _SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.sync_alt_rounded, color: p.amberAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Connect & Sync Now',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Merges playlists, liked songs, and linked playlist URLs both ways, and copies missing offline audio over Wi-Fi.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _peerAddrCtrl,
            decoration: InputDecoration(
              labelText: 'Host IP:Port',
              hintText: '192.168.1.10:47892 (or paste details)',
              suffixIcon: IconButton(
                tooltip: 'Paste address & PIN',
                icon: const Icon(Icons.content_paste_rounded),
                onPressed: () async {
                  final clip = await Clipboard.getData('text/plain');
                  if (!mounted || clip?.text == null) return;
                  setState(() {
                    _lanError = null;
                    _applyPeerInput(clip!.text!);
                    if (_peerAddrCtrl.text.trim().isEmpty) {
                      _peerAddrCtrl.text = clip.text!.trim();
                    }
                  });
                },
              ),
            ),
            onSubmitted: (_) => _runLanSync(),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _peerPinCtrl,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            decoration: const InputDecoration(
              labelText: '6-digit pairing PIN',
              hintText: '123456',
            ),
            onSubmitted: (_) => _runLanSync(),
          ),
          const SizedBox(height: 6),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _transferAudioFiles,
            onChanged: (v) => setState(() => _transferAudioFiles = v),
            title: const Text('Copy offline audio files'),
            subtitle: Text(
              'Transfers downloaded songs directly over local Wi-Fi.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _lanSyncing ? null : _runLanSync,
            icon: const Icon(Icons.sync_rounded, size: 19),
            label: Text(_lanSyncing ? 'Syncing...' : 'Sync now'),
          ),
          if (_lanSyncing) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: _lanProgress > 0 ? _lanProgress : null,
              color: p.amberAccent,
            ),
            const SizedBox(height: 6),
            Text(_lanStatus, style: Theme.of(context).textTheme.bodySmall),
          ],
          if (_lanError != null) ...[
            const SizedBox(height: 10),
            Text(
              _lanError!,
              style: TextStyle(
                color: p.danger,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (_lastReport != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.tealOffline.withValues(alpha: p.isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(MuseRadius.tile),
              ),
              child: Text(
                'Synced ${_lastReport!.playlistsMerged} playlists, '
                '+${_lastReport!.tracksAdded} playlist tracks, '
                '+${_lastReport!.likedAdded} liked songs, '
                '${_lastReport!.audioFilesDownloaded} audio files copied.',
                style: TextStyle(
                  color: p.ink,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );

    final jsonBackupCard = _SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Portable Sync Snapshot (JSON)',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Copy your entire library map (playlists, liked songs, linked URLs) to send over chat or save as backup.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: c.exportSyncJson()));
                  _showSnack('Copied Muse sync JSON to clipboard');
                },
                icon: const Icon(Icons.copy_all_rounded, size: 18),
                label: const Text('Copy sync JSON'),
              ),
              FilledButton.tonalIcon(
                onPressed: _mergingJson
                    ? null
                    : () async {
                        setState(() => _mergingJson = true);
                        try {
                          final raw = _jsonImportCtrl.text.trim();
                          if (raw.isEmpty) {
                            final clip = await Clipboard.getData('text/plain');
                            if (!mounted) return;
                            if (clip?.text != null) {
                              _jsonImportCtrl.text = clip!.text!.trim();
                            }
                          }
                          if (_jsonImportCtrl.text.trim().isEmpty) return;
                          final stats = await c.importSyncJson(
                            _jsonImportCtrl.text,
                          );
                          if (!mounted) return;
                          _showSnack(
                            'Merged ${stats['playlists']} playlists (+${stats['tracks']} tracks, +${stats['liked']} liked).',
                          );
                          _jsonImportCtrl.clear();
                        } catch (_) {
                          if (!mounted) return;
                          _showSnack('Invalid Muse sync JSON.', isError: true);
                        } finally {
                          if (mounted) setState(() => _mergingJson = false);
                        }
                      },
                icon: const Icon(Icons.merge_type_rounded, size: 18),
                label: Text(_mergingJson ? 'Merging...' : 'Merge JSON'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _jsonImportCtrl,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'Paste Muse sync JSON here to merge...',
            ),
          ),
        ],
      ),
    );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (isTwoCol)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: hostCard),
              const SizedBox(width: 14),
              Expanded(child: joinCard),
            ],
          )
        else ...[
          hostCard,
          const SizedBox(height: 14),
          joinCard,
        ],
        const SizedBox(height: 14),
        jsonBackupCard,
      ],
    );
  }
}

class _ImportCommitCard extends StatelessWidget {
  final String badgeLabel;
  final String headline;
  final List<ImportedTrack> tracks;
  final _ImportTarget target;
  final ValueChanged<_ImportTarget> onTargetChanged;
  final TextEditingController playlistNameController;
  final bool showKeepLinked;
  final bool keepLinked;
  final ValueChanged<bool> onKeepLinkedChanged;
  final bool batchBusy;
  final bool importing;
  final VoidCallback onImportStream;
  final VoidCallback onImportDownload;

  const _ImportCommitCard({
    required this.badgeLabel,
    required this.headline,
    required this.tracks,
    required this.target,
    required this.onTargetChanged,
    required this.playlistNameController,
    required this.showKeepLinked,
    required this.keepLinked,
    required this.onKeepLinkedChanged,
    required this.batchBusy,
    this.importing = false,
    required this.onImportStream,
    required this.onImportDownload,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    const previewCap = 20;

    return _SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: p.tealOffline.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badgeLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.tealOffline,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Save as playlist'),
                selected: target == _ImportTarget.playlist,
                onSelected: (_) => onTargetChanged(_ImportTarget.playlist),
              ),
              ChoiceChip(
                label: const Text('Add to Liked songs'),
                selected: target == _ImportTarget.liked,
                onSelected: (_) => onTargetChanged(_ImportTarget.liked),
              ),
            ],
          ),
          if (target == _ImportTarget.playlist) ...[
            const SizedBox(height: 12),
            TextField(
              controller: playlistNameController,
              decoration: const InputDecoration(labelText: 'Playlist name'),
            ),
            if (showKeepLinked)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: keepLinked,
                onChanged: (v) => onKeepLinkedChanged(v ?? true),
                title: const Text('Keep linked for 1-click playlist sync'),
                subtitle: Text(
                  'Re-fetch new tracks anytime from Playlists.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: importing ? null : onImportStream,
                icon: const Icon(Icons.bolt_rounded, size: 19),
                label: Text(importing ? 'Importing...' : 'Import & stream now'),
              ),
              OutlinedButton.icon(
                onPressed: batchBusy ? null : onImportDownload,
                icon: const Icon(Icons.download_for_offline_outlined, size: 19),
                label: Text(
                  batchBusy
                      ? 'Batch download busy'
                      : 'Import & download all offline',
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: p.border),
          const SizedBox(height: 10),
          Text('Track preview', style: Theme.of(context).textTheme.labelSmall),
          const SizedBox(height: 6),
          for (int i = 0; i < tracks.length && i < previewCap; i++)
            _TrackPreviewRow(index: i + 1, track: tracks[i]),
          if (tracks.length > previewCap)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '... and ${tracks.length - previewCap} more tracks',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final Widget child;

  const _SectionCard({required this.child});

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
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }
}

class _TrackPreviewRow extends StatelessWidget {
  final int index;
  final ImportedTrack track;

  const _TrackPreviewRow({required this.index, required this.track});

  @override
  Widget build(BuildContext context) {
    final p = context.muse;
    final dur = track.duration;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Text(
              '$index',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
          Expanded(
            child: Text(
              track.displayQuery,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: p.ink,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (dur != null) ...[
            const SizedBox(width: 8),
            Text(
              formatDuration(dur),
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ],
      ),
    );
  }
}
