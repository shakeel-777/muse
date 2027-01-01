import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart' as audio_session;
import 'package:audioplayers/audioplayers.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../services/audio_fx_service.dart';
import '../services/audio_handler.dart';
import '../services/discovery_service.dart';
import '../services/dj_ai_host.dart';
import '../services/dj_service.dart';
import '../services/import_service.dart';
import '../services/lan_sync_service.dart';
import '../services/metadata_service.dart';
import '../services/stream_proxy_service.dart';
import '../services/wifi_jam_service.dart';
import '../services/youtube_service.dart';

part 'muse_controller_dj.dart';
part 'muse_controller_library.dart';
part 'muse_controller_playback.dart';

enum LibrarySort { recent, titleAsc }

class BatchDownloadState {
  final bool active;
  final bool paused;
  final String label;
  final int total;
  final int completed;
  final int skipped;
  final List<ImportedTrack> failed;
  final String currentTrack;

  const BatchDownloadState({
    this.active = false,
    this.paused = false,
    this.label = '',
    this.total = 0,
    this.completed = 0,
    this.skipped = 0,
    this.failed = const [],
    this.currentTrack = '',
  });

  int get processed => completed + skipped + failed.length;
  double get progress => total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;
  bool get hasSummary => !active && total > 0;

  BatchDownloadState copyWith({
    bool? active,
    bool? paused,
    String? label,
    int? total,
    int? completed,
    int? skipped,
    List<ImportedTrack>? failed,
    String? currentTrack,
  }) {
    return BatchDownloadState(
      active: active ?? this.active,
      paused: paused ?? this.paused,
      label: label ?? this.label,
      total: total ?? this.total,
      completed: completed ?? this.completed,
      skipped: skipped ?? this.skipped,
      failed: failed ?? this.failed,
      currentTrack: currentTrack ?? this.currentTrack,
    );
  }
}

class MuseController extends ChangeNotifier {
  static final MuseController instance = MuseController();

  final bool enableAudio;
  final String? artCacheDirOverride;
  AudioPlayer? _player;
  AudioPlayer? _crossfadePlayer;
  MyAudioHandler? audioHandler;
  final LanSyncService lanSync = LanSyncService();
  final WiFiJamService wifiJam = WiFiJamService();

  /// High-frequency position stream isolated from [notifyListeners] to prevent
  /// 5x/sec full-app widget rebuilds during playback.
  final ValueNotifier<Duration> positionNotifier = ValueNotifier(Duration.zero);

  /// Live buffered progress fraction (0.0..1.0) isolated from [notifyListeners]
  /// so waveform and mini-player bars repaint without full screen rebuilds.
  final ValueNotifier<double> _bufferedFractionNotifier = ValueNotifier(0.0);
  ValueNotifier<double> get bufferedFractionNotifier =>
      _bufferedFractionNotifier;

  /// Isolated theme mode notifier so [MaterialApp] only rebuilds on theme toggle.
  final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(
    ThemeMode.dark,
  );

  final Random _rng = Random();
  bool _disposed = false;
  bool _loopSeekInFlight = false;

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  void _notify() => notifyListeners();

  MuseController({this.enableAudio = true, this.artCacheDirOverride});

  AudioPlayer _createConfiguredPlayer() {
    final p = AudioPlayer();
    // Use TimerPositionUpdater instead of default FramePositionUpdater so
    // position updates keep firing smoothly when the Android screen turns off
    // (VSync halts on screen-off, which otherwise causes false stall timeouts!).
    p.positionUpdater = TimerPositionUpdater(
      interval: const Duration(milliseconds: 250),
      getPosition: p.getCurrentPosition,
    );
    return p;
  }

  AudioPlayer get player => _player ??= _createConfiguredPlayer();
  AudioPlayer get _crossfade => _crossfadePlayer ??= _createConfiguredPlayer();

  // Playback state
  PlayerState _playerState = PlayerState.stopped;
  Duration _duration = Duration.zero;
  String? _nowPlayingTitle;
  String? _nowPlayingPath;
  String? _nowPlayingArtist;
  String? _currentStreamEntry;
  Video? _currentStreamVideo;
  bool _isBuffering = false;
  bool _isCurrentTrackStream = false;
  bool _needsResumeLoad = false;
  Duration _savedResumePosition = Duration.zero;
  String? _playbackError;

  // Controls & preferences
  bool _shuffle = false;
  bool _repeat = false;
  int _crossfadeSeconds = 3; // 0 = Off, 3, 5, 8, 12
  bool _crossfadeActive = false;
  bool _autoplayEnabled = true;
  bool _autoplayFetching = false;
  StreamQuality _streamQuality = StreamQuality.balanced;
  bool _adaptiveQualityEnabled = true;
  bool _prebufferNextEnabled = true;
  bool _loudnessNormEnabled = true;
  StreamQuality? _activeStreamQuality;
  int? _activeStreamBitrateKbps;
  bool _playingFromTempCache = false;
  bool _adaptiveSteppedDown = false;
  bool _proxyBufferListenerBound = false;
  int _lastStreamBufferBand = 0;
  final Set<String> _warmTempVideoIds = {};
  int? _plannedShuffleLocalNext;
  int? _plannedShuffleStreamNext;
  List<String> _extraMusicFolders = [];
  NativeEqState _eqState = const NativeEqState();
  bool _onboardingDismissed = false;
  final Map<String, Set<String>> _jamVotes = {};
  double _volume = 1.0;
  bool _isMuted = false;
  double _playbackRate = 1.0;
  Duration? _loopStart;
  Duration? _loopEnd;
  bool _showInspector = true;
  int _inspectorTab = 0; // 0 = Now Playing, 1 = Lyrics, 2 = Up Next
  ThemeMode _themeMode = ThemeMode.dark;
  LibrarySort _librarySort = LibrarySort.recent;

  // Muse DJ 3.0 state
  bool _djActive = false;
  bool _djLoading = false;
  bool _djRefilling = false;
  Future<bool>? _djRefillFuture;
  DjPersona _djPersona = DjPersona.noir;
  double _djDiscoveryLevel = 0.35;
  DjAiConfig _djAiConfig = const DjAiConfig();
  DjSet? _currentDjSet;
  int _djSetNumber = 0;
  int _djQueuedSetNumber = 0;
  int _djRequestId = 0;
  bool _djLockVibe = false;
  DjVibe? _djLockedVibe;
  String? _djActivePrompt;
  String? _djSeedPlaylist;
  String? _djPendingSeedPlaylist;
  String? _djSeedTrack;
  TrackEnergy? _djEnergyOverride;
  final Map<String, String> _djTrackReasons = {};
  final List<DjVibe> _recentDjVibes = [];
  final Set<String> _recentDjTrackKeys = {};
  final List<({int queueStartIndex, int setNumber, DjSet set})>
  _djSetBoundaries = [];
  final Map<String, bool> _djFeedbackByTrack = {};
  String? _lastDjFeedbackKey;
  bool? _lastDjFeedbackPositive;
  DateTime? _lastDjFeedbackAt;
  String? _djFeedbackBanner;
  Timer? _djFeedbackBannerTimer;
  TasteProfile _tasteProfile = TasteProfile();
  String? _activeSignalKey;
  bool _completionRecordedForActive = false;

  // Private local listening insights (zero telemetry)
  int _totalListenSeconds = 0;
  int _unsavedListenSeconds = 0;
  int _listenMsAccum = 0;
  Duration? _lastPosTick;
  List<int> _hourBuckets = List<int>.filled(24, 0);

  // Queues: _localQueue holds local file paths AND portable 'TITLE:Artist - Song' entries
  List<String> _localQueue = [];
  int _localQueueIndex = -1;
  List<Video> _streamQueue = [];
  int _streamQueueIndex = -1;
  int _playRequestId = 0;

  // Background prefetch in-flight dedupe
  final Set<String> _prefetchingKeys = {};

  // High-speed in-memory caches eliminating synchronous disk stat() in build()
  final Set<String> _existingArtFiles = {};
  final Set<String> _knownLibraryPaths = {};
  final Map<String, String> _localNormIndex = {};
  List<({String artist, List<String> tracks})>? _cachedTopArtists;
  List<DailyMix>? _cachedDailyMixes;
  List<String>? _cachedMostPlayed;
  ListeningStats? _cachedListeningStats;
  final Map<String, List<String>> _artistTracksCache = {};
  int _libraryLoadGen = 0;

  // Wi-Fi Jam opaque token mapping (never expose raw host paths to LAN guests)
  final Map<String, String> _jamTokenToEntry = {};
  final Map<String, String> _jamEntryToToken = {};
  int _jamTokenCounter = 0;

  // Debounced preference writes for continuous sliders & throttled download UI
  final Map<String, Timer> _prefsDebounceTimers = {};
  DateTime _lastDownloadNotify = DateTime.fromMillisecondsSinceEpoch(0);

  // Data collections
  List<String> _recentlyPlayed = [];
  Set<String> _likedSongs = {};
  List<String> _playlists = [];
  final Map<String, List<String>> _playlistTracks = {};
  final Map<String, String> _playlistSourceUrls = {};
  final Map<String, int> _playCounts = {};
  List<File> _librarySongs = [];
  bool _libraryLoading = false;
  String? _musicDir;
  String? _artCacheDir;
  final Map<String, double> _downloadProgress = {};
  final Set<String> _downloadingEntries = {};
  final Map<String, TrackMetadata> _trackMetadata = {};
  bool _metadataEnriching = false;
  http.Client? _metadataClient;
  final List<String> _pendingMetadataEntries = [];

  // Batch download state
  BatchDownloadState _batchDownload = const BatchDownloadState();
  bool _batchCancelled = false;
  bool _batchPaused = false;
  String? _batchTargetPlaylist;
  bool _batchUpdateLiked = false;

  // Sleep timer (with gentle 10-second volume fade-out + end-of-track mode)
  Timer? _sleepTimer;
  int _sleepSecondsLeft = 0;
  bool _sleepEndOfTrack = false;

  // Artwork palette
  Color _artPrimary = const Color(0xFFF5B73B);
  Color _artSecondary = const Color(0xFF18181E);
  String? _lastPalettePath;

  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<void>? _completeSub;
  StreamSubscription<AudioEvent>? _eventErrorSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  audio_session.AudioSession? _audioSession;
  StreamSubscription<audio_session.AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _noisySub;
  Timer? _stallTimer;
  Timer? _prefetchDelayTimer;
  Duration _lastObservedPlayPos = Duration.zero;
  DateTime _lastPosAdvanceAt = DateTime.now();
  DateTime? _bufferingStartedAt;
  DateTime? _lastNativeErrorAt;
  int _streamRecoveryAttempts = 0;
  int _consecutiveStreamFailures = 0;
  bool _recoveringStream = false;
  int _recoveryGen = 0;
  bool _trackTransitioning = false;
  bool _deckACompletedDuringCrossfade = false;
  bool _isOffline = false;
  Set<ConnectivityResult> _lastConnectivity = const {};
  bool _waitingForNetworkResume = false;
  Duration _networkResumePos = Duration.zero;
  bool _wakeLockHeld = false;
  bool _wakeLockDesired = false;
  bool _interruptedByAudioFocus = false;
  bool _resumeAfterAudioInterruption = false;
  bool _audioDucked = false;
  bool _seekInFlight = false;
  bool _startSeekInFlight = false;
  bool _handlingComplete = false;
  DateTime _trackStartedAt = DateTime.fromMillisecondsSinceEpoch(0);
  Duration? _pendingSeekTarget;
  Duration? _pendingStartSeek;
  DateTime? _seekGuardUntil;
  int _crossfadeGen = 0;
  int _crossfadeTriggeredReqId = -1;
  int _volumeRampGen = 0;
  bool _initialized = false;

  static final AudioContext _androidNoFocusContext = AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: true,
      contentType: AndroidContentType.music,
      usageType: AndroidUsageType.media,
      audioFocus: AndroidAudioFocus.none,
    ),
  );

  // Public getters
  bool get isPlaying => _playerState == PlayerState.playing;
  Duration get position => positionNotifier.value;
  Duration get duration => _duration;
  String? get nowPlayingTitle => _nowPlayingTitle;
  String? get nowPlayingPath => _nowPlayingPath;
  String? get nowPlayingArtist => _nowPlayingArtist;
  Video? get currentStreamVideo => _currentStreamVideo;
  bool get isBuffering => _isBuffering;
  bool get isRecoveringStream => _recoveringStream;
  bool get isTrackTransitioning => _trackTransitioning;
  bool get isCrossfadeActive => _crossfadeActive;
  int get localQueueIndex => _localQueueIndex;
  bool isLiked(String key) => key.isNotEmpty && _likedSongs.contains(key);
  double? downloadProgressFor(String videoId) => _downloadProgress[videoId];
  bool get waitingForNetwork => _waitingForNetworkResume;
  bool get hasNextTrack =>
      (_localQueue.isNotEmpty &&
          (_localQueueIndex + 1 < _localQueue.length ||
              (_shuffle && _localQueue.length > 1) ||
              _repeat ||
              (_autoplayEnabled && !_isOffline) ||
              _djActive)) ||
      (_streamQueue.isNotEmpty &&
          (_streamQueueIndex + 1 < _streamQueue.length ||
              (_shuffle && _streamQueue.length > 1) ||
              _repeat ||
              (_autoplayEnabled && !_isOffline)));
  String? get playbackError => _playbackError;
  bool get hasTrack => _nowPlayingTitle != null;
  bool get isStreamMode =>
      _isCurrentTrackStream ||
      (_localQueue.isEmpty && _streamQueue.isNotEmpty) ||
      (_nowPlayingPath != null &&
          (_nowPlayingPath!.startsWith('STREAM:') ||
              _nowPlayingPath!.startsWith('TITLE:')));

  bool get shuffle => _shuffle;
  bool get repeat => _repeat;
  bool get crossfadeEnabled => _crossfadeSeconds > 0;
  int get crossfadeSeconds => _crossfadeSeconds;
  bool get autoplayEnabled => _autoplayEnabled;
  StreamQuality get streamQuality => _streamQuality;
  bool get adaptiveQualityEnabled => _adaptiveQualityEnabled;
  bool get prebufferNextEnabled => _prebufferNextEnabled;
  bool get loudnessNormEnabled => _loudnessNormEnabled;

  StreamQuality _resolveEffectiveStreamQuality() {
    if (!_adaptiveQualityEnabled) return _streamQuality;
    return LocalStreamProxy.instance.effectiveQualityFor(_streamQuality);
  }

  static int _nominalBitrateKbps(StreamQuality quality) {
    switch (quality) {
      case StreamQuality.dataSaver:
        return 64;
      case StreamQuality.balanced:
        return 128;
      case StreamQuality.high:
        return 160;
    }
  }

  bool _isVideoWarmOrCached(String videoId) {
    if (videoId.isEmpty) return false;
    if (_warmTempVideoIds.contains(videoId)) return true;
    final effQ = _resolveEffectiveStreamQuality();
    if (LocalStreamProxy.instance.hasWarmHead(videoId, effQ)) return true;
    if (effQ != _streamQuality &&
        LocalStreamProxy.instance.hasWarmHead(videoId, _streamQuality)) {
      return true;
    }
    return false;
  }

  /// True when the immediate next track is already local, cached in temp storage,
  /// or has a warm RAM head in [LocalStreamProxy] for zero-gap playback.
  /// Pure O(1) in-memory check (zero synchronous disk I/O in widget builds).
  bool get isNextTrackReady {
    if (!hasTrack) return false;
    if (_localQueue.isNotEmpty) {
      int? nextIdx;
      if (_localQueueIndex < 0 || _localQueueIndex >= _localQueue.length) {
        nextIdx = 0;
      } else if (_djActive) {
        final cand = _localQueueIndex + 1;
        nextIdx = cand < _localQueue.length ? cand : null;
      } else if (_repeat) {
        nextIdx = _localQueueIndex;
      } else if (_shuffle) {
        if (_localQueue.length == 1) {
          nextIdx = 0;
        } else if (_plannedShuffleLocalNext != null &&
            _plannedShuffleLocalNext! >= 0 &&
            _plannedShuffleLocalNext! < _localQueue.length &&
            _plannedShuffleLocalNext != _localQueueIndex) {
          nextIdx = _plannedShuffleLocalNext;
        }
      } else {
        final cand = _localQueueIndex + 1;
        nextIdx = cand < _localQueue.length ? cand : null;
      }
      if (nextIdx == null || nextIdx < 0 || nextIdx >= _localQueue.length) {
        return false;
      }
      final nextEntry = _localQueue[nextIdx];
      if (!nextEntry.startsWith('TITLE:') && !nextEntry.startsWith('STREAM:')) {
        if (_knownLibraryPaths.contains(nextEntry)) return true;
        if (isTempStreamCachePath(nextEntry)) return false;
        return nextEntry.isNotEmpty;
      }
      if (nextEntry.startsWith('TITLE:')) {
        final q = nextEntry.substring(6).trim();
        if (findLocalMatchForQuery(q) != null) return true;
        final cachedVideo = YouTubeService.lookupCachedVideoForQuery(q);
        if (cachedVideo == null) return false;
        return _isVideoWarmOrCached(cachedVideo.id.value);
      }
      return false;
    }
    if (_streamQueue.isNotEmpty) {
      int? nextIdx;
      if (_streamQueueIndex < 0 || _streamQueueIndex >= _streamQueue.length) {
        nextIdx = 0;
      } else if (_repeat) {
        nextIdx = _streamQueueIndex;
      } else if (_shuffle) {
        if (_streamQueue.length == 1) {
          nextIdx = 0;
        } else if (_plannedShuffleStreamNext != null &&
            _plannedShuffleStreamNext! >= 0 &&
            _plannedShuffleStreamNext! < _streamQueue.length &&
            _plannedShuffleStreamNext != _streamQueueIndex) {
          nextIdx = _plannedShuffleStreamNext;
        }
      } else {
        final cand = _streamQueueIndex + 1;
        nextIdx = cand < _streamQueue.length ? cand : null;
      }
      if (nextIdx == null || nextIdx < 0 || nextIdx >= _streamQueue.length) {
        return false;
      }
      final nextVideo = _streamQueue[nextIdx];
      if (isVideoDownloaded(nextVideo)) return true;
      return _isVideoWarmOrCached(nextVideo.id.value);
    }
    return false;
  }

  /// Concise studio signal and buffer status label for Now Playing and Dock badges.
  String get streamHealthLabel {
    if (!hasTrack) return '';
    if (_waitingForNetworkResume) return 'Waiting for network';
    if (_recoveringStream) return 'Reconnecting';
    if (_isBuffering) return 'Buffering';
    if (!_isCurrentTrackStream) return 'Offline · Local';

    final effectiveQ = _activeStreamQuality ?? _resolveEffectiveStreamQuality();
    final kbps = _activeStreamBitrateKbps ?? _nominalBitrateKbps(effectiveQ);
    if (_adaptiveSteppedDown ||
        (_adaptiveQualityEnabled &&
            effectiveQ == StreamQuality.dataSaver &&
            _streamQuality != StreamQuality.dataSaver)) {
      return 'Auto Saver · ${kbps}k';
    }
    if (_playingFromTempCache || _bufferedFractionNotifier.value >= 0.85) {
      return 'Buffered · ${kbps}k';
    }
    if (_bufferedFractionNotifier.value > 0.0) {
      return 'Streaming · ${kbps}k';
    }
    return 'Stream · ${kbps}k';
  }

  List<String> get extraMusicFolders => List.unmodifiable(_extraMusicFolders);
  NativeEqState get eqState => _eqState;
  bool get onboardingDismissed => _onboardingDismissed;
  bool get showDayOneOnboarding =>
      !_onboardingDismissed &&
      _librarySongs.isEmpty &&
      _likedSongs.isEmpty &&
      _playlists.isEmpty;
  bool get isDjActive => _djActive;
  bool get djLoading => _djLoading;
  bool get djRefilling => _djRefilling;
  DjPersona get djPersona => _djPersona;
  double get djDiscoveryLevel => _djDiscoveryLevel;
  DjAiConfig get djAiConfig => _djAiConfig;
  TasteProfile get tasteProfile => _tasteProfile;
  DjSet? get currentDjSet => _currentDjSet;
  int get djSetNumber => _djSetNumber;
  bool get djLockVibe => _djLockVibe;
  DjVibe? get djLockedVibe => _djLockedVibe;
  String? get djActivePrompt => _djActivePrompt;
  String? get djSeedPlaylist => _djSeedPlaylist;
  String? get djPendingSeedPlaylist => _djPendingSeedPlaylist;
  String? get djSeedTrack => _djSeedTrack;
  TrackEnergy? get djEnergyOverride => _djEnergyOverride;
  String? get djFeedbackBanner => _djFeedbackBanner;
  String? djReasonForTrack(String? entry) {
    if (!_djActive || entry == null || entry.isEmpty) return null;
    final key = _normalizeKey(entry);
    if (key.isEmpty) return null;
    return _djTrackReasons[key] ?? _currentDjSet?.reasonFor(entry);
  }

  String? get currentDjTrackReason {
    if (!_djActive) return null;
    if (_localQueueIndex >= 0 && _localQueueIndex < _localQueue.length) {
      final fromQueue = djReasonForTrack(_localQueue[_localQueueIndex]);
      if (fromQueue != null) return fromQueue;
    }
    final likeKey = likeKeyForCurrent();
    if (likeKey.isNotEmpty) {
      final fromLike = djReasonForTrack(likeKey);
      if (fromLike != null) return fromLike;
    }
    return djReasonForTrack(_nowPlayingPath ?? _nowPlayingTitle);
  }

  bool? get currentDjFeedback {
    final key = _normalizeKey(likeKeyForCurrent());
    if (key.isEmpty) return null;
    return _djFeedbackByTrack[key];
  }

  void _clearDjSessionState() {
    _djRequestId++;
    _djActive = false;
    _djLoading = false;
    _djRefilling = false;
    _currentDjSet = null;
    _djSetBoundaries.clear();
    _djLockVibe = false;
    _djLockedVibe = null;
    _djActivePrompt = null;
    _djSeedPlaylist = null;
    _djPendingSeedPlaylist = null;
    _djSeedTrack = null;
    _djEnergyOverride = null;
    _djTrackReasons.clear();
    _djFeedbackBanner = null;
    _djFeedbackBannerTimer?.cancel();
  }

  double get volume => _isMuted ? 0.0 : _volume;
  double get rawVolume => _volume;
  bool get isMuted => _isMuted;
  double get playbackRate => _playbackRate;
  Duration? get loopStart => _loopStart;
  Duration? get loopEnd => _loopEnd;
  bool get hasLoopStart => _loopStart != null;
  bool get hasActiveLoop => _loopStart != null && _loopEnd != null;
  bool get showInspector => _showInspector;
  int get inspectorTab => _inspectorTab;
  ThemeMode get themeMode => _themeMode;
  LibrarySort get librarySort => _librarySort;
  int get sleepMinutesLeft =>
      _sleepSecondsLeft <= 0 ? 0 : (_sleepSecondsLeft + 59) ~/ 60;
  bool get sleepEndOfTrack => _sleepEndOfTrack;
  bool get hasSleepTimer => _sleepSecondsLeft > 0 || _sleepEndOfTrack;
  Color get artPrimary => _artPrimary;
  Color get artSecondary => _artSecondary;
  BatchDownloadState get batchDownload => _batchDownload;

  void _invalidateCollectionCaches() {
    _cachedTopArtists = null;
    _cachedDailyMixes = null;
    _cachedMostPlayed = null;
    _cachedListeningStats = null;
    _artistTracksCache.clear();
  }

  void _rebuildLibraryIndex() {
    _knownLibraryPaths
      ..clear()
      ..addAll(_librarySongs.map((f) => f.path));
    _localNormIndex.clear();
    for (final f in _librarySongs) {
      final norm = _normalizeKey(f.path);
      if (norm.isNotEmpty) {
        _localNormIndex.putIfAbsent(norm, () => f.path);
      }
    }
    _invalidateCollectionCaches();
  }

  void _debouncePref(String key, Future<void> Function() action) {
    _prefsDebounceTimers[key]?.cancel();
    _prefsDebounceTimers[key] = Timer(const Duration(milliseconds: 300), () {
      _prefsDebounceTimers.remove(key);
      if (!_disposed) {
        unawaited(action());
      }
    });
  }

  /// Private, 100% local listening insights ("Muse Pulse").
  ListeningStats get listeningStats =>
      _cachedListeningStats ??= DjService.computeStats(
        playCounts: _playCounts,
        totalListenSeconds: _totalListenSeconds,
        hourBuckets: _hourBuckets,
        offlineCount: _librarySongs.length,
        likedCount: _likedSongs.length,
        playlistCount: _playlists.length,
        topGenre: _tasteProfile.topGenre(),
        knownLibraryPaths: _knownLibraryPaths,
      );

  /// Auto-generated personal mixes derived from the user's real collection.
  List<DailyMix> get dailyMixes =>
      _cachedDailyMixes ??= DjService.buildDailyMixes(
        offlineTracks: _librarySongs.map((f) => f.path).toList(),
        likedTracks: _likedSongs.toList(),
        playlistTracks: _playlists
            .expand((p) => _playlistTracks[p] ?? const <String>[])
            .toList(),
        playCounts: _playCounts,
        topArtists: topArtists,
      );

  /// True when the active track is a stream not yet downloaded permanently offline.
  bool get canDownloadCurrentTrack {
    if (!hasTrack) return false;
    final video = _currentStreamVideo;
    if (video != null && !isVideoDownloaded(video)) return true;
    final entry = _currentStreamEntry;
    if (entry != null && entry.startsWith('TITLE:')) {
      return findLocalMatchForQuery(entry.substring(6)) == null;
    }
    return false;
  }

  /// True while the active stream track is currently being saved offline.
  bool get isCurrentTrackDownloading {
    final video = _currentStreamVideo;
    if (video != null) {
      final p = _downloadProgress[video.id.value];
      if (p != null && p < 1.0) return true;
    }
    final entry = _currentStreamEntry;
    if (entry != null && entry.startsWith('TITLE:')) {
      return isEntryDownloading(entry);
    }
    return false;
  }

  /// Resolved local artwork path for the currently playing track
  /// (sidecar cover art first, then official cached cover art; zero sync I/O).
  String? get nowPlayingArtPath =>
      cachedArtPathFor(nowPlayingPath) ?? cachedArtPathFor(nowPlayingTitle);

  /// Cached local artwork path for a local audio file OR streamed 'TITLE:' track.
  /// Uses the in-memory index populated asynchronously (zero sync disk stat in build).
  String? cachedArtPathFor(String? entry) {
    if (entry == null || entry.isEmpty) return null;
    if (!entry.startsWith('STREAM:') && !entry.startsWith('TITLE:')) {
      final localArt = coverArtPathFor(entry);
      if (localArt != entry && _existingArtFiles.contains(localArt)) {
        return localArt;
      }
    }
    final dir = _artCacheDir;
    if (dir == null || dir.isEmpty) return null;
    final key = artCacheKeyForQuery(entry);
    if (key.isEmpty) return null;
    final cached = '$dir${Platform.pathSeparator}$key.jpg';
    return _existingArtFiles.contains(cached) ? cached : null;
  }

  /// Registers a newly written cover-art file in the in-memory index.
  void _registerArtFile(String? path) {
    if (path != null && path.isNotEmpty) {
      _existingArtFiles.add(path);
    }
  }

  /// Asynchronously indexes existing `.jpg` cover files in [dirPath].
  Future<void> _indexArtDirectory(String dirPath) async {
    try {
      final d = Directory(dirPath);
      if (!await d.exists()) return;
      await for (final entity in d.list(followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.jpg')) {
          _existingArtFiles.add(entity.path);
        }
      }
    } catch (_) {}
  }

  /// Cached official track metadata (album, duration, artwork URL, genre).
  TrackMetadata? trackMetadataFor(String? entry) {
    if (entry == null || entry.isEmpty) return null;
    final key = artCacheKeyForQuery(entry);
    if (key.isEmpty) return null;
    return _trackMetadata[key];
  }

  bool isEntryDownloading(String entry) =>
      _downloadingEntries.contains(_normalizeKey(entry));

  /// Real aggregate duration across tracks that have cached official duration.
  Duration totalDurationFor(Iterable<String> entries) {
    int totalMs = 0;
    for (final e in entries) {
      final d = trackMetadataFor(e)?.durationMs;
      if (d != null && d > 0) totalMs += d;
    }
    return Duration(milliseconds: totalMs);
  }

  /// All collection tracks belonging to a given artist name (memoized).
  List<String> tracksForArtist(String artist) {
    final target = artist.trim().toLowerCase();
    if (target.isEmpty) return const [];
    final cached = _artistTracksCache[target];
    if (cached != null) return cached;
    final found = <String>[];
    final seen = <String>{};

    void scan(Iterable<String> items) {
      for (final item in items) {
        final parsed = splitTrackArtistTitle(item);
        if (parsed.artist.isEmpty) continue;
        final parts = parsed.artist
            .split(RegExp(r',|&|\bfeat\.?\b|\bft\.?\b', caseSensitive: false))
            .map((s) => s.trim().toLowerCase());
        if (parts.any((a) => a == target || a.contains(target))) {
          final norm = _normalizeKey(item);
          if (norm.isNotEmpty && seen.add(norm)) found.add(item);
        }
      }
    }

    scan(_likedSongs);
    scan(_librarySongs.map((f) => f.path));
    for (final p in _playlists) {
      scan(_playlistTracks[p] ?? const []);
    }
    final unmod = List<String>.unmodifiable(found);
    if (_artistTracksCache.length > 200) {
      _artistTracksCache.clear();
    }
    _artistTracksCache[target] = unmod;
    return unmod;
  }

  /// Real heavy-rotation tracks ranked strictly by persisted local play counts (memoized).
  List<String> get mostPlayedTracks {
    if (_cachedMostPlayed != null) return _cachedMostPlayed!;
    if (_playCounts.isEmpty) return const [];
    final entries = _playCounts.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    _cachedMostPlayed = List<String>.unmodifiable(
      entries
          .map((e) => e.key)
          .where(
            (p) => p.startsWith('TITLE:') || _knownLibraryPaths.contains(p),
          )
          .take(12)
          .toList(),
    );
    return _cachedMostPlayed!;
  }

  /// Artists dynamically derived from the user's real Liked Songs, Library & Playlists (memoized).
  List<({String artist, List<String> tracks})> get topArtists {
    if (_cachedTopArtists != null) return _cachedTopArtists!;
    final byArtist = <String, List<String>>{};
    final displayNames = <String, String>{};
    final seenTracksPerArtist = <String, Set<String>>{};

    void collect(Iterable<String> items) {
      for (final item in items) {
        final parsed = splitTrackArtistTitle(item);
        if (parsed.artist.isEmpty) continue;
        final parts = parsed.artist
            .split(RegExp(r',|&|\bfeat\.?\b|\bft\.?\b', caseSensitive: false))
            .map((s) => s.trim())
            .where((s) => s.length >= 2);
        final trackNorm = _normalizeKey(item);
        if (trackNorm.isEmpty) continue;
        for (final rawArtist in parts) {
          final key = rawArtist.toLowerCase();
          displayNames.putIfAbsent(key, () => rawArtist);
          final seenSet = seenTracksPerArtist.putIfAbsent(key, () => {});
          if (seenSet.add(trackNorm)) {
            byArtist.putIfAbsent(key, () => []).add(item);
          }
        }
      }
    }

    collect(_likedSongs);
    collect(_librarySongs.map((f) => f.path));
    for (final p in _playlists) {
      collect(_playlistTracks[p] ?? const []);
    }

    final list =
        byArtist.entries
            .map((e) => (artist: displayNames[e.key]!, tracks: e.value))
            .toList()
          ..sort((a, b) => b.tracks.length.compareTo(a.tracks.length));
    _cachedTopArtists = List.unmodifiable(list.take(16).toList());
    return _cachedTopArtists!;
  }

  /// Instant 0ms search across Offline Library, Liked Songs, and Playlists.
  List<({String entry, String source})> searchLocalCollection(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final results = <({String entry, String source})>[];
    final seen = <String>{};

    for (final f in _librarySongs) {
      final name = songDisplayName(f.path);
      if (name.toLowerCase().contains(q) && seen.add(_normalizeKey(f.path))) {
        results.add((entry: f.path, source: 'Offline library'));
      }
    }
    for (final item in _likedSongs) {
      final name = songDisplayName(item);
      if (name.toLowerCase().contains(q) && seen.add(_normalizeKey(item))) {
        results.add((entry: item, source: 'Liked songs'));
      }
    }
    for (final p in _playlists) {
      for (final item in _playlistTracks[p] ?? const <String>[]) {
        final name = songDisplayName(item);
        if (name.toLowerCase().contains(q) && seen.add(_normalizeKey(item))) {
          results.add((entry: item, source: p));
        }
      }
    }
    return results.take(30).toList();
  }

  List<String> get localQueue => UnmodifiableListView(_localQueue);
  List<Video> get streamQueue => UnmodifiableListView(_streamQueue);
  List<String> get recentlyPlayed => UnmodifiableListView(_recentlyPlayed);
  Set<String> get likedSongs => UnmodifiableSetView(_likedSongs);
  List<String> get playlists => UnmodifiableListView(_playlists);
  List<File> get librarySongs => UnmodifiableListView(_librarySongs);
  bool get libraryLoading => _libraryLoading;
  Map<String, double> get downloadProgress =>
      UnmodifiableMapView(_downloadProgress);

  String? playlistSourceUrl(String name) => _playlistSourceUrls[name];
  bool get hasLinkedPlaylists => _playlistSourceUrls.isNotEmpty;

  List<String> tracksForPlaylist(String name) =>
      UnmodifiableListView(_playlistTracks[name] ?? const []);

  List<String> get upcomingLocalTracks {
    if (_localQueue.isEmpty) return const [];
    final start = (_localQueueIndex + 1).clamp(0, _localQueue.length);
    return _localQueue.sublist(start);
  }

  List<Video> get upcomingStreamTracks {
    if (_streamQueue.isEmpty) return const [];
    final start = (_streamQueueIndex + 1).clamp(0, _streamQueue.length);
    return _streamQueue.sublist(start);
  }

  String likeKeyForCurrent() {
    final path = _nowPlayingPath;
    if (path == null) return '';
    if (isStreamMode) {
      return _currentStreamEntry ?? 'TITLE:${_nowPlayingTitle ?? path}';
    }
    return path;
  }

  bool get isCurrentLiked {
    final key = likeKeyForCurrent();
    return key.isNotEmpty && _likedSongs.contains(key);
  }

  Future<void> toggleLikeCurrent() async {
    final key = likeKeyForCurrent();
    if (key.isEmpty) return;
    await toggleLike(key);
  }

  bool isVideoDownloaded(Video v) {
    if (_musicDir == null) return false;
    final path =
        '$_musicDir${Platform.pathSeparator}${sanitizeSongTitle(v.title, v.id.value)}.m4a';
    return _knownLibraryPaths.contains(path);
  }

  String localPathForVideo(Video v) {
    final dir = _musicDir ?? '';
    return '$dir${Platform.pathSeparator}${sanitizeSongTitle(v.title, v.id.value)}.m4a';
  }

  /// Checks if a local downloaded file already matches a 'TITLE:Artist - Song' query
  /// using the in-memory normalized index (O(1) exact hit, zero sync disk I/O).
  String? findLocalMatchForQuery(String query) {
    final normQuery = _normalizeKey(query);
    if (normQuery.isEmpty) return null;
    final exact = _localNormIndex[normQuery];
    if (exact != null) return exact;
    if (normQuery.length >= 8) {
      for (final entry in _localNormIndex.entries) {
        if (entry.key.contains(normQuery) || normQuery.contains(entry.key)) {
          return entry.value;
        }
      }
    }
    return null;
  }

  static String _normalizeKey(String raw) => normalizeTrackKey(raw);

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    await _loadPreferences();
    if (_disposed) return;
    if (artCacheDirOverride != null && artCacheDirOverride!.isNotEmpty) {
      _artCacheDir = artCacheDirOverride;
    } else if (enableAudio) {
      try {
        _artCacheDir = await getArtCacheDir();
      } catch (_) {}
      if (_disposed) return;
    }
    if (_artCacheDir != null) {
      await Future.wait([
        YouTubeService.loadVideoIdCache(_artCacheDir!),
        _indexArtDirectory(_artCacheDir!),
        MetadataService.loadCache(_artCacheDir!).then((loaded) {
          if (loaded.isNotEmpty) {
            _trackMetadata
              ..clear()
              ..addAll(loaded);
          }
        }),
      ]);
      if (_disposed) return;
      if (_nowPlayingPath != null) {
        _lastPalettePath = null;
        _extractPalette(_nowPlayingPath);
      }
      notifyListeners();
    }
    if (enableAudio) {
      _bindAudioListeners();
      unawaited(
        AudioFxService.loadAndApplySavedEq().then((loadedEq) {
          if (!_disposed) {
            _eqState = loadedEq;
            notifyListeners();
          }
        }),
      );
      if (Platform.isAndroid) {
        unawaited(AudioFxService.requestNotificationPermission());
      }
    }
    await loadLibrary();
    if (enableAudio && !_disposed) {
      enrichLibraryMetadata();
    }
  }

  /// Politely fetches official 600x600 square album covers, album titles, and
  /// track durations in the background for tracks missing cached artwork.
  Future<void> enrichLibraryMetadata({
    Iterable<String>? priorityEntries,
  }) async {
    if (!enableAudio || _disposed) return;
    if (_metadataEnriching) {
      if (priorityEntries != null) {
        _pendingMetadataEntries.addAll(priorityEntries);
      }
      return;
    }
    final dir = _artCacheDir;
    if (dir == null || dir.isEmpty) return;

    final queue = <String>[];
    final seenKeys = <String>{};
    void enqueue(Iterable<String> items) {
      for (final item in items) {
        final key = artCacheKeyForQuery(item);
        if (key.isEmpty || !seenKeys.add(key)) continue;
        if (MetadataService.shouldFetch(
          key: key,
          artCacheDir: dir,
          cache: _trackMetadata,
          knownArtFiles: _existingArtFiles,
        )) {
          queue.add(item);
        }
      }
    }

    if (_pendingMetadataEntries.isNotEmpty) {
      enqueue(List<String>.from(_pendingMetadataEntries));
      _pendingMetadataEntries.clear();
    }
    if (priorityEntries != null) enqueue(priorityEntries);
    if (_nowPlayingPath != null) enqueue([_nowPlayingPath!]);
    enqueue(_recentlyPlayed);
    enqueue(_likedSongs);
    for (final p in _playlists) {
      enqueue(_playlistTracks[p] ?? const []);
    }
    enqueue(_librarySongs.map((f) => f.path));

    if (queue.isEmpty) return;

    _metadataEnriching = true;
    final client = http.Client();
    _metadataClient = client;
    int cursor = 0;
    int updatedSinceSave = 0;

    Future<void> worker() async {
      while (!_disposed && cursor < queue.length) {
        final entry = queue[cursor++];
        final meta = await MetadataService.fetchAndCache(
          entry: entry,
          artCacheDir: dir,
          client: client,
        );
        if (_disposed) return;
        if (meta != null && meta.key.isNotEmpty) {
          _trackMetadata[meta.key] = meta;
          final artFile = File('$dir${Platform.pathSeparator}${meta.key}.jpg');
          if (await artFile.exists()) {
            _registerArtFile(artFile.path);
          }
          updatedSinceSave++;
          if (_nowPlayingPath != null &&
              artCacheKeyForQuery(_nowPlayingPath!) == meta.key) {
            _lastPalettePath = null;
            _extractPalette(_nowPlayingPath);
          }
          if (updatedSinceSave >= 4) {
            updatedSinceSave = 0;
            await MetadataService.saveCache(dir, _trackMetadata);
            notifyListeners();
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 140));
      }
    }

    try {
      final workers = (Platform.isAndroid || Platform.isIOS)
          ? [worker()]
          : [worker(), worker()];
      await Future.wait(workers);
      if (!_disposed && updatedSinceSave > 0) {
        await MetadataService.saveCache(dir, _trackMetadata);
      }
      notifyListeners();
    } finally {
      client.close();
      if (identical(_metadataClient, client)) {
        _metadataClient = null;
      }
      _metadataEnriching = false;
      if (!_disposed && _pendingMetadataEntries.isNotEmpty) {
        enrichLibraryMetadata();
      }
    }
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _likedSongs = (prefs.getStringList('liked_songs') ?? []).toSet();
      _playlists = List<String>.from(
        prefs.getStringList('playlists_keys') ?? [],
      );
      for (final p in _playlists) {
        _playlistTracks[p] = List<String>.from(
          prefs.getStringList('playlist_$p') ?? [],
        );
        final url = prefs.getString('playlist_url_$p');
        if (url != null && url.isNotEmpty) {
          _playlistSourceUrls[p] = url;
        }
      }
      _recentlyPlayed = (prefs.getStringList('recently_played') ?? [])
          .where((p) => p.startsWith('TITLE:') || File(p).existsSync())
          .toList();
      final countsJson = prefs.getString('play_counts_json');
      if (countsJson != null && countsJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(countsJson) as Map<String, dynamic>;
          _playCounts
            ..clear()
            ..addAll(
              decoded.map((k, v) => MapEntry(k, (v as num?)?.toInt() ?? 0)),
            );
        } catch (_) {}
      }
      _shuffle = prefs.getBool('pref_shuffle') ?? false;
      _repeat = prefs.getBool('pref_repeat') ?? false;
      final savedCrossfadeSec = prefs.getInt('pref_crossfade_seconds');
      if (savedCrossfadeSec != null) {
        _crossfadeSeconds = savedCrossfadeSec.clamp(0, 12);
      } else {
        final legacyCrossfade = prefs.getBool('pref_crossfade') ?? true;
        _crossfadeSeconds = legacyCrossfade ? 3 : 0;
      }
      final savedPersona = prefs.getString('pref_dj_persona');
      if (savedPersona != null) {
        _djPersona = DjPersona.values.firstWhere(
          (p) => p.name == savedPersona,
          orElse: () => DjPersona.noir,
        );
      }
      _djDiscoveryLevel = (prefs.getDouble('pref_dj_discovery') ?? 0.35).clamp(
        0.0,
        1.0,
      );
      final aiJson = prefs.getString('pref_dj_ai_json');
      if (aiJson != null && aiJson.isNotEmpty) {
        try {
          _djAiConfig = DjAiConfig.fromJson(
            jsonDecode(aiJson) as Map<String, dynamic>,
          );
        } catch (_) {}
      }
      final tasteJson = prefs.getString('taste_memory_json');
      if (tasteJson != null && tasteJson.isNotEmpty) {
        try {
          _tasteProfile = TasteProfile.fromJson(
            jsonDecode(tasteJson) as Map<String, dynamic>,
          );
        } catch (_) {}
      }
      _totalListenSeconds = (prefs.getInt('total_listen_seconds') ?? 0).clamp(
        0,
        1 << 30,
      );
      final bucketsJson = prefs.getString('listen_hour_buckets_json');
      if (bucketsJson != null && bucketsJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(bucketsJson) as List<dynamic>;
          _hourBuckets = List<int>.generate(
            24,
            (i) => i < decoded.length
                ? ((decoded[i] as num?)?.toInt() ?? 0).clamp(0, 1 << 30)
                : 0,
          );
        } catch (_) {}
      }
      _autoplayEnabled = prefs.getBool('pref_autoplay') ?? true;
      final savedQuality = prefs.getString('pref_stream_quality');
      if (savedQuality != null) {
        _streamQuality = StreamQuality.values.firstWhere(
          (q) => q.name == savedQuality,
          orElse: () => StreamQuality.balanced,
        );
      }
      _adaptiveQualityEnabled = prefs.getBool('pref_adaptive_quality') ?? true;
      _prebufferNextEnabled = prefs.getBool('pref_prebuffer_next') ?? true;
      _loudnessNormEnabled = prefs.getBool('pref_loudness_norm') ?? true;
      _extraMusicFolders = List<String>.from(
        prefs.getStringList('extra_music_folders') ?? const [],
      );
      _onboardingDismissed =
          prefs.getBool('pref_onboarding_dismissed') ?? false;
      _volume = (prefs.getDouble('pref_volume') ?? 1.0).clamp(0.0, 1.0);
      _playbackRate = (prefs.getDouble('pref_playback_rate') ?? 1.0).clamp(
        0.5,
        2.0,
      );
      _showInspector = prefs.getBool('pref_show_inspector') ?? true;
      final savedTheme = prefs.getString('pref_theme_mode');
      _themeMode = savedTheme == 'light' ? ThemeMode.light : ThemeMode.dark;
      themeModeNotifier.value = _themeMode;

      // Restore last listening session (paused, ready to press Play/Space)
      final lastEntry = prefs.getString('last_session_entry');
      if (lastEntry != null &&
          lastEntry.isNotEmpty &&
          (lastEntry.startsWith('TITLE:') || File(lastEntry).existsSync())) {
        final savedQueue = (prefs.getStringList('last_session_queue') ?? [])
            .where((e) => e.startsWith('TITLE:') || File(e).existsSync())
            .toList();
        _localQueue = savedQueue.isNotEmpty ? savedQueue : [lastEntry];
        final idx = _localQueue.indexOf(lastEntry);
        _localQueueIndex = idx >= 0 ? idx : 0;
        final parsed = splitTrackArtistTitle(lastEntry);
        _nowPlayingTitle = songDisplayName(lastEntry);
        _nowPlayingPath = lastEntry;
        _isCurrentTrackStream = lastEntry.startsWith('TITLE:');
        _currentStreamEntry = _isCurrentTrackStream ? lastEntry : null;
        _nowPlayingArtist = parsed.artist.isNotEmpty
            ? parsed.artist
            : (_isCurrentTrackStream ? 'Ready to stream' : 'Offline library');
        final savedPosMs = prefs.getInt('last_session_pos_ms') ?? 0;
        final savedDurMs = prefs.getInt('last_session_dur_ms') ?? 0;
        _savedResumePosition = Duration(
          milliseconds: savedPosMs.clamp(0, 86400000),
        );
        positionNotifier.value = _savedResumePosition;
        _duration = Duration(milliseconds: savedDurMs.clamp(0, 86400000));
        _needsResumeLoad = true;
        _playingFromTempCache = false;
        _activeStreamQuality = null;
        _activeStreamBitrateKbps = null;
        _adaptiveSteppedDown = false;
        _bufferedFractionNotifier.value = _isCurrentTrackStream ? 0.0 : 1.0;
        _extractPalette(lastEntry);
      }

      _invalidateCollectionCaches();
      notifyListeners();
    } catch (_) {}
  }

  double _effectiveVolume({bool? forStream}) {
    if (_isMuted) return 0.0;
    final streaming = forStream ?? _isCurrentTrackStream;
    var v = _volume;
    if (_loudnessNormEnabled && streaming) {
      v *= 0.88;
    }
    if (_audioDucked) {
      v *= 0.30;
    }
    return v.clamp(0.0, 1.0);
  }

  static int _bufferBandFor(double fraction) {
    if (fraction >= 0.85) return 2;
    if (fraction > 0.0) return 1;
    return 0;
  }

  void _onProxyBufferProgress() {
    if (_disposed ||
        !_isCurrentTrackStream ||
        _playingFromTempCache ||
        !hasTrack) {
      return;
    }
    final v = LocalStreamProxy.instance.bufferProgressNotifier.value.clamp(
      0.0,
      1.0,
    );
    if ((_bufferedFractionNotifier.value - v).abs() >= 0.005 ||
        (v >= 0.999 && _bufferedFractionNotifier.value < 1.0) ||
        (v == 0.0 && _bufferedFractionNotifier.value != 0.0)) {
      _bufferedFractionNotifier.value = v;
      audioHandler?.syncBufferedPosition();
    }
    final band = _bufferBandFor(v);
    if (band != _lastStreamBufferBand) {
      _lastStreamBufferBand = band;
      notifyListeners();
    }
  }

  void _syncProxyActiveTrack({
    String? videoId,
    StreamQuality? quality,
    bool isLocalOrCached = false,
  }) {
    final q = quality ?? _activeStreamQuality ?? _streamQuality;
    if (isLocalOrCached) {
      final frac = hasTrack ? 1.0 : 0.0;
      _lastStreamBufferBand = _bufferBandFor(frac);
      _bufferedFractionNotifier.value = frac;
      if (enableAudio) {
        LocalStreamProxy.instance.setActiveTrackKey(null, q);
      }
      return;
    }
    if (videoId == null || videoId.isEmpty) {
      _lastStreamBufferBand = 0;
      _bufferedFractionNotifier.value = 0.0;
      if (enableAudio) {
        LocalStreamProxy.instance.setActiveTrackKey(null, q);
      }
      return;
    }
    if (enableAudio) {
      LocalStreamProxy.instance.setActiveTrackKey(videoId, q);
    }
    final frac = LocalStreamProxy.instance
        .bufferedFractionFor(videoId, q)
        .clamp(0.0, 1.0);
    _bufferedFractionNotifier.value = frac;
    _lastStreamBufferBand = _bufferBandFor(frac);
  }

  void _onNextTrackChanged() {
    _plannedShuffleLocalNext = null;
    _plannedShuffleStreamNext = null;
    if (enableAudio &&
        _prebufferNextEnabled &&
        isPlaying &&
        !_isBuffering &&
        !_recoveringStream) {
      _schedulePrefetchNextTrack();
    }
  }

  void _syncWakeLock({bool forceRefresh = false}) {
    if (!enableAudio || !Platform.isAndroid) return;
    final want =
        !_disposed &&
        (_playerState == PlayerState.playing ||
            _isBuffering ||
            _recoveringStream ||
            _trackTransitioning ||
            _djRefilling ||
            _crossfadeActive);
    if (!forceRefresh && want == _wakeLockDesired && want == _wakeLockHeld) {
      return;
    }
    _wakeLockDesired = want;
    unawaited(
      AudioFxService.setPlaybackWakeLock(want).then((ok) {
        if (!_disposed && _wakeLockDesired == want) {
          _wakeLockHeld = want ? ok : false;
        }
      }),
    );
  }

  Future<void> _initAudioSession() async {
    if (!enableAudio || !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      final session = await audio_session.AudioSession.instance;
      await session.configure(
        const audio_session.AudioSessionConfiguration.music(),
      );
      if (_disposed) return;
      _audioSession = session;
      _interruptionSub?.cancel();
      _interruptionSub = session.interruptionEventStream.listen((event) {
        if (_disposed) return;
        if (event.begin) {
          switch (event.type) {
            case audio_session.AudioInterruptionType.duck:
              _audioDucked = true;
              if (!_crossfadeActive && !_isMuted) {
                unawaited(
                  player.setVolume(_effectiveVolume()).catchError((_) {}),
                );
              }
              break;
            case audio_session.AudioInterruptionType.pause:
              final wasActive =
                  isPlaying ||
                  _isBuffering ||
                  _recoveringStream ||
                  _trackTransitioning ||
                  _crossfadeActive;
              _interruptedByAudioFocus = true;
              _resumeAfterAudioInterruption = wasActive;
              if (wasActive) {
                unawaited(
                  pausePlayback(fadeOut: false, preserveInterruption: true),
                );
              }
              break;
            case audio_session.AudioInterruptionType.unknown:
              _interruptedByAudioFocus = true;
              _resumeAfterAudioInterruption = false;
              if (isPlaying ||
                  _isBuffering ||
                  _recoveringStream ||
                  _trackTransitioning ||
                  _crossfadeActive) {
                unawaited(
                  pausePlayback(fadeOut: false, preserveInterruption: true),
                );
              }
              break;
          }
        } else {
          switch (event.type) {
            case audio_session.AudioInterruptionType.duck:
              _audioDucked = false;
              if (!_crossfadeActive && !_isMuted) {
                unawaited(
                  player.setVolume(_effectiveVolume()).catchError((_) {}),
                );
              }
              break;
            case audio_session.AudioInterruptionType.pause:
              final shouldResume = _resumeAfterAudioInterruption;
              _interruptedByAudioFocus = false;
              _resumeAfterAudioInterruption = false;
              if (shouldResume && hasTrack && !isPlaying) {
                unawaited(playOrResume());
              }
              break;
            case audio_session.AudioInterruptionType.unknown:
              _interruptedByAudioFocus = false;
              _resumeAfterAudioInterruption = false;
              break;
          }
        }
      });
      _noisySub?.cancel();
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        if (_disposed) return;
        _resumeAfterAudioInterruption = false;
        if (isPlaying ||
            _isBuffering ||
            _recoveringStream ||
            _trackTransitioning ||
            _crossfadeActive) {
          unawaited(pausePlayback(fadeOut: false));
        }
      });
    } catch (_) {}
  }

  Future<void> _activateAudioSession() async {
    if (!enableAudio || !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      final session =
          _audioSession ?? await audio_session.AudioSession.instance;
      _audioSession = session;
      if (!session.isConfigured) {
        await session.configure(
          const audio_session.AudioSessionConfiguration.music(),
        );
      }
      await session.setActive(true);
    } catch (_) {}
  }

  /// Plays [source] safely on Android MediaPlayer & desktop backends.
  /// For remote/proxy [UrlSource] with [initialPosition], starts muted without
  /// passing `position:` to `play()` (avoiding Android MediaPlayer's `isLiveStream`
  /// `shouldSeekTo` hang), waits for a valid duration, seeks cleanly, then unmutes.
  Future<void> _playSourceSafely(
    Source source, {
    Duration? initialPosition,
    required int reqId,
    required bool forStream,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await _activateAudioSession();
    if (_disposed || _playRequestId != reqId) return;
    final targetVol = _effectiveVolume(forStream: forStream);
    final hasSeek = initialPosition != null && initialPosition > Duration.zero;
    if (source is DeviceFileSource || !hasSeek) {
      if (source is DeviceFileSource && hasSeek) {
        _seekGuardUntil = DateTime.now().add(const Duration(milliseconds: 550));
      }
      await player.setVolume(targetVol);
      await player
          .play(
            source,
            position: (source is DeviceFileSource && hasSeek)
                ? initialPosition
                : null,
          )
          .timeout(timeout);
      if (source is DeviceFileSource &&
          hasSeek &&
          !_disposed &&
          _playRequestId == reqId) {
        positionNotifier.value = initialPosition;
        _lastObservedPlayPos = initialPosition;
        _lastPosAdvanceAt = DateTime.now();
      }
      return;
    }

    // Stream start with non-zero resume position: lock position guard so initial
    // 0:00 native ticks never clobber resume position -> start muted -> wait for
    // duration -> seek (with retry) -> unmute cleanly.
    _startSeekInFlight = true;
    _seekGuardUntil = DateTime.now().add(const Duration(seconds: 7));
    try {
      await player.setVolume(0.0);
      await player.play(source).timeout(timeout);
      if (_disposed || _playRequestId != reqId) return;

      Duration? nativeDur;
      for (int i = 0; i < 8; i++) {
        nativeDur = await player.getDuration();
        if (nativeDur != null && nativeDur > Duration.zero) break;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (_disposed || _playRequestId != reqId) return;
      }
      var target = initialPosition;
      if (nativeDur != null && nativeDur > Duration.zero) {
        final safeMax = (nativeDur.inMilliseconds - 1000).clamp(
          0,
          nativeDur.inMilliseconds,
        );
        target = Duration(
          milliseconds: initialPosition.inMilliseconds.clamp(0, safeMax),
        );
      }
      bool sought = false;
      for (int attempt = 0; attempt < 2 && !sought; attempt++) {
        try {
          await player.seek(target).timeout(const Duration(seconds: 5));
          sought = true;
        } catch (_) {
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            if (_disposed || _playRequestId != reqId) return;
          }
        }
      }
      if (_disposed || _playRequestId != reqId) return;
      positionNotifier.value = target;
      _lastObservedPlayPos = target;
      _lastPosAdvanceAt = DateTime.now();
      _seekGuardUntil = DateTime.now().add(const Duration(milliseconds: 500));
      await player.setVolume(_effectiveVolume(forStream: forStream));
    } finally {
      if (_playRequestId == reqId || _disposed) {
        _startSeekInFlight = false;
      }
    }
  }

  /// Performs a true zero-glitch A/B deck swap after crossfade completes:
  /// promotes the already-playing secondary deck to primary and returns the old
  /// primary deck so the caller can stop it AFTER listeners have detached.
  AudioPlayer _swapAudioDecks() {
    final oldPrimary = player;
    final newPrimary = _crossfade;
    _player = newPrimary;
    _crossfadePlayer = oldPrimary;
    _bindPrimaryPlayerStreams();
    audioHandler?.rebindPlayer();
    return oldPrimary;
  }

  void _bindPrimaryPlayerStreams() {
    _stateSub?.cancel();
    _durSub?.cancel();
    _posSub?.cancel();
    _completeSub?.cancel();
    _eventErrorSub?.cancel();

    final p = player;
    p.setReleaseMode(ReleaseMode.release);

    _stateSub = p.onPlayerStateChanged.listen((s) {
      _playerState = s;
      if (s == PlayerState.playing && !_startSeekInFlight) {
        _isBuffering = false;
        _bufferingStartedAt = null;
        _waitingForNetworkResume = false;
        _lastPosAdvanceAt = DateTime.now();
        if (positionNotifier.value > Duration.zero ||
            _lastObservedPlayPos == Duration.zero) {
          _lastObservedPlayPos = positionNotifier.value;
        }
      }
      _syncWakeLock();
      notifyListeners();
    });

    _durSub = p.onDurationChanged.listen((d) {
      if (d > Duration.zero) {
        _duration = d;
        audioHandler?.updateDuration(d);
        notifyListeners();
      }
    });

    _posSub = p.onPositionChanged.listen((pos) {
      if (_seekInFlight ||
          _startSeekInFlight ||
          _recoveringStream ||
          _trackTransitioning ||
          (_isBuffering && _playerState != PlayerState.playing) ||
          (_playerState == PlayerState.stopped && pos == Duration.zero) ||
          (_seekGuardUntil != null &&
              DateTime.now().isBefore(_seekGuardUntil!))) {
        return;
      }
      if (pos != _lastObservedPlayPos) {
        _lastObservedPlayPos = pos;
        _lastPosAdvanceAt = DateTime.now();
        if (_playerState == PlayerState.playing && pos.inSeconds >= 4) {
          _streamRecoveryAttempts = 0;
          _consecutiveStreamFailures = 0;
        }
      }
      positionNotifier.value = pos;
      audioHandler?.syncPosition(pos);

      // Accumulate real active listening duration locally (ignoring seeks/jumps)
      if (_playerState == PlayerState.playing) {
        final prev = _lastPosTick;
        if (prev != null) {
          final deltaMs = (pos - prev).inMilliseconds;
          if (deltaMs > 0 && deltaMs <= 3000) {
            _listenMsAccum += deltaMs;
            if (_listenMsAccum >= 1000) {
              final wholeSecs = _listenMsAccum ~/ 1000;
              _listenMsAccum -= wholeSecs * 1000;
              _totalListenSeconds += wholeSecs;
              _unsavedListenSeconds += wholeSecs;
              if (_unsavedListenSeconds >= 30) {
                _flushListenSeconds();
              }
            }
          }
        }
        _lastPosTick = pos;
      } else {
        _lastPosTick = null;
      }

      // Implicit completion signal (> 75% played) teaches on-device Taste Memory
      if (_playerState == PlayerState.playing &&
          !_completionRecordedForActive &&
          _activeSignalKey != null &&
          _duration.inSeconds >= 30 &&
          pos.inMilliseconds >= (_duration.inMilliseconds * 0.75)) {
        _completionRecordedForActive = true;
        final genre = trackMetadataFor(_activeSignalKey)?.genre;
        _tasteProfile.recordCompletion(entry: _activeSignalKey!, genre: genre);
        _debouncePref('taste_memory', _persistTasteProfile);
      }

      // Keep endless Muse DJ topped up well ahead of track end
      if (_djActive &&
          !_djRefilling &&
          _localQueue.isNotEmpty &&
          (_localQueue.length - 1 - _localQueueIndex) <= 3) {
        unawaited(_ensureDjQueueFilled());
      }

      // Enforce A-B section loop seamlessly without disk writes or overlapping seeks
      if (_loopStart != null &&
          _loopEnd != null &&
          pos >= _loopEnd! &&
          !_loopSeekInFlight) {
        _loopSeekInFlight = true;
        _lastPosTick = null;
        seek(_loopStart!, persist: false).whenComplete(() {
          _loopSeekInFlight = false;
        });
        return;
      }

      if (_playerState == PlayerState.playing &&
          _crossfadeSeconds > 0 &&
          !_crossfadeActive &&
          _crossfadeTriggeredReqId != _playRequestId &&
          !_repeat &&
          !_sleepEndOfTrack &&
          !hasActiveLoop &&
          _duration.inSeconds >= _crossfadeSeconds + 6) {
        final remainingMs = (_duration - pos).inMilliseconds;
        if (remainingMs <= _crossfadeSeconds * 1000 && remainingMs > 500) {
          if (_localQueue.isNotEmpty) {
            final nextIdx = _nextLocalIndex();
            if (nextIdx != null && nextIdx < _localQueue.length) {
              _crossfadeTriggeredReqId = _playRequestId;
              _maybeCrossfadeLocalOrTitle(_localQueue[nextIdx], nextIdx);
            }
          } else if (_streamQueue.isNotEmpty) {
            final nextIdx = _nextStreamIndex();
            if (nextIdx != null &&
                nextIdx >= 0 &&
                nextIdx < _streamQueue.length) {
              final nextVideo = _streamQueue[nextIdx];
              final effQ = _resolveEffectiveStreamQuality();
              var crossfadeQ = effQ;
              var direct = YouTubeService.cachedDirectStreamFor(
                nextVideo.id.value,
                quality: effQ,
              );
              if (direct == null && effQ != _streamQuality) {
                direct = YouTubeService.cachedDirectStreamFor(
                  nextVideo.id.value,
                  quality: _streamQuality,
                );
                if (direct != null) crossfadeQ = _streamQuality;
              }
              if (direct != null) {
                _crossfadeTriggeredReqId = _playRequestId;
                _doCrossfadeStreamVideo(
                  nextVideo,
                  nextIdx,
                  direct,
                  quality: crossfadeQ,
                );
              }
            }
          }
        }
      }
    });

    _completeSub = p.onPlayerComplete.listen((_) {
      unawaited(_handlePlayerComplete());
    });

    // Catch asynchronous native GStreamer / MediaPlayer errors that audioplayers
    // otherwise only logs to stdout (prevents silent mid-song stops).
    _eventErrorSub = p.eventStream.listen(
      (_) {},
      onError: (Object err, StackTrace _) {
        _handleNativeAudioError(err);
      },
    );
  }

  Future<void> _handlePlayerComplete() async {
    if (_disposed || _handlingComplete) return;
    if (_crossfadeActive) {
      _deckACompletedDuringCrossfade = true;
      return;
    }
    if (_recoveringStream || _isBuffering || _trackTransitioning) {
      return;
    }
    // Android MediaPlayer fires onCompletion immediately after onError when
    // audioplayers returns false from OnErrorListener: ignore that phantom event.
    if (_lastNativeErrorAt != null &&
        DateTime.now().difference(_lastNativeErrorAt!) <
            const Duration(seconds: 3)) {
      return;
    }
    _handlingComplete = true;
    try {
      if (_sleepEndOfTrack) {
        _sleepEndOfTrack = false;
        await pausePlayback();
        notifyListeners();
        return;
      }
      final reqId = _playRequestId;
      var curPos = positionNotifier.value > _lastObservedPlayPos
          ? positionNotifier.value
          : _lastObservedPlayPos;
      // Query live native position once before declaring premature EOF (guards against
      // any throttled position tick during background/screen-off completion).
      if (_isCurrentTrackStream &&
          _currentStreamVideo != null &&
          _duration.inSeconds >= 20 &&
          (_duration - curPos).inSeconds > 8) {
        try {
          final live = await player.getCurrentPosition().timeout(
            const Duration(milliseconds: 800),
            onTimeout: () => null,
          );
          if (_disposed || _playRequestId != reqId) return;
          if (live != null && live > curPos) {
            curPos = live;
            _lastObservedPlayPos = live;
            positionNotifier.value = live;
          }
        } catch (_) {}
      }
      if (_disposed || _playRequestId != reqId) return;
      // Detect premature mid-song (or early-chunk) network EOF on streams and
      // recover in place from the exact timestamp instead of skipping or restarting at 0:00.
      final playedLongEnough =
          curPos.inMilliseconds >= 500 ||
          DateTime.now().difference(_trackStartedAt).inSeconds >= 2;
      if (_isCurrentTrackStream &&
          _currentStreamVideo != null &&
          _duration.inSeconds >= 20 &&
          playedLongEnough &&
          (_duration - curPos).inSeconds > 8 &&
          _streamRecoveryAttempts < 3) {
        unawaited(
          _handleNativeAudioError(
            'Stream ended prematurely at ${formatDuration(curPos)}',
            resumePosOverride: curPos,
          ),
        );
        return;
      }
      await playNext(userInitiated: false);
    } finally {
      _handlingComplete = false;
    }
  }

  void _bindAudioListeners() {
    AudioPlayer.preparationTimeout = const Duration(seconds: 15);
    AudioPlayer.seekingTimeout = const Duration(seconds: 6);
    _crossfade.setReleaseMode(ReleaseMode.release);
    if (Platform.isAndroid || Platform.isIOS) {
      unawaited(
        player.setAudioContext(_androidNoFocusContext).catchError((_) {}),
      );
      unawaited(
        _crossfade.setAudioContext(_androidNoFocusContext).catchError((_) {}),
      );
      unawaited(_initAudioSession());
    }
    player.setVolume(_effectiveVolume());
    _bindPrimaryPlayerStreams();
    if (!_proxyBufferListenerBound) {
      _proxyBufferListenerBound = true;
      LocalStreamProxy.instance.bufferProgressNotifier.addListener(
        _onProxyBufferProgress,
      );
    }

    // Monitor network changes (offline -> online AND Wi-Fi <-> cellular handoff)
    // so dropped mobile connections auto-resume in place instead of dying permanently.
    _connectivitySub?.cancel();
    try {
      final connectivity = Connectivity();
      unawaited(
        connectivity
            .checkConnectivity()
            .then((results) {
              _lastConnectivity = results.toSet();
              _isOffline =
                  results.isEmpty ||
                  results.every((r) => r == ConnectivityResult.none);
            })
            .catchError((_) {}),
      );
      _connectivitySub = connectivity.onConnectivityChanged.listen((results) {
        final currentSet = results.toSet();
        final offlineNow =
            currentSet.isEmpty ||
            currentSet.every((r) => r == ConnectivityResult.none);
        final cameBackOnline = _isOffline && !offlineNow;
        final transportSwitched =
            !offlineNow &&
            !_isOffline &&
            _lastConnectivity.isNotEmpty &&
            (_lastConnectivity.length != currentSet.length ||
                !_lastConnectivity.containsAll(currentSet));
        _lastConnectivity = currentSet;
        _isOffline = offlineNow;
        if (transportSwitched) {
          // Signed googlevideo URLs are IP-bound; drop stale cached URLs on Wi-Fi <-> 5G handoff.
          YouTubeService.invalidateAllDirectStreams();
        }
        if ((cameBackOnline || transportSwitched) &&
            !_disposed &&
            (_waitingForNetworkResume ||
                (_playbackError != null && _isCurrentTrackStream))) {
          unawaited(_resumeWaitingForNetwork());
        } else if (cameBackOnline &&
            !_disposed &&
            _prebufferNextEnabled &&
            isPlaying &&
            !_isBuffering) {
          _schedulePrefetchNextTrack();
        }
      }, onError: (_) {});
    } catch (_) {}

    // Lightweight watchdog for mid-song stalls and stuck initial buffering on streams.
    _stallTimer?.cancel();
    _stallTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      unawaited(_checkStreamStall());
    });
  }

  Future<void> _checkStreamStall() async {
    if (_disposed ||
        !enableAudio ||
        !_isCurrentTrackStream ||
        _crossfadeActive ||
        _recoveringStream ||
        _seekInFlight ||
        _interruptedByAudioFocus ||
        _waitingForNetworkResume) {
      return;
    }
    final now = DateTime.now();
    if (_playerState == PlayerState.playing && !_isBuffering) {
      final stalledFor = now.difference(_lastPosAdvanceAt);
      if (stalledFor >= const Duration(seconds: 10)) {
        final reqId = _playRequestId;
        try {
          final livePos = await player.getCurrentPosition().timeout(
            const Duration(seconds: 2),
            onTimeout: () => null,
          );
          if (_disposed ||
              _playRequestId != reqId ||
              _interruptedByAudioFocus) {
            return;
          }
          if (livePos != null && livePos != _lastObservedPlayPos) {
            _lastObservedPlayPos = livePos;
            _lastPosAdvanceAt = DateTime.now();
            positionNotifier.value = livePos;
            return;
          }
        } catch (_) {}
        if (_disposed ||
            _playRequestId != reqId ||
            _recoveringStream ||
            _interruptedByAudioFocus) {
          return;
        }
        // Catch rare native missed-EOF when playback reaches the very end without
        // emitting onPlayerComplete (advance cleanly instead of reconnecting at EOF).
        final posNow = positionNotifier.value;
        if (player.state == PlayerState.completed ||
            (_duration.inSeconds >= 10 &&
                (_duration - posNow).inMilliseconds <= 2000)) {
          await _handlePlayerComplete();
          return;
        }
        await _handleNativeAudioError(
          'Stream stalled without advancing',
          resumePosOverride: posNow,
        );
      }
    } else if (_isBuffering &&
        _bufferingStartedAt != null &&
        now.difference(_bufferingStartedAt!) >= const Duration(seconds: 22)) {
      await _handleNativeAudioError(
        'Stream buffering timed out',
        resumePosOverride: positionNotifier.value,
        takeOverActiveLoad: true,
      );
    }
  }

  Future<bool> _checkCurrentlyOffline() async {
    if (!enableAudio) return false;
    try {
      final results = await Connectivity().checkConnectivity().timeout(
        const Duration(seconds: 2),
      );
      _isOffline =
          results.isEmpty || results.every((r) => r == ConnectivityResult.none);
      return _isOffline;
    } catch (_) {
      return _isOffline;
    }
  }

  Future<void> _resumeWaitingForNetwork() async {
    if (_disposed || !enableAudio || _recoveringStream) return;
    final resumeAt = _networkResumePos;
    _waitingForNetworkResume = false;
    _streamRecoveryAttempts = 0;
    _consecutiveStreamFailures = 0;
    _playbackError = null;
    notifyListeners();
    if (_currentStreamVideo != null && _isCurrentTrackStream) {
      await _handleNativeAudioError(
        'Network restored',
        resumePosOverride: resumeAt,
      );
    } else if (hasTrack) {
      await retryCurrentStream(
        initialPosition: resumeAt > const Duration(seconds: 2)
            ? resumeAt
            : null,
      );
    }
  }

  Future<void> _handleNativeAudioError(
    Object err, {
    Duration? resumePosOverride,
    bool takeOverActiveLoad = false,
  }) async {
    if (_disposed || !enableAudio || _crossfadeActive || _recoveringStream) {
      return;
    }
    // Set recovery guard synchronously BEFORE any await to prevent re-entrancy races.
    _recoveringStream = true;
    final myRecoveryGen = ++_recoveryGen;
    _lastNativeErrorAt = DateTime.now();
    // If taking over a timed-out initial buffer load, bump _playRequestId so the
    // stalled loader aborts cleanly instead of racing recovery and restarting at 0:00.
    final reqId = takeOverActiveLoad ? ++_playRequestId : _playRequestId;
    final video = _currentStreamVideo;
    final pendingSeek = _pendingStartSeek;
    _pendingStartSeek = null;
    final resumePos =
        pendingSeek ??
        resumePosOverride ??
        (positionNotifier.value > _lastObservedPlayPos
            ? positionNotifier.value
            : _lastObservedPlayPos);
    final seekPos = resumePos > const Duration(seconds: 2) ? resumePos : null;
    Duration? appliedSeek = seekPos;
    bool retryNextTier = false;

    try {
      if (_isCurrentTrackStream) {
        final offline = await _checkCurrentlyOffline();
        if (_disposed ||
            _playRequestId != reqId ||
            _recoveryGen != myRecoveryGen) {
          return;
        }
        if (offline) {
          // If Muse DJ is running and offline tracks exist, keep music going offline!
          if (_djActive && _librarySongs.isNotEmpty) {
            _recoveringStream = false;
            await _jumpToOfflineTrackForDj();
            return;
          }
          _waitingForNetworkResume = true;
          _networkResumePos = resumePos;
          _isBuffering = false;
          _bufferingStartedAt = null;
          _playerState = PlayerState.stopped;
          _syncProxyActiveTrack(videoId: null);
          _syncWakeLock();
          unawaited(player.stop().catchError((_) {}));
          _playbackError =
              'No connection. Will resume automatically when back online.';
          audioHandler?.syncState();
          notifyListeners();
          return;
        }

        if (video != null && _streamRecoveryAttempts < 3) {
          final attempt = ++_streamRecoveryAttempts;
          _isBuffering = true;
          _bufferingStartedAt = DateTime.now();
          _playbackError = null;
          _syncWakeLock();
          audioHandler?.syncState();
          notifyListeners();
          try {
            try {
              await player.stop();
            } catch (_) {}
            if (_disposed ||
                _playRequestId != reqId ||
                _recoveryGen != myRecoveryGen) {
              return;
            }

            if (attempt == 1) {
              // Attempt 1: fast ranged-proxy reconnect at exact saved position (never restarts at 0:00).
              final quality = _resolveEffectiveStreamQuality();
              YouTubeService.invalidateDirectStream(video.id.value);
              final direct = await YouTubeService.resolveDirectStream(
                video,
                quality: quality,
              ).timeout(const Duration(seconds: 15));
              if (_disposed ||
                  _playRequestId != reqId ||
                  _recoveryGen != myRecoveryGen) {
                return;
              }
              final source = await _sourceForDirectStream(
                video,
                direct,
                quality: quality,
              );
              if (_disposed ||
                  _playRequestId != reqId ||
                  _recoveryGen != myRecoveryGen) {
                return;
              }
              _activeStreamQuality = quality;
              _activeStreamBitrateKbps = direct.bitrateKbps;
              _adaptiveSteppedDown =
                  _adaptiveQualityEnabled &&
                  quality.index < _streamQuality.index;
              _playingFromTempCache = false;
              _syncProxyActiveTrack(videoId: video.id.value, quality: quality);
              final pendingTarget = _pendingStartSeek;
              _pendingStartSeek = null;
              if (pendingTarget != null) {
                appliedSeek = pendingTarget;
              }
              final targetSeek =
                  (appliedSeek != null && appliedSeek > Duration.zero)
                  ? appliedSeek
                  : null;
              await _playSourceSafely(
                source,
                initialPosition: targetSeek,
                reqId: reqId,
                forStream: true,
              );
            } else if (attempt == 2) {
              // Attempt 2: step down to low-bandwidth Data Saver (~64 kbps) for weak mobile signal.
              YouTubeService.invalidateDirectStream(video.id.value);
              final direct = await YouTubeService.resolveDirectStream(
                video,
                quality: StreamQuality.dataSaver,
              ).timeout(const Duration(seconds: 15));
              if (_disposed ||
                  _playRequestId != reqId ||
                  _recoveryGen != myRecoveryGen) {
                return;
              }
              final source = await _sourceForDirectStream(
                video,
                direct,
                quality: StreamQuality.dataSaver,
              );
              if (_disposed ||
                  _playRequestId != reqId ||
                  _recoveryGen != myRecoveryGen) {
                return;
              }
              _activeStreamQuality = StreamQuality.dataSaver;
              _activeStreamBitrateKbps = direct.bitrateKbps;
              _adaptiveSteppedDown = _streamQuality != StreamQuality.dataSaver;
              _playingFromTempCache = false;
              _syncProxyActiveTrack(
                videoId: video.id.value,
                quality: StreamQuality.dataSaver,
              );
              final pendingTarget = _pendingStartSeek;
              _pendingStartSeek = null;
              if (pendingTarget != null) {
                appliedSeek = pendingTarget;
              }
              final targetSeek =
                  (appliedSeek != null && appliedSeek > Duration.zero)
                  ? appliedSeek
                  : null;
              await _playSourceSafely(
                source,
                initialPosition: targetSeek,
                reqId: reqId,
                forStream: true,
              );
            } else {
              // Attempt 3: cache a compact Data Saver local file and play directly at exact position.
              YouTubeService.invalidateDirectStream(video.id.value);
              _bufferingStartedAt = DateTime.now();
              final tempPath = await YouTubeService.cacheStreamToTemp(
                video,
                quality: StreamQuality.dataSaver,
              ).timeout(const Duration(seconds: 35));
              if (_disposed ||
                  _playRequestId != reqId ||
                  _recoveryGen != myRecoveryGen) {
                return;
              }
              _nowPlayingPath = tempPath;
              _activeStreamQuality = StreamQuality.dataSaver;
              _activeStreamBitrateKbps = null;
              _adaptiveSteppedDown = _streamQuality != StreamQuality.dataSaver;
              _playingFromTempCache = true;
              _warmTempVideoIds.add(video.id.value);
              _syncProxyActiveTrack(isLocalOrCached: true);
              final pendingTarget = _pendingStartSeek;
              _pendingStartSeek = null;
              if (pendingTarget != null) {
                appliedSeek = pendingTarget;
              }
              final targetSeek =
                  (appliedSeek != null && appliedSeek > Duration.zero)
                  ? appliedSeek
                  : null;
              await _playSourceSafely(
                DeviceFileSource(tempPath),
                initialPosition: targetSeek,
                reqId: reqId,
                forStream: true,
                timeout: const Duration(seconds: 12),
              );
            }

            if (_disposed ||
                _playRequestId != reqId ||
                _recoveryGen != myRecoveryGen) {
              return;
            }
            if ((_playbackRate - 1.0).abs() > 0.01) {
              try {
                await player.setPlaybackRate(_playbackRate);
              } catch (_) {}
            }
            if (_disposed ||
                _playRequestId != reqId ||
                _recoveryGen != myRecoveryGen) {
              return;
            }
            final postRecoverySeek = _pendingStartSeek;
            _pendingStartSeek = null;
            final finalPos = postRecoverySeek ?? appliedSeek;
            if (postRecoverySeek != null) {
              try {
                await player
                    .seek(postRecoverySeek)
                    .timeout(const Duration(seconds: 4));
              } catch (_) {}
            }
            if (finalPos != null) {
              positionNotifier.value = finalPos;
              _lastObservedPlayPos = finalPos;
              audioHandler?.syncPosition(finalPos, force: true);
            }
            _isBuffering = false;
            _bufferingStartedAt = null;
            _playbackError = null;
            _waitingForNetworkResume = false;
            _lastPosAdvanceAt = DateTime.now();
            _recoveringStream = false;
            _syncWakeLock(forceRefresh: true);
            audioHandler?.syncState();
            notifyListeners();
            return;
          } catch (_) {
            if (!_disposed &&
                _playRequestId == reqId &&
                _recoveryGen == myRecoveryGen &&
                _streamRecoveryAttempts < 3) {
              retryNextTier = true;
            }
          }
        }
      }

      if (retryNextTier) {
        return;
      }

      if (_disposed ||
          _playRequestId != reqId ||
          _recoveryGen != myRecoveryGen) {
        return;
      }
      _isBuffering = false;
      _bufferingStartedAt = null;

      // In endless Muse DJ or multi-track queues, auto-skip a dead stream (up to 4 in a row)
      // instead of halting music permanently overnight.
      if ((_djActive || hasNextTrack) &&
          !_isOffline &&
          _consecutiveStreamFailures < 4) {
        _consecutiveStreamFailures++;
        _playbackError = null;
        _recoveringStream = false;
        notifyListeners();
        unawaited(playNext(userInitiated: false));
        return;
      }

      // If online streams repeatedly fail during Endless DJ, gracefully pivot to offline library
      // rather than halting playback dead.
      if (_djActive && _librarySongs.isNotEmpty) {
        _consecutiveStreamFailures = 0;
        _playbackError = null;
        _recoveringStream = false;
        unawaited(_jumpToOfflineTrackForDj());
        return;
      }

      _playerState = PlayerState.stopped;
      _waitingForNetworkResume = _isCurrentTrackStream;
      _networkResumePos = appliedSeek ?? resumePos;
      _recoveringStream = false;
      _syncProxyActiveTrack(videoId: null);
      _syncWakeLock();
      unawaited(player.stop().catchError((_) {}));
      final label = _nowPlayingTitle ?? 'track';
      _playbackError =
          'Connection dropped on "$label". Will auto-resume or tap Retry.';
      audioHandler?.syncState();
      notifyListeners();
    } finally {
      if (_recoveryGen == myRecoveryGen) {
        _recoveringStream = false;
      }
    }

    if (retryNextTier &&
        !_disposed &&
        _playRequestId == reqId &&
        _recoveryGen == myRecoveryGen) {
      await Future<void>.delayed(
        Duration(milliseconds: 350 * _streamRecoveryAttempts),
      );
      if (!_disposed &&
          _playRequestId == reqId &&
          _recoveryGen == myRecoveryGen) {
        await _handleNativeAudioError(
          err,
          resumePosOverride: appliedSeek ?? resumePos,
        );
      }
    }
  }

  /// Schedules next-track stream prefetch after a 3s head start so the active
  /// song stabilizes first while still warming the next track early for zero-gap transitions.
  void _schedulePrefetchNextTrack() {
    _prefetchDelayTimer?.cancel();
    if (!enableAudio || _disposed || !_prebufferNextEnabled) return;
    final reqId = _playRequestId;
    _prefetchDelayTimer = Timer(const Duration(seconds: 3), () {
      if (_disposed ||
          _playRequestId != reqId ||
          !_prebufferNextEnabled ||
          _isBuffering ||
          _recoveringStream) {
        return;
      }
      _prefetchNextTrack();
    });
  }

  /// Resolves a fast local loopback range-proxy URL for [direct] (or falls back
  /// to the raw direct URL only if total size is unknown).
  Future<Source> _sourceForDirectStream(
    Video video,
    DirectStreamInfo direct, {
    StreamQuality? quality,
  }) async {
    if (direct.totalBytes > 0) {
      try {
        final proxyUri = await LocalStreamProxy.instance.proxyUrlFor(
          video: video,
          direct: direct,
          quality: quality ?? _streamQuality,
        );
        return UrlSource(proxyUri.toString());
      } catch (_) {}
    }
    return UrlSource(direct.url.toString());
  }

  Future<void> _scanAudioFiles(
    Directory root,
    List<File> out,
    Set<String> seenPaths,
    Set<String> foundArt, {
    int depth = 0,
  }) async {
    if (depth > 3 || out.length >= 4000) return;
    if (!await root.exists()) return;
    try {
      await for (final entity in root.list(followLinks: false)) {
        if (out.length >= 4000) return;
        if (entity is File) {
          final ext = entity.path.split('.').last.toLowerCase();
          if (ext == 'jpg') {
            foundArt.add(entity.path);
          } else if (supportedAudioExtensions.contains(ext) &&
              seenPaths.add(entity.path)) {
            try {
              if (await entity.length() > 0) out.add(entity);
            } catch (_) {}
          }
        } else if (entity is Directory && depth < 3) {
          final base = entity.path
              .replaceAll('\\', '/')
              .split('/')
              .where((s) => s.isNotEmpty)
              .lastOrNull;
          if (base != null && !base.startsWith('.')) {
            await _scanAudioFiles(
              entity,
              out,
              seenPaths,
              foundArt,
              depth: depth + 1,
            );
          }
        }
      }
    } catch (_) {}
  }

  Future<void> loadLibrary() async {
    if (!enableAudio && _extraMusicFolders.isEmpty) return;
    final gen = ++_libraryLoadGen;
    _libraryLoading = true;
    notifyListeners();
    try {
      final songs = <File>[];
      final seenPaths = <String>{};
      final foundArt = <String>{};
      if (enableAudio) {
        final dirPath = await getMusicDir();
        _musicDir = dirPath;
        await _scanAudioFiles(Directory(dirPath), songs, seenPaths, foundArt);
      }
      for (final extra in _extraMusicFolders) {
        await _scanAudioFiles(Directory(extra), songs, seenPaths, foundArt);
      }
      if (_disposed || gen != _libraryLoadGen) return;
      await _sortLibraryListAsync(songs);
      if (_disposed || gen != _libraryLoadGen) return;
      _librarySongs = songs;
      _existingArtFiles.addAll(foundArt);
      _rebuildLibraryIndex();
    } catch (_) {
      // Keep existing state if disk read fails
    } finally {
      if (!_disposed && gen == _libraryLoadGen) {
        _libraryLoading = false;
        notifyListeners();
      }
    }
  }

  void setLibrarySort(LibrarySort sort) {
    if (_librarySort == sort) return;
    _librarySort = sort;
    unawaited(
      _sortLibraryListAsync(_librarySongs).then((_) {
        if (!_disposed) notifyListeners();
      }),
    );
  }

  Future<void> _sortLibraryListAsync(List<File> list) async {
    if (_librarySort == LibrarySort.titleAsc) {
      list.sort(
        (a, b) =>
            songDisplayName(a.path)
                .toLowerCase()
                .compareTo(songDisplayName(b.path).toLowerCase()),
      );
    } else {
      final mtimes = <String, DateTime>{};
      final epoch = DateTime.fromMillisecondsSinceEpoch(0);
      for (final f in list) {
        try {
          mtimes[f.path] = (await f.stat()).modified;
        } catch (_) {
          mtimes[f.path] = epoch;
        }
      }
      list.sort(
        (a, b) => (mtimes[b.path] ?? epoch).compareTo(mtimes[a.path] ?? epoch),
      );
    }
  }

  Future<void> deleteSong(File file) async {
    final path = file.path;
    final imgPath = coverArtPathFor(path);
    try {
      if (await file.exists()) await file.delete();
      final img = File(imgPath);
      if (await img.exists()) await img.delete();
    } catch (_) {}

    _librarySongs.removeWhere((f) => f.path == path);
    _existingArtFiles.remove(imgPath);
    final countRemoved = _playCounts.remove(path) != null;
    _jamVotes.remove(path);
    _recentlyPlayed.remove(path);

    final updatedPlaylists = <String>[];
    for (final p in _playlists) {
      final list = _playlistTracks[p];
      if (list != null && list.remove(path)) {
        updatedPlaylists.add(p);
      }
    }
    final likedRemoved = _likedSongs.remove(path);

    int removedBeforeCurrent = 0;
    for (int i = 0; i < _localQueue.length; i++) {
      if (_localQueue[i] == path && i < _localQueueIndex) {
        removedBeforeCurrent++;
      }
    }
    for (int i = _localQueue.length - 1; i >= 0; i--) {
      if (_localQueue[i] == path) {
        _localQueue.removeAt(i);
        _shiftDjBoundaries(i, -1);
      }
    }
    _plannedShuffleLocalNext = null;
    if (_localQueue.isEmpty) {
      _localQueueIndex = -1;
    } else {
      _localQueueIndex = (_localQueueIndex - removedBeforeCurrent).clamp(
        0,
        _localQueue.length - 1,
      );
    }

    final deletedActive = _nowPlayingPath == path;
    if (deletedActive) {
      _playRequestId++;
      _volumeRampGen++;
      _pendingSeekTarget = null;
      _pendingStartSeek = null;
      _seekGuardUntil = null;
      await _cancelCrossfade(restoreVolume: false);
      if (enableAudio) {
        try {
          await player.stop();
        } catch (_) {}
      }
      _playerState = PlayerState.stopped;
      _isBuffering = false;
      _trackTransitioning = false;
      _startSeekInFlight = false;
      _playbackError = null;
      _nowPlayingTitle = null;
      _nowPlayingPath = null;
      _nowPlayingArtist = null;
      _currentStreamEntry = null;
      _currentStreamVideo = null;
      _activeSignalKey = null;
      _lastPalettePath = null;
      _isCurrentTrackStream = false;
      _playingFromTempCache = false;
      _activeStreamQuality = null;
      _activeStreamBitrateKbps = null;
      _adaptiveSteppedDown = false;
      _plannedShuffleLocalNext = null;
      _plannedShuffleStreamNext = null;
      _needsResumeLoad = false;
      _clearDjSessionState();
      _localQueueIndex = -1;
      _loopStart = null;
      _loopEnd = null;
      positionNotifier.value = Duration.zero;
      _duration = Duration.zero;
      _syncProxyActiveTrack(videoId: null);
      audioHandler?.clearPlayback();
    }

    _rebuildLibraryIndex();
    _invalidateCollectionCaches();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('recently_played', _recentlyPlayed);
      if (countRemoved) {
        await prefs.setString('play_counts_json', jsonEncode(_playCounts));
      }
      for (final p in updatedPlaylists) {
        final list = _playlistTracks[p];
        if (list != null) {
          await prefs.setStringList('playlist_$p', list);
        }
      }
      if (likedRemoved) {
        await prefs.setStringList('liked_songs', _likedSongs.toList());
      }
      if (deletedActive) {
        await prefs.remove('last_session_entry');
      }
    } catch (_) {}
    notifyListeners();
  }

  void clearPlaybackError() {
    if (_playbackError == null) return;
    _playbackError = null;
    notifyListeners();
  }

  Future<void> _persistSession() async {
    try {
      final entry =
          (_localQueue.isNotEmpty &&
              _localQueueIndex >= 0 &&
              _localQueueIndex < _localQueue.length)
          ? _localQueue[_localQueueIndex]
          : (_currentStreamEntry != null &&
                _currentStreamEntry!.startsWith('TITLE:'))
          ? _currentStreamEntry
          : (_nowPlayingTitle != null && isStreamMode)
          ? 'TITLE:$_nowPlayingTitle'
          : _nowPlayingPath;
      if (entry == null || entry.isEmpty || entry.startsWith('STREAM:')) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('last_session_entry', entry);
      await prefs.setInt(
        'last_session_pos_ms',
        positionNotifier.value.inMilliseconds,
      );
      await prefs.setInt('last_session_dur_ms', _duration.inMilliseconds);
      if (_localQueue.isNotEmpty) {
        final total = _localQueue.length;
        final center = _localQueueIndex.clamp(0, total - 1);
        final start = (center - 25).clamp(0, total > 100 ? total - 100 : 0);
        final end = (start + 100).clamp(0, total);
        await prefs.setStringList(
          'last_session_queue',
          _localQueue.sublist(start, end),
        );
      } else {
        await prefs.remove('last_session_queue');
      }
    } catch (_) {}
  }

  Future<void> _cancelCrossfade({bool restoreVolume = true}) async {
    if (!_crossfadeActive) return;
    _crossfadeGen++;
    _volumeRampGen++;
    _crossfadeActive = false;
    if (enableAudio && !_disposed) {
      try {
        await _crossfade.stop();
        if (restoreVolume && !_disposed) {
          await player.setVolume(_effectiveVolume());
        }
      } catch (_) {}
    }
  }

  /// Smooth 60ms volume micro-ramp eliminating digital pops/clicks on pause & resume.
  Future<void> _rampVolume(double from, double to, int gen) async {
    if (!enableAudio ||
        _disposed ||
        _isMuted ||
        _crossfadeActive ||
        _volumeRampGen != gen) {
      return;
    }
    const steps = 4;
    for (int i = 1; i <= steps; i++) {
      if (_disposed || _isMuted || _crossfadeActive || _volumeRampGen != gen) {
        return;
      }
      final v = (from + (to - from) * (i / steps)).clamp(0.0, 1.0);
      try {
        await player.setVolume(v);
      } catch (_) {}
      if (i < steps) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
    }
  }

  Future<void> playOrResume() async {
    if (!enableAudio || !hasTrack) return;
    _interruptedByAudioFocus = false;
    _resumeAfterAudioInterruption = false;
    if (_needsResumeLoad && _nowPlayingPath != null) {
      final resumeAt = _savedResumePosition > const Duration(seconds: 2)
          ? _savedResumePosition
          : null;
      _needsResumeLoad = false;
      if (_localQueue.isEmpty && _currentStreamVideo != null) {
        await playStreamTrack(
          _currentStreamVideo!,
          queue: _streamQueue,
          index: _streamQueueIndex,
          initialPosition: resumeAt,
        );
      } else {
        final targetEntry =
            (_localQueue.isNotEmpty &&
                _localQueueIndex >= 0 &&
                _localQueueIndex < _localQueue.length)
            ? _localQueue[_localQueueIndex]
            : _nowPlayingPath!;
        await playLocalTrack(
          targetEntry,
          queue: _localQueue.isNotEmpty ? _localQueue : null,
          index: _localQueueIndex >= 0 ? _localQueueIndex : null,
          preserveDj: _djActive,
          initialPosition: resumeAt,
        );
      }
      return;
    }
    if (!isPlaying) {
      if (_playerState == PlayerState.stopped ||
          _playerState == PlayerState.completed) {
        final Duration? resumeAt;
        if (_waitingForNetworkResume &&
            _networkResumePos > const Duration(seconds: 2)) {
          resumeAt = _networkResumePos;
        } else if (_playerState == PlayerState.completed) {
          // Track already finished; pressing Play restarts cleanly from 0:00.
          resumeAt = null;
        } else {
          final pos = positionNotifier.value;
          final nearEnd =
              _duration.inSeconds >= 10 && (_duration - pos).inSeconds <= 2;
          resumeAt = (pos > const Duration(seconds: 2) && !nearEnd)
              ? pos
              : null;
        }
        await retryCurrentStream(initialPosition: resumeAt);
      } else {
        await _activateAudioSession();
        if (_disposed) return;
        final gen = ++_volumeRampGen;
        final targetVol = _effectiveVolume();
        if (targetVol > 0.02 && !_isMuted) {
          try {
            await player.setVolume(0.0);
          } catch (_) {}
        }
        try {
          await player.resume();
        } catch (_) {
          if (_disposed) return;
          final pos = positionNotifier.value;
          await retryCurrentStream(
            initialPosition: pos > const Duration(seconds: 2) ? pos : null,
          );
          return;
        }
        if (_disposed) return;
        _lastPosAdvanceAt = DateTime.now();
        if (_isCurrentTrackStream &&
            !_playingFromTempCache &&
            _currentStreamVideo != null) {
          _syncProxyActiveTrack(
            videoId: _currentStreamVideo!.id.value,
            quality: _activeStreamQuality ?? _resolveEffectiveStreamQuality(),
          );
        }
        if (targetVol > 0.02 && !_isMuted && _volumeRampGen == gen) {
          unawaited(_rampVolume(0.0, targetVol, gen));
        }
      }
    }
  }

  Future<void> pausePlayback({
    bool fadeOut = true,
    bool preserveInterruption = false,
  }) async {
    if (!enableAudio) return;
    _lastPosTick = null;
    if (!preserveInterruption) {
      _interruptedByAudioFocus = false;
      _resumeAfterAudioInterruption = false;
    }
    _waitingForNetworkResume = false;
    _prefetchDelayTimer?.cancel();
    await _cancelCrossfade(restoreVolume: false);
    if (_isBuffering || _recoveringStream || _trackTransitioning) {
      _playRequestId++;
      _recoveryGen++;
      _recoveringStream = false;
      _trackTransitioning = false;
      _startSeekInFlight = false;
      _volumeRampGen++;
      _isBuffering = false;
      _bufferingStartedAt = null;
      _pendingStartSeek = null;
      try {
        await player.stop();
      } catch (_) {}
      _playerState = PlayerState.stopped;
      if (_isCurrentTrackStream && !_playingFromTempCache) {
        _syncProxyActiveTrack(videoId: null);
      }
      _syncWakeLock();
      audioHandler?.syncState();
      notifyListeners();
      return;
    }
    if (isPlaying) {
      final reqId = _playRequestId;
      final gen = ++_volumeRampGen;
      final baseVol = _effectiveVolume();
      if (fadeOut && baseVol > 0.02 && !_isMuted) {
        await _rampVolume(baseVol, 0.0, gen);
        if (_disposed || _playRequestId != reqId) {
          return;
        }
      }
      // Never skip player.pause() just because volume changed during the 60ms fade-out.
      await player.pause();
      if (!_disposed && _playRequestId == reqId && _volumeRampGen == gen) {
        try {
          await player.setVolume(_effectiveVolume());
        } catch (_) {}
      }
      if (_isCurrentTrackStream && !_playingFromTempCache) {
        LocalStreamProxy.instance.cancelBackgroundPrebuffer();
      }
      _syncWakeLock();
      audioHandler?.syncState();
      _persistSession();
      _flushListenSeconds();
    }
  }

  Future<void> togglePlayPause() async {
    if (!enableAudio || !hasTrack) return;
    if (isPlaying ||
        _isBuffering ||
        _recoveringStream ||
        _trackTransitioning ||
        _crossfadeActive) {
      await pausePlayback();
    } else {
      await playOrResume();
    }
  }

  Future<void> seek(Duration pos, {bool persist = true}) async {
    _lastPosTick = null;
    final maxMs = _duration.inMilliseconds;
    final targetMs = pos.inMilliseconds < 0
        ? 0
        : (maxMs > 0 && pos.inMilliseconds > maxMs
              ? maxMs
              : pos.inMilliseconds);
    final clamped = Duration(milliseconds: targetMs);
    positionNotifier.value = clamped;
    if (!enableAudio) return;
    await _cancelCrossfade();
    audioHandler?.syncPosition(clamped, force: true);
    if (_isBuffering || _recoveringStream) {
      _pendingStartSeek = clamped;
    } else if (_needsResumeLoad ||
        _playerState == PlayerState.stopped ||
        _playerState == PlayerState.completed) {
      _savedResumePosition = clamped;
      _needsResumeLoad = true;
    } else {
      _pendingSeekTarget = clamped;
      _seekGuardUntil = DateTime.now().add(const Duration(milliseconds: 800));
      await _drainSeekQueue();
    }
    if (persist) {
      _persistSession();
    }
  }

  Future<void> _drainSeekQueue() async {
    if (_seekInFlight || _disposed || !enableAudio) return;
    _seekInFlight = true;
    final reqId = _playRequestId;
    try {
      while (_pendingSeekTarget != null &&
          !_disposed &&
          _playRequestId == reqId) {
        final target = _pendingSeekTarget!;
        _pendingSeekTarget = null;
        _seekGuardUntil = DateTime.now().add(const Duration(milliseconds: 800));
        bool ok = false;
        try {
          await player.seek(target).timeout(const Duration(seconds: 4));
          ok = true;
        } catch (_) {
          ok = false;
        }
        if (_disposed || _playRequestId != reqId) return;
        if (ok) {
          _lastObservedPlayPos = target;
          _lastPosAdvanceAt = DateTime.now();
          if (_pendingSeekTarget == null) {
            positionNotifier.value = target;
            audioHandler?.syncPosition(target, force: true);
          }
          _seekGuardUntil = DateTime.now().add(
            const Duration(milliseconds: 350),
          );
        } else if (_isCurrentTrackStream &&
            _currentStreamVideo != null &&
            !_recoveringStream &&
            _streamRecoveryAttempts < 1) {
          // Rare non-WebM DASH stream fallback: cache locally where pull-mode seeking always succeeds.
          _pendingSeekTarget = null;
          await _seekViaCachedStream(_currentStreamVideo!, target, reqId);
          return;
        }
      }
    } finally {
      _seekInFlight = false;
      if (!_disposed && _pendingSeekTarget != null) {
        unawaited(_drainSeekQueue());
      }
    }
  }

  Future<void> _seekViaCachedStream(
    Video video,
    Duration target,
    int reqId,
  ) async {
    if (_disposed || _playRequestId != reqId || _recoveringStream) return;
    _recoveringStream = true;
    final myRecoveryGen = ++_recoveryGen;
    _streamRecoveryAttempts++;
    final wasPlaying = isPlaying;
    _isBuffering = true;
    _bufferingStartedAt = DateTime.now();
    _syncWakeLock();
    audioHandler?.syncState();
    notifyListeners();
    try {
      try {
        await player.stop();
      } catch (_) {}
      if (_disposed ||
          _playRequestId != reqId ||
          _recoveryGen != myRecoveryGen) {
        return;
      }
      final cacheQuality = _streamQuality == StreamQuality.high
          ? StreamQuality.balanced
          : _streamQuality;
      final tempPath = await YouTubeService.cacheStreamToTemp(
        video,
        quality: cacheQuality,
      ).timeout(const Duration(seconds: 35));
      if (_disposed ||
          _playRequestId != reqId ||
          _recoveryGen != myRecoveryGen) {
        return;
      }
      _nowPlayingPath = tempPath;
      _activeStreamQuality = cacheQuality;
      _activeStreamBitrateKbps = null;
      _playingFromTempCache = true;
      _warmTempVideoIds.add(video.id.value);
      _syncProxyActiveTrack(isLocalOrCached: true);
      await _playSourceSafely(
        DeviceFileSource(tempPath),
        initialPosition: target,
        reqId: reqId,
        forStream: true,
        timeout: const Duration(seconds: 12),
      );
      if (_disposed ||
          _playRequestId != reqId ||
          _recoveryGen != myRecoveryGen) {
        return;
      }
      if ((_playbackRate - 1.0).abs() > 0.01) {
        try {
          await player.setPlaybackRate(_playbackRate);
        } catch (_) {}
      }
      if (!wasPlaying) {
        try {
          await player.pause();
        } catch (_) {}
      }
      _lastObservedPlayPos = target;
      _lastPosAdvanceAt = DateTime.now();
      positionNotifier.value = target;
      audioHandler?.syncPosition(target, force: true);
      _isBuffering = false;
      _bufferingStartedAt = null;
      _playbackError = null;
      _recoveringStream = false;
      _syncWakeLock();
      audioHandler?.syncState();
      notifyListeners();
    } catch (_) {
      if (!_disposed &&
          _playRequestId == reqId &&
          _recoveryGen == myRecoveryGen) {
        _isBuffering = false;
        _bufferingStartedAt = null;
        _recoveringStream = false;
        _syncWakeLock();
        audioHandler?.syncState();
        notifyListeners();
      }
    } finally {
      if (_recoveryGen == myRecoveryGen) {
        _recoveringStream = false;
      }
    }
  }

  Future<void> seekRelative(Duration delta) async {
    await seek(positionNotifier.value + delta);
  }

  Future<void> setVolume(double v) async {
    _volumeRampGen++;
    _volume = v.clamp(0.0, 1.0);
    if (_volume > 0 && _isMuted) _isMuted = false;
    notifyListeners();
    if (enableAudio && !_crossfadeActive) {
      await player.setVolume(_effectiveVolume());
    }
    _debouncePref('pref_volume', () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble('pref_volume', _volume);
      } catch (_) {}
    });
  }

  Future<void> toggleMute() async {
    _volumeRampGen++;
    _isMuted = !_isMuted;
    notifyListeners();
    if (enableAudio) {
      if (_isMuted && _crossfadeActive) {
        try {
          await _crossfade.setVolume(0.0);
        } catch (_) {}
      }
      if (!_crossfadeActive || _isMuted) {
        await player.setVolume(_effectiveVolume());
      }
    }
  }

  Future<void> setStreamQuality(StreamQuality quality) async {
    if (_streamQuality == quality) return;
    _streamQuality = quality;
    if (!enableAudio || !isPlaying) {
      _activeStreamQuality = null;
      _activeStreamBitrateKbps = null;
      _adaptiveSteppedDown = false;
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pref_stream_quality', quality.name);
    } catch (_) {}
  }

  Future<void> toggleAdaptiveQuality() async {
    _adaptiveQualityEnabled = !_adaptiveQualityEnabled;
    if (!enableAudio || !isPlaying) {
      _activeStreamQuality = null;
      _activeStreamBitrateKbps = null;
      _adaptiveSteppedDown = false;
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_adaptive_quality', _adaptiveQualityEnabled);
    } catch (_) {}
  }

  Future<void> togglePrebufferNext() async {
    _prebufferNextEnabled = !_prebufferNextEnabled;
    if (!_prebufferNextEnabled) {
      _prefetchDelayTimer?.cancel();
    } else if (enableAudio &&
        isPlaying &&
        !_isBuffering &&
        !_recoveringStream) {
      _schedulePrefetchNextTrack();
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_prebuffer_next', _prebufferNextEnabled);
    } catch (_) {}
  }

  Future<void> toggleLoudnessNorm() async {
    _volumeRampGen++;
    _loudnessNormEnabled = !_loudnessNormEnabled;
    notifyListeners();
    if (enableAudio && !_crossfadeActive) {
      try {
        await player.setVolume(_effectiveVolume());
      } catch (_) {}
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_loudness_norm', _loudnessNormEnabled);
    } catch (_) {}
  }

  Future<bool> addExtraMusicFolder(String rawPath) async {
    var path = rawPath.trim();
    if (path.isEmpty) return false;
    if (enableAudio && Platform.isAndroid) {
      await AudioFxService.requestAudioPermission();
    }
    if (path.startsWith('~/') && !Platform.isWindows) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        path = '$home${path.substring(1)}';
      }
    }
    final dir = Directory(path);
    if (!await dir.exists()) return false;
    final resolved = dir.path;
    if (_extraMusicFolders.contains(resolved) || resolved == _musicDir) {
      return false;
    }
    _extraMusicFolders = [..._extraMusicFolders, resolved];
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('extra_music_folders', _extraMusicFolders);
    } catch (_) {}
    await loadLibrary();
    notifyListeners();
    return true;
  }

  Future<void> removeExtraMusicFolder(String path) async {
    if (!_extraMusicFolders.contains(path)) return;
    _extraMusicFolders = _extraMusicFolders.where((p) => p != path).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('extra_music_folders', _extraMusicFolders);
    } catch (_) {}
    if (!enableAudio && _extraMusicFolders.isEmpty) {
      _librarySongs = [];
      _rebuildLibraryIndex();
      notifyListeners();
      return;
    }
    await loadLibrary();
    notifyListeners();
  }

  Future<StorageUsageReport> computeStorageUsage() async {
    if (!enableAudio) {
      return const StorageUsageReport(
        offlineBytes: 0,
        streamCacheBytes: 0,
        artCacheBytes: 0,
        cachedVideoIdCount: 0,
      );
    }
    final musicDir = _musicDir ?? await getMusicDir();
    return YouTubeService.computeStorageUsage(
      musicDir: musicDir,
      artCacheDir: _artCacheDir,
    );
  }

  Future<int> clearStreamCache() async {
    _warmTempVideoIds.clear();
    if (!enableAudio) return 0;
    LocalStreamProxy.instance.clearCache();
    if (_isCurrentTrackStream && !_playingFromTempCache) {
      _bufferedFractionNotifier.value = 0.0;
      _lastStreamBufferBand = 0;
      notifyListeners();
    }
    return YouTubeService.clearStreamCache();
  }

  Future<void> setEqEnabled(bool enabled) async {
    _eqState = _eqState.copyWith(enabled: enabled);
    notifyListeners();
    await AudioFxService.applyFullState(_eqState);
  }

  Future<void> applyEqPreset(EqPreset preset) async {
    final count = _eqState.bandLevels.length;
    final levels = List<int>.generate(
      count,
      (i) => i < preset.bandMillibels.length
          ? preset.bandMillibels[i].clamp(_eqState.minLevel, _eqState.maxLevel)
          : 0,
    );
    _eqState = _eqState.copyWith(
      enabled: true,
      activePresetId: preset.id,
      bandLevels: levels,
      bassStrength: preset.bassBoostStrength.clamp(0, 1000),
    );
    notifyListeners();
    await AudioFxService.applyFullState(_eqState);
  }

  Future<void> setEqBandLevel(int index, int level) async {
    if (index < 0 || index >= _eqState.bandLevels.length) return;
    final updated = List<int>.from(_eqState.bandLevels);
    updated[index] = level.clamp(_eqState.minLevel, _eqState.maxLevel);
    _eqState = _eqState.copyWith(
      enabled: true,
      activePresetId: 'custom',
      bandLevels: updated,
    );
    notifyListeners();
    _debouncePref('pref_eq', () => AudioFxService.applyFullState(_eqState));
  }

  Future<void> setEqBassBoost(int strength) async {
    _eqState = _eqState.copyWith(
      enabled: true,
      bassStrength: strength.clamp(0, 1000),
    );
    notifyListeners();
    _debouncePref('pref_eq', () => AudioFxService.applyFullState(_eqState));
  }

  Future<void> applyOnboardingSeeds({
    required List<String> genres,
    required List<String> artists,
  }) async {
    for (final g in genres) {
      final key = g.trim().toLowerCase();
      if (key.isEmpty) continue;
      _tasteProfile.genreAffinity[key] =
          ((_tasteProfile.genreAffinity[key] ?? 0.0) + 2.5).clamp(-10.0, 30.0);
    }
    for (final a in artists) {
      final key = a.trim().toLowerCase();
      if (key.isEmpty) continue;
      _tasteProfile.artistAffinity[key] =
          ((_tasteProfile.artistAffinity[key] ?? 0.0) + 3.0).clamp(-10.0, 30.0);
    }
    _onboardingDismissed = true;
    notifyListeners();
    await _persistTasteProfile();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_onboarding_dismissed', true);
    } catch (_) {}
  }

  Future<void> dismissOnboarding() async {
    if (_onboardingDismissed) return;
    _onboardingDismissed = true;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_onboarding_dismissed', true);
    } catch (_) {}
  }

  Future<void> toggleShuffle() async {
    _shuffle = !_shuffle;
    _plannedShuffleLocalNext = null;
    _plannedShuffleStreamNext = null;
    notifyListeners();
    if (enableAudio &&
        _prebufferNextEnabled &&
        isPlaying &&
        !_isBuffering &&
        !_recoveringStream) {
      _schedulePrefetchNextTrack();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_shuffle', _shuffle);
    } catch (_) {}
  }

  Future<void> toggleRepeat() async {
    _repeat = !_repeat;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_repeat', _repeat);
    } catch (_) {}
  }

  Future<void> setCrossfadeSeconds(int seconds) async {
    _crossfadeSeconds = seconds.clamp(0, 12);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('pref_crossfade_seconds', _crossfadeSeconds);
      await prefs.setBool('pref_crossfade', _crossfadeSeconds > 0);
    } catch (_) {}
  }

  Future<void> toggleAutoplay() async {
    _autoplayEnabled = !_autoplayEnabled;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_autoplay', _autoplayEnabled);
    } catch (_) {}
  }

  Future<void> toggleThemeMode() async {
    _themeMode = _themeMode == ThemeMode.dark
        ? ThemeMode.light
        : ThemeMode.dark;
    themeModeNotifier.value = _themeMode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'pref_theme_mode',
        _themeMode == ThemeMode.light ? 'light' : 'dark',
      );
    } catch (_) {}
  }

  Future<void> setPlaybackRate(double rate) async {
    _playbackRate = rate.clamp(0.5, 2.0);
    notifyListeners();
    if (enableAudio) {
      try {
        await player.setPlaybackRate(_playbackRate);
        await _crossfadePlayer?.setPlaybackRate(_playbackRate);
      } catch (_) {}
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('pref_playback_rate', _playbackRate);
    } catch (_) {}
  }

  /// Cycles A-B section loop: unset -> mark A -> mark B (loop active) -> clear.
  /// Returns a crisp human-readable status label for immediate feedback.
  String? toggleABLoop() {
    if (!hasTrack) return null;
    String status;
    if (_loopStart == null) {
      _loopStart = positionNotifier.value;
      _loopEnd = null;
      status = 'Loop start A set at ${formatDuration(_loopStart!)}';
    } else if (_loopEnd == null) {
      final cur = positionNotifier.value;
      if (cur > _loopStart! + const Duration(seconds: 1)) {
        _loopEnd = cur;
        status =
            'Looping ${formatDuration(_loopStart!)} to ${formatDuration(_loopEnd!)}';
      } else {
        _loopStart = null;
        _loopEnd = null;
        status = 'A-B loop cleared';
      }
    } else {
      _loopStart = null;
      _loopEnd = null;
      status = 'A-B loop cleared';
    }
    notifyListeners();
    return status;
  }

  Future<void> toggleInspector() async {
    _showInspector = !_showInspector;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_show_inspector', _showInspector);
    } catch (_) {}
  }

  void setInspectorTab(int tab) {
    final clamped = tab.clamp(0, 2);
    if (_inspectorTab == clamped && _showInspector) return;
    _inspectorTab = clamped;
    _showInspector = true;
    notifyListeners();
  }

  Future<void> _recordPlay(String key) async {
    if (key.isEmpty || key.startsWith('STREAM:')) return;
    _activeSignalKey = key;
    _completionRecordedForActive = false;
    _playCounts[key] = (_playCounts[key] ?? 0) + 1;
    final h = DateTime.now().hour.clamp(0, 23);
    _hourBuckets[h] = _hourBuckets[h] + 1;
    _tasteProfile.recordPlayStart(
      entry: key,
      genre: trackMetadataFor(key)?.genre,
    );
    _invalidateCollectionCaches();
    _debouncePref('play_telemetry', () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('play_counts_json', jsonEncode(_playCounts));
        await prefs.setString(
          'listen_hour_buckets_json',
          jsonEncode(_hourBuckets),
        );
        await prefs.setString(
          'taste_memory_json',
          jsonEncode(_tasteProfile.toJson()),
        );
      } catch (_) {}
    });
  }

  Future<void> _flushListenSeconds() async {
    if (_unsavedListenSeconds <= 0) return;
    _unsavedListenSeconds = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('total_listen_seconds', _totalListenSeconds);
    } catch (_) {}
  }

  void setSleepEndOfTrack(bool enabled) {
    if (enabled) {
      _sleepTimer?.cancel();
      _sleepTimer = null;
      _sleepSecondsLeft = 0;
      if (enableAudio) {
        player.setVolume(_effectiveVolume());
      }
    }
    _sleepEndOfTrack = enabled;
    notifyListeners();
  }

  void startSleepTimer(int minutes) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepEndOfTrack = false;
    _sleepSecondsLeft = minutes > 0 ? minutes * 60 : 0;
    if (minutes <= 0 && enableAudio) {
      player.setVolume(_effectiveVolume());
    }
    notifyListeners();
    if (minutes <= 0) return;

    int lastNotifiedMinutes = sleepMinutesLeft;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) {
        _sleepTimer?.cancel();
        _sleepTimer = null;
        return;
      }
      _sleepSecondsLeft--;
      if (_sleepSecondsLeft > 0 &&
          _sleepSecondsLeft <= 10 &&
          enableAudio &&
          isPlaying &&
          !_isMuted &&
          !_crossfadeActive) {
        final factor = _sleepSecondsLeft / 10.0;
        player.setVolume((_effectiveVolume() * factor).clamp(0.0, 1.0));
      }
      if (_sleepSecondsLeft <= 0) {
        _sleepTimer?.cancel();
        _sleepTimer = null;
        _sleepSecondsLeft = 0;
        if (enableAudio) {
          pausePlayback(fadeOut: false).whenComplete(() {
            if (!_disposed) {
              player.setVolume(_effectiveVolume());
            }
          });
        }
        notifyListeners();
        return;
      }
      final currentMins = sleepMinutesLeft;
      if (currentMins != lastNotifiedMinutes || _sleepSecondsLeft <= 10) {
        lastNotifiedMinutes = currentMins;
        notifyListeners();
      }
    });
  }

  Future<void> _addToRecentlyPlayed(String path) async {
    if (path.startsWith('STREAM:')) return;
    _recentlyPlayed.remove(path);
    _recentlyPlayed.insert(0, path);
    if (_recentlyPlayed.length > 20) {
      _recentlyPlayed = _recentlyPlayed.sublist(0, 20);
    }
    _debouncePref('recently_played', () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('recently_played', _recentlyPlayed);
      } catch (_) {}
    });
  }

  Future<void> _extractPalette(String? path) async {
    if (_disposed || path == null || path == _lastPalettePath) return;
    _lastPalettePath = path;
    if (path.startsWith('STREAM:')) return;
    final imgPath = cachedArtPathFor(path);
    if (imgPath == null || !_existingArtFiles.contains(imgPath)) return;
    try {
      final scheme = await ColorScheme.fromImageProvider(
        provider: ResizeImage(FileImage(File(imgPath)), width: 96, height: 96),
        brightness: Brightness.dark,
        dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
      );
      if (_disposed || _lastPalettePath != path) return;
      _artPrimary = scheme.primary;
      _artSecondary = scheme.primaryContainer;
      notifyListeners();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _batchCancelled = true;
    _crossfadeActive = false;
    _waitingForNetworkResume = false;
    _flushListenSeconds();
    for (final t in _prefsDebounceTimers.values) {
      t.cancel();
    }
    _prefsDebounceTimers.clear();
    _prefetchDelayTimer?.cancel();
    _djFeedbackBannerTimer?.cancel();
    _metadataClient?.close();
    _metadataClient = null;
    audioHandler?.disposeSubscriptions();
    _stateSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _completeSub?.cancel();
    _eventErrorSub?.cancel();
    _connectivitySub?.cancel();
    _interruptionSub?.cancel();
    _noisySub?.cancel();
    _stallTimer?.cancel();
    _sleepTimer?.cancel();
    if (_proxyBufferListenerBound) {
      _proxyBufferListenerBound = false;
      LocalStreamProxy.instance.bufferProgressNotifier.removeListener(
        _onProxyBufferProgress,
      );
    }
    if (enableAudio) {
      if (_audioSession != null) {
        unawaited(_audioSession!.setActive(false).catchError((_) => false));
      }
      if (_wakeLockHeld || _wakeLockDesired) {
        _wakeLockHeld = false;
        _wakeLockDesired = false;
        unawaited(AudioFxService.setPlaybackWakeLock(false));
      }
      LocalStreamProxy.instance.setActiveTrackKey(null, _streamQuality);
      LocalStreamProxy.instance.stop();
    }
    lanSync.stopServer();
    wifiJam.stop();
    positionNotifier.dispose();
    _bufferedFractionNotifier.dispose();
    themeModeNotifier.dispose();
    _player?.dispose();
    _crossfadePlayer?.dispose();
    super.dispose();
  }
}
