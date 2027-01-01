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
        _onNextTrackChanged();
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
        seedPlaylistName: activeSet.seedPlaylistName,
        seedTrackTitle: activeSet.seedTrackEntry != null
            ? splitTrackArtistTitle(activeSet.seedTrackEntry!).title
            : null,
      );
      _currentDjSet = DjSet(
        id: activeSet.id,
        vibe: activeSet.vibe,
        persona: persona,
        title: activeSet.title,
        subtitle: activeSet.seedPlaylistName != null
            ? '${activeSet.tracks.length} tracks · Seeded from ${activeSet.seedPlaylistName}'
            : (activeSet.includesDiscoveries
                  ? '${activeSet.tracks.length} tracks · ${persona.displayName} mix with fresh picks'
                  : '${activeSet.tracks.length} tracks · ${persona.displayName} from your library'),
        commentary: newComment,
        tracks: activeSet.tracks,
        includesDiscoveries: activeSet.includesDiscoveries,
        spotlightArtist: activeSet.spotlightArtist,
        userPrompt: activeSet.userPrompt,
        seedPlaylistName: activeSet.seedPlaylistName,
        seedTrackEntry: activeSet.seedTrackEntry,
        energyOverride: activeSet.energyOverride,
        trackReasons: activeSet.trackReasons,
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

  void _showDjFeedbackBanner(String message) {
    _djFeedbackBanner = message;
    _djFeedbackBannerTimer?.cancel();
    _djFeedbackBannerTimer = Timer(const Duration(seconds: 3), () {
      if (_disposed) return;
      _djFeedbackBanner = null;
      _notify();
    });
  }

  /// Explicit DJ steering ("More like this" / "Less like this").
  /// Instant 0ms optimistic UI response: updates Taste Memory, boosts or skips
  /// immediately without blocking on SharedPreferences disk I/O or network calls.
  Future<String> giveDjFeedback({required bool positive}) async {
    final key = likeKeyForCurrent();
    if (key.isEmpty) return 'Play a track first to steer Muse DJ.';
    final normKey = MuseController._normalizeKey(key);
    final now = DateTime.now();
    // Guard rapid double-taps on the exact same track & polarity within 1.5s.
    if (normKey.isNotEmpty &&
        _lastDjFeedbackKey == normKey &&
        _lastDjFeedbackPositive == positive &&
        _lastDjFeedbackAt != null &&
        now.difference(_lastDjFeedbackAt!) <
            const Duration(milliseconds: 1500)) {
      return _djFeedbackBanner ??
          (positive
              ? '${_djPersona.displayName} already queued similar tracks.'
              : '${_djPersona.displayName} is switching tracks...');
    }
    _lastDjFeedbackKey = normKey;
    _lastDjFeedbackPositive = positive;
    _lastDjFeedbackAt = now;

    final meta = trackMetadataFor(key);
    _tasteProfile.recordFeedback(
      entry: key,
      positive: positive,
      genre: meta?.genre,
    );
    if (normKey.isNotEmpty) {
      _djFeedbackByTrack[normKey] = positive;
      if (_djFeedbackByTrack.length > 200) {
        _djFeedbackByTrack.remove(_djFeedbackByTrack.keys.first);
      }
    }
    _debouncePref('taste_memory', _persistTasteProfile);

    final parsed = splitTrackArtistTitle(key);
    final targetArtistName = DiscoveryService.primaryArtistName(parsed.artist);
    final targetArtistKey = primaryArtistKey(key);
    final targetGenre = (meta?.genre ?? '').toLowerCase();
    // Collect playlists containing this track for co-occurrence steering
    final sharedPlaylistEntries = <String>[];
    final sharedPlaylistNorms = <String>{};
    if (normKey.isNotEmpty) {
      for (final plName in _playlists) {
        final plTracks = _playlistTracks[plName] ?? const <String>[];
        if (plTracks.any((t) => MuseController._normalizeKey(t) == normKey)) {
          for (final t in plTracks) {
            final tn = MuseController._normalizeKey(t);
            if (tn.isNotEmpty && tn != normKey && sharedPlaylistNorms.add(tn)) {
              sharedPlaylistEntries.add(t);
            }
          }
        }
      }
    }

    if (positive) {
      // Precompute O(N) affinity boost scores within the active set segment
      // so set boundaries stay accurate.
      final upcomingStart = (_localQueueIndex + 1).clamp(0, _localQueue.length);
      final segmentEnd = _activeSetEndIndex();
      bool queueChanged = false;
      if (upcomingStart < segmentEnd) {
        final upcoming = _localQueue.sublist(upcomingStart, segmentEnd);
        final scores = <String, int>{};
        for (final e in upcoming) {
          int s = 0;
          if (targetArtistKey.isNotEmpty &&
              primaryArtistKey(e) == targetArtistKey) {
            s += 3;
          }
          final eg = (trackMetadataFor(e)?.genre ?? '').toLowerCase();
          if (targetGenre.isNotEmpty && eg == targetGenre) {
            s += 2;
          }
          if (sharedPlaylistNorms.contains(MuseController._normalizeKey(e))) {
            s += 2;
          }
          scores[e] = s;
        }
        upcoming.sort((a, b) => (scores[b] ?? 0).compareTo(scores[a] ?? 0));
        _localQueue.replaceRange(upcomingStart, segmentEnd, upcoming);
        queueChanged = true;
      }

      // Inject or promote up to 2 matching tracks from the user's collection (including
      // playlist co-occurring mates or already-prefilled later sets) right up next so
      // "More like this" audibly shapes the next songs immediately while keeping
      // set boundaries exact.
      if (_localQueue.isNotEmpty &&
          (targetArtistKey.isNotEmpty ||
              targetGenre.isNotEmpty ||
              sharedPlaylistEntries.isNotEmpty)) {
        final immediateEnd = min(_localQueue.length, _localQueueIndex + 3);
        final immediateNorms = _localQueue
            .sublist(
              _localQueueIndex.clamp(0, _localQueue.length),
              immediateEnd,
            )
            .map(MuseController._normalizeKey)
            .toSet();
        final pool = <String>[
          if (targetArtistName.isNotEmpty) ...tracksForArtist(targetArtistName),
          ...sharedPlaylistEntries,
          ..._librarySongs.map((f) => f.path),
          ..._likedSongs,
        ];
        final inserts = <String>[];
        for (final cand in pool) {
          final cn = MuseController._normalizeKey(cand);
          if (cn.isEmpty ||
              cn == normKey ||
              immediateNorms.contains(cn) ||
              _tasteProfile.isDisliked(cand)) {
            continue;
          }
          final sameArtist =
              targetArtistKey.isNotEmpty &&
              primaryArtistKey(cand) == targetArtistKey;
          final sameGenre =
              targetGenre.isNotEmpty &&
              (trackMetadataFor(cand)?.genre ?? '').toLowerCase() ==
                  targetGenre;
          final samePlaylist = sharedPlaylistNorms.contains(cn);
          if (sameArtist || sameGenre || samePlaylist) {
            // If this track is already queued further back in a later set, relocate
            // it cleanly without duplicating it or corrupting set boundaries.
            for (int j = _localQueue.length - 1; j >= immediateEnd; j--) {
              if (MuseController._normalizeKey(_localQueue[j]) == cn) {
                _localQueue.removeAt(j);
                _shiftDjBoundaries(j, -1);
              }
            }
            immediateNorms.add(cn);
            inserts.add(cand);
            _recordDjTrackReasons({cn: 'Boosted from your feedback'});
            if (inserts.length >= 2) break;
          }
        }
        if (inserts.isNotEmpty) {
          final insertAt = (_localQueueIndex + 1).clamp(0, _localQueue.length);
          _localQueue.insertAll(insertAt, inserts);
          _shiftDjBoundaries(insertAt, inserts.length);
          queueChanged = true;
        }
      }
      if (queueChanged) {
        _onNextTrackChanged();
      }

      final msg =
          '${_djPersona.displayName} noted: queuing more like "${parsed.title}".';
      _showDjFeedbackBanner(msg);
      _notify();

      // When online in DJ mode, quietly pull 2 extra similar discoveries in the background
      // without adding a single millisecond of tap lag.
      if (enableAudio && _djActive && !_isOffline) {
        final seed = targetArtistName.isNotEmpty ? parsed.artist : parsed.title;
        if (seed.length >= 2) {
          final djReq = _djRequestId;
          unawaited(
            DiscoveryService.discoverSimilarTracks(seed, limit: 4)
                .timeout(const Duration(seconds: 5))
                .then((found) {
                  if (_disposed ||
                      !_djActive ||
                      _djRequestId != djReq ||
                      _djFeedbackByTrack[normKey] == false ||
                      _tasteProfile.isDisliked(key)) {
                    return;
                  }
                  final upcomingNorms = _localQueue
                      .skip(_localQueueIndex.clamp(0, _localQueue.length))
                      .map(MuseController._normalizeKey)
                      .toSet();
                  final added = <String>[];
                  for (final track in found) {
                    final n = MuseController._normalizeKey(track);
                    if (n.isNotEmpty &&
                        n != normKey &&
                        !upcomingNorms.contains(n) &&
                        !_tasteProfile.isDisliked(track)) {
                      upcomingNorms.add(n);
                      added.add(track);
                      _recordDjTrackReasons({
                        n: 'Similar to ${DiscoveryService.primaryArtistName(seed)}',
                      });
                      if (added.length >= 2) break;
                    }
                  }
                  if (added.isNotEmpty) {
                    final at = (_localQueueIndex + 2).clamp(
                      0,
                      _localQueue.length,
                    );
                    _localQueue.insertAll(at, added);
                    _shiftDjBoundaries(at, added.length);
                    _onNextTrackChanged();
                    _notify();
                  }
                })
                .catchError((_) {}),
          );
        }
      }
      return msg;
    } else {
      // Remove any duplicate upcoming occurrence of the disliked track immediately,
      // and demote immediate upcoming tracks by the same artist inside the active set segment.
      bool queueMutated = false;
      if (_localQueueIndex + 1 < _localQueue.length && normKey.isNotEmpty) {
        for (int i = _localQueue.length - 1; i > _localQueueIndex; i--) {
          if (MuseController._normalizeKey(_localQueue[i]) == normKey) {
            _localQueue.removeAt(i);
            _shiftDjBoundaries(i, -1);
            queueMutated = true;
          }
        }
        final segmentEnd = _activeSetEndIndex();
        if (targetArtistKey.isNotEmpty && _localQueueIndex + 2 < segmentEnd) {
          final start = _localQueueIndex + 1;
          final windowEnd = min(segmentEnd, start + 4);
          final demoted = <String>[];
          for (int i = windowEnd - 1; i >= start; i--) {
            if (primaryArtistKey(_localQueue[i]) == targetArtistKey) {
              demoted.add(_localQueue.removeAt(i));
            }
          }
          if (demoted.isNotEmpty) {
            final insertAt = (segmentEnd - demoted.length).clamp(
              start,
              _localQueue.length,
            );
            _localQueue.insertAll(insertAt, demoted.reversed);
            queueMutated = true;
          }
        }
      }
      if (queueMutated) {
        _onNextTrackChanged();
      }
      final msg =
          '${_djPersona.displayName} noted: tuning away from "${parsed.title}".';
      _showDjFeedbackBanner(msg);
      _notify();
      // Fire non-blocking skip so the UI never freezes while the next stream resolves.
      if (_djActive) {
        unawaited(playNext(userInitiated: false));
      }
      return msg;
    }
  }

  /// Exclusive upper index bound of the currently active DJ set segment in `_localQueue`.
  int _activeSetEndIndex() {
    if (!_djActive || _djSetBoundaries.isEmpty) return _localQueue.length;
    for (final b in _djSetBoundaries) {
      if (b.queueStartIndex > _localQueueIndex) {
        return b.queueStartIndex.clamp(0, _localQueue.length);
      }
    }
    return _localQueue.length;
  }

  void _recordDjTrackReasons(Map<String, String> reasons) {
    if (reasons.isEmpty) return;
    _djTrackReasons.addAll(reasons);
    while (_djTrackReasons.length > 120) {
      _djTrackReasons.remove(_djTrackReasons.keys.first);
    }
  }

  List<String> _recentTailArtists() {
    if (_localQueue.isEmpty) return const [];
    final out = <String>[];
    for (int i = _localQueue.length - 1; i >= 0 && out.length < 2; i--) {
      final a = primaryArtistKey(_localQueue[i]);
      if (a.isNotEmpty) out.add(a);
    }
    return out.reversed.toList();
  }

  /// Launches a curated Muse DJ session (offline-capable + live discovery when online).
  Future<DjSet?> startMuseDj({
    DjVibe vibe = DjVibe.autoMix,
    RadioFetcher? radioFetcher,
  }) async {
    return _loadDjSet(
      vibe: vibe,
      resetHistory: true,
      lockVibe: vibe != DjVibe.autoMix,
      clearEnergyOverride: true,
      radioFetcher: radioFetcher,
    );
  }

  /// Launches an endless Muse DJ session seeded directly from a user playlist,
  /// blending its tracks with co-occurring taste and multi-seed discoveries.
  Future<DjSet?> startDjFromPlaylist(
    String playlistName, {
    RadioFetcher? radioFetcher,
  }) async {
    if (!_playlists.contains(playlistName) ||
        (_playlistTracks[playlistName]?.isEmpty ?? true)) {
      return null;
    }
    return _loadDjSet(
      vibe: DjVibe.autoMix,
      resetHistory: true,
      seedPlaylistName: playlistName,
      lockVibe: true,
      clearEnergyOverride: true,
      radioFetcher: radioFetcher,
    );
  }

  /// Launches an endless Muse DJ session anchored around a single track.
  Future<DjSet?> startDjFromTrack(
    String entry, {
    RadioFetcher? radioFetcher,
  }) async {
    final trimmed = entry.trim();
    if (trimmed.isEmpty) return null;
    return _loadDjSet(
      vibe: DjVibe.autoMix,
      resetHistory: true,
      seedTrackEntry: trimmed,
      lockVibe: true,
      clearEnergyOverride: true,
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
      lockVibe: true,
      clearEnergyOverride: true,
      radioFetcher: radioFetcher,
    );
  }

  /// Smoothly transitions to a fresh DJ vibe set.
  Future<DjSet?> switchDjVibe({
    DjVibe? vibe,
    RadioFetcher? radioFetcher,
  }) async {
    final chosen = vibe ?? DjVibe.autoMix;
    return _loadDjSet(
      vibe: chosen,
      resetHistory: false,
      lockVibe: chosen != DjVibe.autoMix,
      clearEnergyOverride: true,
      radioFetcher: radioFetcher,
    );
  }

  /// Toggles whether endless auto-refills stay locked to the current vibe/prompt/seed
  /// or automatically rotate across fresh vibes on each set.
  void toggleDjLockVibe() {
    if (!_djActive) return;
    _djLockVibe = !_djLockVibe;
    if (_djLockVibe) {
      final cur = _currentDjSet;
      _djLockedVibe = cur?.vibe ?? _djLockedVibe;
      _djActivePrompt = cur?.userPrompt;
      _djSeedPlaylist =
          (cur?.seedPlaylistName != null &&
              _playlists.contains(cur!.seedPlaylistName))
          ? cur.seedPlaylistName
          : null;
      _djSeedTrack = cur?.seedTrackEntry;
      _showDjFeedbackBanner(
        '${_djPersona.displayName} locked to ${cur?.title ?? 'this vibe'}.',
      );
    } else {
      _djLockedVibe = null;
      _djActivePrompt = null;
      _djSeedPlaylist = null;
      _djSeedTrack = null;
      _showDjFeedbackBanner(
        '${_djPersona.displayName} will auto-rotate vibes on future sets.',
      );
    }
    _notify();
  }

  /// Steers live energy curve (Auto / Chill / Balanced / High) with 0ms lag:
  /// immediately prioritizes matching tracks within each upcoming DJ set segment
  /// (preserving set boundaries cleanly) and shapes future refills.
  void setDjEnergyOverride(TrackEnergy? target) {
    if (_djEnergyOverride == target) return;
    _djEnergyOverride = target;
    if (_djActive &&
        target != null &&
        _localQueueIndex + 1 < _localQueue.length) {
      final upcomingStart = _localQueueIndex + 1;
      final splitPoints = <int>[
        upcomingStart,
        for (final b in _djSetBoundaries)
          if (b.queueStartIndex > upcomingStart &&
              b.queueStartIndex < _localQueue.length)
            b.queueStartIndex,
        _localQueue.length,
      ];
      bool changed = false;
      for (int s = 0; s + 1 < splitPoints.length; s++) {
        final segStart = splitPoints[s];
        final segEnd = splitPoints[s + 1];
        if (segEnd - segStart <= 1) continue;
        final seg = _localQueue.sublist(segStart, segEnd);
        final matching = <String>[];
        final rest = <String>[];
        for (final e in seg) {
          final energy = DiscoveryService.classifyEnergy(
            e,
            genre: trackMetadataFor(e)?.genre,
          );
          if (energy == target) {
            matching.add(e);
          } else {
            rest.add(e);
          }
        }
        if (matching.isNotEmpty) {
          _localQueue.replaceRange(segStart, segEnd, [...matching, ...rest]);
          changed = true;
        }
      }
      if (changed) {
        _onNextTrackChanged();
      }
    }
    _showDjFeedbackBanner(
      target == null
          ? '${_djPersona.displayName} returned to automatic energy balance.'
          : '${_djPersona.displayName} steered upcoming tracks toward ${DiscoveryService.energyLabel(target)}.',
    );
    _notify();
  }

  /// Saves the live Muse DJ session (active + upcoming tracks) into a new playlist.
  /// Returns the saved playlist name, or `null` if no tracks are active.
  Future<String?> saveDjSetAsPlaylist({String? customName}) async {
    final activeSet = _currentDjSet;
    final rawEntries = <String>[];
    if (_localQueue.isNotEmpty && _localQueueIndex >= 0) {
      rawEntries.addAll(_localQueue.sublist(_localQueueIndex));
    } else if (activeSet != null) {
      rawEntries.addAll(activeSet.tracks);
    }
    final deduped = <String>[];
    final seen = <String>{};
    for (final e in rawEntries) {
      final k = MuseController._normalizeKey(e);
      if (k.isNotEmpty && seen.add(k)) {
        deduped.add(e);
        if (deduped.length >= 40) break;
      }
    }
    if (deduped.isEmpty) return null;

    final base = (customName != null && customName.trim().isNotEmpty)
        ? customName.trim()
        : 'Muse DJ · ${activeSet?.title ?? 'Live Mix'}';
    String chosen = base;
    int suffix = 2;
    while (_playlists.contains(chosen)) {
      chosen = '$base ($suffix)';
      suffix++;
    }
    final created = await createPlaylist(chosen);
    if (!created) return null;
    _playlistTracks[chosen] = deduped;
    _invalidateCollectionCaches();
    _showDjFeedbackBanner('Saved ${deduped.length} tracks to "$chosen".');
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$chosen', deduped);
    } catch (_) {}
    return chosen;
  }

  /// Clears all disliked track and artist penalties from Taste Memory so
  /// previously skipped tracks can re-enter DJ sets.
  Future<int> clearDjDislikedTracks() async {
    final cleared = _tasteProfile.clearDisliked();
    _djFeedbackByTrack.removeWhere((_, positive) => !positive);
    if (cleared > 0) {
      _showDjFeedbackBanner(
        'Reset $cleared skipped or disliked items from Taste Memory.',
      );
      _notify();
      await _persistTasteProfile();
    }
    return cleared;
  }

  /// Exits Muse DJ mode while keeping the current track playing.
  void stopMuseDj() {
    if (!_djActive && _currentDjSet == null && !_djLoading) return;
    _clearDjSessionState();
    _notify();
  }

  void _syncActiveDjSetForIndex(int queueIdx) {
    if (!_djActive || _djSetBoundaries.isEmpty) return;
    ({int queueStartIndex, int setNumber, DjSet set})? matched;
    for (final b in _djSetBoundaries) {
      if (b.queueStartIndex <= queueIdx) {
        matched = b;
      } else {
        break;
      }
    }
    if (matched != null &&
        (_currentDjSet?.id != matched.set.id ||
            _djSetNumber != matched.setNumber)) {
      _currentDjSet = matched.set;
      _djSetNumber = matched.setNumber;
      _notify();
    }
  }

  void _shiftDjBoundaries(int atIndex, int delta) {
    if (_djSetBoundaries.isEmpty || delta == 0) return;
    for (int i = 0; i < _djSetBoundaries.length; i++) {
      final b = _djSetBoundaries[i];
      final shouldShift = delta > 0
          ? (b.queueStartIndex >= atIndex && b.queueStartIndex > 0)
          : (b.queueStartIndex > atIndex);
      if (shouldShift) {
        final next = (b.queueStartIndex + delta).clamp(0, _localQueue.length);
        _djSetBoundaries[i] = (
          queueStartIndex: next,
          setNumber: b.setNumber,
          set: b.set,
        );
      }
    }
    // Remove emptied/duplicate boundary entries (keep the later set that now owns that index).
    final compacted = <({int queueStartIndex, int setNumber, DjSet set})>[];
    for (final b in _djSetBoundaries) {
      if (b.queueStartIndex >= _localQueue.length && _localQueue.isNotEmpty) {
        continue;
      }
      if (compacted.isNotEmpty &&
          compacted.last.queueStartIndex == b.queueStartIndex) {
        compacted[compacted.length - 1] = b;
      } else {
        compacted.add(b);
      }
    }
    _djSetBoundaries
      ..clear()
      ..addAll(compacted);
  }

  /// Keeps endless Muse DJ memory-bounded during long overnight sessions by
  /// trimming old already-played tracks behind the cursor.
  void _trimPlayedDjHistory() {
    const keepHistory = 16;
    if (_crossfadeActive || _localQueueIndex <= 24) return;
    final removeCount = _localQueueIndex - keepHistory;
    if (removeCount <= 0 || removeCount >= _localQueue.length) return;
    _localQueue.removeRange(0, removeCount);
    _localQueueIndex -= removeCount;
    // Shift boundaries and keep the LAST boundary <= 0 clamped to 0 (owns kept history).
    final updated = <({int queueStartIndex, int setNumber, DjSet set})>[];
    ({int queueStartIndex, int setNumber, DjSet set})? lastZeroOwner;
    for (final b in _djSetBoundaries) {
      final shifted = b.queueStartIndex - removeCount;
      if (shifted <= 0) {
        lastZeroOwner = (
          queueStartIndex: 0,
          setNumber: b.setNumber,
          set: b.set,
        );
      } else {
        updated.add((
          queueStartIndex: shifted,
          setNumber: b.setNumber,
          set: b.set,
        ));
      }
    }
    _djSetBoundaries
      ..clear()
      ..addAll([?lastZeroOwner, ...updated]);
  }

  /// Seamlessly jumps to an already-downloaded offline track when the network
  /// drops completely during an active Muse DJ session.
  Future<void> _jumpToOfflineTrackForDj() async {
    if (_disposed || !_djActive || _librarySongs.isEmpty) return;
    final currentKey = MuseController._normalizeKey(_nowPlayingPath ?? '');
    // First look for an offline track (or downloaded TITLE match) already queued ahead
    for (int i = _localQueueIndex + 1; i < _localQueue.length; i++) {
      final cand = _localQueue[i];
      if (!cand.startsWith('TITLE:') &&
          !isTempStreamCachePath(cand) &&
          _knownLibraryPaths.contains(cand)) {
        _localQueueIndex = i;
        await playLocalTrack(
          cand,
          queue: _localQueue,
          index: i,
          preserveDj: true,
        );
        return;
      }
      if (cand.startsWith('TITLE:')) {
        final localMatch = findLocalMatchForQuery(cand.substring(6).trim());
        if (localMatch != null && _knownLibraryPaths.contains(localMatch)) {
          _localQueue[i] = localMatch;
          _localQueueIndex = i;
          await playLocalTrack(
            localMatch,
            queue: _localQueue,
            index: i,
            preserveDj: true,
          );
          return;
        }
      }
    }
    // Otherwise append a fresh Offline Road Mix batch and start immediately
    final offlinePool = _librarySongs
        .map((f) => f.path)
        .where((p) => MuseController._normalizeKey(p) != currentKey)
        .toList();
    if (offlinePool.isEmpty) {
      offlinePool.add(_librarySongs.first.path);
    }
    offlinePool.shuffle(_rng);
    final insertAt = (_localQueueIndex + 1).clamp(0, _localQueue.length);
    final batch = offlinePool.take(8).toList();
    _localQueue.insertAll(insertAt, batch);
    _shiftDjBoundaries(insertAt, batch.length);
    _localQueueIndex = insertAt;
    await playLocalTrack(
      _localQueue[_localQueueIndex],
      queue: _localQueue,
      index: _localQueueIndex,
      preserveDj: true,
    );
  }

  /// Proactively appends the next fresh DJ set in the background whenever the
  /// upcoming DJ queue drops to <=3 tracks so Muse DJ plays forever without
  /// stopping after 5-7 songs (until the user stops playback or sleep timer fires).
  Future<bool> _ensureDjQueueFilled({
    bool forceImmediate = false,
    RadioFetcher? radioFetcher,
  }) async {
    if (_disposed || !_djActive) return false;
    final remaining = _localQueue.length - 1 - _localQueueIndex;
    if (!forceImmediate && remaining > 3) return false;
    if (_djRefilling) {
      if (forceImmediate && _djRefillFuture != null) {
        await _djRefillFuture;
        return !_disposed &&
            _djActive &&
            (_localQueueIndex + 1 < _localQueue.length);
      }
      return false;
    }

    _djRefilling = true;
    _syncWakeLock();
    final future = _runDjQueueRefill(radioFetcher: radioFetcher);
    _djRefillFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_djRefillFuture, future)) {
        _djRefillFuture = null;
        _djRefilling = false;
      }
      _syncWakeLock();
      audioHandler?.syncState();
    }
  }

  Future<bool> _runDjQueueRefill({RadioFetcher? radioFetcher}) async {
    final reqId = _djRequestId;
    try {
      _trimPlayedDjHistory();
      final nextSetNum =
          (_djQueuedSetNumber > _djSetNumber
              ? _djQueuedSetNumber
              : _djSetNumber) +
          1;
      final stayOfflineOnly =
          _isOffline || _currentDjSet?.vibe == DjVibe.offlineRoadMix;
      final allowOnline =
          !stayOfflineOnly && (enableAudio || radioFetcher != null);
      final activeSeedPl =
          (!stayOfflineOnly &&
              _djSeedPlaylist != null &&
              _playlists.contains(_djSeedPlaylist))
          ? _djSeedPlaylist
          : null;
      final activeSeedTrack = (!stayOfflineOnly && activeSeedPl == null)
          ? _djSeedTrack
          : null;
      final refillVibe = stayOfflineOnly
          ? DjVibe.offlineRoadMix
          : (_djLockVibe && _djLockedVibe != null
                ? _djLockedVibe!
                : DjVibe.autoMix);
      final refillPrompt =
          (!stayOfflineOnly &&
              _djLockVibe &&
              activeSeedPl == null &&
              activeSeedTrack == null)
          ? _djActivePrompt
          : null;
      final tailArtists = _recentTailArtists();

      DjSet? nextSet = await DjService.buildSet(
        requestedVibe: refillVibe,
        offlineTracks: _librarySongs.map((f) => f.path).toList(),
        likedTracks: _likedSongs.toList(),
        playlistTracks: _playlists
            .expand((p) => _playlistTracks[p] ?? const <String>[])
            .toList(),
        playlistGroups: _playlistTracks,
        recentlyPlayed: _recentlyPlayed,
        playCounts: _playCounts,
        topArtists: topArtists,
        trackMetadata: _trackMetadata,
        tasteProfile: _tasteProfile,
        persona: _djPersona,
        discoveryLevel: _djDiscoveryLevel,
        userPrompt: refillPrompt,
        seedPlaylistName: activeSeedPl,
        seedTrackEntry: activeSeedTrack,
        energyOverride: _djEnergyOverride,
        aiConfig: _djAiConfig,
        recentVibes: List<DjVibe>.from(_recentDjVibes),
        recentTrackKeys: Set<String>.from(_recentDjTrackKeys),
        recentArtists: tailArtists,
        allowOnline: allowOnline,
        setNumber: nextSetNum,
        random: _rng,
        radioFetcher: radioFetcher,
      );

      if (_disposed || !_djActive || _djRequestId != reqId) return false;

      // Small-library / offline safety net: relax recentTrackKeys so endless DJ
      // NEVER stops even if the user only has 3-7 local tracks.
      if (nextSet == null || nextSet.tracks.isEmpty) {
        final activeKey = MuseController._normalizeKey(_nowPlayingPath ?? '');
        nextSet = await DjService.buildSet(
          requestedVibe: refillVibe,
          offlineTracks: _librarySongs.map((f) => f.path).toList(),
          likedTracks: _likedSongs.toList(),
          playlistTracks: _playlists
              .expand((p) => _playlistTracks[p] ?? const <String>[])
              .toList(),
          playlistGroups: _playlistTracks,
          recentlyPlayed: _recentlyPlayed,
          playCounts: _playCounts,
          topArtists: topArtists,
          trackMetadata: _trackMetadata,
          tasteProfile: _tasteProfile,
          persona: _djPersona,
          discoveryLevel: _djDiscoveryLevel,
          userPrompt: refillPrompt,
          seedPlaylistName: activeSeedPl,
          seedTrackEntry: activeSeedTrack,
          energyOverride: _djEnergyOverride,
          aiConfig: _djAiConfig,
          recentVibes: List<DjVibe>.from(_recentDjVibes),
          recentTrackKeys: activeKey.isNotEmpty ? {activeKey} : const {},
          recentArtists: tailArtists,
          allowOnline: allowOnline,
          setNumber: nextSetNum,
          random: _rng,
          radioFetcher: radioFetcher,
        );
      }

      if (_disposed || !_djActive || _djRequestId != reqId) return false;
      if (nextSet == null || nextSet.tracks.isEmpty) return false;

      // Avoid immediate back-to-back duplicate with currently playing or tail track
      final upcomingNorms = _localQueue
          .skip(_localQueueIndex.clamp(0, _localQueue.length))
          .map(MuseController._normalizeKey)
          .toSet();
      final toAppend = <String>[];
      for (final t in nextSet.tracks) {
        final k = MuseController._normalizeKey(t);
        if (k.isNotEmpty && upcomingNorms.add(k)) {
          toAppend.add(t);
        }
      }
      if (toAppend.isEmpty) {
        // Every track in the fresh set was already in upcoming (tiny library):
        // append a shuffled copy avoiding immediate repeat of the very last track.
        final tailKey = _localQueue.isNotEmpty
            ? MuseController._normalizeKey(_localQueue.last)
            : '';
        final cycled = List<String>.from(nextSet.tracks)..shuffle(_rng);
        if (cycled.length > 1 &&
            MuseController._normalizeKey(cycled.first) == tailKey) {
          cycled.add(cycled.removeAt(0));
        }
        toAppend.addAll(cycled);
      }

      final startIdx = _localQueue.length;
      _localQueue.addAll(toAppend);
      _recordDjTrackReasons(nextSet.trackReasons);
      _djQueuedSetNumber = nextSetNum;
      _djSetBoundaries.add((
        queueStartIndex: startIdx,
        setNumber: nextSetNum,
        set: nextSet,
      ));
      _recentDjVibes.add(nextSet.vibe);
      if (_recentDjVibes.length > 5) {
        _recentDjVibes.removeAt(0);
      }
      for (final t in toAppend) {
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
      _onNextTrackChanged();
      _notify();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<DjSet?> _loadDjSet({
    required DjVibe vibe,
    required bool resetHistory,
    String? userPrompt,
    String? seedPlaylistName,
    String? seedTrackEntry,
    bool? lockVibe,
    bool clearEnergyOverride = false,
    RadioFetcher? radioFetcher,
  }) async {
    final reqId = ++_djRequestId;
    final candidateEnergy = clearEnergyOverride ? null : _djEnergyOverride;
    final candidateRecentVibes = resetHistory
        ? const <DjVibe>[]
        : List<DjVibe>.from(_recentDjVibes);
    final candidateRecentKeys = resetHistory
        ? const <String>{}
        : Set<String>.from(_recentDjTrackKeys);
    final nextSetNum = resetHistory ? 1 : (_djSetNumber + 1);

    _djPendingSeedPlaylist = seedPlaylistName;
    _djLoading = true;
    _notify();

    try {
      final djSet = await DjService.buildSet(
        requestedVibe: vibe,
        offlineTracks: _librarySongs.map((f) => f.path).toList(),
        likedTracks: _likedSongs.toList(),
        playlistTracks: _playlists
            .expand((p) => _playlistTracks[p] ?? const <String>[])
            .toList(),
        playlistGroups: _playlistTracks,
        recentlyPlayed: _recentlyPlayed,
        playCounts: _playCounts,
        topArtists: topArtists,
        trackMetadata: _trackMetadata,
        tasteProfile: _tasteProfile,
        persona: _djPersona,
        discoveryLevel: _djDiscoveryLevel,
        userPrompt: userPrompt,
        seedPlaylistName: seedPlaylistName,
        seedTrackEntry: seedTrackEntry,
        energyOverride: candidateEnergy,
        aiConfig: _djAiConfig,
        recentVibes: candidateRecentVibes,
        recentTrackKeys: candidateRecentKeys,
        allowOnline: !_isOffline && (enableAudio || radioFetcher != null),
        setNumber: nextSetNum,
        random: _rng,
        radioFetcher: radioFetcher,
      );

      if (_disposed || _djRequestId != reqId) return null;

      if (djSet == null || djSet.tracks.isEmpty) {
        _djLoading = false;
        _djPendingSeedPlaylist = null;
        _notify();
        return null;
      }

      // Atomic commit: only mutate active session state once buildSet succeeded.
      if (resetHistory) {
        _recentDjVibes.clear();
        _recentDjTrackKeys.clear();
      }
      _djEnergyOverride = candidateEnergy;
      _djRefilling = false;
      _djPendingSeedPlaylist = null;

      // Persist session intent so endless refills stay faithful to user mood/seed
      final trimmedPrompt = userPrompt?.trim();
      final hasPrompt = trimmedPrompt != null && trimmedPrompt.isNotEmpty;
      final resolvedSeedPl = djSet.seedPlaylistName ?? seedPlaylistName;
      final resolvedSeedTrack = djSet.seedTrackEntry ?? seedTrackEntry;
      final shouldLock =
          lockVibe ??
          (hasPrompt ||
              resolvedSeedPl != null ||
              resolvedSeedTrack != null ||
              vibe != DjVibe.autoMix);
      _djLockVibe = shouldLock;
      _djLockedVibe = shouldLock ? djSet.vibe : null;
      _djActivePrompt = hasPrompt ? trimmedPrompt : null;
      _djSeedPlaylist = resolvedSeedPl;
      _djSeedTrack = resolvedSeedTrack;

      _djSetNumber = nextSetNum;
      _djQueuedSetNumber = nextSetNum;
      _currentDjSet = djSet;
      _djTrackReasons.clear();
      _recordDjTrackReasons(djSet.trackReasons);
      _djSetBoundaries
        ..clear()
        ..add((queueStartIndex: 0, setNumber: nextSetNum, set: djSet));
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
        _djPendingSeedPlaylist = null;
        _notify();
      }
      return null;
    }
  }
}
