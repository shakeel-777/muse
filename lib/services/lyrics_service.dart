import 'dart:convert';

import 'package:http/http.dart' as http;

import 'youtube_service.dart';

class LrcLine {
  final int timeMs;
  final String text;
  const LrcLine(this.timeMs, this.text);
}

class LyricsResult {
  final List<LrcLine> synced;
  final String plain;
  final String? error;

  const LyricsResult({this.synced = const [], this.plain = '', this.error});

  bool get hasSynced => synced.isNotEmpty;
  bool get hasPlain => plain.isNotEmpty;
}

class LyricsService {
  static const int _maxCacheEntries = 32;
  static final Map<String, LyricsResult> _cache = {};

  /// Parses LRC timestamps including multi-timestamp chorus lines like
  /// `[00:10.00][01:10.00]Line text`.
  static List<LrcLine> parseLrc(String lrc) {
    final result = <LrcLine>[];
    final tagPattern = RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\]');
    for (final line in lrc.split('\n')) {
      final matches = tagPattern.allMatches(line).toList();
      if (matches.isEmpty) continue;
      final text = line.replaceAll(tagPattern, '').trim();
      for (final m in matches) {
        final mins = int.parse(m.group(1)!);
        final secs = double.parse(m.group(2)!);
        final ms = (mins * 60 * 1000 + secs * 1000).toInt();
        result.add(LrcLine(ms, text));
      }
    }
    result.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return result;
  }

  static void _putCache(String key, LyricsResult value) {
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = value;
  }

  static LyricsResult? peekCache(String title) {
    final cacheKey = title.trim().toLowerCase();
    if (cacheKey.isEmpty) return null;
    return _cache[cacheKey];
  }

  static Future<LyricsResult> fetchLyrics(
    String title, {
    http.Client? client,
  }) async {
    final cacheKey = title.trim().toLowerCase();
    if (cacheKey.isEmpty) return const LyricsResult();
    final cached = _cache[cacheKey];
    if (cached != null) return cached;

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    bool sawTransientError = false;
    try {
      final parsed = splitTrackArtistTitle('TITLE:$title');
      final song = cleanDisplayTitle(parsed.title);
      if (song.isEmpty) return const LyricsResult();
      final primaryArtist = parsed.artist.split(',').first.trim();

      if (primaryArtist.isNotEmpty) {
        final lrcUri = Uri.https('lrclib.net', '/api/get', {
          'artist_name': primaryArtist,
          'track_name': song,
        });
        final lrcRes = await httpClient
            .get(lrcUri, headers: {'User-Agent': 'MuseApp/2.0'})
            .timeout(const Duration(seconds: 8));

        if (lrcRes.statusCode == 200) {
          final data = jsonDecode(lrcRes.body) as Map<String, dynamic>;
          final syncedLyrics = data['syncedLyrics']?.toString() ?? '';
          final plainLyrics = data['plainLyrics']?.toString() ?? '';
          if (syncedLyrics.isNotEmpty) {
            final r = LyricsResult(synced: parseLrc(syncedLyrics));
            _putCache(cacheKey, r);
            return r;
          }
          if (plainLyrics.isNotEmpty) {
            final r = LyricsResult(plain: plainLyrics.trim());
            _putCache(cacheKey, r);
            return r;
          }
        } else if (lrcRes.statusCode == 429 || lrcRes.statusCode >= 500) {
          sawTransientError = true;
        }
      }

      // Fallback 1: LRCLIB search endpoint catches multi-artist / deluxe titles
      final searchUri = Uri.https('lrclib.net', '/api/search', {
        'q': primaryArtist.isNotEmpty ? '$primaryArtist $song' : song,
      });
      final searchRes = await httpClient
          .get(searchUri, headers: {'User-Agent': 'MuseApp/2.0'})
          .timeout(const Duration(seconds: 8));
      if (searchRes.statusCode == 200) {
        final list = jsonDecode(searchRes.body);
        if (list is List && list.isNotEmpty && list.first is Map) {
          final first = list.first as Map;
          final syncedLyrics = first['syncedLyrics']?.toString() ?? '';
          final plainLyrics = first['plainLyrics']?.toString() ?? '';
          if (syncedLyrics.isNotEmpty) {
            final r = LyricsResult(synced: parseLrc(syncedLyrics));
            _putCache(cacheKey, r);
            return r;
          }
          if (plainLyrics.isNotEmpty) {
            final r = LyricsResult(plain: plainLyrics.trim());
            _putCache(cacheKey, r);
            return r;
          }
        }
      } else if (searchRes.statusCode == 429 || searchRes.statusCode >= 500) {
        sawTransientError = true;
      }

      // Fallback 2: lyrics.ovh plain lyrics
      if (primaryArtist.isNotEmpty) {
        final ovhUri = Uri.parse(
          'https://api.lyrics.ovh/v1/${Uri.encodeComponent(primaryArtist)}/${Uri.encodeComponent(song)}',
        );
        final ovhRes = await httpClient
            .get(ovhUri)
            .timeout(const Duration(seconds: 6));
        if (ovhRes.statusCode == 200) {
          final data = jsonDecode(ovhRes.body) as Map<String, dynamic>;
          final lyrics = data['lyrics']?.toString().trim() ?? '';
          if (lyrics.isNotEmpty) {
            final r = LyricsResult(plain: lyrics);
            _putCache(cacheKey, r);
            return r;
          }
        } else if (ovhRes.statusCode == 429 || ovhRes.statusCode >= 500) {
          sawTransientError = true;
        }
      }

      const empty = LyricsResult();
      if (!sawTransientError) {
        _putCache(cacheKey, empty);
      }
      return empty;
    } catch (_) {
      return const LyricsResult(
        error:
            'Could not reach lyrics servers. Check your connection and retry.',
      );
    } finally {
      if (ownClient) httpClient.close();
    }
  }
}
