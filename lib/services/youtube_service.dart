import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

final RegExp _unsafeFilenameRe = RegExp(r'[^\p{L}\p{N} \-]', unicode: true);
final RegExp _multiSpaceRe = RegExp(r'\s{2,}');
final RegExp _parenRe = RegExp(r'\(.*?\)');
final RegExp _bracketRe = RegExp(r'\[.*?\]');
final RegExp _officialVideoRe = RegExp(r'official video', caseSensitive: false);
final RegExp _officialAudioRe = RegExp(r'official audio', caseSensitive: false);
final RegExp _musicVideoRe = RegExp(r'music video', caseSensitive: false);
final RegExp _audioExtRe = RegExp(
  r'\.(m4a|mp3|webm|ogg|aac|flac|wav|opus)$',
  caseSensitive: false,
);
final RegExp _nonAlphaNumRe = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _artistSplitRe = RegExp(
  r',|&|\bfeat\.?\b|\bft\.?\b',
  caseSensitive: false,
);
final RegExp _edgeUnderscoreRe = RegExp(r'^_+|_+$');

final Map<String, ({String title, String artist})> _splitTrackMemo = {};
final Map<String, String> _normKeyMemo = {};
final Map<String, String> _artKeyMemo = {};

String sanitizeSongTitle(String title, String fallbackId) {
  var clean = title
      .replaceAll(_unsafeFilenameRe, '')
      .replaceAll(_multiSpaceRe, ' ')
      .trim();
  if (clean.length > 100) {
    clean = clean.substring(0, 100).trim();
  }
  return clean.isEmpty ? fallbackId : clean;
}

String cleanDisplayTitle(String raw) {
  var name = raw.replaceAll(_parenRe, '').replaceAll(_bracketRe, '').trim();
  name = name
      .replaceAll(_officialVideoRe, '')
      .replaceAll(_officialAudioRe, '')
      .replaceAll(_musicVideoRe, '')
      .replaceAll(_multiSpaceRe, ' ')
      .trim();
  return name.isEmpty ? raw.trim() : name;
}

const Set<String> supportedAudioExtensions = {
  'm4a',
  'mp3',
  'webm',
  'ogg',
  'aac',
  'flac',
  'wav',
  'opus',
};

String coverArtPathFor(String audioPath) {
  return audioPath.replaceAll(_audioExtRe, '.jpg');
}

String songDisplayName(String audioPath) {
  if (audioPath.startsWith('TITLE:')) {
    return audioPath.substring(6).trim();
  }
  final normalized = audioPath.replaceAll('\\', '/');
  return normalized.split('/').last.replaceAll(_audioExtRe, '');
}

/// Splits "Artist - Track Title" into crisp 2-line display fields (memoized).
({String title, String artist}) splitTrackArtistTitle(String raw) {
  final cached = _splitTrackMemo[raw];
  if (cached != null) return cached;
  final display = cleanDisplayTitle(songDisplayName(raw));
  final sep = display.indexOf(' - ');
  final ({String title, String artist}) res;
  if (sep > 0 && sep + 3 < display.length) {
    final artist = display.substring(0, sep).trim();
    final title = display.substring(sep + 3).trim();
    if (artist.isNotEmpty && title.isNotEmpty) {
      res = (title: title, artist: artist);
    } else {
      res = (
        title: display.isEmpty ? songDisplayName(raw) : display,
        artist: '',
      );
    }
  } else {
    res = (title: display.isEmpty ? songDisplayName(raw) : display, artist: '');
  }
  if (_splitTrackMemo.length > 1000) _splitTrackMemo.clear();
  _splitTrackMemo[raw] = res;
  return res;
}

/// Unicode-safe track identity normalizer preserving Latin, CJK, Hindi,
/// Arabic, Cyrillic, and all other scripts so non-Latin tracks never collide.
String normalizeTrackKey(String raw) {
  final cached = _normKeyMemo[raw];
  if (cached != null) return cached;
  final source = raw.startsWith('TITLE:')
      ? raw.substring(6)
      : songDisplayName(raw);
  final res = cleanDisplayTitle(source)
      .toLowerCase()
      .replaceAll(_nonAlphaNumRe, ' ')
      .trim();
  if (_normKeyMemo.length > 1000) _normKeyMemo.clear();
  _normKeyMemo[raw] = res;
  return res;
}

/// Extracts the normalized primary artist name from a track path or `TITLE:` entry.
String primaryArtistKey(String entry) {
  final parsed = splitTrackArtistTitle(entry);
  if (parsed.artist.isEmpty) return '';
  return parsed.artist.split(_artistSplitRe).first.trim().toLowerCase();
}

/// Canonical `TITLE:Artist - Track` formatter for streamed [Video] items.
String formatVideoTitleEntry(Video video) {
  final clean = cleanDisplayTitle(video.title);
  final author = video.author.trim();
  if (clean.contains(' - ') || author.isEmpty) {
    return 'TITLE:$clean';
  }
  return 'TITLE:$author - $clean';
}

/// Constant-time string comparison (padded over max length to avoid length timing leaks).
bool constantTimeEquals(String a, String b) {
  final ab = utf8.encode(a);
  final bb = utf8.encode(b);
  int diff = ab.length ^ bb.length;
  final maxLen = math.max(ab.length, bb.length);
  for (int i = 0; i < maxLen; i++) {
    final ca = i < ab.length ? ab[i] : 0;
    final cb = i < bb.length ? bb[i] : 0;
    diff |= ca ^ cb;
  }
  return diff == 0;
}

String artCacheKeyForQuery(String raw) {
  final cached = _artKeyMemo[raw];
  if (cached != null) return cached;
  final source = cleanDisplayTitle(
    raw.startsWith('TITLE:') ? raw.substring(6) : songDisplayName(raw),
  ).toLowerCase();
  var clean = source
      .replaceAll(_nonAlphaNumRe, '_')
      .replaceAll(_edgeUnderscoreRe, '');
  if (clean.length > 96) {
    final hash = source.codeUnits
        .fold<int>(0, (acc, c) => (acc * 31 + c) & 0x7fffffff)
        .toRadixString(36);
    clean = '${clean.substring(0, 84)}_$hash';
  }
  if (_artKeyMemo.length > 1000) _artKeyMemo.clear();
  _artKeyMemo[raw] = clean;
  return clean;
}

String? _resolveHomeDirectory() {
  final env = Platform.environment;
  final home = env['HOME'] ?? env['USERPROFILE'];
  if (home != null && home.trim().isNotEmpty) return home.trim();
  return null;
}

Future<String> getArtCacheDir() async {
  String base;
  if (Platform.isAndroid || Platform.isIOS) {
    base = (await getApplicationDocumentsDirectory()).path;
  } else {
    try {
      base = (await getApplicationSupportDirectory()).path;
    } catch (_) {
      final home = _resolveHomeDirectory();
      base = home != null
          ? '$home${Platform.pathSeparator}.cache${Platform.pathSeparator}muse'
          : (await getTemporaryDirectory()).path;
    }
  }
  final dir = Directory('$base${Platform.pathSeparator}art_cache');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir.path;
}

const int _maxThumbBytes = 5 * 1024 * 1024;

Future<List<int>?> _downloadThumbnailBytes(Video video) async {
  final urls = [
    video.thumbnails.highResUrl,
    video.thumbnails.mediumResUrl,
    video.thumbnails.lowResUrl,
  ];
  final client = http.Client();
  try {
    for (final url in urls) {
      try {
        final uri = Uri.tryParse(url);
        if (uri == null || uri.scheme != 'https') continue;
        final res = await client.get(uri).timeout(const Duration(seconds: 8));
        if (res.statusCode == 200 &&
            res.bodyBytes.length > 256 &&
            res.bodyBytes.length <= _maxThumbBytes) {
          return res.bodyBytes;
        }
      } catch (_) {}
    }
    return null;
  } finally {
    client.close();
  }
}

/// Returns true when [entry] points into Muse's temporary stream cache directory
/// on any platform (POSIX or Windows).
bool isTempStreamCachePath(String entry) {
  final normalized = entry.replaceAll('\\', '/').toLowerCase();
  return normalized.contains('/muse_stream_cache/') ||
      normalized.startsWith('/tmp/cache/');
}

/// Cross-platform atomic file replacement.
/// On POSIX systems `rename` atomically replaces an existing destination; on
/// Windows `File.rename` fails if the destination exists, so we fall back to
/// deleting the existing target before renaming.
Future<void> safeReplaceFile(File sourcePart, String destinationPath) async {
  if (!Platform.isWindows) {
    await sourcePart.rename(destinationPath);
    return;
  }
  try {
    await sourcePart.rename(destinationPath);
  } on FileSystemException {
    final dest = File(destinationPath);
    if (await dest.exists()) {
      await dest.delete();
    }
    await sourcePart.rename(destinationPath);
  }
}

Future<void> _atomicWriteBytes(String outPath, List<int> bytes) async {
  final part = File('$outPath.${DateTime.now().microsecondsSinceEpoch}.part');
  try {
    await part.writeAsBytes(bytes);
    await safeReplaceFile(part, outPath);
  } catch (_) {
    try {
      if (await part.exists()) await part.delete();
    } catch (_) {}
  }
}

Future<String?> cacheThumbnailForQuery(
  String cacheDir,
  String query,
  Video video,
) async {
  final key = artCacheKeyForQuery(query);
  if (key.isEmpty) return null;
  final outPath = '$cacheDir${Platform.pathSeparator}$key.jpg';
  final file = File(outPath);
  if (file.existsSync() && file.lengthSync() > 0) return outPath;
  final bytes = await _downloadThumbnailBytes(video);
  if (bytes == null) return null;
  await _atomicWriteBytes(outPath, bytes);
  return file.existsSync() ? outPath : null;
}

String formatDuration(Duration d) {
  if (d.inSeconds <= 0) return '0:00';
  final hours = d.inHours;
  final mins = d.inMinutes.remainder(60);
  final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${mins.toString().padLeft(2, '0')}:$secs';
  }
  return '$mins:$secs';
}

String formatTotalDuration(Duration total) {
  if (total.inMinutes <= 0) return '';
  final hrs = total.inHours;
  final mins = total.inMinutes.remainder(60);
  if (hrs > 0) return '$hrs hr $mins min';
  return '$mins min';
}

/// Mobile client configuration for resolving audio manifests.
YoutubeApiClient createVisionOsClient() {
  return YoutubeApiClient({
    'context': {
      'client': {
        'clientName': 'VISIONOS',
        'clientVersion': '1.02',
        'deviceMake': 'Apple',
        'deviceModel': 'RealityDevice17,1',
        'osName': 'visionOS',
        'osVersion': '26.5.23O471',
        'userAgent':
            'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
            '(KHTML, like Gecko) Version/26.0 Safari/605.1.15',
        'hl': 'en',
        'timeZone': 'UTC',
        'utcOffsetMinutes': 0,
      },
    },
  }, 'https://www.youtube.com/youtubei/v1/player?prettyPrint=false');
}

class CustomHttpClient extends http.BaseClient {
  final http.Client _inner = http.Client();

  static bool _hasHeaderIgnoreCase(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final key in headers.keys) {
      if (key.toLowerCase() == target) return true;
    }
    return false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    // Preserve client-specific Innertube User-Agents (visionOS/androidVr/tv/ios)
    // regardless of header casing and only apply a default browser UA when absent.
    if (!_hasHeaderIgnoreCase(request.headers, 'user-agent')) {
      request.headers['User-Agent'] =
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36';
    }
    if (!_hasHeaderIgnoreCase(request.headers, 'accept-language')) {
      request.headers['Accept-Language'] = 'en-US,en;q=0.9';
    }
    return _inner.send(request);
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}

Future<String> getMusicDir() async {
  if (Platform.isAndroid || Platform.isIOS) {
    final dir = await getApplicationDocumentsDirectory();
    final music = Directory('${dir.path}${Platform.pathSeparator}Music');
    if (!await music.exists()) await music.create(recursive: true);
    return music.path;
  }
  final home = _resolveHomeDirectory();
  final base = home ?? (await getApplicationDocumentsDirectory()).path;
  final music = Directory('$base${Platform.pathSeparator}Music');
  if (!await music.exists()) await music.create(recursive: true);
  return music.path;
}

bool _ytDlpResolvedOnce = false;
String? _cachedYtDlpPath;

Future<String?> resolveYtDlpExecutable() async {
  if (_ytDlpResolvedOnce) return _cachedYtDlpPath;
  final home = _resolveHomeDirectory();
  final localAppData = Platform.environment['LOCALAPPDATA'];
  final sep = Platform.pathSeparator;
  final exe = Platform.isWindows ? 'yt-dlp.exe' : 'yt-dlp';
  final candidates = <String>[
    if (home != null) '$home$sep.local${sep}bin$sep$exe',
    if (Platform.isWindows && localAppData != null)
      '$localAppData${sep}Microsoft${sep}WinGet${sep}Links$sep$exe',
    if (Platform.isWindows && home != null)
      '$home${sep}scoop${sep}shims$sep$exe',
    if (!Platform.isWindows) '/usr/bin/yt-dlp',
    if (!Platform.isWindows) '/usr/local/bin/yt-dlp',
    if (Platform.isMacOS) '/opt/homebrew/bin/yt-dlp',
  ];
  for (final candidate in candidates) {
    if (await File(candidate).exists()) {
      _ytDlpResolvedOnce = true;
      _cachedYtDlpPath = candidate;
      return candidate;
    }
  }
  try {
    final locator = Platform.isWindows ? 'where' : 'which';
    final result = await Process.run(locator, [
      exe,
    ]).timeout(const Duration(seconds: 4));
    if (result.exitCode == 0) {
      final firstLine = result.stdout
          .toString()
          .split(RegExp(r'[\r\n]+'))
          .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '')
          .trim();
      if (firstLine.isNotEmpty) {
        _ytDlpResolvedOnce = true;
        _cachedYtDlpPath = firstLine;
        return firstLine;
      }
    }
  } catch (_) {}
  _ytDlpResolvedOnce = true;
  _cachedYtDlpPath = null;
  return null;
}

Future<void> downloadCoverArt(Video video, String audioFilePath) async {
  final imgPath = coverArtPathFor(audioFilePath);
  if (File(imgPath).existsSync()) return;
  final bytes = await _downloadThumbnailBytes(video);
  if (bytes == null) return;
  await _atomicWriteBytes(imgPath, bytes);
}

/// Cached YouTube Video resolution for instant repeat streaming without re-searching.
class ResolvedTrackInfo {
  final String videoId;
  final String title;
  final String author;
  final int durationMs;
  final int cachedAtMs;

  const ResolvedTrackInfo({
    required this.videoId,
    required this.title,
    required this.author,
    required this.durationMs,
    required this.cachedAtMs,
  });

  Video toVideo() => Video(
    VideoId(videoId),
    title,
    author,
    ChannelId('UC0000000000000000000000'),
    null,
    null,
    null,
    '',
    durationMs > 0 ? Duration(milliseconds: durationMs) : null,
    ThumbnailSet(videoId),
    const [],
    const Engagement(0, 0, 0),
    false,
  );

  Map<String, dynamic> toJson() => {
    'v': videoId,
    't': title,
    'a': author,
    'd': durationMs,
    'c': cachedAtMs,
  };

  factory ResolvedTrackInfo.fromJson(Map<String, dynamic> json) {
    return ResolvedTrackInfo(
      videoId: (json['v'] ?? '').toString(),
      title: (json['t'] ?? '').toString(),
      author: (json['a'] ?? '').toString(),
      durationMs: (json['d'] as num?)?.toInt() ?? 0,
      cachedAtMs: (json['c'] as num?)?.toInt() ?? 0,
    );
  }
}

/// User-selectable streaming audio bitrate tier.
enum StreamQuality { dataSaver, balanced, high }

extension StreamQualityMeta on StreamQuality {
  String get label {
    switch (this) {
      case StreamQuality.dataSaver:
        return 'Data Saver (~64 kbps)';
      case StreamQuality.balanced:
        return 'Balanced (~128 kbps)';
      case StreamQuality.high:
        return 'High (Best available)';
    }
  }
}

/// Real on-device storage usage snapshot for the Settings & Storage screen.
class StorageUsageReport {
  final int offlineBytes;
  final int streamCacheBytes;
  final int artCacheBytes;
  final int cachedVideoIdCount;

  const StorageUsageReport({
    required this.offlineBytes,
    required this.streamCacheBytes,
    required this.artCacheBytes,
    required this.cachedVideoIdCount,
  });

  int get totalBytes => offlineBytes + streamCacheBytes + artCacheBytes;

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// Signed progressive HTTP audio stream URL ready for sub-second playback.
class DirectStreamInfo {
  final String videoId;
  final Uri url;
  final int bitrateKbps;
  final DateTime expiresAt;
  final int totalBytes;
  final String mimeType;
  final String? userAgent;

  const DirectStreamInfo({
    required this.videoId,
    required this.url,
    required this.bitrateKbps,
    required this.expiresAt,
    this.totalBytes = 0,
    this.mimeType = 'audio/mp4',
    this.userAgent,
  });

  bool get isFresh =>
      expiresAt.isAfter(DateTime.now().add(const Duration(minutes: 10)));
}

class YouTubeService {
  static YoutubeExplode? _sharedClient;
  static final Map<String, Future<String>> _inFlightTempCaches = {};
  static final Map<String, Future<String>> _inFlightDownloads = {};
  static final Map<String, DirectStreamInfo> _directUrlCache = {};
  static final Map<String, Future<DirectStreamInfo>> _inFlightUrlResolves = {};
  static final Map<String, int> _directInvalidationEpoch = {};
  static int _globalStreamCacheEpoch = 0;

  /// Monotonic counter incremented whenever all IP-bound signed stream URLs are
  /// invalidated (for example on Wi-Fi/cellular handoff or stream cache clear).
  static int get globalStreamCacheEpoch => _globalStreamCacheEpoch;
  static final Map<String, ResolvedTrackInfo> _videoIdCache = {};
  static String? _videoCacheFilePath;
  static Future<void> _videoCacheSaveQueue = Future<void>.value();
  static const int _maxCachedStreamFiles = 25;
  static const int _maxVideoIdCacheEntries = 1500;
  static const int _videoIdTtlMs = 30 * 24 * 60 * 60 * 1000;

  static YoutubeExplode _createClient() =>
      YoutubeExplode(httpClient: YoutubeHttpClient(CustomHttpClient()));

  static YoutubeExplode _client() {
    return _sharedClient ??= _createClient();
  }

  /// Detaches the shared client on transient errors without forcibly closing
  /// sockets held by concurrent in-flight requests.
  static void resetSharedClient() {
    final stale = _sharedClient;
    _sharedClient = null;
    if (stale != null) {
      Future<void>.delayed(const Duration(seconds: 20), () {
        try {
          stale.close();
        } catch (_) {}
      });
    }
  }

  /// Loads persisted `query -> videoId` cache so repeat streams skip YouTube search.
  static Future<void> loadVideoIdCache(String artCacheDir) async {
    try {
      final parent = Directory(artCacheDir).parent.path;
      final path = '$parent${Platform.pathSeparator}video_id_cache.json';
      _videoCacheFilePath = path;
      final file = File(path);
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      _videoIdCache.clear();
      for (final entry in decoded.entries) {
        if (entry.value is Map) {
          final info = ResolvedTrackInfo.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          if (info.videoId.length == 11 &&
              now - info.cachedAtMs < _videoIdTtlMs) {
            _videoIdCache[entry.key.toString()] = info;
          }
        }
      }
    } catch (_) {}
  }

  static Timer? _videoCacheSaveTimer;

  static void _rememberResolvedVideo(String query, Video video) {
    final key = artCacheKeyForQuery(query);
    if (key.isEmpty || video.id.value.length != 11) return;
    _videoIdCache.remove(key);
    _videoIdCache[key] = ResolvedTrackInfo(
      videoId: video.id.value,
      title: video.title,
      author: video.author,
      durationMs: video.duration?.inMilliseconds ?? 0,
      cachedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (_videoIdCache.length > _maxVideoIdCacheEntries) {
      final oldestKey = _videoIdCache.keys.first;
      _videoIdCache.remove(oldestKey);
    }
    final path = _videoCacheFilePath;
    if (path != null) {
      _videoCacheSaveTimer?.cancel();
      _videoCacheSaveTimer = Timer(const Duration(seconds: 2), () {
        final snapshot = jsonEncode(
          _videoIdCache.map((k, v) => MapEntry(k, v.toJson())),
        );
        _videoCacheSaveQueue = _videoCacheSaveQueue.then((_) async {
          final part = File(
            '$path.${DateTime.now().microsecondsSinceEpoch}.part',
          );
          try {
            await part.writeAsString(snapshot);
            await safeReplaceFile(part, path);
          } catch (_) {
            try {
              if (await part.exists()) await part.delete();
            } catch (_) {}
          }
        });
      });
    }
  }

  static Video? lookupCachedVideoForQuery(String query) {
    final key = artCacheKeyForQuery(query);
    if (key.isEmpty) return null;
    final cached = _videoIdCache[key];
    if (cached == null) return null;
    final age = DateTime.now().millisecondsSinceEpoch - cached.cachedAtMs;
    if (age >= _videoIdTtlMs) {
      _videoIdCache.remove(key);
      return null;
    }
    return cached.toVideo();
  }

  static Future<List<Video>> searchMusic(
    String rawQuery, {
    int limit = 20,
  }) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return [];

    final lower = trimmed.toLowerCase();
    final query = (lower.contains('audio') || lower.contains('song'))
        ? trimmed
        : '$trimmed audio';

    try {
      final r = await _client().search
          .search(query)
          .timeout(const Duration(seconds: 12));
      return r
          .where(
            (v) =>
                !v.isLive && v.duration != null && v.duration!.inMinutes < 15,
          )
          .take(limit)
          .toList();
    } catch (_) {
      resetSharedClient();
      rethrow;
    }
  }

  /// Smart track matcher: avoids unwanted slowed/nightcore/karaoke/cover versions
  /// and prefers official audio or matching track duration (ideal for imported tracklists).
  static Video? pickBestMatch(
    List<Video> candidates,
    String query, {
    Duration? targetDuration,
  }) {
    if (candidates.isEmpty) return null;
    final qLower = query.toLowerCase();
    const unwanted = [
      'slowed',
      'reverb',
      'nightcore',
      'karaoke',
      'instrumental',
      '8d audio',
      'sped up',
      'cover',
      'tutorial',
      'reaction',
      'live at',
    ];

    Video best = candidates.first;
    int bestScore = -10000;

    for (int i = 0; i < candidates.length && i < 8; i++) {
      final v = candidates[i];
      final titleLower = v.title.toLowerCase();
      final authorLower = v.author.toLowerCase();
      int score = 30 - (i * 4);

      if (authorLower.endsWith(' - topic') ||
          titleLower.contains('official audio') ||
          titleLower.contains('lyric')) {
        score += 18;
      }

      for (final bad in unwanted) {
        if (titleLower.contains(bad) && !qLower.contains(bad)) {
          score -= 25;
        }
      }

      if (targetDuration != null && v.duration != null) {
        final diffSec = (v.duration!.inSeconds - targetDuration.inSeconds)
            .abs();
        if (diffSec <= 6) {
          score += 24;
        } else if (diffSec <= 18) {
          score += 12;
        } else if (diffSec > 60) {
          score -= 20;
        }
      }

      if (score > bestScore) {
        bestScore = score;
        best = v;
      }
    }
    return best;
  }

  static Future<Video?> findBestTrack(
    String query, {
    Duration? targetDuration,
    bool bypassCache = false,
  }) async {
    if (!bypassCache) {
      final cached = lookupCachedVideoForQuery(query);
      if (cached != null) return cached;
    }
    final results = await searchMusic(query, limit: 8);
    final best = pickBestMatch(results, query, targetDuration: targetDuration);
    if (best != null) {
      _rememberResolvedVideo(query, best);
    }
    return best;
  }

  /// Resolves a signed direct progressive HTTP audio stream URL (sub-second start)
  /// respecting the user's [StreamQuality] preference with TTL caching.
  static Future<DirectStreamInfo> resolveDirectStream(
    Video video, {
    StreamQuality quality = StreamQuality.balanced,
  }) async {
    final videoId = video.id.value;
    final cacheKey = '$videoId:${quality.name}';
    final cached = _directUrlCache[cacheKey];
    if (cached != null && cached.isFresh) return cached;

    final startVideoEpoch = _directInvalidationEpoch[videoId] ?? 0;
    final startGlobalEpoch = _globalStreamCacheEpoch;
    final inflight = _inFlightUrlResolves[cacheKey];
    if (inflight != null) return inflight;

    final future = _fetchDirectStream(video, quality: quality);
    _inFlightUrlResolves[cacheKey] = future;
    try {
      final info = await future;
      final stillValid =
          (_directInvalidationEpoch[videoId] ?? 0) == startVideoEpoch &&
          _globalStreamCacheEpoch == startGlobalEpoch;
      if (stillValid) {
        _directUrlCache.remove(cacheKey);
        _directUrlCache[cacheKey] = info;
        if (_directUrlCache.length > 60) {
          _directUrlCache.remove(_directUrlCache.keys.first);
        }
      }
      return info;
    } finally {
      if (identical(_inFlightUrlResolves[cacheKey], future)) {
        _inFlightUrlResolves.remove(cacheKey);
      }
    }
  }

  static DirectStreamInfo? cachedDirectStreamFor(
    String videoId, {
    StreamQuality quality = StreamQuality.balanced,
  }) {
    final cached = _directUrlCache['$videoId:${quality.name}'];
    return (cached != null && cached.isFresh) ? cached : null;
  }

  static void invalidateDirectStream(String videoId) {
    _directInvalidationEpoch[videoId] =
        (_directInvalidationEpoch[videoId] ?? 0) + 1;
    _directUrlCache.removeWhere((k, _) => k.startsWith('$videoId:'));
    _inFlightUrlResolves.removeWhere((k, _) => k.startsWith('$videoId:'));
  }

  /// Drops cached IP-bound signed stream URLs (e.g. on Wi-Fi <-> cellular switch)
  /// without deleting already-downloaded temp audio files on disk.
  static void invalidateAllDirectStreams() {
    _globalStreamCacheEpoch++;
    _directUrlCache.clear();
    _inFlightUrlResolves.clear();
  }

  /// Picks the best audio stream for [quality] and platform container support.
  /// On Linux, GStreamer's `qtdemux` cannot push-seek YouTube's DASH fragmented
  /// MP4 streams over HTTP, whereas WebM/Opus (`matroskademux`) seeks accurately
  /// with byte ranges and delivers higher audio quality.
  static T selectPreferredAudioStream<T>(
    List<T> audioOnly, {
    required String Function(T) containerOf,
    required double Function(T) bitrateKbpsOf,
    required StreamQuality quality,
    required bool preferWebm,
  }) {
    final targetContainer = preferWebm ? 'webm' : 'mp4';
    final preferred = audioOnly
        .where((s) => containerOf(s).toLowerCase() == targetContainer)
        .toList();
    final pool = preferred.isNotEmpty ? preferred : List<T>.from(audioOnly);
    if (quality == StreamQuality.high) {
      pool.sort((a, b) => bitrateKbpsOf(b).compareTo(bitrateKbpsOf(a)));
    } else {
      final targetKbps = quality == StreamQuality.dataSaver ? 64.0 : 132.0;
      pool.sort((a, b) {
        final aDist = (bitrateKbpsOf(a) - targetKbps).abs();
        final bDist = (bitrateKbpsOf(b) - targetKbps).abs();
        return aDist.compareTo(bDist);
      });
    }
    return pool.first;
  }

  static final RegExp _validVideoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  /// Parses `yt-dlp -j` JSON into a validated [DirectStreamInfo].
  /// Strictly enforces direct progressive HTTPS `googlevideo.com` URLs
  /// (rejecting HLS/DASH manifests and approximate byte lengths).
  static DirectStreamInfo? parseYtDlpStreamJson(
    String rawJson, {
    required String videoId,
  }) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final protocol = (decoded['protocol']?.toString() ?? '').toLowerCase();
      if (protocol.isNotEmpty && protocol != 'https' && protocol != 'http') {
        return null;
      }
      final rawUrl = decoded['url']?.toString().trim() ?? '';
      final uri = Uri.tryParse(rawUrl);
      if (uri == null || uri.scheme != 'https') return null;
      final host = uri.host.toLowerCase();
      if (!host.endsWith('.googlevideo.com') ||
          host.startsWith('manifest.') ||
          uri.path.toLowerCase().endsWith('.m3u8')) {
        return null;
      }
      final ext = (decoded['ext']?.toString() ?? '').toLowerCase();
      final mime = ext == 'webm' || ext == 'opus' ? 'audio/webm' : 'audio/mp4';
      // Never use filesize_approx: approximate Content-Length truncates tracks or causes HTTP 416.
      final exactSize = decoded['filesize'];
      final clenSize = int.tryParse(uri.queryParameters['clen'] ?? '');
      final totalBytes = exactSize is num && exactSize > 0
          ? exactSize.toInt()
          : (clenSize != null && clenSize > 0 ? clenSize : 0);
      final rawAbr = decoded['abr'];
      final bitrateKbps = rawAbr is num ? rawAbr.round() : 128;
      final expireSec = int.tryParse(uri.queryParameters['expire'] ?? '');
      final expiresAt = expireSec != null
          ? DateTime.fromMillisecondsSinceEpoch(expireSec * 1000)
          : DateTime.now().add(const Duration(hours: 2));
      String? ua;
      final headers = decoded['http_headers'];
      if (headers is Map) {
        for (final entry in headers.entries) {
          if (entry.key.toString().toLowerCase() == 'user-agent') {
            final rawUa = entry.value?.toString().trim();
            if (rawUa != null && rawUa.isNotEmpty) {
              ua = rawUa;
              break;
            }
          }
        }
      }
      return DirectStreamInfo(
        videoId: videoId,
        url: uri,
        bitrateKbps: bitrateKbps.clamp(32, 512),
        expiresAt: expiresAt,
        totalBytes: totalBytes,
        mimeType: mime,
        userAgent: ua,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<DirectStreamInfo?> _resolveViaYtDlp(
    Video video, {
    required StreamQuality quality,
  }) async {
    if (!Platform.isLinux && !Platform.isMacOS && !Platform.isWindows) {
      return null;
    }
    final id = video.id.value;
    if (!_validVideoIdRe.hasMatch(id)) return null;
    final ytDlp = await resolveYtDlpExecutable();
    if (ytDlp == null) return null;
    final preferWebm = Platform.isLinux;
    const protoFilter =
        '[protocol^=http][protocol!=m3u8_native][protocol!=http_dash_segments]';
    final fmt = switch (quality) {
      StreamQuality.dataSaver =>
        preferWebm
            ? 'bestaudio[ext=webm][abr<=80]$protoFilter/bestaudio[abr<=80]$protoFilter/bestaudio$protoFilter'
            : 'bestaudio[ext=m4a][abr<=80]$protoFilter/bestaudio[abr<=80]$protoFilter/bestaudio$protoFilter',
      StreamQuality.balanced =>
        preferWebm
            ? 'bestaudio[ext=webm][abr<=160]$protoFilter/bestaudio[ext=webm]$protoFilter/bestaudio$protoFilter'
            : 'bestaudio[ext=m4a][abr<=160]$protoFilter/bestaudio[ext=m4a]$protoFilter/bestaudio$protoFilter',
      StreamQuality.high =>
        preferWebm
            ? 'bestaudio[ext=webm]$protoFilter/bestaudio$protoFilter'
            : 'bestaudio[ext=m4a]$protoFilter/bestaudio$protoFilter',
    };
    Process? proc;
    try {
      proc = await Process.start(ytDlp, [
        '-f',
        fmt,
        '-j',
        '--no-warnings',
        '--no-playlist',
        '--',
        'https://www.youtube.com/watch?v=$id',
      ]);
      final stdoutFuture = proc.stdout.transform(utf8.decoder).join();
      final stderrFuture = proc.stderr.drain<void>();
      final code = await proc.exitCode.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          proc?.kill();
          return -1;
        },
      );
      await stderrFuture.catchError((_) {});
      if (code != 0) return null;
      final out = (await stdoutFuture.timeout(
        const Duration(seconds: 2),
        onTimeout: () => '',
      )).trim();
      if (out.isEmpty) return null;
      return parseYtDlpStreamJson(out.split('\n').first, videoId: id);
    } catch (_) {
      try {
        proc?.kill();
      } catch (_) {}
      return null;
    }
  }

  static List<AudioOnlyStreamInfo> _filterDefaultAudioTracks(
    List<AudioOnlyStreamInfo> audioOnly,
  ) {
    final defaults = audioOnly
        .where((s) => s.audioTrack == null || s.audioTrack!.audioIsDefault)
        .toList();
    return defaults.isNotEmpty ? defaults : audioOnly;
  }

  static String? _userAgentForClient(YoutubeApiClient client) {
    final ctx = client.payload['context'];
    if (ctx is Map) {
      final clientMap = ctx['client'];
      if (clientMap is Map) {
        final ua = clientMap['userAgent']?.toString().trim();
        if (ua != null && ua.isNotEmpty) return ua;
      }
    }
    for (final entry in client.headers.entries) {
      if (entry.key.toLowerCase() == 'user-agent') {
        final ua = entry.value?.toString().trim();
        if (ua != null && ua.isNotEmpty) return ua;
      }
    }
    return null;
  }

  /// Races [primary] against staggered [fallbacks]: if [primary] fails early OR
  /// stalls longer than [hedgeDelay], all [fallbacks] launch immediately in
  /// parallel while still allowing [primary] to win if it resolves first.
  static Future<T> raceWithHedge<T>({
    required Future<T> Function() primary,
    required List<Future<T> Function()> fallbacks,
    Duration hedgeDelay = const Duration(milliseconds: 3500),
  }) {
    if (fallbacks.isEmpty) {
      return Future<T>.sync(primary);
    }

    final completer = Completer<T>();
    int pending = 1;
    bool fallbacksLaunched = false;
    Object? lastError;
    StackTrace? lastStack;
    Timer? hedgeTimer;

    void onSuccess(T value) {
      if (completer.isCompleted) return;
      hedgeTimer?.cancel();
      hedgeTimer = null;
      completer.complete(value);
    }

    late final void Function() launchFallbacks;

    void onFailure(Object error, StackTrace st) {
      lastError = error;
      lastStack = st;
      pending--;
      if (!fallbacksLaunched) {
        launchFallbacks();
        return;
      }
      if (pending <= 0 && !completer.isCompleted) {
        hedgeTimer?.cancel();
        hedgeTimer = null;
        completer.completeError(lastError!, lastStack);
      }
    }

    launchFallbacks = () {
      if (fallbacksLaunched || completer.isCompleted) return;
      fallbacksLaunched = true;
      hedgeTimer?.cancel();
      hedgeTimer = null;
      pending += fallbacks.length;
      for (final fb in fallbacks) {
        Future<T>.sync(fb).then(onSuccess, onError: onFailure);
      }
    };

    hedgeTimer = Timer(hedgeDelay, launchFallbacks);
    Future<T>.sync(primary).then(onSuccess, onError: onFailure);

    return completer.future;
  }

  /// Resolves direct stream URLs in parallel (bounded concurrency) for upcoming
  /// queue tracks so transitions and crossfades skip cold manifest lookups.
  static Future<Map<String, DirectStreamInfo>> prewarmDirectStreams(
    List<Video> videos, {
    StreamQuality quality = StreamQuality.balanced,
    int maxConcurrent = 2,
  }) async {
    if (videos.isEmpty) return const {};
    final unique = <Video>[];
    final seen = <String>{};
    for (final v in videos) {
      if (seen.add(v.id.value)) {
        unique.add(v);
      }
    }
    if (unique.isEmpty) return const {};

    final concurrency = maxConcurrent.clamp(1, 4);
    final results = <String, DirectStreamInfo>{};
    int nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        if (nextIndex >= unique.length) return;
        final video = unique[nextIndex++];
        try {
          final info = await resolveDirectStream(video, quality: quality);
          results[video.id.value] = info;
        } catch (_) {}
      }
    }

    await Future.wait(
      List.generate(math.min(concurrency, unique.length), (_) => worker()),
    );
    return results;
  }

  static Future<
    ({List<AudioOnlyStreamInfo> audioOnly, YoutubeApiClient client})
  >
  _fetchAudioManifestWithClient(
    YoutubeExplode yt,
    VideoId videoId,
    YoutubeApiClient client,
    Duration timeout,
  ) async {
    final manifest = await yt.videos.streamsClient
        .getManifest(videoId, ytClients: [client])
        .timeout(timeout);
    final audioOnly = _filterDefaultAudioTracks(manifest.audioOnly.toList());
    if (audioOnly.isEmpty) {
      throw StateError('Empty audio manifest for ${videoId.value}');
    }
    return (audioOnly: audioOnly, client: client);
  }

  static Future<
    ({List<AudioOnlyStreamInfo> audioOnly, YoutubeApiClient client})
  >
  _resolveAudioManifestFast(YoutubeExplode yt, VideoId videoId) async {
    final primaryClient = createVisionOsClient();
    try {
      return await raceWithHedge(
        primary: () => _fetchAudioManifestWithClient(
          yt,
          videoId,
          primaryClient,
          const Duration(seconds: 9),
        ),
        fallbacks: [
          () => _fetchAudioManifestWithClient(
            yt,
            videoId,
            YoutubeApiClient.androidVr,
            const Duration(seconds: 6),
          ),
          () => _fetchAudioManifestWithClient(
            yt,
            videoId,
            YoutubeApiClient.tv,
            const Duration(seconds: 6),
          ),
        ],
        hedgeDelay: const Duration(milliseconds: 3500),
      );
    } catch (firstErr) {
      Object lastError = firstErr;
      for (final backup in [
        YoutubeApiClient.ios,
        YoutubeApiClient.androidSdkless,
      ]) {
        try {
          return await _fetchAudioManifestWithClient(
            yt,
            videoId,
            backup,
            const Duration(seconds: 6),
          );
        } catch (e) {
          lastError = e;
        }
      }
      throw lastError;
    }
  }

  static Future<DirectStreamInfo> _fetchDirectStream(
    Video video, {
    StreamQuality quality = StreamQuality.balanced,
  }) async {
    Object? lastError;
    try {
      final resolved = await _resolveAudioManifestFast(_client(), video.id);
      final audio = selectPreferredAudioStream<AudioOnlyStreamInfo>(
        resolved.audioOnly,
        containerOf: (s) => s.container.name,
        bitrateKbpsOf: (s) => s.bitrate.kiloBitsPerSecond,
        quality: quality,
        preferWebm: Platform.isLinux,
      );
      final url = audio.url;
      final expireSec = int.tryParse(url.queryParameters['expire'] ?? '');
      final expiresAt = expireSec != null
          ? DateTime.fromMillisecondsSinceEpoch(expireSec * 1000)
          : DateTime.now().add(const Duration(hours: 2));
      return DirectStreamInfo(
        videoId: video.id.value,
        url: url,
        bitrateKbps: audio.bitrate.kiloBitsPerSecond.round(),
        expiresAt: expiresAt,
        totalBytes: audio.size.totalBytes,
        mimeType: audio.codec.mimeType,
        userAgent: _userAgentForClient(resolved.client),
      );
    } catch (e) {
      lastError = e;
    }

    // Desktop automatic yt-dlp fallback when all Innertube clients fail
    final ytDlpFallback = await _resolveViaYtDlp(video, quality: quality);
    if (ytDlpFallback != null) {
      return ytDlpFallback;
    }

    resetSharedClient();
    throw lastError;
  }

  /// Computes real local storage footprint for Downloads, Stream Cache, and Art Cache.
  static Future<StorageUsageReport> computeStorageUsage({
    String? musicDir,
    String? artCacheDir,
  }) async {
    Future<int> dirSize(String? path) async {
      if (path == null || path.isEmpty) return 0;
      final d = Directory(path);
      if (!await d.exists()) return 0;
      int sum = 0;
      try {
        await for (final entity in d.list()) {
          if (entity is File) {
            try {
              sum += await entity.length();
            } catch (_) {}
          }
        }
      } catch (_) {}
      return sum;
    }

    String? streamDir;
    try {
      final tempRoot = await getTemporaryDirectory();
      streamDir = '${tempRoot.path}${Platform.pathSeparator}muse_stream_cache';
    } catch (_) {}

    final sizes = await Future.wait([
      dirSize(musicDir),
      dirSize(streamDir),
      dirSize(artCacheDir),
    ]);
    return StorageUsageReport(
      offlineBytes: sizes[0],
      streamCacheBytes: sizes[1],
      artCacheBytes: sizes[2],
      cachedVideoIdCount: _videoIdCache.length,
    );
  }

  /// Clears temporary stream cache files and expired signed URLs without touching permanent downloads.
  static Future<int> clearStreamCache() async {
    _globalStreamCacheEpoch++;
    _directUrlCache.clear();
    _inFlightUrlResolves.clear();
    int removedBytes = 0;
    try {
      final tempRoot = await getTemporaryDirectory();
      final cacheDir = Directory(
        '${tempRoot.path}${Platform.pathSeparator}muse_stream_cache',
      );
      if (await cacheDir.exists()) {
        await for (final entity in cacheDir.list()) {
          if (entity is File) {
            try {
              removedBytes += await entity.length();
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return removedBytes;
  }

  static Future<List<Video>> searchRadio(
    String seedTitle, {
    int limit = 15,
  }) async {
    String query = seedTitle;
    if (query.contains(' - ')) {
      final parts = query.split(' - ');
      query = '${parts[0].trim()} similar songs';
    } else {
      query = '$query similar songs';
    }

    try {
      final r = await _client().search
          .search(query)
          .timeout(const Duration(seconds: 10));
      return r
          .where(
            (v) =>
                !v.isLive && v.duration != null && v.duration!.inMinutes < 15,
          )
          .take(limit)
          .toList();
    } catch (_) {
      resetSharedClient();
      rethrow;
    }
  }

  static String tempFileNameForVideo(
    Video video, {
    StreamQuality quality = StreamQuality.balanced,
  }) {
    final clean = sanitizeSongTitle(video.title, video.id.value);
    final suffix = '_${video.id.value}_${quality.name}';
    final maxPrefix = 100 - suffix.length;
    final prefix = clean.length > maxPrefix
        ? clean.substring(0, maxPrefix).trim()
        : clean;
    return '${prefix.isEmpty ? video.id.value : prefix}$suffix.m4a';
  }

  /// Returns an already-cached local temp `.m4a` path if present (0ms hit), else null.
  static Future<String?> existingCachedTempPath(
    Video video, {
    StreamQuality quality = StreamQuality.balanced,
  }) async {
    try {
      final tempRoot = await getTemporaryDirectory();
      final cacheDirPath =
          '${tempRoot.path}${Platform.pathSeparator}muse_stream_cache';
      final keyedPath =
          '$cacheDirPath${Platform.pathSeparator}${tempFileNameForVideo(video, quality: quality)}';
      final kf = File(keyedPath);
      if (kf.existsSync() && kf.lengthSync() > 0) return keyedPath;
    } catch (_) {}
    return null;
  }

  /// Streams a YouTube track into a bounded LRU temp cache using atomic `.part`
  /// writes and in-flight deduplication so background prefetch and active play
  /// never collide or play truncated files. Respects [quality] so mobile fallback
  /// caching stays fast on slow networks. Cover art downloads non-blocking.
  static Future<String> cacheStreamToTemp(
    Video video, {
    StreamQuality quality = StreamQuality.balanced,
  }) async {
    final tempRoot = await getTemporaryDirectory();
    final cacheDir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}muse_stream_cache',
    );
    if (!await cacheDir.exists()) await cacheDir.create(recursive: true);

    final tempPath =
        '${cacheDir.path}${Platform.pathSeparator}${tempFileNameForVideo(video, quality: quality)}';
    final tempFile = File(tempPath);

    if (tempFile.existsSync() && tempFile.lengthSync() > 0) {
      unawaited(
        tempFile.setLastModified(DateTime.now()).catchError((_) => tempFile),
      );
      unawaited(downloadCoverArt(video, tempPath));
      return tempPath;
    }

    final existingFuture = _inFlightTempCaches[tempPath];
    if (existingFuture != null) return existingFuture;

    final future =
        _downloadVisionOsAudio(
          video: video,
          destPath: tempPath,
          onProgress: (_) {},
          quality: quality,
        ).then((path) {
          unawaited(downloadCoverArt(video, path));
          unawaited(_trimStreamCache(cacheDir, keepPath: path));
          return path;
        });

    _inFlightTempCaches[tempPath] = future;
    try {
      return await future;
    } finally {
      _inFlightTempCaches.remove(tempPath);
    }
  }

  static Future<void> _trimStreamCache(
    Directory cacheDir, {
    required String keepPath,
  }) async {
    try {
      final audioFiles = <File>[];
      final now = DateTime.now();
      await for (final entity in cacheDir.list()) {
        if (entity is File) {
          final lower = entity.path.toLowerCase();
          if (lower.endsWith('.m4a')) {
            audioFiles.add(entity);
          } else if (lower.endsWith('.part')) {
            try {
              final modified = (await entity.stat()).modified;
              if (now.difference(modified) > const Duration(minutes: 10)) {
                await entity.delete();
              }
            } catch (_) {}
          }
        }
      }
      if (audioFiles.length <= _maxCachedStreamFiles) return;
      final mtimes = <String, DateTime>{};
      final epoch = DateTime.fromMillisecondsSinceEpoch(0);
      for (final f in audioFiles) {
        try {
          mtimes[f.path] = (await f.stat()).modified;
        } catch (_) {
          mtimes[f.path] = epoch;
        }
      }
      audioFiles.sort(
        (a, b) => (mtimes[b.path] ?? epoch).compareTo(mtimes[a.path] ?? epoch),
      );
      for (final old in audioFiles.skip(_maxCachedStreamFiles)) {
        if (old.path == keepPath) continue;
        try {
          await old.delete();
          final art = File(coverArtPathFor(old.path));
          if (await art.exists()) await art.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  static Future<String> _downloadVisionOsAudio({
    required Video video,
    required String destPath,
    required void Function(double) onProgress,
    StreamQuality quality = StreamQuality.high,
  }) async {
    final partFile = File(
      '$destPath.${DateTime.now().microsecondsSinceEpoch}.part',
    );
    final yt = _createClient();
    IOSink? sink;
    try {
      final resolved = await _resolveAudioManifestFast(yt, video.id);
      final audio = selectPreferredAudioStream<AudioOnlyStreamInfo>(
        resolved.audioOnly,
        containerOf: (s) => s.container.name,
        bitrateKbpsOf: (s) => s.bitrate.kiloBitsPerSecond,
        quality: quality,
        preferWebm: false,
      );

      final stream = yt.videos.streamsClient.get(audio);
      sink = partFile.openWrite();
      int downloaded = 0;
      int sinceFlush = 0;
      final total = audio.size.totalBytes;
      await for (final chunk in stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        downloaded += chunk.length;
        sinceFlush += chunk.length;
        if (sinceFlush >= 512 * 1024) {
          sinceFlush = 0;
          await sink.flush();
        }
        if (total > 0) {
          onProgress((downloaded / total).clamp(0.0, 0.99));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (!await partFile.exists()) {
        throw Exception('Empty audio stream received.');
      }
      final writtenBytes = await partFile.length();
      if (writtenBytes == 0) {
        throw Exception('Empty audio stream received.');
      }
      if (total > 0 && (downloaded < total || writtenBytes < total)) {
        throw Exception(
          'Incomplete audio download ($writtenBytes/$total bytes).',
        );
      }
      await safeReplaceFile(partFile, destPath);
      onProgress(1.0);
      return destPath;
    } catch (_) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      try {
        yt.close();
      } catch (_) {}
    }
  }

  /// Downloads a track permanently into the local Music library with in-flight
  /// deduplication and atomic `.part` -> `rename()` writes.
  static Future<String> downloadSong(
    Video video,
    void Function(double) onProgress,
  ) async {
    final dirPath = await getMusicDir();
    final clean = sanitizeSongTitle(video.title, video.id.value);
    final filePath = '$dirPath${Platform.pathSeparator}$clean.m4a';
    final file = File(filePath);

    if (file.existsSync() && file.lengthSync() > 0) {
      await downloadCoverArt(video, filePath);
      onProgress(1.0);
      return filePath;
    }

    final existing = _inFlightDownloads[filePath];
    if (existing != null) return existing;

    final future = _performDownload(video, filePath, onProgress);
    _inFlightDownloads[filePath] = future;
    try {
      return await future;
    } finally {
      _inFlightDownloads.remove(filePath);
    }
  }

  static Future<String> _performDownload(
    Video video,
    String filePath,
    void Function(double) onProgress,
  ) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        await _downloadVisionOsAudio(
          video: video,
          destPath: filePath,
          onProgress: onProgress,
        );
        await downloadCoverArt(video, filePath);
        return filePath;
      } catch (e) {
        return 'ERROR:$e';
      }
    }

    final ytDlp = await resolveYtDlpExecutable();
    if (ytDlp != null) {
      final partPath = '$filePath.part';
      Process? proc;
      try {
        final url = 'https://www.youtube.com/watch?v=${video.id.value}';
        proc = await Process.start(ytDlp, [
          '-f',
          'bestaudio[ext=m4a]/bestaudio',
          '-o',
          partPath,
          '--no-playlist',
          '--newline',
          url,
        ]);
        proc.stderr.drain<void>().catchError((_) {});
        final percentRe = RegExp(r'(\d+(?:\.\d+)?)%');
        proc.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen((line) {
              final m = percentRe.firstMatch(line);
              if (m != null) {
                final pct = double.tryParse(m.group(1)!) ?? 0;
                onProgress((pct / 100.0).clamp(0.0, 0.99));
              }
            }, onError: (_) {});
        final code = await proc.exitCode.timeout(
          const Duration(seconds: 180),
          onTimeout: () {
            proc?.kill();
            return -1;
          },
        );
        final partFile = File(partPath);
        if (code == 0 && partFile.existsSync() && partFile.lengthSync() > 0) {
          await safeReplaceFile(partFile, filePath);
          await downloadCoverArt(video, filePath);
          onProgress(1.0);
          return filePath;
        }
        for (final orphan in [partFile, File('$partPath.part')]) {
          if (orphan.existsSync()) {
            try {
              await orphan.delete();
            } catch (_) {}
          }
        }
      } catch (_) {
        proc?.kill();
        for (final orphan in [File(partPath), File('$partPath.part')]) {
          if (orphan.existsSync()) {
            try {
              await orphan.delete();
            } catch (_) {}
          }
        }
      }
    }

    try {
      await _downloadVisionOsAudio(
        video: video,
        destPath: filePath,
        onProgress: onProgress,
      );
      await downloadCoverArt(video, filePath);
      return filePath;
    } catch (e) {
      return 'ERROR:$e';
    }
  }
}
