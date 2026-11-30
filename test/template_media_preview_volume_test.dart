// Timeline playback sound (Bug 1) — regression tests.
//
// The timeline preview must autoplay WITH sound (volume 1.0),
// and the tlMute toggle must flip it to 0 / back to 1.0.
//
// No real video can play in `flutter test` (video_player has no
// platform implementation on the VM), so a fake
// [VideoPlayerPlatform] stands in for the device: it reports a
// 5 s 320x180 clip, records every setVolume/play call, and emits
// the initialized + isPlaying events the controller listens for.
// The clip file itself only needs to exist on disk — the fake
// never reads its bytes.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/news_maker_screen.dart';
import 'package:tj_pro/news/news_project.dart';
import 'package:tj_pro/news/widgets/template_media_preview.dart';

import 'fake_video_player_platform.dart';

void _mockPathProvider() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return '/tmp/tj_pro_volume_test';
      }
      return null;
    },
  );
}

void main() {
  late Directory dir;
  late String clipPath;
  late FakeVideoPlayerPlatform fake;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('timeline_volume_');
    // Any bytes: the fake player never reads the file, but the
    // preview only picks an existing non-photo path.
    clipPath = '${dir.path}/clip.mp4';
    await File(clipPath).writeAsBytes(const [0, 1, 2, 3]);
    fake = FakeVideoPlayerPlatform();
    VideoPlayerPlatform.instance = fake;
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('TemplateMediaPreview starts with sound (Bug 1)', () {
    testWidgets('autoplays with volume 1.0', (tester) async {
      VideoPlayerController? captured;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TemplateMediaPreview(
              preset: ChannelPreset.nigraanTv(),
              mediaPaths: [clipPath],
              height: 300,
              onPlayerController: (c) => captured = c,
            ),
          ),
        ),
      );
      // Let initialize() + setLooping + setVolume + play() run.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(captured, isNotNull);
      expect(captured!.value.isInitialized, isTrue);
      expect(captured!.value.volume, 1.0);
      expect(captured!.value.isPlaying, isTrue);
      // The platform actually got volume 1.0 (not just the
      // controller's local copy).
      expect(fake.lastVolume, 1.0);
      expect(fake.played, isNotEmpty);
      // No explicit dispose here: the preview owns the controller
      // and disposes it (unawaited) on teardown. Awaiting
      // VideoPlayerController.dispose() in this test zone never
      // returns — its subscription-cancel + fake-stream close
      // await each other under the widget-test fake clock.
    });
  });

  group('tlMute toggle (Bug 1)', () {
    Future<void> pumpMaker(WidgetTester tester) async {
      _mockPathProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: NewsMakerScreen(
            initialPreset: ChannelPreset.nigraanTv(),
            initialProject: NewsProject(
              id: 'bug1-mute',
              templateKind: 'nigraanFinal',
              clipPaths: [clipPath],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('mute flips 1.0 -> 0.0 -> 1.0', (tester) async {
      await pumpMaker(tester);

      final mute = find.byKey(const Key('tlMute'));
      expect(mute, findsOneWidget);
      // Transport attached: the button is enabled.
      expect(tester.widget<IconButton>(mute).onPressed, isNotNull);
      // Playing with sound: the transport play/pause button shows
      // the pause icon. (Scoped to the button — other pause icons
      // exist elsewhere in the Maker.)
      IconData buttonIcon(String key) {
        final button =
            tester.widget<IconButton>(find.byKey(Key(key)));
        return (button.icon as Icon).icon!;
      }

      expect(buttonIcon('tlPlayPause'), Icons.pause);
      expect(fake.lastVolume, 1.0);

      await tester.tap(mute);
      await tester.pump();
      expect(fake.lastVolume, 0.0);
      expect(buttonIcon('tlMute'), Icons.volume_off);

      await tester.tap(mute);
      await tester.pump();
      expect(fake.lastVolume, 1.0);
      expect(buttonIcon('tlMute'), Icons.volume_up);
    });
  });
}
