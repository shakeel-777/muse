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

/// Optional test hook for substituting upstream byte-range fetches without network I/O.
typedef ProxyChunkFetcher = Future<List<int>> Function({
  required Uri url,
  required int start,
  required int end,
});

/// Loopback-only (`127.0.0.1`) HTTP byte-range streaming proxy that converts
/// GStreamer / MediaPlayer single-GET requests into fast 512 KB ranged chunks
/// with look-ahead 1-chunk pipelining, a bounded 4-track RAM head cache for
/// instant starts, and automatic mid-song retry + signed-URL refresh.
class LocalStreamProxy {
  static final LocalStreamProxy instance = LocalStreamProxy();

  static const int chunkSizeBytes = 512 * 1024;
  static const int _maxRegisteredTracks = 32;
  static const int _maxHeadCacheEntries = 4;
  static const int _maxChunkAttempts = 3;
  static const String _visionOsUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';

  final ProxyChunkFetcher? chunkFetcherOverride;
  final Future<DirectStreamInfo> Function(Video video, StreamQuality quality)?
  resolverOverride;

  HttpServer? _server;
  Future<void>? _starting;
  int _startGen = 0;
  String _token = '';
  final Map<String, _RegisteredStream> _tracks = {};
  final Map<String, _HeadCacheEntry> _headCache = {};
  final Map<String, Future<_HeadCacheEntry?>> _inFlightWarm = {};
  final Set<HttpClient> _activeClients = {};

  LocalStreamProxy({this.chunkFetcherOverride, this.resolverOverride});

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;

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

  /// Clears RAM head caches without shutting down the loopback HTTP listener.
  void clearCache() {
    _headCache.clear();
    _inFlightWarm.clear();
  }

  Future<void> stop() async {
    _startGen++;
    final s = _server;
    _server = null;
    _token = '';
    _tracks.clear();
    _headCache.clear();
    _inFlightWarm.clear();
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
    final cachedHead = _headCache[key];
    if (cachedHead != null && !cachedHead.matches(direct)) {
      _headCache.remove(key);
    }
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
    }
    return Uri.parse(
      'http://127.0.0.1:${server.port}/s/$_token/${Uri.encodeComponent(key)}',
    );
  }

  /// Quietly pre-buffers the opening 512 KB chunk of an upcoming track into RAM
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
      }
    }

    final expectedEntry = entry;
    final expectedDirect = expectedEntry.direct;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..idleTimeout = const Duration(seconds: 10);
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
            expectedEntry.direct.url == expectedDirect.url) {
          _storeHeadCache(key, expectedEntry.direct, bytes);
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
  }) async {
    final expectedLen = end - start + 1;
    if (expectedLen <= 0) return const [];
    final originalTotal = entry.direct.totalBytes;
    final originalMime = entry.direct.mimeType;

    for (
      int attempt = 0;
      attempt < _maxChunkAttempts && !isCancelled();
      attempt++
    ) {
      if (attempt > 0) {
        try {
          YouTubeService.invalidateDirectStream(entry.video.id.value);
          final refreshed = await _refreshDirect(entry);
          // Never splice mid-stream bytes if codec or representation length changed.
          if (start > 0 &&
              (refreshed.totalBytes != originalTotal ||
                  refreshed.mimeType != originalMime)) {
            return null;
          }
          final key = '${entry.video.id.value}:${entry.quality.name}';
          final existingHead = _headCache[key];
          if (existingHead != null && !existingHead.matches(refreshed)) {
            _headCache.remove(key);
          }
          entry.direct = refreshed;
        } catch (_) {
          await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
        }
      }
      if (isCancelled() || _server == null) return null;

      HttpClientRequest? upReq;
      try {
        if (chunkFetcherOverride != null) {
          final bytes = await chunkFetcherOverride!(
            url: entry.direct.url,
            start: start,
            end: end,
          );
          if (bytes.isEmpty) {
            throw const HttpException('Empty upstream chunk');
          }
          return bytes.length <= expectedLen
              ? bytes
              : bytes.sublist(0, expectedLen);
        }

        upReq = await client
            .getUrl(entry.direct.url)
            .timeout(const Duration(seconds: 8));
        upReq.headers.set(
          HttpHeaders.userAgentHeader,
          entry.direct.userAgent ?? _visionOsUserAgent,
        );
        upReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
        final upResp = await upReq.close().timeout(const Duration(seconds: 8));

        final validStatus =
            upResp.statusCode == HttpStatus.partialContent ||
            (start == 0 && upResp.statusCode == HttpStatus.ok);
        if (!validStatus) {
          await upResp.drain<void>().catchError((_) {});
          throw HttpException(
            'Upstream HTTP ${upResp.statusCode}',
            uri: entry.direct.url,
          );
        }

        final builder = BytesBuilder(copy: false);
        await for (final piece in upResp.timeout(const Duration(seconds: 8))) {
          if (isCancelled() || _server == null) return null;
          if (piece.isEmpty) continue;
          final remaining = expectedLen - builder.length;
          if (remaining <= 0) break;
          builder.add(
            piece.length <= remaining ? piece : piece.sublist(0, remaining),
          );
          if (builder.length >= expectedLen) break;
        }
        final collected = builder.takeBytes();
        if (collected.isNotEmpty) {
          return collected;
        }
      } on TimeoutException {
        try {
          upReq?.abort();
        } catch (_) {}
        if (isCancelled()) return null;
      } on SocketException {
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
          final refreshed = await _refreshDirect(entry);
          final cachedHead = _headCache[key];
          if (cachedHead != null && !cachedHead.matches(refreshed)) {
            _headCache.remove(key);
          }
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

      bool clientGone = false;
      unawaited(
        req.response.done
            .then((_) => clientGone = true)
            .catchError((_) => clientGone = true),
      );
      bool isCancelled() => clientGone || !identical(_server, server);

      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 8)
        ..idleTimeout = const Duration(seconds: 15);
      _activeClients.add(client);
      Future<List<int>?>? prefetchedChunk;
      int prefetchedStart = -1;

      try {
        int cursor = start;

        // If an identical head warm is already in flight and we start inside chunk 0,
        // join it instead of issuing a duplicate concurrent 512 KB fetch.
        if (cursor < chunkSizeBytes && !_headCache.containsKey(key)) {
          final warming = _inFlightWarm[key];
          if (warming != null) {
            try {
              await warming.timeout(const Duration(seconds: 4));
            } catch (_) {}
          }
        }

        // Instant 0ms RAM hit from bounded 4-track head cache (verified matching codec/size)
        final cachedHead = _headCache[key];
        if (cachedHead != null &&
            cachedHead.matches(entry.direct) &&
            cursor < cachedHead.bytes.length) {
          final sliceEnd = min(end + 1, cachedHead.bytes.length);
          final cachedSlice = cachedHead.bytes.sublist(cursor, sliceEnd);
          try {
            req.response.add(cachedSlice);
            await req.response.flush();
          } catch (_) {
            clientGone = true;
            return;
          }
          cursor = sliceEnd;
          if (cursor <= end && !isCancelled()) {
            final nextEnd = min(cursor + chunkSizeBytes - 1, end);
            prefetchedStart = cursor;
            prefetchedChunk = _fetchChunkWithRetry(
              client: client,
              entry: entry,
              start: cursor,
              end: nextEnd,
              isCancelled: isCancelled,
            );
          }
        }

        final targetHeadLen = min(chunkSizeBytes, totalBytes);
        while (cursor <= end && !isCancelled()) {
          final chunkStart = cursor;
          final chunkEnd = min(cursor + chunkSizeBytes - 1, end);

          final List<int>? bytes;
          if (prefetchedChunk != null && prefetchedStart == chunkStart) {
            final pending = prefetchedChunk;
            prefetchedChunk = null;
            prefetchedStart = -1;
            bytes = await pending;
          } else {
            prefetchedChunk = null;
            prefetchedStart = -1;
            bytes = await _fetchChunkWithRetry(
              client: client,
              entry: entry,
              start: chunkStart,
              end: chunkEnd,
              isCancelled: isCancelled,
            );
          }

          if (bytes == null || bytes.isEmpty || isCancelled()) {
            break;
          }

          // Only cache full opening head chunk (never tiny range probes like bytes=0-65535).
          if (chunkStart == 0 && bytes.length == targetHeadLen) {
            _storeHeadCache(key, entry.direct, bytes);
          }

          // Write & flush BEFORE spawning look-ahead so closed sockets never trigger extra upstream fetches.
          try {
            req.response.add(bytes);
            await req.response.flush();
          } catch (_) {
            clientGone = true;
            return;
          }

          cursor += bytes.length;

          // Pipeline next 512 KB chunk concurrently for steady-state playback.
          if (cursor <= end && !isCancelled()) {
            final nextEnd = min(cursor + chunkSizeBytes - 1, end);
            prefetchedStart = cursor;
            prefetchedChunk = _fetchChunkWithRetry(
              client: client,
              entry: entry,
              start: cursor,
              end: nextEnd,
              isCancelled: isCancelled,
            );
          }
        }
      } finally {
        clientGone = true;
        if (prefetchedChunk != null) {
          unawaited(prefetchedChunk.catchError((_) => null));
        }
        _activeClients.remove(client);
        client.close(force: true);
      }

      try {
        await req.response.close();
      } catch (_) {}
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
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
