import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'import_service.dart';
import 'youtube_service.dart';

enum TrackEnergy { chill, balanced, high }

/// Zero-key, multi-source music discovery engine:
/// 1. Deezer public Related Artists graph (musically similar artists, no auth).
/// 2. Apple iTunes catalog lookup (clean studio tracks, avoids YouTube clickbait).
/// 3. YouTube Related Videos & Radio fallback.
class DiscoveryService {
  static final Map<String, List<String>> _relatedArtistsCache = {};
  static final Map<String, List<String>> _artistTopTracksCache = {};
  static final RegExp _chillWordRe = RegExp(
    r'\b(acoustic|piano|lofi|lo-fi|ambient|rain|lullaby|slow|slowed|quiet|calm|sleep|midnight|ballad|solitude|snowfall|nocturne|interlude|instrumental|score)\b',
  );
  static final RegExp _highWordRe = RegExp(
    r'\b(remix|club|dance|party|workout|run|hype|drive|bass|turbo|electric|anthem|phonk|montagem|funk|techno|hardstyle)\b',
  );
  static final RegExp _explicitHighClubRe = RegExp(
    r'\b(remix|club|techno|hardstyle|workout|hype|rave)\b',
  );
  static final RegExp _collabSplitRe = RegExp(
    r',|&|\bfeat\.?\b|\bft\.?\b|\s+x\s+(?=\S)',
    caseSensitive: false,
  );

  static String energyLabel(TrackEnergy energy) {
    switch (energy) {
      case TrackEnergy.chill:
        return 'Chill';
      case TrackEnergy.balanced:
        return 'Balanced';
      case TrackEnergy.high:
        return 'High';
    }
  }

  /// Extracts a clean single primary artist name from collaborative credits
  /// such as "VØJ & Narvent" or "Billie Eilish, Khalid" for higher Deezer hit rates.
  static String primaryArtistName(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty) return '';
    final primary = cleaned.split(_collabSplitRe).first.trim();
    return primary.length >= 2 ? primary : cleaned;
  }

  /// Classifies a track into chill / balanced / high energy using real genre
  /// metadata plus restrained track-title mood signals (avoiding artist-name misfires).
  static TrackEnergy classifyEnergy(String entry, {String? genre}) {
    final g = (genre ?? '').trim().toLowerCase();
    final fullName = songDisplayName(entry);
    final dashIdx = fullName.indexOf(' - ');
    final titleLower =
        (dashIdx > 0 ? fullName.substring(dashIdx + 3) : fullName)
            .toLowerCase();
    final fullLower = fullName.toLowerCase();

    const chillGenres = [
      'ambient',
      'classical',
      'neo-classical',
      'jazz',
      'acoustic',
      'singer/songwriter',
      'new age',
      'downtempo',
      'chill',
      'lofi',
      'lo-fi',
      'soundtrack',
      'score',
      'instrumental',
      'folk',
      'indie folk',
      'dream pop',
      'shoegaze',
      'post-rock',
      'blues',
      'easy listening',
    ];
    const highGenres = [
      'dance',
      'electronic',
      'house',
      'techno',
      'drum & bass',
      'hip-hop/rap',
      'hip-hop',
      'rap',
      'trap',
      'phonk',
      'funk',
      'baile funk',
      'brazilian funk',
      'metal',
      'hard rock',
      'punk',
      'workout',
      'dubstep',
      'synthwave',
      'edm',
    ];
    // Explicit slowed cuts stay chill/atmospheric; explicit club/remix/techno stay high
    if (RegExp(r'\bslowed\b').hasMatch(fullLower)) return TrackEnergy.chill;
    if (_explicitHighClubRe.hasMatch(titleLower)) return TrackEnergy.high;
    if (_chillWordRe.hasMatch(titleLower)) return TrackEnergy.chill;
    if (_highWordRe.hasMatch(titleLower)) return TrackEnergy.high;
    if (g.isNotEmpty) {
      // Check highGenres before chillGenres so hybrids like "Folk Metal" or "Jazz Funk" classify accurately
      if (highGenres.any(g.contains)) return TrackEnergy.high;
      if (chillGenres.any(g.contains)) return TrackEnergy.chill;
    }
    return TrackEnergy.balanced;
  }

  /// Parses Deezer `/artist/{id}/related` JSON into clean related artist names.
  static List<String> parseDeezerRelatedArtists(String body, {int limit = 6}) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return const [];
      final list = decoded['data'];
      if (list is! List) return const [];
      final names = <String>[];
      final seen = <String>{};
      for (final item in list) {
        if (item is! Map) continue;
        final name = (item['name'] ?? '').toString().trim();
        if (name.length >= 2 && seen.add(name.toLowerCase())) {
          names.add(name);
          if (names.length >= limit) break;
        }
      }
      return names;
    } catch (_) {
      return const [];
    }
  }

  /// Parses Apple iTunes Search JSON into clean `TITLE:Artist - Track` entries,
  /// filtering out karaoke, tribute, and duplicate versions.
  static List<String> parseItunesSongsForArtist(
    String body,
    String expectedArtist, {
    int limit = 4,
  }) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return const [];
      final results = decoded['results'];
      if (results is! List) return const [];
      final expectedLower = expectedArtist.trim().toLowerCase();
      final out = <String>[];
      final seen = <String>{};

      for (final item in results) {
        if (item is! Map) continue;
        final track = cleanDisplayTitle((item['trackName'] ?? '').toString());
        final artist = (item['artistName'] ?? '').toString().trim();
        if (track.isEmpty || artist.isEmpty) continue;
        final tLower = track.toLowerCase();
        final aLower = artist.toLowerCase();
        if (tLower.contains('karaoke') ||
            tLower.contains('tribute') ||
            tLower.contains('ringtone')) {
          continue;
        }
        if (expectedLower.isNotEmpty &&
            !aLower.contains(expectedLower) &&
            !expectedLower.contains(aLower)) {
          continue;
        }
        final norm = '$aLower|$tLower';
        if (seen.add(norm)) {
          out.add('TITLE:$artist - $track');
          if (out.length >= limit) break;
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Resolves musically similar artists via Deezer's zero-auth public API.
  static Future<List<String>> findRelatedArtists(
    String artist, {
    int limit = 6,
    http.Client? client,
  }) async {
    final clean = artist.trim();
    if (clean.length < 2) return const [];
    final cacheKey = clean.toLowerCase();
    final cached = _relatedArtistsCache[cacheKey];
    if (cached != null) return cached.take(limit).toList();

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final searchUri = Uri.https('api.deezer.com', '/search/artist', {
        'q': clean,
        'limit': '3',
      });
      final searchRes = await httpClient
          .get(
            searchUri,
            headers: {'User-Agent': ImportService.browserUserAgent},
          )
          .timeout(const Duration(seconds: 5));
      if (searchRes.statusCode != 200) return const [];
      final decoded = jsonDecode(searchRes.body);
      final data = (decoded is Map ? decoded['data'] : null) as List?;
      if (data == null || data.isEmpty) return const [];
      final artistId = (data.first as Map)['id']?.toString();
      if (artistId == null || artistId.isEmpty) return const [];

      final fetchLimit = limit < 6 ? 6 : limit;
      final relUri = Uri.https('api.deezer.com', '/artist/$artistId/related', {
        'limit': '$fetchLimit',
      });
      final relRes = await httpClient
          .get(relUri, headers: {'User-Agent': ImportService.browserUserAgent})
          .timeout(const Duration(seconds: 5));
      if (relRes.statusCode != 200) return const [];

      final related = parseDeezerRelatedArtists(relRes.body, limit: fetchLimit);
      if (related.isNotEmpty) {
        _relatedArtistsCache[cacheKey] = related;
        if (_relatedArtistsCache.length > 120) {
          _relatedArtistsCache.remove(_relatedArtistsCache.keys.first);
        }
      }
      return related.take(limit).toList();
    } catch (_) {
      return const [];
    } finally {
      if (ownClient) httpClient.close();
    }
  }

  /// Fetches clean studio songs for an artist via Apple iTunes Search API.
  static Future<List<String>> fetchTopSongsForArtist(
    String artist, {
    int limit = 3,
    http.Client? client,
  }) async {
    final clean = artist.trim();
    if (clean.length < 2) return const [];
    final cacheKey = clean.toLowerCase();
    final cached = _artistTopTracksCache[cacheKey];
    if (cached != null) return cached.take(limit).toList();

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final uri = Uri.https('itunes.apple.com', '/search', {
        'term': clean,
        'media': 'music',
        'entity': 'song',
        'limit': '10',
      });
      final res = await httpClient
          .get(uri, headers: {'User-Agent': ImportService.browserUserAgent})
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return const [];
      final songs = parseItunesSongsForArtist(res.body, clean, limit: 6);
      if (songs.isNotEmpty) {
        _artistTopTracksCache[cacheKey] = songs;
        if (_artistTopTracksCache.length > 160) {
          _artistTopTracksCache.remove(_artistTopTracksCache.keys.first);
        }
      }
      return songs.take(limit).toList();
    } catch (_) {
      return const [];
    } finally {
      if (ownClient) httpClient.close();
    }
  }

  /// Multi-source similar track discovery:
  /// Deezer Related Artists -> iTunes clean studio songs -> YouTube Radio fallback.
  static Future<List<String>> discoverSimilarTracks(
    String seedQuery, {
    int limit = 10,
    http.Client? client,
  }) async {
    final cleanSeed = seedQuery
        .replaceAll(
          RegExp(
            r'\b(similar songs|best songs|top songs|playlist songs)\b',
            caseSensitive: false,
          ),
          '',
        )
        .trim();

    final out = <String>[];
    final seen = <String>{};
    void addAllUnique(Iterable<String> items) {
      for (final item in items) {
        final k = artCacheKeyForQuery(item);
        if (k.isNotEmpty && seen.add(k)) {
          out.add(item);
        }
      }
    }

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      // 1. Try Deezer Related Artist graph -> iTunes official songs
      final primarySeed = primaryArtistName(cleanSeed);
      if (primarySeed.isNotEmpty && primarySeed.split(' ').length <= 4) {
        final related = await findRelatedArtists(
          primarySeed,
          limit: 4,
          client: httpClient,
        );
        if (related.isNotEmpty) {
          final batches = await Future.wait(
            related.map(
              (a) => fetchTopSongsForArtist(a, limit: 3, client: httpClient),
            ),
          );
          // Interleave 1 song from each related artist for maximum variety
          for (int round = 0; round < 3 && out.length < limit; round++) {
            for (final batch in batches) {
              if (round < batch.length) {
                addAllUnique([batch[round]]);
                if (out.length >= limit) break;
              }
            }
          }
        }
      }

      // 2. Complement or fall back via YouTube Radio when needed
      if (out.length < limit) {
        try {
          final videos = await YouTubeService.searchRadio(
            seedQuery,
            limit: limit,
          ).timeout(const Duration(seconds: 7));
          addAllUnique(videos.map(formatVideoTitleEntry));
        } catch (_) {}
      }
      return out.take(limit).toList();
    } finally {
      if (ownClient) httpClient.close();
    }
  }

  /// Blends related artists across up to 3 distinct seed artists in parallel
  /// so DJ discovery sets explore a rich musical neighborhood instead of a single seed.
  static Future<List<String>> discoverMultiSeedTracks(
    List<String> seedArtists, {
    int limit = 12,
    http.Client? client,
  }) async {
    final cleanSeeds = <String>[];
    final seedKeys = <String>{};
    for (final raw in seedArtists) {
      final primary = primaryArtistName(raw);
      if (primary.length >= 2 &&
          primary.split(' ').length <= 4 &&
          seedKeys.add(primary.toLowerCase())) {
        cleanSeeds.add(primary);
        if (cleanSeeds.length >= 3) break;
      }
    }
    if (cleanSeeds.isEmpty) return const [];

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final relatedLists = await Future.wait(
        cleanSeeds.map(
          (s) => findRelatedArtists(s, limit: 3, client: httpClient),
        ),
      );

      // Interleave related artists across seeds and exclude seed artists themselves
      final relatedPool = <String>[];
      final seenRelated = <String>{...seedKeys};
      for (int round = 0; round < 3 && relatedPool.length < 6; round++) {
        for (final rel in relatedLists) {
          if (round < rel.length) {
            final name = rel[round];
            if (seenRelated.add(name.toLowerCase())) {
              relatedPool.add(name);
              if (relatedPool.length >= 6) break;
            }
          }
        }
      }
      if (relatedPool.isEmpty) {
        return await discoverSimilarTracks(
          '${cleanSeeds.first} similar songs',
          limit: limit,
          client: httpClient,
        );
      }

      final batches = await Future.wait(
        relatedPool.map(
          (artist) =>
              fetchTopSongsForArtist(artist, limit: 3, client: httpClient),
        ),
      );

      final out = <String>[];
      final seen = <String>{};
      for (int round = 0; round < 3 && out.length < limit; round++) {
        for (final batch in batches) {
          if (round < batch.length) {
            final item = batch[round];
            final k = artCacheKeyForQuery(item);
            if (k.isNotEmpty && seen.add(k)) {
              out.add(item);
              if (out.length >= limit) break;
            }
          }
        }
      }
      return out;
    } catch (_) {
      return const [];
    } finally {
      if (ownClient) httpClient.close();
    }
  }
}
