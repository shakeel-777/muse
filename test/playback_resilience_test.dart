import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:muse/screens/now_playing_screen.dart';
import 'package:muse/screens/settings_screen.dart';
import 'package:muse/services/audio_handler.dart';
import 'package:muse/services/dj_service.dart';
import 'package:muse/services/import_service.dart';
import 'package:muse/services/stream_proxy_service.dart';
import 'package:muse/services/youtube_service.dart';
import 'package:muse/state/muse_controller.dart';
import 'package:muse/theme/muse_theme.dart';
import 'package:muse/widgets/desktop_player_dock.dart';
import 'package:muse/widgets/mini_player.dart';
import 'package:muse/widgets/tactile_widgets.dart';
import 'package:muse/widgets/waveform_scrubber.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

class _RealHttpOverrides extends HttpOverrides {}

Video _fakeVideo({
  required String id,
  required String title,
  required String author,
  Duration duration = const Duration(minutes: 3, seconds: 20),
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

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 4),
  Duration poll = const Duration(milliseconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(poll);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('LocalStreamProxy adaptive throughput, pre-buffering & resilience', () {
    test('adaptive throughput EMA and hysteresis effectiveQualityFor step down and recover cleanly', () {
      final proxy = LocalStreamProxy();
      addTearDown(proxy.stop);

      // Before any sample is recorded, effectiveQualityFor returns preferred.
      expect(proxy.estimatedThroughputKbps, 0.0);
      expect(proxy.effectiveQualityFor(StreamQuality.high), StreamQuality.high);
      expect(
        proxy.effectiveQualityFor(StreamQuality.balanced),
        StreamQuality.balanced,
      );
      expect(
        proxy.effectiveQualityFor(StreamQuality.dataSaver),
        StreamQuality.dataSaver,
      );

      // Simulate weak cellular link: 12.5 KB in 1000ms = 100 kbps.
      proxy.recordThroughputSample(12500, const Duration(seconds: 1));
      expect(proxy.estimatedThroughputKbps, closeTo(100.0, 2.0));
      expect(
        proxy.effectiveQualityFor(StreamQuality.high),
        StreamQuality.dataSaver,
      );
      expect(
        proxy.effectiveQualityFor(StreamQuality.balanced),
        StreamQuality.dataSaver,
      );

      // Slight bump to ~260 kbps stays in dataSaver due to 320 kbps recovery hysteresis.
      for (int i = 0; i < 4; i++) {
        proxy.recordThroughputSample(32500, const Duration(seconds: 1));
      }
      expect(proxy.estimatedThroughputKbps, lessThan(320.0));
      expect(
        proxy.effectiveQualityFor(StreamQuality.high),
        StreamQuality.dataSaver,
      );

      // Climb into balanced band (~450 kbps >= 320 kbps, < 560 kbps).
      for (int i = 0; i < 8; i++) {
        proxy.recordThroughputSample(56250, const Duration(seconds: 1));
      }
      expect(proxy.estimatedThroughputKbps, greaterThanOrEqualTo(320.0));
      expect(proxy.estimatedThroughputKbps, lessThan(560.0));
      expect(
        proxy.effectiveQualityFor(StreamQuality.high),
        StreamQuality.balanced,
      );
      // Never exceeds preferred ceiling.
      expect(
        proxy.effectiveQualityFor(StreamQuality.dataSaver),
        StreamQuality.dataSaver,
      );

      // Fast Wi-Fi recovery (~2000 kbps >= 560 kbps) restores high quality.
      for (int i = 0; i < 8; i++) {
        proxy.recordThroughputSample(250000, const Duration(seconds: 1));
      }
      expect(proxy.estimatedThroughputKbps, greaterThanOrEqualTo(560.0));
      expect(proxy.effectiveQualityFor(StreamQuality.high), StreamQuality.high);
      expect(
        proxy.effectiveQualityFor(StreamQuality.balanced),
        StreamQuality.balanced,
      );

      // Reset restores initial state.
      proxy.resetThroughputEstimator();
      expect(proxy.estimatedThroughputKbps, 0.0);
      expect(proxy.effectiveQualityFor(StreamQuality.high), StreamQuality.high);
    });

    test(
      'proactive background pre-buffering advances bufferProgressNotifier 0.0 -> 1.0 and serves RAM at 0 extra fetches',
      () => HttpOverrides.runWithHttpOverrides(() async {
        const chunkLen = LocalStreamProxy.chunkSizeBytes;
        const totalLen = chunkLen * 4;
        final payload = List<int>.generate(
          totalLen,
          (i) => (i * 19 + 3) & 0xff,
        );
        int upstreamCalls = 0;

        final video = _fakeVideo(
          id: 'bgPrebuf001',
          title: 'Prebuffer Track',
          author: 'Muse Lab',
        );
        final direct = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/prebuf'),
          bitrateKbps: 128,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          totalBytes: totalLen,
          mimeType: 'audio/mp4',
        );

        final proxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                upstreamCalls++;
                await Future<void>.delayed(const Duration(milliseconds: 20));
                return payload.sublist(start, end + 1);
              },
        );
        addTearDown(proxy.stop);

        final progressHistory = <double>[proxy.bufferProgressNotifier.value];
        void listener() =>
            progressHistory.add(proxy.bufferProgressNotifier.value);
        proxy.bufferProgressNotifier.addListener(listener);
        addTearDown(
          () => proxy.bufferProgressNotifier.removeListener(listener),
        );

        final proxyUrl = await proxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.balanced,
        );
        proxy.setActiveTrackKey(video.id.value, StreamQuality.balanced);

        await _waitUntil(() => proxy.bufferProgressNotifier.value >= 1.0);

        expect(progressHistory.first, 0.0);
        expect(progressHistory.last, 1.0);
        expect(progressHistory.length, greaterThanOrEqualTo(4));
        for (int i = 1; i < progressHistory.length; i++) {
          expect(
            progressHistory[i],
            greaterThanOrEqualTo(progressHistory[i - 1]),
          );
        }
        expect(
          proxy.bufferedFractionFor(video.id.value, StreamQuality.balanced),
          1.0,
        );
        expect(proxy.estimatedThroughputKbps, greaterThan(0.0));
        expect(upstreamCalls, 4);

        // Full GET hits 100% RAM cache with zero extra upstream calls.
        final client = http.Client();
        addTearDown(client.close);
        final res = await client.get(proxyUrl);
        expect(res.statusCode, 200);
        expect(res.bodyBytes, equals(payload));
        expect(upstreamCalls, 4);

        // cancelBackgroundPrebuffer preserves cached fraction; null track resets it.
        proxy.cancelBackgroundPrebuffer();
        expect(proxy.bufferProgressNotifier.value, 1.0);
        proxy.setActiveTrackKey(null, StreamQuality.balanced);
        expect(proxy.bufferProgressNotifier.value, 0.0);
        expect(proxy.activeClientCount, 0);
      }, _RealHttpOverrides()),
    );

    test(
      'warmTrack(headChunks: 2) pre-buffers chunks 0 and 1 and serves first 512 KB from RAM',
      () => HttpOverrides.runWithHttpOverrides(() async {
        const chunkLen = LocalStreamProxy.chunkSizeBytes;
        const totalLen = chunkLen * 3;
        final payload = List<int>.generate(totalLen, (i) => (i * 5 + 7) & 0xff);
        int upstreamCalls = 0;

        final video = _fakeVideo(
          id: 'warmHead002',
          title: 'Warm Head Two',
          author: 'Muse Lab',
        );
        final direct = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/warm2'),
          bitrateKbps: 160,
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
          headChunks: 2,
        );
        expect(upstreamCalls, 2);
        expect(proxy.hasWarmHead(video.id.value, StreamQuality.high), isTrue);
        expect(
          proxy.bufferedFractionFor(video.id.value, StreamQuality.high),
          closeTo(2 / 3, 0.01),
        );

        final url = await proxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.high,
        );
        final client = http.Client();
        addTearDown(client.close);

        // Reading across both warmed chunks hits RAM with 0 additional fetches.
        final headRes = await client.get(
          url,
          headers: {'Range': 'bytes=0-${(chunkLen * 2) - 1}'},
        );
        expect(headRes.statusCode, 206);
        expect(headRes.bodyBytes, equals(payload.sublist(0, chunkLen * 2)));
        expect(upstreamCalls, 2);
        expect(proxy.activeClientCount, 0);
      }, _RealHttpOverrides()),
    );

    test(
      'concurrent live GET with 3-chunk lookahead and background pre-buffer deduplicates upstream chunks',
      () => HttpOverrides.runWithHttpOverrides(() async {
        const chunkLen = LocalStreamProxy.chunkSizeBytes;
        const totalLen = chunkLen * 5;
        final payload = List<int>.generate(totalLen, (i) => (i * 29) & 0xff);
        final fetchCountsByChunk = <int, int>{};

        final video = _fakeVideo(
          id: 'dedupChunk3',
          title: 'Dedup Pipeline',
          author: 'Muse Lab',
        );
        final direct = DirectStreamInfo(
          videoId: video.id.value,
          url: Uri.parse('https://example.invalid/dedup'),
          bitrateKbps: 128,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          totalBytes: totalLen,
          mimeType: 'audio/mp4',
        );

        final proxy = LocalStreamProxy(
          chunkFetcherOverride:
              ({required Uri url, required int start, required int end}) async {
                final idx = start ~/ chunkLen;
                fetchCountsByChunk[idx] = (fetchCountsByChunk[idx] ?? 0) + 1;
                await Future<void>.delayed(const Duration(milliseconds: 25));
                return payload.sublist(start, end + 1);
              },
        );
        addTearDown(proxy.stop);

        final url = await proxy.proxyUrlFor(
          video: video,
          direct: direct,
          quality: StreamQuality.balanced,
        );
        proxy.setActiveTrackKey(video.id.value, StreamQuality.balanced);

        final client = http.Client();
        addTearDown(client.close);
        final res = await client.get(url);
        expect(res.statusCode, 200);
        expect(res.bodyBytes, equals(payload));

        await _waitUntil(() => proxy.bufferProgressNotifier.value >= 1.0);

        // Chunks 1..4 must never be fetched in duplicate by lookahead + background prebuffer.
        for (int c = 1; c < 5; c++) {
          expect(
            fetchCountsByChunk[c],
            1,
            reason: 'Chunk $c was fetched ${fetchCountsByChunk[c]} times',
          );
        }
        expect(proxy.activeClientCount, 0);
      }, _RealHttpOverrides()),
    );

    test(
      'real HTTP upstream recovers from 403/503/mismatched Content-Range and mid-chunk socket truncation with zero leaked HttpClients',
      () => HttpOverrides.runWithHttpOverrides(() async {
        const chunkLen = LocalStreamProxy.chunkSizeBytes;
        const totalLen = chunkLen * 2 + 4096;
        final payload = List<int>.generate(
          totalLen,
          (i) => (i * 31 + 17) & 0xff,
        );

        bool sent403Once = false;
        bool sent503Once = false;
        bool truncatedChunk1Once = false;
        bool sentBadContentRangeOnce = false;
        int refreshCount = 0;

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));

        upstream.listen((req) async {
          final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
          final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
          final start = match != null ? int.parse(match.group(1)!) : 0;
          final end = match != null ? int.parse(match.group(2)!) : totalLen - 1;

          // 1. First request to initial URL returns HTTP 403 -> triggers URL refresh.
          if (req.uri.path == '/initial' && !sent403Once) {
            sent403Once = true;
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }

          // 2. First attempt for chunk 1 returns HTTP 503 transient failure.
          if (start == chunkLen && !sent503Once) {
            sent503Once = true;
            req.response.statusCode = HttpStatus.serviceUnavailable;
            await req.response.close();
            return;
          }

          // 3. Second attempt for chunk 1 returns mismatched Content-Range -> must be rejected.
          if (start == chunkLen && !sentBadContentRangeOnce) {
            sentBadContentRangeOnce = true;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-${end - start}/$totalLen',
            );
            req.response.add(payload.sublist(0, end - start + 1));
            await req.response.close();
            return;
          }

          // 4. Third attempt for chunk 1 truncates mid-chunk after 80 KB -> proxy must resume at start + 80 KB.
          if (start == chunkLen && !truncatedChunk1Once) {
            truncatedChunk1Once = true;
            final cut = 80 * 1024;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$totalLen',
            );
            req.response.add(payload.sublist(start, start + cut));
            await req.response.flush();
            req.response.deadline = Duration.zero;
            await req.response.close().catchError((_) {});
            return;
          }

          final slice = payload.sublist(start, end + 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentLengthHeader,
            '${slice.length}',
          );
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/$totalLen',
          );
          req.response.add(slice);
          await req.response.close();
        });

        final video = _fakeVideo(
          id: 'flakyHttp04',
          title: 'Flaky Upstream',
          author: 'Muse Lab',
        );
        final proxy = LocalStreamProxy(
          resolverOverride: (v, q) async {
            refreshCount++;
            return DirectStreamInfo(
              videoId: v.id.value,
              url: Uri.parse(
                'http://127.0.0.1:${upstream.port}/refreshed-$refreshCount',
              ),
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
            url: Uri.parse('http://127.0.0.1:${upstream.port}/initial'),
            bitrateKbps: 128,
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            totalBytes: totalLen,
            mimeType: 'audio/mp4',
          ),
          quality: StreamQuality.balanced,
        );

        final client = http.Client();
        addTearDown(client.close);
        final res = await client
            .get(proxyUrl)
            .timeout(const Duration(seconds: 12));
        expect(res.statusCode, 200);
        expect(res.bodyBytes.length, totalLen);
        expect(res.bodyBytes, equals(payload));
        expect(sent403Once, isTrue);
        expect(sent503Once, isTrue);
        expect(sentBadContentRangeOnce, isTrue);
        expect(truncatedChunk1Once, isTrue);
        expect(refreshCount, greaterThanOrEqualTo(2));

        await _waitUntil(() => proxy.activeClientCount == 0);
        expect(proxy.activeClientCount, 0);
      }, _RealHttpOverrides()),
    );

    test(
      'concurrent seek and mid-stream socket abort storm leaks zero HttpClients and unblocks joined background fetches immediately',
      () => HttpOverrides.runWithHttpOverrides(() async {
        const chunkLen = LocalStreamProxy.chunkSizeBytes;
        const totalLen = chunkLen * 4;
        final payload = List<int>.generate(totalLen, (i) => (i * 11) & 0xff);
        final stalledGate = Completer<void>();

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() {
          if (!stalledGate.isCompleted) stalledGate.complete();
          return upstream.close(force: true);
        });

        upstream.listen((req) async {
          final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
          final match = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range);
          final start = match != null ? int.parse(match.group(1)!) : 0;
          final end = match != null ? int.parse(match.group(2)!) : totalLen - 1;

          if (req.uri.path == '/stalled') {
            await stalledGate.future.timeout(
              const Duration(seconds: 5),
              onTimeout: () {},
            );
            try {
              req.response.statusCode = HttpStatus.partialContent;
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-$end/$totalLen',
              );
              req.response.add(payload.sublist(start, end + 1));
              await req.response.close();
            } catch (_) {}
            return;
          }

          await Future<void>.delayed(const Duration(milliseconds: 35));
          try {
            final slice = payload.sublist(start, end + 1);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              '${slice.length}',
            );
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$totalLen',
            );
            req.response.add(slice);
            await req.response.close();
          } catch (_) {}
        });

        final proxy = LocalStreamProxy();
        addTearDown(proxy.stop);

        final v1 = _fakeVideo(
          id: 'stormTrack1',
          title: 'Storm One',
          author: 'Muse Lab',
        );
        final v2 = _fakeVideo(
          id: 'stormTrack2',
          title: 'Storm Two',
          author: 'Muse Lab',
        );

        final url1 = await proxy.proxyUrlFor(
          video: v1,
          direct: DirectStreamInfo(
            videoId: v1.id.value,
            url: Uri.parse('http://127.0.0.1:${upstream.port}/normal'),
            bitrateKbps: 128,
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            totalBytes: totalLen,
            mimeType: 'audio/mp4',
          ),
          quality: StreamQuality.balanced,
        );
        proxy.setActiveTrackKey(v1.id.value, StreamQuality.balanced);

        // Fire 6 abrupt mid-stream client cancellations at different seek offsets.
        final abortFutures = <Future<void>>[];
        for (int i = 0; i < 6; i++) {
          final offset = (i % 4) * chunkLen;
          abortFutures.add(() async {
            final c = HttpClient();
            try {
              final r = await c.getUrl(url1);
              r.headers.set(
                HttpHeaders.rangeHeader,
                'bytes=$offset-${totalLen - 1}',
              );
              final resp = await r.close();
              final sub = resp.listen((_) {});
              await Future<void>.delayed(const Duration(milliseconds: 25));
              await sub.cancel();
              c.close(force: true);
            } catch (_) {
              c.close(force: true);
            }
          }());
        }
        await Future.wait(abortFutures);

        // Verify aborting a GET against a stalled upstream unblocks fast (<1s).
        final url2 = await proxy.proxyUrlFor(
          video: v2,
          direct: DirectStreamInfo(
            videoId: v2.id.value,
            url: Uri.parse('http://127.0.0.1:${upstream.port}/stalled'),
            bitrateKbps: 128,
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            totalBytes: totalLen,
            mimeType: 'audio/mp4',
          ),
          quality: StreamQuality.balanced,
        );
        proxy.setActiveTrackKey(v2.id.value, StreamQuality.balanced);
        await Future<void>.delayed(const Duration(milliseconds: 160));

        final sw = Stopwatch()..start();
        final cancelClient = HttpClient();
        final stalledReq = await cancelClient.getUrl(url2);
        final respFuture = stalledReq.close();
        await Future<void>.delayed(const Duration(milliseconds: 40));
        cancelClient.close(force: true);
        try {
          await respFuture.timeout(const Duration(milliseconds: 600));
        } catch (_) {}
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(1200));

        // Switching active track away and stopping clears all active clients.
        proxy.setActiveTrackKey(null, StreamQuality.balanced);
        if (!stalledGate.isCompleted) stalledGate.complete();
        await _waitUntil(() => proxy.activeClientCount == 0);
        expect(proxy.activeClientCount, 0);

        proxy.clearCache();
        expect(proxy.bufferProgressNotifier.value, 0.0);
        expect(proxy.hasWarmHead(v1.id.value, StreamQuality.balanced), isFalse);
      }, _RealHttpOverrides()),
    );
  });

  group('YouTubeService hedged failover', () {
    test('raceWithHedge returns primary fast, launches fallbacks on stall or immediate error, and propagates when all fail', () async {
      // 1. Fast primary prevents fallbacks from launching.
      int fbCalls = 0;
      final fastRes = await YouTubeService.raceWithHedge<String>(
        primary: () async => 'primary-ok',
        fallbacks: [
          () async {
            fbCalls++;
            return 'fb-1';
          },
        ],
        hedgeDelay: const Duration(milliseconds: 200),
      );
      expect(fastRes, 'primary-ok');
      expect(fbCalls, 0);

      // 2. Stalled primary triggers hedged fallback after hedgeDelay.
      final stallCompleter = Completer<String>();
      final sw = Stopwatch()..start();
      final hedgedRes = await YouTubeService.raceWithHedge<String>(
        primary: () => stallCompleter.future,
        fallbacks: [
          () async {
            await Future<void>.delayed(const Duration(milliseconds: 15));
            return 'fallback-fast';
          },
        ],
        hedgeDelay: const Duration(milliseconds: 40),
      );
      sw.stop();
      expect(hedgedRes, 'fallback-fast');
      expect(sw.elapsedMilliseconds, lessThan(500));
      // Completing/failing primary late must not throw unhandled async errors.
      stallCompleter.completeError(Exception('late primary failure'));

      // 3. Immediate primary error launches fallbacks without waiting hedgeDelay.
      final errSw = Stopwatch()..start();
      final immediateFb = await YouTubeService.raceWithHedge<String>(
        primary: () async => throw StateError('primary failed'),
        fallbacks: [() async => 'recovered-fb'],
        hedgeDelay: const Duration(seconds: 5),
      );
      errSw.stop();
      expect(immediateFb, 'recovered-fb');
      expect(errSw.elapsedMilliseconds, lessThan(400));

      // 4. All failing propagates error cleanly.
      await expectLater(
        () => YouTubeService.raceWithHedge<String>(
          primary: () async => throw StateError('p-fail'),
          fallbacks: [
            () async => throw StateError('fb1-fail'),
            () async => throw StateError('fb2-fail'),
          ],
          hedgeDelay: const Duration(milliseconds: 20),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group(
    'MuseController resilience, telemetry, endless DJ marathon & concurrency',
    () {
      test('adaptiveQualityEnabled and prebufferNextEnabled persist cleanly across restarts', () async {
        final ctrl1 = MuseController(enableAudio: false);
        addTearDown(ctrl1.dispose);
        expect(ctrl1.adaptiveQualityEnabled, isTrue);
        expect(ctrl1.prebufferNextEnabled, isTrue);

        await ctrl1.toggleAdaptiveQuality();
        await ctrl1.togglePrebufferNext();
        expect(ctrl1.adaptiveQualityEnabled, isFalse);
        expect(ctrl1.prebufferNextEnabled, isFalse);

        final ctrl2 = MuseController(enableAudio: false);
        addTearDown(ctrl2.dispose);
        await ctrl2.init();
        expect(ctrl2.adaptiveQualityEnabled, isFalse);
        expect(ctrl2.prebufferNextEnabled, isFalse);

        await ctrl2.toggleAdaptiveQuality();
        await ctrl2.togglePrebufferNext();
        expect(ctrl2.adaptiveQualityEnabled, isTrue);
        expect(ctrl2.prebufferNextEnabled, isTrue);
      });

      test(
        'bufferedFractionNotifier, isNextTrackReady, and streamHealthLabel track local, stream, adaptive, and warm RAM states',
        () => HttpOverrides.runWithHttpOverrides(() async {
          addTearDown(LocalStreamProxy.instance.stop);

          final ctrl = MuseController(enableAudio: false);
          addTearDown(ctrl.dispose);

          // Idle state.
          expect(ctrl.bufferedFractionNotifier.value, 0.0);
          expect(ctrl.isNextTrackReady, isFalse);
          expect(ctrl.streamHealthLabel, isEmpty);

          // Local file queue -> 1.0 buffered, Offline · Local, next local file ready.
          await ctrl.playLocalTrack(
            '/tmp/Daft Punk - Instant Crush.m4a',
            queue: const [
              '/tmp/Daft Punk - Instant Crush.m4a',
              '/tmp/Kavinsky - Nightcall.m4a',
            ],
            index: 0,
          );
          expect(ctrl.bufferedFractionNotifier.value, 1.0);
          expect(ctrl.isNextTrackReady, isTrue);
          expect(ctrl.streamHealthLabel, 'Offline · Local');
          expect(ctrl.streamHealthLabel, isNot(contains('\u2014')));

          // Unwarmed TITLE next track is not ready yet.
          await ctrl.playLocalTrack(
            '/tmp/Daft Punk - Instant Crush.m4a',
            queue: const [
              '/tmp/Daft Punk - Instant Crush.m4a',
              'TITLE:The Weeknd - Starboy',
            ],
            index: 0,
          );
          expect(ctrl.isNextTrackReady, isFalse);

          // Warm next stream video via real loopback upstream into LocalStreamProxy.instance.
          final payload = List<int>.generate(64 * 1024, (i) => i & 0xff);
          final upstream = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          addTearDown(() => upstream.close(force: true));
          upstream.listen((req) async {
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentLengthHeader,
              '${payload.length}',
            );
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-${payload.length - 1}/${payload.length}',
            );
            req.response.add(payload);
            await req.response.close();
          });

          final v1 = _fakeVideo(
            id: 'streamNow01',
            title: 'Now Track',
            author: 'Artist A',
          );
          final v2 = _fakeVideo(
            id: 'streamNxt02',
            title: 'Next Warm Track',
            author: 'Artist B',
          );

          await ctrl.playStreamTrack(v1, queue: [v1, v2], index: 0);
          expect(ctrl.isNextTrackReady, isFalse);
          expect(ctrl.streamHealthLabel, 'Stream · 128k');

          await LocalStreamProxy.instance.warmTrack(
            video: v2,
            direct: DirectStreamInfo(
              videoId: v2.id.value,
              url: Uri.parse('http://127.0.0.1:${upstream.port}/v2'),
              bitrateKbps: 128,
              expiresAt: DateTime.now().add(const Duration(hours: 1)),
              totalBytes: payload.length,
              mimeType: 'audio/mp4',
            ),
            quality: StreamQuality.balanced,
          );
          expect(ctrl.isNextTrackReady, isTrue);

          // Sustained slow throughput causes Auto Saver label when adaptiveQualityEnabled is true.
          LocalStreamProxy.instance.resetThroughputEstimator();
          for (int i = 0; i < 3; i++) {
            LocalStreamProxy.instance.recordThroughputSample(
              10000,
              const Duration(seconds: 1),
            );
          }
          await ctrl.playStreamTrack(v1, queue: [v1, v2], index: 0);
          expect(ctrl.streamHealthLabel, 'Auto Saver · 64k');
          expect(ctrl.streamHealthLabel, isNot(contains('\u2014')));

          // Disabling adaptive quality honors preferred quality again.
          await ctrl.toggleAdaptiveQuality();
          await ctrl.setStreamQuality(StreamQuality.high);
          await ctrl.playStreamTrack(v1, queue: [v1, v2], index: 0);
          expect(ctrl.streamHealthLabel, 'Stream · 160k');

          // Deleting active local file resets telemetry cleanly.
          final tmpDir = await Directory.systemTemp.createTemp('muse_tel_');
          addTearDown(() async {
            if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
          });
          final songFile = File('${tmpDir.path}/Muse - Ephemeral.m4a');
          await songFile.writeAsBytes([1, 2, 3, 4]);
          await ctrl.playLocalTrack(songFile.path);
          expect(ctrl.bufferedFractionNotifier.value, 1.0);
          await ctrl.deleteSong(songFile);
          expect(ctrl.hasTrack, isFalse);
          expect(ctrl.bufferedFractionNotifier.value, 0.0);
          expect(ctrl.streamHealthLabel, isEmpty);
        }, _RealHttpOverrides()),
      );

      test('30-track endless Muse DJ marathon never stalls, supersedes repeat on Next & Prev, and keeps queue bounded', () async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        await ctrl.importTracksIntoLiked([
          for (int i = 1; i <= 16; i++)
            ImportedTrack(
              title: 'Studio Session $i',
              artist: 'Producer ${i % 5}',
            ),
        ]);
        await ctrl.toggleRepeat();
        expect(ctrl.repeat, isTrue);

        Future<List<String>> mockRadio(String query, {int limit = 10}) async =>
            [
              for (int i = 1; i <= 6; i++)
                'TITLE:Discovery Act $i - Horizon Mix $i',
            ];

        final firstSet = await ctrl.startMuseDj(
          vibe: DjVibe.autoMix,
          radioFetcher: mockRadio,
        );
        expect(firstSet, isNotNull);
        expect(ctrl.isDjActive, isTrue);

        final visited = <String>[];
        if (ctrl.nowPlayingTitle != null) visited.add(ctrl.nowPlayingTitle!);

        for (int step = 0; step < 32; step++) {
          await ctrl.playNext(userInitiated: false);
          expect(ctrl.isDjActive, isTrue, reason: 'DJ exited at step $step');
          expect(ctrl.nowPlayingTitle, isNotNull);
          expect(ctrl.playbackError, isNull);
          visited.add(ctrl.nowPlayingTitle!);
        }

        expect(visited.toSet().length, greaterThanOrEqualTo(8));
        expect(ctrl.djSetNumber, greaterThanOrEqualTo(2));
        expect(ctrl.localQueueIndex, lessThanOrEqualTo(28));

        // Prev in active DJ also steps backward cleanly despite repeat == true.
        final beforePrev = ctrl.nowPlayingTitle;
        ctrl.positionNotifier.value = Duration.zero;
        await ctrl.playPrev();
        expect(ctrl.isDjActive, isTrue);
        expect(ctrl.nowPlayingTitle, isNot(equals(beforePrev)));

        ctrl.stopMuseDj();
        expect(ctrl.isDjActive, isFalse);
      });

      test('rapid Next/Prev/Seek/Pause/Shuffle concurrency storm preserves consistent state and safe AudioHandler lifecycle', () async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        final handler = MyAudioHandler(ctrl);
        ctrl.audioHandler = handler;

        final queue = [
          for (int i = 1; i <= 10; i++)
            i.isEven
                ? '/tmp/Artist $i - Local Cut $i.m4a'
                : 'TITLE:Artist $i - Stream Cut $i',
        ];
        await ctrl.playLocalTrack(queue.first, queue: queue, index: 0);

        final ops = <Future<void>>[];
        for (int i = 0; i < 60; i++) {
          switch (i % 6) {
            case 0:
              ops.add(ctrl.playNext());
              break;
            case 1:
              ops.add(ctrl.seek(Duration(seconds: (i * 7) % 180)));
              break;
            case 2:
              ops.add(ctrl.playPrev());
              break;
            case 3:
              ops.add(ctrl.pausePlayback());
              break;
            case 4:
              ops.add(ctrl.toggleShuffle());
              break;
            case 5:
              ops.add(ctrl.toggleAdaptiveQuality());
              break;
          }
        }
        await Future.wait(ops);

        // Verify post-storm invariants.
        expect(ctrl.hasTrack, isTrue);
        expect(ctrl.isBuffering, isFalse);
        expect(ctrl.localQueueIndex, inInclusiveRange(0, queue.length - 1));
        expect(ctrl.position, greaterThanOrEqualTo(Duration.zero));

        // AudioHandler methods stay safe under headless/no-audio and end-of-track transitions.
        handler.rebindPlayer();
        handler.syncState();
        handler.syncBufferedPosition();
        handler.clearPlayback();
        expect(handler.mediaItem.value, isNull);

        // Sleep end-of-track and clearStreamCache execute cleanly.
        ctrl.setSleepEndOfTrack(true);
        expect(ctrl.sleepEndOfTrack, isTrue);
        ctrl.setSleepEndOfTrack(false);
        expect(await ctrl.clearStreamCache(), 0);
      });
    },
  );

  group('UI 3-layer waveform, resilience toggles & responsive overflow matrix', () {
    testWidgets(
      'MuseWaveformScrubber repaints 3-layer buffer cleanly without rebuilding parent widget',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        await ctrl.playStreamTrack(
          _fakeVideo(
            id: 'waveTest001',
            title: 'Waveform Precision',
            author: 'Muse Studio',
            duration: const Duration(seconds: 240),
          ),
        );

        int parentBuilds = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.dark(),
            home: Scaffold(
              body: Builder(
                builder: (_) {
                  parentBuilds++;
                  return Center(
                    child: SizedBox(
                      width: 300,
                      child: MuseWaveformScrubber(
                        controller: ctrl,
                        height: 36,
                        showTimestamps: true,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        expect(parentBuilds, 1);

        // Drive live position and buffer fraction updates across 0.0 -> 1.0.
        for (final step in const [0.15, 0.45, 0.80, 1.0]) {
          ctrl.bufferedFractionNotifier.value = step;
          ctrl.positionNotifier.value = Duration(seconds: (step * 120).round());
          await tester.pump();
        }
        expect(parentBuilds, 1);
        expect(tester.takeException(), isNull);

        // Activate A-B loop at tight 360px @ 1.35x width -> zero overflow.
        ctrl.positionNotifier.value = const Duration(seconds: 30);
        ctrl.toggleABLoop();
        ctrl.positionNotifier.value = const Duration(seconds: 150);
        ctrl.toggleABLoop();

        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.35),
            ),
            child: MaterialApp(
              theme: MuseTheme.light(),
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(16),
                  child: MuseWaveformScrubber(
                    controller: ctrl,
                    height: 32,
                    showTimestamps: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Loop'), findsOneWidget);
      },
    );

    testWidgets(
      'SettingsScreen renders and persists Adaptive stream resilience and Pre-buffer next track toggles at 360x780 @ 1.35x in Dark & Light',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        for (final theme in [MuseTheme.dark(), MuseTheme.light()]) {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 780),
                textScaler: TextScaler.linear(1.35),
              ),
              child: MaterialApp(
                theme: theme,
                home: SettingsScreen(controller: ctrl),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(tester.takeException(), isNull);
          expect(find.text('Adaptive stream resilience'), findsOneWidget);
          expect(find.text('Pre-buffer next track'), findsOneWidget);
        }

        // Toggle both switches off via UI and verify controller + persistence.
        await tester.tap(find.text('Adaptive stream resilience'));
        await tester.pump();
        await tester.tap(find.text('Pre-buffer next track'));
        await tester.pump();
        expect(ctrl.adaptiveQualityEnabled, isFalse);
        expect(ctrl.prebufferNextEnabled, isFalse);
        expect(tester.takeException(), isNull);

        final restored = MuseController(enableAudio: false);
        addTearDown(restored.dispose);
        await restored.init();
        expect(restored.adaptiveQualityEnabled, isFalse);
        expect(restored.prebufferNextEnabled, isFalse);
      },
    );

    testWidgets(
      'NowPlayingScreen, MiniPlayer & DesktopPlayerDock render cleanly with zero overflow at 360x780 @ 1.35x AND 1280x760 in Dark & Light modes',
      (WidgetTester tester) async {
        final ctrl = MuseController(enableAudio: false);
        addTearDown(ctrl.dispose);

        await ctrl.importTracksIntoLiked(const [
          ImportedTrack(
            title: 'Extremely Long Symphonic Studio Cut (Deluxe Remaster)',
            artist: 'The Very Long Electronic Orchestra Featuring Guests',
          ),
          ImportedTrack(title: 'Instant Crush', artist: 'Daft Punk'),
          ImportedTrack(title: 'Nightcall', artist: 'Kavinsky'),
        ]);
        await ctrl.startMuseDj(vibe: DjVibe.autoMix);
        await ctrl.playLocalTrack(
          '/tmp/The Very Long Electronic Orchestra - Extremely Long Symphonic Studio Cut.m4a',
          queue: const [
            '/tmp/The Very Long Electronic Orchestra - Extremely Long Symphonic Studio Cut.m4a',
            '/tmp/Daft Punk - Instant Crush.m4a',
          ],
          index: 0,
          preserveDj: true,
        );
        ctrl.bufferedFractionNotifier.value = 0.72;
        ctrl.positionNotifier.value = const Duration(seconds: 48);

        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.devicePixelRatio = 1.0;

        // 1. Mobile 360x780 @ 1.35x text scale in Dark & Light: MiniPlayer + NowPlayingScreen.
        tester.view.physicalSize = const Size(360, 780);
        for (final theme in [MuseTheme.dark(), MuseTheme.light()]) {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 780),
                textScaler: TextScaler.linear(1.35),
              ),
              child: MaterialApp(
                theme: theme,
                home: Scaffold(
                  bottomNavigationBar: MiniPlayer(controller: ctrl),
                  body: const SizedBox.expand(),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(tester.takeException(), isNull);
          expect(find.byType(MiniPlayer), findsOneWidget);

          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 780),
                textScaler: TextScaler.linear(1.35),
              ),
              child: MaterialApp(
                theme: theme,
                home: NowPlayingScreen(controller: ctrl),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          expect(find.byType(StudioSignalBadge), findsOneWidget);
          expect(find.byType(MuseWaveformScrubber), findsOneWidget);
        }

        // 2. Desktop 1280x760 in Dark & Light: DesktopPlayerDock + NowPlayingScreen.
        tester.view.physicalSize = const Size(1280, 760);
        for (final theme in [MuseTheme.dark(), MuseTheme.light()]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: const SizedBox.expand(),
                bottomNavigationBar: DesktopPlayerDock(controller: ctrl),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(tester.takeException(), isNull);
          expect(find.byType(DesktopPlayerDock), findsOneWidget);
          expect(find.byType(StudioSignalBadge), findsOneWidget);

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: NowPlayingScreen(controller: ctrl),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(tester.takeException(), isNull);
          expect(find.byType(StudioSignalBadge), findsOneWidget);
          expect(find.byType(MuseWaveformScrubber), findsOneWidget);
        }

        // 3. Narrow tablet dock 768x1024 in Light mode -> zero overflow on compact StudioSignalBadge.
        tester.view.physicalSize = const Size(768, 1024);
        await tester.pumpWidget(
          MaterialApp(
            theme: MuseTheme.light(),
            home: Scaffold(
              body: const SizedBox.expand(),
              bottomNavigationBar: DesktopPlayerDock(controller: ctrl),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(StudioSignalBadge), findsOneWidget);
      },
    );
  });
}
