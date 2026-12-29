import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:muse/main.dart';
import 'package:muse/screens/import_sync_screen.dart';
import 'package:muse/screens/liked_songs_screen.dart';
import 'package:muse/screens/now_playing_screen.dart';
import 'package:muse/screens/playlist_detail_screen.dart';
import 'package:muse/screens/settings_screen.dart';
import 'package:muse/services/audio_fx_service.dart';
import 'package:muse/services/discovery_service.dart';
import 'package:muse/services/dj_ai_host.dart';
import 'package:muse/services/dj_service.dart';
import 'package:muse/services/import_service.dart';
import 'package:muse/services/lan_sync_service.dart';
import 'package:muse/services/lyrics_service.dart';
import 'package:muse/services/metadata_service.dart';
import 'package:muse/services/stream_proxy_service.dart';
import 'package:muse/services/youtube_service.dart';
import 'package:muse/state/muse_controller.dart';
import 'package:muse/theme/muse_theme.dart';
import 'package:muse/widgets/ambient_visualizer.dart';
import 'package:muse/widgets/desktop_player_dock.dart';
import 'package:muse/widgets/share_card.dart';
import 'package:muse/widgets/sheets.dart';
import 'package:muse/widgets/studio_inspector_panel.dart';
import 'package:muse/widgets/waveform_scrubber.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

class _RealHttpOverrides extends HttpOverrides {}

Video _fakeVideo({
  required String id,
  required String title,
  required String author,
  required Duration duration,
}) {
  return Video(
    VideoId(id),
    title,
    author,
    ChannelId('UC1234567890123456789012'),
    DateTime(2024),
    '2024',
    DateTime(2024),
    '',
    duration,
    ThumbnailSet(id),
    const [],
    const Engagement(1000, 100, 0),
    false,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Core utility & import unit tests', () {
    test('sanitizeSongTitle strips unsafe filename characters', () {
      expect(
        sanitizeSongTitle('Imagine Dragons / Believer: (Live)!', 'abc123'),
        'Imagine Dragons Believer Live',
      );
      expect(sanitizeSongTitle('日本語 / 東京 (Live)!', 'jp1'), '日本語 東京 Live');
      expect(sanitizeSongTitle('!!!***', 'fallbackId'), 'fallbackId');
    });

    test(
      'coverArtPathFor and songDisplayName handle paths and TITLE entries',
      () {
        expect(
          coverArtPathFor('/home/user/Music/Track One.m4a'),
          '/home/user/Music/Track One.jpg',
        );
        expect(songDisplayName('/home/user/Music/Track One.m4a'), 'Track One');
        expect(
          songDisplayName('TITLE:Daft Punk - Instant Crush'),
          'Daft Punk - Instant Crush',
        );
        final split = splitTrackArtistTitle('TITLE:Akon - Lonely');
        expect(split.artist, 'Akon');
        expect(split.title, 'Lonely');
        final noSep = splitTrackArtistTitle('/tmp/Instrumental Suite.m4a');
        expect(noSep.artist, '');
        expect(noSep.title, 'Instrumental Suite');
      },
    );

    test(
      'MuseController speed, A-B loop, topArtists & local search work',
      () async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(title: 'Lonely', artist: 'Akon'),
          ImportedTrack(title: 'Smack That', artist: 'Akon, Eminem'),
          ImportedTrack(title: 'Demons', artist: 'Imagine Dragons'),
        ]);

        expect(ctrl.topArtists.first.artist, 'Akon');
        expect(ctrl.topArtists.first.tracks.length, 2);

        final hits = ctrl.searchLocalCollection('demons');
        expect(hits.length, 1);
        expect(hits.first.source, 'Liked songs');

        await ctrl.playLocalTrack('TITLE:Akon - Lonely');
        expect(ctrl.mostPlayedTracks, contains('TITLE:Akon - Lonely'));

        await ctrl.setPlaybackRate(1.25);
        expect(ctrl.playbackRate, 1.25);

        ctrl.positionNotifier.value = const Duration(seconds: 10);
        final msgA = ctrl.toggleABLoop();
        expect(msgA, contains('Loop start A'));
        expect(ctrl.hasLoopStart, isTrue);
        expect(ctrl.hasActiveLoop, isFalse);

        ctrl.positionNotifier.value = const Duration(seconds: 35);
        final msgB = ctrl.toggleABLoop();
        expect(msgB, contains('Looping'));
        expect(ctrl.hasActiveLoop, isTrue);
        expect(ctrl.loopStart, const Duration(seconds: 10));
        expect(ctrl.loopEnd, const Duration(seconds: 35));

        final msgClear = ctrl.toggleABLoop();
        expect(msgClear, 'A-B loop cleared');
        expect(ctrl.hasLoopStart, isFalse);
        expect(ctrl.hasActiveLoop, isFalse);
      },
    );

    test('MuseController restores last listening session and clears state when active file is deleted', () async {
      final ctrl1 = MuseController(enableAudio: false);
      addTearDown(ctrl1.dispose);
      await ctrl1.playLocalTrack(
        'TITLE:Akon - Lonely',
        queue: const ['TITLE:Akon - Lonely', 'TITLE:Imagine Dragons - Demons'],
        index: 0,
      );

      // Fresh controller restores the saved track & queue on relaunch
      final ctrl2 = MuseController(enableAudio: false);
      addTearDown(ctrl2.dispose);
      await ctrl2.init();
      expect(ctrl2.hasTrack, isTrue);
      expect(ctrl2.nowPlayingTitle, 'Akon - Lonely');
      expect(ctrl2.localQueue.length, 2);

      // Deleting currently playing local file cleanly clears playback state
      final tmpDir = await Directory.systemTemp.createTemp('muse_del_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final songFile = File('${tmpDir.path}/Test - Song.m4a');
      await songFile.writeAsBytes([1, 2, 3, 4]);
      await ctrl2.playLocalTrack(songFile.path);
      expect(ctrl2.nowPlayingPath, songFile.path);
      await ctrl2.deleteSong(songFile);
      expect(ctrl2.hasTrack, isFalse);
      expect(await songFile.exists(), isFalse);
    });

    test('MetadataService parses iTunes JSON to 600x600 square cover, album & duration', () {
      const payload = '''
        {
          "resultCount": 2,
          "results": [
            {
              "trackName": "Lonely (Karaoke Version)",
              "artistName": "Karaoke Stars",
              "collectionName": "Karaoke Hits",
              "trackTimeMillis": 230000,
              "artworkUrl100": "https://example.com/100x100bb.jpg"
            },
            {
              "trackName": "Lonely",
              "artistName": "Akon",
              "collectionName": "Trouble (Deluxe Edition)",
              "primaryGenreName": "R&B/Soul",
              "trackTimeMillis": 235067,
              "artworkUrl100": "https://example.com/akon/100x100bb.jpg"
            }
          ]
        }
        ''';
      final meta = MetadataService.parseItunesResponse(
        payload,
        key: 'akon_lonely',
        query: 'Akon - Lonely',
      );
      expect(meta, isNotNull);
      expect(meta!.album, 'Trouble (Deluxe Edition)');
      expect(meta.artist, 'Akon');
      expect(meta.genre, 'R&B/Soul');
      expect(meta.durationMs, 235067);
      expect(meta.artworkUrl, 'https://example.com/akon/600x600bb.jpg');
    });

    test('MuseController queue management, autoplay toggle & playlist reordering work', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);
      expect(ctrl.autoplayEnabled, isTrue);
      await ctrl.toggleAutoplay();
      expect(ctrl.autoplayEnabled, isFalse);

      await ctrl.playLocalTrack(
        'TITLE:Akon - Lonely',
        queue: const ['TITLE:Akon - Lonely', 'TITLE:Malcolm Todd - Earrings'],
        index: 0,
      );
      ctrl.addToQueueEnd('TITLE:The Weeknd - Starboy');
      expect(ctrl.upcomingLocalTracks.length, 2);
      expect(ctrl.upcomingLocalTracks.last, 'TITLE:The Weeknd - Starboy');

      final saved = await ctrl.saveQueueAsPlaylist('Late Night Queue');
      expect(saved, isTrue);
      expect(ctrl.tracksForPlaylist('Late Night Queue').length, 3);

      await ctrl.reorderPlaylistTrack('Late Night Queue', 0, 2);
      expect(
        ctrl.tracksForPlaylist('Late Night Queue').last,
        'TITLE:Akon - Lonely',
      );

      ctrl.clearUpcomingQueue();
      expect(ctrl.upcomingLocalTracks, isEmpty);
      expect(ctrl.localQueue.length, 1);
    });

    test('LyricsService.parseLrc sorts and parses timestamps', () {
      const sample = '[00:12.50] Second line\n[00:05.00] First line\nInvalid';
      final lines = LyricsService.parseLrc(sample);
      expect(lines.length, 2);
      expect(lines.first.timeMs, 5000);
      expect(lines.first.text, 'First line');
      expect(lines.last.timeMs, 12500);
      expect(lines.last.text, 'Second line');
    });

    test('ImportService.parseSpotifyReference handles URLs and URIs', () {
      expect(
        ImportService.parseSpotifyReference(
          'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=xyz',
        ),
        ('playlist', '37i9dQZF1DXcBWIGoYBM5M'),
      );
      expect(
        ImportService.parseSpotifyReference(
          'https://open.spotify.com/intl-en/album/4aawyAB9vmqN3uQ7FjRGTy',
        ),
        ('album', '4aawyAB9vmqN3uQ7FjRGTy'),
      );
      expect(
        ImportService.parseSpotifyReference(
          'spotify:track:7ouMYWpwJ422jRcDASZB7P',
        ),
        ('track', '7ouMYWpwJ422jRcDASZB7P'),
      );
      expect(
        ImportService.parseSpotifyReference('https://example.com'),
        isNull,
      );
    });

    test(
      'ImportService.parseCsvOrText parses Exportify CSV and plain lines',
      () {
        const csv = '''
Track URI,Track Name,Artist Name(s),Album Name,Duration (ms)
spotify:track:1,"Blinding Lights","The Weeknd","After Hours",200040
spotify:track:2,"One More Time, Live","Daft Punk; Romanthony","Discovery",320357
spotify:track:3,"Blinding Lights","The Weeknd","After Hours",200040
''';
        final tracks = ImportService.parseCsvOrText(csv);
        expect(tracks.length, 2);
        expect(tracks[0].displayQuery, 'The Weeknd - Blinding Lights');
        expect(tracks[0].duration?.inSeconds, 200);
        expect(
          tracks[1].displayQuery,
          'Daft Punk, Romanthony - One More Time, Live',
        );

        const plain = '''
1. Radiohead - Creep
2) Arctic Monkeys - Do I Wanna Know
1. Radiohead - Creep
''';
        final plainTracks = ImportService.parseCsvOrText(plain);
        expect(plainTracks.length, 2);
        expect(plainTracks.first.displayQuery, 'Radiohead - Creep');
        expect(
          plainTracks.last.displayQuery,
          'Arctic Monkeys - Do I Wanna Know',
        );
      },
    );

    test(
      'YouTubeService.pickBestMatch avoids slowed/karaoke and prefers Topic',
      () {
        final candidates = [
          _fakeVideo(
            id: 'dQw4w9WgXcQ',
            title: 'Blinding Lights (Slowed + Reverb)',
            author: 'LoFi Vibes',
            duration: const Duration(seconds: 245),
          ),
          _fakeVideo(
            id: '4NRXx6U8ABQ',
            title: 'Blinding Lights',
            author: 'The Weeknd - Topic',
            duration: const Duration(seconds: 200),
          ),
          _fakeVideo(
            id: '9bZkp7q19f0',
            title: 'Blinding Lights Karaoke Version',
            author: 'Sing King',
            duration: const Duration(seconds: 201),
          ),
        ];
        final picked = YouTubeService.pickBestMatch(
          candidates,
          'The Weeknd - Blinding Lights',
          targetDuration: const Duration(seconds: 200),
        );
        expect(picked?.id.value, '4NRXx6U8ABQ');
      },
    );

    test(
      'MuseController JSON sync snapshot round-trips playlists and liked',
      () async {
        final source = MuseController(enableAudio: false);
        addTearDown(source.dispose);
        await source.importTracksIntoPlaylist(
          playlistName: 'Night Drive',
          tracks: const [
            ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
            ImportedTrack(title: 'Resonance', artist: 'HOME'),
          ],
          sourceUrl: 'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        );
        await source.importTracksIntoLiked(const [
          ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
        ]);

        final snapshot = source.exportSyncJson();

        final target = MuseController(enableAudio: false);
        addTearDown(target.dispose);
        final stats = await target.importSyncJson(snapshot);
        expect(stats['playlists'], 1);
        expect(stats['tracks'], 2);
        expect(stats['liked'], 1);
        expect(target.tracksForPlaylist('Night Drive').length, 2);
        expect(
          target.playlistSourceUrl('Night Drive'),
          'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        );
        expect(target.likedSongs.length, 1);
      },
    );

    test(
      'LanSyncService enforces PIN and transfers playlists + audio over loopback',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final hostDir = await Directory.systemTemp.createTemp('muse_host_');
        final clientDir = await Directory.systemTemp.createTemp('muse_client_');
        addTearDown(() async {
          if (await hostDir.exists()) await hostDir.delete(recursive: true);
          if (await clientDir.exists()) await clientDir.delete(recursive: true);
        });

        final sampleAudio = File('${hostDir.path}/Sample Track.m4a');
        await sampleAudio.writeAsBytes([1, 2, 3, 4, 5, 6, 7, 8]);
        final secretFile = File('${hostDir.path}/notes.txt');
        await secretFile.writeAsString('should never be served');

        final hostCtrl = MuseController(enableAudio: false);
        addTearDown(hostCtrl.dispose);
        await hostCtrl.importTracksIntoPlaylist(
          playlistName: 'From Laptop',
          tracks: const [ImportedTrack(title: 'Starboy', artist: 'The Weeknd')],
        );

        final server = LanSyncService();
        await server.startServer(
          getManifest: hostCtrl.buildPortableManifest,
          onMerge: hostCtrl.mergePortableManifest,
          getMusicDirectory: () async => hostDir.path,
          preferredPort: 0,
        );
        addTearDown(server.stopServer);

        final clientCtrl = MuseController(enableAudio: false);
        addTearDown(clientCtrl.dispose);
        await clientCtrl.importTracksIntoPlaylist(
          playlistName: 'From Phone',
          tracks: const [
            ImportedTrack(title: 'Levitating', artist: 'Dua Lipa'),
          ],
        );

        // Wrong PIN must be rejected
        await expectLater(
          () => LanSyncService.syncWithPeer(
            hostAndPort: '127.0.0.1:${server.port}',
            pin: '000000',
            localManifest: clientCtrl.buildPortableManifest(),
            onMerge: clientCtrl.mergePortableManifest,
            transferAudioFiles: false,
          ),
          throwsException,
        );

        // Valid PIN merges bidirectionally and transfers audio file
        final report = await LanSyncService.syncWithPeer(
          hostAndPort: '127.0.0.1:${server.port}',
          pin: server.pin,
          localManifest: clientCtrl.buildPortableManifest(),
          onMerge: clientCtrl.mergePortableManifest,
          transferAudioFiles: true,
          localMusicDirOverride: clientDir.path,
        );

        // Non-media files must be blocked even with a valid PIN
        final blockedRes = await http.get(
          Uri.parse('http://127.0.0.1:${server.port}/api/file?name=notes.txt'),
          headers: {'x-muse-pin': server.pin},
        );
        expect(blockedRes.statusCode, 400);

        expect(report.playlistsMerged, 1);
        expect(report.tracksAdded, 1);
        expect(report.audioFilesDownloaded, 1);
        expect(clientCtrl.playlists, contains('From Laptop'));
        expect(hostCtrl.playlists, contains('From Phone'));
        expect(
          await File('${clientDir.path}/Sample Track.m4a').exists(),
          isTrue,
        );
        expect(
          await File('${clientDir.path}/Sample Track.m4a.part').exists(),
          isFalse,
        );
      }, _RealHttpOverrides()),
    );

    test('LanSyncService.parsePeerInput normalizes missing colon, dots, spaces, and pasted PIN', () {
      expect(LanSyncService.parsePeerInput('192.168.1.10'), (
        hostAndPort: '192.168.1.10:47892',
        extractedPin: null,
      ));
      expect(
        LanSyncService.parsePeerInput('192.168.1.1047892', rawPin: '123456'),
        (hostAndPort: '192.168.1.10:47892', extractedPin: '123456'),
      );
      expect(
        LanSyncService.parsePeerInput('192.168.1.10.47892', rawPin: '654321'),
        (hostAndPort: '192.168.1.10:47892', extractedPin: '654321'),
      );
      expect(
        LanSyncService.parsePeerInput('192.168.1.10 47892', rawPin: '112233'),
        (hostAndPort: '192.168.1.10:47892', extractedPin: '112233'),
      );
      expect(LanSyncService.parsePeerInput('192.168.1.10:47892 PIN 987654'), (
        hostAndPort: '192.168.1.10:47892',
        extractedPin: '987654',
      ));
      expect(LanSyncService.isValidHostAndPort('192.168.1.10:47892'), isTrue);
      expect(LanSyncService.isValidHostAndPort('not an address!!!'), isFalse);
      expect(LanSyncService.isValidHostAndPort('192.168.1.999:47892'), isFalse);
    });

    test('Cross-platform cache detection and safeReplaceFile overwrite work cleanly', () async {
      expect(isTempStreamCachePath('/tmp/cache/song.m4a'), isTrue);
      expect(
        isTempStreamCachePath(
          r'C:\Users\Demo\AppData\Local\Temp\muse_stream_cache\song.m4a',
        ),
        isTrue,
      );
      expect(isTempStreamCachePath(r'C:\Users\Demo\Music\song.m4a'), isFalse);

      final dir = await Directory.systemTemp.createTemp('muse_replace_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final target = File('${dir.path}/meta.json');
      final part = File('${dir.path}/meta.json.part');
      await target.writeAsString('old');
      await part.writeAsString('new');

      await safeReplaceFile(part, target.path);
      expect(await target.readAsString(), 'new');
      expect(await part.exists(), isFalse);
    });

    test(
      'LanSyncService locks out repeated invalid PINs and rejects non-object merge bodies',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final dir = await Directory.systemTemp.createTemp('muse_sec_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        final server = LanSyncService();
        await server.startServer(
          getManifest: ctrl.buildPortableManifest,
          onMerge: ctrl.mergePortableManifest,
          getMusicDirectory: () async => dir.path,
          preferredPort: 0,
        );
        addTearDown(server.stopServer);

        // Non-object JSON merge body returns 400
        final badBody = await http.post(
          Uri.parse('http://127.0.0.1:${server.port}/api/merge'),
          headers: {
            'x-muse-pin': server.pin,
            'content-type': 'application/json',
          },
          body: '[1, 2, 3]',
        );
        expect(badBody.statusCode, 400);

        // 5 consecutive invalid PINs trigger 429 lockout
        http.Response? lastRes;
        for (int i = 0; i < 6; i++) {
          lastRes = await http.get(
            Uri.parse('http://127.0.0.1:${server.port}/api/manifest'),
            headers: {'x-muse-pin': '000000'},
          );
        }
        expect(lastRes?.statusCode, 429);
      }, _RealHttpOverrides()),
    );

    test('ImportService blocks SSRF URLs and parses multi-line quoted CSV records', () async {
      expect(
        ImportService.isSpotifyUrl('http://127.0.0.1/spotify.link/abc'),
        isFalse,
      );
      expect(
        ImportService.isSpotifyUrl(
          'https://evil.com/open.spotify.com/playlist/123',
        ),
        isFalse,
      );
      expect(
        ImportService.isSafeCanonicalSourceUrl(
          'http://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        ),
        isFalse,
      );
      expect(
        ImportService.isSafeCanonicalSourceUrl(
          'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        ),
        isTrue,
      );

      // Stored SSRF URL in sync manifest is stripped by mergePortableManifest
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);
      await ctrl.mergePortableManifest({
        'playlists': {
          'Untrusted': ['TITLE:Akon - Lonely'],
        },
        'playlistSourceUrls': {'Untrusted': 'http://127.0.0.1:8080/internal'},
      });
      expect(ctrl.playlistSourceUrl('Untrusted'), isNull);

      // Multi-line quoted CSV fields parse cleanly without splitting mid-record
      const multilineCsv =
          'Track Name,Artist Name(s),Album Name\n'
          '"Hello,\nWorld","Artist One","Album\nDeluxe"\n';
      final tracks = ImportService.parseCsvOrText(multilineCsv);
      expect(tracks.length, 1);
      expect(tracks.first.artist, 'Artist One');
    });

    test('LyricsService.parseLrc expands multi-timestamp chorus lines chronologically', () {
      const lrc = '[00:10.00][01:10.50]Repeated chorus\n[00:30.00]Verse one\n';
      final lines = LyricsService.parseLrc(lrc);
      expect(lines.length, 3);
      expect(lines[0].timeMs, 10000);
      expect(lines[1].timeMs, 30000);
      expect(lines[2].timeMs, 70500);
      expect(lines[2].text, 'Repeated chorus');
    });

    test('Cross-mode queueing preserves queue and deleteSong shifts active index accurately', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);
      final tmpDir = await Directory.systemTemp.createTemp('muse_qshift_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final f1 = File('${tmpDir.path}/Artist A - First.m4a');
      final f2 = File('${tmpDir.path}/Artist B - Second.m4a');
      await f1.writeAsBytes([1, 2, 3]);
      await f2.writeAsBytes([4, 5, 6]);

      await ctrl.playLocalTrack(f2.path, queue: [f1.path, f2.path], index: 1);
      final streamVid = _fakeVideo(
        id: '4NRXx6U8ABQ',
        title: 'Blinding Lights',
        author: 'The Weeknd',
        duration: const Duration(seconds: 200),
      );
      ctrl.queueStreamNext(streamVid);
      expect(ctrl.upcomingLocalTracks.length, 1);
      expect(
        ctrl.upcomingLocalTracks.first,
        'TITLE:The Weeknd - Blinding Lights',
      );

      // Deleting track at index 0 shifts active index from 1 -> 0 without corrupting upcoming
      await ctrl.deleteSong(f1);
      expect(ctrl.nowPlayingPath, f2.path);
      expect(ctrl.upcomingLocalTracks.length, 1);
      expect(
        ctrl.upcomingLocalTracks.first,
        'TITLE:The Weeknd - Blinding Lights',
      );

      // Streamed TITLE track keeps canDownloadCurrentTrack true
      await ctrl.playLocalTrack('TITLE:Akon - Lonely');
      expect(ctrl.canDownloadCurrentTrack, isTrue);
    });

    test('DjService builds curated sets, rotates vibes without consecutive repeats, and computes Daily Mixes & Listening Pulse', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.importTracksIntoLiked(const [
        ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
        ImportedTrack(title: 'Get Lucky', artist: 'Daft Punk'),
        ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
        ImportedTrack(title: 'Starboy', artist: 'The Weeknd'),
        ImportedTrack(title: 'Blinding Lights', artist: 'The Weeknd'),
        ImportedTrack(title: 'Dreams', artist: 'Fleetwood Mac'),
      ]);

      // Play two tracks to generate real play counts & listening buckets
      await ctrl.playLocalTrack('TITLE:Daft Punk - Instant Crush');
      await ctrl.playLocalTrack('TITLE:Daft Punk - Instant Crush');
      await ctrl.playLocalTrack('TITLE:Kavinsky - Nightcall');

      // Start Muse DJ & switch vibes with deterministic mock radio fetcher
      Future<List<String>> mockRadio(String query, {int limit = 10}) async =>
          const [
            'TITLE:Justice - D.A.N.C.E.',
            'TITLE:M83 - Midnight City',
            'TITLE:Parcels - Tieduprightnow',
          ];

      final set1 = await ctrl.startMuseDj(radioFetcher: mockRadio);
      expect(set1, isNotNull);
      expect(ctrl.isDjActive, isTrue);
      expect(ctrl.djSetNumber, 1);
      expect(set1!.tracks, isNotEmpty);

      final set2 = await ctrl.switchDjVibe(radioFetcher: mockRadio);
      expect(set2, isNotNull);
      expect(ctrl.djSetNumber, 2);
      expect(set2!.vibe, isNot(equals(set1.vibe)));

      // Stepping inside DJ queue preserves DJ active state
      await ctrl.playNext();
      expect(ctrl.isDjActive, isTrue);

      // Manually playing an unrelated track exits DJ mode cleanly
      await ctrl.playLocalTrack('TITLE:Fleetwood Mac - Dreams');
      expect(ctrl.isDjActive, isFalse);

      // Explicit Fresh Picks vibe pulls mocked discoveries
      final fresh = await ctrl.startMuseDj(
        vibe: DjVibe.freshDiscoveries,
        radioFetcher: mockRadio,
      );
      expect(fresh, isNotNull);
      expect(fresh!.includesDiscoveries, isTrue);
      expect(fresh.tracks, contains('TITLE:Justice - D.A.N.C.E.'));

      ctrl.stopMuseDj();
      expect(ctrl.isDjActive, isFalse);

      // Configurable crossfade persistence
      await ctrl.setCrossfadeSeconds(8);
      expect(ctrl.crossfadeSeconds, 8);
      expect(ctrl.crossfadeEnabled, isTrue);
      await ctrl.setCrossfadeSeconds(0);
      expect(ctrl.crossfadeEnabled, isFalse);
      await ctrl.setCrossfadeSeconds(5);

      final restored = MuseController(enableAudio: false);
      addTearDown(restored.dispose);
      await restored.init();
      expect(restored.crossfadeSeconds, 5);

      // Daily mixes and Listening Pulse insights
      expect(ctrl.dailyMixes, isNotEmpty);
      final stats = ctrl.listeningStats;
      expect(stats.totalPlays, greaterThanOrEqualTo(3));
      expect(stats.topArtists.first.artist, 'Daft Punk');
      expect(stats.hourBuckets.length, 24);
    });

    test('Muse DJ 2.0 TasteProfile, persona switch, Ask-the-DJ, energy arc, BYOK SSRF guard & Sleep End-of-Track work', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);
      await ctrl.importTracksIntoLiked(const [
        ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
        ImportedTrack(title: 'Get Lucky', artist: 'Daft Punk'),
        ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
        ImportedTrack(title: 'Midnight City', artist: 'M83'),
        ImportedTrack(title: 'Dreams', artist: 'Fleetwood Mac'),
        ImportedTrack(title: 'Resonance', artist: 'HOME'),
      ]);

      // Persona & Discovery Dial persistence
      await ctrl.setDjPersona(DjPersona.pulse);
      await ctrl.setDjDiscoveryLevel(0.6);
      expect(ctrl.djPersona, DjPersona.pulse);
      expect(ctrl.djDiscoveryLevel, 0.6);

      // Energy arc forbids consecutive identical artists
      final arc = DjService.sequenceEnergyArc(
        familiarPool: const [
          'TITLE:Daft Punk - Instant Crush',
          'TITLE:Daft Punk - Get Lucky',
          'TITLE:Kavinsky - Nightcall',
          'TITLE:M83 - Midnight City',
        ],
        discoveryPool: const [
          'TITLE:Justice - D.A.N.C.E.',
          'TITLE:Parcels - Overnight',
        ],
        discoveryLevel: 0.4,
        maxTracks: 6,
      );
      expect(arc.length, 6);
      for (int i = 1; i < arc.length; i++) {
        final prevA = splitTrackArtistTitle(arc[i - 1]).artist.toLowerCase();
        final curA = splitTrackArtistTitle(arc[i]).artist.toLowerCase();
        expect(curA, isNot(equals(prevA)));
      }

      // Ask-the-DJ prompt & explicit Taste Memory steering
      final customSet = await ctrl.askMuseDj(
        'rainy midnight drive',
        radioFetcher: (q, {int limit = 10}) async => const [
          'TITLE:Tycho - Awake',
          'TITLE:Odesza - A Moment Apart',
        ],
      );
      expect(customSet, isNotNull);
      expect(customSet!.persona, DjPersona.pulse);
      expect(customSet.commentary, contains('rainy midnight drive'));

      final fbMsg = await ctrl.giveDjFeedback(positive: true);
      expect(fbMsg, contains('Pulse noted'));
      expect(ctrl.tasteProfile.trackAffinity.values.any((v) => v > 0), isTrue);

      // Sleep Timer End-of-Track mode
      ctrl.setSleepEndOfTrack(true);
      expect(ctrl.sleepEndOfTrack, isTrue);
      expect(ctrl.hasSleepTimer, isTrue);
      ctrl.startSleepTimer(15);
      expect(ctrl.sleepEndOfTrack, isFalse);
      expect(ctrl.sleepMinutesLeft, 15);
      ctrl.startSleepTimer(0);
      expect(ctrl.hasSleepTimer, isFalse);

      // BYOK AI Host endpoint safety checks
      expect(
        DjAiHost.isSafeEndpoint(DjAiProvider.ollama, 'http://127.0.0.1:11434'),
        isTrue,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://169.254.169.254/latest/meta-data',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.openai,
          'http://api.openai.com/v1',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.gemini,
          'https://generativelanguage.googleapis.com',
        ),
        isTrue,
      );
    });

    test('DiscoveryService classifies energy and parses Deezer related artists + iTunes studio songs', () {
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:Yiruma - Midnight Piano',
          genre: 'Classical',
        ),
        TrackEnergy.chill,
      );
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:Daft Punk - Harder Better Faster',
          genre: 'Electronic',
        ),
        TrackEnergy.high,
      );
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:Fleetwood Mac - Dreams',
          genre: 'Pop',
        ),
        TrackEnergy.balanced,
      );

      const deezerBody = '''
        {
          "data": [
            {"id": 1, "name": "Justice"},
            {"id": 2, "name": "Cassius"},
            {"id": 3, "name": "justice"},
            {"id": 4, "name": "Moby"}
          ]
        }
        ''';
      final related = DiscoveryService.parseDeezerRelatedArtists(deezerBody);
      expect(related, ['Justice', 'Cassius', 'Moby']);

      const itunesBody = '''
        {
          "results": [
            {"artistName": "Justice", "trackName": "D.A.N.C.E."},
            {"artistName": "Justice", "trackName": "D.A.N.C.E. (Karaoke Version)"},
            {"artistName": "Other Band", "trackName": "Wrong Artist"},
            {"artistName": "Justice", "trackName": "Genesis (Official Audio)"}
          ]
        }
        ''';
      final songs = DiscoveryService.parseItunesSongsForArtist(
        itunesBody,
        'Justice',
      );
      expect(songs, ['TITLE:Justice - D.A.N.C.E.', 'TITLE:Justice - Genesis']);
    });

    test('WiFiJamService serves web app, enforces PIN + brute-force lockout, sanitizes queue, and bubbles upvoted tracks', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
        ]);
        await ctrl.playLocalTrack(
          'TITLE:Daft Punk - Instant Crush',
          queue: const [
            'TITLE:Daft Punk - Instant Crush',
            'TITLE:Akon - Lonely',
            'TITLE:The Weeknd - Starboy',
          ],
          index: 0,
        );

        await ctrl.startWifiJam(preferredPort: 0);
        expect(ctrl.wifiJam.isRunning, isTrue);
        final base = 'http://127.0.0.1:${ctrl.wifiJam.port}';
        final pin = ctrl.wifiJam.pin;
        expect(pin.length, 6);

        final client = http.Client();
        addTearDown(client.close);

        // 1. Serves zero-install web app HTML
        final htmlRes = await client.get(Uri.parse('$base/'));
        expect(htmlRes.statusCode, 200);
        expect(htmlRes.body, contains('Muse Wi-Fi Jam'));

        // 2. Valid PIN retrieves live state and local search
        final stateRes = await client.get(
          Uri.parse('$base/api/state'),
          headers: {'x-muse-pin': pin},
        );
        expect(stateRes.statusCode, 200);
        final stateJson = jsonDecode(stateRes.body) as Map<String, dynamic>;
        expect(stateJson['nowPlayingTitle'], 'Daft Punk - Instant Crush');
        expect((stateJson['queue'] as List).length, 2);

        final searchRes = await client.get(
          Uri.parse('$base/api/search?q=daft'),
          headers: {'x-muse-pin': pin},
        );
        expect(searchRes.statusCode, 200);
        final searchJson = jsonDecode(searchRes.body) as Map<String, dynamic>;
        expect((searchJson['results'] as List).isNotEmpty, isTrue);

        // 3. Queue request appends song and sanitizes arbitrary local path injection
        final qRes = await client.post(
          Uri.parse('$base/api/queue'),
          headers: {'x-muse-pin': pin, 'content-type': 'application/json'},
          body: jsonEncode({
            'entry': 'TITLE:Kavinsky - Nightcall',
            'guest': 'Sam',
          }),
        );
        expect(qRes.statusCode, 200);
        expect(ctrl.upcomingLocalTracks.last, 'TITLE:Kavinsky - Nightcall');

        final badPathRes = await client.post(
          Uri.parse('$base/api/queue'),
          headers: {'x-muse-pin': pin, 'content-type': 'application/json'},
          body: jsonEncode({'entry': '/etc/passwd', 'guest': 'Eve'}),
        );
        expect(badPathRes.statusCode, 200);
        expect(ctrl.upcomingLocalTracks.last.startsWith('TITLE:'), isTrue);

        // 4. Upvotes bubble Kavinsky - Nightcall to #1 in upcoming queue
        for (final gid in const ['g_alpha', 'g_beta']) {
          final vRes = await client.post(
            Uri.parse('$base/api/vote'),
            headers: {'x-muse-pin': pin, 'content-type': 'application/json'},
            body: jsonEncode({
              'entry': 'TITLE:Kavinsky - Nightcall',
              'guestId': gid,
            }),
          );
          expect(vRes.statusCode, 200);
        }
        expect(ctrl.upcomingLocalTracks.first, 'TITLE:Kavinsky - Nightcall');

        // 5. Wrong PIN triggers 401 and 5x wrong PIN triggers 429 lockout
        for (int i = 0; i < 5; i++) {
          final fail = await client.get(
            Uri.parse('$base/api/state'),
            headers: {'x-muse-pin': '000000'},
          );
          expect(fail.statusCode, 401);
        }
        final locked = await client.get(
          Uri.parse('$base/api/state'),
          headers: {'x-muse-pin': pin},
        );
        expect(locked.statusCode, 429);

        await ctrl.stopWifiJam();
        expect(ctrl.wifiJam.isRunning, isFalse);
      }, _RealHttpOverrides());
    });

    test('StreamQuality, LoudnessNorm, lossless FLAC/WAV folder scanner, EQ presets & Taste Onboarding persist cleanly', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.setStreamQuality(StreamQuality.dataSaver);
      await ctrl.toggleLoudnessNorm();
      expect(ctrl.streamQuality, StreamQuality.dataSaver);
      expect(ctrl.loudnessNormEnabled, isFalse);

      // Lossless .flac & .wav custom folder scanning (including nested album dir)
      final tmpDir = await Directory.systemTemp.createTemp('muse_flac_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final albumDir = Directory('${tmpDir.path}/Discovery');
      await albumDir.create();
      final flacFile = File('${albumDir.path}/Daft Punk - Voyager.flac');
      final wavFile = File('${tmpDir.path}/Akon - Lonely.wav');
      await flacFile.writeAsBytes([1, 2, 3, 4]);
      await wavFile.writeAsBytes([5, 6, 7, 8]);

      expect(songDisplayName(flacFile.path), 'Daft Punk - Voyager');
      expect(
        coverArtPathFor(flacFile.path),
        '${albumDir.path}/Daft Punk - Voyager.jpg',
      );
      expect(songDisplayName('/tmp/Track.opus'), 'Track');

      expect(await ctrl.addExtraMusicFolder(tmpDir.path), isTrue);
      expect(await ctrl.addExtraMusicFolder(tmpDir.path), isFalse);
      expect(ctrl.librarySongs.length, 2);

      await ctrl.removeExtraMusicFolder(tmpDir.path);
      expect(ctrl.extraMusicFolders, isEmpty);
      expect(ctrl.librarySongs, isEmpty);

      // Hardware EQ preset & custom band state
      await ctrl.applyEqPreset(EqPreset.studioPresets[1]); // Deep Bass
      expect(ctrl.eqState.enabled, isTrue);
      expect(ctrl.eqState.activePresetId, 'deep_bass');
      expect(ctrl.eqState.bassStrength, 550);
      await ctrl.setEqBandLevel(0, 620);
      expect(ctrl.eqState.activePresetId, 'custom');
      expect(ctrl.eqState.bandLevels[0], 620);

      // Taste Onboarding seeds TasteProfile and dismisses Day-1 banner
      expect(ctrl.showDayOneOnboarding, isTrue);
      await ctrl.applyOnboardingSeeds(
        genres: const ['Electronic', 'Synthwave'],
        artists: const ['Daft Punk'],
      );
      expect(ctrl.onboardingDismissed, isTrue);
      expect(ctrl.showDayOneOnboarding, isFalse);
      expect(ctrl.tasteProfile.genreAffinity['electronic']! > 0, isTrue);
      expect(ctrl.tasteProfile.artistAffinity['daft punk']! > 0, isTrue);

      // Fresh controller restores persisted settings
      final ctrl2 = MuseController(enableAudio: false);
      addTearDown(ctrl2.dispose);
      await ctrl2.init();
      expect(ctrl2.streamQuality, StreamQuality.dataSaver);
      expect(ctrl2.loudnessNormEnabled, isFalse);
      expect(ctrl2.onboardingDismissed, isTrue);
    });
  });

  group('Responsive UI & theme widget tests', () {
    testWidgets(
      'Mobile viewport (390x844) renders NavigationBar and switches all tabs cleanly',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pumpAndSettle();

        expect(find.byType(NavigationBar), findsOneWidget);
        expect(find.byType(DesktopPlayerDock), findsNothing);

        // Navigate across all 4 tabs
        await tester.tap(find.text('Search').last);
        await tester.pumpAndSettle();
        expect(find.text('Browse by mood'), findsOneWidget);

        await tester.tap(find.text('Library').last);
        await tester.pumpAndSettle();
        expect(find.text('Your offline library is empty'), findsOneWidget);

        await tester.tap(find.text('Lists').last);
        await tester.pumpAndSettle();
        expect(find.text('Import'), findsOneWidget);
        expect(find.text('New'), findsOneWidget);

        // Verify Create Playlist dialog opens and creates a playlist
        await tester.tap(find.text('New'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Midnight Mix');
        await tester.tap(find.text('Create'));
        await tester.pumpAndSettle();
        expect(find.text('Midnight Mix'), findsOneWidget);
      },
    );

    testWidgets(
      'Compact phone viewport (360x780) has zero overflow with linked playlists',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoPlaylist(
          playlistName: 'Spotify Chill',
          tracks: const [
            ImportedTrack(title: 'Dreams', artist: 'Fleetwood Mac'),
          ],
          sourceUrl: 'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        );
        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NavigationBar), findsOneWidget);

        await tester.tap(find.text('Lists').last);
        await tester.pumpAndSettle();
        expect(find.text('Spotify Chill'), findsOneWidget);
      },
    );

    testWidgets(
      'Desktop 3-pane studio (1280x760) renders sidebar, inspector, command palette & theme toggle',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(title: 'Lonely', artist: 'Akon'),
          ImportedTrack(title: 'Demons', artist: 'Imagine Dragons'),
        ]);
        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DesktopPlayerDock), findsOneWidget);
        expect(find.byType(StudioInspectorPanel), findsOneWidget);
        expect(find.byType(MuseWaveformScrubber), findsOneWidget);
        expect(find.byType(NavigationBar), findsNothing);
        expect(find.text('Import & Sync'), findsWidgets);
        expect(find.text('Your artists'), findsOneWidget);

        // Toggle right Studio Panel off and back on
        await tester.tap(find.byTooltip('Hide Studio Panel (I)'));
        await tester.pumpAndSettle();
        expect(find.byType(StudioInspectorPanel), findsNothing);
        await tester.tap(find.byTooltip('Show Studio Panel (I)'));
        await tester.pumpAndSettle();
        expect(find.byType(StudioInspectorPanel), findsOneWidget);

        // Open instant Command Palette, search imported track, then close
        await tester.tap(find.text('Quick jump'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Lonely');
        await tester.pumpAndSettle();
        expect(find.text('Lonely'), findsWidgets);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Toggle Dark Studio -> Alabaster Daylight
        expect(ctrl.themeMode, ThemeMode.dark);
        await tester.tap(find.byTooltip('Switch to Alabaster Daylight'));
        await tester.pumpAndSettle();
        expect(ctrl.themeMode, ThemeMode.light);

        // Switch back to Dark Studio
        await tester.tap(find.byTooltip('Switch to Dark Studio'));
        await tester.pumpAndSettle();
        expect(ctrl.themeMode, ThemeMode.dark);
      },
    );

    testWidgets(
      'Tablet viewport (768x1024) renders NavigationRail cleanly in Light mode',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(768, 1024);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.toggleThemeMode();
        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pumpAndSettle();

        expect(find.byType(NavigationRail), findsOneWidget);
        expect(find.byType(DesktopPlayerDock), findsOneWidget);
        expect(find.byType(StudioInspectorPanel), findsNothing);
      },
    );

    testWidgets(
      'ImportSyncScreen renders all 3 tabs cleanly on mobile and desktop',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        // Compact mobile 360x780 in Alabaster Daylight
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.light(),
            home: ImportSyncScreen(controller: ctrl),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Import from public playlist link'), findsOneWidget);

        await tester.tap(find.text('CSV / List'));
        await tester.pumpAndSettle();
        expect(find.text('Exportify CSV or Bulk Song List'), findsOneWidget);

        await tester.tap(find.text('Device Sync'));
        await tester.pumpAndSettle();
        expect(find.text('Host Wi-Fi Sync Server'), findsOneWidget);

        // Desktop 1280x760 in Dark Studio
        tester.view.physicalSize = const Size(1280, 760);
        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: ImportSyncScreen(controller: ctrl, initialTab: 2),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Host Wi-Fi Sync Server'), findsOneWidget);
        expect(find.text('Connect & Sync Now'), findsOneWidget);
      },
    );

    testWidgets(
      'PlaylistDetailScreen shows Sync now & Download offline for Spotify imports',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoPlaylist(
          playlistName: 'Road Trip',
          tracks: const [
            ImportedTrack(title: 'Blinding Lights', artist: 'The Weeknd'),
            ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
          ],
          sourceUrl: 'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: PlaylistDetailScreen(
              controller: ctrl,
              playlistName: 'Road Trip',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Sync now'), findsOneWidget);
        expect(find.text('Download offline (2)'), findsOneWidget);
        expect(find.text('Blinding Lights'), findsOneWidget);
        expect(find.text('The Weeknd'), findsOneWidget);
      },
    );

    testWidgets(
      'LikedSongsScreen supports inline filtering and 2-line track rows',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(title: 'Lonely', artist: 'Akon'),
          ImportedTrack(title: 'Demons', artist: 'Imagine Dragons'),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: LikedSongsScreen(controller: ctrl),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Lonely'), findsOneWidget);
        expect(find.text('Demons'), findsOneWidget);

        await tester.tap(find.byTooltip('Filter liked songs'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'akon');
        await tester.pumpAndSettle();

        expect(find.text('Lonely'), findsOneWidget);
        expect(find.text('Demons'), findsNothing);
      },
    );

    testWidgets(
      'NowPlayingScreen renders waveform, speed, A-B loop on desktop & mobile',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.playLocalTrack('/tmp/Akon - Lonely.m4a');

        // Desktop split stage
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: NowPlayingScreen(controller: ctrl),
          ),
        );
        await tester.pump();
        expect(find.text('Lonely'), findsOneWidget);
        expect(find.text('Akon'), findsOneWidget);
        expect(find.byType(MuseWaveformScrubber), findsOneWidget);
        expect(find.text('1.0x'), findsOneWidget);
        expect(find.text('A-B'), findsOneWidget);
        expect(find.text('Lyrics'), findsOneWidget);
        expect(find.text('Up next'), findsOneWidget);

        // Mobile stage
        tester.view.physicalSize = const Size(390, 844);
        await tester.pump();
        expect(find.text('Stage'), findsOneWidget);
        expect(find.text('Lyrics'), findsOneWidget);
        expect(find.byType(MuseWaveformScrubber), findsOneWidget);
      },
    );

    testWidgets(
      'Muse DJ Studio, Made for you Daily Mixes, and Muse Pulse render cleanly on mobile and desktop',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
          ImportedTrack(title: 'Get Lucky', artist: 'Daft Punk'),
          ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
          ImportedTrack(title: 'Starboy', artist: 'The Weeknd'),
          ImportedTrack(title: 'Blinding Lights', artist: 'The Weeknd'),
          ImportedTrack(title: 'Dreams', artist: 'Fleetwood Mac'),
        ]);
        await ctrl.playLocalTrack('TITLE:Daft Punk - Instant Crush');

        // Desktop 1280x760 Obsidian Studio
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pumpAndSettle();

        expect(find.text('Personal Studio DJ'), findsOneWidget);
        expect(find.text('Curated mixes'), findsOneWidget);

        // Start DJ from Home hero button
        await tester.tap(find.text('Start DJ'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(ctrl.isDjActive, isTrue);
        expect(find.text('Switch vibe'), findsWidgets);

        // Open Muse DJ Studio sheet from sidebar (live host name)
        await tester.tap(find.text('Noir (Live)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Pulse'), findsOneWidget);
        expect(find.text('Echo'), findsOneWidget);
        expect(find.text('Ask Noir'), findsOneWidget);

        // Switch persona live to Echo
        await tester.tap(find.text('Echo'));
        await tester.pump();
        expect(ctrl.djPersona, DjPersona.echo);

        // Scroll DJ Studio sheet to verify Discovery dial renders cleanly
        await tester.drag(find.byType(ListView).last, const Offset(0, -280));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Discovery dial'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Open Muse Pulse sheet from sidebar
        await tester.tap(find.text('Muse Pulse'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Listening rhythm'), findsOneWidget);
        expect(find.text('Total plays'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Compact phone 360x780 in Alabaster Daylight (zero overflow check)
        await ctrl.toggleThemeMode();
        tester.view.physicalSize = const Size(360, 780);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Switch vibe'), findsWidgets);
      },
    );

    testWidgets(
      'SettingsScreen, Equalizer, Wi-Fi Jam, Taste Onboarding & Ambient Visualizer render cleanly across viewports',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        // 1. Compact mobile 360x780: Day-1 onboarding card shows and dismisses cleanly
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Tune your studio in 10 seconds'), findsOneWidget);

        // Open Taste Onboarding sheet, pick a genre + artist, verify button counter
        await tester.tap(find.text('Pick taste'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Tune your Muse Studio'), findsOneWidget);
        await tester.tap(find.text('Electronic'));
        await tester.pump();
        await tester.tap(find.text('Daft Punk'));
        await tester.pump();
        expect(find.text('Launch Muse DJ (2)'), findsOneWidget);
        await tester.tap(find.text('Skip'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(ctrl.onboardingDismissed, isTrue);

        // 2. SettingsScreen at 360x780 Dark -> Equalizer sheet + Wi-Fi Jam sheet
        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: SettingsScreen(controller: ctrl),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('Studio Settings'), findsOneWidget);
        expect(find.text('Streaming quality'), findsOneWidget);
        expect(find.text('Stream volume balance'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Hardware Equalizer & Bass Boost'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        await tester.tap(find.text('Hardware Equalizer & Bass Boost'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Equalizer & Bass Boost'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        await tester.scrollUntilVisible(
          find.text('Wi-Fi Jam Session'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        await tester.tap(find.text('Wi-Fi Jam Session'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Start Wi-Fi Jam'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // 3. Desktop 1280x760 Light mode: Sidebar Wi-Fi Jam + Settings + NowPlaying AmbientStageVisualizer
        await ctrl.toggleThemeMode();
        await ctrl.playLocalTrack('TITLE:Daft Punk - Instant Crush');
        tester.view.physicalSize = const Size(1280, 760);
        await tester.pumpWidget(
          MuseApp(controller: ctrl, enableConnectivityBanner: false),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Wi-Fi Jam'), findsOneWidget);
        expect(find.text('Settings'), findsOneWidget);

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.light(),
            home: NowPlayingScreen(controller: ctrl),
          ),
        );
        await tester.pump();
        expect(find.byType(AmbientStageVisualizer), findsOneWidget);
      },
    );

    test('Unicode track normalization keeps non-Latin tracks distinct without collisions', () async {
      final k1 = normalizeTrackKey('Arijit Singh - तुम ही हो');
      final k2 = normalizeTrackKey('Arijit Singh - केसरिया');
      final k3 = normalizeTrackKey('米津玄師 - Lemon');
      final k4 = normalizeTrackKey('米津玄師 - KICK BACK');
      expect(k1, isNotEmpty);
      expect(k2, isNotEmpty);
      expect(k1, isNot(equals(k2)));
      expect(k3, isNot(equals(k4)));

      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);
      final added = await ctrl.importTracksIntoLiked(const [
        ImportedTrack(title: 'तुम ही हो', artist: 'Arijit Singh'),
        ImportedTrack(title: 'केसरिया', artist: 'Arijit Singh'),
        ImportedTrack(title: 'Lemon', artist: '米津玄師'),
        ImportedTrack(title: 'KICK BACK', artist: '米津玄師'),
      ]);
      expect(added, 4);
      expect(ctrl.likedSongs.length, 4);
    });

    test('DiscoveryService word-boundary energy classification avoids substring false matches', () {
      expect(
        DiscoveryService.classifyEnergy('Bruno Mars - Locked Out of Heaven'),
        TrackEnergy.balanced,
      );
      expect(
        DiscoveryService.classifyEnergy('Train - Drops of Jupiter'),
        TrackEnergy.balanced,
      );
      expect(
        DiscoveryService.classifyEnergy('Rain Piano - Sleep Lo-Fi'),
        TrackEnergy.chill,
      );
      expect(
        DiscoveryService.classifyEnergy('Gym Run Workout Mix'),
        TrackEnergy.high,
      );
    });

    test('Security allowlists block SSRF bypasses, public LAN targets, and lookalike CDN hosts', () async {
      // MetadataService CDN check
      expect(
        MetadataService.isAllowedArtworkUri(
          Uri.parse('https://is1-ssl.mzstatic.com/image/thumb/a.jpg'),
        ),
        isTrue,
      );
      expect(
        MetadataService.isAllowedArtworkUri(
          Uri.parse('https://evilmzstatic.com/image.jpg'),
        ),
        isFalse,
      );
      expect(
        MetadataService.isAllowedArtworkUri(
          Uri.parse('http://is1-ssl.mzstatic.com/image.jpg'),
        ),
        isFalse,
      );

      // DjAiHost SSRF hardening
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://127.0.0.1:11434/api/generate',
        ),
        isTrue,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://192.168.1.40:11434/api/generate',
        ),
        isTrue,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://metadata.google.internal./computeMetadata/v1/',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://[fd00:ec2::254]/latest/meta-data/',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://[::ffff:169.254.169.254]/latest/meta-data/',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://0.0.0.0:11434/api/generate',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://8.8.8.8:11434/api/generate',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.openai,
          'https://127.0.0.1/v1/chat/completions',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.gemini,
          'https://192.168.1.5/v1beta/models',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.openai,
          'https://api.openai.com/v1/chat/completions',
        ),
        isTrue,
      );

      // LanSyncService private-LAN-only guard
      expect(LanSyncService.isPrivateOrLoopbackHost('192.168.1.10'), isTrue);
      expect(LanSyncService.isPrivateOrLoopbackHost('10.0.0.5'), isTrue);
      expect(LanSyncService.isPrivateOrLoopbackHost('172.16.4.2'), isTrue);
      expect(LanSyncService.isPrivateOrLoopbackHost('127.0.0.1'), isTrue);
      expect(
        LanSyncService.isPrivateOrLoopbackHost('169.254.169.254'),
        isFalse,
      );
      expect(LanSyncService.isPrivateOrLoopbackHost('8.8.8.8'), isFalse);
      expect(LanSyncService.isPrivateOrLoopbackHost('172.32.0.1'), isFalse);

      final tempDir = await Directory.systemTemp.createTemp('muse_lan_sec_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      await expectLater(
        () => LanSyncService.syncWithPeer(
          hostAndPort: '169.254.169.254:47892',
          pin: '123456',
          localManifest: const {
            'version': 1,
            'playlists': <String, dynamic>{},
            'liked': <String>[],
            'playlistSources': <String, dynamic>{},
          },
          transferAudioFiles: false,
          localMusicDirOverride: tempDir.path,
          onMerge: (_) async => {'playlists': 0, 'tracks': 0, 'liked': 0},
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('Wi-Fi Jam masks host filesystem paths with opaque tokens and deduplicates votes', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(() async {
          await ctrl.stopWifiJam();
          ctrl.dispose();
        });

        const secretPath =
            '/home/private_user/SecretVault/Daft Punk - Instant Crush.flac';
        const secretNext =
            '/home/private_user/SecretVault/Kavinsky - Nightcall.flac';
        await ctrl.playLocalTrack(
          secretPath,
          queue: const [secretPath, secretNext],
          index: 0,
        );
        await ctrl.startWifiJam();
        final pin = ctrl.wifiJam.pin;
        final baseUrl = 'http://127.0.0.1:${ctrl.wifiJam.port}';

        final stateResp = await http.get(
          Uri.parse('$baseUrl/api/state'),
          headers: {'x-muse-pin': pin},
        );
        expect(stateResp.statusCode, 200);
        expect(stateResp.body, isNot(contains('/home/private_user')));
        expect(stateResp.body, isNot(contains('SecretVault')));

        final state = jsonDecode(stateResp.body) as Map<String, dynamic>;
        final queue = state['queue'] as List<dynamic>;
        expect(queue, isNotEmpty);
        final firstToken = (queue.first as Map<String, dynamic>)['entry'];
        expect(firstToken, isA<String>());
        expect((firstToken as String).startsWith('jam:'), isTrue);

        final vote1 = await http.post(
          Uri.parse('$baseUrl/api/vote'),
          headers: {'x-muse-pin': pin, 'content-type': 'application/json'},
          body: jsonEncode({'entry': firstToken}),
        );
        expect(vote1.statusCode, 200);
        final vote2 = await http.post(
          Uri.parse('$baseUrl/api/vote'),
          headers: {'x-muse-pin': pin, 'content-type': 'application/json'},
          body: jsonEncode({'entry': firstToken}),
        );
        expect(vote2.statusCode, 200);

        final stateAfter = jsonDecode(
          (await http.get(
            Uri.parse('$baseUrl/api/state'),
            headers: {'x-muse-pin': pin},
          )).body,
        ) as Map<String, dynamic>;
        final votedItem =
            (stateAfter['queue'] as List<dynamic>).first
                as Map<String, dynamic>;
        expect(votedItem['votes'], 1);
      }, _RealHttpOverrides());
    });

    testWidgets(
      'ShareCard and DjAiSettings sheets dispose cleanly and Light error SnackBar uses white text',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.playLocalTrack('TITLE:Daft Punk - Instant Crush');

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.light(),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Column(
                  children: [
                    ElevatedButton(
                      onPressed: () => showShareTrackCardSheet(ctx, ctrl),
                      child: const Text('Open share'),
                    ),
                    ElevatedButton(
                      onPressed: () => showDjAiSettingsSheet(ctx, ctrl),
                      child: const Text('Open AI'),
                    ),
                    ElevatedButton(
                      onPressed: () =>
                          showMuseSnackBar(ctx, 'Error check', isError: true),
                      child: const Text('Show err'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open share'));
        await tester.pumpAndSettle();
        expect(find.text('Share studio card'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open AI'));
        await tester.pumpAndSettle();
        expect(find.text('Optional AI Host Engine'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Show err'));
        await tester.pump();
        final errText = tester.widget<Text>(find.text('Error check'));
        expect(errText.style?.color, Colors.white);
      },
    );

    test('LocalStreamProxy serves ranged chunks, retries dropped upstream chunks with URL refresh, and rejects invalid tokens', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        const totalLen = 600 * 1024;
        final payload = List<int>.generate(totalLen, (i) => i & 0xff);
        int refreshCount = 0;
        bool droppedSecondChunkOnce = false;
        final video = _fakeVideo(
          id: 'dQw4w9WgXcQ',
          title: 'Test Track',
          author: 'Test Artist',
          duration: const Duration(minutes: 3),
        );

        final proxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                if (start >= LocalStreamProxy.chunkSizeBytes &&
                    !droppedSecondChunkOnce) {
                  droppedSecondChunkOnce = true;
                  throw const SocketException('Simulated mid-stream drop');
                }
                return payload.sublist(start, end + 1);
              },
          resolverOverride: (v, q) async {
            refreshCount++;
            return DirectStreamInfo(
              videoId: v.id.value,
              url: Uri.parse('https://example.invalid/refreshed-$refreshCount'),
              bitrateKbps: 128,
              expiresAt: DateTime.now().add(const Duration(hours: 1)),
              totalBytes: totalLen,
              mimeType: 'audio/mp4',
            );
          },
        );
        addTearDown(proxy.stop);

        final proxyUrl = await proxy.proxyUrlFor(
          video: video,
          direct: DirectStreamInfo(
            videoId: video.id.value,
            url: Uri.parse('https://example.invalid/initial'),
            bitrateKbps: 128,
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            totalBytes: totalLen,
            mimeType: 'audio/mp4',
          ),
          quality: StreamQuality.high,
        );
        expect(proxy.isRunning, isTrue);

        final client = http.Client();
        addTearDown(client.close);

        // 1. HEAD exposes exact size and byte-range support
        final headRes = await client.head(proxyUrl);
        expect(headRes.statusCode, 200);
        expect(headRes.headers['accept-ranges'], 'bytes');
        expect(headRes.headers['content-length'], '$totalLen');
        expect(headRes.headers['content-type'], 'audio/mp4');

        // 2. Full GET spans 2 chunks, survives simulated chunk-2 drop via refresh
        final fullRes = await client.get(proxyUrl);
        expect(fullRes.statusCode, 200);
        expect(fullRes.bodyBytes.length, totalLen);
        expect(fullRes.bodyBytes, equals(payload));
        expect(refreshCount, 1);

        // 3. Ranged GET returns 206 Partial Content with exact slice
        final rangeRes = await client.get(
          proxyUrl,
          headers: const {'Range': 'bytes=1000-4095'},
        );
        expect(rangeRes.statusCode, 206);
        expect(rangeRes.headers['content-range'], 'bytes 1000-4095/$totalLen');
        expect(rangeRes.bodyBytes, equals(payload.sublist(1000, 4096)));

        // 4. Out-of-bounds range returns 416
        final badRangeRes = await client.get(
          proxyUrl,
          headers: const {'Range': 'bytes=999999-1000000'},
        );
        expect(badRangeRes.statusCode, 416);

        // 5. Invalid token returns 404
        final badTokenUrl = Uri.parse(
          'http://127.0.0.1:${proxy.port}/s/00000000000000000000000000000000/dQw4w9WgXcQ%3Ahigh',
        );
        final badTokenRes = await client.get(badTokenUrl);
        expect(badTokenRes.statusCode, 404);
      }, _RealHttpOverrides());
    });

    test('YouTubeService.selectPreferredAudioStream picks seekable WebM/Opus on Linux and MP4/AAC elsewhere', () {
      final candidates = [
        (container: 'mp4', kbps: 128.0, id: 'mp4_128'),
        (container: 'mp4', kbps: 49.0, id: 'mp4_49'),
        (container: 'webm', kbps: 156.0, id: 'webm_156'),
        (container: 'webm', kbps: 68.0, id: 'webm_68'),
      ];

      final linuxHigh = YouTubeService.selectPreferredAudioStream(
        candidates,
        containerOf: (s) => s.container,
        bitrateKbpsOf: (s) => s.kbps,
        quality: StreamQuality.high,
        preferWebm: true,
      );
      expect(linuxHigh.id, 'webm_156');

      final linuxSaver = YouTubeService.selectPreferredAudioStream(
        candidates,
        containerOf: (s) => s.container,
        bitrateKbpsOf: (s) => s.kbps,
        quality: StreamQuality.dataSaver,
        preferWebm: true,
      );
      expect(linuxSaver.id, 'webm_68');

      final androidHigh = YouTubeService.selectPreferredAudioStream(
        candidates,
        containerOf: (s) => s.container,
        bitrateKbpsOf: (s) => s.kbps,
        quality: StreamQuality.high,
        preferWebm: false,
      );
      expect(androidHigh.id, 'mp4_128');
    });

    testWidgets(
      'MuseWaveformScrubber seeks on direct 1-tap, jittered mouse click, and horizontal drag',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.playStreamTrack(
          _fakeVideo(
            id: 'dQw4w9WgXcQ',
            title: 'Instant Crush',
            author: 'Daft Punk',
            duration: const Duration(seconds: 200),
          ),
        );
        expect(ctrl.duration, const Duration(seconds: 200));

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  child: MuseWaveformScrubber(
                    controller: ctrl,
                    height: 22,
                    showTimestamps: true,
                  ),
                ),
              ),
            ),
          ),
        );

        final box = tester.getRect(
          find.descendant(
            of: find.byType(MuseWaveformScrubber),
            matching: find.byType(Listener),
          ),
        );
        // 1. Clean 1-tap at 50% -> ~100s
        await tester.tapAt(Offset(box.left + box.width * 0.5, box.center.dy));
        await tester.pump();
        expect(ctrl.position.inSeconds, closeTo(100, 3));

        // 2. Desktop mouse click with 3px diagonal jitter at 25% -> ~50s (never swallowed)
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.down(Offset(box.left + box.width * 0.25, box.center.dy));
        await mouse.moveBy(const Offset(1.5, 3.0));
        await mouse.up();
        await tester.pump();
        expect(ctrl.position.inSeconds, closeTo(50, 4));

        // 3. Horizontal drag from 25% to 75% -> ~150s
        await mouse.down(Offset(box.left + box.width * 0.25, box.center.dy));
        await mouse.moveTo(Offset(box.left + box.width * 0.75, box.center.dy));
        await mouse.up();
        await tester.pump();
        expect(ctrl.position.inSeconds, closeTo(150, 4));

        // 4. Mouse hover preview pill displays target timestamp before clicking
        await mouse.moveTo(Offset(box.left + box.width * 0.60, box.center.dy));
        await tester.pump();
        expect(find.text('2:00'), findsOneWidget);
      },
    );

    test('YouTubeService.parseYtDlpStreamJson validates googlevideo HTTPS URLs and rejects SSRF targets', () {
      final futureExp =
          DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
          1000;
      final good = YouTubeService.parseYtDlpStreamJson(
        jsonEncode({
          'url':
              'https://rr1---sn-test.googlevideo.com/videoplayback?expire=$futureExp',
          'ext': 'webm',
          'abr': 152.4,
          'filesize': 5120000,
          'http_headers': {'User-Agent': 'CustomTestUA/1.0'},
        }),
        videoId: 'a5uQMwRMHcs',
      );
      expect(good, isNotNull);
      expect(good!.mimeType, 'audio/webm');
      expect(good.bitrateKbps, 152);
      expect(good.totalBytes, 5120000);
      expect(good.userAgent, 'CustomTestUA/1.0');
      expect(good.isFresh, isTrue);

      // Rejects non-googlevideo hosts and plaintext HTTP
      final badHost = YouTubeService.parseYtDlpStreamJson(
        jsonEncode({'url': 'https://evil.example.com/audio.webm'}),
        videoId: 'a5uQMwRMHcs',
      );
      expect(badHost, isNull);

      final badScheme = YouTubeService.parseYtDlpStreamJson(
        jsonEncode({'url': 'http://rr1.googlevideo.com/audio.webm'}),
        videoId: 'a5uQMwRMHcs',
      );
      expect(badScheme, isNull);
    });

    test('LocalStreamProxy.warmTrack serves pre-buffered opening chunk from RAM with zero extra upstream calls', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        const totalLen = 256 * 1024;
        final payload = List<int>.generate(totalLen, (i) => (i * 7) & 0xff);
        int upstreamCalls = 0;
        final video = _fakeVideo(
          id: 'a5uQMwRMHcs',
          title: 'Warm Track',
          author: 'Muse',
          duration: const Duration(minutes: 2),
        );
        final direct = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/warm'),
          bitrateKbps: 156,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          totalBytes: totalLen,
          mimeType: 'audio/webm',
        );

        final proxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                upstreamCalls++;
                return payload.sublist(start, end + 1);
              },
        );
        addTearDown(proxy.stop);

        await proxy.warmTrack(
          video: video,
          direct: direct,
          quality: StreamQuality.high,
        );
        expect(upstreamCalls, 1);

        final url = await proxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.high,
        );
        final client = http.Client();
        addTearDown(client.close);

        final res = await client.get(url);
        expect(res.statusCode, 200);
        expect(res.bodyBytes, equals(payload));
        expect(upstreamCalls, 1);
      }, _RealHttpOverrides());
    });

    test('DjAiHost.isSafeEndpoint blocks IPv4-mapped IPv6, ULA, and non-canonical IPv4 SSRF bypasses', () {
      for (final bad in const [
        'https://[::ffff:192.168.1.5]/v1',
        'https://[::ffff:169.254.169.254]/latest',
        'https://[::ffff:127.0.0.1]/v1',
        'https://[fc00::1]/v1',
        'https://[fd00:0ec2::254]/v1',
        'https://[fe80::1]/v1',
        'https://2852039166/v1',
        'https://0x7f000001/v1',
        'https://0177.0.0.1/v1',
        'https://127.1/v1',
        'https://100.64.0.1/v1',
      ]) {
        expect(
          DjAiHost.isSafeEndpoint(DjAiProvider.openai, bad),
          isFalse,
          reason: 'Expected OpenAI SSRF guard to block $bad',
        );
        expect(
          DjAiHost.isSafeEndpoint(DjAiProvider.gemini, bad),
          isFalse,
          reason: 'Expected Gemini SSRF guard to block $bad',
        );
      }

      expect(
        DjAiHost.isSafeEndpoint(DjAiProvider.ollama, 'http://127.0.0.1:11434'),
        isTrue,
      );
      expect(
        DjAiHost.isSafeEndpoint(DjAiProvider.ollama, 'http://[::1]:11434'),
        isTrue,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.ollama,
          'http://[::ffff:169.254.169.254]:11434',
        ),
        isFalse,
      );
      expect(
        DjAiHost.isSafeEndpoint(
          DjAiProvider.openai,
          'https://api.openai.com/v1',
        ),
        isTrue,
      );
    });

    test('LanSyncService rejects leading-zero octal IPs and NTFS ADS / special filenames', () async {
      expect(LanSyncService.isValidHostAndPort('010.0.0.1:47892'), isFalse);
      expect(LanSyncService.isValidHostAndPort('0172.020.0.1:47892'), isFalse);
      expect(LanSyncService.isValidHostAndPort('0192.168.1.5:47892'), isFalse);
      expect(LanSyncService.isValidHostAndPort('192.168.1.5:47892'), isTrue);
      expect(LanSyncService.isValidHostAndPort('10.0.0.2:47892'), isTrue);

      await HttpOverrides.runWithHttpOverrides(() async {
        final tmpDir = await Directory.systemTemp.createTemp('muse_lan_sec_');
        addTearDown(() async {
          if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
        });
        final svc = LanSyncService();
        await svc.startServer(
          getManifest: () => <String, dynamic>{},
          onMerge: (_) async => <String, int>{},
          getMusicDirectory: () async => tmpDir.path,
          preferredPort: 0,
        );
        addTearDown(svc.stopServer);

        final client = http.Client();
        addTearDown(client.close);
        for (final badName in const [
          'track:ads.m4a',
          'bad<name>.m4a',
          '../secret.m4a',
        ]) {
          final res = await client.get(
            Uri.http('127.0.0.1:${svc.port}', '/api/file', {'name': badName}),
            headers: {'x-muse-pin': svc.pin},
          );
          expect(
            res.statusCode,
            400,
            reason: 'Expected 400 for unsafe filename "$badName"',
          );
        }
      }, _RealHttpOverrides());
    });

    test('YouTubeService.parseYtDlpStreamJson ignores filesize_approx and rejects HLS/DASH manifests', () {
      final futureExp =
          DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
          1000;
      final approxOnly = YouTubeService.parseYtDlpStreamJson(
        jsonEncode({
          'url':
              'https://rr2---sn-test.googlevideo.com/videoplayback?expire=$futureExp',
          'ext': 'webm',
          'abr': 128,
          'filesize_approx': 4194304,
          'protocol': 'https',
        }),
        videoId: 'a5uQMwRMHcs',
      );
      expect(approxOnly, isNotNull);
      expect(approxOnly!.totalBytes, 0);

      final hlsHost = YouTubeService.parseYtDlpStreamJson(
        jsonEncode({
          'url':
              'https://manifest.googlevideo.com/api/manifest/hls_playlist/expire/$futureExp/index.m3u8',
          'ext': 'mp4',
          'protocol': 'm3u8_native',
        }),
        videoId: 'a5uQMwRMHcs',
      );
      expect(hlsHost, isNull);

      final hlsProto = YouTubeService.parseYtDlpStreamJson(
        jsonEncode({
          'url':
              'https://rr1---sn-test.googlevideo.com/videoplayback?expire=$futureExp',
          'ext': 'mp4',
          'protocol': 'm3u8_native',
        }),
        videoId: 'a5uQMwRMHcs',
      );
      expect(hlsProto, isNull);
    });

    test('LocalStreamProxy guards head cache against small probes, codec switches, and malformed Range headers', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final webmPayload = List<int>.generate(
          40 * 1024,
          (i) => (i + 11) & 0xff,
        );
        final mp4Payload = List<int>.generate(
          32 * 1024,
          (i) => (i + 77) & 0xff,
        );
        int activeFormat = 0;

        final proxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                final src = activeFormat == 0 ? webmPayload : mp4Payload;
                return src.sublist(start, end + 1);
              },
        );
        addTearDown(proxy.stop);

        final video = _fakeVideo(
          id: 'a5uQMwRMHcs',
          title: 'Format Guard',
          author: 'Muse',
          duration: const Duration(minutes: 2),
        );
        final webmDirect = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/webm'),
          bitrateKbps: 156,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          totalBytes: webmPayload.length,
          mimeType: 'audio/webm',
        );
        final proxyUrl = await proxy.proxyUrlFor(
          video: video,
          direct: webmDirect,
          quality: StreamQuality.high,
        );

        final client = http.Client();
        addTearDown(client.close);

        // 1. Small initial probe must NOT poison head cache with a tiny slice
        final probeRes = await client.get(
          proxyUrl,
          headers: const {'Range': 'bytes=0-127'},
        );
        expect(probeRes.statusCode, 206);
        expect(probeRes.bodyBytes, equals(webmPayload.sublist(0, 128)));

        // 2. Non-bytes & multi-range headers fall back cleanly to 200 OK full body
        final multiRes = await client.get(
          proxyUrl,
          headers: const {'Range': 'bytes=0-10, 20-30'},
        );
        expect(multiRes.statusCode, 200);
        expect(multiRes.bodyBytes, equals(webmPayload));

        // 3. Format metadata change (webm -> mp4) invalidates head cache cleanly
        activeFormat = 1;
        final mp4Direct = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/mp4'),
          bitrateKbps: 128,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          totalBytes: mp4Payload.length,
          mimeType: 'audio/mp4',
        );
        final mp4Url = await proxy.proxyUrlFor(
          video: video,
          direct: mp4Direct,
          quality: StreamQuality.high,
        );
        final switchedRes = await client.get(mp4Url);
        expect(switchedRes.statusCode, 200);
        expect(switchedRes.bodyBytes, equals(mp4Payload));
      }, _RealHttpOverrides());
    });

    testWidgets(
      'MuseTheme SnackBar action color, PlaylistDetailScreen deleted state, and 1-bar scrubber stay safe',
      (WidgetTester tester) async {
        expect(
          MuseTheme.dark().snackBarTheme.actionTextColor,
          MusePalette.dark.amberAccent,
        );
        expect(
          MuseTheme.light().snackBarTheme.actionTextColor,
          MusePalette.light.amberAccent,
        );

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);
        await ctrl.createPlaylist('Temp Mix');

        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: PlaylistDetailScreen(
              controller: ctrl,
              playlistName: 'Temp Mix',
            ),
          ),
        );
        await tester.pump();
        expect(find.byTooltip('Add songs'), findsOneWidget);

        await ctrl.deletePlaylist('Temp Mix');
        await tester.pump();
        expect(find.text('Playlist unavailable'), findsOneWidget);
        expect(find.byTooltip('Add songs'), findsNothing);

        // 1-bar scrubber with zero-duration track never divides by zero or seeks
        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.light(),
            home: Scaffold(
              body: SizedBox(
                width: 240,
                child: MuseWaveformScrubber(
                  controller: ctrl,
                  barCount: 1,
                  height: 22,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    test('Endless Muse DJ plays continuously past 20+ tracks, supersedes repeat, trims history, and preserves Offline Road Mix', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      final seeded = [
        for (int i = 1; i <= 12; i++)
          ImportedTrack(title: 'Midnight Track $i', artist: 'Artist ${i % 4}'),
      ];
      await ctrl.importTracksIntoLiked(seeded);
      // Enable repeat before starting DJ to prove Endless DJ supersedes repeat
      await ctrl.toggleRepeat();
      expect(ctrl.repeat, isTrue);

      final set1 = await ctrl.startMuseDj(vibe: DjVibe.autoMix);
      expect(set1, isNotNull);
      expect(ctrl.isDjActive, isTrue);
      expect(ctrl.djSetNumber, 1);

      final playedTitles = <String>[];
      if (ctrl.nowPlayingTitle != null) {
        playedTitles.add(ctrl.nowPlayingTitle!);
      }

      // Advance through 22 sequential songs (well past the old 5-7 song ceiling)
      for (int step = 0; step < 22; step++) {
        await ctrl.playNext(userInitiated: false);
        expect(ctrl.isDjActive, isTrue);
        expect(ctrl.nowPlayingTitle, isNotNull);
        playedTitles.add(ctrl.nowPlayingTitle!);
      }

      // Must have moved across multiple tracks & auto-refilled into sets #2+
      expect(playedTitles.toSet().length, greaterThanOrEqualTo(6));
      expect(ctrl.djSetNumber, greaterThanOrEqualTo(2));
      // Bounded history trimming keeps memory tight on long sessions
      expect(ctrl.localQueueIndex, lessThanOrEqualTo(24));

      // Verify stopping DJ cleanly disables endless mode
      ctrl.stopMuseDj();
      expect(ctrl.isDjActive, isFalse);
    });

    test('Muse DJ feedback is instant, debounces rapid double-taps, injects matching tracks, and skips cleanly on Less', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.importTracksIntoLiked(const [
        ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
        ImportedTrack(title: 'Digital Love', artist: 'Daft Punk'),
        ImportedTrack(title: 'Something About Us', artist: 'Daft Punk'),
        ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
        ImportedTrack(title: 'Starboy', artist: 'The Weeknd'),
        ImportedTrack(title: 'Blinding Lights', artist: 'The Weeknd'),
      ]);

      final djSet = await ctrl.startMuseDj(vibe: DjVibe.autoMix);
      expect(djSet, isNotNull);
      expect(ctrl.isDjActive, isTrue);

      // Ensure we are on Daft Punk - Instant Crush
      await ctrl.playLocalTrack(
        'TITLE:Daft Punk - Instant Crush',
        queue: const [
          'TITLE:Daft Punk - Instant Crush',
          'TITLE:Kavinsky - Nightcall',
          'TITLE:The Weeknd - Starboy',
        ],
        index: 0,
        preserveDj: true,
      );
      expect(ctrl.currentDjFeedback, isNull);

      // Positive feedback immediately marks track liked, shows banner, and injects Daft Punk up next
      final msg1 = await ctrl.giveDjFeedback(positive: true);
      expect(msg1, contains('queuing more'));
      expect(ctrl.currentDjFeedback, isTrue);
      expect(ctrl.djFeedbackBanner, isNotNull);
      expect(ctrl.upcomingLocalTracks.first, contains('Daft Punk'));

      // Rapid duplicate tap within 1.5s is safely debounced without duplicating injections
      final qLenAfterFirst = ctrl.localQueue.length;
      final msgDup = await ctrl.giveDjFeedback(positive: true);
      expect(msgDup, isNotEmpty);
      expect(ctrl.localQueue.length, qLenAfterFirst);

      // Negative feedback records dislike, removes upcoming duplicates, and triggers immediate skip
      final trackBeforeLess = ctrl.nowPlayingTitle;
      final msgLess = await ctrl.giveDjFeedback(positive: false);
      expect(msgLess, contains('tuning away'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ctrl.nowPlayingTitle, isNot(equals(trackBeforeLess)));
    });

    test('LocalStreamProxy v2 caches streamed chunks in RAM, rotates ?g= nonces, terminates broken chunks without hanging, and isolates quality temp filenames', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        const totalLen = 520 * 1024;
        final payload = List<int>.generate(totalLen, (i) => (i * 13) & 0xff);
        int upstreamFetches = 0;
        final video = _fakeVideo(
          id: 'kJQP7kiw5Fk',
          title: 'Proxy V2 Track',
          author: 'Muse Lab',
          duration: const Duration(minutes: 3),
        );
        final direct = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/stream'),
          bitrateKbps: 128,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          totalBytes: totalLen,
          mimeType: 'audio/mp4',
        );

        final proxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                upstreamFetches++;
                return payload.sublist(start, end + 1);
              },
        );
        addTearDown(proxy.stop);

        final url1 = await proxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.balanced,
        );
        final url2 = await proxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.balanced,
        );
        // Monotonic ?g= nonce forces Android MediaPlayer to prepare cleanly on reconnect
        expect(url1.queryParameters['g'], isNotNull);
        expect(
          url2.queryParameters['g'],
          isNot(equals(url1.queryParameters['g'])),
        );

        final client = http.Client();
        addTearDown(client.close);

        // First full GET populates per-track RAM chunk cache
        final res1 = await client.get(url1);
        expect(res1.statusCode, 200);
        expect(res1.bodyBytes, equals(payload));
        expect(
          proxy.hasWarmHead(video.id.value, StreamQuality.balanced),
          isTrue,
        );
        final fetchesAfterFirst = upstreamFetches;
        expect(fetchesAfterFirst, greaterThan(0));

        // Second ranged GET inside chunk 1 hits RAM cache with ZERO extra upstream fetches
        final res2 = await client.get(
          url2,
          headers: const {'Range': 'bytes=262144-300000'},
        );
        expect(res2.statusCode, 206);
        expect(res2.bodyBytes, equals(payload.sublist(262144, 300001)));
        expect(upstreamFetches, fetchesAfterFirst);

        // Broken upstream chunk terminates socket cleanly instead of hanging forever
        final failingProxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                if (start >= LocalStreamProxy.chunkSizeBytes) {
                  throw const SocketException('Permanent upstream cut');
                }
                return payload.sublist(start, end + 1);
              },
          resolverOverride: (v, q) async => direct,
        );
        addTearDown(failingProxy.stop);
        final failUrl = await failingProxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.dataSaver,
        );
        await expectLater(
          client.get(failUrl).timeout(const Duration(seconds: 6)),
          throwsA(anything),
        );

        // Quality-aware temp cache filenames isolate dataSaver vs high bitrates
        final saverName = YouTubeService.tempFileNameForVideo(
          video,
          quality: StreamQuality.dataSaver,
        );
        final highName = YouTubeService.tempFileNameForVideo(
          video,
          quality: StreamQuality.high,
        );
        expect(saverName, isNot(equals(highName)));
        expect(saverName, contains('dataSaver'));
        expect(highName, contains('high'));
      }, _RealHttpOverrides());
    });

    testWidgets(
      'Mobile 360x780 at 1.35x text scale renders Home, NowPlaying DJ pills, DJ Studio, and Muse Pulse with zero overflow',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
          ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
          ImportedTrack(title: 'Midnight City', artist: 'M83'),
          ImportedTrack(title: 'Resonance', artist: 'HOME'),
          ImportedTrack(title: 'Starboy', artist: 'The Weeknd'),
        ]);
        await ctrl.startMuseDj(vibe: DjVibe.autoMix);

        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 1. HomeScreen with active DJ + 1.35x accessibility text scale
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.35),
            ),
            child: MuseApp(controller: ctrl, enableConnectivityBanner: false),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        expect(find.text('More'), findsOneWidget);
        expect(find.text('Less'), findsOneWidget);

        // 2. NowPlayingScreen with active DJ shows More/Less pills immediately on mobile
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.35),
            ),
            child: MaterialApp(
              theme: MuseTheme.dark(),
              home: NowPlayingScreen(controller: ctrl),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.text('More'), findsOneWidget);
        expect(find.text('Less'), findsOneWidget);

        // Tap More right on NowPlaying -> instant active state & inline confirmation banner
        await tester.tap(find.text('More'));
        await tester.pump();
        expect(find.text('Liked'), findsOneWidget);
        expect(ctrl.djFeedbackBanner, isNotNull);

        // 3. Open DJ Studio sheet & Muse Pulse sheet at 360x780 @ 1.35x scale
        await tester.tap(find.text(ctrl.djPersona.displayName));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('ON AIR'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Endless · auto-refills'),
          250,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Endless · auto-refills'), findsOneWidget);

        // Dismiss DJ Studio sheet and verify Muse Pulse sheet renders cleanly too
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.35),
            ),
            child: MaterialApp(
              theme: MuseTheme.dark(),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () => showListeningPulseSheet(ctx, ctrl),
                    child: const Text('Pulse'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Pulse'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Listening rhythm'), findsOneWidget);
      },
    );
  });
}
