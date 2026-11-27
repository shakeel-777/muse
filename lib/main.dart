import 'dart:io';
import 'dart:math' as math;
import 'playlists.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:audio_service/audio_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:palette_generator/palette_generator.dart';
import 'package:flutter_tts/flutter_tts.dart';

// ─── Shared Helpers ───────────────────────────────────────────────────────────
String sanitizeSongTitle(String title, String fallbackId) {
  final clean = title.replaceAll(RegExp(r'[^a-zA-Z0-9 \-]'), '').trim();
  return clean.isEmpty ? fallbackId : clean;
}

String coverArtPathFor(String audioPath) {
  return audioPath.replaceAll(
    RegExp(r'\.(m4a|mp3|webm|ogg|aac)$', caseSensitive: false),
    '.jpg',
  );
}

String songDisplayName(String audioPath) {
  return audioPath.split('/').last.replaceAll(
    RegExp(r'\.(m4a|mp3|webm|ogg|aac)$', caseSensitive: false),
    '',
  );
}

YoutubeApiClient _createVisionOsClient() {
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

Future<void> _downloadCoverArt(Video video, String audioFilePath) async {
  final imgPath = coverArtPathFor(audioFilePath);
  if (File(imgPath).existsSync()) return;
  try {
    var imgRes = await http
        .get(Uri.parse(video.thumbnails.highResUrl))
        .timeout(const Duration(seconds: 8));
    if (imgRes.statusCode != 200) {
      imgRes = await http
          .get(Uri.parse(video.thumbnails.mediumResUrl))
          .timeout(const Duration(seconds: 8));
    }
    if (imgRes.statusCode != 200) {
      imgRes = await http
          .get(Uri.parse(video.thumbnails.lowResUrl))
          .timeout(const Duration(seconds: 8));
    }
    if (imgRes.statusCode == 200 && imgRes.bodyBytes.isNotEmpty) {
      await File(imgPath).writeAsBytes(imgRes.bodyBytes);
    }
  } catch (_) {}
}

Future<String?> resolveYtDlpExecutable() async {
  final home = Platform.environment['HOME'] ?? '/home/shakeel';
  final candidates = [
    '$home/.local/bin/yt-dlp',
    '$home/tools/yt_venv/bin/yt-dlp',
    '$home/yt_venv/bin/yt-dlp',
    '/usr/bin/yt-dlp',
    '/usr/local/bin/yt-dlp',
  ];
  for (final candidate in candidates) {
    if (await File(candidate).exists()) return candidate;
  }
  try {
    final result = await Process.run('which', ['yt-dlp']);
    if (result.exitCode == 0) {
      final path = result.stdout.toString().trim();
      if (path.isNotEmpty) return path;
    }
  } catch (_) {}
  return null;
}

// ─── Global audio player ──────────────────────────────────────────────────────
final AudioPlayer gPlayer = AudioPlayer();
final AudioPlayer gCrossfadePlayer = AudioPlayer(); // second player for crossfade
bool gCrossfadeEnabled = true;
bool _crossfadeActive = false;

Future<void> doCrossfade(String nextPath, int nextIndex) async {
  if (_crossfadeActive) return;
  _crossfadeActive = true;
  try {
    await gCrossfadePlayer.setVolume(0);
    await gCrossfadePlayer.play(DeviceFileSource(nextPath));
    // Fade over 3 seconds (30 steps × 100ms)
    for (int i = 1; i <= 30; i++) {
      if (!_crossfadeActive) {
        // Cancelled by a manual skip!
        await gCrossfadePlayer.stop();
        return;
      }
      await Future.delayed(const Duration(milliseconds: 100));
      final v = i / 30.0;
      await gCrossfadePlayer.setVolume(v);
      await gPlayer.setVolume(1.0 - v);
    }
    if (!_crossfadeActive) {
      await gCrossfadePlayer.stop();
      return;
    }
    await gPlayer.stop();
    await gPlayer.setVolume(1.0);

    if (nextIndex >= 0 && nextIndex < gPlaylist.length) {
      gPlaylistIndex = nextIndex;
    }

    // Crossfade finished smoothly! Now update the UI and system notification.
    final name = songDisplayName(nextPath);
    nowPlayingTitle.value = name;
    nowPlayingPath.value = nextPath;

    addToRecentlyPlayed(nextPath);
    final imgPath = coverArtPathFor(nextPath);
    audioHandler?.updateItem(MediaItem(
      id: nextPath,
      album: 'Muse',
      title: name,
      artist: 'Downloaded from YouTube',
      artUri: File(imgPath).existsSync() ? Uri.file(imgPath) : null,
    ));

    // Swap: copy crossfade player's source to main player
    await gPlayer.play(DeviceFileSource(nextPath));
    await gCrossfadePlayer.stop();
  } catch (_) {}
  _crossfadeActive = false;
}

MyAudioHandler? audioHandler;

class MyAudioHandler extends BaseAudioHandler with SeekHandler {
  void updateItem(MediaItem item) {
    mediaItem.add(item);
  }

  MyAudioHandler() {
    gPlayer.onPlayerStateChanged.listen((state) {
      final playing = state == PlayerState.playing;
      playbackState.add(playbackState.value.copyWith(
        playing: playing,
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        processingState: state == PlayerState.completed 
            ? AudioProcessingState.completed 
            : AudioProcessingState.ready,
      ));
    });
    gPlayer.onPositionChanged.listen((pos) {
      playbackState.add(playbackState.value.copyWith(updatePosition: pos));
    });
  }

  @override
  Future<void> play() => gPlayer.resume();

  @override
  Future<void> pause() => gPlayer.pause();

  @override
  Future<void> seek(Duration position) => gPlayer.seek(position);

  @override
  Future<void> skipToNext() async => playNext();

  @override
  Future<void> skipToPrevious() async => playPrev();

  @override
  Future<void> playFromSearch(String query, [Map<String, dynamic>? extras]) async {
    if (query.isEmpty) return;

    // Announce to system we are searching
    mediaItem.add(MediaItem(id: 'search', title: 'Searching for $query...', album: 'Muse'));

    final yt = YoutubeExplode(httpClient: YoutubeHttpClient(CustomHttpClient()));
    try {
      final results = await yt.search.search(query);
      if (results.isEmpty) return;

      final v = results.first;
      final musicDir = await getMusicDir();
      final clean = sanitizeSongTitle(v.title, v.id.value);
      final path = '$musicDir/$clean.m4a';
      final file = File(path);

      if (!file.existsSync() || file.lengthSync() == 0) {
        mediaItem.add(MediaItem(id: 'dl', title: 'Downloading $query...', album: 'Muse'));
        final res = await downloadSong(v, (_) {});
        if (res.startsWith('ERROR:')) {
          mediaItem.add(MediaItem(id: 'err', title: 'Download failed', album: 'Muse'));
          return;
        }
      }

      // Inject into current queue
      if (gPlaylist.isEmpty || gPlaylistIndex < 0) {
        gPlaylist.add(path);
        gPlaylistIndex = gPlaylist.length - 1;
      } else {
        final insertAt = (gPlaylistIndex + 1).clamp(0, gPlaylist.length);
        gPlaylist.insert(insertAt, path);
        gPlaylistIndex = insertAt;
      }
      playGlobal(path);
    } catch (_) {
      mediaItem.add(MediaItem(id: 'err', title: 'Search failed', album: 'Muse'));
    } finally {
      yt.close();
    }
  }
}


final ValueNotifier<String?> nowPlayingTitle = ValueNotifier(null);
final ValueNotifier<String?> nowPlayingPath  = ValueNotifier(null);
List<String> gPlaylist = [];
int gPlaylistIndex = -1;
List<String> gRecentlyPlayed = [];
// Stream queue: holds Video objects for online playback auto-advance
List<dynamic> gStreamQueue = [];
int gStreamQueueIndex = -1;

// ─── Sleep Timer ──────────────────────────────────────────────────────────────
Timer? gSleepTimer;
int gSleepMinutesLeft = 0;
final ValueNotifier<int> sleepTimerNotifier = ValueNotifier(0);

void startSleepTimer(int minutes) {
  gSleepTimer?.cancel();
  gSleepMinutesLeft = minutes;
  sleepTimerNotifier.value = minutes;
  if (minutes == 0) return;
  gSleepTimer = Timer.periodic(const Duration(minutes: 1), (_) {
    gSleepMinutesLeft--;
    sleepTimerNotifier.value = gSleepMinutesLeft;
    if (gSleepMinutesLeft <= 0) {
      gPlayer.pause();
      gSleepTimer?.cancel();
      gSleepTimer = null;
      sleepTimerNotifier.value = 0;
    }
  });
}

int? _getNextIndex() {
  if (gPlaylist.isEmpty) return null;
  if (gPlaylistIndex < 0 || gPlaylistIndex >= gPlaylist.length) return 0;
  if (gRepeat) return gPlaylistIndex;
  if (gShuffle) {
    if (gPlaylist.length == 1) return 0;
    return (gPlaylistIndex + 1 + (DateTime.now().millisecond % (gPlaylist.length - 1))) % gPlaylist.length;
  }
  final nextIdx = gPlaylistIndex + 1;
  if (nextIdx >= gPlaylist.length) return null;
  return nextIdx;
}

void addToRecentlyPlayed(String path) {
  gRecentlyPlayed.remove(path);
  gRecentlyPlayed.insert(0, path);
  if (gRecentlyPlayed.length > 20) gRecentlyPlayed = gRecentlyPlayed.sublist(0, 20);
}

bool gShuffle = false;
bool gRepeat = false;

void playNext() {
  // If we're in stream mode, advance the stream queue
  if (gPlaylist.isEmpty && gStreamQueue.isNotEmpty) {
    if (gStreamQueueIndex < 0 || gStreamQueueIndex >= gStreamQueue.length) {
      gStreamQueueIndex = 0;
    } else if (!gRepeat) {
      if (gShuffle && gStreamQueue.length > 1) {
        gStreamQueueIndex = (gStreamQueueIndex + 1 + (DateTime.now().millisecondsSinceEpoch % (gStreamQueue.length - 1))) % gStreamQueue.length;
      } else {
        gStreamQueueIndex = (gStreamQueueIndex + 1) % gStreamQueue.length;
      }
    }
    final nextVideo = gStreamQueue[gStreamQueueIndex];
    if (nextVideo is Video) {
      playStreamGlobal(nextVideo);
    }
    return;
  }
  if (gPlaylist.isEmpty) return;
  if (gPlaylistIndex < 0 || gPlaylistIndex >= gPlaylist.length) {
    gPlaylistIndex = 0;
  } else if (!gRepeat) {
    if (gShuffle && gPlaylist.length > 1) {
      gPlaylistIndex = (gPlaylistIndex + 1 + (DateTime.now().millisecondsSinceEpoch % (gPlaylist.length - 1))) % gPlaylist.length;
    } else {
      gPlaylistIndex = (gPlaylistIndex + 1) % gPlaylist.length;
    }
  }
  playGlobal(gPlaylist[gPlaylistIndex]);
}

void playPrev() {
  if (gPlaylist.isEmpty && gStreamQueue.isNotEmpty) {
    if (gStreamQueueIndex < 0 || gStreamQueueIndex >= gStreamQueue.length) {
      gStreamQueueIndex = 0;
    } else if (!gRepeat) {
      gStreamQueueIndex = (gStreamQueueIndex - 1 + gStreamQueue.length) % gStreamQueue.length;
    }
    final prevVideo = gStreamQueue[gStreamQueueIndex];
    if (prevVideo is Video) {
      playStreamGlobal(prevVideo);
    }
    return;
  }
  if (gPlaylist.isEmpty) return;
  if (gPlaylistIndex < 0 || gPlaylistIndex >= gPlaylist.length) {
    gPlaylistIndex = 0;
  } else if (!gRepeat) {
    gPlaylistIndex = (gPlaylistIndex - 1 + gPlaylist.length) % gPlaylist.length;
  }
  playGlobal(gPlaylist[gPlaylistIndex]);
}

final ValueNotifier<Set<String>> likedSongs = ValueNotifier({});

Future<void> loadLikedSongs() async {
  final prefs = await SharedPreferences.getInstance();
  likedSongs.value = (prefs.getStringList('liked_songs') ?? []).toSet();
}

Future<void> toggleLike(String path) async {
  final prefs = await SharedPreferences.getInstance();
  final liked = Set<String>.from(likedSongs.value);
  if (liked.contains(path)) {
    liked.remove(path);
  } else {
    liked.add(path);
  }
  likedSongs.value = liked;
  await prefs.setStringList('liked_songs', liked.toList());
}

void setupGlobalAudio() {
  // Crossfade trigger: when 5 seconds remain, fade to next song
  gPlayer.onPositionChanged.listen((pos) async {
    if (!gCrossfadeEnabled || _crossfadeActive) return;
    final dur = await gPlayer.getDuration();
    if (dur == null || dur.inSeconds < 10) return;
    final remaining = dur - pos;
    if (remaining.inSeconds <= 5 && remaining.inSeconds > 0) {
      final nextIdx = _getNextIndex();
      if (nextIdx != null && nextIdx < gPlaylist.length) {
        // Do NOT update UI or gPlaylistIndex here! Wait for the crossfade to finish.
        doCrossfade(gPlaylist[nextIdx], nextIdx);
      }
    }
  });

  gPlayer.onPlayerComplete.listen((_) {
    playNext();
  });
}


void playStreamGlobal(Video v) async {
  // Cancel any active crossfade
  _crossfadeActive = false;
  await gCrossfadePlayer.stop();
  await gPlayer.stop();
  await gPlayer.setVolume(1.0); // reset volume
  // Clear local playlist so playNext() uses stream queue
  gPlaylist = [];
  gPlaylistIndex = -1;

  var name = v.title.replaceAll(RegExp(r'\(.*?\)'), '').replaceAll(RegExp(r'\[.*?\]'), '').trim();
  name = name.replaceAll(RegExp(r'official video', caseSensitive: false), '').replaceAll(RegExp(r'official audio', caseSensitive: false), '').replaceAll(RegExp(r'music video', caseSensitive: false), '').trim();
  if (name.isEmpty) name = v.title;
  nowPlayingTitle.value = name;
  nowPlayingPath.value = 'STREAM:${v.id.value}';
  // If not already in the stream queue at this index, add it
  if (gStreamQueue.isEmpty || gStreamQueueIndex < 0 ||
      gStreamQueueIndex >= gStreamQueue.length ||
      (gStreamQueue[gStreamQueueIndex] as dynamic).id.value != v.id.value) {
    gStreamQueue = [v];
    gStreamQueueIndex = 0;
  }

  audioHandler?.updateItem(MediaItem(
    id: v.id.value,
    album: 'Muse (Streaming)',
    title: name,
    artist: v.author,
    artUri: Uri.tryParse(v.thumbnails.highResUrl),
  ));

  // Stream by downloading to a temporary cache first (bypasses YouTube 403 blocks)
  final yt = YoutubeExplode();
  IOSink? fileStream;
  File? tempFile;
  try {
    final visionOsClient = _createVisionOsClient();
    final manifest = await yt.videos.streamsClient.getManifest(v.id.value, ytClients: [visionOsClient]);
    final audioInfo = manifest.audioOnly.withHighestBitrate();

    final tempDir = await getTemporaryDirectory();
    final clean = sanitizeSongTitle(v.title, v.id.value);
    final tempPath = '${tempDir.path}/$clean.m4a';
    tempFile = File(tempPath);

    // Only download if not already cached
    if (!tempFile.existsSync() || tempFile.lengthSync() == 0) {
      final stream = yt.videos.streamsClient.get(audioInfo);
      fileStream = tempFile.openWrite();
      await for (final chunk in stream) {
        fileStream.add(chunk);
      }
      await fileStream.flush();
      await fileStream.close();
      fileStream = null;

      await _downloadCoverArt(v, tempPath);
    }

    // Update path so UI can load the temp image and lyrics
    nowPlayingPath.value = tempPath;

    // Play the cached temp file
    await gPlayer.play(DeviceFileSource(tempPath));
  } catch (_) {
    if (fileStream != null) {
      try {
        await fileStream.close();
      } catch (_) {}
    }
    if (tempFile != null && await tempFile.exists()) {
      try {
        await tempFile.delete();
      } catch (_) {}
    }
  } finally {
    yt.close();
  }
}

void playGlobal(String path) async {
  // Cancel any active crossfade
  _crossfadeActive = false;
  await gCrossfadePlayer.stop();
  await gPlayer.stop();
  await gPlayer.setVolume(1.0); // reset volume

  final name = songDisplayName(path);
  nowPlayingTitle.value = name;
  nowPlayingPath.value = path;

  final imgPath = coverArtPathFor(path);
  final imgUri = File(imgPath).existsSync() ? Uri.file(imgPath) : null;

  audioHandler?.updateItem(MediaItem(
    id: path,
    album: 'Muse',
    title: name,
    artist: 'Downloaded from YouTube',
    artUri: imgUri,
  ));

  addToRecentlyPlayed(path);
  gPlayer.play(DeviceFileSource(path));
}

class CustomHttpClient extends http.BaseClient {
  final http.Client _inner = http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['User-Agent'] = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36';
    request.headers['Accept-Language'] = 'en-US,en;q=0.9';
    return _inner.send(request);
  }
}

// ─── Platform-aware download helper ──────────────────────────────────────────
Future<String> getMusicDir() async {
  if (Platform.isAndroid) {
    final dir = await getApplicationDocumentsDirectory();
    final music = Directory('${dir.path}/Music');
    if (!await music.exists()) await music.create(recursive: true);
    return music.path;
  } else {
    // Linux desktop
    final home = Platform.environment['HOME'] ?? '/home/shakeel';
    final music = Directory('$home/Music');
    if (!await music.exists()) await music.create(recursive: true);
    return music.path;
  }
}

Future<String> downloadSong(Video video, Function(double) onProgress) async {
  final musicDir = await getMusicDir();
  final clean = sanitizeSongTitle(video.title, video.id.value);
  final filePath = '$musicDir/$clean.m4a';
  final file = File(filePath);

  // Skip if already downloaded (real file)
  if (await file.exists() && await file.length() > 0) {
    onProgress(1.0);
    return filePath;
  }

  // Delete ghost 0-byte file
  if (await file.exists()) await file.delete();

  await _downloadCoverArt(video, filePath);

  if (Platform.isAndroid) {
    // ── Android: stream directly via youtube_explode_dart ──
    IOSink? sink;
    final yt = YoutubeExplode();
    try {
      final visionOsClient = _createVisionOsClient();
      final manifest = await yt.videos.streamsClient.getManifest(video.id.value, ytClients: [visionOsClient]);
      final streamInfo = manifest.audioOnly.withHighestBitrate();
      final stream = yt.videos.streamsClient.get(streamInfo);
      final total = streamInfo.size.totalBytes;
      num downloaded = 0;
      sink = file.openWrite();
      await for (final chunk in stream) {
        sink.add(chunk);
        downloaded += chunk.length;
        if (total > 0) {
          onProgress((downloaded / total).clamp(0.01, 0.99));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      onProgress(1.0);
      return filePath;
    } catch (e) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (await file.exists()) await file.delete();
      return 'ERROR: $e';
    } finally {
      yt.close();
    }
  } else {
    // ── Linux: use yt-dlp (bypasses 403) ──
    final ytdlp = await resolveYtDlpExecutable();
    if (ytdlp == null) {
      return 'ERROR: yt-dlp executable not found';
    }
    onProgress(0.01);

    try {
      final proc = await Process.start(ytdlp, [
        '--newline', '--no-warnings',
        '-f', 'bestaudio[ext=m4a]/bestaudio',
        '-o', filePath,
        '--',
        'https://www.youtube.com/watch?v=${video.id.value}',
      ]);

      proc.stderr.drain();
      proc.stdout.transform(utf8.decoder).listen((line) {
        final m = RegExp(r'\[download\]\s+(\d+\.?\d*)%').firstMatch(line);
        if (m != null) {
          final pct = (double.tryParse(m.group(1)!) ?? 0) / 100.0;
          onProgress(pct.clamp(0.01, 0.99));
        }
      });

      final exitCode = await proc.exitCode;

      if (exitCode == 0 && await file.exists() && await file.length() > 0) {
        onProgress(1.0);
        return filePath;
      } else {
        if (await file.exists()) await file.delete();
        return 'ERROR: yt-dlp exited with code $exitCode';
      }
    } catch (e) {
      if (await file.exists()) await file.delete();
      return 'ERROR: $e';
    }
  }
}

// ─── Main ─────────────────────────────────────────────────────────────────────
final FlutterTts gTts = FlutterTts();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final audioContext = AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: true,
      stayAwake: true,
      contentType: AndroidContentType.music,
      usageType: AndroidUsageType.media,
      audioFocus: AndroidAudioFocus.gain,
    ),
  );
  AudioPlayer.global.setAudioContext(audioContext);
  setupGlobalAudio();
  loadLikedSongs();

  try {
    audioHandler = await AudioService.init(
      builder: () => MyAudioHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.example.muse.channel.audio',
        androidNotificationChannelName: 'Muse Audio Playback',
        androidNotificationOngoing: true,
      ),
    );
  } catch (_) {
    audioHandler = MyAudioHandler();
  }

  if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
    try {
      await gTts.awaitSpeakCompletion(true);
    } catch (_) {}
  }

  runApp(const MuseApp());
}

class MuseApp extends StatelessWidget {
  const MuseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Muse',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121212),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF1DB954),
          surface: Color(0xFF282828),
        ),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: Colors.black,
          selectedItemColor: Color(0xFF1DB954),
          unselectedItemColor: Color(0xFFB3B3B3),
          type: BottomNavigationBarType.fixed,
        ),
      ),
      home: const MainShell(),
    );
  }
}

// ─── Main Shell ───────────────────────────────────────────────────────────────
class MainShell extends StatefulWidget {
  const MainShell({super.key});
  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;
  int _libraryKey = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          HomeScreen(onNavigate: (i) => setState(() => _index = i)),
          const SearchScreen(),
          LibraryScreen(
            key: ValueKey(_libraryKey),
            onNavigate: (i) => setState(() => _index = i),
          ),
          const PlaylistsScreen(),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          StreamBuilder<List<ConnectivityResult>>(
            stream: Connectivity().onConnectivityChanged,
            builder: (context, snapshot) {
              final isOffline = snapshot.hasData && snapshot.data!.every((r) => r == ConnectivityResult.none);
              if (!isOffline) return const SizedBox.shrink();
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 4),
                color: Colors.red[900],
                child: const Text('No Internet Connection • Offline Mode', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
              );
            },
          ),
          const MiniPlayer(),
          BottomNavigationBar(
            currentIndex: _index,
            onTap: (i) {
              setState(() {
                _index = i;
                if (i == 2) _libraryKey++; // Force refresh Library
              });
            },
            items: const [
              BottomNavigationBarItem(icon: Icon(Icons.home_filled), label: 'Home'),
              BottomNavigationBarItem(icon: Icon(Icons.search), label: 'Search'),
              BottomNavigationBarItem(icon: Icon(Icons.library_music), label: 'Library'),
              BottomNavigationBarItem(icon: Icon(Icons.featured_play_list), label: 'Playlists'),
            ],
          ),
        ],
      ),
    );
  }
}


// ─── Mini Player ─────────────────────────────────────────────────────────────
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({super.key});
  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  PlayerState _state = PlayerState.stopped;
  StreamSubscription<PlayerState>? _stateSub;
  // Cache image existence so build() doesn't do disk IO
  String? _cachedImgPath;
  bool _cachedHasImg = false;

  void _refreshImgCache(String? path) {
    if (path == null) { _cachedImgPath = null; _cachedHasImg = false; return; }
    final ip = coverArtPathFor(path);
    if (ip != _cachedImgPath) {
      _cachedImgPath = ip;
      _cachedHasImg = File(ip).existsSync();
    }
  }

  @override
  void initState() {
    super.initState();
    _state = gPlayer.state;
    _stateSub = gPlayer.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _state = s);
    });
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: nowPlayingTitle,
      builder: (context, title, _) {
        if (title == null) return const SizedBox.shrink();
        final isPlaying = _state == PlayerState.playing;
        return GestureDetector(
          onTap: () {
            Navigator.of(context).push(
              PageRouteBuilder(
                pageBuilder: (context, animation, secondaryAnimation) => NowPlayingScreen(title: title),
                transitionsBuilder: (context, animation, secondaryAnimation, child) {
                  const begin = Offset(0.0, 1.0);
                  const end = Offset.zero;
                  const curve = Curves.easeOutCubic;
                  final tween = Tween(begin: begin, end: end).chain(CurveTween(curve: curve));
                  return SlideTransition(position: animation.drive(tween), child: child);
                },
                transitionDuration: const Duration(milliseconds: 400),
              )
            );
          },
          child: Container(
            height: 64,
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF282828),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(children: [
              const SizedBox(width: 12),
              ValueListenableBuilder<String?>(
                valueListenable: nowPlayingPath,
                builder: (context, path, _) {
                  _refreshImgCache(path);
                  final imgPath = _cachedImgPath ?? '';
                  final hasImg = _cachedHasImg;
                  final child = Container(
                    width: 42, height: 42,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1DB954).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                      image: hasImg ? DecorationImage(image: FileImage(File(imgPath)), fit: BoxFit.cover) : null,
                    ),
                    child: hasImg ? null : const Icon(Icons.music_note, color: Color(0xFF1DB954)),
                  );
                  return Hero(tag: 'album_art_${path ?? "empty"}', child: child);
                }
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white)),
              ),
              IconButton(
                icon: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
                  child: Icon(isPlaying ? Icons.pause : Icons.play_arrow,
                      key: ValueKey(isPlaying), color: Colors.white, size: 28),
                ),
                onPressed: () => isPlaying ? gPlayer.pause() : gPlayer.resume(),
              ),
              const SizedBox(width: 4),
            ]),
          ),
        );
      },
    );
  }
}

// ─── Now Playing Screen (Full Screen) ─────────────────────────────────────────
class NowPlayingScreen extends StatefulWidget {
  final String title;
  const NowPlayingScreen({super.key, required this.title});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  PlayerState _state = PlayerState.playing;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  double? _dragValue;
  bool _lyricsLoading = false;
  // Timed LRC lyrics: list of (milliseconds, line text)
  List<MapEntry<int, String>> _lrcLines = [];
  String _plainLyrics = '';
  final ScrollController _lyricsScroll = ScrollController();
  final List<GlobalKey> _lineKeys = [];
  // Dynamic palette color
  Color _bgColor = const Color(0xFF121212);
  Color _bgColor2 = const Color(0xFF1a1a2e);
  // Lyrics scroll debounce
  int _lastScrolledLine = -1;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;

  String? _lastPalettePath;
  Future<void> _extractPalette(String? path) async {
    if (path == null || path == _lastPalettePath) return;
    _lastPalettePath = path;
    if (path.startsWith('STREAM:')) {
      if (mounted) {
        setState(() {
          _bgColor = const Color(0xFF1DB954);
          _bgColor2 = const Color(0xFF1a1a2e);
        });
      }
      return;
    }
    final imgPath = coverArtPathFor(path);
    if (!File(imgPath).existsSync()) return;
    try {
      final palette = await PaletteGenerator.fromImageProvider(
        FileImage(File(imgPath)),
        size: const Size(100, 100),
      );
      final c = palette.vibrantColor?.color
          ?? palette.dominantColor?.color
          ?? const Color(0xFF1DB954);
      if (mounted) {
        setState(() {
          _bgColor = Color.fromARGB(255, (c.r * 255 * 0.3).round().clamp(0, 255), (c.g * 255 * 0.3).round().clamp(0, 255), (c.b * 255 * 0.3).round().clamp(0, 255));
          _bgColor2 = Color.fromARGB(255, (c.r * 255 * 0.15).round().clamp(0, 255), (c.g * 255 * 0.15).round().clamp(0, 255), (c.b * 255 * 0.15).round().clamp(0, 255));
        });
      }
    } catch (_) {}
  }

  // Parse LRC format: [mm:ss.xx] text
  List<MapEntry<int, String>> _parseLrc(String lrc) {
    final result = <MapEntry<int, String>>[];
    final pattern = RegExp(r'\[(\d+):(\d+\.\d+)\](.*)');
    for (final line in lrc.split('\n')) {
      final m = pattern.firstMatch(line);
      if (m != null) {
        final mins = int.parse(m.group(1)!);
        final secs = double.parse(m.group(2)!);
        final ms = (mins * 60 * 1000 + secs * 1000).toInt();
        final text = m.group(3)!.trim();
        result.add(MapEntry(ms, text));
      }
    }
    result.sort((a, b) => a.key.compareTo(b.key));
    return result;
  }

  int get _currentLineIndex {
    if (_lrcLines.isEmpty) return -1;
    final posMs = _pos.inMilliseconds;
    int idx = 0;
    for (int i = 0; i < _lrcLines.length; i++) {
      if (_lrcLines[i].key <= posMs) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  Future<void> _fetchLyrics(String title) async {
    if (!mounted) return;
    setState(() { _lyricsLoading = true; _lrcLines = []; _plainLyrics = ''; });
    try {
      String artist = '', song = title;
      if (title.contains(' - ')) {
        final parts = title.split(' - ');
        artist = parts[0].trim();
        song = parts.sublist(1).join(' - ')
            .replaceAll(RegExp(r'\(.*?\)|\[.*?\]|official.*|video.*|lyrics.*|audio.*', caseSensitive: false), '')
            .trim();
      }

      // Try lrclib.net for synced lyrics first
      final lrcUri = Uri.parse(
        'https://lrclib.net/api/get?artist_name=${Uri.encodeComponent(artist)}&track_name=${Uri.encodeComponent(song)}'
      );
      final lrcRes = await http.get(lrcUri, headers: {'User-Agent': 'MuseApp/1.0'}).timeout(const Duration(seconds: 8));
      if (!mounted) return;

      if (lrcRes.statusCode == 200) {
        final data = jsonDecode(lrcRes.body);
        final syncedLyrics = data['syncedLyrics']?.toString() ?? '';
        final plainLyrics = data['plainLyrics']?.toString() ?? '';

        if (syncedLyrics.isNotEmpty) {
          final parsed = _parseLrc(syncedLyrics);
          setState(() {
            _lrcLines = parsed;
            _lineKeys.clear();
            _lineKeys.addAll(List.generate(parsed.length, (_) => GlobalKey()));
          });
          return;
        } else if (plainLyrics.isNotEmpty) {
          setState(() { _plainLyrics = plainLyrics.trim(); });
          return;
        }
      }

      // Fallback to lyrics.ovh
      if (artist.isNotEmpty) {
        final ovhUri = Uri.parse('https://api.lyrics.ovh/v1/${Uri.encodeComponent(artist)}/${Uri.encodeComponent(song)}');
        final ovhRes = await http.get(ovhUri).timeout(const Duration(seconds: 6));
        if (!mounted) return;
        if (ovhRes.statusCode == 200) {
          final data = jsonDecode(ovhRes.body);
          final lyrics = data['lyrics']?.toString().trim() ?? '';
          if (lyrics.isNotEmpty) {
            setState(() { _plainLyrics = lyrics; });
            return;
          }
        }
      }

      if (mounted) setState(() { _plainLyrics = 'Lyrics not found for this song.'; });
    } catch (_) {
      if (mounted) setState(() { _plainLyrics = 'Could not load lyrics.'; });
    } finally {
      if (mounted) setState(() { _lyricsLoading = false; });
    }
  }

  void _scrollToCurrentLine(int idx) {
    if (idx < 0 || idx >= _lineKeys.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = _lineKeys[idx];
      final ctx = key.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 400),
          alignment: 0.35,
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _state = gPlayer.state;

    // Fetch current position and duration immediately
    gPlayer.getCurrentPosition().then((p) {
      if (p != null && mounted) setState(() => _pos = p);
    });
    gPlayer.getDuration().then((d) {
      if (d != null && mounted) setState(() => _dur = d);
    });

    _stateSub = gPlayer.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _state = s);
    });
    // Pre-fetch lyrics
    _fetchLyrics(nowPlayingTitle.value ?? widget.title);

    nowPlayingTitle.addListener(_onTitleChanged);
    _extractPalette(nowPlayingPath.value);
    nowPlayingPath.addListener(_onPathChanged);

    _posSub = gPlayer.onPositionChanged.listen((p) {
      if (mounted && _dragValue == null) {
        setState(() => _pos = p);
        if (_lrcLines.isNotEmpty) {
          final idx = _currentLineIndex;
          if (idx != _lastScrolledLine) {
            _lastScrolledLine = idx;
            _scrollToCurrentLine(idx);
          }
        }
      }
    });
    _durSub = gPlayer.onDurationChanged.listen((d) {
      if (mounted) setState(() => _dur = d);
    });
  }

  void _onTitleChanged() {
    if (mounted && nowPlayingTitle.value != null) {
      _lastScrolledLine = -1;
      _fetchLyrics(nowPlayingTitle.value!);
    }
  }

  void _onPathChanged() {
    if (mounted) _extractPalette(nowPlayingPath.value);
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    nowPlayingTitle.removeListener(_onTitleChanged);
    nowPlayingPath.removeListener(_onPathChanged);
    _lyricsScroll.dispose();
    super.dispose();
  }

  String _format(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final m = two(d.inMinutes.remainder(60));
    final s = two(d.inSeconds.remainder(60));
    return '$m:$s';
  }

  Future<void> _showRadioSheet(BuildContext context) async {
    // Parse artist from title
    String query = nowPlayingTitle.value ?? widget.title;
    if (query.contains(' - ')) {
      final parts = query.split(' - ');
      query = '${parts[0].trim()} similar songs';
    } else {
      query = '$query similar songs';
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1a1a1a),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => _RadioSheet(seedTitle: widget.title, query: query),
    );
  }

  void _showSleepTimerDialog(BuildContext context) {
    double customMins = sleepTimerNotifier.value > 0 ? sleepTimerNotifier.value.toDouble() : 30.0;

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF282828),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Sleep Timer', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 24),

            // Presets
            Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
              for (final mins in [5, 15, 30, 60])
                InkWell(
                  onTap: () { startSleepTimer(mins); Navigator.pop(ctx); },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(
                      color: sleepTimerNotifier.value == mins ? const Color(0xFF1DB954) : const Color(0xFF3E3E3E),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Text('${mins}m', style: TextStyle(color: sleepTimerNotifier.value == mins ? Colors.black : Colors.white, fontWeight: FontWeight.bold)),
                  ),
                ),
            ]),

            const SizedBox(height: 32),
            const Divider(color: Colors.white24),
            const SizedBox(height: 16),

            // Custom Slider
            Text('Custom: ${customMins.toInt()} minutes', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Slider(
              value: customMins,
              min: 1, max: 120, divisions: 119,
              activeColor: const Color(0xFF1DB954),
              inactiveColor: Colors.white24,
              onChanged: (v) => setSheetState(() => customMins = v),
            ),

            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1DB954),
                foregroundColor: Colors.black,
                minimumSize: const Size(double.infinity, 50),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              ),
              onPressed: () { startSleepTimer(customMins.toInt()); Navigator.pop(ctx); },
              child: const Text('Set Custom Timer', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),

            if (sleepTimerNotifier.value > 0) ...[
              const SizedBox(height: 16),
              TextButton(
                onPressed: () { startSleepTimer(0); Navigator.pop(ctx); },
                child: const Text('Cancel Active Timer', style: TextStyle(color: Colors.redAccent, fontSize: 16)),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  void _showUpNextSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF282828),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      isScrollControlled: true,
      builder: (sheetCtx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (_, ctrl) {
          final isStreamMode = gPlaylist.isEmpty && gStreamQueue.isNotEmpty;
          final localQueue = isStreamMode
              ? <String>[]
              : gPlaylist.skip((gPlaylistIndex + 1).clamp(0, gPlaylist.length)).toList();
          final streamQueue = isStreamMode
              ? gStreamQueue.skip((gStreamQueueIndex + 1).clamp(0, gStreamQueue.length)).whereType<Video>().toList()
              : <Video>[];
          final totalCount = isStreamMode ? streamQueue.length : localQueue.length;

          return Column(children: [
            const SizedBox(height: 12),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey, borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            const Text('Up Next', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (totalCount == 0)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Text('No songs in queue', style: TextStyle(color: Colors.grey)),
              )
            else
              Expanded(
                child: ListView.builder(
                  controller: ctrl,
                  itemCount: totalCount,
                  itemBuilder: (_, i) {
                    if (isStreamMode) {
                      final v = streamQueue[i];
                      return ListTile(
                        leading: Container(
                          width: 48, height: 48,
                          decoration: BoxDecoration(
                            color: const Color(0xFF404040),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Icon(Icons.cloud, color: Color(0xFF1DB954), size: 22),
                        ),
                        title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 14)),
                        subtitle: Text(v.author, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.grey, fontSize: 12)),
                        trailing: const Icon(Icons.play_arrow, color: Colors.grey),
                        onTap: () {
                          gStreamQueueIndex = (gStreamQueueIndex + 1 + i).clamp(0, gStreamQueue.length - 1);
                          playStreamGlobal(v);
                          Navigator.pop(sheetCtx);
                        },
                      );
                    }

                    final path = localQueue[i];
                    final name = songDisplayName(path);
                    final imgPath = coverArtPathFor(path);
                    final hasImg = File(imgPath).existsSync();
                    return ListTile(
                      leading: Container(
                        width: 48, height: 48,
                        decoration: BoxDecoration(
                          color: const Color(0xFF404040),
                          borderRadius: BorderRadius.circular(6),
                          image: hasImg ? DecorationImage(image: FileImage(File(imgPath)), fit: BoxFit.cover) : null,
                        ),
                        child: hasImg ? null : const Icon(Icons.music_note, color: Colors.grey, size: 22),
                      ),
                      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 14)),
                      trailing: const Icon(Icons.drag_handle, color: Colors.grey),
                      onTap: () {
                        gPlaylistIndex = (gPlaylistIndex + 1 + i).clamp(0, gPlaylist.length - 1);
                        playGlobal(gPlaylist[gPlaylistIndex]);
                        Navigator.pop(sheetCtx);
                      },
                    );
                  },
                ),
              ),
          ]);
        },
      ),
    );
  }

  // ─── Controls widget (always at bottom) ─────────────────────────────────────
  Widget _buildControls(bool isPlaying) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Seek bar
        SliderTheme(
          data: SliderThemeData(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            activeTrackColor: Colors.white,
            inactiveTrackColor: Colors.grey[800],
            thumbColor: Colors.white,
          ),
          child: Slider(
            min: 0,
            max: _dur.inSeconds.toDouble() > 0 ? _dur.inSeconds.toDouble() : 1,
            value: (_dragValue ?? _pos.inSeconds.toDouble()).clamp(0, _dur.inSeconds.toDouble() > 0 ? _dur.inSeconds.toDouble() : 1),
            onChangeStart: (v) => setState(() => _dragValue = v),
            onChanged: (v) => setState(() => _dragValue = v),
            onChangeEnd: (v) async {
              await gPlayer.seek(Duration(seconds: v.toInt()));
              if (mounted) setState(() => _dragValue = null);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(_format(_pos), style: const TextStyle(color: Colors.grey, fontSize: 12)),
              Text(_format(_dur), style: const TextStyle(color: Colors.grey, fontSize: 12)),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              icon: Icon(Icons.shuffle, color: gShuffle ? const Color(0xFF1DB954) : Colors.grey, size: 26),
              onPressed: () => setState(() => gShuffle = !gShuffle),
            ),
            IconButton(
              icon: const Icon(Icons.skip_previous, color: Colors.white, size: 40),
              onPressed: () {
                if (_pos.inSeconds > 3) {
                  gPlayer.seek(Duration.zero);
                } else {
                  playPrev();
                }
              },
            ),
            Container(
              width: 68, height: 68,
              decoration: const BoxDecoration(color: Color(0xFF1DB954), shape: BoxShape.circle),
              child: IconButton(
                icon: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
                  child: Icon(isPlaying ? Icons.pause : Icons.play_arrow, key: ValueKey(isPlaying), color: Colors.black, size: 34),
                ),
                onPressed: () => isPlaying ? gPlayer.pause() : gPlayer.resume(),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.skip_next, color: Colors.white, size: 40),
              onPressed: () => playNext(),
            ),
            IconButton(
              icon: Icon(Icons.repeat, color: gRepeat ? const Color(0xFF1DB954) : Colors.grey, size: 26),
              onPressed: () => setState(() => gRepeat = !gRepeat),
            ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isPlaying = _state == PlayerState.playing;
    final screenW = MediaQuery.of(context).size.width;

    return GestureDetector(
      onVerticalDragUpdate: (details) {
        if ((details.primaryDelta ?? 0) > 12) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: _bgColor2,
        appBar: AppBar(
          backgroundColor: Colors.transparent, elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.keyboard_arrow_down, color: Colors.white, size: 32),
            onPressed: () => Navigator.pop(context),
          ),
          title: const Text('Now Playing', style: TextStyle(color: Colors.white, fontSize: 14)),
          centerTitle: true,
          actions: [
            // ─── Radio button ───────────────────────────────────────────
            IconButton(
              icon: const Icon(Icons.radio, color: Colors.white),
              onPressed: () => _showRadioSheet(context),
            ),
            // ─── Sleep Timer button ───────────────────────────────────────
            ValueListenableBuilder<int>(
              valueListenable: sleepTimerNotifier,
              builder: (_, mins, _) => TextButton.icon(
                icon: Icon(Icons.bedtime_outlined, size: 18,
                  color: mins > 0 ? const Color(0xFF1DB954) : Colors.grey),
                label: Text(
                  mins > 0 ? '${mins}m' : 'Sleep',
                  style: TextStyle(color: mins > 0 ? const Color(0xFF1DB954) : Colors.grey, fontSize: 12),
                ),
                onPressed: () => _showSleepTimerDialog(context),
              ),
            ),
            // ─── Up Next button ───────────────────────────────────────────
            IconButton(
              icon: const Icon(Icons.queue_music, color: Colors.white),
              onPressed: () => _showUpNextSheet(context),
            ),
          ],
        ),
        // ─── Fixed controls at bottom ─────────────────────────────────────────────
        bottomNavigationBar: ValueListenableBuilder<String?>(
          valueListenable: nowPlayingPath,
          builder: (_, path, _) {
            final isStream = path != null && (path.startsWith('STREAM:') || path.contains('/tmp/') || path.contains('/cache/'));
            return Container(
              color: const Color(0xFF121212),
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Album art (small) + title row
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      // small album art
                      Builder(builder: (_) {
                        final imgFile = path != null ? File(coverArtPathFor(path)) : null;
                        final hasImg = imgFile != null && imgFile.existsSync();
                        return Container(
                          width: 52, height: 52,
                          decoration: BoxDecoration(
                            color: const Color(0xFF282828),
                            borderRadius: BorderRadius.circular(8),
                            image: hasImg ? DecorationImage(image: FileImage(imgFile), fit: BoxFit.cover) : null,
                          ),
                          child: hasImg ? null : const Icon(Icons.music_note, color: Color(0xFF1DB954), size: 28),
                        );
                      }),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ValueListenableBuilder<String?>(
                          valueListenable: nowPlayingTitle,
                          builder: (_, title, _) => Text(title ?? widget.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
                        ),
                        Text(isStream ? 'Streaming from YouTube' : 'Downloaded from YouTube', style: const TextStyle(color: Colors.grey, fontSize: 12)),
                      ])),
                      // Heart
                      ValueListenableBuilder<Set<String>>(
                        valueListenable: likedSongs,
                        builder: (_, liked, _) {
                          final likeKey = (path != null && (path.startsWith('STREAM:') || path.contains('/tmp/') || path.contains('/cache/')))
                              ? 'TITLE:${nowPlayingTitle.value ?? path}'
                              : (path ?? '');
                          final isLiked = path != null && liked.contains(likeKey);
                          return IconButton(
                            icon: Icon(
                              isLiked ? Icons.favorite : Icons.favorite_border,
                              color: isLiked ? Colors.red : Colors.grey,
                            ),
                            onPressed: () {
                              if (path == null) return;
                              toggleLike(likeKey);
                            },
                          );
                        },
                      ),
                    ]),
                  ),
                  const SizedBox(height: 4),
                  _buildControls(isPlaying),
                ],
              ),
            );
          },
        ),
        // ─── Stack layout with fixed art and scrollable lyrics below ────────────
        body: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [_bgColor, _bgColor2, const Color(0xFF0a0a0a)],
              stops: const [0.0, 0.4, 1.0],
            ),
          ),
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final topGap = constraints.maxHeight > 500 ? 32.0 : 12.0;
                final midGap = constraints.maxHeight > 500 ? 24.0 : 12.0;
                final minLyricsH = math.min(110.0, constraints.maxHeight * 0.35);
                final maxArtFromH = math.max(0.0, constraints.maxHeight - topGap - midGap - minLyricsH);
                final availW = math.max(0.0, constraints.maxWidth - 64.0);
                final artSize = math.min(availW, math.min(maxArtFromH, 380.0));

                return Column(
                  children: [
                    SizedBox(height: topGap),
                    // Big breathing album art ALWAYS visible
                    ValueListenableBuilder<String?>(
                      valueListenable: nowPlayingPath,
                      builder: (_, path, _) {
                        final imgFile = path != null ? File(coverArtPathFor(path)) : null;
                        final hasImg = imgFile != null && imgFile.existsSync();
                        final child = BreathingWidget(
                          isPlaying: isPlaying,
                          child: Container(
                            width: artSize, height: artSize,
                            decoration: BoxDecoration(
                              color: const Color(0xFF282828),
                              borderRadius: BorderRadius.circular(16),
                              boxShadow: isPlaying
                                ? [BoxShadow(color: _bgColor.withValues(alpha: 0.5), blurRadius: 40, spreadRadius: 10, offset: const Offset(0, 10))]
                                : [const BoxShadow(color: Colors.black54, blurRadius: 20, offset: Offset(0, 10))],
                              image: hasImg ? DecorationImage(image: FileImage(imgFile), fit: BoxFit.cover) : null,
                            ),
                            child: hasImg ? null : Icon(Icons.music_note, size: math.min(100.0, artSize * 0.45), color: const Color(0xFF1DB954)),
                          ),
                        );
                        return Center(child: Hero(tag: 'album_art_${path ?? "empty"}', child: child));
                      }
                    ),
                    SizedBox(height: midGap),
                    // Lyrics box underneath
                    Expanded(
                      child: Container(
                        width: double.infinity,
                        margin: const EdgeInsets.symmetric(horizontal: 24),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.2),
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: _lyricsLoading
                          ? const Center(child: CircularProgressIndicator(color: Color(0xFF1DB954)))
                          : _lrcLines.isNotEmpty
                            // Synced karaoke lyrics (Render all to avoid GlobalKey context nulls)
                            ? Builder(builder: (ctx) {
                                final currentIdx = _currentLineIndex;

                                // If we just reopened the player, trigger an immediate scroll jump
                                if (_lastScrolledLine != currentIdx) {
                                  _lastScrolledLine = currentIdx;
                                  _scrollToCurrentLine(currentIdx);
                                }

                                return SingleChildScrollView(
                                  controller: _lyricsScroll,
                                  padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: math.min(screenW * 0.3, 140)),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: List.generate(_lrcLines.length, (i) {
                                      final isActive = i == currentIdx;
                                      final isPast = i < currentIdx;
                                      return Container(
                                        key: _lineKeys.length > i ? _lineKeys[i] : null,
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        child: Text(
                                          _lrcLines[i].value.isEmpty ? '' : _lrcLines[i].value,
                                          style: TextStyle(
                                            color: isActive ? Colors.white : isPast ? Colors.white24 : Colors.white54,
                                            fontSize: isActive ? 22 : 18,
                                            fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
                                            height: 1.35,
                                          ),
                                        ),
                                      );
                                    }),
                                  ),
                                );
                              })
                            // Plain lyrics / no lyrics
                            : SingleChildScrollView(
                                padding: const EdgeInsets.all(20),
                                child: _plainLyrics.isEmpty
                                  ? const Center(child: Text('No lyrics found', style: TextStyle(color: Colors.white54, fontSize: 16)))
                                  : Text(
                                      _plainLyrics,
                                      style: const TextStyle(color: Colors.white70, fontSize: 17, height: 1.9),
                                    ),
                              ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ), // end gradient Container
      ), // end Scaffold
    ); // end GestureDetector
  }
}


// ─── Radio Sheet ──────────────────────────────────────────────────────────────
class _RadioSheet extends StatefulWidget {
  final String seedTitle;
  final String query;
  const _RadioSheet({required this.seedTitle, required this.query});
  @override
  State<_RadioSheet> createState() => _RadioSheetState();
}

class _RadioSheetState extends State<_RadioSheet> {
  final _yt = YoutubeExplode(httpClient: YoutubeHttpClient(CustomHttpClient()));
  List<Video> _results = [];
  bool _loading = true;
  final Map<String, double?> _prog = {};
  String? _musicDir;

  @override
  void initState() {
    super.initState();
    getMusicDir().then((d) {
      if (mounted) setState(() => _musicDir = d);
    });
    _searchRadio();
  }

  @override
  void dispose() {
    _yt.close();
    super.dispose();
  }

  Future<void> _searchRadio() async {
    try {
      final r = await _yt.search.search(widget.query);

      final filtered = r.where((v) =>
        !v.isLive &&
        v.duration != null &&
        v.duration!.inMinutes < 15
      ).take(15).toList();

      if (mounted) setState(() { _results = filtered; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _filePath(Video v) {
    final dir = _musicDir ?? '';
    final clean = sanitizeSongTitle(v.title, v.id.value);
    return '$dir/$clean.m4a';
  }

  bool _isAlreadyDownloaded(Video v) {
    if (_musicDir == null) return false;
    try {
      final f = File(_filePath(v));
      return f.existsSync() && f.lengthSync() > 0;
    } catch (_) { return false; }
  }

  Future<void> _download(Video v) async {
    final id = v.id.value;
    setState(() => _prog[id] = 0.01);
    final result = await downloadSong(v, (p) {
      if (mounted) setState(() => _prog[id] = p);
    });
    if (!mounted) return;
    if (result.startsWith('ERROR:')) {
      setState(() => _prog.remove(id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(result), backgroundColor: Colors.red, behavior: SnackBarBehavior.floating
      ));
    } else {
      setState(() => _prog[id] = 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      expand: false,
      builder: (_, ctrl) => Column(
        children: [
          const SizedBox(height: 12),
          Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.grey, borderRadius: BorderRadius.circular(2))),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text('Radio: ${widget.seedTitle}',
              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
              maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(color: Color(0xFF1DB954), backgroundColor: Colors.transparent, minHeight: 2),
          Expanded(
            child: _results.isEmpty && _loading
              ? const SizedBox.shrink()
              : ListView.builder(
                  controller: ctrl,
                  itemCount: _results.length,
                  itemBuilder: (ctx, i) {
                    final v = _results[i];
                    final id = v.id.value;
                    final isDownloaded = _isAlreadyDownloaded(v);
                    final p = _prog[id];

                    return ListTile(
                      leading: Image.network(v.thumbnails.lowResUrl, width: 60, height: 45, fit: BoxFit.cover,
                        errorBuilder: (c, e, s) => Container(width: 60, height: 45, color: Colors.grey[800], child: const Icon(Icons.music_note))),
                      title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 14)),
                      subtitle: Text(v.author, maxLines: 1, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                      trailing: isDownloaded
                        ? const Icon(Icons.check_circle, color: Color(0xFF1DB954))
                        : p != null
                          ? (p >= 1.0 ? const Icon(Icons.check_circle, color: Color(0xFF1DB954)) : SizedBox(width: 24, height: 24, child: CircularProgressIndicator(value: p, color: const Color(0xFF1DB954), strokeWidth: 2)))
                          : IconButton(
                              icon: const Icon(Icons.download, color: Colors.white),
                              onPressed: () => _download(v),
                            ),
                      onTap: () {
                        if (isDownloaded || (p != null && p >= 1.0)) {
                          playGlobal(_filePath(v));
                          Navigator.pop(context);
                        } else {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Buffering stream "${v.title}"...'), backgroundColor: const Color(0xFF1DB954), duration: const Duration(seconds: 2)));
                          gStreamQueue = List<dynamic>.from(_results);
                          gStreamQueueIndex = i;
                          playStreamGlobal(v);
                          Navigator.pop(context);
                        }
                      },
                    );
                  }
                )
          )
        ]
      )
    );
  }
}

// ─── Home Screen ──────────────────────────────────────────────────────────────
class HomeScreen extends StatefulWidget {
  final Function(int) onNavigate;
  const HomeScreen({super.key, required this.onNavigate});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _greeting() {
    final h = DateTime.now().hour;
    if (h >= 5 && h < 12) return 'Good Morning ☀️';
    if (h >= 12 && h < 17) return 'Good Afternoon 🎶';
    if (h >= 17 && h < 21) return 'Good Evening 🌇';
    return 'Good Night 🌙';
  }

  Color _getTimeColor() {
    final h = DateTime.now().hour;
    if (h >= 5 && h < 12) return const Color(0xFFD4AF37); // Sunrise Gold
    if (h >= 12 && h < 17) return const Color(0xFF1DB954); // Spotify Green
    if (h >= 17 && h < 21) return const Color(0xFF8A2BE2); // Evening Purple
    return const Color(0xFF191414); // Midnight Black
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      body: CustomScrollView(slivers: [
        SliverAppBar(
          pinned: true, expandedHeight: 180,
          backgroundColor: const Color(0xFF121212),
          flexibleSpace: FlexibleSpaceBar(
            titlePadding: const EdgeInsets.only(left: 16, bottom: 16),
            title: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(seconds: 1),
              curve: Curves.easeOutCubic,
              builder: (ctx, val, child) => Opacity(
                opacity: val,
                child: Transform.translate(
                  offset: Offset(0, 10 * (1 - val)),
                  child: Text(_greeting(), style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 24,
                      color: Colors.white)),
                ),
              ),
            ),
            background: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [
                    _getTimeColor().withValues(alpha: 0.4),
                    const Color(0xFF121212)
                  ],
                ),
              ),
              child: Stack(
                children: [
                  Positioned(
                    top: -20, right: -20,
                    child: Icon(Icons.headphones, size: 180, color: Colors.white.withValues(alpha: 0.05)),
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList(delegate: SliverChildListDelegate([
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: _miniCard(Icons.search, 'Search', const Color(0xFF282828), () => widget.onNavigate(1))),
                const SizedBox(width: 8),
                Expanded(child: _miniCard(Icons.library_music, 'Library', const Color(0xFF282828), () => widget.onNavigate(2))),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: _miniCard(Icons.favorite, 'Liked Songs', const Color(0xFF3b2a5c), () {
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const LikedSongsScreen()));
                })),
                const SizedBox(width: 8),
                Expanded(child: _miniCard(Icons.queue_music, 'Playlists', const Color(0xFF1a2b1f), () => widget.onNavigate(3))),
              ],
            ),
            const SizedBox(height: 32),
            // ─── Recently Played ───────────────────────────────────────────
            ValueListenableBuilder<String?>(
              valueListenable: nowPlayingPath,
              builder: (_, _, _) {
                if (gRecentlyPlayed.isEmpty) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Recently Played', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 130,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: gRecentlyPlayed.take(10).length,
                        separatorBuilder: (_, _) => const SizedBox(width: 12),
                        itemBuilder: (ctx, i) {
                          final path = gRecentlyPlayed[i];
                          final name = songDisplayName(path);
                          final imgPath = coverArtPathFor(path);
                          final hasImg = File(imgPath).existsSync();
                          return GestureDetector(
                            onTap: () {
                              gPlaylist = List.from(gRecentlyPlayed);
                              gPlaylistIndex = i;
                              playGlobal(path);
                              setState(() {});
                            },
                            child: Column(
                              children: [
                                Container(
                                  width: 90, height: 90,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF282828),
                                    borderRadius: BorderRadius.circular(10),
                                    image: hasImg ? DecorationImage(image: FileImage(File(imgPath)), fit: BoxFit.cover) : null,
                                  ),
                                  child: hasImg ? null : const Icon(Icons.music_note, color: Color(0xFF1DB954), size: 36),
                                ),
                                const SizedBox(height: 6),
                                SizedBox(
                                  width: 90,
                                  child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                                      style: const TextStyle(color: Colors.white, fontSize: 11)),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ])),
        ),
      ]),
    );
  }

  Widget _miniCard(IconData icon, String title, Color color, VoidCallback onTap) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 60,
          child: Row(children: [
            Container(width: 60, color: Colors.black26, child: Center(child: Icon(icon, color: Colors.white, size: 28))),
            const SizedBox(width: 12),
            Expanded(child: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13))),
          ]),
        ),
      ),
    );
  }
}

// ─── Search Screen ────────────────────────────────────────────────────────────
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctrl = TextEditingController();
  final _yt = YoutubeExplode(httpClient: YoutubeHttpClient(CustomHttpClient()));
  List<Video> _results = [];
  List<String> _history = [];
  bool _loading = false;
  Timer? _debounce;
  final Map<String, double?> _prog = {};
  String? _musicDir;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    getMusicDir().then((d) {
      if (mounted) setState(() => _musicDir = d);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    _yt.close();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _history = p.getStringList('search_history') ?? []);
  }

  Future<void> _saveHistory(String q) async {
    _history.remove(q);
    _history.insert(0, q);
    if (_history.length > 15) _history = _history.sublist(0, 15);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('search_history', _history);
    if (mounted) setState(() {});
  }

  void _onChanged(String q) {
    setState(() {});
    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), () => _search(q));
  }

  Future<void> _search(String q) async {
    if (q.trim().isEmpty) {
      if (mounted) setState(() => _results = []);
      return;
    }
    if (mounted) setState(() => _loading = true);
    try {
      // Automatically append "audio" if it's a generic search to force music results
      final searchQuery = q.trim().toLowerCase().contains('audio') || q.trim().toLowerCase().contains('song')
          ? q.trim()
          : '${q.trim()} audio';

      final r = await _yt.search.search(searchQuery);

      // Filter out movies (anything longer than 15 minutes) and live streams
      final filtered = r.where((v) =>
        !v.isLive &&
        v.duration != null &&
        v.duration!.inMinutes < 15
      ).take(20).toList();

      if (!mounted) return;
      setState(() => _results = filtered);
      _saveHistory(q.trim());
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  String _filePath(Video v) {
    final dir = _musicDir ?? '';
    final clean = sanitizeSongTitle(v.title, v.id.value);
    return '$dir/$clean.m4a';
  }

  bool _isAlreadyDownloaded(Video v) {
    if (_musicDir == null) return false;
    try {
      final f = File(_filePath(v));
      return f.existsSync() && f.lengthSync() > 0;
    } catch (_) { return false; }
  }

  Future<void> _download(Video v) async {
    final id = v.id.value;
    setState(() => _prog[id] = 0.01);

    final result = await downloadSong(v, (p) {
      if (mounted) setState(() => _prog[id] = p);
    });

    if (!mounted) return;
    if (result.startsWith('ERROR:')) {
      setState(() => _prog.remove(id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(result),
        backgroundColor: Colors.red, behavior: SnackBarBehavior.floating,
      ));
    } else {
      setState(() => _prog[id] = 1.0);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('✅ "${v.title}" saved to Library!'),
        backgroundColor: const Color(0xFF1DB954),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF121212), elevation: 0, toolbarHeight: 80,
        title: Container(
          margin: const EdgeInsets.only(top: 8),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
          child: TextField(
            controller: _ctrl, autofocus: false,
            style: const TextStyle(color: Colors.black, fontSize: 16, fontWeight: FontWeight.w500),
            decoration: InputDecoration(
              hintText: 'What do you want to listen to?',
              hintStyle: const TextStyle(color: Colors.black54, fontWeight: FontWeight.w500),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 16),
              prefixIcon: const Icon(Icons.search, color: Colors.black, size: 28),
              suffixIcon: _ctrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, color: Colors.black54),
                      onPressed: () { _ctrl.clear(); setState(() => _results = []); })
                  : null,
            ),
            onChanged: _onChanged,
            onSubmitted: _search,
          ),
        ),
      ),
      body: Column(
        children: [
          if (_loading) const LinearProgressIndicator(color: Color(0xFF1DB954), backgroundColor: Colors.transparent, minHeight: 2),
          Expanded(child: _ctrl.text.isEmpty ? _buildHistory() : _buildResults()),
        ],
      ),
    );
  }

  Widget _buildHistory() {
    if (_history.isEmpty) {
      return const Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.search, size: 72, color: Colors.grey),
        SizedBox(height: 16),
        Text('Search for any song', style: TextStyle(color: Colors.grey, fontSize: 16)),
        SizedBox(height: 8),
        Text('Powered by YouTube', style: TextStyle(color: Colors.grey, fontSize: 12)),
      ]));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          const Text('Recent Searches', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.white)),
          TextButton(
            onPressed: () async {
              final p = await SharedPreferences.getInstance();
              await p.remove('search_history');
              if (mounted) setState(() => _history = []);
            },
            child: const Text('Clear all', style: TextStyle(color: Colors.grey)),
          ),
        ]),
      ),
      Expanded(child: ListView.builder(
        itemCount: _history.length,
        itemBuilder: (ctx, i) => ListTile(
          leading: const Icon(Icons.history, color: Colors.grey),
          title: Text(_history[i], style: const TextStyle(color: Colors.white)),
          trailing: IconButton(
            icon: const Icon(Icons.close, color: Colors.grey, size: 18),
            onPressed: () async {
              _history.removeAt(i);
              final p = await SharedPreferences.getInstance();
              await p.setStringList('search_history', _history);
              if (mounted) setState(() {});
            },
          ),
          onTap: () { _ctrl.text = _history[i]; setState(() {}); _search(_history[i]); },
        ),
      )),
    ]);
  }

  Widget _buildResults() {
    if (_loading && _results.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: Color(0xFF1DB954)));
    }
    if (_results.isEmpty) {
      return const Center(child: Text('No results.', style: TextStyle(color: Colors.grey)));
    }
    return ListView.builder(
      itemCount: _results.length,
      itemBuilder: (ctx, i) {
        final v = _results[i];
        final id = v.id.value;
        final prog = _prog[id];
        final isDownloading = prog != null && prog < 1.0;
        final done = (prog != null && prog >= 1.0) || _isAlreadyDownloaded(v);

        return ListTile(
          onTap: () {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Buffering stream "${v.title}"...'), backgroundColor: const Color(0xFF1DB954), duration: const Duration(seconds: 2)));
            gStreamQueue = List<dynamic>.from(_results);
            gStreamQueueIndex = i;
            playStreamGlobal(v);
          },
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.network(v.thumbnails.lowResUrl,
              width: 52, height: 52, fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 52, height: 52, color: Colors.grey[800],
                child: const Icon(Icons.music_note, color: Colors.grey)),
            ),
          ),
          title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
          subtitle: Text(v.author, style: const TextStyle(color: Colors.grey, fontSize: 12)),
          trailing: SizedBox(
            width: 48, height: 48,
            child: isDownloading
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: CircularProgressIndicator(
                      value: prog < 0.02 ? null : prog,
                      color: const Color(0xFF1DB954), strokeWidth: 2.5),
                  )
                : done
                    ? const Icon(Icons.check_circle, color: Color(0xFF1DB954), size: 30)
                    : IconButton(
                        icon: const Icon(Icons.download_for_offline_outlined,
                            color: Color(0xFF1DB954), size: 30),
                        onPressed: () => _download(v),
                      ),
          ),
        );
      },
    );
  }
}

// ─── Library Screen ───────────────────────────────────────────────────────────
class LibraryScreen extends StatefulWidget {
  final Function(int)? onNavigate;
  const LibraryScreen({super.key, this.onNavigate});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String _searchQuery = '';
  StreamSubscription<PlayerState>? _playerStateSub;

  Future<void> _addToPlaylistDialog(BuildContext context, String songPath) async {
    final prefs = await SharedPreferences.getInstance();
    final playlists = prefs.getStringList('playlists_keys') ?? [];

    if (!context.mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF282828),
      builder: (ctx) {
        if (playlists.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(32),
            child: Text("Create a playlist in the Playlists tab first!", style: TextStyle(color: Colors.white, fontSize: 16)),
          );
        }
        return ListView.builder(
          itemCount: playlists.length,
          itemBuilder: (c, i) {
            final p = playlists[i];
            return ListTile(
              leading: const Icon(Icons.queue_music, color: Colors.white),
              title: Text(p, style: const TextStyle(color: Colors.white)),
              onTap: () async {
                final messenger = ScaffoldMessenger.of(context);
                final songs = prefs.getStringList('playlist_$p') ?? [];
                if (!songs.contains(songPath)) {
                  songs.add(songPath);
                  await prefs.setStringList('playlist_$p', songs);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                messenger.showSnackBar(SnackBar(content: Text('Added to $p', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)), backgroundColor: const Color(0xFF1DB954), duration: const Duration(seconds: 2)));
              },
            );
          },
        );
      }
    );
  }

  List<File> _songs = [];
  Map<String, bool> _imgCache = {}; // path -> hasImage
  bool _loading = true;
  PlayerState _playerState = PlayerState.stopped;

  @override
  void initState() {
    super.initState();
    _playerState = gPlayer.state;
    _load();
    _playerStateSub = gPlayer.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _playerState = s);
    });
  }

  @override
  void dispose() {
    _playerStateSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    final musicDir = await getMusicDir();
    final dir = Directory(musicDir);
    final songs = <File>[];
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is File) {
          final ext = e.path.split('.').last.toLowerCase();
          if (['m4a', 'mp3', 'webm', 'ogg', 'aac'].contains(ext)) {
            try {
              if (await e.length() > 0) songs.add(e);
            } catch (_) {}
          }
        }
      }
    }
    songs.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    // Pre-cache image existence off UI thread
    final imgCache = <String, bool>{};
    for (final f in songs) {
      imgCache[f.path] = File(coverArtPathFor(f.path)).existsSync();
    }
    if (!mounted) return;
    setState(() { _songs = songs; _imgCache = imgCache; _loading = false; });
  }

  Future<void> _play(File f) async {
    try {
      gPlaylist = _songs.map((file) => file.path).toList();
      gPlaylistIndex = _songs.indexOf(f);
      playGlobal(f.path);
      setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Error playing: $e'),
          backgroundColor: Colors.red,
          behavior: SnackBarBehavior.floating,
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF121212),
        title: const Text('Your Library',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20, color: Colors.white)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            onPressed: _load,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: TextField(
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: 'Search your library...',
                hintStyle: const TextStyle(color: Colors.grey),
                prefixIcon: const Icon(Icons.search, color: Colors.grey),
                filled: true,
                fillColor: const Color(0xFF282828),
                contentPadding: EdgeInsets.zero,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
              ),
              onChanged: (v) => setState(() => _searchQuery = v.toLowerCase()),
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFF1DB954)))
          : _songs.isEmpty
              ? Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  const Icon(Icons.library_music_outlined, size: 80, color: Colors.grey),
                  const SizedBox(height: 16),
                  const Text('No songs yet',
                      style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  const Text('Go to Search and download songs',
                      style: TextStyle(color: Colors.grey)),
                  const SizedBox(height: 24),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1DB954),
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                    ),
                    icon: const Icon(Icons.search),
                    label: const Text('Search Songs', style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () => widget.onNavigate?.call(1),
                  ),
                ]))
              : Builder(builder: (context) {
                  final filtered = _searchQuery.isEmpty
                      ? _songs
                      : _songs.where((f) => f.path.split('/').last.toLowerCase().contains(_searchQuery)).toList();

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) {
                          final f = filtered[i];
                          final name = songDisplayName(f.path);
                          final isCurrent = nowPlayingPath.value == f.path;
                          final isPlaying = isCurrent && _playerState == PlayerState.playing;
                          final imgPath = coverArtPathFor(f.path);

                          return RepaintBoundary(child: Dismissible(
                            key: Key(f.path),
                            direction: DismissDirection.endToStart,
                            background: Container(
                              color: Colors.red,
                              alignment: Alignment.centerRight,
                              padding: const EdgeInsets.only(right: 20),
                              child: const Icon(Icons.delete, color: Colors.white),
                            ),
                            onDismissed: (_) async {
                              try {
                                await f.delete();
                                final img = File(imgPath);
                                if (await img.exists()) await img.delete();
                              } catch (_) {}
                              _load();
                            },
                            child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                              leading: Container(
                                width: 52, height: 52,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF282828),
                                  borderRadius: BorderRadius.circular(8),
                                  image: (_imgCache[f.path] ?? false)
                                      ? DecorationImage(image: FileImage(File(imgPath)), fit: BoxFit.cover)
                                      : null,
                                ),
                                child: (_imgCache[f.path] ?? false)
                                    ? null
                                    : Icon(Icons.music_note, color: isCurrent ? const Color(0xFF1DB954) : Colors.grey),
                              ),
                              title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: isCurrent ? const Color(0xFF1DB954) : Colors.white,
                                  )),
                              subtitle: Text(
                                isPlaying ? '🎵 Now Playing' : 'Downloaded',
                                style: TextStyle(
                                  color: isCurrent ? const Color(0xFF1DB954) : Colors.grey,
                                  fontSize: 12,
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ValueListenableBuilder<Set<String>>(
                                    valueListenable: likedSongs,
                                    builder: (_, liked, _) => IconButton(
                                      icon: Icon(
                                        liked.contains(f.path) ? Icons.favorite : Icons.favorite_border,
                                        color: liked.contains(f.path) ? Colors.red : Colors.grey,
                                        size: 24,
                                      ),
                                      onPressed: () => toggleLike(f.path),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.playlist_add, color: Colors.grey, size: 26),
                                    onPressed: () => _addToPlaylistDialog(context, f.path),
                                  ),
                                  Icon(
                                    isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                                    color: const Color(0xFF1DB954), size: 36,
                                  ),
                                ],
                              ),
                              onTap: () async {
                                if (isCurrent) {
                                  if (_playerState == PlayerState.playing) {
                                    await gPlayer.pause();
                                  } else {
                                    await gPlayer.resume();
                                  }
                                  setState(() {});
                                } else {
                                  await _play(f);
                                }
                              },
                            ),
                          ));
                        },
                      )),
                    ],
                  );
                }),
    );
  }
}

class BreathingWidget extends StatefulWidget {
  final Widget child;
  final bool isPlaying;
  const BreathingWidget({super.key, required this.child, required this.isPlaying});
  @override
  State<BreathingWidget> createState() => _BreathingWidgetState();
}

class _BreathingWidgetState extends State<BreathingWidget> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(seconds: 2));
    if (widget.isPlaying) _ctrl.repeat(reverse: true);
  }
  @override
  void didUpdateWidget(BreathingWidget old) {
    super.didUpdateWidget(old);
    if (widget.isPlaying && !old.isPlaying) {
      _ctrl.repeat(reverse: true);
    } else if (!widget.isPlaying && old.isPlaying) {
      _ctrl.animateTo(0, duration: const Duration(milliseconds: 500));
    }
  }
  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (ctx, child) => Transform.scale(
        scale: 1.0 + (_ctrl.value * 0.03),
        child: child,
      ),
      child: widget.child,
    );
  }
}
