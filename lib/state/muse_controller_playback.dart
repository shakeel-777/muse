part of 'muse_controller.dart';

extension MuseControllerPlayback on MuseController {
  int? _nextLocalIndex() {
    if (_localQueue.isEmpty) return null;
    if (_localQueueIndex < 0 || _localQueueIndex >= _localQueue.length) {
      return 0;
    }
    if (_djActive) {
      final nextIdx = _localQueueIndex + 1;
      return nextIdx < _localQueue.length ? nextIdx : null;
    }
    if (_repeat) return _localQueueIndex;
    if (_shuffle) {
      if (_localQueue.length == 1) return 0;
      if (_plannedShuffleLocalNext != null &&
          _plannedShuffleLocalNext! >= 0 &&
          _plannedShuffleLocalNext! < _localQueue.length &&
          _plannedShuffleLocalNext != _localQueueIndex) {
        return _plannedShuffleLocalNext;
      }
      _plannedShuffleLocalNext =
          (_localQueueIndex + 1 + _rng.nextInt(_localQueue.length - 1)) %
          _localQueue.length;
      return _plannedShuffleLocalNext;
    }
    final nextIdx = _localQueueIndex + 1;
    if (nextIdx >= _localQueue.length) return null;
    return nextIdx;
  }

  int? _nextStreamIndex() {
    if (_streamQueue.isEmpty) return null;
    if (_streamQueueIndex < 0 || _streamQueueIndex >= _streamQueue.length) {
      return 0;
    }
    if (_repeat) return _streamQueueIndex;
    if (_shuffle) {
      if (_streamQueue.length == 1) return 0;
      if (_plannedShuffleStreamNext != null &&
          _plannedShuffleStreamNext! >= 0 &&
          _plannedShuffleStreamNext! < _streamQueue.length &&
          _plannedShuffleStreamNext != _streamQueueIndex) {
        return _plannedShuffleStreamNext;
      }
      _plannedShuffleStreamNext =
          (_streamQueueIndex + 1 + _rng.nextInt(_streamQueue.length - 1)) %
          _streamQueue.length;
      return _plannedShuffleStreamNext;
    }
    final nextIdx = _streamQueueIndex + 1;
    if (nextIdx >= _streamQueue.length) return null;
    return nextIdx;
  }

  Future<void> _maybeCrossfadeLocalOrTitle(
    String nextEntry,
    int targetLocalIndex,
  ) async {
    if (nextEntry.startsWith('TITLE:')) {
      final q = nextEntry.substring(6).trim();
      final localMatch = findLocalMatchForQuery(q);
      if (localMatch != null && _knownLibraryPaths.contains(localMatch)) {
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
      var quality = _resolveEffectiveStreamQuality();
      var direct = YouTubeService.cachedDirectStreamFor(
        cachedVideo.id.value,
        quality: quality,
      );
      if (direct == null && quality != _streamQuality) {
        final prefDirect = YouTubeService.cachedDirectStreamFor(
          cachedVideo.id.value,
          quality: _streamQuality,
        );
        if (prefDirect != null) {
          quality = _streamQuality;
          direct = prefDirect;
        }
      }
      if (direct == null) return;
      // On mobile, only crossfade streams whose opening chunk is already warm in RAM
      // so weak cellular links never stall a dual-deck crossfade.
      if ((Platform.isAndroid || Platform.isIOS) &&
          !LocalStreamProxy.instance.hasWarmHead(
            cachedVideo.id.value,
            quality,
          )) {
        return;
      }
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
        nextStreamQuality: quality,
        nextBitrateKbps: direct.bitrateKbps,
        targetLocalIndex: targetLocalIndex,
      );
      return;
    }

    if (_knownLibraryPaths.contains(nextEntry)) {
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
    DirectStreamInfo direct, {
    StreamQuality? quality,
  }) async {
    final effQ = quality ?? _resolveEffectiveStreamQuality();
    if ((Platform.isAndroid || Platform.isIOS) &&
        !LocalStreamProxy.instance.hasWarmHead(nextVideo.id.value, effQ)) {
      return;
    }
    final entry = formatVideoTitleEntry(nextVideo);
    final source = await _sourceForDirectStream(
      nextVideo,
      direct,
      quality: effQ,
    );
    await _executeCrossfade(
      source: source,
      isNextStream: true,
      queueEntry: entry,
      displayPath: entry,
      streamVideo: nextVideo,
      nextStreamQuality: effQ,
      nextBitrateKbps: direct.bitrateKbps,
      streamQueueIndex: nextIdx,
    );
  }

  Future<void> _executeCrossfade({
    required Source source,
    required bool isNextStream,
    required String queueEntry,
    required String displayPath,
    Video? streamVideo,
    StreamQuality? nextStreamQuality,
    int? nextBitrateKbps,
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
    _deckACompletedDuringCrossfade = false;
    final wasStream = _isCurrentTrackStream;
    bool stillValid() =>
        !_disposed &&
        _crossfadeActive &&
        _playRequestId == reqId &&
        _crossfadeGen == gen;
    try {
      await _crossfade.setVolume(0);
      if (!stillValid()) return;
      await _crossfade.play(source).timeout(const Duration(seconds: 4));
      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await _crossfade.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }

      // Measure real remaining time after Deck B prepares; cap to 16 smooth steps (~200ms)
      // to keep platform-channel volume calls crisp and finish BEFORE Deck A hits EOF.
      final curRemMs = _duration > Duration.zero
          ? (_duration - positionNotifier.value).inMilliseconds
          : _crossfadeSeconds * 1000;
      final fadeMs = curRemMs.clamp(600, _crossfadeSeconds * 1000);
      final steps = (fadeMs ~/ 200).clamp(4, 16);
      final stepDelay = Duration(
        milliseconds: (fadeMs ~/ steps).clamp(80, 250),
      );
      for (int i = 1; i <= steps; i++) {
        if (!stillValid()) {
          if (!_disposed) await _crossfade.stop();
          return;
        }
        await Future.delayed(stepDelay);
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

      // Verify Deck B is still actively playing before promoting it so an async
      // native decode error on Deck B falls back cleanly instead of swapping to silence.
      if (_crossfade.state == PlayerState.stopped ||
          _crossfade.state == PlayerState.completed) {
        throw StateError('Crossfade deck stopped before handoff');
      }

      // True zero-glitch A/B deck swap: detach listeners from Deck A and bind
      // Deck B BEFORE stopping Deck A so AudioService never sees a Stopped blip!
      final handoffPos =
          await _crossfade.getCurrentPosition() ??
          Duration(milliseconds: fadeMs);
      if (!stillValid()) {
        if (!_disposed) await _crossfade.stop();
        return;
      }

      // Commit deck promotion and all metadata atomically BEFORE any await.
      final newReqId = ++_playRequestId;
      final oldPrimary = _swapAudioDecks();
      _playerState = PlayerState.playing;
      _crossfadeTriggeredReqId = -1;
      _crossfadeActive = false;
      _trackTransitioning = false;
      _startSeekInFlight = false;
      _isCurrentTrackStream = isNextStream;
      _playingFromTempCache =
          isNextStream && isTempStreamCachePath(displayPath);
      _activeStreamQuality = isNextStream
          ? (nextStreamQuality ?? _resolveEffectiveStreamQuality())
          : null;
      _activeStreamBitrateKbps = isNextStream ? nextBitrateKbps : null;
      _adaptiveSteppedDown =
          isNextStream &&
          _adaptiveQualityEnabled &&
          _activeStreamQuality != null &&
          _activeStreamQuality!.index < _streamQuality.index;
      _streamRecoveryAttempts = 0;
      _consecutiveStreamFailures = 0;
      _trackStartedAt = DateTime.now();
      _lastPosAdvanceAt = DateTime.now();
      _lastObservedPlayPos = handoffPos;
      _plannedShuffleLocalNext = null;
      _plannedShuffleStreamNext = null;
      _loopStart = null;
      _loopEnd = null;
      if (streamQueueIndex != null) {
        _streamQueueIndex = streamQueueIndex;
      } else if (targetLocalIndex != null && _localQueue.isNotEmpty) {
        // Re-locate queueEntry dynamically in case "More like this" inserted tracks mid-fade.
        int resolved = targetLocalIndex.clamp(0, _localQueue.length - 1);
        if (_localQueue[resolved] != queueEntry) {
          final searchStart = (_localQueueIndex + 1).clamp(
            0,
            _localQueue.length,
          );
          final found = _localQueue.indexOf(queueEntry, searchStart);
          if (found != -1) resolved = found;
        }
        _localQueueIndex = resolved;
        if (_djActive) {
          _syncActiveDjSetForIndex(_localQueueIndex);
        }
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
      _duration =
          (streamVideo?.duration != null &&
              streamVideo!.duration! > Duration.zero)
          ? streamVideo.duration!
          : (trackMetadataFor(displayPath)?.duration ?? Duration.zero);
      _playbackError = null;

      _syncProxyActiveTrack(
        videoId: (isNextStream && !_playingFromTempCache)
            ? streamVideo?.id.value
            : null,
        quality: _activeStreamQuality,
        isLocalOrCached: !isNextStream || _playingFromTempCache,
      );
      _syncWakeLock(forceRefresh: true);
      unawaited(oldPrimary.stop().catchError((_) {}));
      unawaited(
        player
            .setVolume(_effectiveVolume(forStream: isNextStream))
            .catchError((_) {}),
      );
      _notify();

      if (_duration == Duration.zero) {
        final d = await player.getDuration();
        if (_disposed || _playRequestId != newReqId) return;
        if (d != null && d > Duration.zero) {
          _duration = d;
          _notify();
        }
      }

      final artPath = cachedArtPathFor(displayPath);
      audioHandler?.updateItem(
        MediaItem(
          id: streamVideo?.id.value ?? displayPath,
          album: isNextStream ? 'Muse Streaming' : 'Muse',
          title: parsed.title,
          artist: _nowPlayingArtist,
          duration: _duration > Duration.zero ? _duration : null,
          artUri: artPath != null && _existingArtFiles.contains(artPath)
              ? Uri.file(artPath)
              : (streamVideo != null
                    ? Uri.tryParse(streamVideo.thumbnails.highResUrl)
                    : null),
        ),
      );
      audioHandler?.syncPosition(handoffPos, force: true);
      audioHandler?.syncState();

      unawaited(_addToRecentlyPlayed(displayPath));
      unawaited(_recordPlay(displayPath));
      unawaited(_persistSession());
      _extractPalette(displayPath);
      _schedulePrefetchNextTrack();
      if (_djActive) {
        unawaited(_ensureDjQueueFilled());
      }
    } catch (_) {
      // Deck A was never stopped before swap. Restore volume; if Deck A already
      // finished while Deck B was failing, advance immediately so playback/DJ never stalls.
      if (!_disposed) {
        try {
          await _crossfade.stop();
          if (_playRequestId == reqId) {
            await player.setVolume(_effectiveVolume());
          }
        } catch (_) {}
      }
      final finishedWhileFading =
          _deckACompletedDuringCrossfade ||
          player.state == PlayerState.completed;
      if (_crossfadeGen == gen) {
        _crossfadeActive = false;
      }
      if (finishedWhileFading && !_disposed && _playRequestId == reqId) {
        _deckACompletedDuringCrossfade = false;
        unawaited(playNext(userInitiated: false));
      }
    } finally {
      if (_crossfadeGen == gen) {
        _crossfadeActive = false;
        audioHandler?.syncState();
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
    Duration? initialPosition,
  }) async {
    _lastPosTick = null;
    if (!preserveDj && _djActive) {
      _djActive = false;
      _djRefilling = false;
      _currentDjSet = null;
      _djSetBoundaries.clear();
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

    if (_djActive) {
      _syncActiveDjSetForIndex(_localQueueIndex);
      if ((_localQueue.length - 1 - _localQueueIndex) <= 3) {
        unawaited(_ensureDjQueueFilled());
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
        await _playVerifiedLocalFile(
          localMatch,
          initialPosition: initialPosition,
        );
        return;
      }

      await _streamQueryPreservingQueue(
        query,
        initialPosition: initialPosition,
      );
      return;
    }

    await _playVerifiedLocalFile(entry, initialPosition: initialPosition);
  }

  Future<void> _playVerifiedLocalFile(
    String path, {
    Duration? initialPosition,
  }) async {
    final reqId = ++_playRequestId;
    _recoveryGen++;
    _recoveringStream = false;
    _trackTransitioning = false;
    _startSeekInFlight = false;
    _interruptedByAudioFocus = false;
    _crossfadeTriggeredReqId = -1;
    _pendingSeekTarget = null;
    _pendingStartSeek = initialPosition;
    _seekGuardUntil = null;
    _volumeRampGen++;
    _crossfadeGen++;
    _crossfadeActive = false;
    _loopStart = null;
    _loopEnd = null;
    _playbackError = null;
    _isBuffering = false;
    _bufferingStartedAt = null;
    _waitingForNetworkResume = false;
    _isCurrentTrackStream = false;
    _playingFromTempCache = false;
    _activeStreamQuality = null;
    _activeStreamBitrateKbps = null;
    _adaptiveSteppedDown = false;
    _plannedShuffleLocalNext = null;
    _plannedShuffleStreamNext = null;
    _trackStartedAt = DateTime.now();
    _prefetchDelayTimer?.cancel();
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
    positionNotifier.value = initialPosition ?? Duration.zero;
    _duration = trackMetadataFor(path)?.duration ?? Duration.zero;
    _syncProxyActiveTrack(isLocalOrCached: true);
    _notify();

    unawaited(_addToRecentlyPlayed(path));
    unawaited(_recordPlay(path));
    if (enableAudio) {
      unawaited(_persistSession());
    } else {
      await _persistSession();
    }
    _extractPalette(path);

    final imgPath = coverArtPathFor(path);
    audioHandler?.updateItem(
      MediaItem(
        id: path,
        album: 'Muse',
        title: parsed.title,
        artist: _nowPlayingArtist,
        duration: _duration > Duration.zero ? _duration : null,
        artUri: _existingArtFiles.contains(imgPath) ? Uri.file(imgPath) : null,
      ),
    );

    if (!enableAudio) return;
    _trackTransitioning = true;
    _syncWakeLock(forceRefresh: true);
    audioHandler?.syncState();
    try {
      await _crossfade.stop();
      await player.stop();
      if (_disposed || _playRequestId != reqId) return;
      _streamRecoveryAttempts = 0;
      _consecutiveStreamFailures = 0;
      _lastPosAdvanceAt = DateTime.now();
      _lastObservedPlayPos = initialPosition ?? Duration.zero;
      final deferredSeek = _pendingStartSeek;
      _pendingStartSeek = null;
      await _playSourceSafely(
        DeviceFileSource(path),
        initialPosition: deferredSeek,
        reqId: reqId,
        forStream: false,
      );
      if (_disposed || _playRequestId != reqId) return;
      _needsResumeLoad = false;
      final lateSeek = _pendingStartSeek;
      _pendingStartSeek = null;
      final finalPos = lateSeek ?? deferredSeek;
      if (lateSeek != null) {
        try {
          await player.seek(lateSeek).timeout(const Duration(seconds: 4));
        } catch (_) {}
      }
      if (finalPos != null) {
        positionNotifier.value = finalPos;
        _lastObservedPlayPos = finalPos;
        audioHandler?.syncPosition(finalPos, force: true);
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await player.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }
      _schedulePrefetchNextTrack();
    } catch (e) {
      if (_disposed || _playRequestId != reqId) return;
      if (_djActive && _consecutiveStreamFailures < 4) {
        _consecutiveStreamFailures++;
        _trackTransitioning = false;
        unawaited(playNext(userInitiated: false));
        return;
      }
      _playbackError = 'Could not play "$name": $e';
      _notify();
    } finally {
      if (_playRequestId == reqId) {
        _trackTransitioning = false;
        _syncWakeLock();
        audioHandler?.syncState();
      }
    }
  }

  Future<void> _streamQueryPreservingQueue(
    String query, {
    Duration? initialPosition,
  }) async {
    final reqId = ++_playRequestId;
    _recoveryGen++;
    _recoveringStream = false;
    _trackTransitioning = false;
    _startSeekInFlight = false;
    _interruptedByAudioFocus = false;
    _crossfadeTriggeredReqId = -1;
    _pendingSeekTarget = null;
    _pendingStartSeek = initialPosition;
    _seekGuardUntil = null;
    _volumeRampGen++;
    _crossfadeGen++;
    _crossfadeActive = false;
    _loopStart = null;
    _loopEnd = null;
    _playbackError = null;
    _isBuffering = true;
    _bufferingStartedAt = DateTime.now();
    _waitingForNetworkResume = false;
    _isCurrentTrackStream = true;
    _playingFromTempCache = false;
    final initialQuality = _resolveEffectiveStreamQuality();
    _activeStreamQuality = initialQuality;
    _activeStreamBitrateKbps = null;
    _adaptiveSteppedDown =
        _adaptiveQualityEnabled && initialQuality.index < _streamQuality.index;
    _plannedShuffleLocalNext = null;
    _plannedShuffleStreamNext = null;
    _trackStartedAt = DateTime.now();
    _prefetchDelayTimer?.cancel();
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
    positionNotifier.value = initialPosition ?? Duration.zero;
    _lastObservedPlayPos = initialPosition ?? Duration.zero;
    _duration = trackMetadataFor('TITLE:$query')?.duration ?? Duration.zero;
    _syncProxyActiveTrack(videoId: null);
    _syncWakeLock(forceRefresh: true);
    audioHandler?.syncState();
    _notify();

    unawaited(_addToRecentlyPlayed('TITLE:$query'));
    unawaited(_recordPlay('TITLE:$query'));
    if (enableAudio) {
      unawaited(_persistSession());
    } else {
      await _persistSession();
    }

    if (enableAudio) {
      try {
        await _crossfade.stop();
        await player.stop();
      } catch (_) {}
      if (_disposed || _playRequestId != reqId) return;
    }

    if (!enableAudio) {
      _isBuffering = false;
      _bufferingStartedAt = null;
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
        _bufferingStartedAt = null;
        if (_djActive && _isOffline && _librarySongs.isNotEmpty) {
          await _jumpToOfflineTrackForDj();
          return;
        }
        if (_djActive && !_isOffline && _consecutiveStreamFailures < 4) {
          _consecutiveStreamFailures++;
          _notify();
          unawaited(playNext(userInitiated: false));
          return;
        }
        if (_djActive && _librarySongs.isNotEmpty) {
          _consecutiveStreamFailures = 0;
          await _jumpToOfflineTrackForDj();
          return;
        }
        _playbackError = 'Could not find "$query" online.';
        _syncWakeLock();
        audioHandler?.syncState();
        _notify();
        return;
      }
      var quality = _resolveEffectiveStreamQuality();
      var localTempPath = await YouTubeService.existingCachedTempPath(
        best,
        quality: quality,
      );
      if (localTempPath == null && quality != _streamQuality) {
        final preferredTemp = await YouTubeService.existingCachedTempPath(
          best,
          quality: _streamQuality,
        );
        if (preferredTemp != null) {
          localTempPath = preferredTemp;
          quality = _streamQuality;
        }
      }
      if (_disposed || _playRequestId != reqId) return;

      _activeStreamQuality = quality;
      _adaptiveSteppedDown =
          _adaptiveQualityEnabled && quality.index < _streamQuality.index;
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
          duration: _duration > Duration.zero ? _duration : null,
          artUri: Uri.tryParse(best.thumbnails.highResUrl),
        ),
      );

      _streamRecoveryAttempts = 0;
      _lastPosAdvanceAt = DateTime.now();
      if (_disposed || _playRequestId != reqId) return;

      Duration? appliedStartPos;
      Duration? takePendingStartPos({Duration? fallback}) {
        final deferred = _pendingStartSeek;
        _pendingStartSeek = null;
        return deferred ?? fallback;
      }

      if (localTempPath != null) {
        _nowPlayingPath = localTempPath;
        _playingFromTempCache = true;
        _warmTempVideoIds.add(best.id.value);
        _syncProxyActiveTrack(isLocalOrCached: true);
        _extractPalette(localTempPath);
        _notify();
        appliedStartPos = takePendingStartPos();
        await _playSourceSafely(
          DeviceFileSource(localTempPath),
          initialPosition:
              appliedStartPos != null && appliedStartPos > Duration.zero
              ? appliedStartPos
              : null,
          reqId: reqId,
          forStream: true,
        );
      } else {
        // Fast progressive streaming via local loopback ranged proxy (64 KB opening slice,
        // 3-chunk lookahead, 16 MB RAM ring, auto retry), with quality-aware temp-cache fallback.
        bool startedDirect = false;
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
          _activeStreamBitrateKbps = direct.bitrateKbps;
          _playingFromTempCache = false;
          _syncProxyActiveTrack(videoId: best.id.value, quality: quality);
          _nowPlayingPath = 'TITLE:$query';
          _extractPalette('TITLE:$query');
          _notify();
          appliedStartPos = takePendingStartPos();
          await _playSourceSafely(
            source,
            initialPosition:
                appliedStartPos != null && appliedStartPos > Duration.zero
                ? appliedStartPos
                : null,
            reqId: reqId,
            forStream: true,
            timeout: const Duration(seconds: 15),
          );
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
          final fallbackQuality = quality == StreamQuality.high
              ? StreamQuality.balanced
              : StreamQuality.dataSaver;
          _bufferingStartedAt = DateTime.now();
          final fallbackPath = await YouTubeService.cacheStreamToTemp(
            best,
            quality: fallbackQuality,
          ).timeout(const Duration(seconds: 35));
          if (_disposed || _playRequestId != reqId) return;
          _activeStreamQuality = fallbackQuality;
          _activeStreamBitrateKbps = null;
          _adaptiveSteppedDown =
              _adaptiveQualityEnabled &&
              fallbackQuality.index < _streamQuality.index;
          _playingFromTempCache = true;
          _warmTempVideoIds.add(best.id.value);
          _syncProxyActiveTrack(isLocalOrCached: true);
          _nowPlayingPath = fallbackPath;
          _extractPalette(fallbackPath);
          _notify();
          appliedStartPos = takePendingStartPos(fallback: appliedStartPos);
          await _playSourceSafely(
            DeviceFileSource(fallbackPath),
            initialPosition:
                appliedStartPos != null && appliedStartPos > Duration.zero
                ? appliedStartPos
                : null,
            reqId: reqId,
            forStream: true,
            timeout: const Duration(seconds: 12),
          );
        }
      }
      if (_disposed || _playRequestId != reqId) return;
      _needsResumeLoad = false;
      final lateSeek = _pendingStartSeek;
      _pendingStartSeek = null;
      if (lateSeek != null) {
        try {
          await player.seek(lateSeek).timeout(const Duration(seconds: 4));
        } catch (_) {}
        appliedStartPos = lateSeek;
      }
      if (appliedStartPos != null) {
        positionNotifier.value = appliedStartPos;
        _lastObservedPlayPos = appliedStartPos;
        audioHandler?.syncPosition(appliedStartPos, force: true);
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await player.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }
      _isBuffering = false;
      _bufferingStartedAt = null;
      _consecutiveStreamFailures = 0;
      _lastPosAdvanceAt = DateTime.now();
      _syncWakeLock(forceRefresh: true);
      audioHandler?.syncState();
      _notify();
      _schedulePrefetchNextTrack();
    } catch (_) {
      if (_disposed || _playRequestId != reqId) return;
      _isBuffering = false;
      _bufferingStartedAt = null;
      final offline = await _checkCurrentlyOffline();
      if (_disposed || _playRequestId != reqId) return;
      if (offline) {
        if (_djActive && _librarySongs.isNotEmpty) {
          await _jumpToOfflineTrackForDj();
          return;
        }
        _waitingForNetworkResume = true;
        _networkResumePos =
            _pendingStartSeek ?? initialPosition ?? positionNotifier.value;
        _syncProxyActiveTrack(videoId: null);
        _playbackError = 'No connection for "$query". Will auto-resume online.';
        _syncWakeLock();
        audioHandler?.syncState();
        _notify();
        return;
      }
      if ((_djActive || hasNextTrack) && _consecutiveStreamFailures < 4) {
        _consecutiveStreamFailures++;
        _notify();
        unawaited(playNext(userInitiated: false));
        return;
      }
      if (_djActive && _librarySongs.isNotEmpty) {
        _consecutiveStreamFailures = 0;
        await _jumpToOfflineTrackForDj();
        return;
      }
      _syncProxyActiveTrack(videoId: null);
      _playbackError = 'Stream failed for "$query". Check connection or retry.';
      _syncWakeLock();
      audioHandler?.syncState();
      _notify();
    }
  }

  /// Quietly pre-resolves Video IDs, direct stream URLs, and opening head chunks
  /// (chunk 0 & chunk 1) in [LocalStreamProxy] for zero-gap next-track starts.
  void _prefetchNextTrack() {
    if (!enableAudio || _isOffline || !_prebufferNextEnabled) return;
    final isMobile = Platform.isAndroid || Platform.isIOS;
    if (_localQueue.isNotEmpty) {
      final indices = <int>[];
      final next1 = _nextLocalIndex();
      if (next1 != null && next1 >= 0 && next1 < _localQueue.length) {
        indices.add(next1);
        if (!isMobile &&
            !_shuffle &&
            !_repeat &&
            next1 + 1 < _localQueue.length) {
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
            if (best == null || _disposed || !_prebufferNextEnabled) return;
            final quality = _resolveEffectiveStreamQuality();
            final cachedTemp = await YouTubeService.existingCachedTempPath(
              best,
              quality: quality,
            );
            if (cachedTemp != null) {
              _warmTempVideoIds.add(best.id.value);
              if (!_disposed) _notify();
              return;
            }
            final direct = await YouTubeService.resolveDirectStream(
              best,
              quality: quality,
            );
            if (warmHead && !_disposed && _prebufferNextEnabled) {
              await LocalStreamProxy.instance.warmTrack(
                video: best,
                direct: direct,
                quality: quality,
                headChunks: 2,
              );
              if (!_disposed &&
                  LocalStreamProxy.instance.hasWarmHead(
                    best.id.value,
                    quality,
                  )) {
                _notify();
              }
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
      final indices = <int>[];
      final next1 = _nextStreamIndex();
      if (next1 != null && next1 >= 0 && next1 < _streamQueue.length) {
        indices.add(next1);
        if (!isMobile &&
            !_shuffle &&
            !_repeat &&
            next1 + 1 < _streamQueue.length) {
          indices.add(next1 + 1);
        }
      }
      for (int i = 0; i < indices.length; i++) {
        final nextIdx = indices[i];
        if (nextIdx == _streamQueueIndex && !_repeat) continue;
        final nextVideo = _streamQueue[nextIdx];
        final key = 'vid:${nextVideo.id.value}';
        if (!_prefetchingKeys.add(key)) continue;
        final warmHead = i == 0;
        Future<void>(() async {
          try {
            if (isVideoDownloaded(nextVideo)) return;
            final quality = _resolveEffectiveStreamQuality();
            final cachedTemp = await YouTubeService.existingCachedTempPath(
              nextVideo,
              quality: quality,
            );
            if (cachedTemp != null) {
              _warmTempVideoIds.add(nextVideo.id.value);
              if (!_disposed) _notify();
              return;
            }
            final direct = await YouTubeService.resolveDirectStream(
              nextVideo,
              quality: quality,
            );
            if (warmHead && !_disposed && _prebufferNextEnabled) {
              await LocalStreamProxy.instance.warmTrack(
                video: nextVideo,
                direct: direct,
                quality: quality,
                headChunks: 2,
              );
              if (!_disposed &&
                  LocalStreamProxy.instance.hasWarmHead(
                    nextVideo.id.value,
                    quality,
                  )) {
                _notify();
              }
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
    Duration? initialPosition,
  }) async {
    final reqId = ++_playRequestId;
    _recoveryGen++;
    _recoveringStream = false;
    _trackTransitioning = false;
    _startSeekInFlight = false;
    _interruptedByAudioFocus = false;
    _crossfadeTriggeredReqId = -1;
    _pendingSeekTarget = null;
    _seekGuardUntil = null;
    _lastPosTick = null;
    if (_djActive) {
      _djActive = false;
      _djRefilling = false;
      _currentDjSet = null;
      _djSetBoundaries.clear();
    }
    _crossfadeActive = false;
    _loopStart = null;
    _loopEnd = null;
    _playbackError = null;
    _isBuffering = true;
    _bufferingStartedAt = DateTime.now();
    _waitingForNetworkResume = false;
    _isCurrentTrackStream = true;
    _playingFromTempCache = false;
    final initialQuality = _resolveEffectiveStreamQuality();
    _activeStreamQuality = initialQuality;
    _activeStreamBitrateKbps = null;
    _adaptiveSteppedDown =
        _adaptiveQualityEnabled && initialQuality.index < _streamQuality.index;
    _plannedShuffleLocalNext = null;
    _plannedShuffleStreamNext = null;
    _trackStartedAt = DateTime.now();
    _prefetchDelayTimer?.cancel();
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
    _pendingStartSeek = initialPosition;
    _volumeRampGen++;
    positionNotifier.value = initialPosition ?? Duration.zero;
    _lastObservedPlayPos = initialPosition ?? Duration.zero;
    _duration = video.duration ?? Duration.zero;
    _syncProxyActiveTrack(
      videoId: enableAudio ? null : video.id.value,
      quality: initialQuality,
    );
    _syncWakeLock(forceRefresh: true);
    audioHandler?.syncState();
    _notify();

    unawaited(_addToRecentlyPlayed(streamEntry));
    unawaited(_recordPlay(streamEntry));
    if (enableAudio) {
      unawaited(_persistSession());
    } else {
      await _persistSession();
    }

    audioHandler?.updateItem(
      MediaItem(
        id: video.id.value,
        album: 'Muse Streaming',
        title: name,
        artist: video.author,
        duration: _duration > Duration.zero ? _duration : null,
        artUri: Uri.tryParse(video.thumbnails.highResUrl),
      ),
    );

    if (enableAudio) {
      try {
        await _crossfade.stop();
        await player.stop();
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
        var quality = _resolveEffectiveStreamQuality();
        var existingTemp = await YouTubeService.existingCachedTempPath(
          video,
          quality: quality,
        );
        if (existingTemp == null && quality != _streamQuality) {
          final preferredTemp = await YouTubeService.existingCachedTempPath(
            video,
            quality: _streamQuality,
          );
          if (preferredTemp != null) {
            existingTemp = preferredTemp;
            quality = _streamQuality;
          }
        }
        if (_disposed || _playRequestId != reqId) return;

        _activeStreamQuality = quality;
        _adaptiveSteppedDown =
            _adaptiveQualityEnabled && quality.index < _streamQuality.index;

        Duration? appliedStartPos;
        Duration? takePendingStartPos({Duration? fallback}) {
          final deferred = _pendingStartSeek;
          _pendingStartSeek = null;
          return deferred ?? fallback;
        }

        if (existingTemp != null) {
          _nowPlayingPath = existingTemp;
          _playingFromTempCache = true;
          _warmTempVideoIds.add(video.id.value);
          _syncProxyActiveTrack(isLocalOrCached: true);
          _extractPalette(existingTemp);
          _notify();
          appliedStartPos = takePendingStartPos();
          await _playSourceSafely(
            DeviceFileSource(existingTemp),
            initialPosition:
                appliedStartPos != null && appliedStartPos > Duration.zero
                ? appliedStartPos
                : null,
            reqId: reqId,
            forStream: true,
          );
        } else {
          bool startedDirect = false;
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
            _activeStreamBitrateKbps = direct.bitrateKbps;
            _playingFromTempCache = false;
            _syncProxyActiveTrack(videoId: video.id.value, quality: quality);
            _nowPlayingPath = streamEntry;
            _extractPalette(streamEntry);
            _notify();
            appliedStartPos = takePendingStartPos();
            await _playSourceSafely(
              source,
              initialPosition:
                  appliedStartPos != null && appliedStartPos > Duration.zero
                  ? appliedStartPos
                  : null,
              reqId: reqId,
              forStream: true,
              timeout: const Duration(seconds: 15),
            );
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
            final fallbackQuality = quality == StreamQuality.high
                ? StreamQuality.balanced
                : StreamQuality.dataSaver;
            _bufferingStartedAt = DateTime.now();
            final tempPath = await YouTubeService.cacheStreamToTemp(
              video,
              quality: fallbackQuality,
            ).timeout(const Duration(seconds: 35));
            if (_disposed || _playRequestId != reqId) return;
            _activeStreamQuality = fallbackQuality;
            _activeStreamBitrateKbps = null;
            _adaptiveSteppedDown =
                _adaptiveQualityEnabled &&
                fallbackQuality.index < _streamQuality.index;
            _playingFromTempCache = true;
            _warmTempVideoIds.add(video.id.value);
            _syncProxyActiveTrack(isLocalOrCached: true);
            _nowPlayingPath = tempPath;
            _extractPalette(tempPath);
            _notify();
            appliedStartPos = takePendingStartPos(fallback: appliedStartPos);
            await _playSourceSafely(
              DeviceFileSource(tempPath),
              initialPosition:
                  appliedStartPos != null && appliedStartPos > Duration.zero
                  ? appliedStartPos
                  : null,
              reqId: reqId,
              forStream: true,
              timeout: const Duration(seconds: 12),
            );
          }
        }
        if (_disposed || _playRequestId != reqId) return;
        _needsResumeLoad = false;
        final lateSeek = _pendingStartSeek;
        _pendingStartSeek = null;
        if (lateSeek != null) {
          try {
            await player.seek(lateSeek).timeout(const Duration(seconds: 4));
          } catch (_) {}
          appliedStartPos = lateSeek;
        }
        if (appliedStartPos != null) {
          positionNotifier.value = appliedStartPos;
          _lastObservedPlayPos = appliedStartPos;
          audioHandler?.syncPosition(appliedStartPos, force: true);
        }
        if ((_playbackRate - 1.0).abs() > 0.01) {
          try {
            await player.setPlaybackRate(_playbackRate);
          } catch (_) {}
        }
      }
      _isBuffering = false;
      _bufferingStartedAt = null;
      _consecutiveStreamFailures = 0;
      _lastPosAdvanceAt = DateTime.now();
      _syncWakeLock(forceRefresh: true);
      audioHandler?.syncState();
      _notify();
      _schedulePrefetchNextTrack();
    } catch (_) {
      if (_disposed || _playRequestId != reqId) return;
      _isBuffering = false;
      _bufferingStartedAt = null;
      final offline = await _checkCurrentlyOffline();
      if (_disposed || _playRequestId != reqId) return;
      if (offline) {
        _waitingForNetworkResume = true;
        _networkResumePos =
            _pendingStartSeek ?? initialPosition ?? positionNotifier.value;
        _syncProxyActiveTrack(videoId: null);
        _playbackError = 'No connection for "$name". Will auto-resume online.';
        _syncWakeLock();
        audioHandler?.syncState();
        _notify();
        return;
      }
      if (hasNextTrack && _consecutiveStreamFailures < 4) {
        _consecutiveStreamFailures++;
        _notify();
        unawaited(playNext(userInitiated: false));
        return;
      }
      _syncProxyActiveTrack(videoId: null);
      _playbackError = 'Stream failed for "$name". Check connection or retry.';
      _syncWakeLock();
      audioHandler?.syncState();
      _notify();
    }
  }

  Future<void> retryCurrentStream({Duration? initialPosition}) async {
    _waitingForNetworkResume = false;
    _streamRecoveryAttempts = 0;
    _consecutiveStreamFailures = 0;
    final v = _currentStreamVideo;
    if (v != null && _localQueue.isEmpty) {
      await playStreamTrack(
        v,
        queue: _streamQueue,
        index: _streamQueueIndex,
        initialPosition: initialPosition,
      );
    } else if (_localQueue.isNotEmpty &&
        _localQueueIndex >= 0 &&
        _localQueueIndex < _localQueue.length) {
      await playLocalTrack(
        _localQueue[_localQueueIndex],
        queue: _localQueue,
        index: _localQueueIndex,
        preserveDj: _djActive,
        initialPosition: initialPosition,
      );
    } else if (_nowPlayingPath != null && File(_nowPlayingPath!).existsSync()) {
      await playLocalTrack(
        _nowPlayingPath!,
        preserveDj: _djActive,
        initialPosition: initialPosition,
      );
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
          final planned = _plannedShuffleStreamNext;
          _plannedShuffleStreamNext = null;
          _streamQueueIndex =
              (planned != null &&
                  planned >= 0 &&
                  planned < _streamQueue.length &&
                  planned != _streamQueueIndex)
              ? planned
              : (_streamQueueIndex +
                        1 +
                        _rng.nextInt(_streamQueue.length - 1)) %
                    _streamQueue.length;
        } else if (_streamQueueIndex + 1 >= _streamQueue.length &&
            _autoplayEnabled &&
            enableAudio &&
            !_autoplayFetching &&
            _nowPlayingTitle != null) {
          _trackTransitioning = true;
          _syncWakeLock();
          audioHandler?.syncState();
          bool appended = false;
          try {
            appended = await _appendAutoplayStreamTracks(
              _nowPlayingTitle!,
              reqId,
            );
          } finally {
            if (_playRequestId == reqId) {
              _trackTransitioning = false;
              _syncWakeLock();
              audioHandler?.syncState();
            }
          }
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
    } else if (_djActive) {
      // Endless Muse DJ: always advances through sets (superseding any persisted repeat flag)
      // and refills proactively ahead of the end so it plays continuously until user stops or timer fires.
      if (_localQueueIndex + 1 >= _localQueue.length) {
        _trackTransitioning = true;
        _syncWakeLock();
        try {
          await _ensureDjQueueFilled(forceImmediate: true);
        } finally {
          if (_playRequestId == reqId) {
            _trackTransitioning = false;
            _syncWakeLock();
          }
        }
        if (_disposed || _playRequestId != reqId || _localQueue.isEmpty) {
          return;
        }
      } else if ((_localQueue.length - 1 - _localQueueIndex) <= 3) {
        unawaited(_ensureDjQueueFilled());
      }
      if (_localQueueIndex + 1 < _localQueue.length) {
        _localQueueIndex = _localQueueIndex + 1;
      } else {
        // Small-library fallback: cycle cleanly without ever stopping DJ!
        _localQueueIndex = 0;
      }
    } else if (!_repeat) {
      if (_shuffle && _localQueue.length > 1) {
        final planned = _plannedShuffleLocalNext;
        _plannedShuffleLocalNext = null;
        _localQueueIndex =
            (planned != null &&
                planned >= 0 &&
                planned < _localQueue.length &&
                planned != _localQueueIndex)
            ? planned
            : (_localQueueIndex + 1 + _rng.nextInt(_localQueue.length - 1)) %
                  _localQueue.length;
      } else if (_localQueueIndex + 1 >= _localQueue.length &&
          _autoplayEnabled &&
          enableAudio &&
          !_autoplayFetching &&
          _nowPlayingTitle != null) {
        _trackTransitioning = true;
        _syncWakeLock();
        audioHandler?.syncState();
        bool appended = false;
        try {
          appended = await _appendAutoplayLocalTracks(_nowPlayingTitle!, reqId);
        } finally {
          if (_playRequestId == reqId) {
            _trackTransitioning = false;
            _syncWakeLock();
            audioHandler?.syncState();
          }
        }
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
    } else if (_djActive || !_repeat) {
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
      _shiftDjBoundaries(insertAt, 1);
    }
    _onNextTrackChanged();
    _notify();
  }

  void addToQueueEnd(String path) {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      _promoteStreamQueueToLocalQueue();
    }
    _localQueue.add(path);
    _onNextTrackChanged();
    _notify();
  }

  void queueStreamNext(Video video) {
    if (_localQueue.isNotEmpty) {
      final insertAt = (_localQueueIndex + 1).clamp(0, _localQueue.length);
      _localQueue.insert(insertAt, formatVideoTitleEntry(video));
      _shiftDjBoundaries(insertAt, 1);
      _onNextTrackChanged();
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
    _onNextTrackChanged();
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
        if (_djActive && _currentDjSet != null) {
          _djSetBoundaries
            ..clear()
            ..add((
              queueStartIndex: 0,
              setNumber: _djSetNumber,
              set: _currentDjSet!,
            ));
        }
      } else {
        _localQueue = [];
        _localQueueIndex = -1;
      }
    }
    _onNextTrackChanged();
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
    _onNextTrackChanged();
    _notify();
  }

  void removeUpcomingAt(int upcomingIndex) {
    if (_localQueue.isEmpty && _streamQueue.isNotEmpty) {
      final idx = (_streamQueueIndex + 1) + upcomingIndex;
      if (idx >= 0 && idx < _streamQueue.length) {
        _streamQueue.removeAt(idx);
        _onNextTrackChanged();
        _notify();
      }
    } else {
      final idx = (_localQueueIndex + 1) + upcomingIndex;
      if (idx >= 0 && idx < _localQueue.length) {
        _localQueue.removeAt(idx);
        _shiftDjBoundaries(idx, -1);
        _onNextTrackChanged();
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
