import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'import_service.dart';
import 'youtube_service.dart';

/// Persisted track metadata (official album name, artist, duration, artwork URL)
/// resolved via Apple iTunes Search API with zero login or API key.
class TrackMetadata {
  final String key;
  final String? album;
  final String? artist;
  final String? genre;
  final int? durationMs;
  final String? artworkUrl;
  final int checkedAtMs;

  const TrackMetadata({
    required this.key,
    this.album,
    this.artist,
    this.genre,
    this.durationMs,
    this.artworkUrl,
    required this.checkedAtMs,
  });

  bool get hasMetadata =>
      (album != null && album!.isNotEmpty) ||
      (genre != null && genre!.isNotEmpty) ||
      (durationMs != null && durationMs! > 0) ||
      (artworkUrl != null && artworkUrl!.isNotEmpty);

  Duration? get duration => durationMs != null && durationMs! > 0
      ? Duration(milliseconds: durationMs!)
      : null;

  Map<String, dynamic> toJson() => {
    'key': key,
    if (album != null && album!.isNotEmpty) 'album': album,
    if (artist != null && artist!.isNotEmpty) 'artist': artist,
    if (genre != null && genre!.isNotEmpty) 'genre': genre,
    if (durationMs != null && durationMs! > 0) 'durationMs': durationMs,
    if (artworkUrl != null && artworkUrl!.isNotEmpty) 'artworkUrl': artworkUrl,
    'checkedAtMs': checkedAtMs,
  };

  factory TrackMetadata.fromJson(String key, Map<String, dynamic> json) {
    return TrackMetadata(
      key: key,
      album: json['album']?.toString(),
      artist: json['artist']?.toString(),
      genre: json['genre']?.toString(),
      durationMs: (json['durationMs'] as num?)?.toInt(),
      artworkUrl: json['artworkUrl']?.toString(),
      checkedAtMs: (json['checkedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Fetches and caches official 600x600 square album covers, album titles, and
/// exact track durations for imported and local tracks using iTunes Search API.
class MetadataService {
  static const _recheckMissMs = 7 * 24 * 60 * 60 * 1000; // 7 days
  static const _maxArtworkBytes = 5 * 1024 * 1024; // 5 MB
  static Future<void> _saveQueue = Future<void>.value();

  static String _metadataFilePath(String artCacheDir) {
    final parent = Directory(artCacheDir).parent.path;
    return '$parent${Platform.pathSeparator}track_metadata.json';
  }

  /// Loads cached track metadata from disk. Safe on first launch or corrupt JSON.
  static Future<Map<String, TrackMetadata>> loadCache(
    String artCacheDir,
  ) async {
    try {
      final file = File(_metadataFilePath(artCacheDir));
      if (!await file.exists()) return {};
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      final out = <String, TrackMetadata>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          out[entry.key] = TrackMetadata.fromJson(
            entry.key,
            Map<String, dynamic>.from(entry.value as Map),
          );
        }
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  /// Serialized atomic persistence of track metadata cache (prevents races
  /// between concurrent enrichment workers).
  static Future<void> saveCache(
    String artCacheDir,
    Map<String, TrackMetadata> cache,
  ) {
    final snapshot = jsonEncode(cache.map((k, v) => MapEntry(k, v.toJson())));
    _saveQueue = _saveQueue.then((_) async {
      final path = _metadataFilePath(artCacheDir);
      final part = File('$path.${DateTime.now().microsecondsSinceEpoch}.part');
      try {
        await part.writeAsString(snapshot);
        await safeReplaceFile(part, path);
      } catch (_) {
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {}
      }
    });
    return _saveQueue;
  }

  static bool shouldFetch({
    required String key,
    required String artCacheDir,
    required Map<String, TrackMetadata> cache,
    Set<String>? knownArtFiles,
  }) {
    if (key.isEmpty) return false;
    final artPath = '$artCacheDir${Platform.pathSeparator}$key.jpg';
    final hasArt = knownArtFiles != null
        ? knownArtFiles.contains(artPath)
        : File(artPath).existsSync();
    final existing = cache[key];
    if (existing != null) {
      if (existing.hasMetadata && hasArt) return false;
      final age = DateTime.now().millisecondsSinceEpoch - existing.checkedAtMs;
      if (!existing.hasMetadata && age < _recheckMissMs) return false;
    }
    return true;
  }

  /// Parses an Apple iTunes Search API JSON payload and selects the best match
  /// for the given `Artist - Track` query.
  static TrackMetadata? parseItunesResponse(
    String body, {
    required String key,
    required String query,
  }) {
    try {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final results = (decoded['results'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      if (results.isEmpty) return null;

      final parsed = splitTrackArtistTitle('TITLE:$query');
      final wantedTitle = parsed.title.toLowerCase();
      final wantedArtist = parsed.artist.toLowerCase();

      Map best = results.first;
      int bestScore = -1000;
      for (int i = 0; i < results.length; i++) {
        final item = results[i];
        final tName = (item['trackName'] ?? '').toString().toLowerCase();
        final aName = (item['artistName'] ?? '').toString().toLowerCase();
        int score = 20 - (i * 4);
        if (wantedTitle.isNotEmpty &&
            (tName == wantedTitle || tName.contains(wantedTitle))) {
          score += 30;
        }
        if (wantedArtist.isNotEmpty) {
          final primaryArtist = wantedArtist.split(',').first.trim();
          if (primaryArtist.isNotEmpty &&
              (aName.contains(primaryArtist) ||
                  primaryArtist.contains(aName))) {
            score += 25;
          }
        }
        if (tName.contains('karaoke') && !wantedTitle.contains('karaoke')) {
          score -= 30;
        }
        if (score > bestScore) {
          bestScore = score;
          best = item;
        }
      }

      final rawArt = (best['artworkUrl100'] ?? best['artworkUrl60'] ?? '')
          .toString()
          .trim();
      final art600 = rawArt.isNotEmpty
          ? rawArt
                .replaceAll('100x100bb', '600x600bb')
                .replaceAll('60x60bb', '600x600bb')
          : null;

      return TrackMetadata(
        key: key,
        album: (best['collectionName'] ?? '').toString().trim(),
        artist: (best['artistName'] ?? '').toString().trim(),
        genre: (best['primaryGenreName'] ?? '').toString().trim(),
        durationMs: (best['trackTimeMillis'] as num?)?.toInt(),
        artworkUrl: art600,
        checkedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      return null;
    }
  }

  /// Allows only HTTPS downloads from Apple's official mzstatic CDN.
  static bool isAllowedArtworkUri(Uri uri) {
    final host = uri.host.toLowerCase();
    return uri.scheme == 'https' &&
        (host == 'mzstatic.com' || host.endsWith('.mzstatic.com'));
  }

  /// Fetches official metadata + downloads 600x600 square cover art atomically.
  /// Returns `null` on transient/network errors so offline runs do NOT poison
  /// the cache for 7 days; returns an empty [TrackMetadata] only when iTunes
  /// legitimately returned HTTP 200 with zero matches.
  static Future<TrackMetadata?> fetchAndCache({
    required String entry,
    required String artCacheDir,
    http.Client? client,
  }) async {
    final key = artCacheKeyForQuery(entry);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (key.isEmpty) return null;

    final query = cleanDisplayTitle(songDisplayName(entry));
    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final uri = Uri.https('itunes.apple.com', '/search', {
        'term': query,
        'media': 'music',
        'entity': 'song',
        'limit': '4',
      });
      final res = await httpClient
          .get(uri, headers: {'User-Agent': ImportService.browserUserAgent})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200 || res.body.isEmpty) {
        return null; // Transient error / rate limit: retry on next run
      }

      final meta = parseItunesResponse(res.body, key: key, query: query);
      if (meta == null) {
        // Genuine 200 OK empty catalog match: remember miss for 7 days
        return TrackMetadata(key: key, checkedAtMs: now);
      }

      final artUrl = meta.artworkUrl;
      final artUri = artUrl != null ? Uri.tryParse(artUrl) : null;
      if (artUri != null && isAllowedArtworkUri(artUri)) {
        final outPath = '$artCacheDir${Platform.pathSeparator}$key.jpg';
        final outFile = File(outPath);
        if (!outFile.existsSync() || outFile.lengthSync() == 0) {
          final part = File(
            '$outPath.${DateTime.now().microsecondsSinceEpoch}.part',
          );
          IOSink? sink;
          try {
            final req = http.Request('GET', artUri)
              ..followRedirects = false
              ..headers['User-Agent'] = ImportService.browserUserAgent;
            final streamed = await httpClient
                .send(req)
                .timeout(const Duration(seconds: 10));
            final contentLen = streamed.contentLength;
            if (streamed.statusCode == 200 &&
                (contentLen == null || contentLen <= _maxArtworkBytes)) {
              sink = part.openWrite();
              int total = 0;
              await for (final chunk in streamed.stream.timeout(
                const Duration(seconds: 10),
              )) {
                total += chunk.length;
                if (total > _maxArtworkBytes) {
                  throw Exception('Artwork exceeded max size');
                }
                sink.add(chunk);
              }
              await sink.flush();
              await sink.close();
              sink = null;
              if (total > 512 && await part.exists()) {
                await safeReplaceFile(part, outPath);
              } else if (await part.exists()) {
                await part.delete();
              }
            } else {
              await streamed.stream.drain<void>().catchError((_) {});
            }
          } catch (_) {
            if (sink != null) {
              try {
                await sink.close();
              } catch (_) {}
            }
            try {
              if (await part.exists()) await part.delete();
            } catch (_) {}
          }
        }
      }
      return meta;
    } catch (_) {
      return null;
    } finally {
      if (ownClient) httpClient.close();
    }
  }
}
