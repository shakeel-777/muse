part of 'muse_controller.dart';

extension MuseControllerDj on MuseController {
  /// Exposes a safe public ID for a Wi-Fi Jam entry so raw host file paths
  /// are never leaked to guest browsers on the local network.
  String _publicJamIdFor(String entry) {
    if (entry.startsWith('TITLE:')) return entry;
    return _jamEntryToToken.putIfAbsent(entry, () {
      if (_jamEntryToToken.length > 500) {
        _jamEntryToToken.clear();
        _jamTokenToEntry.clear();
      }
      final tok = 'jam:${++_jamTokenCounter}';
      _jamTokenToEntry[tok] = entry;
      return tok;
    });
  }

  String? _resolveJamEntry(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final mapped = _jamTokenToEntry[trimmed];
    if (mapped != null) return mapped;
    if (trimmed.startsWith('jam:')) return null;
    if (trimmed.startsWith('TITLE:')) return trimmed;
    return 'TITLE:${cleanDisplayTitle(trimmed)}';
  }

  Future<void> startWifiJam({
    int preferredPort = WiFiJamService.defaultPort,
  }) async {
    _jamTokenToEntry.clear();
    _jamEntryToToken.clear();
    _jamTokenCounter = 0;
    await wifiJam.start(
      preferredPort: preferredPort,
      onStopped: () {
        _jamVotes.clear();
        _jamTokenToEntry.clear();
        _jamEntryToToken.clear();
        _notify();
      },
      getState: () {
        final upcoming = _localQueue.isNotEmpty
            ? upcomingLocalTracks
            : upcomingStreamTracks.map(formatVideoTitleEntry).toList();
        return {
          'nowPlayingTitle': _nowPlayingTitle ?? '',
          'nowPlayingArtist': _nowPlayingArtist ?? '',
          'isPlaying': isPlaying,
          'djHost': _djActive ? _djPersona.displayName : '',
          'djSetTitle': _djActive ? (_currentDjSet?.title ?? '') : '',
          'queue': upcoming.take(25).map((e) {
            final parsed = splitTrackArtistTitle(e);
            return {
              'entry': _publicJamIdFor(e),
              'title': parsed.title,
              'artist': parsed.artist,
              'votes': _jamVotes[e]?.length ?? 0,
            };
          }).toList(),
        };
      },
      onSearch: (query) async {
        final results = <Map<String, String>>[];
        final seen = <String>{};
        for (final m in searchLocalCollection(query).take(8)) {
          final parsed = splitTrackArtistTitle(m.entry);
          if (seen.add(MuseController._normalizeKey(m.entry))) {
            results.add({
              'entry': _publicJamIdFor(m.entry),
              'title': parsed.title,
              'artist': parsed.artist.isNotEmpty ? parsed.artist : m.source,
            });
          }
        }
        if (enableAudio && results.length < 6) {
          try {
            final online = await YouTubeService.searchMusic(query, limit: 8);
            for (final v in online) {
              final entry = formatVideoTitleEntry(v);
              if (seen.add(MuseController._normalizeKey(entry))) {
                final parsed = splitTrackArtistTitle(entry);
                results.add({
                  'entry': entry,
                  'title': parsed.title,
                  'artist': parsed.artist.isNotEmpty ? parsed.artist : v.author,
                });
                if (results.length >= 12) break;
              }
            }
          } catch (_) {}
        }
        return results;
      },
      onQueueTrack: (rawEntry, guestName) {
        final safeEntry = _resolveJamEntry(rawEntry);
        if (safeEntry == null) return false;
        if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
          _promoteStreamQueueToLocalQueue();
        }
        if (upcomingLocalTracks.length >= 40) return false;
        if (!hasTrack) {
          _localQueue = [safeEntry];
          _localQueueIndex = 0;
          unawaited(playLocalTrack(safeEntry, queue: [safeEntry], index: 0));
          return true;
        }
        addToQueueEnd(safeEntry);
        return true;
      },
      onVoteTrack: (rawEntry, guestId) {
        final entry = _jamTokenToEntry[rawEntry] ?? rawEntry;
        if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
          _promoteStreamQueueToLocalQueue();
        }
        final start = (_localQueueIndex + 1).clamp(0, _localQueue.length);
        final upcoming = _localQueue.sublist(start);
        if (!upcoming.contains(entry)) return 0;
        final voters = _jamVotes.putIfAbsent(entry, () => <String>{});
        if (voters.length < 128) {
          voters.add(guestId);
        }

        final indexed = List<({String entry, int idx})>.generate(
          upcoming.length,
          (i) => (entry: upcoming[i], idx: i),
        );
        indexed.sort((a, b) {
          final va = _jamVotes[a.entry]?.length ?? 0;
          final vb = _jamVotes[b.entry]?.length ?? 0;
          if (vb != va) return vb.compareTo(va);
          return a.idx.compareTo(b.idx);
        });
        _localQueue.replaceRange(
          start,
          _localQueue.length,
          indexed.map((x) => x.entry),
        );
        _notify();
        return voters.length;
      },
      onActivity: notifyListeners,
    );
    _notify();
  }

  Future<void> stopWifiJam() async {
    await wifiJam.stop();
    _jamVotes.clear();
    _jamTokenToEntry.clear();
    _jamEntryToToken.clear();
    _notify();
  }

  Future<void> setDjPersona(DjPersona persona) async {
    if (_djPersona == persona) return;
    _djPersona = persona;
    // Update active DJ banner persona immediately for tactile feedback
    final activeSet = _currentDjSet;
    if (_djActive && activeSet != null && activeSet.tracks.isNotEmpty) {
      final first = activeSet.tracks.first;
      final parsed = splitTrackArtistTitle(first);
      final meta = trackMetadataFor(first);
      final period = TasteProfile.periodKeyForHour(DateTime.now().hour);
      final newComment = DjService.composePersonaCommentary(
        persona: persona,
        vibe: activeSet.vibe,
        setTitle: activeSet.title,
        firstTitle: parsed.title,
        firstArtist: parsed.artist,
        firstAlbum: meta?.album,
        firstPlays: _playCounts[first] ?? 0,
        periodLabel: TasteProfile.periodDisplayName(period),
        periodHabitArtist: _tasteProfile.topArtistForPeriod(period),
        topGenre: _tasteProfile.topGenre(),
        consecutiveQuickSkips: _tasteProfile.consecutiveQuickSkips,
        daysSinceFirst: _tasteProfile.daysSinceLastPlayed(first),
        userPrompt: activeSet.userPrompt,
        includesDiscoveries: activeSet.includesDiscoveries,
        discoveryLevel: _djDiscoveryLevel,
      );
      _currentDjSet = DjSet(
        id: activeSet.id,
        vibe: activeSet.vibe,
        persona: persona,
        title: activeSet.title,
        subtitle: activeSet.includesDiscoveries
            ? '${activeSet.tracks.length} tracks · ${persona.displayName} mix with fresh picks'
            : '${activeSet.tracks.length} tracks · ${persona.displayName} from your library',
        commentary: newComment,
        tracks: activeSet.tracks,
        includesDiscoveries: activeSet.includesDiscoveries,
        spotlightArtist: activeSet.spotlightArtist,
        userPrompt: activeSet.userPrompt,
        createdAt: activeSet.createdAt,
      );
    }
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pref_dj_persona', persona.name);
    } catch (_) {}
  }

  Future<void> setDjDiscoveryLevel(double level) async {
    _djDiscoveryLevel = level.clamp(0.0, 1.0);
    _notify();
    _debouncePref('pref_dj_discovery', () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble('pref_dj_discovery', _djDiscoveryLevel);
      } catch (_) {}
    });
  }

  Future<void> setDjAiConfig(DjAiConfig config) async {
    _djAiConfig = config;
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pref_dj_ai_json', jsonEncode(config.toJson()));
    } catch (_) {}
  }

  Future<void> _persistTasteProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'taste_memory_json',
        jsonEncode(_tasteProfile.toJson()),
      );
    } catch (_) {}
  }

  /// Explicit DJ steering ("More like this" / "Less like this").
  /// Teaches on-device Taste Memory and reshapes the active queue immediately.
  Future<String> giveDjFeedback({required bool positive}) async {
    final key = likeKeyForCurrent();
    if (key.isEmpty) return 'Play a track first to steer Muse DJ.';
    final meta = trackMetadataFor(key);
    _tasteProfile.recordFeedback(
      entry: key,
      positive: positive,
      genre: meta?.genre,
    );
    await _persistTasteProfile();

    final parsed = splitTrackArtistTitle(key);
    if (positive) {
      // Pull same-artist or same-genre cuts closer to the front of upcoming queue
      if (_localQueue.length > _localQueueIndex + 2) {
        final upcomingStart = _localQueueIndex + 1;
        final upcoming = _localQueue.sublist(upcomingStart);
        final targetArtist = parsed.artist
            .split(',')
            .first
            .trim()
            .toLowerCase();
        final targetGenre = (meta?.genre ?? '').toLowerCase();
        upcoming.sort((a, b) {
          int boost(String e) {
            int s = 0;
            final ep = splitTrackArtistTitle(e);
            if (targetArtist.isNotEmpty &&
                ep.artist.toLowerCase().contains(targetArtist)) {
              s += 3;
            }
            final eg = (trackMetadataFor(e)?.genre ?? '').toLowerCase();
            if (targetGenre.isNotEmpty && eg == targetGenre) s += 2;
            return s;
          }

          return boost(b).compareTo(boost(a));
        });
        _localQueue.replaceRange(upcomingStart, _localQueue.length, upcoming);
      }
      _notify();
      return '${_djPersona.displayName} noted: queuing more like "${parsed.title}".';
    } else {
      _notify();
      if (_djActive) {
        await playNext(userInitiated: false);
      }
      return '${_djPersona.displayName} noted: tuning away from "${parsed.title}".';
    }
  }

  /// Launches a curated Muse DJ session (offline-capable + live discovery when online).
  Future<DjSet?> startMuseDj({
    DjVibe vibe = DjVibe.autoMix,
    RadioFetcher? radioFetcher,
  }) async {
    return _loadDjSet(
      vibe: vibe,
      resetHistory: true,
      radioFetcher: radioFetcher,
    );
  }

  /// Launches a custom Muse DJ set from a natural-language mood prompt ("rainy night drive").
  Future<DjSet?> askMuseDj(String prompt, {RadioFetcher? radioFetcher}) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return switchDjVibe(radioFetcher: radioFetcher);
    return _loadDjSet(
      vibe: DjVibe.autoMix,
      resetHistory: false,
      userPrompt: trimmed,
      radioFetcher: radioFetcher,
    );
  }

  /// Smoothly transitions to a fresh DJ vibe set.
  Future<DjSet?> switchDjVibe({
    DjVibe? vibe,
    RadioFetcher? radioFetcher,
  }) async {
    return _loadDjSet(
      vibe: vibe ?? DjVibe.autoMix,
      resetHistory: false,
      radioFetcher: radioFetcher,
    );
  }

  /// Exits Muse DJ mode while keeping the current track playing.
  void stopMuseDj() {
    if (!_djActive && _currentDjSet == null && !_djLoading) return;
    _djRequestId++;
    _djActive = false;
    _djLoading = false;
    _currentDjSet = null;
    _notify();
  }

  Future<DjSet?> _loadDjSet({
    required DjVibe vibe,
    required bool resetHistory,
    String? userPrompt,
    RadioFetcher? radioFetcher,
  }) async {
    final reqId = ++_djRequestId;
    if (resetHistory) {
      _recentDjVibes.clear();
      _recentDjTrackKeys.clear();
      _djSetNumber = 0;
    }
    _djLoading = true;
    _notify();

    try {
      final setNum = _djSetNumber + 1;
      final djSet = await DjService.buildSet(
        requestedVibe: vibe,
        offlineTracks: _librarySongs.map((f) => f.path).toList(),
        likedTracks: _likedSongs.toList(),
        playlistTracks: _playlists
            .expand((p) => _playlistTracks[p] ?? const <String>[])
            .toList(),
        recentlyPlayed: _recentlyPlayed,
        playCounts: _playCounts,
        topArtists: topArtists,
        trackMetadata: _trackMetadata,
        tasteProfile: _tasteProfile,
        persona: _djPersona,
        discoveryLevel: _djDiscoveryLevel,
        userPrompt: userPrompt,
        aiConfig: _djAiConfig,
        recentVibes: List<DjVibe>.from(_recentDjVibes),
        recentTrackKeys: Set<String>.from(_recentDjTrackKeys),
        allowOnline: enableAudio || radioFetcher != null,
        setNumber: setNum,
        random: _rng,
        radioFetcher: radioFetcher,
      );

      if (_disposed || _djRequestId != reqId) return null;

      if (djSet == null || djSet.tracks.isEmpty) {
        _djLoading = false;
        _notify();
        return null;
      }

      _djSetNumber = setNum;
      _currentDjSet = djSet;
      _djActive = true;
      _djLoading = false;
      _recentDjVibes.add(djSet.vibe);
      if (_recentDjVibes.length > 5) {
        _recentDjVibes.removeAt(0);
      }
      for (final t in djSet.tracks) {
        _recentDjTrackKeys.add(MuseController._normalizeKey(t));
      }
      if (_recentDjTrackKeys.length > 36) {
        final keep = _recentDjTrackKeys
            .skip(_recentDjTrackKeys.length - 24)
            .toSet();
        _recentDjTrackKeys
          ..clear()
          ..addAll(keep);
      }
      _notify();

      await playLocalTrack(
        djSet.tracks.first,
        queue: djSet.tracks,
        index: 0,
        preserveDj: true,
      );
      return djSet;
    } catch (_) {
      if (!_disposed && _djRequestId == reqId) {
        _djLoading = false;
        _notify();
      }
      return null;
    }
  }
}
