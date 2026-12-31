import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'youtube_service.dart';

class _RegisteredStream {
  final Video video;
  DirectStreamInfo direct;
  final StreamQuality quality;
  int resolvedEpoch;

  _RegisteredStream({
    required this.video,
    required this.direct,
    required this.quality,
    required this.resolvedEpoch,
  });
}

class _HeadCacheEntry {
  final Uint8List bytes;
  final int totalBytes;
  final String mimeType;
  final int bitrateKbps;

  const _HeadCacheEntry({
    required this.bytes,
    required this.totalBytes,
    required this.mimeType,
    required this.bitrateKbps,
  });

  bool matches(DirectStreamInfo direct) =>
      totalBytes == direct.totalBytes &&
      mimeType == direct.mimeType &&
      bitrateKbps == direct.bitrateKbps;

  bool matchesMeta(int total, String mime, int bitrate) =>
      totalBytes == total && mimeType == mime && bitrateKbps == bitrate;
}

class _TrackChunkCache {
  final int totalBytes;
  final String mimeType;
  final int bitrateKbps;
  final Map<int, Uint8List> chunks = {};
  int cachedBytes = 0;

  _TrackChunkCache({
    required this.totalBytes,
    required this.mimeType,
    required this.bitrateKbps,
  });

  bool matches(DirectStreamInfo direct) =>
      totalBytes == direct.totalBytes &&
      mimeType == direct.mimeType &&
      bitrateKbps == direct.bitrateKbps;

  bool matchesMeta(int total, String mime, int bitrate) =>
      totalBytes == total && mimeType == mime && bitrateKbps == bitrate;

  void put(
    int chunkIndex,
    Uint8List data,
    int maxBytesPerTrack, {
    int keepFromChunk = 0,
  }) {
    final prev = chunks.remove(chunkIndex);
    if (prev != null) {
      cachedBytes -= prev.length;
    }
    chunks[chunkIndex] = data;
    cachedBytes += data.length;
    while (cachedBytes > maxBytesPerTrack && chunks.length > 1) {
      // Keep chunk 0 hot for fast restarts, and prefer evicting already-played
      // chunks behind the active cursor before discarding chunks ahead.
      int? evictKey;
      if (keepFromChunk > 1) {
        for (final k in chunks.keys) {
          if (k != 0 && k < keepFromChunk) {
            evictKey = k;
            break;
          }
        }
      }
      evictKey ??= chunks.keys.firstWhere(
        (k) => k != 0,
        orElse: () => chunks.keys.first,
      );
      final removed = chunks.remove(evictKey);
      if (removed != null) {
        cachedBytes -= removed.length;
      }
    }
  }

  int evictOldestNonZero() {
    for (final k in chunks.keys) {
      if (k != 0) {
        final removed = chunks.remove(k);
        if (removed != null) {
          cachedBytes -= removed.length;
          return removed.length;
        }
      }
    }
    return 0;
  }
}

/// Optional test hook for substituting upstream byte-range fetches without network I/O.
typedef ProxyChunkFetcher = Future<List<int>> Function({
  required Uri url,
  required int start,
  required int end,
});

/// Loopback-only (`127.0.0.1`) HTTP byte-range streaming proxy that converts
/// GStreamer / Android MediaPlayer requests into fast 256 KB ranged chunks with
/// a 64 KB fast first-audio opening slice, 3-chunk lookahead pipelining,
/// proactive background track pre-buffering into a bounded 16 MB per-track RAM
/// ring, real-time adaptive throughput estimation, live buffer telemetry, and
/// mid-chunk resume + automatic signed-URL refresh on mobile network drops.
class LocalStreamProxy {
  static final LocalStreamProxy instance = LocalStreamProxy();

  static const int chunkSizeBytes = 256 * 1024;
  static const int openingSliceBytes = 64 * 1024;
  static const int _lookaheadChunks = 3;
  static const int _maxRegisteredTracks = 32;
  static const int _maxHeadCacheEntries = 8;
  static const int _maxCachedTracks = 3;
  static const int _maxCachedBytesPerTrack = 16 * 1024 * 1024;
  static const int _maxTotalCachedBytes = 24 * 1024 * 1024;
  static const int _maxChunkAttempts = 4;
  static const Duration _connectTimeout = Duration(seconds: 10);
  static const Duration _readIdleTimeout = Duration(seconds: 14);
  static const String _visionOsUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';

  // Hysteresis thresholds in kilobits/second (matching DirectStreamInfo.bitrateKbps).
  static const double _stepDownDataSaverKbps = 220.0;
  static const double _stepDownBalancedKbps = 420.0;
  static const double _recoverBalancedKbps = 320.0;
  static const double _recoverHighKbps = 560.0;
  static const double _minSampleKbps = 1.0;
  static const double _maxSampleKbps = 50000.0;

  static final RegExp _contentRangeRe = RegExp(
    r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );

  final ProxyChunkFetcher? chunkFetcherOverride;
  final Future<DirectStreamInfo> Function(Video video, StreamQuality quality)?
  resolverOverride;

  /// Live contiguous buffered fraction (`0.0..1.0`) for the active track key.
  /// Updates reactively whenever cached chunks arrive with zero polling.
  final ValueNotifier<double> bufferProgressNotifier = ValueNotifier<double>(
    0.0,
  );

  HttpServer? _server;
  Completer<void> _serverStopCompleter = Completer<void>();
  Future<void>? _starting;
  int _startGen = 0;
  int _urlNonce = 0;
  String _token = '';
  final Map<String, _RegisteredStream> _tracks = {};
  final Map<String, _HeadCacheEntry> _headCache = {};
  final Map<String, _TrackChunkCache> _trackChunkCaches = {};
  final Map<String, Future<_HeadCacheEntry?>> _inFlightWarm = {};
  final Map<String, Future<DirectStreamInfo>> _inFlightRefresh = {};
  final Map<String, Map<int, Future<Uint8List?>>> _inFlightBgChunks = {};
  final Map<String, Map<int, Future<List<int>?>>> _inFlightFgChunks = {};
  final Set<HttpClient> _activeClients = {};

  String? _activeTrackKey;
  int _activeCursorChunk = 0;
  int _bgPrebufferGen = 0;
  String? _bgPrebufferRunningKey;
  _RegisteredStream? _bgPrebufferRunningEntry;
  HttpClient? _bgPrebufferClient;
  Timer? _bgPrebufferDelayTimer;
  Completer<void>? _bgCancelCompleter;
  int _activeForegroundMisses = 0;

  double _estimatedThroughputKbps = 0.0;
  int _throughputSampleCount = 0;
  StreamQuality _adaptiveCeiling = StreamQuality.high;

  LocalStreamProxy({this.chunkFetcherOverride, this.resolverOverride});

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;

  /// Number of currently live upstream [HttpClient] instances (always 0 at rest).
  int get activeClientCount => _activeClients.length;

  /// Real-time upstream throughput EMA in kilobits/second (`kbps`, matching
  /// [DirectStreamInfo.bitrateKbps]). Returns `0.0` until a read is measured.
  double get estimatedThroughputKbps => _estimatedThroughputKbps;

  /// Resolves an adaptive streaming tier that never exceeds [preferred],
  /// stepping down to [StreamQuality.balanced] or [StreamQuality.dataSaver] on
  /// weak links and recovering smoothly once throughput climbs past hysteresis.
  StreamQuality effectiveQualityFor(StreamQuality preferred) {
    if (_throughputSampleCount == 0) return preferred;
    return preferred.index <= _adaptiveCeiling.index
        ? preferred
        : _adaptiveCeiling;
  }

  /// Feeds a measured upstream byte read into the log-space EMA estimator and
  /// updates the hysteresis-backed adaptive quality ceiling.
  void recordThroughputSample(int bytes, Duration elapsed) {
    if (bytes <= 0) return;
    final micros = max(elapsed.inMicroseconds, 1000);
    final rawKbps = (bytes * 8.0 * 1000.0) / micros;
    final sampleKbps = rawKbps.clamp(_minSampleKbps, _maxSampleKbps);

    if (_throughputSampleCount == 0 || _estimatedThroughputKbps <= 0.0) {
      _estimatedThroughputKbps = sampleKbps;
    } else {
      // React faster to bandwidth drops (0.55) so playback steps down before
      // stalling, and recover smoothly (0.30) to prevent quality flapping.
      final alpha = sampleKbps < _estimatedThroughputKbps ? 0.55 : 0.30;
      final logEma =
          (1.0 - alpha) * log(_estimatedThroughputKbps) +
          alpha * log(sampleKbps);
      _estimatedThroughputKbps = exp(logEma)
          .clamp(_minSampleKbps, _maxSampleKbps);
    }
    _throughputSampleCount++;
    _updateAdaptiveCeiling();
  }

  /// Resets the throughput estimator and adaptive ceiling to initial state.
  void resetThroughputEstimator() {
    _estimatedThroughputKbps = 0.0;
    _throughputSampleCount = 0;
    _adaptiveCeiling = StreamQuality.high;
  }

  void _updateAdaptiveCeiling() {
    final ema = _estimatedThroughputKbps;
    switch (_adaptiveCeiling) {
      case StreamQuality.high:
        if (ema < _stepDownDataSaverKbps) {
          _adaptiveCeiling = StreamQuality.dataSaver;
        } else if (ema < _stepDownBalancedKbps) {
          _adaptiveCeiling = StreamQuality.balanced;
        }
        break;
      case StreamQuality.balanced:
        if (ema < _stepDownDataSaverKbps) {
          _adaptiveCeiling = StreamQuality.dataSaver;
        } else if (ema >= _recoverHighKbps) {
          _adaptiveCeiling = StreamQuality.high;
        }
        break;
      case StreamQuality.dataSaver:
        if (ema >= _recoverHighKbps) {
          _adaptiveCeiling = StreamQuality.high;
        } else if (ema >= _recoverBalancedKbps) {
          _adaptiveCeiling = StreamQuality.balanced;
        }
        break;
    }
  }

  /// True when chunk 0 of [videoId] at [quality] is already warm in RAM.
  bool hasWarmHead(String videoId, StreamQuality quality) {
    final key = '$videoId:${quality.name}';
    if (_headCache.containsKey(key)) return true;
    final tc = _trackChunkCaches[key];
    return tc != null && tc.chunks.containsKey(0);
  }

  /// Contiguous buffered fraction (`0.0..1.0`) currently held in RAM for
  /// [videoId] at [quality].
  double bufferedFractionFor(String videoId, StreamQuality quality) {
    return _bufferedFractionForKey('$videoId:${quality.name}');
  }

  /// Sets the active playback track key for live [bufferProgressNotifier]
  /// updates and proactive 16 MB background chunk pre-buffering.
  /// Pass `null` when playback stops or switches to a local file to cancel
  /// background pre-fetching and reset [bufferProgressNotifier] to `0.0`.
  void setActiveTrackKey(String? videoId, StreamQuality quality) {
    if (videoId == null || videoId.isEmpty) {
      _activeTrackKey = null;
      _activeCursorChunk = 0;
      cancelBackgroundPrebuffer();
      _setBufferProgress(0.0);
      return;
    }
    final nextKey = '$videoId:${quality.name}';
    if (_activeTrackKey != nextKey) {
      _activeTrackKey = nextKey;
      _activeCursorChunk = 0;
      cancelBackgroundPrebuffer();
    }
    _setBufferProgress(_bufferedFractionForKey(nextKey));
    if (_server != null && _tracks.containsKey(nextKey)) {
      _scheduleBackgroundPrebuffer(nextKey);
    }
  }

  /// Stops proactive background pre-fetching cleanly (closing its [HttpClient])
  /// while preserving cached RAM chunks and the current [bufferProgressNotifier]
  /// readout (ideal when pausing playback).
  void cancelBackgroundPrebuffer() {
    _bgPrebufferGen++;
    _bgPrebufferDelayTimer?.cancel();
    _bgPrebufferDelayTimer = null;
    final completer = _bgCancelCompleter;
    _bgCancelCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    final client = _bgPrebufferClient;
    _bgPrebufferClient = null;
    if (client != null) {
      _activeClients.remove(client);
      try {
        client.close(force: true);
      } catch (_) {}
    }
    _bgPrebufferRunningKey = null;
    _bgPrebufferRunningEntry = null;
    _inFlightBgChunks.clear();
  }

  void _setBufferProgress(double value) {
    final clamped = value.clamp(0.0, 1.0);
    if ((clamped - bufferProgressNotifier.value).abs() >= 0.001 ||
        (clamped == 0.0 && bufferProgressNotifier.value != 0.0) ||
        (clamped == 1.0 && bufferProgressNotifier.value != 1.0)) {
      bufferProgressNotifier.value = clamped;
    }
  }

  void _syncActiveBufferProgressIfMatch(String key) {
    if (_activeTrackKey == key) {
      _setBufferProgress(_bufferedFractionForKey(key));
    }
  }

  double _bufferedFractionForKey(String key) {
    final entry = _tracks[key];
    final tc = _trackChunkCaches[key];
    final head = _headCache[key];

    int totalBytes = 0;
    String mimeType = '';
    int bitrateKbps = 0;

    if (entry != null && entry.direct.totalBytes > 0) {
      totalBytes = entry.direct.totalBytes;
      mimeType = entry.direct.mimeType;
      bitrateKbps = entry.direct.bitrateKbps;
    } else if (tc != null && tc.totalBytes > 0) {
      totalBytes = tc.totalBytes;
      mimeType = tc.mimeType;
      bitrateKbps = tc.bitrateKbps;
    } else if (head != null && head.totalBytes > 0) {
      totalBytes = head.totalBytes;
      mimeType = head.mimeType;
      bitrateKbps = head.bitrateKbps;
    }
    if (totalBytes <= 0) return 0.0;

    final validTc =
        tc != null && tc.matchesMeta(totalBytes, mimeType, bitrateKbps)
        ? tc
        : null;
    final validHead =
        head != null && head.matchesMeta(totalBytes, mimeType, bitrateKbps)
        ? head
        : null;

    Uint8List? chunkAt(int idx) {
      final fromTc = validTc?.chunks[idx];
      if (fromTc != null) return fromTc;
      if (idx == 0) return validHead?.bytes;
      return null;
    }

    final totalChunks = (totalBytes + chunkSizeBytes - 1) ~/ chunkSizeBytes;
    if (totalChunks <= 0) return 0.0;

    double contiguousHorizonFrom(int startChunk) {
      int c = startChunk;
      Uint8List? lastChunk;
      while (c < totalChunks) {
        final data = chunkAt(c);
        if (data == null) break;
        lastChunk = data;
        c++;
      }
      if (lastChunk == null) return 0.0;
      final lastIdx = c - 1;
      final bytesHorizon = min(
        totalBytes,
        (lastIdx * chunkSizeBytes) + lastChunk.length,
      );
      return (bytesHorizon / totalBytes).clamp(0.0, 1.0);
    }

    if (key == _activeTrackKey && _activeCursorChunk > 0) {
      final anchor = _activeCursorChunk.clamp(0, totalChunks - 1);
      final fromAnchor = contiguousHorizonFrom(anchor);
      if (fromAnchor > 0.0) return fromAnchor;
    }
    return contiguousHorizonFrom(0);
  }

  String _generateToken() {
    final rng = Random.secure();
    return List.generate(32, (_) => rng.nextInt(16).toRadixString(16)).join();
  }

  Future<void> _ensureStarted() async {
    if (_server != null) return;
    if (_starting != null) {
      await _starting;
      return;
    }
    final myGen = ++_startGen;
    final completer = Completer<void>();
    _starting = completer.future;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_startGen != myGen) {
        try {
          await server.close(force: true);
        } catch (_) {}
        completer.complete();
        return;
      }
      _token = _generateToken();
      _serverStopCompleter = Completer<void>();
      _server = server;
      server.listen(_handleRequest, onError: (_) {}, cancelOnError: false);
      completer.complete();
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      if (identical(_starting, completer.future)) {
        _starting = null;
      }
    }
  }

  /// Clears RAM caches without shutting down the loopback HTTP listener.
  void clearCache() {
    cancelBackgroundPrebuffer();
    _headCache.clear();
    _trackChunkCaches.clear();
    _inFlightWarm.clear();
    _setBufferProgress(0.0);
  }

  Future<void> stop() async {
    _startGen++;
    cancelBackgroundPrebuffer();
    _activeTrackKey = null;
    _activeCursorChunk = 0;
    final s = _server;
    _server = null;
    if (!_serverStopCompleter.isCompleted) {
      _serverStopCompleter.complete();
    }
    _token = '';
    _tracks.clear();
    _headCache.clear();
    _trackChunkCaches.clear();
    _inFlightWarm.clear();
    _inFlightRefresh.clear();
    _inFlightBgChunks.clear();
    _inFlightFgChunks.clear();
    for (final c in List<HttpClient>.from(_activeClients)) {
      try {
        c.close(force: true);
      } catch (_) {}
    }
    _activeClients.clear();
    resetThroughputEstimator();
    _setBufferProgress(0.0);
    try {
      await s?.close(force: true);
    } catch (_) {}
  }

  void _storeHeadCache(String key, DirectStreamInfo direct, List<int> bytes) {
    if (bytes.isEmpty || bytes.length > chunkSizeBytes) return;
    final existing = _headCache[key];
    if (existing != null &&
        existing.matches(direct) &&
        bytes.length <= existing.bytes.length) {
      return;
    }
    _headCache.remove(key);
    _headCache[key] = _HeadCacheEntry(
      bytes: bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
      totalBytes: direct.totalBytes,
      mimeType: direct.mimeType,
      bitrateKbps: direct.bitrateKbps,
    );
    while (_headCache.length > _maxHeadCacheEntries) {
      final evictKey = _headCache.keys.firstWhere(
        (k) => k != _activeTrackKey,
        orElse: () => _headCache.keys.first,
      );
      _headCache.remove(evictKey);
    }
    _syncActiveBufferProgressIfMatch(key);
  }

  void _storeTrackChunk(
    String key,
    DirectStreamInfo direct,
    int chunkIndex,
    List<int> bytes,
  ) {
    if (bytes.isEmpty || bytes.length > chunkSizeBytes) return;
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    var cache = _trackChunkCaches.remove(key);
    if (cache == null || !cache.matches(direct)) {
      cache = _TrackChunkCache(
        totalBytes: direct.totalBytes,
        mimeType: direct.mimeType,
        bitrateKbps: direct.bitrateKbps,
      );
    }
    cache.put(
      chunkIndex,
      data,
      _maxCachedBytesPerTrack,
      keepFromChunk: key == _activeTrackKey ? _activeCursorChunk : 0,
    );
    _trackChunkCaches[key] = cache;

    while (_trackChunkCaches.length > _maxCachedTracks) {
      final evictKey = _trackChunkCaches.keys.firstWhere(
        (k) => k != _activeTrackKey,
        orElse: () => _trackChunkCaches.keys.first,
      );
      _trackChunkCaches.remove(evictKey);
    }
    _enforceGlobalRamBudget();
    _syncActiveBufferProgressIfMatch(key);
  }

  void _enforceGlobalRamBudget() {
    int total = 0;
    for (final c in _trackChunkCaches.values) {
      total += c.cachedBytes;
    }
    if (total <= _maxTotalCachedBytes) return;

    // Trim non-active tracks first (oldest non-zero chunks) so active playback
    // keeps its full 16 MB ring and upcoming tracks still retain chunk 0.
    for (final k in List<String>.from(_trackChunkCaches.keys)) {
      if (total <= _maxTotalCachedBytes) break;
      if (k == _activeTrackKey) continue;
      final tc = _trackChunkCaches[k];
      if (tc == null) continue;
      while (total > _maxTotalCachedBytes) {
        final freed = tc.evictOldestNonZero();
        if (freed <= 0) break;
        total -= freed;
      }
      if (total > _maxTotalCachedBytes && tc.chunks.length <= 1) {
        total -= tc.cachedBytes;
        _trackChunkCaches.remove(k);
      }
    }
  }

  Uint8List? _lookupCachedChunk(
    String key,
    DirectStreamInfo direct,
    int chunkIndex,
  ) {
    final tc = _trackChunkCaches[key];
    if (tc != null && tc.matches(direct)) {
      final hit = tc.chunks[chunkIndex];
      if (hit != null) return hit;
    }
    if (chunkIndex == 0) {
      final head = _headCache[key];
      if (head != null && head.matches(direct)) {
        return head.bytes;
      }
    }
    return null;
  }

  void _invalidateMismatchedCaches(String key, DirectStreamInfo direct) {
    bool invalidated = false;
    final head = _headCache[key];
    if (head != null && !head.matches(direct)) {
      _headCache.remove(key);
      invalidated = true;
    }
    final tc = _trackChunkCaches[key];
    if (tc != null && !tc.matches(direct)) {
      _trackChunkCaches.remove(key);
      invalidated = true;
    }
    if (invalidated) {
      if (_bgPrebufferRunningKey == key) {
        cancelBackgroundPrebuffer();
      }
      _syncActiveBufferProgressIfMatch(key);
    }
  }

  /// Registers [direct] behind a local loopback URL so the audio backend reads
  /// fast ranged chunks instead of a throttled single-GET `googlevideo.com` URL.
  Future<Uri> proxyUrlFor({
    required Video video,
    required DirectStreamInfo direct,
    required StreamQuality quality,
  }) async {
    await _ensureStarted();
    final server = _server;
    if (server == null) {
      throw StateError('LocalStreamProxy stopped before registration.');
    }
    final key = '${video.id.value}:${quality.name}';
    _invalidateMismatchedCaches(key, direct);
    _tracks.remove(key);
    _tracks[key] = _RegisteredStream(
      video: video,
      direct: direct,
      quality: quality,
      resolvedEpoch: YouTubeService.globalStreamCacheEpoch,
    );
    while (_tracks.length > _maxRegisteredTracks) {
      final evicted = _tracks.keys.firstWhere(
        (k) => k != _activeTrackKey,
        orElse: () => _tracks.keys.first,
      );
      _tracks.remove(evicted);
      _headCache.remove(evicted);
      _trackChunkCaches.remove(evicted);
    }
    if (_activeTrackKey == key) {
      _setBufferProgress(_bufferedFractionForKey(key));
      _scheduleBackgroundPrebuffer(key);
    }
    final nonce = ++_urlNonce;
    return Uri.parse(
      'http://127.0.0.1:${server.port}/s/$_token/${Uri.encodeComponent(key)}?g=$nonce',
    );
  }

  /// Quietly pre-buffers opening chunk 0 (and up to [headChunks] chunks,
  /// default 2 = 512 KB) of an upcoming track into RAM so starting or
  /// crossfading into it takes ~0ms instead of a cold HTTP fetch.
  Future<void> warmTrack({
    required Video video,
    required DirectStreamInfo direct,
    required StreamQuality quality,
    int headChunks = 2,
  }) async {
    if (direct.totalBytes <= 0) return;
    await _ensureStarted();
    final server = _server;
    if (server == null) return;
    final key = '${video.id.value}:${quality.name}';
    final totalChunks =
        (direct.totalBytes + chunkSizeBytes - 1) ~/ chunkSizeBytes;
    final targetChunks = min(headChunks.clamp(1, 4), totalChunks);

    bool alreadyWarm = true;
    for (int i = 0; i < targetChunks; i++) {
      final cached = _lookupCachedChunk(key, direct, i);
      final expectedLen = min(
        chunkSizeBytes,
        direct.totalBytes - (i * chunkSizeBytes),
      );
      if (cached == null || cached.length < expectedLen) {
        alreadyWarm = false;
        break;
      }
    }
    if (alreadyWarm) return;
    if (_inFlightWarm.containsKey(key)) return;

    // Never overwrite a fresh active track entry already registered for playback.
    _RegisteredStream? entry = _tracks[key];
    if (entry == null || !entry.direct.isFresh) {
      entry = _RegisteredStream(
        video: video,
        direct: direct,
        quality: quality,
        resolvedEpoch: YouTubeService.globalStreamCacheEpoch,
      );
      _tracks.remove(key);
      _tracks[key] = entry;
      while (_tracks.length > _maxRegisteredTracks) {
        final evicted = _tracks.keys.firstWhere(
          (k) => k != _activeTrackKey,
          orElse: () => _tracks.keys.first,
        );
        _tracks.remove(evicted);
        _headCache.remove(evicted);
        _trackChunkCaches.remove(evicted);
      }
    }

    final expectedEntry = entry;
    final expectedDirect = expectedEntry.direct;
    HttpClient? client;
    if (chunkFetcherOverride == null) {
      client = HttpClient()
        ..connectionTimeout = _connectTimeout
        ..idleTimeout = const Duration(seconds: 15);
      _activeClients.add(client);
    }

    final warmFuture = () async {
      try {
        for (int cIdx = 0; cIdx < targetChunks; cIdx++) {
          if (!identical(_server, server) ||
              !identical(_tracks[key], expectedEntry)) {
            break;
          }
          if (_lookupCachedChunk(key, expectedEntry.direct, cIdx) != null) {
            continue;
          }
          final cStart = cIdx * chunkSizeBytes;
          final cEnd = min(
            cStart + chunkSizeBytes - 1,
            expectedDirect.totalBytes - 1,
          );
          final expectedLen = cEnd - cStart + 1;
          final bytes = await _fetchChunkWithRetry(
            client: client,
            entry: expectedEntry,
            start: cStart,
            end: cEnd,
            isCancelled: () => !identical(_server, server),
          );
          if (bytes != null &&
              bytes.length == expectedLen &&
              identical(_server, server) &&
              identical(_tracks[key], expectedEntry) &&
              expectedEntry.direct.totalBytes == expectedDirect.totalBytes &&
              expectedEntry.direct.mimeType == expectedDirect.mimeType &&
              expectedEntry.direct.bitrateKbps == expectedDirect.bitrateKbps) {
            if (cIdx == 0) {
              _storeHeadCache(key, expectedEntry.direct, bytes);
            }
            _storeTrackChunk(key, expectedEntry.direct, cIdx, bytes);
          } else {
            break;
          }
        }
        return _headCache[key];
      } catch (_) {
      } finally {
        if (client != null) {
          _activeClients.remove(client);
          try {
            client.close(force: true);
          } catch (_) {}
        }
      }
      return null;
    }();

    _inFlightWarm[key] = warmFuture;
    try {
      await warmFuture;
    } finally {
      if (identical(_inFlightWarm[key], warmFuture)) {
        _inFlightWarm.remove(key);
      }
    }
  }

  void _scheduleBackgroundPrebuffer(String key) {
    final server = _server;
    if (server == null || _activeTrackKey != key) return;
    final entry = _tracks[key];
    if (entry == null || entry.direct.totalBytes <= 0) return;

    if (_bgPrebufferRunningKey == key &&
        identical(_bgPrebufferRunningEntry, entry)) {
      return;
    }

    final totalBytes = entry.direct.totalBytes;
    final totalChunks = (totalBytes + chunkSizeBytes - 1) ~/ chunkSizeBytes;
    final maxRingChunks = max(1, _maxCachedBytesPerTrack ~/ chunkSizeBytes);
    final int anchor = _activeCursorChunk
        .clamp(0, max(0, totalChunks - 1))
        .toInt();
    final int forwardEnd = min(totalChunks, anchor + maxRingChunks);
    bool allCached = true;
    for (int c = anchor; c < forwardEnd; c++) {
      if (_lookupCachedChunk(key, entry.direct, c) == null) {
        allCached = false;
        break;
      }
    }
    if (allCached && totalChunks <= maxRingChunks) {
      for (int c = 0; c < anchor; c++) {
        if (_lookupCachedChunk(key, entry.direct, c) == null) {
          allCached = false;
          break;
        }
      }
    }
    if (allCached) return;

    cancelBackgroundPrebuffer();
    final gen = _bgPrebufferGen;
    final cancelCompleter = Completer<void>();
    _bgCancelCompleter = cancelCompleter;
    _bgPrebufferRunningKey = key;
    _bgPrebufferRunningEntry = entry;

    if (chunkFetcherOverride != null) {
      Future<void>.microtask(() {
        if (_bgPrebufferGen == gen && identical(_server, server)) {
          unawaited(
            _runBackgroundPrebuffer(
              key: key,
              entry: entry,
              server: server,
              gen: gen,
              cancelFuture: cancelCompleter.future,
            ),
          );
        }
      });
    } else {
      // Short 120ms head start on real networks so the audio backend's initial
      // live GET gets 100% of radio bandwidth for the 64 KB opening slice first.
      _bgPrebufferDelayTimer = Timer(const Duration(milliseconds: 120), () {
        _bgPrebufferDelayTimer = null;
        if (_bgPrebufferGen == gen && identical(_server, server)) {
          unawaited(
            _runBackgroundPrebuffer(
              key: key,
              entry: entry,
              server: server,
              gen: gen,
              cancelFuture: cancelCompleter.future,
            ),
          );
        }
      });
    }
  }

  void _registerFgChunk(String key, int chunkIndex, Future<List<int>?> fut) {
    final map = _inFlightFgChunks.putIfAbsent(key, () => {});
    map[chunkIndex] = fut;
    unawaited(
      fut.catchError((_) => null).whenComplete(() {
        final cur = _inFlightFgChunks[key];
        if (cur != null && identical(cur[chunkIndex], fut)) {
          cur.remove(chunkIndex);
          if (cur.isEmpty) {
            _inFlightFgChunks.remove(key);
          }
        }
      }),
    );
  }

  Future<void> _cancellableDelay(
    Duration duration,
    Future<void>? cancelFuture,
  ) async {
    if (duration <= Duration.zero) return;
    if (cancelFuture == null) {
      await Future<void>.delayed(duration);
      return;
    }
    await Future.any<void>([Future<void>.delayed(duration), cancelFuture]);
  }

  Future<void> _runBackgroundPrebuffer({
    required String key,
    required _RegisteredStream entry,
    required HttpServer server,
    required int gen,
    required Future<void> cancelFuture,
  }) async {
    bool isCancelled() =>
        _bgPrebufferGen != gen ||
        !identical(_server, server) ||
        _activeTrackKey != key ||
        !identical(_tracks[key], entry);

    if (isCancelled()) return;

    HttpClient? bgClient;
    if (chunkFetcherOverride == null) {
      bgClient = HttpClient()
        ..connectionTimeout = _connectTimeout
        ..idleTimeout = const Duration(seconds: 15);
      _bgPrebufferClient = bgClient;
      _activeClients.add(bgClient);
    }

    final chunkMap = _inFlightBgChunks.putIfAbsent(key, () => {});
    final expectedTotal = entry.direct.totalBytes;
    final expectedMime = entry.direct.mimeType;
    final expectedBitrate = entry.direct.bitrateKbps;

    try {
      final totalChunks =
          (expectedTotal + chunkSizeBytes - 1) ~/ chunkSizeBytes;
      final maxRingChunks = max(1, _maxCachedBytesPerTrack ~/ chunkSizeBytes);
      int consecutiveFailures = 0;

      // Walk forward from the active cursor up to the 16 MB ring capacity,
      // then backfill earlier chunks if the whole track fits within 16 MB.
      final int startAnchor = _activeCursorChunk
          .clamp(0, max(0, totalChunks - 1))
          .toInt();
      final order = <int>[];
      final forwardEnd = min(totalChunks, startAnchor + maxRingChunks);
      for (int c = startAnchor; c < forwardEnd; c++) {
        order.add(c);
      }
      if (totalChunks <= maxRingChunks) {
        for (int c = 0; c < startAnchor; c++) {
          order.add(c);
        }
      }

      for (final cIdx in order) {
        if (isCancelled()) break;
        if (entry.direct.totalBytes != expectedTotal ||
            entry.direct.mimeType != expectedMime ||
            entry.direct.bitrateKbps != expectedBitrate) {
          break;
        }
        if (_lookupCachedChunk(key, entry.direct, cIdx) != null) continue;

        if (cIdx == 0 && _inFlightWarm.containsKey(key)) {
          final warmFut = _inFlightWarm[key];
          if (warmFut != null) {
            await Future.any<void>([
              warmFut
                  .timeout(const Duration(seconds: 4))
                  .then((_) {}, onError: (_) {}),
              cancelFuture,
            ]);
          }
          if (isCancelled()) break;
          if (_lookupCachedChunk(key, entry.direct, 0) != null) continue;
        }

        // Skip/await chunks already being fetched by foreground streaming or
        // 3-chunk lookahead so background pre-buffering never duplicates
        // upstream traffic on flaky cellular links.
        final fgInFlight = _inFlightFgChunks[key]?[cIdx];
        if (fgInFlight != null) {
          await Future.any<void>([
            fgInFlight.then((_) {}, onError: (_) {}),
            cancelFuture,
          ]);
          if (isCancelled()) break;
          if (_lookupCachedChunk(key, entry.direct, cIdx) != null) continue;
        }

        // Yield gently on real networks while a foreground cache miss is active
        // so live playback never competes with background pre-buffering.
        if (chunkFetcherOverride == null) {
          int yields = 0;
          while (_activeForegroundMisses > 0 && yields < 3 && !isCancelled()) {
            yields++;
            await _cancellableDelay(
              const Duration(milliseconds: 120),
              cancelFuture,
            );
          }
          if (isCancelled()) break;
          if (_lookupCachedChunk(key, entry.direct, cIdx) != null) continue;
          final fgAfterYield = _inFlightFgChunks[key]?[cIdx];
          if (fgAfterYield != null) {
            await Future.any<void>([
              fgAfterYield.then((_) {}, onError: (_) {}),
              cancelFuture,
            ]);
            if (isCancelled()) break;
            if (_lookupCachedChunk(key, entry.direct, cIdx) != null) continue;
          }
        }

        final cStart = cIdx * chunkSizeBytes;
        final cEnd = min(cStart + chunkSizeBytes - 1, expectedTotal - 1);
        final expectedLen = cEnd - cStart + 1;

        final fetchFut = () async {
          final bytes = await _fetchChunkWithRetry(
            client: bgClient,
            entry: entry,
            start: cStart,
            end: cEnd,
            headersCommitted: true,
            isCancelled: isCancelled,
            cancelFuture: cancelFuture,
          );
          if (bytes != null &&
              bytes.length == expectedLen &&
              !isCancelled() &&
              entry.direct.totalBytes == expectedTotal &&
              entry.direct.mimeType == expectedMime &&
              entry.direct.bitrateKbps == expectedBitrate) {
            final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
            if (cIdx == 0) {
              _storeHeadCache(key, entry.direct, data);
            }
            _storeTrackChunk(key, entry.direct, cIdx, data);
            return data;
          }
          return null;
        }();

        chunkMap[cIdx] = fetchFut;
        Uint8List? result;
        try {
          result = await fetchFut;
        } catch (_) {
          result = null;
        } finally {
          if (identical(chunkMap[cIdx], fetchFut)) {
            chunkMap.remove(cIdx);
          }
        }

        if (isCancelled()) break;
        if (result != null) {
          consecutiveFailures = 0;
        } else {
          consecutiveFailures++;
          if (consecutiveFailures >= 2) break;
        }

        if (chunkFetcherOverride == null) {
          await _cancellableDelay(
            const Duration(milliseconds: 25),
            cancelFuture,
          );
        }
      }
    } catch (_) {
    } finally {
      if (identical(_inFlightBgChunks[key], chunkMap) && chunkMap.isEmpty) {
        _inFlightBgChunks.remove(key);
      }
      if (bgClient != null) {
        _activeClients.remove(bgClient);
        try {
          bgClient.close(force: true);
        } catch (_) {}
      }
      if (identical(_bgPrebufferClient, bgClient)) {
        _bgPrebufferClient = null;
      }
      if (_bgPrebufferGen == gen) {
        _bgPrebufferRunningKey = null;
        _bgPrebufferRunningEntry = null;
      }
    }
  }

  static (int start, int end, bool isPartial)? parseRangeHeader(
    String? header,
    int totalBytes,
  ) {
    if (totalBytes <= 0) return null;
    if (header == null || header.trim().isEmpty) {
      return (0, totalBytes - 1, false);
    }
    final trimmed = header.trim();
    // Per RFC 9110 s14.2: ignore non-bytes units or multi-range headers cleanly.
    if (!trimmed.toLowerCase().startsWith('bytes=') || trimmed.contains(',')) {
      return (0, totalBytes - 1, false);
    }
    final m = RegExp(
      r'^bytes=(\d*)-(\d*)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (m == null) return null;
    final startStr = m.group(1) ?? '';
    final endStr = m.group(2) ?? '';
    if (startStr.isEmpty && endStr.isEmpty) return null;

    int start;
    int end;
    if (startStr.isEmpty) {
      final suffix = int.tryParse(endStr);
      if (suffix == null) {
        // Huge suffix exceeding 64-bit int spans the entire representation.
        start = 0;
        end = totalBytes - 1;
      } else if (suffix <= 0) {
        return null;
      } else {
        start = max(0, totalBytes - suffix);
        end = totalBytes - 1;
      }
    } else {
      final parsedStart = int.tryParse(startStr);
      if (parsedStart == null || parsedStart < 0 || parsedStart >= totalBytes) {
        return null;
      }
      start = parsedStart;
      if (endStr.isEmpty) {
        end = totalBytes - 1;
      } else {
        final parsedEnd = int.tryParse(endStr);
        if (parsedEnd == null) {
          // Huge all-digit end exceeding 64-bit int clamps to end of file.
          end = totalBytes - 1;
        } else if (parsedEnd < start) {
          return null;
        } else {
          end = min(parsedEnd, totalBytes - 1);
        }
      }
    }
    return (start, end, true);
  }

  Future<List<int>?> _fetchChunkWithRetry({
    required HttpClient? client,
    required _RegisteredStream entry,
    required int start,
    required int end,
    required bool Function() isCancelled,
    Future<void>? cancelFuture,
    bool headersCommitted = false,
    Future<bool> Function(List<int> piece)? onPiece,
  }) async {
    final expectedLen = end - start + 1;
    if (expectedLen <= 0) return const [];
    final originalTotal = entry.direct.totalBytes;
    final originalMime = entry.direct.mimeType;
    final originalBitrate = entry.direct.bitrateKbps;

    // On real networks, proactively refresh an IP-bound signed URL when a
    // Wi-Fi <-> cellular handoff invalidated all direct URLs globally.
    if (chunkFetcherOverride == null &&
        resolverOverride == null &&
        entry.resolvedEpoch != YouTubeService.globalStreamCacheEpoch &&
        !isCancelled()) {
      try {
        final refreshed = await _refreshDirectDedup(
          entry,
          invalidateCache: false,
        );
        if (!((start > 0 || headersCommitted) &&
            (refreshed.totalBytes != originalTotal ||
                refreshed.mimeType != originalMime ||
                refreshed.bitrateKbps != originalBitrate))) {
          final key = '${entry.video.id.value}:${entry.quality.name}';
          _invalidateMismatchedCaches(key, refreshed);
          entry.direct = refreshed;
          entry.resolvedEpoch = YouTubeService.globalStreamCacheEpoch;
        }
      } catch (_) {}
    }

    final builder = BytesBuilder(copy: false);
    int emitted = 0;
    bool lastWasTimeoutOrSocket = false;
    bool lastWasAuthOrMissing = false;
    bool lastWasTransientServer = false;

    for (
      int attempt = 0;
      attempt < _maxChunkAttempts && !isCancelled();
      attempt++
    ) {
      final curStart = start + emitted;
      final curExpected = end - curStart + 1;
      if (curExpected <= 0) {
        return builder.takeBytes();
      }

      if (attempt > 0) {
        // On a transient mid-chunk mobile timeout, socket blip, or 503/429,
        // retry the existing fresh signed URL once before paying a manifest
        // refresh round-trip. Always refresh immediately on 401/403/404/410/416.
        final retrySameUrlFirst =
            attempt == 1 &&
            chunkFetcherOverride == null &&
            !lastWasAuthOrMissing &&
            (lastWasTimeoutOrSocket || lastWasTransientServer || emitted > 0) &&
            entry.direct.isFresh;

        if (retrySameUrlFirst) {
          final delayMs = lastWasTransientServer ? 350 : 250;
          await _cancellableDelay(
            Duration(milliseconds: delayMs),
            cancelFuture,
          );
        } else {
          if (lastWasTransientServer) {
            await _cancellableDelay(
              Duration(milliseconds: 250 * attempt),
              cancelFuture,
            );
          }
          if (isCancelled() || _server == null) return null;
          try {
            final refreshed = await _refreshDirectDedup(
              entry,
              invalidateCache: true,
            );
            // Never splice bytes if representation changed after headers were sent or mid-chunk.
            if ((curStart > 0 || headersCommitted) &&
                (refreshed.totalBytes != originalTotal ||
                    refreshed.mimeType != originalMime ||
                    refreshed.bitrateKbps != originalBitrate)) {
              return null;
            }
            final key = '${entry.video.id.value}:${entry.quality.name}';
            _invalidateMismatchedCaches(key, refreshed);
            entry.direct = refreshed;
            entry.resolvedEpoch = YouTubeService.globalStreamCacheEpoch;
          } catch (_) {
            await _cancellableDelay(
              Duration(milliseconds: 300 * attempt),
              cancelFuture,
            );
          }
        }
      }
      if (isCancelled() || _server == null) return null;

      lastWasTimeoutOrSocket = false;
      lastWasAuthOrMissing = false;
      lastWasTransientServer = false;
      final usedDirect = entry.direct;
      HttpClientRequest? upReq;
      int attemptBytes = 0;
      final sw = Stopwatch()..start();

      try {
        if (chunkFetcherOverride != null) {
          final bytes = await chunkFetcherOverride!(
            url: usedDirect.url,
            start: curStart,
            end: end,
          );
          sw.stop();
          if (isCancelled() || _server == null) return null;
          if (bytes.isEmpty) {
            throw const HttpException('Empty upstream chunk');
          }
          final sliced = bytes.length <= curExpected
              ? bytes
              : bytes.sublist(0, curExpected);
          if (sliced.length >= 4096 || expectedLen < 4096) {
            recordThroughputSample(sliced.length, sw.elapsed);
          }
          if (onPiece != null) {
            final ok = await onPiece(sliced);
            if (!ok) return null;
          }
          builder.add(sliced);
          emitted += sliced.length;
          if (emitted >= expectedLen) {
            return builder.takeBytes();
          }
          continue;
        }

        if (client == null) return null;
        upReq = await client.getUrl(usedDirect.url).timeout(_connectTimeout);
        upReq.headers.set(
          HttpHeaders.userAgentHeader,
          usedDirect.userAgent ?? _visionOsUserAgent,
        );
        upReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$curStart-$end');
        final upResp = await upReq.close().timeout(_connectTimeout);

        final status = upResp.statusCode;
        bool validStatus =
            status == HttpStatus.partialContent ||
            (curStart == 0 && status == HttpStatus.ok);

        // Guard against misbehaving upstream returning a mismatched 206 byte range.
        if (validStatus && status == HttpStatus.partialContent) {
          final cr = upResp.headers.value(HttpHeaders.contentRangeHeader);
          if (cr != null && cr.isNotEmpty) {
            final match = _contentRangeRe.firstMatch(cr.trim());
            if (match != null) {
              final respStart = int.tryParse(match.group(1) ?? '');
              if (respStart != null && respStart != curStart) {
                validStatus = false;
                lastWasAuthOrMissing = true;
              }
            }
          }
        }

        if (!validStatus) {
          if (status == HttpStatus.unauthorized ||
              status == HttpStatus.forbidden ||
              status == HttpStatus.notFound ||
              status == HttpStatus.gone ||
              status == HttpStatus.requestedRangeNotSatisfiable) {
            lastWasAuthOrMissing = true;
          } else if (status == HttpStatus.tooManyRequests ||
              status == HttpStatus.internalServerError ||
              status == HttpStatus.badGateway ||
              status == HttpStatus.serviceUnavailable ||
              status == HttpStatus.gatewayTimeout) {
            lastWasTransientServer = true;
          }
          try {
            await upResp
                .drain<void>()
                .timeout(const Duration(seconds: 2))
                .catchError((_) {});
          } catch (_) {
            try {
              upReq.abort();
            } catch (_) {}
          }
          throw HttpException('Upstream HTTP $status', uri: usedDirect.url);
        }

        // Per-packet idle timeout: even a 15 KB/s mobile connection never times out
        // as long as packets keep arriving within 14s.
        await for (final piece in upResp.timeout(_readIdleTimeout)) {
          if (isCancelled() || _server == null) {
            try {
              upReq.abort();
            } catch (_) {}
            return null;
          }
          if (piece.isEmpty) continue;
          final remaining = expectedLen - emitted;
          if (remaining <= 0) break;
          final slice = piece.length <= remaining
              ? piece
              : piece.sublist(0, remaining);
          if (onPiece != null) {
            final ok = await onPiece(slice);
            if (!ok) {
              try {
                upReq.abort();
              } catch (_) {}
              return null;
            }
          }
          builder.add(slice);
          emitted += slice.length;
          attemptBytes += slice.length;
          if (emitted >= expectedLen) break;
        }

        sw.stop();
        if (attemptBytes >= 4096 ||
            (emitted >= expectedLen && attemptBytes > 0)) {
          recordThroughputSample(attemptBytes, sw.elapsed);
        }
        if (emitted >= expectedLen) {
          return builder.takeBytes();
        }
        // Upstream closed early mid-chunk: loop resumes seamlessly at start + emitted.
      } on TimeoutException {
        sw.stop();
        lastWasTimeoutOrSocket = true;
        if (attemptBytes > 0) {
          recordThroughputSample(attemptBytes, sw.elapsed);
        } else if (sw.elapsed >= const Duration(seconds: 2)) {
          recordThroughputSample(1024, sw.elapsed);
        }
        try {
          upReq?.abort();
        } catch (_) {}
        if (isCancelled()) return null;
      } on SocketException {
        sw.stop();
        lastWasTimeoutOrSocket = true;
        if (attemptBytes >= 4096) {
          recordThroughputSample(attemptBytes, sw.elapsed);
        }
        try {
          upReq?.abort();
        } catch (_) {}
        if (isCancelled()) return null;
      } catch (_) {
        sw.stop();
        try {
          upReq?.abort();
        } catch (_) {}
        if (isCancelled()) return null;
      }
    }

    return null;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final server = _server;
    try {
      final remote = req.connectionInfo?.remoteAddress;
      if (remote == null || !remote.isLoopback) {
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
        return;
      }

      if (req.method != 'GET' && req.method != 'HEAD') {
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
        return;
      }

      final segs = req.uri.pathSegments;
      if (segs.length != 3 ||
          segs[0] != 's' ||
          _token.isEmpty ||
          !constantTimeEquals(segs[1], _token)) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final key = segs[2];
      final entry = _tracks[key];
      if (entry == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final needsGlobalRefresh =
          chunkFetcherOverride == null &&
          resolverOverride == null &&
          entry.resolvedEpoch != YouTubeService.globalStreamCacheEpoch;
      if (!entry.direct.isFresh || needsGlobalRefresh) {
        try {
          final refreshed = await _refreshDirectDedup(
            entry,
            invalidateCache: !needsGlobalRefresh,
          );
          _invalidateMismatchedCaches(key, refreshed);
          entry.direct = refreshed;
          entry.resolvedEpoch = YouTubeService.globalStreamCacheEpoch;
        } catch (_) {}
      }

      final totalBytes = entry.direct.totalBytes;
      if (totalBytes <= 0) {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
        return;
      }

      final rangeValues = req.headers[HttpHeaders.rangeHeader];
      final rangeHeader = (rangeValues != null && rangeValues.isNotEmpty)
          ? rangeValues.first
          : null;
      final parsed = parseRangeHeader(rangeHeader, totalBytes);
      if (parsed == null) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalBytes',
        );
        await req.response.close();
        return;
      }

      final (start, end, isPartial) = parsed;
      final contentLen = end - start + 1;
      req.response.bufferOutput = false;
      req.response.statusCode = isPartial
          ? HttpStatus.partialContent
          : HttpStatus.ok;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        entry.direct.mimeType.isNotEmpty ? entry.direct.mimeType : 'audio/mp4',
      );
      req.response.headers.set(HttpHeaders.contentLengthHeader, '$contentLen');
      if (isPartial) {
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalBytes',
        );
      }

      if (req.method == 'HEAD') {
        await req.response.close();
        return;
      }

      bool clientGone = false;
      final reqCancelCompleter = Completer<void>();
      final serverStopFuture = _serverStopCompleter.future;
      final outCtrl = StreamController<List<int>>();
      Completer<void>? resumeCompleter;
      HttpClient? client;

      void wakeResume() {
        final c = resumeCompleter;
        resumeCompleter = null;
        if (c != null && !c.isCompleted) {
          c.complete();
        }
      }

      void markClientGone() {
        clientGone = true;
        if (!reqCancelCompleter.isCompleted) {
          reqCancelCompleter.complete();
        }
        wakeResume();
        final activeClient = client;
        if (activeClient != null) {
          _activeClients.remove(activeClient);
          try {
            activeClient.close(force: true);
          } catch (_) {}
        }
      }

      bool isCancelled() => clientGone || !identical(_server, server);

      Future<T?> raceCancel<T>(Future<T?> fut) {
        return Future.any<T?>([
          fut.catchError((_) => null),
          reqCancelCompleter.future.then((_) => null),
          serverStopFuture.then((_) => null),
        ]);
      }

      // 3-chunk lookahead pipeline keyed by aligned chunk index.
      final Map<int, Future<List<int>?>> prefetched = {};
      final isSubstantialRead = start == 0 || contentLen >= 32 * 1024;
      Future<void>? addStreamFuture;
      bool completed = false;

      if (chunkFetcherOverride == null) {
        client = HttpClient()
          ..connectionTimeout = _connectTimeout
          ..idleTimeout = const Duration(seconds: 20);
        _activeClients.add(client);
      }

      try {
        outCtrl.onPause = () {
          resumeCompleter ??= Completer<void>();
        };
        outCtrl.onResume = () {
          wakeResume();
        };
        outCtrl.onCancel = () {
          markClientGone();
        };

        addStreamFuture = req.response.addStream(outCtrl.stream).catchError((
          _,
        ) {
          markClientGone();
        });

        unawaited(
          req.response.done
              .then((_) => markClientGone())
              .catchError((_) => markClientGone()),
        );

        Future<bool> sendBytes(List<int> bytes) async {
          if (bytes.isEmpty) return true;
          if (isCancelled() || outCtrl.isClosed) return false;
          // Respect TCP backpressure if the player paused reading, waking
          // immediately on resume, client socket cancel, or proxy stop.
          while (outCtrl.isPaused && !isCancelled()) {
            final waiter = resumeCompleter ??= Completer<void>();
            await Future.any<void>([
              waiter.future,
              reqCancelCompleter.future,
              serverStopFuture,
            ]);
          }
          if (isCancelled() || outCtrl.isClosed) return false;
          try {
            outCtrl.add(bytes);
            return true;
          } catch (_) {
            markClientGone();
            return false;
          }
        }

        // Update active playback cursor for substantial reads (ignore tiny EOF
        // container metadata probes so buffer telemetry never jumps to 100%).
        if (key == _activeTrackKey && isSubstantialRead) {
          final seekChunk = start ~/ chunkSizeBytes;
          final movedFar = (seekChunk - _activeCursorChunk).abs() > 2;
          _activeCursorChunk = seekChunk;
          if (movedFar &&
              _lookupCachedChunk(key, entry.direct, seekChunk) == null) {
            cancelBackgroundPrebuffer();
          }
          _syncActiveBufferProgressIfMatch(key);
        }

        void scheduleLookahead(int fromByte) {
          if (isCancelled() || fromByte > end) return;
          final baseIdx = (fromByte % chunkSizeBytes == 0)
              ? (fromByte ~/ chunkSizeBytes)
              : (fromByte ~/ chunkSizeBytes) + 1;
          for (int offset = 0; offset < _lookaheadChunks; offset++) {
            final cIdx = baseIdx + offset;
            final cStart = cIdx * chunkSizeBytes;
            if (cStart > end || cStart >= totalBytes) break;
            if (_lookupCachedChunk(key, entry.direct, cIdx) != null) continue;
            if (prefetched.containsKey(cIdx)) continue;
            if (_inFlightBgChunks[key]?.containsKey(cIdx) ?? false) continue;
            final cEnd = min(cStart + chunkSizeBytes - 1, totalBytes - 1);
            // Skip lookahead for tiny header/footer metadata probes.
            if (end - cStart < 32 * 1024 && cEnd - cStart >= 64 * 1024) break;
            final expectedLen = cEnd - cStart + 1;
            final fut =
                _fetchChunkWithRetry(
                  client: client,
                  entry: entry,
                  start: cStart,
                  end: cEnd,
                  headersCommitted: true,
                  isCancelled: isCancelled,
                  cancelFuture: reqCancelCompleter.future,
                ).then((bytes) {
                  if (bytes != null &&
                      bytes.length == expectedLen &&
                      !isCancelled()) {
                    _storeTrackChunk(key, entry.direct, cIdx, bytes);
                    if (cIdx == 0) {
                      _storeHeadCache(key, entry.direct, bytes);
                    }
                  }
                  return bytes;
                });
            prefetched[cIdx] = fut;
            _registerFgChunk(key, cIdx, fut);
          }
        }

        int cursor = start;

        // If an identical head warm is already in flight and we start inside
        // chunk 0, join it while still cancelling immediately if client drops.
        if (cursor < chunkSizeBytes &&
            _lookupCachedChunk(key, entry.direct, 0) == null) {
          final warming = _inFlightWarm[key];
          if (warming != null) {
            try {
              await raceCancel(warming.timeout(const Duration(seconds: 4)));
            } catch (_) {}
            if (isCancelled()) return;
          }
        }

        while (cursor <= end && !isCancelled()) {
          final chunkIdx = cursor ~/ chunkSizeBytes;
          final chunkOrigin = chunkIdx * chunkSizeBytes;
          final fullChunkEnd = min(
            chunkOrigin + chunkSizeBytes - 1,
            totalBytes - 1,
          );
          final reqChunkEnd = min(fullChunkEnd, end);

          if (key == _activeTrackKey && isSubstantialRead) {
            _activeCursorChunk = chunkIdx;
          }

          // 1. Instant 0ms RAM cache hit (chunk 0 OR any pre-buffered chunk).
          final cached = _lookupCachedChunk(key, entry.direct, chunkIdx);
          if (cached != null) {
            final stalePrefetch = prefetched.remove(chunkIdx);
            if (stalePrefetch != null) {
              unawaited(stalePrefetch.catchError((_) => null));
            }
            final localStart = cursor - chunkOrigin;
            if (localStart < cached.length) {
              final localEnd = min(
                reqChunkEnd - chunkOrigin + 1,
                cached.length,
              );
              final slice = cached.sublist(localStart, localEnd);
              if (!await sendBytes(slice)) return;
              cursor += slice.length;
              scheduleLookahead(cursor);
              continue;
            }
          }

          // 2. Hit an in-flight request lookahead prefetch for this chunk.
          final pendingPrefetch = prefetched.remove(chunkIdx);
          if (pendingPrefetch != null) {
            final bytes = await raceCancel(pendingPrefetch);
            if (bytes == null || bytes.isEmpty || isCancelled()) {
              break;
            }
            final localStart = cursor - chunkOrigin;
            if (localStart < bytes.length) {
              final localEnd = min(reqChunkEnd - chunkOrigin + 1, bytes.length);
              final slice = bytes.sublist(localStart, localEnd);
              if (!await sendBytes(slice)) return;
              cursor += slice.length;
              scheduleLookahead(cursor);
              continue;
            }
          }

          // 2b. Join an in-flight proactive background pre-buffer fetch for
          // this chunk (raced with client cancel so disconnects abort at 0ms).
          // If it was cancelled before finishing, fall through to Step 3.
          final pendingBg = _inFlightBgChunks[key]?[chunkIdx];
          if (pendingBg != null) {
            final bytes = await raceCancel(pendingBg);
            if (isCancelled()) break;
            if (bytes != null && bytes.isNotEmpty) {
              final localStart = cursor - chunkOrigin;
              if (localStart < bytes.length) {
                final localEnd = min(
                  reqChunkEnd - chunkOrigin + 1,
                  bytes.length,
                );
                final slice = bytes.sublist(localStart, localEnd);
                if (!await sendBytes(slice)) return;
                cursor += slice.length;
                scheduleLookahead(cursor);
                continue;
              }
            }
          }

          // 3a. Cold start at byte 0: stream a fast 64 KB opening slice with
          // zero-buffer pass-through so container headers + first audio frames
          // reach MediaPlayer / GStreamer in minimum time, then pipeline the
          // remainder of chunk 0 + 3-chunk lookahead immediately.
          if (cursor == 0 &&
              end >= openingSliceBytes &&
              totalBytes > openingSliceBytes) {
            final sliceEnd = openingSliceBytes - 1;
            int openingStreamed = 0;
            final chunk0Done = Completer<List<int>?>();
            _registerFgChunk(key, 0, chunk0Done.future);
            _activeForegroundMisses++;
            List<int>? openingBytes;
            List<int>? assembledChunk0;
            try {
              try {
                openingBytes = await _fetchChunkWithRetry(
                  client: client,
                  entry: entry,
                  start: 0,
                  end: sliceEnd,
                  headersCommitted: true,
                  isCancelled: isCancelled,
                  cancelFuture: reqCancelCompleter.future,
                  onPiece: (piece) async {
                    if (!await sendBytes(piece)) return false;
                    openingStreamed += piece.length;
                    return true;
                  },
                );
              } finally {
                _activeForegroundMisses = max(0, _activeForegroundMisses - 1);
              }

              if (openingBytes == null ||
                  openingStreamed < openingSliceBytes ||
                  isCancelled()) {
                break;
              }
              cursor += openingStreamed;

              // Opening audio is already playing: immediately fire 3-chunk
              // lookahead (chunks 1, 2, 3) while completing chunk 0's tail.
              scheduleLookahead(chunkSizeBytes);

              int tailStreamed = 0;
              _activeForegroundMisses++;
              List<int>? tailBytes;
              try {
                tailBytes = await _fetchChunkWithRetry(
                  client: client,
                  entry: entry,
                  start: cursor,
                  end: reqChunkEnd,
                  headersCommitted: true,
                  isCancelled: isCancelled,
                  cancelFuture: reqCancelCompleter.future,
                  onPiece: (piece) async {
                    if (!await sendBytes(piece)) return false;
                    tailStreamed += piece.length;
                    return true;
                  },
                );
              } finally {
                _activeForegroundMisses = max(0, _activeForegroundMisses - 1);
              }

              if (tailBytes == null || tailStreamed == 0 || isCancelled()) {
                break;
              }

              final fullChunkLen = fullChunkEnd + 1;
              if (openingBytes.length + tailBytes.length == fullChunkLen) {
                final assembled = Uint8List(fullChunkLen)
                  ..setRange(0, openingBytes.length, openingBytes)
                  ..setRange(openingBytes.length, fullChunkLen, tailBytes);
                _storeHeadCache(key, entry.direct, assembled);
                _storeTrackChunk(key, entry.direct, 0, assembled);
                assembledChunk0 = assembled;
              }
              cursor += tailStreamed;
              scheduleLookahead(cursor);
              continue;
            } finally {
              if (!chunk0Done.isCompleted) {
                chunk0Done.complete(assembledChunk0);
              }
            }
          }

          // 3b. General cache miss: stream packets live straight to the audio
          // backend with zero artificial flush stalls.
          int streamedBytes = 0;
          final fullChunkLen = fullChunkEnd - chunkOrigin + 1;
          final trackFullChunk =
              cursor == chunkOrigin && reqChunkEnd == fullChunkEnd;
          final fgChunkDone = trackFullChunk ? Completer<List<int>?>() : null;
          if (fgChunkDone != null) {
            _registerFgChunk(key, chunkIdx, fgChunkDone.future);
          }
          _activeForegroundMisses++;
          List<int>? chunkBytes;
          try {
            chunkBytes = await _fetchChunkWithRetry(
              client: client,
              entry: entry,
              start: cursor,
              end: reqChunkEnd,
              headersCommitted: true,
              isCancelled: isCancelled,
              cancelFuture: reqCancelCompleter.future,
              onPiece: (piece) async {
                if (!await sendBytes(piece)) return false;
                streamedBytes += piece.length;
                return true;
              },
            );
          } finally {
            _activeForegroundMisses = max(0, _activeForegroundMisses - 1);
            if (fgChunkDone != null && !fgChunkDone.isCompleted) {
              if (chunkBytes != null &&
                  chunkBytes.length == fullChunkLen &&
                  !isCancelled()) {
                _storeTrackChunk(key, entry.direct, chunkIdx, chunkBytes);
                if (chunkIdx == 0) {
                  _storeHeadCache(key, entry.direct, chunkBytes);
                }
              }
              fgChunkDone.complete(chunkBytes);
            }
          }

          if (chunkBytes == null || streamedBytes == 0 || isCancelled()) {
            break;
          }

          // Cache complete aligned chunks in RAM (never poison cache with tiny range probes).
          if (!trackFullChunk &&
              cursor == chunkOrigin &&
              chunkBytes.length == fullChunkLen) {
            _storeTrackChunk(key, entry.direct, chunkIdx, chunkBytes);
            if (chunkIdx == 0) {
              _storeHeadCache(key, entry.direct, chunkBytes);
            }
          }

          cursor += streamedBytes;
          scheduleLookahead(cursor);
        }
        completed = cursor > end;
      } finally {
        for (final fut in prefetched.values) {
          unawaited(fut.catchError((_) => null));
        }
        prefetched.clear();
        if (completed && !isCancelled()) {
          try {
            if (!outCtrl.isClosed) {
              await outCtrl.close();
            }
            if (addStreamFuture != null) {
              await addStreamFuture.timeout(
                const Duration(seconds: 5),
                onTimeout: () {},
              );
            }
            await req.response.close();
          } catch (_) {}
          markClientGone();
          // Ensure proactive background pre-buffering continues filling the
          // remaining track ring if the player only read a partial range.
          if (key == _activeTrackKey &&
              identical(_server, server) &&
              isSubstantialRead) {
            _scheduleBackgroundPrebuffer(key);
          }
        } else {
          markClientGone();
          // Force immediate TCP socket close/RST on truncated/aborted response so
          // Android MediaPlayer errors out immediately instead of blocking
          // on a socket left open by HttpResponse.close()'s Content-Length check.
          try {
            req.response.deadline = Duration.zero;
          } catch (_) {}
          if (!outCtrl.isClosed) {
            unawaited(outCtrl.close().catchError((_) {}));
          }
          if (addStreamFuture != null) {
            await addStreamFuture.timeout(
              const Duration(milliseconds: 500),
              onTimeout: () {},
            );
          }
        }
      }
    } catch (_) {
      try {
        req.response.deadline = Duration.zero;
      } catch (_) {}
    }
  }

  Future<DirectStreamInfo> _refreshDirectDedup(
    _RegisteredStream entry, {
    bool invalidateCache = false,
  }) {
    final key = '${entry.video.id.value}:${entry.quality.name}';
    final existing = _inFlightRefresh[key];
    if (existing != null) return existing;
    if (invalidateCache && resolverOverride == null) {
      YouTubeService.invalidateDirectStream(entry.video.id.value);
    }
    final fut = _refreshDirect(entry);
    _inFlightRefresh[key] = fut;
    return fut.whenComplete(() {
      if (identical(_inFlightRefresh[key], fut)) {
        _inFlightRefresh.remove(key);
      }
    });
  }

  Future<DirectStreamInfo> _refreshDirect(_RegisteredStream entry) {
    if (resolverOverride != null) {
      return resolverOverride!(entry.video, entry.quality);
    }
    return YouTubeService.resolveDirectStream(
      entry.video,
      quality: entry.quality,
    );
  }
}
