import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audioplayers/audioplayers.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';

class MyAudioHandler extends BaseAudioHandler with SeekHandler {
  final MuseController controller;
  StreamSubscription<PlayerState>? _stateSub;
  DateTime _lastPosSync = DateTime.fromMillisecondsSinceEpoch(0);

  MyAudioHandler(this.controller) {
    _stateSub = controller.player.onPlayerStateChanged.listen((state) {
      final playing = state == PlayerState.playing;
      playbackState.add(
        playbackState.value.copyWith(
          playing: playing,
          updatePosition: controller.position,
          speed: controller.playbackRate,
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
        ),
      );
    });
  }

  void syncPosition(Duration pos, {bool force = false}) {
    final now = DateTime.now();
    if (!force && now.difference(_lastPosSync).inMilliseconds < 1500) return;
    _lastPosSync = now;
    playbackState.add(
      playbackState.value.copyWith(
        updatePosition: pos,
        speed: controller.playbackRate,
      ),
    );
  }

  void clearPlayback() {
    mediaItem.add(null);
    playbackState.add(
      playbackState.value.copyWith(
        playing: false,
        updatePosition: Duration.zero,
        processingState: AudioProcessingState.idle,
      ),
    );
  }

  void updateItem(MediaItem item) {
    mediaItem.add(item);
  }

  void disposeSubscriptions() {
    _stateSub?.cancel();
    _stateSub = null;
  }

  @override
  Future<void> play() => controller.playOrResume();

  @override
  Future<void> pause() => controller.pausePlayback();

  @override
  Future<void> stop() async {
    await controller.pausePlayback();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) => controller.seek(position);

  @override
  Future<void> skipToNext() => controller.playNext();

  @override
  Future<void> skipToPrevious() => controller.playPrev();

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    if (query.isEmpty) return;

    mediaItem.add(
      MediaItem(id: 'search', title: 'Searching for $query...', album: 'Muse'),
    );

    try {
      final v = await YouTubeService.findBestTrack(query);
      if (v == null) {
        clearPlayback();
        return;
      }
      final musicDir = await getMusicDir();
      final clean = sanitizeSongTitle(v.title, v.id.value);
      var path = '$musicDir${Platform.pathSeparator}$clean.m4a';
      final file = File(path);

      if (!file.existsSync() || file.lengthSync() == 0) {
        mediaItem.add(
          MediaItem(id: 'dl', title: 'Downloading $query...', album: 'Muse'),
        );
        final res = await controller.downloadVideo(v);
        if (res.startsWith('ERROR:')) {
          mediaItem.add(
            const MediaItem(id: 'err', title: 'Download failed', album: 'Muse'),
          );
          return;
        }
        path = res;
      }

      await controller.playLocalTrack(path, queue: [path], index: 0);
    } catch (_) {
      mediaItem.add(
        const MediaItem(id: 'err', title: 'Search failed', album: 'Muse'),
      );
    }
  }
}
