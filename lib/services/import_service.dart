import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'youtube_service.dart';

class ImportedTrack {
  final String title;
  final String artist;
  final int? durationMs;

  const ImportedTrack({
    required this.title,
    required this.artist,
    this.durationMs,
  });

  String get displayQuery {
    final a = artist.trim();
    final t = title.trim();
    if (a.isEmpty) return t;
    if (t.toLowerCase().startsWith(a.toLowerCase())) return t;
    return '$a - $t';
  }

  String get titleEntry => 'TITLE:$displayQuery';

  Duration? get duration => durationMs != null && durationMs! > 0
      ? Duration(milliseconds: durationMs!)
      : null;
}

class ImportBatchResult {
  final String suggestedName;
  final List<ImportedTrack> tracks;
  final String? sourceUrl;
  final String sourceLabel;

  const ImportBatchResult({
    required this.suggestedName,
    required this.tracks,
    required this.sourceLabel,
    this.sourceUrl,
  });
}

class ImportService {
  static const browserUserAgent =
      'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  static const _spotifyHosts = {'open.spotify.com', 'spotify.link', 'spoti.fi'};

  static const _youtubeHosts = {
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
  };

  static const _madeForYouMessage =
      'Spotify "Made For You" playlists are private to your account. '
      'Select all songs in Spotify (Ctrl+A), right-click -> Add to playlist -> Create playlist, '
      'set it Public, and paste that new link.';

  static Uri? _parseHttpsUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) return null;
    if (uri.scheme.toLowerCase() != 'https') return null;
    return uri;
  }

  static bool isSpotifyUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.toLowerCase().startsWith('spotify:')) {
      return parseSpotifyReference(trimmed) != null;
    }
    final uri = _parseHttpsUri(trimmed);
    if (uri == null) return false;
    return _spotifyHosts.contains(uri.host.toLowerCase());
  }

  static bool isYouTubePlaylistUrl(String raw) {
    final uri = _parseHttpsUri(raw);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    if (!_youtubeHosts.contains(host)) return false;
    final listId = uri.queryParameters['list']?.trim() ?? '';
    return listId.isNotEmpty;
  }

  /// Strict validation used before persisting synced `playlistSourceUrls`
  /// from LAN peers or JSON snapshots (prevents stored SSRF).
  static bool isSafeCanonicalSourceUrl(String raw) {
    final uri = _parseHttpsUri(raw);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    if (host == 'open.spotify.com') {
      return parseSpotifyReference(raw) != null;
    }
    return isYouTubePlaylistUrl(raw);
  }

  /// Imports tracks from a Spotify (playlist/album/track) or YouTube playlist URL.
  static Future<ImportBatchResult> importFromUrl(String rawUrl) async {
    final url = rawUrl.trim();
    if (url.isEmpty) {
      throw const FormatException('Paste a Spotify or YouTube playlist URL.');
    }
    if (isSpotifyUrl(url)) {
      return importSpotifyUrl(url);
    }
    if (isYouTubePlaylistUrl(url)) {
      return importYouTubePlaylistUrl(url);
    }
    throw const FormatException(
      'Unsupported link. Paste an https:// Spotify playlist/album/track URL or YouTube playlist URL.',
    );
  }

  /// Extracts canonical `(type, id)` from a Spotify HTTPS URL or `spotify:` URI.
  static (String type, String id)? parseSpotifyReference(String raw) {
    final trimmed = raw.trim();
    final uriMatch = RegExp(r'^spotify:(playlist|album|track):([a-zA-Z0-9]+)$')
        .firstMatch(trimmed);
    if (uriMatch != null) {
      return (uriMatch.group(1)!, uriMatch.group(2)!);
    }
    final uri = _parseHttpsUri(trimmed);
    if (uri == null || uri.host.toLowerCase() != 'open.spotify.com') {
      return null;
    }
    final pathMatch = RegExp(
      r'^/(?:intl-[a-z0-9-]+/)?(?:embed/)?(playlist|album|track)/([a-zA-Z0-9]+)(?:/|$)',
    ).firstMatch(uri.path);
    if (pathMatch != null) {
      return (pathMatch.group(1)!, pathMatch.group(2)!);
    }
    return null;
  }

  /// Safely resolves `spotify.link` / `spoti.fi` redirects hop-by-hop while
  /// enforcing HTTPS and an allowlisted Spotify host on every hop.
  static Future<String> _resolveSpotifyShortLink(Uri initialUri) async {
    final client = http.Client();
    Uri current = initialUri;
    try {
      for (int hop = 0; hop < 5; hop++) {
        if (current.scheme.toLowerCase() != 'https' ||
            !_spotifyHosts.contains(current.host.toLowerCase())) {
          throw Exception('Blocked redirect to non-Spotify host.');
        }
        if (current.host.toLowerCase() == 'open.spotify.com') {
          return current.toString();
        }
        final req = http.Request('GET', current)
          ..followRedirects = false
          ..headers['User-Agent'] = browserUserAgent;
        final res = await client.send(req).timeout(const Duration(seconds: 10));
        await res.stream.drain<void>().catchError((_) {});
        if (res.statusCode < 300 || res.statusCode >= 400) break;
        final loc = res.headers['location'];
        if (loc == null || loc.isEmpty) break;
        try {
          current = current.resolve(loc);
        } on FormatException {
          throw Exception('Invalid redirect URL.');
        }
      }
      return current.toString();
    } finally {
      client.close();
    }
  }

  static Future<ImportBatchResult> importSpotifyUrl(String rawUrl) async {
    var resolvedUrl = rawUrl.trim();

    if (!resolvedUrl.toLowerCase().startsWith('spotify:')) {
      final initialUri = _parseHttpsUri(resolvedUrl);
      if (initialUri == null ||
          !_spotifyHosts.contains(initialUri.host.toLowerCase())) {
        throw const FormatException(
          'Paste a valid https://open.spotify.com/ or spotify.link URL.',
        );
      }
      if (initialUri.host.toLowerCase() == 'spotify.link' ||
          initialUri.host.toLowerCase() == 'spoti.fi') {
        resolvedUrl = await _resolveSpotifyShortLink(initialUri);
      }
    }

    final parsed = parseSpotifyReference(resolvedUrl);
    if (parsed == null) {
      throw const FormatException(
        'Could not find a Spotify playlist, album, or track ID in that link.',
      );
    }

    final (type, id) = parsed;
    final isPersonalizedSpotify =
        type == 'playlist' &&
        (id.startsWith('37i9dQZF1F') || id.startsWith('37i9dQZF1E'));
    final canonicalUrl = 'https://open.spotify.com/$type/$id';
    final embedUri = Uri.parse('https://open.spotify.com/embed/$type/$id');

    final client = http.Client();
    late final http.Response res;
    try {
      final req = http.Request('GET', embedUri)
        ..followRedirects = false
        ..headers['User-Agent'] = browserUserAgent;
      final streamed = await client
          .send(req)
          .timeout(const Duration(seconds: 15));
      res = await http.Response.fromStream(streamed);
    } finally {
      client.close();
    }

    if (res.statusCode != 200) {
      if (isPersonalizedSpotify) {
        throw Exception(_madeForYouMessage);
      }
      throw Exception(
        'Spotify returned HTTP ${res.statusCode}. Make sure the playlist is set to Public.',
      );
    }

    final match = RegExp(
      r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>',
      dotAll: true,
    ).firstMatch(res.body);

    if (match == null) {
      throw Exception(
        'Could not read tracks from Spotify page. Ensure the playlist is public, or use Exportify CSV.',
      );
    }

    final jsonMap = jsonDecode(match.group(1)!) as Map<String, dynamic>;
    final entity =
        ((((jsonMap['props'] as Map?)?['pageProps'] as Map?)?['state']
                    as Map?)?['data']
                as Map?)?['entity']
            as Map?;

    if (entity == null ||
        (type != 'track' &&
            (entity['trackList'] as List? ?? const []).isEmpty)) {
      if (isPersonalizedSpotify) {
        throw Exception(_madeForYouMessage);
      }
      throw Exception(
        'Playlist data unavailable. Make sure the playlist is public, or use the CSV / List tab.',
      );
    }

    final rawName = (entity['name'] ?? entity['title'] ?? 'Imported Playlist')
        .toString()
        .trim();
    final tracks = <ImportedTrack>[];

    if (type == 'track') {
      final artistsList = (entity['artists'] as List? ?? const [])
          .whereType<Map>()
          .map((a) => (a['name'] ?? '').toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final durationMs = (entity['duration'] as num?)?.toInt();
      tracks.add(
        ImportedTrack(
          title: rawName,
          artist: artistsList.join(', '),
          durationMs: durationMs,
        ),
      );
    } else {
      final trackList = entity['trackList'] as List? ?? const [];
      for (final item in trackList) {
        if (item is! Map) continue;
        final title = (item['title'] ?? '').toString().trim();
        if (title.isEmpty) continue;
        final subtitle = (item['subtitle'] ?? '')
            .toString()
            .replaceAll('\u00A0', ' ')
            .replaceAll(RegExp(r'\s{2,}'), ' ')
            .trim();
        final durationMs = (item['duration'] as num?)?.toInt();
        tracks.add(
          ImportedTrack(title: title, artist: subtitle, durationMs: durationMs),
        );
      }
    }

    if (tracks.isEmpty) {
      throw Exception(
        'No tracks found. If this playlist is private, export it with Exportify CSV and import in the CSV tab.',
      );
    }

    return ImportBatchResult(
      suggestedName: rawName.isEmpty ? 'Imported Playlist' : rawName,
      tracks: tracks,
      sourceUrl: type == 'playlist' || type == 'album' ? canonicalUrl : null,
      sourceLabel: 'Public $type',
    );
  }

  static Future<ImportBatchResult> importYouTubePlaylistUrl(
    String rawUrl,
  ) async {
    if (!isYouTubePlaylistUrl(rawUrl)) {
      throw const FormatException(
        'Paste a valid https:// YouTube playlist URL.',
      );
    }
    final yt = YoutubeExplode(
      httpClient: YoutubeHttpClient(CustomHttpClient()),
    );
    try {
      final playlist = await yt.playlists
          .get(rawUrl.trim())
          .timeout(const Duration(seconds: 15));
      final tracks = <ImportedTrack>[];
      await for (final video
          in yt.playlists
              .getVideos(playlist.id)
              .timeout(const Duration(seconds: 15))) {
        if (video.isLive) continue;
        if (video.duration != null && video.duration!.inMinutes >= 20) continue;
        tracks.add(
          ImportedTrack(
            title: cleanDisplayTitle(video.title),
            artist: video.author,
            durationMs: video.duration?.inMilliseconds,
          ),
        );
        if (tracks.length >= 300) break;
      }

      if (tracks.isEmpty) {
        throw Exception('No music tracks found in that YouTube playlist.');
      }

      return ImportBatchResult(
        suggestedName: playlist.title.trim().isEmpty
            ? 'YouTube Playlist'
            : playlist.title.trim(),
        tracks: tracks,
        sourceUrl: 'https://www.youtube.com/playlist?list=${playlist.id.value}',
        sourceLabel: 'YouTube playlist',
      );
    } finally {
      yt.close();
    }
  }

  /// Parses Exportify / TuneMyMusic / Soundiiz RFC 4180 CSV (including quoted
  /// multi-line fields) OR plain `"Artist - Song"` text lines.
  static List<ImportedTrack> parseCsvOrText(String raw) {
    final normalized = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceFirst('\uFEFF', '')
        .trim();
    if (normalized.isEmpty) return [];

    final rows = _parseCsvRows(normalized);
    if (rows.isEmpty) return [];

    final firstCols = rows.first.map((c) => c.toLowerCase().trim()).toList();
    final trackCol = firstCols.indexWhere(
      (c) =>
          c == 'track name' ||
          c == 'track' ||
          c == 'title' ||
          c == 'song' ||
          c == 'song name' ||
          c == 'name',
    );
    final artistCol = firstCols.indexWhere(
      (c) =>
          c == 'artist name(s)' ||
          c == 'artist name' ||
          c == 'artist' ||
          c == 'artists',
    );
    final durCol = firstCols.indexWhere(
      (c) => c == 'duration (ms)' || c == 'duration_ms' || c == 'duration',
    );

    if (trackCol != -1 && firstCols.length >= 2) {
      final result = <ImportedTrack>[];
      final seen = <String>{};
      for (int i = 1; i < rows.length; i++) {
        final cols = rows[i];
        if (trackCol >= cols.length) continue;
        final title = cols[trackCol].replaceAll('\n', ' ').trim();
        if (title.isEmpty) continue;
        var artist = (artistCol != -1 && artistCol < cols.length)
            ? cols[artistCol].replaceAll('\n', ' ').trim()
            : '';
        artist = artist.replaceAll(RegExp(r'\s*;\s*'), ', ');
        int? durationMs;
        if (durCol != -1 && durCol < cols.length) {
          durationMs = int.tryParse(cols[durCol].trim());
        }
        final track = ImportedTrack(
          title: title,
          artist: artist,
          durationMs: durationMs,
        );
        final key = track.displayQuery.toLowerCase();
        if (seen.add(key)) result.add(track);
      }
      return result;
    }

    // Fallback: plain text lines ("Artist - Song" or "Song")
    final lines = normalized
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty);
    final result = <ImportedTrack>[];
    final seen = <String>{};
    for (var line in lines) {
      line = line.replaceFirst(RegExp(r'^\d+[\.\)\-]\s+'), '').trim();
      if (line.isEmpty) continue;

      String artist = '';
      String title = line;
      if (line.contains(' - ')) {
        final parts = line.split(' - ');
        artist = parts.first.trim();
        title = parts.sublist(1).join(' - ').trim();
      }
      if (title.isEmpty) continue;
      final track = ImportedTrack(title: title, artist: artist);
      final key = track.displayQuery.toLowerCase();
      if (seen.add(key)) result.add(track);
    }
    return result;
  }

  /// Single-pass quote-aware RFC 4180 CSV parser.
  static List<List<String>> _parseCsvRows(String input) {
    final rows = <List<String>>[];
    var row = <String>[];
    final buf = StringBuffer();
    bool inQuotes = false;

    for (int i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < input.length && input[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        row.add(buf.toString());
        buf.clear();
      } else if (ch == '\n' && !inQuotes) {
        row.add(buf.toString());
        buf.clear();
        if (row.any((c) => c.trim().isNotEmpty)) {
          rows.add(row);
        }
        row = <String>[];
      } else {
        buf.write(ch);
      }
    }
    row.add(buf.toString());
    if (row.any((c) => c.trim().isNotEmpty)) {
      rows.add(row);
    }
    return rows;
  }
}
