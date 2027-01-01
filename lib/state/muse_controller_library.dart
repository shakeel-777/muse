part of 'muse_controller.dart';

extension MuseControllerLibrary on MuseController {
  // Single & Batch Downloads
  Future<String> downloadVideo(Video video) async {
    final id = video.id.value;
    _downloadProgress[id] = 0.01;
    _notify();

    final result = await YouTubeService.downloadSong(video, (p) {
      final prev = _downloadProgress[id] ?? 0.0;
      _downloadProgress[id] = p;
      final now = DateTime.now();
      if (p >= 1.0 ||
          (p - prev).abs() >= 0.02 ||
          now.difference(_lastDownloadNotify).inMilliseconds >= 100) {
        _lastDownloadNotify = now;
        _notify();
      }
    });

    if (result.startsWith('ERROR:')) {
      _downloadProgress.remove(id);
      _notify();
      return result;
    }

    _downloadProgress[id] = 1.0;
    await loadLibrary();
    _downloadProgress.remove(id);
    final clean = cleanDisplayTitle(video.title);
    await _upgradeEntryEverywhere('TITLE:$clean', result);
    final author = video.author.trim();
    if (author.isNotEmpty &&
        !clean.toLowerCase().contains(author.toLowerCase())) {
      await _upgradeEntryEverywhere('TITLE:$author - $clean', result);
    }
    _notify();
    return result;
  }

  /// Downloads the currently playing stream track permanently offline.
  Future<String> downloadCurrentTrack() async {
    final video = _currentStreamVideo;
    final entry = _currentStreamEntry;
    if (video != null) {
      final res = await downloadVideo(video);
      if (_disposed) return res;
      if (!res.startsWith('ERROR:') &&
          entry != null &&
          entry.startsWith('TITLE:')) {
        await _upgradeEntryEverywhere(entry, res);
      }
      return res;
    }
    if (entry != null &&
        (entry.startsWith('TITLE:') || isTempStreamCachePath(entry))) {
      return downloadSingleTrackEntry(entry);
    }
    return 'ERROR:Track is already saved offline';
  }

  /// Downloads any single streaming `TITLE:` or temp-cached track permanently
  /// for offline playback and upgrades matching entries in Liked Songs and all Playlists.
  Future<String> downloadSingleTrackEntry(String entry) async {
    final isStreamEntry =
        entry.startsWith('TITLE:') || isTempStreamCachePath(entry);
    if (!isStreamEntry) return entry;
    final query = entry.startsWith('TITLE:')
        ? entry.substring(6).trim()
        : songDisplayName(entry);
    final existing = findLocalMatchForQuery(query);
    if (existing != null) {
      await _upgradeEntryEverywhere(entry, existing);
      return existing;
    }
    final norm = MuseController._normalizeKey(entry);
    if (!_downloadingEntries.add(norm)) return 'ALREADY_DOWNLOADING';
    _notify();

    try {
      final meta = trackMetadataFor(entry);
      final video = await YouTubeService.findBestTrack(
        query,
        targetDuration: meta?.duration,
      );
      if (video == null) return 'ERROR:No matching audio found for "$query"';
      final res = await YouTubeService.downloadSong(video, (_) {});
      if (res.startsWith('ERROR:')) return res;
      await loadLibrary();
      await _upgradeEntryEverywhere(entry, res);
      return res;
    } catch (e) {
      return 'ERROR:$e';
    } finally {
      _downloadingEntries.remove(norm);
      _notify();
    }
  }

  Future<void> _upgradeEntryEverywhere(
    String titleEntry,
    String localPath,
  ) async {
    final norm = MuseController._normalizeKey(titleEntry);
    if (norm.isEmpty) return;
    for (final p in _playlists) {
      await _upgradeTitleEntryToLocal(titleEntry, localPath, playlistName: p);
    }
    await _upgradeTitleEntryToLocal(titleEntry, localPath, updateLiked: true);
    for (int i = 0; i < _localQueue.length; i++) {
      final qItem = _localQueue[i];
      if ((qItem == titleEntry ||
              qItem.startsWith('TITLE:') ||
              isTempStreamCachePath(qItem)) &&
          MuseController._normalizeKey(qItem) == norm) {
        _localQueue[i] = localPath;
      }
    }
    _invalidateCollectionCaches();
    _notify();
  }

  /// Downloads a list of tracks in the background (2 concurrent workers),
  /// skipping songs already present locally and upgrading playlist/liked TITLE:
  /// entries to permanent local .m4a file paths as each download finishes.
  Future<void> startBatchDownload({
    required String label,
    required List<ImportedTrack> tracks,
    String? playlistName,
    bool updateLiked = false,
  }) async {
    if (tracks.isEmpty || _batchDownload.active) return;
    _batchCancelled = false;
    _batchPaused = false;
    _batchTargetPlaylist = playlistName;
    _batchUpdateLiked = updateLiked;

    int completed = 0;
    int skipped = 0;
    final failed = <ImportedTrack>[];

    _batchDownload = BatchDownloadState(
      active: true,
      label: label,
      total: tracks.length,
      currentTrack: tracks.first.displayQuery,
    );
    _notify();

    void emitProgress(String currentTrack) {
      _batchDownload = _batchDownload.copyWith(
        paused: _batchPaused,
        completed: completed,
        skipped: skipped,
        failed: List.unmodifiable(failed),
        currentTrack: currentTrack,
      );
      _notify();
    }

    int cursor = 0;
    Future<void> worker() async {
      while (true) {
        while (_batchPaused && !_batchCancelled) {
          await Future.delayed(const Duration(milliseconds: 250));
        }
        if (_batchCancelled || cursor >= tracks.length) return;
        final track = tracks[cursor++];
        emitProgress(track.displayQuery);

        // Skip if already downloaded locally
        final existing = findLocalMatchForQuery(track.displayQuery);
        if (existing != null) {
          skipped++;
          await _upgradeTitleEntryToLocal(
            track.titleEntry,
            existing,
            playlistName: _batchTargetPlaylist,
            updateLiked: updateLiked,
          );
          emitProgress(track.displayQuery);
          continue;
        }

        try {
          final video = await YouTubeService.findBestTrack(
            track.displayQuery,
            targetDuration: track.duration,
          );
          if (_batchCancelled) return;
          if (video == null) {
            failed.add(track);
          } else {
            final res = await YouTubeService.downloadSong(video, (_) {});
            if (res.startsWith('ERROR:')) {
              failed.add(track);
            } else {
              completed++;
              await _upgradeTitleEntryToLocal(
                track.titleEntry,
                res,
                playlistName: _batchTargetPlaylist,
                updateLiked: updateLiked,
              );
              if (completed % 5 == 0 && !_disposed) {
                await loadLibrary();
              }
            }
          }
        } catch (_) {
          failed.add(track);
        }

        emitProgress(track.displayQuery);
      }
    }

    await Future.wait([worker(), worker()]);
    if (!_disposed) {
      await loadLibrary();
    }

    _batchDownload = _batchDownload.copyWith(
      active: false,
      paused: false,
      completed: completed,
      skipped: skipped,
      failed: List.unmodifiable(failed),
      currentTrack: '',
    );
    _notify();
  }

  void togglePauseBatchDownload() {
    if (!_batchDownload.active) return;
    _batchPaused = !_batchPaused;
    _batchDownload = _batchDownload.copyWith(paused: _batchPaused);
    _notify();
  }

  void cancelBatchDownload() {
    _batchCancelled = true;
    _batchPaused = false;
    _notify();
  }

  void dismissBatchDownloadSummary() {
    if (_batchDownload.active) return;
    _batchDownload = const BatchDownloadState();
    _notify();
  }

  Future<void> retryFailedBatchDownloads() async {
    final retryList = List<ImportedTrack>.from(_batchDownload.failed);
    if (retryList.isEmpty || _batchDownload.active) return;
    final baseLabel = _batchDownload.label.replaceFirst(
      RegExp(r'\s*\(retry\)$'),
      '',
    );
    await startBatchDownload(
      label: '$baseLabel (retry)',
      tracks: retryList,
      playlistName: _batchTargetPlaylist,
      updateLiked: _batchUpdateLiked,
    );
  }

  List<ImportedTrack> _pendingOfflineTracks(Iterable<String> entries) {
    final pending = <ImportedTrack>[];
    for (final e in entries) {
      if (e.startsWith('TITLE:')) {
        pending.add(ImportedTrack(title: e.substring(6).trim(), artist: ''));
      } else if (isTempStreamCachePath(e)) {
        pending.add(ImportedTrack(title: songDisplayName(e), artist: ''));
      }
    }
    return pending;
  }

  Future<void> downloadPlaylistOffline(String playlistName) async {
    final pending = _pendingOfflineTracks(tracksForPlaylist(playlistName));
    if (pending.isEmpty) return;
    await startBatchDownload(
      label: playlistName,
      tracks: pending,
      playlistName: playlistName,
    );
  }

  Future<void> downloadLikedOffline() async {
    final pending = _pendingOfflineTracks(_likedSongs);
    if (pending.isEmpty) return;
    await startBatchDownload(
      label: 'Liked songs',
      tracks: pending,
      updateLiked: true,
    );
  }

  Future<void> _upgradeTitleEntryToLocal(
    String titleEntry,
    String localPath, {
    String? playlistName,
    bool updateLiked = false,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final normTarget = MuseController._normalizeKey(titleEntry);
      if (normTarget.isEmpty) return;

      if (playlistName != null) {
        final list = _playlistTracks[playlistName];
        if (list != null) {
          bool changed = false;
          for (int i = 0; i < list.length; i++) {
            final item = list[i];
            if (item == titleEntry ||
                ((item.startsWith('TITLE:') || isTempStreamCachePath(item)) &&
                    MuseController._normalizeKey(item) == normTarget)) {
              list[i] = localPath;
              changed = true;
            }
          }
          if (changed) {
            await prefs.setStringList('playlist_$playlistName', list);
          }
        }
      }

      if (updateLiked) {
        final updated = <String>{};
        bool changed = false;
        for (final item in _likedSongs) {
          if (item == titleEntry ||
              ((item.startsWith('TITLE:') || isTempStreamCachePath(item)) &&
                  MuseController._normalizeKey(item) == normTarget)) {
            updated.add(localPath);
            changed = true;
          } else {
            updated.add(item);
          }
        }
        if (changed) {
          _likedSongs = updated;
          await prefs.setStringList('liked_songs', _likedSongs.toList());
        }
      }
    } catch (_) {}
  }

  // Import & Spotify/YouTube Playlist Sync
  Future<int> importTracksIntoPlaylist({
    required String playlistName,
    required List<ImportedTrack> tracks,
    String? sourceUrl,
  }) async {
    final cleanName = playlistName.trim();
    if (cleanName.isEmpty) return 0;
    if (!_playlists.contains(cleanName)) {
      await createPlaylist(cleanName);
    }

    final list = _playlistTracks.putIfAbsent(cleanName, () => []);
    final existingNorms = list.map(MuseController._normalizeKey).toSet();
    int added = 0;

    for (final t in tracks) {
      final norm = MuseController._normalizeKey(t.displayQuery);
      if (norm.isEmpty || existingNorms.contains(norm)) continue;
      final local = findLocalMatchForQuery(t.displayQuery);
      list.add(local ?? t.titleEntry);
      existingNorms.add(norm);
      added++;
    }

    if (sourceUrl != null && sourceUrl.trim().isNotEmpty) {
      _playlistSourceUrls[cleanName] = sourceUrl.trim();
    }

    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$cleanName', list);
      if (sourceUrl != null && sourceUrl.trim().isNotEmpty) {
        await prefs.setString('playlist_url_$cleanName', sourceUrl.trim());
      }
    } catch (_) {}
    if (added > 0 && enableAudio) {
      enrichLibraryMetadata(priorityEntries: list);
    }
    return added;
  }

  Future<int> importTracksIntoLiked(List<ImportedTrack> tracks) async {
    final existingNorms = _likedSongs.map(MuseController._normalizeKey).toSet();
    int added = 0;
    for (final t in tracks) {
      final norm = MuseController._normalizeKey(t.displayQuery);
      if (norm.isEmpty || existingNorms.contains(norm)) continue;
      final local = findLocalMatchForQuery(t.displayQuery);
      _likedSongs.add(local ?? t.titleEntry);
      existingNorms.add(norm);
      added++;
    }
    if (added > 0) {
      _invalidateCollectionCaches();
      _notify();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('liked_songs', _likedSongs.toList());
      } catch (_) {}
      if (enableAudio) {
        enrichLibraryMetadata(priorityEntries: _likedSongs);
      }
    }
    return added;
  }

  Future<int> syncPlaylist(String playlistName) async {
    final url = _playlistSourceUrls[playlistName];
    if (url == null || url.isEmpty || !_playlists.contains(playlistName)) {
      return 0;
    }
    final batch = await ImportService.importFromUrl(url);
    if (!_playlists.contains(playlistName)) return 0;
    return importTracksIntoPlaylist(
      playlistName: playlistName,
      tracks: batch.tracks,
      sourceUrl: url,
    );
  }

  Future<({int syncedCount, int addedTracks, int failedCount})>
  syncAllLinkedPlaylists() async {
    int syncedCount = 0;
    int addedTracks = 0;
    int failedCount = 0;
    for (final entry in _playlistSourceUrls.entries.toList()) {
      try {
        addedTracks += await syncPlaylist(entry.key);
        syncedCount++;
      } catch (_) {
        failedCount++;
      }
    }
    return (
      syncedCount: syncedCount,
      addedTracks: addedTracks,
      failedCount: failedCount,
    );
  }

  // Portable JSON & LAN Wi-Fi Sync (Laptop <-> Phone)
  Map<String, dynamic> buildPortableManifest() {
    String toPortable(String entry) {
      if (entry.startsWith('TITLE:')) return entry;
      return 'TITLE:${songDisplayName(entry)}';
    }

    final portablePlaylists = <String, List<String>>{};
    for (final p in _playlists) {
      portablePlaylists[p] = (_playlistTracks[p] ?? const [])
          .map(toPortable)
          .toList();
    }

    return {
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'liked': _likedSongs.map(toPortable).toList(),
      'playlists': portablePlaylists,
      'playlistSourceUrls': _playlistSourceUrls,
    };
  }

  String exportSyncJson() {
    return const JsonEncoder.withIndent('  ').convert(buildPortableManifest());
  }

  Future<Map<String, int>> mergePortableManifest(
    Map<String, dynamic> data,
  ) async {
    int playlistsMerged = 0;
    int tracksAdded = 0;
    int likedAdded = 0;

    final likedField = data['liked'];
    final likedRaw = (likedField is List ? likedField : const <Object>[])
        .whereType<String>()
        .take(5000)
        .toList();
    if (likedRaw.isNotEmpty) {
      likedAdded = await importTracksIntoLiked(
        likedRaw
            .map(
              (s) => ImportedTrack(
                title: s.startsWith('TITLE:')
                    ? s.substring(6)
                    : songDisplayName(s),
                artist: '',
              ),
            )
            .toList(),
      );
    }

    final urlsField = data['playlistSourceUrls'];
    final urlsMap = urlsField is Map ? urlsField : const <Object, Object>{};
    final playlistsField = data['playlists'];
    final playlistsMap = playlistsField is Map
        ? playlistsField
        : const <Object, Object>{};
    for (final entry in playlistsMap.entries.take(200)) {
      final name = entry.key.toString().trim();
      if (name.isEmpty) continue;
      final rawItems = entry.value;
      final items = (rawItems is List ? rawItems : const <Object>[])
          .whereType<String>()
          .take(2000);
      final tracks = items
          .map(
            (s) => ImportedTrack(
              title: s.startsWith('TITLE:')
                  ? s.substring(6)
                  : songDisplayName(s),
              artist: '',
            ),
          )
          .toList();
      final rawUrl = urlsMap[name]?.toString().trim();
      final safeSourceUrl =
          rawUrl != null && ImportService.isSafeCanonicalSourceUrl(rawUrl)
          ? rawUrl
          : null;
      final added = await importTracksIntoPlaylist(
        playlistName: name,
        tracks: tracks,
        sourceUrl: safeSourceUrl,
      );
      playlistsMerged++;
      tracksAdded += added;
    }

    return {
      'playlists': playlistsMerged,
      'tracks': tracksAdded,
      'liked': likedAdded,
    };
  }

  Future<Map<String, int>> importSyncJson(String rawJson) async {
    final decoded = jsonDecode(rawJson.trim()) as Map<String, dynamic>;
    return mergePortableManifest(decoded);
  }

  Future<void> startLanSyncServer() async {
    await lanSync.startServer(
      getManifest: buildPortableManifest,
      onMerge: mergePortableManifest,
      getMusicDirectory: getMusicDir,
      onStopped: notifyListeners,
    );
    _notify();
  }

  Future<void> stopLanSyncServer() async {
    await lanSync.stopServer();
    _notify();
  }

  Future<LanSyncReport> syncWithLanPeer({
    required String hostAndPort,
    required String pin,
    required bool transferAudioFiles,
    void Function(String status, double progress)? onProgress,
  }) async {
    final report = await LanSyncService.syncWithPeer(
      hostAndPort: hostAndPort,
      pin: pin,
      localManifest: buildPortableManifest(),
      onMerge: mergePortableManifest,
      transferAudioFiles: transferAudioFiles,
      onProgress: onProgress,
    );
    if (report.audioFilesDownloaded > 0) {
      await loadLibrary();
      await _upgradeAllTitleEntriesFromLibrary();
    }
    return report;
  }

  Future<void> _upgradeAllTitleEntriesFromLibrary() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      bool anyChanged = false;

      for (final p in _playlists) {
        final list = _playlistTracks[p];
        if (list == null) continue;
        bool changed = false;
        for (int i = 0; i < list.length; i++) {
          if (list[i].startsWith('TITLE:')) {
            final local = findLocalMatchForQuery(list[i].substring(6));
            if (local != null) {
              list[i] = local;
              changed = true;
            }
          }
        }
        if (changed) {
          anyChanged = true;
          await prefs.setStringList('playlist_$p', list);
        }
      }

      final updatedLiked = <String>{};
      bool likedChanged = false;
      for (final item in _likedSongs) {
        if (item.startsWith('TITLE:')) {
          final local = findLocalMatchForQuery(item.substring(6));
          if (local != null) {
            updatedLiked.add(local);
            likedChanged = true;
            continue;
          }
        }
        updatedLiked.add(item);
      }
      if (likedChanged) {
        anyChanged = true;
        _likedSongs = updatedLiked;
        await prefs.setStringList('liked_songs', _likedSongs.toList());
      }

      for (int i = 0; i < _localQueue.length; i++) {
        if (_localQueue[i].startsWith('TITLE:')) {
          final local = findLocalMatchForQuery(_localQueue[i].substring(6));
          if (local != null) {
            _localQueue[i] = local;
            anyChanged = true;
          }
        }
      }

      if (anyChanged) {
        _invalidateCollectionCaches();
        _notify();
      }
    } catch (_) {}
  }

  // Liked Songs
  Future<void> toggleLike(String key) async {
    if (key.isEmpty) return;
    if (_likedSongs.contains(key)) {
      _likedSongs.remove(key);
    } else {
      _likedSongs.add(key);
    }
    _invalidateCollectionCaches();
    _notify();
    _debouncePref('liked_songs', () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('liked_songs', _likedSongs.toList());
      } catch (_) {}
    });
  }

  /// Queues ALL liked songs (both downloaded local files AND TITLE: streams!).
  Future<void> playLikedAll({bool shufflePlay = false}) async {
    final all = _likedSongs.toList();
    if (all.isEmpty) return;
    if (shufflePlay) all.shuffle(_rng);
    await playLocalTrack(all.first, queue: all, index: 0);
  }

  // Playlists
  Future<bool> createPlaylist(String rawName) async {
    final name = rawName.trim();
    if (name.isEmpty || _playlists.contains(name)) return false;
    _playlists.add(name);
    _playlistTracks[name] = [];
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlists_keys', _playlists);
      await prefs.setStringList('playlist_$name', []);
    } catch (_) {}
    return true;
  }

  Future<bool> renamePlaylist(String oldName, String rawNewName) async {
    final newName = rawNewName.trim();
    if (newName.isEmpty || newName == oldName || _playlists.contains(newName)) {
      return false;
    }
    final idx = _playlists.indexOf(oldName);
    if (idx == -1) return false;
    _playlists[idx] = newName;
    final items = _playlistTracks.remove(oldName) ?? [];
    _playlistTracks[newName] = items;
    final url = _playlistSourceUrls.remove(oldName);
    if (url != null) _playlistSourceUrls[newName] = url;
    if (_batchTargetPlaylist == oldName) {
      _batchTargetPlaylist = newName;
      if (_batchDownload.label == oldName) {
        _batchDownload = _batchDownload.copyWith(label: newName);
      }
    }
    if (_djSeedPlaylist == oldName) {
      _djSeedPlaylist = newName;
    }
    if (_djPendingSeedPlaylist == oldName) {
      _djPendingSeedPlaylist = newName;
    }
    if (_currentDjSet?.seedPlaylistName == oldName) {
      final cur = _currentDjSet!;
      _currentDjSet = DjSet(
        id: cur.id,
        vibe: cur.vibe,
        persona: cur.persona,
        title: '$newName DJ',
        subtitle: '${cur.tracks.length} tracks · Seeded from $newName',
        commentary: cur.commentary,
        tracks: cur.tracks,
        includesDiscoveries: cur.includesDiscoveries,
        spotlightArtist: cur.spotlightArtist,
        userPrompt: cur.userPrompt,
        seedPlaylistName: newName,
        seedTrackEntry: cur.seedTrackEntry,
        energyOverride: cur.energyOverride,
        trackReasons: cur.trackReasons,
        createdAt: cur.createdAt,
      );
    }
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlists_keys', _playlists);
      await prefs.setStringList('playlist_$newName', items);
      await prefs.remove('playlist_$oldName');
      if (url != null) {
        await prefs.setString('playlist_url_$newName', url);
        await prefs.remove('playlist_url_$oldName');
      }
    } catch (_) {}
    return true;
  }

  Future<void> deletePlaylist(String name) async {
    _playlists.remove(name);
    _playlistTracks.remove(name);
    _playlistSourceUrls.remove(name);
    if (_batchTargetPlaylist == name) {
      _batchTargetPlaylist = null;
    }
    if (_djSeedPlaylist == name) {
      _djSeedPlaylist = null;
      if (_djActivePrompt != null &&
          _djActivePrompt!.toLowerCase().contains(name.toLowerCase())) {
        _djActivePrompt = null;
      }
    }
    if (_djPendingSeedPlaylist == name) {
      _djPendingSeedPlaylist = null;
    }
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlists_keys', _playlists);
      await prefs.remove('playlist_$name');
      await prefs.remove('playlist_url_$name');
    } catch (_) {}
  }

  Future<bool> addSongToPlaylist(String playlistName, String songPath) async {
    if (!_playlists.contains(playlistName)) return false;
    final list = _playlistTracks.putIfAbsent(playlistName, () => []);
    if (list.contains(songPath)) return false;
    list.add(songPath);
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$playlistName', list);
    } catch (_) {}
    return true;
  }

  Future<void> removeSongFromPlaylist(String playlistName, int index) async {
    final list = _playlistTracks[playlistName];
    if (list == null || index < 0 || index >= list.length) return;
    list.removeAt(index);
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$playlistName', list);
    } catch (_) {}
  }

  Future<void> insertSongIntoPlaylist(
    String playlistName,
    int index,
    String track,
  ) async {
    final list = _playlistTracks[playlistName];
    if (list == null) return;
    final target = index.clamp(0, list.length);
    list.insert(target, track);
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$playlistName', list);
    } catch (_) {}
  }

  Future<void> reorderPlaylistTrack(
    String playlistName,
    int oldIndex,
    int newIndex,
  ) async {
    final list = _playlistTracks[playlistName];
    if (list == null ||
        oldIndex < 0 ||
        oldIndex >= list.length ||
        newIndex < 0 ||
        newIndex >= list.length ||
        oldIndex == newIndex) {
      return;
    }
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$playlistName', list);
    } catch (_) {}
  }

  Future<void> pruneMissingTracks(String playlistName) async {
    final list = _playlistTracks[playlistName];
    if (list == null) return;
    final valid = list
        .where((p) => p.startsWith('TITLE:') || File(p).existsSync())
        .toList();
    if (valid.length != list.length) {
      _playlistTracks[playlistName] = valid;
      _invalidateCollectionCaches();
      _notify();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('playlist_$playlistName', valid);
      } catch (_) {}
    }
  }
}
