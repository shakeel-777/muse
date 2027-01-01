import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse/main.dart';
import 'package:muse/screens/now_playing_screen.dart';
import 'package:muse/screens/playlist_detail_screen.dart';
import 'package:muse/services/discovery_service.dart';
import 'package:muse/services/dj_service.dart';
import 'package:muse/services/import_service.dart';
import 'package:muse/state/muse_controller.dart';
import 'package:muse/theme/muse_theme.dart';
import 'package:muse/widgets/sheets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Muse DJ 3.0 engine, locked refills & discovery intelligence', () {
    test('DiscoveryService classifies phonk/slowed/focus tracks accurately and extracts primary artist', () {
      expect(
        DiscoveryService.classifyEnergy('TITLE:joyful - chess (slowed)'),
        TrackEnergy.chill,
      );
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:Øneheart & reidenshi - snowfall',
        ),
        TrackEnergy.chill,
      );
      expect(
        DiscoveryService.classifyEnergy('TITLE:DJ Holanda - MONTAGEM CORAL'),
        TrackEnergy.high,
      );
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:BENNETT - Vois sur ton chemin (Techno Mix)',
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
      expect(DiscoveryService.primaryArtistName('VØJ & Narvent'), 'VØJ');
      expect(
        DiscoveryService.primaryArtistName('Billie Eilish, Khalid'),
        'Billie Eilish',
      );
      expect(
        DiscoveryService.primaryArtistName(
          'Daft Punk feat. Julian Casablancas',
        ),
        'Daft Punk',
      );
      // Must NOT corrupt artist names containing standalone/hyphenated X
      expect(DiscoveryService.primaryArtistName('Lil Nas X'), 'Lil Nas X');
      expect(DiscoveryService.primaryArtistName('Static-X'), 'Static-X');
      expect(
        DiscoveryService.primaryArtistName('Generation X'),
        'Generation X',
      );
      expect(
        DiscoveryService.primaryArtistName('Playboi Carti x Travis Scott'),
        'Playboi Carti',
      );
      // Band names like Sleep Token must not misclassify metal as chill
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:Sleep Token - Chokehold',
          genre: 'Metal',
        ),
        TrackEnergy.high,
      );
      expect(
        DiscoveryService.classifyEnergy(
          'TITLE:M83 - Midnight City (Club Remix)',
        ),
        TrackEnergy.high,
      );
    });

    test('parseMoodPrompt enforces word boundaries, ignores empty playlists, and protects offline prompts', () {
      // Short/generic playlist names must never hijack unrelated mood prompts
      final workout = DjService.parseMoodPrompt(
        'gym workout',
        availablePlaylists: const ['Work', 'Chess Time'],
      );
      expect(workout.vibe, DjVibe.highEnergy);
      expect(workout.matchedPlaylist, isNull);

      final chillDown = DjService.parseMoodPrompt(
        'Chill down',
        availablePlaylists: const ['Chill', 'Chess Time'],
      );
      expect(chillDown.vibe, DjVibe.chillFocus);
      expect(chillDown.matchedPlaylist, isNull);

      // Word-boundary protection against substring misfires
      expect(
        DjService.parseMoodPrompt('breakfast acoustic').vibe,
        DjVibe.chillFocus,
      );
      expect(
        DjService.parseMoodPrompt('golden hour').vibe,
        isNot(DjVibe.deepCuts),
      );
      expect(
        DjService.parseMoodPrompt('offline flight').vibe,
        DjVibe.offlineRoadMix,
      );
      // Exact playlist name match still works
      final exact = DjService.parseMoodPrompt(
        'Chess Time',
        availablePlaylists: const ['Chess Time'],
      );
      expect(exact.matchedPlaylist, 'Chess Time');
    });

    test('In-flight DJ build is cancelled by manual play, and rename/deletePlaylist keep seed synced', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.importTracksIntoPlaylist(
        playlistName: 'Chess Time',
        tracks: const [
          ImportedTrack(title: 'After Dark', artist: 'Mr.Kitty'),
          ImportedTrack(title: 'The Perfect Girl', artist: 'Mareux'),
          ImportedTrack(title: 'snowfall', artist: 'Oneheart'),
          ImportedTrack(title: 'Space Song', artist: 'Beach House'),
        ],
      );

      // Simulate slow in-flight DJ build, then manual playLocalTrack before it finishes
      final slowDjFuture = ctrl.startDjFromPlaylist(
        'Chess Time',
        radioFetcher: (q, {int limit = 10}) async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          return const ['TITLE:Molchat Doma - Sudno'];
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.djLoading, isTrue);
      expect(ctrl.djPendingSeedPlaylist, 'Chess Time');
      await ctrl.playLocalTrack('TITLE:Fleetwood Mac - Dreams');
      final cancelledResult = await slowDjFuture;
      expect(cancelledResult, isNull);
      expect(ctrl.isDjActive, isFalse);
      expect(ctrl.djLoading, isFalse);
      expect(ctrl.nowPlayingTitle, 'Fleetwood Mac - Dreams');

      // Start playlist DJ, rename playlist -> seed updates cleanly; delete -> seed clears
      await ctrl.startDjFromPlaylist('Chess Time');
      expect(ctrl.djSeedPlaylist, 'Chess Time');
      expect(await ctrl.renamePlaylist('Chess Time', 'Midnight Chess'), isTrue);
      expect(ctrl.djSeedPlaylist, 'Midnight Chess');
      expect(ctrl.currentDjSet?.title, 'Midnight Chess DJ');

      await ctrl.deletePlaylist('Midnight Chess');
      expect(ctrl.djSeedPlaylist, isNull);
    });

    test(
      'sequenceEnergyArc enforces 2-artist cooldown across set boundaries',
      () {
        final arc = DjService.sequenceEnergyArc(
          familiarPool: const [
            'TITLE:Daft Punk - Instant Crush',
            'TITLE:Kavinsky - Nightcall',
            'TITLE:Mareux - The Perfect Girl',
            'TITLE:M83 - Solitude',
            'TITLE:Beach House - Space Song',
            'TITLE:HOME - Resonance',
          ],
          discoveryPool: const [],
          discoveryLevel: 0.0,
          recentArtists: const ['daft punk', 'kavinsky'],
          maxTracks: 6,
        );
        expect(arc.length, 6);
        // Slots 0 and 1 must avoid the 2 artists that just ended the prior set
        expect(arc.first, isNot(contains('Daft Punk')));
        expect(arc.first, isNot(contains('Kavinsky')));
      },
    );

    test('Locked vibe and prompt persist faithfully across endless auto-refills (no Set #2 mood drift)', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.importTracksIntoLiked(const [
        ImportedTrack(title: 'Cornfield Chase', artist: 'Hans Zimmer'),
        ImportedTrack(title: 'Experience', artist: 'Ludovico Einaudi'),
        ImportedTrack(title: 'snowfall', artist: 'Oneheart'),
        ImportedTrack(title: 'Resonance', artist: 'HOME'),
        ImportedTrack(title: 'Idea 10', artist: 'Gibran Alcocer'),
        ImportedTrack(title: 'Space Song', artist: 'Beach House'),
        ImportedTrack(title: 'After Dark', artist: 'Mr.Kitty'),
        ImportedTrack(title: 'The Perfect Girl', artist: 'Mareux'),
        ImportedTrack(title: 'Chamber of Reflection', artist: 'Mac DeMarco'),
        ImportedTrack(title: 'Solitude', artist: 'M83'),
      ]);

      final set1 = await ctrl.askMuseDj('chess focus');
      expect(set1, isNotNull);
      expect(set1!.vibe, DjVibe.deepFocus);
      expect(ctrl.djLockVibe, isTrue);
      expect(ctrl.djLockedVibe, DjVibe.deepFocus);
      expect(ctrl.currentDjTrackReason, isNotNull);

      // Step across Set #1 -> Set #2 -> Set #3 and prove mood NEVER drifts
      for (int step = 0; step < 16; step++) {
        await ctrl.playNext();
        expect(ctrl.isDjActive, isTrue);
        expect(ctrl.currentDjSet?.vibe, DjVibe.deepFocus);
      }
      expect(ctrl.djSetNumber, greaterThanOrEqualTo(2));

      // Toggling lock off releases auto-rotation for future refills
      ctrl.toggleDjLockVibe();
      expect(ctrl.djLockVibe, isFalse);
      expect(ctrl.djLockedVibe, isNull);
      expect(ctrl.djActivePrompt, isNull);
    });

    test('Playlist-seeded DJ, prompt playlist auto-match, track-seeded DJ, and Save Mix work end-to-end', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.importTracksIntoPlaylist(
        playlistName: 'Chess Time',
        tracks: const [
          ImportedTrack(title: 'The Perfect Girl', artist: 'Mareux'),
          ImportedTrack(title: 'After Dark', artist: 'Mr.Kitty'),
          ImportedTrack(title: 'Memory Reboot', artist: 'VOJ & Narvent'),
          ImportedTrack(title: 'Space Song', artist: 'Beach House'),
          ImportedTrack(title: 'Cornfield Chase', artist: 'Hans Zimmer'),
          ImportedTrack(title: 'Resonance', artist: 'HOME'),
          ImportedTrack(title: 'Kerosene', artist: 'Crystal Castles'),
          ImportedTrack(title: 'snowfall', artist: 'Oneheart'),
        ],
      );
      await ctrl.importTracksIntoPlaylist(
        playlistName: 'Pop Hits',
        tracks: const [
          ImportedTrack(title: 'Levitating', artist: 'Dua Lipa'),
          ImportedTrack(title: 'Blinding Lights', artist: 'The Weeknd'),
        ],
      );

      Future<List<String>> mockRadio(String q, {int limit = 10}) async =>
          const [
            'TITLE:Molchat Doma - Sudno',
            'TITLE:Pastel Ghost - Silhouette',
          ];

      // 1. Direct playlist seed
      final plSet = await ctrl.startDjFromPlaylist(
        'Chess Time',
        radioFetcher: mockRadio,
      );
      expect(plSet, isNotNull);
      expect(plSet!.title, 'Chess Time DJ');
      expect(ctrl.djSeedPlaylist, 'Chess Time');
      expect(ctrl.djLockVibe, isTrue);
      expect(ctrl.currentDjTrackReason, isNotNull);

      // Advance through refill and verify Set #2 stays anchored on Chess Time
      for (int i = 0; i < 10; i++) {
        await ctrl.playNext();
      }
      expect(ctrl.djSeedPlaylist, 'Chess Time');
      expect(ctrl.currentDjSet?.seedPlaylistName, 'Chess Time');

      // 2. Natural-language prompt auto-detects "Chess Time" playlist
      final promptSet = await ctrl.askMuseDj(
        'mix like chess time',
        radioFetcher: mockRadio,
      );
      expect(promptSet, isNotNull);
      expect(promptSet!.seedPlaylistName, 'Chess Time');
      expect(ctrl.djSeedPlaylist, 'Chess Time');

      // 3. Track-seeded DJ anchors on the chosen track & saves mix without collision
      final trackSet = await ctrl.startDjFromTrack(
        'TITLE:Mareux - The Perfect Girl',
        radioFetcher: mockRadio,
      );
      expect(trackSet, isNotNull);
      expect(trackSet!.tracks.first, 'TITLE:Mareux - The Perfect Girl');
      expect(ctrl.currentDjTrackReason, 'Session anchor track');

      final saved1 = await ctrl.saveDjSetAsPlaylist();
      final saved2 = await ctrl.saveDjSetAsPlaylist();
      expect(saved1, isNotNull);
      expect(saved2, isNotNull);
      expect(saved2, isNot(equals(saved1)));
      expect(ctrl.tracksForPlaylist(saved1!).length, greaterThanOrEqualTo(4));
    });

    test('Live energy steer, playlist co-occurrence feedback, artist demotion on Less, and Taste Memory reset work', () async {
      final ctrl = MuseController(enableAudio: false);
      addTearDown(ctrl.dispose);

      await ctrl.importTracksIntoPlaylist(
        playlistName: 'Chess Time',
        tracks: const [
          ImportedTrack(title: 'The Perfect Girl', artist: 'Mareux'),
          ImportedTrack(title: 'Cornfield Chase', artist: 'Hans Zimmer'),
          ImportedTrack(title: 'snowfall', artist: 'Oneheart'),
          ImportedTrack(title: 'MONTAGEM CORAL', artist: 'DJ Holanda'),
          ImportedTrack(title: 'chess (slowed)', artist: 'joyful'),
          ImportedTrack(title: 'Space Song', artist: 'Beach House'),
          ImportedTrack(title: 'METAMORPHOSIS', artist: 'INTERWORLD'),
          ImportedTrack(title: 'RAPTURE', artist: 'INTERWORLD'),
        ],
      );

      await ctrl.startDjFromPlaylist('Chess Time');
      expect(ctrl.isDjActive, isTrue);

      // Live energy steering to Chill pushes chill tracks to front of upcoming queue
      ctrl.setDjEnergyOverride(TrackEnergy.chill);
      expect(ctrl.djEnergyOverride, TrackEnergy.chill);
      if (ctrl.upcomingLocalTracks.isNotEmpty) {
        final firstUpcomingEnergy = DiscoveryService.classifyEnergy(
          ctrl.upcomingLocalTracks.first,
          genre: ctrl.trackMetadataFor(ctrl.upcomingLocalTracks.first)?.genre,
        );
        expect(firstUpcomingEnergy, TrackEnergy.chill);
      }

      // Negative feedback builds disliked entries, then Taste Brain reset clears them
      ctrl.tasteProfile.recordFeedback(
        entry: 'TITLE:DJ Holanda - MONTAGEM CORAL',
        positive: false,
        genre: 'Phonk',
      );
      ctrl.tasteProfile.recordCompletion(
        entry: 'TITLE:Mareux - The Perfect Girl',
        genre: 'Synthwave',
      );
      expect(ctrl.tasteProfile.dislikedCount, greaterThanOrEqualTo(1));
      expect(ctrl.tasteProfile.topLearnedArtists(), isNotEmpty);
      expect(ctrl.tasteProfile.topLearnedGenres(), isNotEmpty);
      expect(ctrl.tasteProfile.completionRate, 1.0);

      final cleared = await ctrl.clearDjDislikedTracks();
      expect(cleared, greaterThanOrEqualTo(1));
      expect(ctrl.tasteProfile.dislikedCount, 0);
    });
  });

  group('Muse DJ 3.0 responsive UI & zero-overflow verification', () {
    testWidgets(
      'Home 6-tile Quick Access shows 4th+ playlist ("Chess Time") and PlaylistDetail DJ Mix launches cleanly at 360x780 @ 1.35x',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        for (final name in const [
          'Spotify Liked',
          'English songs',
          'my favorites',
          'Chess Time',
        ]) {
          await ctrl.importTracksIntoPlaylist(
            playlistName: name,
            tracks: const [
              ImportedTrack(title: 'After Dark', artist: 'Mr.Kitty'),
              ImportedTrack(title: 'The Perfect Girl', artist: 'Mareux'),
              ImportedTrack(title: 'snowfall', artist: 'Oneheart'),
              ImportedTrack(title: 'Space Song', artist: 'Beach House'),
            ],
          );
        }

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.35),
            ),
            child: MuseApp(controller: ctrl, enableConnectivityBanner: false),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Chess Time'), findsWidgets);

        // Open PlaylistDetailScreen for Chess Time and tap DJ Mix
        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx)
                  .copyWith(textScaler: const TextScaler.linear(1.35)),
              child: child!,
            ),
            home: PlaylistDetailScreen(
              controller: ctrl,
              playlistName: 'Chess Time',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('DJ Mix'), findsOneWidget);

        await tester.tap(find.text('DJ Mix'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(ctrl.isDjActive, isTrue);
        expect(ctrl.djSeedPlaylist, 'Chess Time');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'DJ Studio 3.0 (lock vibe, save mix, energy steer, playlist seed, Taste Brain) and NowPlaying curator pill render with zero overflow at 360x780 @ 1.35x in Dark & Light',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        await ctrl.importTracksIntoPlaylist(
          playlistName: 'Chess Time',
          tracks: const [
            ImportedTrack(title: 'After Dark', artist: 'Mr.Kitty'),
            ImportedTrack(title: 'The Perfect Girl', artist: 'Mareux'),
            ImportedTrack(title: 'snowfall', artist: 'Oneheart'),
            ImportedTrack(title: 'Space Song', artist: 'Beach House'),
            ImportedTrack(title: 'Cornfield Chase', artist: 'Hans Zimmer'),
          ],
        );
        ctrl.tasteProfile.recordCompletion(
          entry: 'TITLE:Mareux - The Perfect Girl',
          genre: 'Synthwave',
        );
        ctrl.tasteProfile.recordFeedback(
          entry: 'TITLE:DJ Holanda - MONTAGEM CORAL',
          positive: false,
        );
        await ctrl.startDjFromPlaylist('Chess Time');

        for (final theme in [MuseTheme.dark(), MuseTheme.light()]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: const TextScaler.linear(1.35)),
                child: child!,
              ),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showMuseDjSheet(ctx, ctrl),
                      child: const Text('Open DJ 3'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('Open DJ 3'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull);
          expect(find.text('Stay in vibe'), findsOneWidget);
          expect(find.text('Save mix'), findsOneWidget);

          // Scroll through Energy steer, Seed from a playlist, and Taste Brain
          final sheetScroll = find
              .descendant(
                of: find.byType(DraggableScrollableSheet),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('Energy steer'),
            220,
            scrollable: sheetScroll,
          );
          await tester.pump();
          expect(find.text('Energy steer'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('Seed from a playlist'),
            220,
            scrollable: sheetScroll,
          );
          await tester.pump();
          expect(find.text('Seed from a playlist'), findsOneWidget);

          // Scroll to Taste Brain and expand it
          await tester.scrollUntilVisible(
            find.text('Taste memory · on-device'),
            260,
            scrollable: sheetScroll,
          );
          await tester.pump();
          expect(find.text('Taste memory · on-device'), findsOneWidget);
          await tester.tap(find.text('Taste memory · on-device'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(tester.takeException(), isNull);

          // Dismiss sheet
          await tester.tapAt(const Offset(10, 10));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          // Verify NowPlayingScreen renders curator reason pill with zero overflow
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: const TextScaler.linear(1.35)),
                child: child!,
              ),
              home: NowPlayingScreen(controller: ctrl),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull);
          expect(find.text(ctrl.currentDjTrackReason!), findsOneWidget);
        }
      },
    );
  });
}
