// Shared fake video_player platform for widget tests.
//
// No real video can play in `flutter test` (video_player has no
// platform implementation on the VM), so this fake stands in for
// the device: it reports a 5 s 320x180 clip, records every
// setVolume/play call, and emits the initialized + isPlaying
// events the controller listens for. Clip files only need to
// exist on disk — the fake never reads their bytes.
//
// Used by the Bug 1 volume tests (preview autoplay + tlMute)
// and by any test that needs a clip's duration probed (the Maker
// reads durations via VideoPlayerController.file().initialize()).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Fake device player: records volume/play calls, emits the
/// events a real platform would.
class FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  final _streams = <int, StreamController<VideoEvent>>{};
  final volumes = <int, double>{};
  final played = <int>[];
  int _nextId = 1;

  /// Last volume set on any player (the preview uses one player).
  double get lastVolume =>
      volumes.isEmpty ? double.nan : volumes.values.last;

  @override
  Future<void> init() async {}

  @override
  Future<int?> create(DataSource dataSource) async => _nextId++;

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async =>
      _nextId++;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    // The initialized event is emitted on listen (microtask):
    // the controller subscribes during initialize(), so no timer
    // is involved at all — a delayed emit can miss the
    // subscription under the widget-test fake clock.
    final c = StreamController<VideoEvent>.broadcast();
    _streams[playerId] = c;
    scheduleMicrotask(() {
      c.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          size: const Size(320, 180),
          duration: const Duration(seconds: 5),
        ),
      );
    });
    return c.stream;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> play(int playerId) async {
    played.add(playerId);
    _streams[playerId]?.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: true,
      ),
    );
  }

  @override
  Future<void> pause(int playerId) async {
    _streams[playerId]?.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: false,
      ),
    );
  }

  @override
  Future<void> setVolume(int playerId, double volume) async {
    volumes[playerId] = volume;
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildView(int playerId) =>
      // video_player 2.14 renders via the platform view, not a
      // Texture — the fake has no pixels to show, and the tests
      // assert controller state, not the picture.
      const SizedBox.shrink();

  @override
  Future<void> dispose(int playerId) async {
    // Fire-and-forget: awaiting a broadcast controller's close()
    // stalls under the widget-test fake clock (the volume test
    // proved an awaited controller dispose hangs forever there)
    // — and the Maker's clip-duration probe awaits dispose, so
    // a stalled close would leave the duration unset forever.
    unawaited(_streams.remove(playerId)?.close());
  }
}
