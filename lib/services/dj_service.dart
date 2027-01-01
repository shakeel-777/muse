import 'dart:io';
import 'dart:math';

import 'discovery_service.dart';
import 'dj_ai_host.dart';
import 'metadata_service.dart';
import 'youtube_service.dart';

/// Selectable Muse DJ host personas with distinct faces and commentary styles.
enum DjPersona { noir, pulse, echo }

extension DjPersonaMeta on DjPersona {
  String get displayName {
    switch (this) {
      case DjPersona.noir:
        return 'Noir';
      case DjPersona.pulse:
        return 'Pulse';
      case DjPersona.echo:
        return 'Echo';
    }
  }

  String get role {
    switch (this) {
      case DjPersona.noir:
        return 'Late-Night Vinyl Curator';
      case DjPersona.pulse:
        return 'Electric Radio Host';
      case DjPersona.echo:
        return 'Minimal Sound Architect';
    }
  }

  String get bio {
    switch (this) {
      case DjPersona.noir:
        return 'Warm vinyl host tracking your albums, late-night habits, and hidden gems.';
      case DjPersona.pulse:
        return 'Upbeat host reacting quickly to skips, streaks, and tempo shifts.';
      case DjPersona.echo:
        return 'Calm studio focus prioritizing genre flow and crisp liner notes.';
    }
  }

  String get assetPath {
    switch (this) {
      case DjPersona.noir:
        return 'assets/dj_noir.jpg';
      case DjPersona.pulse:
        return 'assets/dj_pulse.jpg';
      case DjPersona.echo:
        return 'assets/dj_echo.jpg';
    }
  }

  String get aiStylePrompt {
    switch (this) {
      case DjPersona.noir:
        return 'Warm, knowing late-night vinyl curator with poetic restraint';
      case DjPersona.pulse:
        return 'Energetic, friendly modern radio host with crisp momentum';
      case DjPersona.echo:
        return 'Minimalist studio producer focused on texture, genre, and calm focus';
    }
  }
}

/// Musical session vibes available in Muse DJ.
enum DjVibe {
  autoMix,
  heavyRotation,
  freshDiscoveries,
  deepCuts,
  deepFocus,
  chillFocus,
  highEnergy,
  artistSpotlight,
  offlineRoadMix,
}

extension DjVibeMeta on DjVibe {
  String get label {
    switch (this) {
      case DjVibe.autoMix:
        return 'Auto DJ';
      case DjVibe.heavyRotation:
        return 'Heavy Rotation';
      case DjVibe.freshDiscoveries:
        return 'Fresh Picks';
      case DjVibe.deepCuts:
        return 'Deep Cuts';
      case DjVibe.deepFocus:
        return 'Deep Focus';
      case DjVibe.chillFocus:
        return 'Studio Chill';
      case DjVibe.highEnergy:
        return 'High Voltage';
      case DjVibe.artistSpotlight:
        return 'Artist Spotlight';
      case DjVibe.offlineRoadMix:
        return 'Offline Road Mix';
    }
  }
}

/// 100% local on-device behavioral taste graph powering Muse DJ 2.0.
/// Learns from completions, quick skips, explicit steering feedback,
/// time-of-day habits, and real genre tags without any cloud tracking.
class TasteProfile {
  final Map<String, double> trackAffinity;
  final Map<String, double> artistAffinity;
  final Map<String, double> genreAffinity;
  final Map<String, Map<String, int>> periodArtistPlays;
  final Map<String, int> lastPlayedAtMs;
  int totalCompletions;
  int totalQuickSkips;
  int consecutiveQuickSkips;

  TasteProfile({
    Map<String, double>? trackAffinity,
    Map<String, double>? artistAffinity,
    Map<String, double>? genreAffinity,
    Map<String, Map<String, int>>? periodArtistPlays,
    Map<String, int>? lastPlayedAtMs,
    this.totalCompletions = 0,
    this.totalQuickSkips = 0,
    this.consecutiveQuickSkips = 0,
  }) : trackAffinity = trackAffinity ?? {},
       artistAffinity = artistAffinity ?? {},
       genreAffinity = genreAffinity ?? {},
       periodArtistPlays = periodArtistPlays ?? {},
       lastPlayedAtMs = lastPlayedAtMs ?? {};

  static String periodKeyForHour(int hour) {
    if (hour >= 5 && hour < 12) return 'morning';
    if (hour >= 12 && hour < 17) return 'afternoon';
    if (hour >= 17 && hour < 21) return 'evening';
    return 'night';
  }

  static String periodDisplayName(String period) {
    switch (period) {
      case 'morning':
        return 'mornings';
      case 'afternoon':
        return 'afternoons';
      case 'evening':
        return 'evenings';
      default:
        return 'late nights';
    }
  }

  static String _norm(String entry) => normalizeTrackKey(entry);

  static String _primaryArtistKey(String entry) => primaryArtistKey(entry);

  void _bump(
    Map<String, double> map,
    String key,
    double delta, {
    double minVal = -10.0,
    double maxVal = 30.0,
  }) {
    if (key.isEmpty) return;
    map[key] = ((map[key] ?? 0.0) + delta).clamp(minVal, maxVal);
    if (map.length > 600) {
      map.remove(map.keys.first);
    }
  }

  void recordPlayStart({required String entry, String? genre, DateTime? now}) {
    final t = now ?? DateTime.now();
    final key = _norm(entry);
    if (key.isEmpty) return;
    lastPlayedAtMs[key] = t.millisecondsSinceEpoch;
    if (lastPlayedAtMs.length > 600) {
      lastPlayedAtMs.remove(lastPlayedAtMs.keys.first);
    }
    final artist = _primaryArtistKey(entry);
    if (artist.isNotEmpty) {
      final period = periodKeyForHour(t.hour);
      final bucket = periodArtistPlays.putIfAbsent(period, () => {});
      bucket[artist] = (bucket[artist] ?? 0) + 1;
      if (bucket.length > 200) {
        bucket.remove(bucket.keys.first);
      }
    }
    if (genre != null && genre.trim().isNotEmpty) {
      _bump(genreAffinity, genre.trim().toLowerCase(), 0.25);
    }
  }

  void recordCompletion({required String entry, String? genre, DateTime? now}) {
    totalCompletions++;
    consecutiveQuickSkips = 0;
    final key = _norm(entry);
    final artist = _primaryArtistKey(entry);
    _bump(trackAffinity, key, 1.5);
    _bump(artistAffinity, artist, 1.0);
    if (genre != null && genre.trim().isNotEmpty) {
      _bump(genreAffinity, genre.trim().toLowerCase(), 0.8);
    }
    if (key.isNotEmpty) {
      lastPlayedAtMs[key] = (now ?? DateTime.now()).millisecondsSinceEpoch;
    }
  }

  void recordQuickSkip({required String entry, String? genre}) {
    totalQuickSkips++;
    consecutiveQuickSkips++;
    final key = _norm(entry);
    final artist = _primaryArtistKey(entry);
    _bump(trackAffinity, key, -1.6);
    _bump(artistAffinity, artist, -0.75);
    if (genre != null && genre.trim().isNotEmpty) {
      _bump(genreAffinity, genre.trim().toLowerCase(), -0.4);
    }
  }

  void recordFeedback({
    required String entry,
    required bool positive,
    String? genre,
  }) {
    final key = _norm(entry);
    final artist = _primaryArtistKey(entry);
    if (positive) {
      consecutiveQuickSkips = 0;
      _bump(trackAffinity, key, 2.8);
      _bump(artistAffinity, artist, 1.8);
      if (genre != null && genre.trim().isNotEmpty) {
        _bump(genreAffinity, genre.trim().toLowerCase(), 1.2);
      }
    } else {
      _bump(trackAffinity, key, -3.8);
      _bump(artistAffinity, artist, -2.2);
      if (genre != null && genre.trim().isNotEmpty) {
        _bump(genreAffinity, genre.trim().toLowerCase(), -1.2);
      }
    }
  }

  int? daysSinceLastPlayed(String entry, {DateTime? now}) {
    final ts = lastPlayedAtMs[_norm(entry)];
    if (ts == null || ts <= 0) return null;
    final diffMs = (now ?? DateTime.now()).millisecondsSinceEpoch - ts;
    if (diffMs < 0) return 0;
    return diffMs ~/ (24 * 60 * 60 * 1000);
  }

  String? topArtistForPeriod(String period) {
    final bucket = periodArtistPlays[period];
    if (bucket == null || bucket.isEmpty) return null;
    String? best;
    int bestCount = 0;
    for (final e in bucket.entries) {
      if (e.value > bestCount) {
        bestCount = e.value;
        best = e.key;
      }
    }
    return bestCount >= 2 ? best : null;
  }

  String? topGenre() {
    if (genreAffinity.isEmpty) return null;
    String? best;
    double bestScore = 0.0;
    for (final e in genreAffinity.entries) {
      if (e.value > bestScore) {
        bestScore = e.value;
        best = e.key;
      }
    }
    return best;
  }

  double scoreFor({
    required String entry,
    required int playCount,
    String? genre,
    required String period,
  }) {
    final key = _norm(entry);
    final artist = _primaryArtistKey(entry);
    double score = playCount * 1.1;
    score += trackAffinity[key] ?? 0.0;
    score += (artistAffinity[artist] ?? 0.0) * 0.7;
    if (genre != null && genre.trim().isNotEmpty) {
      score += (genreAffinity[genre.trim().toLowerCase()] ?? 0.0) * 0.55;
    }
    final periodPlays = periodArtistPlays[period]?[artist] ?? 0;
    score += min(periodPlays, 8) * 0.65;
    return score;
  }

  bool isDisliked(String entry) {
    final key = _norm(entry);
    final artist = _primaryArtistKey(entry);
    return (trackAffinity[key] ?? 0.0) <= -3.0 ||
        (artistAffinity[artist] ?? 0.0) <= -4.0;
  }

  /// Top learned positive artists ranked by local affinity score.
  List<({String artist, double score})> topLearnedArtists({int limit = 5}) {
    final items =
        artistAffinity.entries
            .where((e) => e.key.trim().length >= 2 && e.value > 0.4)
            .map((e) => (artist: e.key, score: e.value))
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));
    return items.take(limit).toList();
  }

  /// Top learned positive genres ranked by local affinity score.
  List<({String genre, double score})> topLearnedGenres({int limit = 4}) {
    final items =
        genreAffinity.entries
            .where((e) => e.key.trim().isNotEmpty && e.value > 0.25)
            .map((e) => (genre: e.key, score: e.value))
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));
    return items.take(limit).toList();
  }

  int get dislikedTrackCount =>
      trackAffinity.values.where((v) => v <= -3.0).length;

  int get dislikedArtistCount =>
      artistAffinity.values.where((v) => v <= -4.0).length;

  int get dislikedCount => dislikedTrackCount + dislikedArtistCount;

  double get completionRate {
    final total = totalCompletions + totalQuickSkips;
    if (total <= 0) return 0.0;
    return totalCompletions / total;
  }

  /// Clears all negative track and artist blocks so skipped or disliked cuts
  /// can re-enter rotation cleanly. Returns the number of entries cleared.
  int clearDisliked() {
    int cleared = 0;
    final badTracks = trackAffinity.entries
        .where((e) => e.value <= -3.0)
        .map((e) => e.key)
        .toList();
    for (final k in badTracks) {
      trackAffinity.remove(k);
      cleared++;
    }
    final badArtists = artistAffinity.entries
        .where((e) => e.value <= -4.0)
        .map((e) => e.key)
        .toList();
    for (final k in badArtists) {
      artistAffinity.remove(k);
      cleared++;
    }
    consecutiveQuickSkips = 0;
    return cleared;
  }

  Map<String, dynamic> toJson() => {
    'trackAffinity': trackAffinity,
    'artistAffinity': artistAffinity,
    'genreAffinity': genreAffinity,
    'periodArtistPlays': periodArtistPlays,
    'lastPlayedAtMs': lastPlayedAtMs,
    'totalCompletions': totalCompletions,
    'totalQuickSkips': totalQuickSkips,
  };

  factory TasteProfile.fromJson(Map<String, dynamic> json) {
    Map<String, double> readDoubleMap(dynamic raw) {
      if (raw is! Map) return {};
      return raw.map(
        (k, v) => MapEntry(k.toString(), (v as num?)?.toDouble() ?? 0.0),
      );
    }

    final periodMap = <String, Map<String, int>>{};
    final rawPeriods = json['periodArtistPlays'];
    if (rawPeriods is Map) {
      for (final e in rawPeriods.entries) {
        if (e.value is Map) {
          periodMap[e.key.toString()] = (e.value as Map).map(
            (ak, av) => MapEntry(ak.toString(), (av as num?)?.toInt() ?? 0),
          );
        }
      }
    }

    final lastPlayed = <String, int>{};
    final rawLast = json['lastPlayedAtMs'];
    if (rawLast is Map) {
      for (final e in rawLast.entries) {
        lastPlayed[e.key.toString()] = (e.value as num?)?.toInt() ?? 0;
      }
    }

    return TasteProfile(
      trackAffinity: readDoubleMap(json['trackAffinity']),
      artistAffinity: readDoubleMap(json['artistAffinity']),
      genreAffinity: readDoubleMap(json['genreAffinity']),
      periodArtistPlays: periodMap,
      lastPlayedAtMs: lastPlayed,
      totalCompletions: (json['totalCompletions'] as num?)?.toInt() ?? 0,
      totalQuickSkips: (json['totalQuickSkips'] as num?)?.toInt() ?? 0,
    );
  }
}

/// A themed queue segment curated by Muse DJ.
class DjSet {
  final String id;
  final DjVibe vibe;
  final DjPersona persona;
  final String title;
  final String subtitle;
  final String commentary;
  final List<String> tracks;
  final bool includesDiscoveries;
  final String? spotlightArtist;
  final String? userPrompt;
  final String? seedPlaylistName;
  final String? seedTrackEntry;
  final TrackEnergy? energyOverride;
  final Map<String, String> trackReasons;
  final DateTime createdAt;

  const DjSet({
    required this.id,
    required this.vibe,
    this.persona = DjPersona.noir,
    required this.title,
    required this.subtitle,
    required this.commentary,
    required this.tracks,
    this.includesDiscoveries = false,
    this.spotlightArtist,
    this.userPrompt,
    this.seedPlaylistName,
    this.seedTrackEntry,
    this.energyOverride,
    this.trackReasons = const {},
    required this.createdAt,
  });

  /// Concise curator note explaining why [entry] made this set, if available.
  String? reasonFor(String entry) {
    final key = normalizeTrackKey(entry);
    if (key.isEmpty) return null;
    return trackReasons[key];
  }
}

/// Auto-generated personal Daily Mix derived from local taste clusters.
class DailyMix {
  final String id;
  final String title;
  final String subtitle;
  final List<String> tracks;
  final String seedTag;

  const DailyMix({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.tracks,
    required this.seedTag,
  });
}

/// 100% local, zero-telemetry listening insights ("Muse Pulse").
class ListeningStats {
  final int totalListenSeconds;
  final int totalPlays;
  final int uniqueTracksPlayed;
  final List<({String artist, int plays, String? sampleTrack})> topArtists;
  final List<({String entry, int plays})> topTracks;
  final List<int> hourBuckets;
  final String peakPeriodLabel;
  final int peakHour;
  final int offlineCount;
  final int likedCount;
  final int playlistCount;
  final String? topGenre;

  const ListeningStats({
    required this.totalListenSeconds,
    required this.totalPlays,
    required this.uniqueTracksPlayed,
    required this.topArtists,
    required this.topTracks,
    required this.hourBuckets,
    required this.peakPeriodLabel,
    required this.peakHour,
    required this.offlineCount,
    required this.likedCount,
    required this.playlistCount,
    this.topGenre,
  });

  String get formattedListenTime {
    if (totalListenSeconds < 60) {
      return '${totalListenSeconds}s';
    }
    final mins = totalListenSeconds ~/ 60;
    if (mins < 60) {
      return '${mins}m';
    }
    final hours = mins ~/ 60;
    final remMins = mins % 60;
    return remMins == 0 ? '${hours}h' : '${hours}h ${remMins}m';
  }
}

typedef RadioFetcher = Future<List<String>> Function(String query, {int limit});

/// Pure local-first curation engine powering Muse DJ 2.0, Daily Mixes, and Listening Pulse.
class DjService {
  static String _normKey(String entry) => normalizeTrackKey(entry);

  static String _primaryArtistLower(String entry) => primaryArtistKey(entry);

  static List<String> _dedupePool(Iterable<String> entries) {
    final seen = <String>{};
    final out = <String>[];
    for (final e in entries) {
      if (e.isEmpty || e.startsWith('STREAM:')) continue;
      final k = _normKey(e);
      if (k.isNotEmpty && seen.add(k)) {
        out.add(e);
      }
    }
    return out;
  }

  /// Sequences tracks with an intentional DJ arc and enforces a 2-track
  /// artist cooldown window (including across set boundaries via [recentArtists]).
  static List<String> sequenceEnergyArc({
    required List<String> familiarPool,
    required List<String> discoveryPool,
    required double discoveryLevel,
    bool allowSameArtistBackToBack = false,
    List<String> recentArtists = const [],
    int maxTracks = 8,
  }) {
    final level = discoveryLevel.clamp(0.0, 1.0);
    final desiredDiscoveries = discoveryPool.isEmpty
        ? 0
        : (level <= 0.05
              ? 0
              : (maxTracks * level).round().clamp(1, discoveryPool.length));

    final result = <String>[];
    final usedKeys = <String>{};
    final recentWindow = <String>[
      for (final a in recentArtists)
        if (a.trim().isNotEmpty) a.trim().toLowerCase(),
    ];
    if (recentWindow.length > 2) {
      recentWindow.removeRange(0, recentWindow.length - 2);
    }

    bool tryTake(List<String> source) {
      final lastArtist = recentWindow.isNotEmpty ? recentWindow.last : '';
      // Pass 0: enforce 2-artist cooldown window.
      // Pass 1: enforce no consecutive identical artist.
      // Pass 2: accept any unused track so sets never starve on small libraries.
      for (int pass = 0; pass < 3; pass++) {
        for (final item in source) {
          final k = _normKey(item);
          if (k.isEmpty || usedKeys.contains(k)) continue;
          final artist = _primaryArtistLower(item);
          if (!allowSameArtistBackToBack && artist.isNotEmpty) {
            if (pass == 0 && recentWindow.contains(artist)) continue;
            if (pass == 1 && artist == lastArtist) continue;
          }
          usedKeys.add(k);
          result.add(item);
          if (artist.isNotEmpty) {
            recentWindow.add(artist);
            if (recentWindow.length > 2) {
              recentWindow.removeAt(0);
            }
          }
          return true;
        }
      }
      return false;
    }

    int discAdded = 0;
    // Intentional DJ arc: anchor favorite first, interleave discoveries smoothly
    while (result.length < maxTracks) {
      final idx = result.length;
      final wantDiscovery =
          discAdded < desiredDiscoveries &&
          (familiarPool.isEmpty ||
              (level >= 0.75 && idx > 0) ||
              (idx == 2 || idx == 5 || idx == 6 || idx == 7));
      if (wantDiscovery && tryTake(discoveryPool)) {
        discAdded++;
        continue;
      }
      if (tryTake(familiarPool)) continue;
      if (tryTake(discoveryPool)) {
        discAdded++;
        continue;
      }
      break;
    }
    return result;
  }

  /// Picks the next concrete vibe so consecutive DJ sets always feel fresh.
  static DjVibe pickNextVibe({
    required List<DjVibe> recentVibes,
    required bool hasOffline,
    required bool hasPlayCounts,
    required bool hasTopArtists,
    required bool allowOnline,
    int? hourOverride,
    int consecutiveQuickSkips = 0,
  }) {
    final hour = hourOverride ?? DateTime.now().hour;
    final isLate = hour >= 20 || hour < 6;
    final candidates = <DjVibe>[
      // Pivot mood immediately if user skipped multiple tracks quickly
      if (consecutiveQuickSkips >= 2)
        (isLate ? DjVibe.deepFocus : DjVibe.freshDiscoveries),
      if (hasPlayCounts) DjVibe.heavyRotation,
      if (allowOnline) DjVibe.freshDiscoveries,
      if (hasTopArtists) DjVibe.artistSpotlight,
      if (isLate) DjVibe.deepFocus else DjVibe.deepCuts,
      if (isLate) DjVibe.chillFocus else DjVibe.highEnergy,
      if (isLate) DjVibe.deepCuts else DjVibe.deepFocus,
      if (hasOffline) DjVibe.offlineRoadMix,
      if (isLate) DjVibe.highEnergy else DjVibe.chillFocus,
    ];

    final deduped = <DjVibe>[];
    for (final v in candidates) {
      if (!deduped.contains(v)) deduped.add(v);
    }
    if (deduped.isEmpty) return DjVibe.heavyRotation;

    final last = recentVibes.isNotEmpty ? recentVibes.last : null;
    for (final v in deduped) {
      if (!recentVibes.contains(v)) return v;
    }
    for (final v in deduped) {
      if (v != last) return v;
    }
    return deduped.first;
  }

  static Future<List<String>> _defaultRadioFetcher(
    String query, {
    int limit = 10,
  }) async {
    return DiscoveryService.discoverSimilarTracks(query, limit: limit);
  }

  static final RegExp _offlinePromptRe = RegExp(
    r'\b(offline|flight|plane|downloaded|no internet)\b',
  );
  static final RegExp _focusPromptRe = RegExp(
    r'\b(chess|coding|deep work|focus|study|synthwave|darkwave|soundtrack|instrumental|score|slowed)\b',
  );
  static final RegExp _highPromptRe = RegExp(
    r'\b(gym|workout|run|running|hype|energy|party|phonk|montagem|techno|rave|fast)\b',
  );
  static final RegExp _chillPromptRe = RegExp(
    r'\b(chill|rain|rainy|sleep|lofi|lo-fi|night|midnight|calm|acoustic)\b',
  );
  static final RegExp _throwbackPromptRe = RegExp(
    r'\b(throwback|nostalgia|old|oldies|deep cuts|forgotten)\b',
  );
  static final RegExp _freshPromptRe = RegExp(
    r'\b(surprise|fresh|discover|discovery|new music|new songs)\b',
  );
  static const Set<String> _genericMoodPlaylistWords = {
    'chill',
    'focus',
    'throwback',
    'party',
    'workout',
    'sleep',
    'night',
    'work',
    'rain',
    'part',
    'music',
    'songs',
    'liked',
  };

  /// Parses an "Ask the DJ" natural-language mood prompt into a concrete vibe,
  /// optional matched user playlist, and search focus.
  static ({
    DjVibe vibe,
    String? discoveryQuery,
    String title,
    String? matchedPlaylist,
  })
  parseMoodPrompt(
    String rawPrompt, {
    Iterable<String> availablePlaylists = const [],
  }) {
    final clean = rawPrompt.trim();
    final lower = clean.toLowerCase();

    // 1. Offline requests always take priority so flights never queue online streams
    if (_offlinePromptRe.hasMatch(lower)) {
      return (
        vibe: DjVibe.offlineRoadMix,
        discoveryQuery: null,
        title: 'Offline Session',
        matchedPlaylist: null,
      );
    }

    // 2. Exact or safe word-boundary match against non-empty user playlists
    String? bestPlaylist;
    int bestLen = 0;
    for (final pl in availablePlaylists) {
      final plLower = pl.trim().toLowerCase();
      if (plLower.length < 3) continue;
      final isExact = lower == plLower;
      final explicitRef =
          lower.contains('like $plLower') ||
          lower.contains('playlist $plLower') ||
          lower.contains('$plLower playlist') ||
          lower.contains('from $plLower');
      final safePhraseMatch =
          plLower.length >= 5 &&
          !_genericMoodPlaylistWords.contains(plLower) &&
          RegExp('(?:^|\\W)${RegExp.escape(plLower)}(?:\$|\\W)')
              .hasMatch(lower);
      if (isExact || explicitRef || safePhraseMatch) {
        if (plLower.length > bestLen) {
          bestLen = plLower.length;
          bestPlaylist = pl;
        }
      }
    }
    if (bestPlaylist != null) {
      return (
        vibe: DjVibe.autoMix,
        discoveryQuery: null,
        title: '$bestPlaylist DJ',
        matchedPlaylist: bestPlaylist,
      );
    }

    if (_focusPromptRe.hasMatch(lower)) {
      return (
        vibe: DjVibe.deepFocus,
        discoveryQuery: lower.contains('chess')
            ? 'dark synthwave atmospheric instrumental focus music'
            : '$clean atmospheric focus music',
        title: lower.contains('chess') ? 'Chess Focus' : 'Deep Focus',
        matchedPlaylist: null,
      );
    }
    if (_highPromptRe.hasMatch(lower)) {
      return (
        vibe: DjVibe.highEnergy,
        discoveryQuery: '$clean upbeat music',
        title: 'Energy Lift',
        matchedPlaylist: null,
      );
    }
    if (_chillPromptRe.hasMatch(lower)) {
      return (
        vibe: DjVibe.chillFocus,
        discoveryQuery: '$clean chill music',
        title: 'Custom Atmosphere',
        matchedPlaylist: null,
      );
    }
    if (_throwbackPromptRe.hasMatch(lower)) {
      return (
        vibe: DjVibe.deepCuts,
        discoveryQuery: null,
        title: 'Throwback Vault',
        matchedPlaylist: null,
      );
    }
    if (_freshPromptRe.hasMatch(lower)) {
      return (
        vibe: DjVibe.freshDiscoveries,
        discoveryQuery: '$clean indie electronic music',
        title: 'Surprise Discovery',
        matchedPlaylist: null,
      );
    }
    return (
      vibe: DjVibe.freshDiscoveries,
      discoveryQuery: '$clean playlist songs',
      title: clean.length > 26 ? '${clean.substring(0, 23)}...' : clean,
      matchedPlaylist: null,
    );
  }

  static List<String> _prioritizeEnergy(
    List<String> pool,
    TrackEnergy? target,
    String? Function(String entry) genreOf,
  ) {
    if (target == null || pool.length <= 1) return pool;
    final matching = <String>[];
    final rest = <String>[];
    for (final entry in pool) {
      if (DiscoveryService.classifyEnergy(entry, genre: genreOf(entry)) ==
          target) {
        matching.add(entry);
      } else {
        rest.add(entry);
      }
    }
    return [...matching, ...rest];
  }

  static List<String> _extractDistinctSeedArtists(
    Iterable<String> entries, {
    int limit = 3,
    Random? rng,
  }) {
    final counts = <String, int>{};
    final display = <String, String>{};
    for (final e in entries) {
      final parsed = splitTrackArtistTitle(e);
      final primary = DiscoveryService.primaryArtistName(parsed.artist);
      if (primary.length >= 2) {
        final k = primary.toLowerCase();
        display.putIfAbsent(k, () => primary);
        counts[k] = (counts[k] ?? 0) + 1;
      }
    }
    final ordered = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final pool = ordered.take(8).map((e) => display[e.key]!).toList();
    if (rng != null && pool.length > limit) {
      pool.shuffle(rng);
    }
    return pool.take(limit).toList();
  }

  /// Builds a curated 6-8 track DJ set powered by Taste Memory, playlist
  /// co-occurrence, multi-seed discovery, live energy steering, selectable DJ
  /// persona, discovery dial, mood prompt, and optional BYOK AI host.
  static Future<DjSet?> buildSet({
    required DjVibe requestedVibe,
    required List<String> offlineTracks,
    required List<String> likedTracks,
    required List<String> playlistTracks,
    required List<String> recentlyPlayed,
    required Map<String, int> playCounts,
    required List<({String artist, List<String> tracks})> topArtists,
    Map<String, List<String>> playlistGroups = const {},
    Map<String, TrackMetadata> trackMetadata = const {},
    TasteProfile? tasteProfile,
    DjPersona persona = DjPersona.noir,
    double discoveryLevel = 0.35,
    String? userPrompt,
    String? seedPlaylistName,
    String? seedTrackEntry,
    TrackEnergy? energyOverride,
    DjAiConfig? aiConfig,
    List<DjVibe> recentVibes = const [],
    Set<String> recentTrackKeys = const {},
    List<String> recentArtists = const [],
    bool allowOnline = true,
    int setNumber = 1,
    int? hourOverride,
    Random? random,
    RadioFetcher? radioFetcher,
  }) async {
    final rng = random ?? Random();
    final hour = hourOverride ?? DateTime.now().hour;
    final period = TasteProfile.periodKeyForHour(hour);
    final taste = tasteProfile ?? TasteProfile();
    final fetchRadio = radioFetcher ?? _defaultRadioFetcher;
    Future<List<String>> safeFetchRadio(String q, {int limit = 10}) async {
      try {
        return await fetchRadio(
          q,
          limit: limit,
        ).timeout(const Duration(seconds: 6));
      } catch (_) {
        return const [];
      }
    }

    Future<List<String>> safeFetchMultiSeed(
      List<String> seeds, {
      String? fallbackQuery,
      int limit = 10,
    }) async {
      if (!allowOnline) return const [];
      if (radioFetcher != null) {
        final q =
            fallbackQuery ??
            (seeds.isNotEmpty
                ? '${seeds.first} similar songs'
                : _timeOfDayDiscoveryQuery(hour));
        return safeFetchRadio(q, limit: limit);
      }
      if (seeds.length >= 2) {
        try {
          final multi = await DiscoveryService.discoverMultiSeedTracks(
            seeds,
            limit: limit,
          ).timeout(const Duration(seconds: 7));
          if (multi.isNotEmpty) return multi;
        } catch (_) {}
      }
      final q =
          fallbackQuery ??
          (seeds.isNotEmpty
              ? '${seeds.first} similar songs'
              : _timeOfDayDiscoveryQuery(hour));
      return safeFetchRadio(q, limit: limit);
    }

    String? genreOf(String entry) {
      final key = artCacheKeyForQuery(entry);
      return trackMetadata[key]?.genre;
    }

    String? albumOf(String entry) {
      final key = artCacheKeyForQuery(entry);
      return trackMetadata[key]?.album;
    }

    // Build O(N) playlist membership index for co-occurrence intelligence
    final trackToPlaylists = <String, Set<String>>{};
    for (final kv in playlistGroups.entries) {
      for (final t in kv.value) {
        final k = _normKey(t);
        if (k.isNotEmpty) {
          trackToPlaylists.putIfAbsent(k, () => <String>{}).add(kv.key);
        }
      }
    }

    final rawCollection = _dedupePool([
      ...offlineTracks,
      ...likedTracks,
      ...playlistTracks,
      ...recentlyPlayed,
    ]);
    final filteredOutDisliked = rawCollection
        .where((e) => !taste.isDisliked(e))
        .toList();
    final collection = filteredOutDisliked.length >= 4
        ? filteredOutDisliked
        : rawCollection;

    // Resolve natural-language mood prompt (only matching non-empty user playlists)
    final nonEmptyPlaylists = playlistGroups.entries
        .where((e) => e.value.isNotEmpty)
        .map((e) => e.key);
    final parsedPrompt = (userPrompt != null && userPrompt.trim().isNotEmpty)
        ? parseMoodPrompt(userPrompt, availablePlaylists: nonEmptyPlaylists)
        : null;

    final forceOfflineOnly =
        requestedVibe == DjVibe.offlineRoadMix ||
        parsedPrompt?.vibe == DjVibe.offlineRoadMix;

    final candidateSeedPlaylist = forceOfflineOnly
        ? null
        : (seedPlaylistName ?? parsedPrompt?.matchedPlaylist);
    final activeSeedPlaylist =
        (candidateSeedPlaylist != null &&
            (playlistGroups[candidateSeedPlaylist]?.isNotEmpty ?? false))
        ? candidateSeedPlaylist
        : null;
    final activeSeedTrack =
        (!forceOfflineOnly &&
            seedTrackEntry != null &&
            seedTrackEntry.trim().isNotEmpty)
        ? seedTrackEntry.trim()
        : null;

    DjVibe inferPlaylistVibe(List<String> tracks) {
      if (tracks.isEmpty) return DjVibe.deepFocus;
      int chillCount = 0;
      int highCount = 0;
      for (final t in tracks) {
        final e = DiscoveryService.classifyEnergy(t, genre: genreOf(t));
        if (e == TrackEnergy.chill) chillCount++;
        if (e == TrackEnergy.high) highCount++;
      }
      if (highCount * 2 >= tracks.length) return DjVibe.highEnergy;
      if (chillCount * 2 >= tracks.length) return DjVibe.chillFocus;
      return DjVibe.deepFocus;
    }

    final effectiveVibe = forceOfflineOnly
        ? DjVibe.offlineRoadMix
        : (activeSeedPlaylist != null && requestedVibe == DjVibe.autoMix
              ? inferPlaylistVibe(
                  playlistGroups[activeSeedPlaylist] ?? const [],
                )
              : (parsedPrompt != null && parsedPrompt.vibe != DjVibe.autoMix
                    ? parsedPrompt.vibe
                    : (requestedVibe == DjVibe.autoMix
                          ? pickNextVibe(
                              recentVibes: recentVibes,
                              hasOffline: offlineTracks.isNotEmpty,
                              hasPlayCounts: playCounts.values.any(
                                (c) => c > 0,
                              ),
                              hasTopArtists: topArtists.isNotEmpty,
                              allowOnline: allowOnline,
                              hourOverride: hour,
                              consecutiveQuickSkips:
                                  taste.consecutiveQuickSkips,
                            )
                          : requestedVibe)));

    List<String> filterFresh(List<String> pool) {
      if (recentTrackKeys.isEmpty) return pool;
      final fresh = pool
          .where((t) => !recentTrackKeys.contains(_normKey(t)))
          .toList();
      return fresh.length >= 4 ? fresh : pool;
    }

    List<String> rankByTaste(
      List<String> pool, {
      Set<String> coPlaylists = const {},
      Set<String> bridgeArtists = const {},
    }) {
      final copy = List<String>.from(pool);
      final scores = <String, double>{};
      for (final e in copy) {
        double s = taste.scoreFor(
          entry: e,
          playCount: playCounts[e] ?? 0,
          genre: genreOf(e),
          period: period,
        );
        if (coPlaylists.isNotEmpty) {
          final pls = trackToPlaylists[_normKey(e)];
          if (pls != null && pls.any(coPlaylists.contains)) {
            s += 4.5;
          }
        }
        if (bridgeArtists.isNotEmpty &&
            bridgeArtists.contains(_primaryArtistLower(e))) {
          s += 2.2;
        }
        if (energyOverride != null &&
            DiscoveryService.classifyEnergy(e, genre: genreOf(e)) ==
                energyOverride) {
          s += 3.5;
        }
        scores[e] = s;
      }
      copy.sort((a, b) => (scores[b] ?? 0.0).compareTo(scores[a] ?? 0.0));
      return copy;
    }

    List<String> familiarPool = [];
    List<String> discoveryPool = [];
    String title = parsedPrompt?.title ?? effectiveVibe.label;
    String? spotlightArtist;
    bool allowSameArtist = false;
    final seedArtistNames = <String>[];
    final seedPlaylistKeys = <String>{};
    Set<String> anchorPlaylists = const {};

    // 1. Playlist-seeded session (explicit 1-tap OR matched from prompt)
    if (activeSeedPlaylist != null) {
      final rawSeed = _dedupePool(
        playlistGroups[activeSeedPlaylist] ?? const [],
      );
      final cleanSeed = rawSeed.where((e) => !taste.isDisliked(e)).toList();
      final seedPool = cleanSeed.length >= 3 ? cleanSeed : rawSeed;
      for (final s in seedPool) {
        seedPlaylistKeys.add(_normKey(s));
      }
      final seedArtistsSet = seedPool
          .map(_primaryArtistLower)
          .where((a) => a.isNotEmpty)
          .toSet();
      final rankedSeed = filterFresh(rankByTaste(seedPool));
      // Blend top-taste picks with light shuffle so endless refills stay varied
      final primaryChunk = List<String>.from(rankedSeed.take(18))..shuffle(rng);
      // Soft bridge: other library tracks by artists represented in the playlist
      final bridgePool = filterFresh(
        rankByTaste(
          collection
              .where(
                (e) =>
                    !seedPlaylistKeys.contains(_normKey(e)) &&
                    seedArtistsSet.contains(_primaryArtistLower(e)),
              )
              .toList(),
        ),
      );
      familiarPool = [...primaryChunk, ...bridgePool.take(4)];
      title = '$activeSeedPlaylist DJ';
      seedArtistNames.addAll(
        _extractDistinctSeedArtists(seedPool, limit: 3, rng: rng),
      );
      if (allowOnline && discoveryLevel > 0.05 && seedArtistNames.isNotEmpty) {
        final radio = await safeFetchMultiSeed(
          seedArtistNames,
          fallbackQuery: '${seedArtistNames.first} similar songs',
          limit: 10,
        );
        discoveryPool = radio
            .where(
              (r) =>
                  !recentTrackKeys.contains(_normKey(r)) &&
                  !taste.isDisliked(r),
            )
            .toList();
      }
    } else if (activeSeedTrack != null) {
      // 2. Track-seeded session ("Start Muse DJ from track")
      final seedParsed = splitTrackArtistTitle(activeSeedTrack);
      final seedKey = _normKey(activeSeedTrack);
      final seedArtist = _primaryArtistLower(activeSeedTrack);
      final seedGenre = (genreOf(activeSeedTrack) ?? '').toLowerCase();
      final seedEnergy = DiscoveryService.classifyEnergy(
        activeSeedTrack,
        genre: seedGenre,
      );
      anchorPlaylists = trackToPlaylists[seedKey] ?? const {};
      final relatedLocal = collection.where((e) {
        final k = _normKey(e);
        if (k == seedKey) return false;
        if (anchorPlaylists.isNotEmpty &&
            (trackToPlaylists[k]?.any(anchorPlaylists.contains) ?? false)) {
          return true;
        }
        if (seedArtist.isNotEmpty && _primaryArtistLower(e) == seedArtist) {
          return true;
        }
        if (seedGenre.isNotEmpty &&
            (genreOf(e) ?? '').toLowerCase() == seedGenre) {
          return true;
        }
        return DiscoveryService.classifyEnergy(e, genre: genreOf(e)) ==
            seedEnergy;
      }).toList();
      final rankedLocal = filterFresh(
        rankByTaste(
          relatedLocal.length >= 4 ? relatedLocal : collection,
          coPlaylists: anchorPlaylists,
          bridgeArtists: seedArtist.isNotEmpty ? {seedArtist} : const {},
        ),
      );
      final opener = (setNumber == 1 && !recentTrackKeys.contains(seedKey))
          ? [activeSeedTrack]
          : const <String>[];
      familiarPool = [...opener, ...rankedLocal.take(14)];
      final shortTitle = seedParsed.title.length > 22
          ? '${seedParsed.title.substring(0, 19)}...'
          : seedParsed.title;
      title = '$shortTitle Radio';
      if (seedParsed.artist.isNotEmpty) {
        seedArtistNames.add(
          DiscoveryService.primaryArtistName(seedParsed.artist),
        );
      }
      if (allowOnline) {
        final query = seedParsed.artist.isNotEmpty
            ? '${DiscoveryService.primaryArtistName(seedParsed.artist)} similar songs'
            : '${seedParsed.title} similar songs';
        final radio = await safeFetchRadio(query, limit: 10);
        discoveryPool = radio
            .where(
              (r) =>
                  _normKey(r) != seedKey &&
                  !recentTrackKeys.contains(_normKey(r)) &&
                  !taste.isDisliked(r),
            )
            .toList();
      }
    } else if (!forceOfflineOnly &&
        parsedPrompt != null &&
        userPrompt != null) {
      // 3. Natural-language prompt matching local cuts + online discovery
      final terms = userPrompt
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .where((w) => w.length >= 3)
          .toList();
      final localPromptHits = collection.where((e) {
        final hay =
            '${songDisplayName(e)} ${genreOf(e) ?? ''} ${albumOf(e) ?? ''}'
                .toLowerCase();
        return terms.any(hay.contains);
      }).toList();
      if (localPromptHits.isNotEmpty) {
        familiarPool = filterFresh(rankByTaste(localPromptHits));
      }
      if (allowOnline && parsedPrompt.discoveryQuery != null) {
        final radio = await safeFetchRadio(
          parsedPrompt.discoveryQuery!,
          limit: 10,
        );
        discoveryPool = radio
            .where(
              (r) =>
                  !recentTrackKeys.contains(_normKey(r)) &&
                  !taste.isDisliked(r),
            )
            .toList();
      }
    }

    // Supplement thin prompt matches (<4 total candidates) with the resolved vibe
    // so prompts never collapse into a 1-track set when offline or sparse.
    final promptHitsSeed = List<String>.from(familiarPool);
    final needsVibeFill =
        (familiarPool.length + discoveryPool.length) < 4 &&
        activeSeedPlaylist == null &&
        activeSeedTrack == null;
    if (needsVibeFill) {
      final preservedTitle = parsedPrompt?.title;
      switch (effectiveVibe) {
        case DjVibe.offlineRoadMix:
          familiarPool = filterFresh(rankByTaste(_dedupePool(offlineTracks)));
          if (familiarPool.length > 10) {
            familiarPool = List<String>.from(familiarPool.take(14))
              ..shuffle(rng);
          }
          title = 'Offline Road Mix';
          break;

        case DjVibe.heavyRotation:
          final ranked = rankByTaste(collection);
          final topSlice = filterFresh(ranked.take(18).toList());
          familiarPool = List<String>.from(topSlice.take(12))..shuffle(rng);
          if (allowOnline && collection.length < 10) {
            final seed = topArtists.isNotEmpty
                ? '${topArtists.first.artist} similar songs'
                : _timeOfDayDiscoveryQuery(hour);
            discoveryPool = await safeFetchRadio(seed, limit: 8);
          }
          title = 'Heavy Rotation';
          break;

        case DjVibe.deepCuts:
          final aged = List<String>.from(collection);
          final ageScores = <String, int>{
            for (final e in aged)
              e:
                  (taste.daysSinceLastPlayed(e) ?? 999) -
                  (playCounts[e] ?? 0) * 2,
          };
          aged.sort((a, b) => (ageScores[b] ?? 0).compareTo(ageScores[a] ?? 0));
          familiarPool = filterFresh(aged.take(22).toList())..shuffle(rng);
          if (allowOnline && collection.length < 10) {
            discoveryPool = await safeFetchRadio(
              _timeOfDayDiscoveryQuery(hour),
              limit: 8,
            );
          }
          title = 'Rediscover Deep Cuts';
          break;

        case DjVibe.artistSpotlight:
          if (topArtists.isNotEmpty) {
            final candidateArtists = topArtists.take(6).toList();
            final chosen =
                candidateArtists[setNumber % candidateArtists.length];
            spotlightArtist = chosen.artist;
            allowSameArtist = true;
            familiarPool = List<String>.from(chosen.tracks)..shuffle(rng);
            if (allowOnline) {
              discoveryPool = await safeFetchRadio(
                '${chosen.artist} best songs',
                limit: 8,
              );
            }
            title = '${chosen.artist} Spotlight';
          }
          break;

        case DjVibe.freshDiscoveries:
          final multiSeeds = topArtists.isNotEmpty
              ? (List<String>.from(
                  topArtists.take(6).map((a) => a.artist),
                )..shuffle(rng)).take(3).toList()
              : const <String>[];
          seedArtistNames.addAll(multiSeeds);
          final seedArtist = multiSeeds.isNotEmpty ? multiSeeds.first : null;
          final favGenre = taste.topGenre();
          final fallbackQuery = seedArtist != null
              ? '$seedArtist similar songs'
              : (favGenre != null
                    ? '$favGenre music hits'
                    : _timeOfDayDiscoveryQuery(hour));
          familiarPool = filterFresh(rankByTaste(collection)).take(6).toList();
          if (allowOnline) {
            final radio = await safeFetchMultiSeed(
              multiSeeds,
              fallbackQuery: fallbackQuery,
              limit: 10,
            );
            if (radio.isNotEmpty) {
              final existing = collection.map(_normKey).toSet();
              final brandNew = <String>[];
              for (final r in radio) {
                final k = _normKey(r);
                if (k.isNotEmpty &&
                    !recentTrackKeys.contains(k) &&
                    !existing.contains(k) &&
                    !taste.isDisliked(r)) {
                  brandNew.add(r);
                }
              }
              discoveryPool = brandNew.isNotEmpty ? brandNew : radio;
              title = seedArtist != null
                  ? 'Inspired by $seedArtist'
                  : 'Fresh Picks';
            }
          }
          break;

        case DjVibe.deepFocus:
          final focusMatched = collection.where((e) {
            final energy = DiscoveryService.classifyEnergy(
              e,
              genre: genreOf(e),
            );
            final nameLower = songDisplayName(e).toLowerCase();
            final genreLower = (genreOf(e) ?? '').toLowerCase();
            return energy != TrackEnergy.high ||
                nameLower.contains('slowed') ||
                genreLower.contains('synthwave') ||
                genreLower.contains('soundtrack') ||
                genreLower.contains('classical');
          }).toList();
          familiarPool = filterFresh(
            rankByTaste(focusMatched.length >= 4 ? focusMatched : collection),
          );
          if (familiarPool.length > 10) {
            familiarPool = List<String>.from(familiarPool.take(16))
              ..shuffle(rng);
          }
          title = parsedPrompt?.title ?? 'Deep Focus';
          if (allowOnline && discoveryLevel >= 0.20) {
            final focusSeeds = _extractDistinctSeedArtists(
              familiarPool,
              limit: 3,
              rng: rng,
            );
            seedArtistNames.addAll(focusSeeds);
            discoveryPool = await safeFetchMultiSeed(
              focusSeeds,
              fallbackQuery: 'dark synthwave atmospheric focus instrumental',
              limit: 8,
            );
          }
          break;

        case DjVibe.chillFocus:
        case DjVibe.highEnergy:
        case DjVibe.autoMix:
          final isChill = effectiveVibe == DjVibe.chillFocus;
          final targetEnergy = isChill ? TrackEnergy.chill : TrackEnergy.high;
          final matched = collection.where((e) {
            return DiscoveryService.classifyEnergy(e, genre: genreOf(e)) ==
                targetEnergy;
          }).toList();
          familiarPool = filterFresh(
            rankByTaste(matched.length >= 4 ? matched : collection),
          );
          if (familiarPool.length > 10) {
            familiarPool = List<String>.from(familiarPool.take(14))
              ..shuffle(rng);
          }
          title = isChill ? _chillTitleForHour(hour) : 'High Voltage';
          if (allowOnline && discoveryLevel >= 0.25 && discoveryPool.isEmpty) {
            final q = isChill
                ? 'chill atmospheric indie electronic music'
                : 'upbeat electronic synthwave high energy music';
            discoveryPool = await safeFetchRadio(q, limit: 8);
          }
          break;
      }
      if (promptHitsSeed.isNotEmpty && !forceOfflineOnly) {
        familiarPool = _dedupePool([...promptHitsSeed, ...familiarPool]);
      }
      if (preservedTitle != null && preservedTitle.isNotEmpty) {
        title = preservedTitle;
      }
    }

    // Apply live energy steering override while preserving the pinned seed opener
    if (energyOverride != null) {
      if (activeSeedTrack != null &&
          setNumber == 1 &&
          familiarPool.isNotEmpty &&
          _normKey(familiarPool.first) == _normKey(activeSeedTrack)) {
        familiarPool = [
          familiarPool.first,
          ..._prioritizeEnergy(
            familiarPool.sublist(1),
            energyOverride,
            genreOf,
          ),
        ];
      } else {
        familiarPool = _prioritizeEnergy(familiarPool, energyOverride, genreOf);
      }
      discoveryPool = _prioritizeEnergy(discoveryPool, energyOverride, genreOf);
    }

    // Determine effective discovery ratio respecting Offline Road Mix
    final effectiveDiscovery = effectiveVibe == DjVibe.offlineRoadMix
        ? 0.0
        : (effectiveVibe == DjVibe.freshDiscoveries
              ? max(discoveryLevel, 0.65)
              : (activeSeedTrack != null
                    ? max(discoveryLevel, 0.40)
                    : discoveryLevel));

    var tracks = sequenceEnergyArc(
      familiarPool: familiarPool,
      discoveryPool: discoveryPool,
      discoveryLevel: effectiveDiscovery,
      allowSameArtistBackToBack: allowSameArtist,
      recentArtists: recentArtists,
      maxTracks: 8,
    );

    // Graceful fallback if vibe returned empty
    if (tracks.isEmpty && collection.isNotEmpty) {
      final fallback = filterFresh(rankByTaste(collection))..shuffle(rng);
      tracks = sequenceEnergyArc(
        familiarPool: fallback,
        discoveryPool: const [],
        discoveryLevel: 0.0,
        recentArtists: recentArtists,
        maxTracks: 8,
      );
      title = _timeOfDaySetTitle(hour);
    } else if (tracks.isEmpty && allowOnline) {
      final radio = await safeFetchRadio(
        _timeOfDayDiscoveryQuery(hour),
        limit: 8,
      );
      tracks = radio.take(8).toList();
      title = _timeOfDaySetTitle(hour);
    }

    if (tracks.isEmpty) return null;

    final collectionKeys = collection.map(_normKey).toSet();
    final includesDiscoveries = tracks.any(
      (t) => !collectionKeys.contains(_normKey(t)),
    );

    final firstTrack = tracks.first;
    final firstParsed = splitTrackArtistTitle(firstTrack);
    final firstAlbum = albumOf(firstTrack);
    final firstPlays = playCounts[firstTrack] ?? 0;
    final topGenre = taste.topGenre();
    final periodHabitArtist = taste.topArtistForPeriod(period);
    final periodLabel = TasteProfile.periodDisplayName(period);

    // Compute concise, truthful per-track curator reasons ("Why DJ picked this")
    final trackReasons = <String, String>{};
    final primarySeedArtist = seedArtistNames.isNotEmpty
        ? seedArtistNames.first
        : null;
    for (final t in tracks) {
      final k = _normKey(t);
      if (k.isEmpty) continue;
      final isDiscovery = !collectionKeys.contains(k);
      final plays = playCounts[t] ?? 0;
      final artistLower = _primaryArtistLower(t);
      final g = genreOf(t);
      final daysSince = taste.daysSinceLastPlayed(t);

      String reason;
      if (activeSeedTrack != null && k == _normKey(activeSeedTrack)) {
        reason = 'Session anchor track';
      } else if (activeSeedPlaylist != null && seedPlaylistKeys.contains(k)) {
        reason = 'From $activeSeedPlaylist';
      } else if (isDiscovery) {
        reason = primarySeedArtist != null
            ? 'Similar to $primarySeedArtist'
            : 'Fresh discovery for this vibe';
      } else if (spotlightArtist != null &&
          artistLower.contains(spotlightArtist.toLowerCase())) {
        reason = '$spotlightArtist spotlight';
      } else if (plays >= 4) {
        reason = 'Heavy rotation · $plays plays';
      } else if (effectiveVibe == DjVibe.deepCuts &&
          daysSince != null &&
          daysSince >= 7) {
        reason = 'Untouched for $daysSince days';
      } else if (anchorPlaylists.isNotEmpty &&
          (trackToPlaylists[k]?.any(anchorPlaylists.contains) ?? false)) {
        final shared = trackToPlaylists[k]!.firstWhere(
          anchorPlaylists.contains,
        );
        reason = 'Pairs well via $shared';
      } else if (periodHabitArtist != null &&
          artistLower.contains(periodHabitArtist)) {
        reason = 'Your $periodLabel favorite';
      } else if (energyOverride != null &&
          DiscoveryService.classifyEnergy(t, genre: g) == energyOverride) {
        reason =
            'Tuned to ${DiscoveryService.energyLabel(energyOverride).toLowerCase()} energy';
      } else if (topGenre != null && g != null && g.toLowerCase() == topGenre) {
        reason = 'Matches your $g taste';
      } else if (effectiveVibe == DjVibe.offlineRoadMix) {
        reason = 'Saved offline on device';
      } else if (effectiveVibe == DjVibe.deepFocus) {
        reason = 'Deep focus flow';
      } else {
        reason = 'Curated for ${effectiveVibe.label}';
      }
      trackReasons[k] = reason;
    }

    String commentary = composePersonaCommentary(
      persona: persona,
      vibe: effectiveVibe,
      setTitle: title,
      firstTitle: firstParsed.title,
      firstArtist: firstParsed.artist,
      firstAlbum: firstAlbum,
      firstPlays: firstPlays,
      periodLabel: periodLabel,
      periodHabitArtist: periodHabitArtist,
      topGenre: topGenre,
      consecutiveQuickSkips: taste.consecutiveQuickSkips,
      daysSinceFirst: taste.daysSinceLastPlayed(firstTrack),
      userPrompt: userPrompt,
      seedPlaylistName: activeSeedPlaylist,
      seedTrackTitle: activeSeedTrack != null
          ? splitTrackArtistTitle(activeSeedTrack).title
          : null,
      includesDiscoveries: includesDiscoveries,
      discoveryLevel: effectiveDiscovery,
    );

    // Optional BYOK AI Host upgrade (strict 6s timeout, silent fallback to local commentary)
    if (aiConfig != null && aiConfig.isConfigured) {
      final tasteSummary = [
        if (topArtists.isNotEmpty)
          'Top artists: ${topArtists.take(3).map((a) => a.artist).join(", ")}',
        if (topGenre != null) 'Top genre: $topGenre',
        if (activeSeedPlaylist != null) 'Seed playlist: $activeSeedPlaylist',
        'Time of day: $periodLabel',
        if (taste.consecutiveQuickSkips >= 2) 'Just skipped two tracks quickly',
      ].join('. ');
      final aiLine = await DjAiHost.generateCommentary(
        config: aiConfig,
        personaName: persona.displayName,
        personaStyle: persona.aiStylePrompt,
        setTitle: title,
        firstTrack: songDisplayName(firstTrack),
        sampleTracks: tracks.skip(1).take(4).map(songDisplayName).toList(),
        tasteSummary: tasteSummary,
        userPrompt: userPrompt,
      );
      if (aiLine != null) {
        commentary = aiLine;
      }
    }

    final subtitle = activeSeedPlaylist != null
        ? '${tracks.length} tracks · Seeded from $activeSeedPlaylist'
        : (includesDiscoveries
              ? '${tracks.length} tracks · ${persona.displayName} mix with fresh picks'
              : '${tracks.length} tracks · ${persona.displayName} from your library');

    return DjSet(
      id: 'dj_${DateTime.now().millisecondsSinceEpoch}_$setNumber',
      vibe: effectiveVibe,
      persona: persona,
      title: title,
      subtitle: subtitle,
      commentary: commentary,
      tracks: tracks,
      includesDiscoveries: includesDiscoveries,
      spotlightArtist: spotlightArtist,
      userPrompt: userPrompt?.trim().isNotEmpty == true
          ? userPrompt!.trim()
          : null,
      seedPlaylistName: activeSeedPlaylist,
      seedTrackEntry: activeSeedTrack,
      energyOverride: energyOverride,
      trackReasons: trackReasons,
      createdAt: DateTime.now(),
    );
  }

  /// Composes authentic, data-backed host commentary tailored to the chosen persona
  /// and real local listener facts (skip pivots, play counts, albums, genres, habits).
  static String composePersonaCommentary({
    required DjPersona persona,
    required DjVibe vibe,
    required String setTitle,
    required String firstTitle,
    required String firstArtist,
    String? firstAlbum,
    int firstPlays = 0,
    required String periodLabel,
    String? periodHabitArtist,
    String? topGenre,
    int consecutiveQuickSkips = 0,
    int? daysSinceFirst,
    String? userPrompt,
    String? seedPlaylistName,
    String? seedTrackTitle,
    bool includesDiscoveries = false,
    double discoveryLevel = 0.35,
  }) {
    final trackRef = firstArtist.isNotEmpty
        ? '$firstTitle by $firstArtist'
        : firstTitle;
    final albumBit = (firstAlbum != null && firstAlbum.isNotEmpty)
        ? ' off $firstAlbum'
        : '';

    if (seedPlaylistName != null && seedPlaylistName.trim().isNotEmpty) {
      final pl = seedPlaylistName.trim();
      switch (persona) {
        case DjPersona.noir:
          return 'Pulling threads from "$pl" with matching picks around it. Starting with $trackRef$albumBit.';
        case DjPersona.pulse:
          return 'Locked onto "$pl" and mixing fresh cuts into the run. Opening with $trackRef.';
        case DjPersona.echo:
          return 'Anchored to "$pl" playlist DNA. Sequence opens with $trackRef.';
      }
    }

    if (seedTrackTitle != null && seedTrackTitle.trim().isNotEmpty) {
      final st = seedTrackTitle.trim();
      switch (persona) {
        case DjPersona.noir:
          return 'Building an endless tunnel out of "$st". Setting the needle on $trackRef$albumBit.';
        case DjPersona.pulse:
          return 'Launching custom radio around "$st". First up: $trackRef.';
        case DjPersona.echo:
          return 'Acoustic neighborhood mapped from "$st". Opening with $trackRef.';
      }
    }

    if (userPrompt != null && userPrompt.trim().isNotEmpty) {
      final p = userPrompt.trim();
      switch (persona) {
        case DjPersona.noir:
          return 'Built a bespoke set for "$p". Opening with $trackRef$albumBit.';
        case DjPersona.pulse:
          return 'Locked in your "$p" request. Starting hot with $trackRef.';
        case DjPersona.echo:
          return 'Session tuned to "$p". Sequence begins with $trackRef.';
      }
    }

    if (consecutiveQuickSkips >= 2) {
      switch (persona) {
        case DjPersona.noir:
          return 'Not feeling that last run. Clearing the room with $trackRef$albumBit.';
        case DjPersona.pulse:
          return 'Message received on those quick skips. Switching lanes into $trackRef.';
        case DjPersona.echo:
          return 'Pivoting tempo after recent skips. Resetting with $trackRef.';
      }
    }

    if (vibe == DjVibe.offlineRoadMix) {
      switch (persona) {
        case DjPersona.noir:
          return 'No signal needed. Pulling local records from your device, starting with $trackRef.';
        case DjPersona.pulse:
          return 'All offline downloads ready to roll. First up: $trackRef.';
        case DjPersona.echo:
          return '100% local library sequence. Opening track: $trackRef.';
      }
    }

    if (vibe == DjVibe.deepFocus) {
      switch (persona) {
        case DjPersona.noir:
          return 'Keeping the room locked in for long focus runs. Starting with $trackRef$albumBit.';
        case DjPersona.pulse:
          return 'Zero distractions, steady pulse. Locking in with $trackRef.';
        case DjPersona.echo:
          return 'Deep focus sequence balanced for unbroken flow. Opening with $trackRef.';
      }
    }

    if (vibe == DjVibe.deepCuts &&
        daysSinceFirst != null &&
        daysSinceFirst >= 7) {
      switch (persona) {
        case DjPersona.noir:
          return 'You have not spun $trackRef in $daysSinceFirst days. Time to bring it back.';
        case DjPersona.pulse:
          return 'Pulling a forgotten favorite out of the vault: $trackRef, untouched for $daysSinceFirst days.';
        case DjPersona.echo:
          return 'Rediscovery sequence. Revisiting $trackRef after $daysSinceFirst quiet days.';
      }
    }

    if (firstPlays >= 3 && vibe == DjVibe.heavyRotation) {
      switch (persona) {
        case DjPersona.noir:
          return 'You already spun $firstTitle $firstPlays times on $periodLabel. Keeping $trackRef$albumBit right up front.';
        case DjPersona.pulse:
          return '$firstPlays replays and counting. Running back $trackRef right at the top of this set.';
        case DjPersona.echo:
          return 'High-affinity rotation ($firstPlays plays). Opening with $trackRef$albumBit.';
      }
    }

    if (includesDiscoveries && discoveryLevel >= 0.45) {
      final genreHint = topGenre != null ? ' around your $topGenre streak' : '';
      switch (persona) {
        case DjPersona.noir:
          return 'Sneaking fresh finds into your rotation$genreHint. Opening with $trackRef.';
        case DjPersona.pulse:
          return 'Turning the discovery dial up$genreHint. First spin: $trackRef.';
        case DjPersona.echo:
          return 'Discovery blend calibrated$genreHint. Starting sequence with $trackRef.';
      }
    }

    if (periodHabitArtist != null &&
        firstArtist.toLowerCase().contains(periodHabitArtist)) {
      switch (persona) {
        case DjPersona.noir:
          return 'Your $periodLabel usually lean toward $firstArtist. Setting the needle on $firstTitle$albumBit.';
        case DjPersona.pulse:
          return '$firstArtist always hits different on $periodLabel. Kicking off with $firstTitle.';
        case DjPersona.echo:
          return 'Matched to your $periodLabel pattern. Opening with $trackRef.';
      }
    }

    switch (persona) {
      case DjPersona.noir:
        return 'Cueing up $setTitle for your $periodLabel. Starting with $trackRef$albumBit.';
      case DjPersona.pulse:
        return 'Fresh $setTitle run ready. Dropping $trackRef first to set the pace.';
      case DjPersona.echo:
        return '$setTitle sequence assembled. Beginning with $trackRef$albumBit.';
    }
  }

  /// Generates 1-4 personalized Daily Mixes purely from local collection & taste.
  static List<DailyMix> buildDailyMixes({
    required List<String> offlineTracks,
    required List<String> likedTracks,
    required List<String> playlistTracks,
    required Map<String, int> playCounts,
    required List<({String artist, List<String> tracks})> topArtists,
  }) {
    final all = _dedupePool([
      ...offlineTracks,
      ...likedTracks,
      ...playlistTracks,
    ]);
    if (all.length < 3) return const [];

    final mixes = <DailyMix>[];

    if (topArtists.length >= 2) {
      final cluster1Artists = topArtists.take(3).toList();
      final cluster1Tracks = _dedupePool(
        cluster1Artists.expand((a) => a.tracks),
      );
      if (cluster1Tracks.length >= 2) {
        final names = cluster1Artists.map((a) => a.artist).take(2).join(', ');
        mixes.add(
          DailyMix(
            id: 'studio_mix_1',
            title: 'Studio Mix 1',
            subtitle: '$names and more',
            tracks: cluster1Tracks.take(20).toList(),
            seedTag: 'mix_1_$names',
          ),
        );
      }
    }

    if (topArtists.length >= 5) {
      final cluster2Artists = topArtists.skip(3).take(3).toList();
      final cluster2Tracks = _dedupePool(
        cluster2Artists.expand((a) => a.tracks),
      );
      if (cluster2Tracks.length >= 2) {
        final names = cluster2Artists.map((a) => a.artist).take(2).join(', ');
        mixes.add(
          DailyMix(
            id: 'studio_mix_2',
            title: 'Studio Mix 2',
            subtitle: '$names and more',
            tracks: cluster2Tracks.take(20).toList(),
            seedTag: 'mix_2_$names',
          ),
        );
      }
    }

    final played = all.where((e) => (playCounts[e] ?? 0) > 0).toList()
      ..sort((a, b) => (playCounts[b] ?? 0).compareTo(playCounts[a] ?? 0));
    if (played.length >= 3) {
      mixes.add(
        DailyMix(
          id: 'heavy_rotation_mix',
          title: 'Heavy Rotation',
          subtitle: 'Songs you replay the most',
          tracks: played.take(20).toList(),
          seedTag: 'heavy_rotation_mix',
        ),
      );
    }

    final offlinePool = _dedupePool(offlineTracks);
    if (offlinePool.length >= 3) {
      mixes.add(
        DailyMix(
          id: 'offline_essentials',
          title: 'Offline Essentials',
          subtitle: '${offlinePool.length} ready with no internet',
          tracks: offlinePool.take(25).toList(),
          seedTag: 'offline_essentials_mix',
        ),
      );
    }

    if (all.length >= 6) {
      final rediscover = List<String>.from(all)
        ..sort((a, b) => (playCounts[a] ?? 0).compareTo(playCounts[b] ?? 0));
      mixes.add(
        DailyMix(
          id: 'rediscover',
          title: 'Rediscover Mix',
          subtitle: 'Quiet gems waiting in your library',
          tracks: rediscover.take(20).toList(),
          seedTag: 'rediscover_mix',
        ),
      );
    }

    return mixes.take(4).toList();
  }

  /// Aggregates local play counts, listening duration, and top genre into Muse Pulse insights.
  static ListeningStats computeStats({
    required Map<String, int> playCounts,
    required int totalListenSeconds,
    required List<int> hourBuckets,
    required int offlineCount,
    required int likedCount,
    required int playlistCount,
    String? topGenre,
    Set<String>? knownLibraryPaths,
  }) {
    final normalizedBuckets = List<int>.generate(
      24,
      (i) => i < hourBuckets.length ? max(0, hourBuckets[i]) : 0,
    );

    int totalPlays = 0;
    final trackRows = <({String entry, int plays})>[];
    final artistPlays = <String, int>{};
    final artistDisplay = <String, String>{};
    final artistSample = <String, String>{};

    for (final kv in playCounts.entries) {
      if (kv.value <= 0) continue;
      if (!kv.key.startsWith('TITLE:')) {
        final exists = knownLibraryPaths != null
            ? knownLibraryPaths.contains(kv.key)
            : File(kv.key).existsSync();
        if (!exists) continue;
      }
      totalPlays += kv.value;
      trackRows.add((entry: kv.key, plays: kv.value));

      final parsed = splitTrackArtistTitle(kv.key);
      if (parsed.artist.isNotEmpty) {
        final primary = parsed.artist
            .split(RegExp(r',|&|\bfeat\.?\b|\bft\.?\b', caseSensitive: false))
            .first
            .trim();
        if (primary.length >= 2) {
          final key = primary.toLowerCase();
          artistDisplay.putIfAbsent(key, () => primary);
          artistSample.putIfAbsent(key, () => kv.key);
          artistPlays[key] = (artistPlays[key] ?? 0) + kv.value;
        }
      }
    }

    trackRows.sort((a, b) => b.plays.compareTo(a.plays));
    final topArtists =
        artistPlays.entries
            .map(
              (e) => (
                artist: artistDisplay[e.key]!,
                plays: e.value,
                sampleTrack: artistSample[e.key],
              ),
            )
            .toList()
          ..sort((a, b) => b.plays.compareTo(a.plays));

    int peakHour = 21;
    int maxBucket = -1;
    for (int h = 0; h < 24; h++) {
      if (normalizedBuckets[h] > maxBucket) {
        maxBucket = normalizedBuckets[h];
        peakHour = h;
      }
    }

    final peakPeriodLabel = maxBucket <= 0
        ? 'Not enough data yet'
        : _periodLabelForHour(peakHour);

    return ListeningStats(
      totalListenSeconds: max(0, totalListenSeconds),
      totalPlays: totalPlays,
      uniqueTracksPlayed: trackRows.length,
      topArtists: topArtists.take(5).toList(),
      topTracks: trackRows.take(5).toList(),
      hourBuckets: normalizedBuckets,
      peakPeriodLabel: peakPeriodLabel,
      peakHour: peakHour,
      offlineCount: offlineCount,
      likedCount: likedCount,
      playlistCount: playlistCount,
      topGenre: topGenre,
    );
  }

  static String _chillTitleForHour(int hour) {
    if (hour >= 21 || hour < 5) return 'Late Night Studio';
    if (hour < 12) return 'Morning Acoustic';
    return 'Studio Focus';
  }

  static String _timeOfDaySetTitle(int hour) {
    if (hour >= 5 && hour < 12) return 'Morning Warmup';
    if (hour >= 12 && hour < 17) return 'Afternoon Flow';
    if (hour >= 17 && hour < 21) return 'Evening Session';
    return 'Late Night Session';
  }

  static String _timeOfDayDiscoveryQuery(int hour) {
    if (hour >= 5 && hour < 12) return 'indie acoustic morning playlist songs';
    if (hour >= 12 && hour < 17) return 'electronic indie focus music';
    if (hour >= 17 && hour < 21) return 'modern synthpop chill hits';
    return 'late night synthwave ambient chill music';
  }

  static String _periodLabelForHour(int hour) {
    if (hour >= 5 && hour < 12) return 'Morning listener';
    if (hour >= 12 && hour < 17) return 'Afternoon listener';
    if (hour >= 17 && hour < 21) return 'Evening listener';
    return 'Late-night listener';
  }
}
