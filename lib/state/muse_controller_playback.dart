part of 'muse_controller.dart';

extension MuseControllerPlayback on MuseController {
  int? _nextLocalIndex() {
    if (_localQueue.isEmpty) return null;
    if (_localQueueIndex < 0 || _localQueueIndex >= _localQueue.length) {
      return 0;
    }
    if (_repeat) return _localQueueIndex;
    if (_shuffle) {
      if (_localQueue.length == 1) return 0;
      return (_localQueueIndex + 1 + _rng.nextInt(_localQueue.length - 1)) %
          _localQueue.length;
    }
    final nextIdx = _localQueueIndex + 1;
    if (nextIdx >= _localQueue.length) return null;
    return nextIdx;
  }

  Future<void> _maybeCrossfadeLocalOrTitle(
    String nextEntry,
    int targetLocalIndex,
  ) async {
    if (nextEntry.startsWith('TITLE:')) {
      final q = nextEntry.substring(6).trim();
      final localMatch = findLocalMatchForQuery(q);
      if (localMatch != null && File(localMatch).existsSync()) {
        await _executeCrossfade(
          source: DeviceFileSource(localMatch),
          isNextStream: false,
          queueEntry: nextEntry,
          displayPath: localMatch,
          targetLocalIndex: targetLocalIndex,
        );
        return;
      }
      final cachedVideo = YouTubeService.lookupCachedVideoForQuery(q);
      if (cachedVideo == null) return;
      final quality = _streamQuality;
      final direct = YouTubeService.cachedDirectStreamFor(
        cachedVideo.id.value,
        quality: quality,
      );
      if (direct == null) return;
      final source = await _sourceForDirectStream(
        cachedVideo,
        direct,
        quality: quality,
      );
      await _executeCrossfade(
        source: source,
        isNextStream: true,
        queueEntry: nextEntry,
        displayPath: nextEntry,
        streamVideo: cachedVideo,
        targetLocalIndex: targetLocalIndex,
      );
      return;
    }

    if (File(nextEntry).existsSync()) {
      await _executeCrossfade(
        source: DeviceFileSource(nextEntry),
        isNextStream: false,
        queueEntry: nextEntry,
        displayPath: nextEntry,
        targetLocalIndex: targetLocalIndex,
      );
    }
  }

  Future<void> _doCrossfadeStreamVideo(
    Video nextVideo,
    int nextIdx,
    DirectStreamInfo direct,
  ) async {
    final entry = formatVideoTitleEntry(nextVideo);
    final source = await _sourceForDirectStream(nextVideo, direct);
    await _executeCrossfade(
      source: source,
      isNextStream: true,
      queueEntry: entry,
      displayPath: entry,
      streamVideo: nextVideo,
      streamQueueIndex: nextIdx,
    );
  }

  Future<void> _executeCrossfade({
    required Source source,
    required bool isNextStream,
    required String queueEntry,
    required String displayPath,
    Video? streamVideo,
    int? targetLocalIndex,
    int? streamQueueIndex,
  }) async {
    if (_crossfadeActive ||
        !enableAudio ||
        _playerState != PlayerState.playing ||
        _repeat ||
        _sleepEndOfTrack ||
        hasActiveLoop) {
      return;
    }
    final reqId = _playRequestId;
    final gen = ++_crossfadeGen;
    _volumeRampGen++;
    _crossfadeActive = true;
    final wasStream = _isCurrentTrackStream;
    bool stoppedPrimary = false;
    bool stillValid() =>
        !_disposed &&
        _crossfadeActive &&
        _playRequestId == reqId &&
        _crossfadeGen == gen;
    try {
      await _crossfade.setVolume(0);
      if (!stillValid()) return;
      await _crossfade.play(source).timeout(const Duration(seconds: 5));
      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await _crossfade.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }

      final steps = (_crossfadeSeconds * 10).clamp(10, 120);
      for (int i = 1; i <= steps; i++) {
        if (!stillValid()) {
          if (!_disposed) await _crossfade.stop();
          return;
        }
        await Future.delayed(const Duration(milliseconds: 100));
        if (!stillValid()) {
          if (!_disposed) await _crossfade.stop();
          return;
        }
        final v = i / steps;
        final curBase = _effectiveVolume(forStream: wasStream);
        final nextBase = _effectiveVolume(forStream: isNextStream);
        await _crossfade.setVolume((v * nextBase).clamp(0.0, 1.0));
        await player.setVolume(((1.0 - v) * curBase).clamp(0.0, 1.0));
      }

      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }

      await player.stop();
      stoppedPrimary = true;
      await player.setSource(source).timeout(const Duration(seconds: 6));
      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }

      // Capture live position right before atomic handoff.
      // Never call setPlaybackRate BEFORE seek (GStreamer drops concurrent seeks!).
      final handoffPos =
          await _crossfade.getCurrentPosition() ??
          Duration(seconds: _crossfadeSeconds.clamp(1, 12));
      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }

      await player.setVolume(_effectiveVolume(forStream: isNextStream));
      try {
        await player.seek(handoffPos).timeout(const Duration(seconds: 3));
      } catch (_) {}
      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }

      // Stop secondary player immediately at resume to prevent double-audio echo.
      await _crossfade.stop();
      await player.resume();
      if (!stillValid()) {
        if (!_disposed && _playRequestId == reqId) {
          try {
            await player.pause();
          } catch (_) {}
        }
        return;
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await player.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }
      if (!stillValid()) return;

      _isCurrentTrackStream = isNextStream;
      _streamRecoveryAttempts = 0;
      _lastPosAdvanceAt = DateTime.now();
      _loopStart = null;
      _loopEnd = null;
      if (streamQueueIndex != null) {
        _streamQueueIndex = streamQueueIndex;
      } else if (targetLocalIndex != null &&
          targetLocalIndex >= 0 &&
          targetLocalIndex < _localQueue.length) {
        _localQueueIndex = targetLocalIndex;
      }
      _jamVotes.remove(queueEntry);

      final parsed = splitTrackArtistTitle(displayPath);
      final name = songDisplayName(displayPath);
      _nowPlayingTitle = name;
      _nowPlayingPath = displayPath;
      _nowPlayingArtist = parsed.artist.isNotEmpty
          ? parsed.artist
          : (streamVideo?.author ??
                (isNextStream ? 'Muse Streaming' : 'Offline library'));
      _currentStreamEntry = isNextStream ? queueEntry : null;
      _needsResumeLoad = false;
      _currentStreamVideo = streamVideo;
      positionNotifier.value = handoffPos;
      if (streamVideo?.duration != null &&
          streamVideo!.duration! > Duration.zero) {
        _duration = streamVideo.duration!;
      } else {
        _duration = Duration.zero;
      }
      _playbackError = null;
      _notify();

      final imgPath = isNextStream ? null : coverArtPathFor(displayPath);
      audioHandler?.updateItem(
        MediaItem(
          id: streamVideo?.id.value ?? displayPath,
          album: isNextStream ? 'Muse Streaming' : 'Muse',
          title: parsed.title,
          artist: _nowPlayingArtist,
          artUri: imgPath != null && _existingArtFiles.contains(imgPath)
              ? Uri.file(imgPath)
              : (streamVideo != null
                    ? Uri.tryParse(streamVideo.thumbnails.highResUrl)
                    : null),
        ),
      );
      audioHandler?.syncPosition(handoffPos, force: true);

      unawaited(_addToRecentlyPlayed(displayPath));
      unawaited(_recordPlay(displayPath));
      unawaited(_persistSession());
      _extractPalette(displayPath);
      _prefetchNextTrack();
    } catch (_) {
      if (!_disposed) {
        try {
          await _crossfade.stop();
          if (_playRequestId == reqId) {
            await player.setVolume(_effectiveVolume());
          }
        } catch (_) {}
      }
      if (stoppedPrimary && !_disposed && _playRequestId == reqId) {
        _playbackError = 'Crossfade handoff interrupted. Press retry or next.';
        _notify();
      }
    } finally {
      if (_crossfadeGen == gen) {
        _crossfadeActive = false;
      }
    }
  }

  /// Unified playback entry for both local file paths and 'TITLE:Artist - Song' entries.
  /// Preserves the surrounding playlist queue even when streaming a 'TITLE:' track.
  Future<void> playLocalTrack(
    String entry, {
    List<String>? queue,
    int? index,
    bool preserveDj = false,
  }) async {
    _lastPosTick = null;
    if (!preserveDj && _djActive) {
      _djActive = false;
      _currentDjSet = null;
    }
    if (queue != null) {
      _localQueue = List<String>.from(queue);
      _localQueueIndex = index ?? _localQueue.indexOf(entry);
      if (_localQueueIndex < 0) _localQueueIndex = 0;
    } else if (_localQueue.isEmpty) {
      _localQueue = [entry];
      _localQueueIndex = 0;
    } else {
      final found = _localQueue.indexOf(entry);
      if (found != -1) {
        _localQueueIndex = found;
      } else {
        _localQueue.add(entry);
        _localQueueIndex = _localQueue.length - 1;
      }
    }

    // Handle portable 'TITLE:Artist - Song' or expired temp cache entries smoothly
    if (entry.startsWith('TITLE:') ||
        (isTempStreamCachePath(entry) && !File(entry).existsSync())) {
      final query = entry.startsWith('TITLE:')
          ? entry.substring(6).trim()
          : songDisplayName(entry);

      // Prefer an already-downloaded local match if present
      final localMatch = findLocalMatchForQuery(query);
      if (localMatch != null) {
        await _playVerifiedLocalFile(localMatch);
        return;
      }

      await _streamQueryPreservingQueue(query);
      return;
    }

    await _playVerifiedLocalFile(entry);
  }

  Future<void> _playVerifiedLocalFile(String path) async {
    final reqId = ++_playRequestId;
    _pendingSeekTarget = null;
    _pendingStartSeek = null;
    _seekGuardUntil = null;
    _volumeRampGen++;
    _crossfadeGen++;
    _crossfadeActive = false;
    _loopStart = null;
    _loopEnd = null;
    _playbackError = null;
    _isBuffering = false;
    _isCurrentTrackStream = false;
    _currentStreamEntry = null;
    _jamVotes.remove(path);
    _needsResumeLoad = false;
    _currentStreamVideo = null;
    _streamQueue = [];
    _streamQueueIndex = -1;

    final parsed = splitTrackArtistTitle(path);
    final name = songDisplayName(path);
    _nowPlayingTitle = name;
    _nowPlayingPath = path;
    _nowPlayingArtist = parsed.artist.isNotEmpty
        ? parsed.artist
        : 'Offline library';
    positionNotifier.value = Duration.zero;
    _duration = Duration.zero;
    _notify();

    await _addToRecentlyPlayed(path);
    if (_disposed || _playRequestId != reqId) return;
    await _recordPlay(path);
    if (_disposed || _playRequestId != reqId) return;
    await _persistSession();
    if (_disposed || _playRequestId != reqId) return;
    _extractPalette(path);

    final imgPath = coverArtPathFor(path);
    audioHandler?.updateItem(
      MediaItem(
        id: path,
        album: 'Muse',
        title: parsed.title,
        artist: _nowPlayingArtist,
        artUri: File(imgPath).existsSync() ? Uri.file(imgPath) : null,
      ),
    );

    if (!enableAudio) return;
    try {
      await _crossfade.stop();
      await player.stop();
      if (_disposed || _playRequestId != reqId) return;
      _streamRecoveryAttempts = 0;
      _lastPosAdvanceAt = DateTime.now();
      await player.setVolume(_effectiveVolume(forStream: false));
      await player.play(DeviceFileSource(path));
      if (_disposed || _playRequestId != reqId) return;
      _needsResumeLoad = false;
      final deferredSeek = _pendingStartSeek;
      _pendingStartSeek = null;
      if (deferredSeek != null && deferredSeek > Duration.zero) {
        try {
          await player.seek(deferredSeek).timeout(const Duration(seconds: 4));
          positionNotifier.value = deferredSeek;
        } catch (_) {}
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await player.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }
      _prefetchNextTrack();
    } catch (e) {
      if (_disposed || _playRequestId != reqId) return;
      _playbackError = 'Could not play "$name": $e';
      _notify();
    }
  }

  Future<void> _streamQueryPreservingQueue(String query) async {
    final reqId = ++_playRequestId;
    _pendingSeekTarget = null;
    _pendingStartSeek = null;
    _seekGuardUntil = null;
    _volumeRampGen++;
    _crossfadeGen++;
    _crossfadeActive = false;
    _loopStart = null;
    _loopEnd = null;
    _playbackError = null;
    _isBuffering = true;
    _isCurrentTrackStream = true;
    _currentStreamEntry = 'TITLE:$query';
    _jamVotes.remove('TITLE:$query');
    _needsResumeLoad = false;
    _streamQueue = [];
    _streamQueueIndex = -1;

    final parsed = splitTrackArtistTitle('TITLE:$query');
    _nowPlayingTitle = query;
    _nowPlayingPath = 'TITLE:$query';
    _nowPlayingArtist = parsed.artist.isNotEmpty
        ? parsed.artist
        : 'Resolving stream...';
    _currentStreamVideo = null;
    positionNotifier.value = Duration.zero;
    _duration = trackMetadataFor('TITLE:$query')?.duration ?? Duration.zero;
    _notify();

    await _addToRecentlyPlayed('TITLE:$query');
    if (_disposed || _playRequestId != reqId) return;
    await _recordPlay('TITLE:$query');
    if (_disposed || _playRequestId != reqId) return;
    await _persistSession();
    if (_disposed || _playRequestId != reqId) return;

    if (enableAudio) {
      try {
        await _crossfade.stop();
        await player.stop();
      } catch (_) {}
      if (_disposed || _playRequestId != reqId) return;
    }

    if (!enableAudio) {
      _isBuffering = false;
      _notify();
      return;
    }

    try {
      final meta = trackMetadataFor('TITLE:$query');
      final best = await YouTubeService.findBestTrack(
        query,
        targetDuration: meta?.duration,
      );
      if (_disposed || _playRequestId != reqId) return;
      if (best == null) {
        _isBuffering = false;
        _playbackError = 'Could not find "$query" on YouTube.';
        _notify();
        return;
      }
      final localTempPath = await YouTubeService.existingCachedTempPath(best);
      if (_disposed || _playRequestId != reqId) return;

      _currentStreamVideo = best;
      _nowPlayingArtist = parsed.artist.isNotEmpty
          ? parsed.artist
          : best.author;
      if (best.duration != null && best.duration! > Duration.zero) {
        _duration = best.duration!;
      }

      if (_artCacheDir != null) {
        unawaited(
          cacheThumbnailForQuery(_artCacheDir!, query, best).then((artPath) {
            if (artPath != null && !_disposed) {
              _registerArtFile(artPath);
              _extractPalette('TITLE:$query');
              _notify();
            }
          }),
        );
      }

      audioHandler?.updateItem(
        MediaItem(
          id: best.id.value,
          album: 'Muse Streaming',
          title: parsed.title,
          artist: _nowPlayingArtist,
          artUri: Uri.tryParse(best.thumbnails.highResUrl),
        ),
      );

      _streamRecoveryAttempts = 0;
      _lastPosAdvanceAt = DateTime.now();
      await player.setVolume(_effectiveVolume(forStream: true));
      if (_disposed || _playRequestId != reqId) return;

      if (localTempPath != null) {
        _nowPlayingPath = localTempPath;
        _extractPalette(localTempPath);
        _notify();
        await player.play(DeviceFileSource(localTempPath));
      } else {
        // Fast progressive streaming via local loopback ranged proxy (790+ KB/s,
        // auto chunk retry, zero YouTube single-GET throttling), with temp-cache fallback.
        bool startedDirect = false;
        final quality = _streamQuality;
        try {
          final direct = await YouTubeService.resolveDirectStream(
            best,
            quality: quality,
          );
          if (_disposed || _playRequestId != reqId) return;
          final source = await _sourceForDirectStream(
            best,
            direct,
            quality: quality,
          );
          if (_disposed || _playRequestId != reqId) return;
          _nowPlayingPath = 'TITLE:$query';
          _extractPalette('TITLE:$query');
          _notify();
          await player.play(source).timeout(const Duration(seconds: 8));
          startedDirect = true;
        } catch (_) {
          if (_disposed || _playRequestId != reqId) return;
          YouTubeService.invalidateDirectStream(best.id.value);
          try {
            await player.stop();
          } catch (_) {}
        }
        if (_disposed || _playRequestId != reqId) return;

        if (!startedDirect) {
          final fallbackPath = await YouTubeService.cacheStreamToTemp(best);
          if (_disposed || _playRequestId != reqId) return;
          _nowPlayingPath = fallbackPath;
          _extractPalette(fallbackPath);
          _notify();
          await player.play(DeviceFileSource(fallbackPath));
        }
      }
      if (_disposed || _playRequestId != reqId) return;
      _needsResumeLoad = false;
      final deferredSeek = _pendingStartSeek;
      _pendingStartSeek = null;
      if (deferredSeek != null && deferredSeek > Duration.zero) {
        try {
          await player.seek(deferredSeek).timeout(const Duration(seconds: 4));
          positionNotifier.value = deferredSeek;
        } catch (_) {}
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await player.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }
      _isBuffering = false;
      _lastPosAdvanceAt = DateTime.now();
      _notify();
      _prefetchNextTrack();
    } catch (_) {
      if (_disposed || _playRequestId != reqId) return;
      _isBuffering = false;
      _playbackError = 'Stream failed for "$query". Check connection or retry.';
      _notify();
    }
  }

  /// Quietly pre-resolves Video IDs and direct stream URLs for the next 2 tracks
  /// in the queue so track switches and Muse DJ transitions start near-instantly.
  void _prefetchNextTrack() {
    if (!enableAudio) return;
    if (_localQueue.isNotEmpty) {
      final indices = <int>[];
      final next1 = _nextLocalIndex();
      if (next1 != null && next1 >= 0 && next1 < _localQueue.length) {
        indices.add(next1);
        if (!_shuffle && !_repeat && next1 + 1 < _localQueue.length) {
          indices.add(next1 + 1);
        }
      }
      for (int i = 0; i < indices.length; i++) {
        final idx = indices[i];
        final warmHead = i == 0;
        final nextEntry = _localQueue[idx];
        if (!nextEntry.startsWith('TITLE:')) continue;
        final q = nextEntry.substring(6).trim();
        final norm = MuseController._normalizeKey(q);
        if (norm.isEmpty || !_prefetchingKeys.add(norm)) continue;
        Future<void>(() async {
          try {
            if (findLocalMatchForQuery(q) != null) return;
            final meta = trackMetadataFor(nextEntry);
            final best = await YouTubeService.findBestTrack(
              q,
              targetDuration: meta?.duration,
            );
            if (best == null || _disposed) return;
            final quality = _streamQuality;
            final direct = await YouTubeService.resolveDirectStream(
              best,
              quality: quality,
            );
            if (warmHead && !_disposed) {
              unawaited(
                LocalStreamProxy.instance.warmTrack(
                  video: best,
                  direct: direct,
                  quality: quality,
                ),
              );
            }
            if (_artCacheDir != null && !_disposed) {
              final art = await cacheThumbnailForQuery(_artCacheDir!, q, best);
              if (art != null && !_disposed) {
                _registerArtFile(art);
                _notify();
              }
            }
          } catch (_) {
          } finally {
            _prefetchingKeys.remove(norm);
          }
        });
      }
    } else if (_streamQueue.isNotEmpty) {
      for (int offset = 1; offset <= 2; offset++) {
        if (_streamQueue.length <= offset) break;
        final nextIdx = (_streamQueueIndex + offset) % _streamQueue.length;
        if (nextIdx == _streamQueueIndex) continue;
        final nextVideo = _streamQueue[nextIdx];
        final key = 'vid:${nextVideo.id.value}';
        if (!_prefetchingKeys.add(key)) continue;
        final warmHead = offset == 1;
        Future<void>(() async {
          try {
            final quality = _streamQuality;
            final direct = await YouTubeService.resolveDirectStream(
              nextVideo,
              quality: quality,
            );
            if (warmHead && !_disposed) {
              unawaited(
                LocalStreamProxy.instance.warmTrack(
                  video: nextVideo,
                  direct: direct,
                  quality: quality,
                ),
              );
            }
          } catch (_) {
          } finally {
            _prefetchingKeys.remove(key);
          }
        });
      }
    }
  }

  Future<void> playStreamTrack(
    Video video, {
    List<Video>? queue,
    int? index,
  }) async {
    final reqId = ++_playRequestId;
    _pendingSeekTarget = null;
    _seekGuardUntil = null;
    _lastPosTick = null;
    if (_djActive) {
      _djActive = false;
      _currentDjSet = null;
    }
    _crossfadeActive = false;
    _loopStart = null;
    _loopEnd = null;
    _playbackError = null;
    _isBuffering = true;
    _isCurrentTrackStream = true;
    _needsResumeLoad = false;
    _localQueue = [];
    _localQueueIndex = -1;

    if (queue != null && queue.isNotEmpty) {
      _streamQueue = List<Video>.from(queue);
      _streamQueueIndex =
          index ?? _streamQueue.indexWhere((v) => v.id.value == video.id.value);
      if (_streamQueueIndex < 0) _streamQueueIndex = 0;
    } else if (_streamQueue.isEmpty ||
        _streamQueueIndex < 0 ||
        _streamQueueIndex >= _streamQueue.length ||
        _streamQueue[_streamQueueIndex].id.value != video.id.value) {
      _streamQueue = [video];
      _streamQueueIndex = 0;
    }

    final name = cleanDisplayTitle(video.title);
    final streamEntry = formatVideoTitleEntry(video);
    _currentStreamEntry = streamEntry;
    _nowPlayingTitle = name;
    _nowPlayingPath = 'STREAM:${video.id.value}';
    _nowPlayingArtist = video.author;
    _currentStreamVideo = video;
    _pendingStartSeek = null;
    _volumeRampGen++;
    positionNotifier.value = Duration.zero;
    _duration = video.duration ?? Duration.zero;
    _notify();

    await _addToRecentlyPlayed(streamEntry);
    if (_disposed || _playRequestId != reqId) return;
    await _recordPlay(streamEntry);
    if (_disposed || _playRequestId != reqId) return;
    await _persistSession();
    if (_disposed || _playRequestId != reqId) return;

    audioHandler?.updateItem(
      MediaItem(
        id: video.id.value,
        album: 'Muse Streaming',
        title: name,
        artist: video.author,
        artUri: Uri.tryParse(video.thumbnails.highResUrl),
      ),
    );

    if (enableAudio) {
      try {
        await _crossfade.stop();
        await player.stop();
        await player.setVolume(_effectiveVolume(forStream: true));
      } catch (_) {}
      if (_disposed || _playRequestId != reqId) return;
    }

    try {
      if (_artCacheDir != null) {
        unawaited(
          cacheThumbnailForQuery(_artCacheDir!, name, video).then((artPath) {
            if (artPath != null && !_disposed) {
              _registerArtFile(artPath);
              _extractPalette('TITLE:$name');
              _notify();
            }
          }),
        );
      }

      if (enableAudio) {
        _streamRecoveryAttempts = 0;
        _lastPosAdvanceAt = DateTime.now();
        final existingTemp = await YouTubeService.existingCachedTempPath(video);
        if (_disposed || _playRequestId != reqId) return;

        if (existingTemp != null) {
          _nowPlayingPath = existingTemp;
          _extractPalette(existingTemp);
          _notify();
          await player.play(DeviceFileSource(existingTemp));
        } else {
          bool startedDirect = false;
          final quality = _streamQuality;
          try {
            final direct = await YouTubeService.resolveDirectStream(
              video,
              quality: quality,
            );
            if (_disposed || _playRequestId != reqId) return;
            final source = await _sourceForDirectStream(
              video,
              direct,
              quality: quality,
            );
            if (_disposed || _playRequestId != reqId) return;
            _nowPlayingPath = streamEntry;
            _extractPalette(streamEntry);
            _notify();
            await player.play(source).timeout(const Duration(seconds: 8));
            startedDirect = true;
          } catch (_) {
            if (_disposed || _playRequestId != reqId) return;
            YouTubeService.invalidateDirectStream(video.id.value);
            try {
              await player.stop();
            } catch (_) {}
          }
          if (_disposed || _playRequestId != reqId) return;

          if (!startedDirect) {
            final tempPath = await YouTubeService.cacheStreamToTemp(video);
            if (_disposed || _playRequestId != reqId) return;
            _nowPlayingPath = tempPath;
            _extractPalette(tempPath);
            _notify();
            await player.play(DeviceFileSource(tempPath));
          }
        }
        if (_disposed || _playRequestId != reqId) return;
        _needsResumeLoad = false;
        final deferredSeek = _pendingStartSeek;
        _pendingStartSeek = null;
        if (deferredSeek != null && deferredSeek > Duration.zero) {
          try {
            await player.seek(deferredSeek).timeout(const Duration(seconds: 4));
            positionNotifier.value = deferredSeek;
          } catch (_) {}
        }
        if ((_playbackRate - 1.0).abs() > 0.01) {
          try {
            await player.setPlaybackRate(_playbackRate);
          } catch (_) {}
        }
      }
      _isBuffering = false;
      _lastPosAdvanceAt = DateTime.now();
      _notify();
      _prefetchNextTrack();
    } catch (_) {
      if (_disposed || _playRequestId != reqId) return;
      _isBuffering = false;
      _playbackError = 'Stream failed for "$name". Check connection or retry.';
      _notify();
    }
  }

  Future<void> retryCurrentStream() async {
    final v = _currentStreamVideo;
    if (v != null && _localQueue.isEmpty) {
      await playStreamTrack(v, queue: _streamQueue, index: _streamQueueIndex);
    } else if (_localQueue.isNotEmpty &&
        _localQueueIndex >= 0 &&
        _localQueueIndex < _localQueue.length) {
      await playLocalTrack(
        _localQueue[_localQueueIndex],
        queue: _localQueue,
        index: _localQueueIndex,
        preserveDj: _djActive,
      );
    } else if (_nowPlayingPath != null && File(_nowPlayingPath!).existsSync()) {
      await playLocalTrack(_nowPlayingPath!);
    }
  }

  Future<void> playNext({bool userInitiated = true}) async {
    if (userInitiated &&
        !_completionRecordedForActive &&
        _activeSignalKey != null &&
        positionNotifier.value.inSeconds >= 2 &&
        positionNotifier.value.inSeconds < 25 &&
        (_duration == Duration.zero || _duration.inSeconds >= 45)) {
      _tasteProfile.recordQuickSkip(
        entry: _activeSignalKey!,
        genre: trackMetadataFor(_activeSignalKey)?.genre,
      );
      _persistTasteProfile();
    }
    final reqId = _playRequestId;
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      if (_streamQueueIndex < 0 || _streamQueueIndex >= _streamQueue.length) {
        _streamQueueIndex = 0;
      } else if (!_repeat) {
        if (_shuffle && _streamQueue.length > 1) {
          _streamQueueIndex =
              (_streamQueueIndex + 1 + _rng.nextInt(_streamQueue.length - 1)) %
              _streamQueue.length;
        } else if (_streamQueueIndex + 1 >= _streamQueue.length &&
            _autoplayEnabled &&
            enableAudio &&
            !_autoplayFetching &&
            _nowPlayingTitle != null) {
          final appended = await _appendAutoplayStreamTracks(
            _nowPlayingTitle!,
            reqId,
          );
          if (_disposed || _playRequestId != reqId || _streamQueue.isEmpty) {
            return;
          }
          _streamQueueIndex = appended
              ? (_streamQueueIndex + 1).clamp(0, _streamQueue.length - 1)
              : (_streamQueueIndex + 1) % _streamQueue.length;
        } else {
          _streamQueueIndex = (_streamQueueIndex + 1) % _streamQueue.length;
        }
      }
      if (_streamQueue.isEmpty) return;
      await playStreamTrack(
        _streamQueue[_streamQueueIndex],
        queue: _streamQueue,
        index: _streamQueueIndex,
      );
      return;
    }

    if (_localQueue.isEmpty) return;
    if (_localQueueIndex < 0 || _localQueueIndex >= _localQueue.length) {
      _localQueueIndex = 0;
    } else if (!_repeat) {
      if (_djActive &&
          !_shuffle &&
          _localQueueIndex + 1 >= _localQueue.length) {
        final nextSet = await switchDjVibe();
        if (nextSet != null || _disposed || _playRequestId != reqId) return;
      }
      if (_shuffle && _localQueue.length > 1) {
        _localQueueIndex =
            (_localQueueIndex + 1 + _rng.nextInt(_localQueue.length - 1)) %
            _localQueue.length;
      } else if (_localQueueIndex + 1 >= _localQueue.length &&
          _autoplayEnabled &&
          enableAudio &&
          !_autoplayFetching &&
          _nowPlayingTitle != null) {
        final appended = await _appendAutoplayLocalTracks(
          _nowPlayingTitle!,
          reqId,
        );
        if (_disposed || _playRequestId != reqId || _localQueue.isEmpty) {
          return;
        }
        _localQueueIndex = appended
            ? (_localQueueIndex + 1).clamp(0, _localQueue.length - 1)
            : (_localQueueIndex + 1) % _localQueue.length;
      } else {
        _localQueueIndex = (_localQueueIndex + 1) % _localQueue.length;
      }
    }
    if (_localQueue.isEmpty) return;
    await playLocalTrack(
      _localQueue[_localQueueIndex],
      queue: _localQueue,
      index: _localQueueIndex,
      preserveDj: _djActive,
    );
  }

  Future<bool> _appendAutoplayLocalTracks(String seedTitle, int reqId) async {
    _autoplayFetching = true;
    try {
      final radio = await YouTubeService.searchRadio(seedTitle, limit: 10);
      if (_disposed || _playRequestId != reqId) return false;
      final existing = _localQueue.map(MuseController._normalizeKey).toSet();
      int added = 0;
      for (final v in radio) {
        final entry = formatVideoTitleEntry(v);
        if (existing.add(MuseController._normalizeKey(entry))) {
          _localQueue.add(entry);
          added++;
          if (added >= 6) break;
        }
      }
      if (added > 0) {
        _notify();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      _autoplayFetching = false;
    }
  }

  Future<bool> _appendAutoplayStreamTracks(String seedTitle, int reqId) async {
    _autoplayFetching = true;
    try {
      final radio = await YouTubeService.searchRadio(seedTitle, limit: 10);
      if (_disposed || _playRequestId != reqId) return false;
      final existingIds = _streamQueue.map((v) => v.id.value).toSet();
      int added = 0;
      for (final v in radio) {
        if (existingIds.add(v.id.value)) {
          _streamQueue.add(v);
          added++;
          if (added >= 6) break;
        }
      }
      if (added > 0) {
        _notify();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      _autoplayFetching = false;
    }
  }

  Future<void> playPrev() async {
    if (positionNotifier.value.inSeconds > 3) {
      await seek(Duration.zero);
      return;
    }
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      if (_streamQueueIndex < 0 || _streamQueueIndex >= _streamQueue.length) {
        _streamQueueIndex = 0;
      } else if (!_repeat) {
        _streamQueueIndex =
            (_streamQueueIndex - 1 + _streamQueue.length) % _streamQueue.length;
      }
      await playStreamTrack(
        _streamQueue[_streamQueueIndex],
        queue: _streamQueue,
        index: _streamQueueIndex,
      );
      return;
    }

    if (_localQueue.isEmpty) return;
    if (_localQueueIndex < 0 || _localQueueIndex >= _localQueue.length) {
      _localQueueIndex = 0;
    } else if (!_repeat) {
      _localQueueIndex =
          (_localQueueIndex - 1 + _localQueue.length) % _localQueue.length;
    }
    await playLocalTrack(
      _localQueue[_localQueueIndex],
      queue: _localQueue,
      index: _localQueueIndex,
      preserveDj: _djActive,
    );
  }

  void _promoteStreamQueueToLocalQueue() {
    if (_localQueue.isNotEmpty || _streamQueue.isEmpty) return;
    _localQueue = _streamQueue.map(formatVideoTitleEntry).toList();
    _localQueueIndex = _streamQueueIndex.clamp(0, _localQueue.length - 1);
    _streamQueue = [];
    _streamQueueIndex = -1;
  }

  void queueLocalNext(String path) {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      _promoteStreamQueueToLocalQueue();
    }
    if (_localQueue.isEmpty) {
      _localQueue = [path];
      _localQueueIndex = -1;
    } else {
      final insertAt = (_localQueueIndex + 1).clamp(0, _localQueue.length);
      _localQueue.insert(insertAt, path);
    }
    _notify();
  }

  void addToQueueEnd(String path) {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      _promoteStreamQueueToLocalQueue();
    }
    _localQueue.add(path);
    _notify();
  }

  void queueStreamNext(Video video) {
    if (_localQueue.isNotEmpty) {
      final insertAt = (_localQueueIndex + 1).clamp(0, _localQueue.length);
      _localQueue.insert(insertAt, formatVideoTitleEntry(video));
      _notify();
      return;
    }
    if (_streamQueue.isEmpty) {
      _streamQueue = [video];
      _streamQueueIndex = -1;
    } else {
      final insertAt = (_streamQueueIndex + 1).clamp(0, _streamQueue.length);
      _streamQueue.insert(insertAt, video);
    }
    _notify();
  }

  void clearUpcomingQueue() {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      if (_streamQueueIndex >= 0 && _streamQueueIndex < _streamQueue.length) {
        _streamQueue = [_streamQueue[_streamQueueIndex]];
        _streamQueueIndex = 0;
      } else {
        _streamQueue = [];
        _streamQueueIndex = -1;
      }
    } else if (_localQueue.isNotEmpty) {
      if (_localQueueIndex >= 0 && _localQueueIndex < _localQueue.length) {
        _localQueue = [_localQueue[_localQueueIndex]];
        _localQueueIndex = 0;
      } else {
        _localQueue = [];
        _localQueueIndex = -1;
      }
    }
    _persistSession();
    _notify();
  }

  Future<bool> saveQueueAsPlaylist(String rawName) async {
    final name = rawName.trim();
    if (name.isEmpty) return false;
    final entries = <String>[];
    if (_localQueue.isNotEmpty) {
      final start = _localQueueIndex >= 0 ? _localQueueIndex : 0;
      entries.addAll(_localQueue.sublist(start));
    } else if (_streamQueue.isNotEmpty) {
      final start = _streamQueueIndex >= 0 ? _streamQueueIndex : 0;
      for (final v in _streamQueue.sublist(start)) {
        entries.add(formatVideoTitleEntry(v));
      }
    }
    if (entries.isEmpty) return false;
    final created = await createPlaylist(name);
    if (!created) return false;
    _playlistTracks[name] = entries;
    _invalidateCollectionCaches();
    _notify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('playlist_$name', entries);
    } catch (_) {}
    return true;
  }

  void reorderUpcomingQueue(int oldIndex, int newIndex) {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      final base = (_streamQueueIndex + 1).clamp(0, _streamQueue.length);
      final from = base + oldIndex;
      final to = base + newIndex;
      if (from < 0 ||
          from >= _streamQueue.length ||
          to < 0 ||
          to >= _streamQueue.length) {
        return;
      }
      final item = _streamQueue.removeAt(from);
      _streamQueue.insert(to, item);
    } else {
      final base = (_localQueueIndex + 1).clamp(0, _localQueue.length);
      final from = base + oldIndex;
      final to = base + newIndex;
      if (from < 0 ||
          from >= _localQueue.length ||
          to < 0 ||
          to >= _localQueue.length) {
        return;
      }
      final item = _localQueue.removeAt(from);
      _localQueue.insert(to, item);
    }
    _notify();
  }

  void removeUpcomingAt(int upcomingIndex) {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      final idx = (_streamQueueIndex + 1) + upcomingIndex;
      if (idx >= 0 && idx < _streamQueue.length) {
        _streamQueue.removeAt(idx);
        _notify();
      }
    } else {
      final idx = (_localQueueIndex + 1) + upcomingIndex;
      if (idx >= 0 && idx < _localQueue.length) {
        _localQueue.removeAt(idx);
        _notify();
      }
    }
  }

  Future<void> jumpToUpcomingAt(int upcomingIndex) async {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      final idx = (_streamQueueIndex + 1) + upcomingIndex;
      if (idx >= 0 && idx < _streamQueue.length) {
        await playStreamTrack(
          _streamQueue[idx],
          queue: _streamQueue,
          index: idx,
        );
      }
    } else {
      final idx = (_localQueueIndex + 1) + upcomingIndex;
      if (idx >= 0 && idx < _localQueue.length) {
        await playLocalTrack(
          _localQueue[idx],
          queue: _localQueue,
          index: idx,
          preserveDj: _djActive,
        );
      }
    }
  }
}
