import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audioplayers/audioplayers.dart';

import '../services/youtube_service.dart';
import '../state/muse_controller.dart';

class MyAudioHandler extends BaseAudioHandler with SeekHandler {
  final MuseController controller;
  StreamSubscription<PlayerState>? _stateSub;
  DateTime _lastPosSync = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastBufSync = DateTime.fromMillisecondsSinceEpoch(0);

  MyAudioHandler(this.controller) {
    rebindPlayer();
  }

  /// Subscribes to the currently active primary [AudioPlayer] (called at startup
  /// and after a zero-glitch A/B crossfade deck swap).
  void rebindPlayer() {
    _stateSub?.cancel();
    if (!controller.enableAudio) return;
    _stateSub = controller.player.onPlayerStateChanged.listen(_emitState);
  }

  /// Forces an immediate notification/MediaSession state refresh after async
  /// controller transitions (buffer end, deck swap, recovery completion).
  void syncState() {
    if (!controller.enableAudio) return;
    _emitState(controller.player.state);
  }

  /// Updates the active lock-screen / media-notification track duration so the
  /// Android system seekbar displays accurate length and scrubbing.
  void updateDuration(Duration d) {
    final current = mediaItem.value;
    if (current == null || d <= Duration.zero || current.duration == d) return;
    mediaItem.add(current.copyWith(duration: d));
  }

  Duration _currentBufferedPosition() {
    final dur = controller.duration;
    if (dur <= Duration.zero) return Duration.zero;
    final frac = controller.bufferedFractionNotifier.value.clamp(0.0, 1.0);
    return Duration(
      milliseconds: (dur.inMilliseconds * frac).round().clamp(
        0,
        dur.inMilliseconds,
      ),
    );
  }

  void _emitState(PlayerState state) {
    final activelyBuffering =
        controller.isBuffering ||
        controller.isRecoveringStream ||
        controller.isTrackTransitioning;
    final continuingAtEnd =
        state == PlayerState.completed &&
        controller.hasTrack &&
        !controller.sleepEndOfTrack &&
        (controller.isDjActive ||
            controller.hasNextTrack ||
            controller.localQueue.isNotEmpty ||
            controller.streamQueue.isNotEmpty);
    final refillingWhileInactive =
        controller.djRefilling && state != PlayerState.playing;
    final buffering =
        activelyBuffering || continuingAtEnd || refillingWhileInactive;
    final playing =
        state == PlayerState.playing ||
        controller.isCrossfadeActive ||
        buffering;
    final AudioProcessingState processing;
    if (buffering) {
      processing = AudioProcessingState.buffering;
    } else if (!controller.hasTrack && !playing) {
      processing = AudioProcessingState.idle;
    } else if (state == PlayerState.completed) {
      processing = AudioProcessingState.completed;
    } else {
      processing = AudioProcessingState.ready;
    }
    playbackState.add(
      playbackState.value.copyWith(
        playing: playing,
        updatePosition: controller.position,
        bufferedPosition: _currentBufferedPosition(),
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
        bufferedPosition: _currentBufferedPosition(),
        speed: controller.playbackRate,
      ),
    );
  }

  void syncBufferedPosition() {
    if (!controller.enableAudio || !controller.hasTrack) return;
    final now = DateTime.now();
    if (now.difference(_lastBufSync).inMilliseconds < 600) return;
    _lastBufSync = now;
    playbackState.add(
      playbackState.value.copyWith(
        bufferedPosition: _currentBufferedPosition(),
      ),
    );
  }

  void clearPlayback() {
    mediaItem.add(null);
    playbackState.add(
      playbackState.value.copyWith(
        playing: false,
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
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
        if (controller.hasTrack) {
          syncState();
        } else {
          clearPlayback();
        }
        return;
      }
      await controller.playStreamTrack(v, queue: [v], index: 0);
    } catch (_) {
      if (controller.hasTrack) {
        syncState();
      } else {
        clearPlayback();
      }
    }
  }
}
