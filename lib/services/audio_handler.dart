import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audioplayers/audioplayers.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';

class MyAudioHandler extends BaseAudioHandler with SeekHandler {
  final MuseController controller;
  StreamSubscription<PlayerState>? _stateSub;
  DateTime _lastPosSync = DateTime.fromMillisecondsSinceEpoch(0);

  MyAudioHandler(this.controller) {
    rebindPlayer();
  }

  /// Subscribes to the currently active primary [AudioPlayer] (called at startup
  /// and after a zero-glitch A/B crossfade deck swap).
  void rebindPlayer() {
    _stateSub?.cancel();
    _stateSub = controller.player.onPlayerStateChanged.listen(_emitState);
  }

  /// Forces an immediate notification/MediaSession state refresh after async
  /// controller transitions (buffer end, deck swap, recovery completion).
  void syncState() {
    _emitState(controller.player.state);
  }

  /// Updates the active lock-screen / media-notification track duration so the
  /// Android system seekbar displays accurate length and scrubbing.
  void updateDuration(Duration d) {
    final current = mediaItem.value;
    if (current == null || d <= Duration.zero || current.duration == d) return;
    mediaItem.add(current.copyWith(duration: d));
  }

  void _emitState(PlayerState state) {
    final transitioning =
        controller.isBuffering ||
        controller.isRecoveringStream ||
        controller.isTrackTransitioning ||
        controller.djRefilling ||
        controller.isCrossfadeActive ||
        (state == PlayerState.completed &&
            !controller.sleepEndOfTrack &&
            (controller.isDjActive || controller.hasNextTrack));
    final playing = state == PlayerState.playing || transitioning;
    final processing = transitioning
        ? AudioProcessingState.buffering
        : (state == PlayerState.completed
              ? AudioProcessingState.completed
              : AudioProcessingState.ready);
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
        processingState: processing,
      ),
    );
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
    playbackState.add(
      playbackState.value.copyWith(
        playing: true,
        processingState: AudioProcessingState.loading,
      ),
    );

    try {
      final localMatch = controller.findLocalMatchForQuery(query);
      if (localMatch != null) {
        await controller.playLocalTrack(
          localMatch,
          queue: [localMatch],
          index: 0,
        );
        return;
      }
      final v = await YouTubeService.findBestTrack(query);
      if (v == null) {
        clearPlayback();
        return;
      }
      await controller.playStreamTrack(v, queue: [v], index: 0);
    } catch (_) {
      clearPlayback();
    }
  }
}
