import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'youtube_service.dart';

class _RegisteredStream {
  final Video video;
  DirectStreamInfo direct;
  final StreamQuality quality;

  _RegisteredStream({
    required this.video,
    required this.direct,
    required this.quality,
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

  void put(int chunkIndex, Uint8List data, int maxBytesPerTrack) {
    final prev = chunks.remove(chunkIndex);
    if (prev != null) {
      cachedBytes -= prev.length;
    }
    chunks[chunkIndex] = data;
    cachedBytes += data.length;
    while (cachedBytes > maxBytesPerTrack && chunks.length > 1) {
      // Keep chunk 0 hot for fast seeks/restarts; evict oldest non-zero chunk first.
      final evictKey = chunks.keys.firstWhere(
        (k) => k != 0,
        orElse: () => chunks.keys.first,
      );
      final removed = chunks.remove(evictKey);
      if (removed != null) {
        cachedBytes -= removed.length;
      }
    }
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
/// live packet pass-through, 2-chunk look-ahead pipelining, a bounded per-track
/// RAM chunk cache (so seeks & reconnects hit memory at 0ms), and mid-chunk
/// resume + automatic signed-URL refresh on mobile network drops.
class LocalStreamProxy {
  static final LocalStreamProxy instance = LocalStreamProxy();

  static const int chunkSizeBytes = 256 * 1024;
  static const int _maxRegisteredTracks = 32;
  static const int _maxHeadCacheEntries = 6;
  static const int _maxCachedTracks = 2;
  static const int _maxCachedBytesPerTrack = 8 * 1024 * 1024;
  static const int _maxChunkAttempts = 4;
  static const Duration _connectTimeout = Duration(seconds: 12);
  static const Duration _readIdleTimeout = Duration(seconds: 14);
  static const String _visionOsUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';

  final ProxyChunkFetcher? chunkFetcherOverride;
  final Future<DirectStreamInfo> Function(Video video, StreamQuality quality)?
  resolverOverride;

  HttpServer? _server;
  Future<void>? _starting;
  int _startGen = 0;
  int _urlNonce = 0;
  String _token = '';
  final Map<String, _RegisteredStream> _tracks = {};
  final Map<String, _HeadCacheEntry> _headCache = {};
  final Map<String, _TrackChunkCache> _trackChunkCaches = {};
  final Map<String, Future<_HeadCacheEntry?>> _inFlightWarm = {};
  final Map<String, Future<DirectStreamInfo>> _inFlightRefresh = {};
  final Set<HttpClient> _activeClients = {};

  LocalStreamProxy({this.chunkFetcherOverride, this.resolverOverride});

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;

  /// True when chunk 0 of [videoId] at [quality] is already warm in RAM.
  bool hasWarmHead(String videoId, StreamQuality quality) {
    final key = '$videoId:${quality.name}';
    if (_headCache.containsKey(key)) return true;
    final tc = _trackChunkCaches[key];
    return tc != null && tc.chunks.containsKey(0);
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
    _headCache.clear();
    _trackChunkCaches.clear();
    _inFlightWarm.clear();
  }

  Future<void> stop() async {
    _startGen++;
    final s = _server;
    _server = null;
    _token = '';
    _tracks.clear();
    _headCache.clear();
    _trackChunkCaches.clear();
    _inFlightWarm.clear();
    _inFlightRefresh.clear();
    for (final c in List<HttpClient>.from(_activeClients)) {
      try {
        c.close(force: true);
      } catch (_) {}
    }
    _activeClients.clear();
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
      _headCache.remove(_headCache.keys.first);
    }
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
    cache.put(chunkIndex, data, _maxCachedBytesPerTrack);
    _trackChunkCaches[key] = cache;
    while (_trackChunkCaches.length > _maxCachedTracks) {
      _trackChunkCaches.remove(_trackChunkCaches.keys.first);
    }
  }

  Uint8List? _lookupCachedChunk(
    String key,
    DirectStreamInfo direct,
    int chunkIndex,
  ) {
    if (chunkIndex == 0) {
      final head = _headCache[key];
      if (head != null && head.matches(direct)) {
        return head.bytes;
      }
    }
    final tc = _trackChunkCaches[key];
    if (tc != null && tc.matches(direct)) {
      return tc.chunks[chunkIndex];
    }
    return null;
  }

  void _invalidateMismatchedCaches(String key, DirectStreamInfo direct) {
    final head = _headCache[key];
    if (head != null && !head.matches(direct)) {
      _headCache.remove(key);
    }
    final tc = _trackChunkCaches[key];
    if (tc != null && !tc.matches(direct)) {
      _trackChunkCaches.remove(key);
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
    );
    while (_tracks.length > _maxRegisteredTracks) {
      final evicted = _tracks.keys.first;
      _tracks.remove(evicted);
      _headCache.remove(evicted);
      _trackChunkCaches.remove(evicted);
    }
    final nonce = ++_urlNonce;
    return Uri.parse(
      'http://127.0.0.1:${server.port}/s/$_token/${Uri.encodeComponent(key)}?g=$nonce',
    );
  }

  /// Quietly pre-buffers the opening 256 KB chunk of an upcoming track into RAM
  /// so starting or crossfading into it takes ~0ms instead of a cold HTTP fetch.
  Future<void> warmTrack({
    required Video video,
    required DirectStreamInfo direct,
    required StreamQuality quality,
  }) async {
    if (direct.totalBytes <= 0) return;
    await _ensureStarted();
    final server = _server;
    if (server == null) return;
    final key = '${video.id.value}:${quality.name}';
    final existingHead = _headCache[key];
    final targetHeadLen = min(chunkSizeBytes, direct.totalBytes);
    if (existingHead != null &&
        existingHead.matches(direct) &&
        existingHead.bytes.length >= targetHeadLen) {
      return;
    }
    if (_inFlightWarm.containsKey(key)) return;

    // Never overwrite a fresh active track entry already registered for playback.
    _RegisteredStream? entry = _tracks[key];
    if (entry == null || !entry.direct.isFresh) {
      entry = _RegisteredStream(video: video, direct: direct, quality: quality);
      _tracks.remove(key);
      _tracks[key] = entry;
      while (_tracks.length > _maxRegisteredTracks) {
        final evicted = _tracks.keys.first;
        _tracks.remove(evicted);
        _headCache.remove(evicted);
        _trackChunkCaches.remove(evicted);
      }
    }

    final expectedEntry = entry;
    final expectedDirect = expectedEntry.direct;
    final client = HttpClient()
      ..connectionTimeout = _connectTimeout
      ..idleTimeout = const Duration(seconds: 15);
    _activeClients.add(client);

    final warmFuture = () async {
      try {
        final firstEnd = min(chunkSizeBytes - 1, expectedDirect.totalBytes - 1);
        final bytes = await _fetchChunkWithRetry(
          client: client,
          entry: expectedEntry,
          start: 0,
          end: firstEnd,
          isCancelled: () => !identical(_server, server),
        );
        if (bytes != null &&
            bytes.length == firstEnd + 1 &&
            identical(_server, server) &&
            identical(_tracks[key], expectedEntry) &&
            expectedEntry.direct.totalBytes == expectedDirect.totalBytes &&
            expectedEntry.direct.mimeType == expectedDirect.mimeType &&
            expectedEntry.direct.bitrateKbps == expectedDirect.bitrateKbps) {
          _storeHeadCache(key, expectedEntry.direct, bytes);
          _storeTrackChunk(key, expectedEntry.direct, 0, bytes);
          return _headCache[key];
        }
      } catch (_) {
      } finally {
        _activeClients.remove(client);
        client.close(force: true);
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
    required HttpClient client,
    required _RegisteredStream entry,
    required int start,
    required int end,
    required bool Function() isCancelled,
    bool headersCommitted = false,
    Future<bool> Function(List<int> piece)? onPiece,
  }) async {
    final expectedLen = end - start + 1;
    if (expectedLen <= 0) return const [];
    final originalTotal = entry.direct.totalBytes;
    final originalMime = entry.direct.mimeType;
    final originalBitrate = entry.direct.bitrateKbps;

    final builder = BytesBuilder(copy: false);
    int emitted = 0;
    bool lastWasTimeoutOrSocket = false;
    bool lastWasAuthOrMissing = false;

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
        // On a transient mid-chunk mobile timeout or socket blip, retry the
        // existing signed URL once before paying a manifest refresh round-trip.
        final retrySameUrlFirst =
            attempt == 1 &&
            chunkFetcherOverride == null &&
            !lastWasAuthOrMissing &&
            (lastWasTimeoutOrSocket || emitted > 0) &&
            entry.direct.isFresh;

        if (retrySameUrlFirst) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        } else {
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
          } catch (_) {
            await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
          }
        }
      }
      if (isCancelled() || _server == null) return null;

      lastWasTimeoutOrSocket = false;
      lastWasAuthOrMissing = false;
      final usedDirect = entry.direct;
      HttpClientRequest? upReq;
      try {
        if (chunkFetcherOverride != null) {
          final bytes = await chunkFetcherOverride!(
            url: usedDirect.url,
            start: curStart,
            end: end,
          );
          if (bytes.isEmpty) {
            throw const HttpException('Empty upstream chunk');
          }
          final sliced = bytes.length <= curExpected
              ? bytes
              : bytes.sublist(0, curExpected);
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

        upReq = await client.getUrl(usedDirect.url).timeout(_connectTimeout);
        upReq.headers.set(
          HttpHeaders.userAgentHeader,
          usedDirect.userAgent ?? _visionOsUserAgent,
        );
        upReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$curStart-$end');
        final upResp = await upReq.close().timeout(_connectTimeout);

        final validStatus =
            upResp.statusCode == HttpStatus.partialContent ||
            (curStart == 0 && upResp.statusCode == HttpStatus.ok);
        if (!validStatus) {
          if (upResp.statusCode == HttpStatus.forbidden ||
              upResp.statusCode == HttpStatus.gone ||
              upResp.statusCode == HttpStatus.notFound) {
            lastWasAuthOrMissing = true;
          }
          await upResp.drain<void>().catchError((_) {});
          throw HttpException(
            'Upstream HTTP ${upResp.statusCode}',
            uri: usedDirect.url,
          );
        }

        // Per-packet idle timeout: even a 15 KB/s mobile connection never times out
        // as long as packets keep arriving within 14s.
        await for (final piece in upResp.timeout(_readIdleTimeout)) {
          if (isCancelled() || _server == null) return null;
          if (piece.isEmpty) continue;
          final remaining = expectedLen - emitted;
          if (remaining <= 0) break;
          final slice = piece.length <= remaining
              ? piece
              : piece.sublist(0, remaining);
          if (onPiece != null) {
            final ok = await onPiece(slice);
            if (!ok) return null;
          }
          builder.add(slice);
          emitted += slice.length;
          if (emitted >= expectedLen) break;
        }

        if (emitted >= expectedLen) {
          return builder.takeBytes();
        }
        // Upstream closed early mid-chunk: loop will resume seamlessly at start + emitted.
      } on TimeoutException {
        lastWasTimeoutOrSocket = true;
        try {
          upReq?.abort();
        } catch (_) {}
        if (isCancelled()) return null;
      } on SocketException {
        lastWasTimeoutOrSocket = true;
        try {
          upReq?.abort();
        } catch (_) {}
        if (isCancelled()) return null;
      } catch (_) {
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

      if (!entry.direct.isFresh) {
        try {
          final refreshed = await _refreshDirectDedup(entry);
          _invalidateMismatchedCaches(key, refreshed);
          entry.direct = refreshed;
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

      final client = HttpClient()
        ..connectionTimeout = _connectTimeout
        ..idleTimeout = const Duration(seconds: 20);
      _activeClients.add(client);

      bool clientGone = false;
      unawaited(
        req.response.done
            .then((_) {
              clientGone = true;
              client.close(force: true);
            })
            .catchError((_) {
              clientGone = true;
              client.close(force: true);
            }),
      );
      bool isCancelled() => clientGone || !identical(_server, server);

      // 2-chunk look-ahead pipeline keyed by aligned chunk index.
      final Map<int, Future<List<int>?>> prefetched = {};

      void scheduleLookahead(int fromByte) {
        if (isCancelled() || fromByte > end) return;
        final baseIdx = (fromByte % chunkSizeBytes == 0)
            ? (fromByte ~/ chunkSizeBytes)
            : (fromByte ~/ chunkSizeBytes) + 1;
        for (int offset = 0; offset < 2; offset++) {
          final cIdx = baseIdx + offset;
          final cStart = cIdx * chunkSizeBytes;
          if (cStart > end || cStart >= totalBytes) break;
          if (_lookupCachedChunk(key, entry.direct, cIdx) != null) continue;
          if (prefetched.containsKey(cIdx)) continue;
          final cEnd = min(cStart + chunkSizeBytes - 1, totalBytes - 1);
          // Only look ahead full aligned chunks when the request covers most of it
          // (skip lookahead for tiny header/footer metadata probes).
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
        }
      }

      bool completed = false;
      try {
        int cursor = start;

        // If an identical head warm is already in flight and we start inside chunk 0,
        // join it instead of issuing a duplicate concurrent fetch.
        if (cursor < chunkSizeBytes &&
            _lookupCachedChunk(key, entry.direct, 0) == null) {
          final warming = _inFlightWarm[key];
          if (warming != null) {
            try {
              await warming.timeout(const Duration(seconds: 4));
            } catch (_) {}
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

          // 1. Instant 0ms RAM cache hit (works for chunk 0 AND any previously streamed chunk!)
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
              try {
                req.response.add(slice);
                await req.response.flush();
              } catch (_) {
                clientGone = true;
                return;
              }
              cursor += slice.length;
              scheduleLookahead(cursor);
              continue;
            }
          }

          // 2. Hit an in-flight look-ahead prefetch for this aligned chunk
          final pendingPrefetch = prefetched.remove(chunkIdx);
          if (pendingPrefetch != null) {
            final bytes = await pendingPrefetch;
            if (bytes == null || bytes.isEmpty || isCancelled()) {
              break;
            }
            final localStart = cursor - chunkOrigin;
            if (localStart < bytes.length) {
              final localEnd = min(reqChunkEnd - chunkOrigin + 1, bytes.length);
              final slice = bytes.sublist(localStart, localEnd);
              try {
                req.response.add(slice);
                await req.response.flush();
              } catch (_) {
                clientGone = true;
                return;
              }
              cursor += slice.length;
              scheduleLookahead(cursor);
              continue;
            }
          }

          // 3. Cache miss: stream packets live straight to MediaPlayer as TCP reads arrive
          // so first-audio latency is <150ms even on slow mobile connections!
          int flushedSinceLast = 0;
          int streamedBytes = 0;
          final chunkBytes = await _fetchChunkWithRetry(
            client: client,
            entry: entry,
            start: cursor,
            end: reqChunkEnd,
            headersCommitted: true,
            isCancelled: isCancelled,
            onPiece: (piece) async {
              if (isCancelled()) return false;
              try {
                req.response.add(piece);
                streamedBytes += piece.length;
                flushedSinceLast += piece.length;
                if (flushedSinceLast >= 32 * 1024) {
                  flushedSinceLast = 0;
                  await req.response.flush();
                }
                return true;
              } catch (_) {
                clientGone = true;
                return false;
              }
            },
          );

          if (flushedSinceLast > 0 && !isCancelled()) {
            try {
              await req.response.flush();
            } catch (_) {
              clientGone = true;
              return;
            }
          }

          if (chunkBytes == null || streamedBytes == 0 || isCancelled()) {
            break;
          }

          // Cache complete aligned chunks in RAM (never poison cache with tiny range probes).
          final fullChunkLen = fullChunkEnd - chunkOrigin + 1;
          if (cursor == chunkOrigin && chunkBytes.length == fullChunkLen) {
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
        clientGone = true;
        for (final fut in prefetched.values) {
          unawaited(fut.catchError((_) => null));
        }
        prefetched.clear();
        _activeClients.remove(client);
        client.close(force: true);
        if (completed) {
          try {
            await req.response.close();
          } catch (_) {}
        } else {
          // Force immediate TCP socket close/RST on truncated response so
          // Android MediaPlayer errors out immediately instead of blocking forever
          // on a socket left open by HttpResponse.close()'s Content-Length check!
          try {
            req.response.deadline = Duration.zero;
          } catch (_) {}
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
