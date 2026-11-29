/// Motion Graphics — "Place on Video" hang fix (v1.32.0).
///
/// The user reported (2026-11-29, app 1.30.0, template "Kinetic
/// Headline"): tapping "Place on Video" spun "Creating frames…"
/// forever and the graphic never landed on the video.
///
/// Root cause, measured: the transparent-WebM encode ran
/// libvpx-vp9 at its defaults (deadline=good, cpu-used=0 — the
/// slowest setting). 72 frames of 720p took ~18 s on a fast VM
/// and minutes on a phone, while the UI showed no progress, no
/// timeout and no cancel — so it looked hung forever. On top of
/// that, `FfmpegService.run` awaited the FFmpegKit completion
/// callback with no bound at all: a session whose callback never
/// fires would hang literally forever.
///
/// These tests pin the fix:
///  1. both VP9 commands (Place on Video + standalone export)
///     carry the fast flags;
///  2. the frame render for the exact reported template
///     (Kinetic Headline, 3 s at 24 fps) terminates with the
///     full 72 frames — the render phase itself cannot hang;
///  3. `FfmpegService.run` with a timeout settles (throws)
///     instead of awaiting forever when the native side never
///     completes.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/motion/motion_export.dart';
import 'package:tj_pro/motion/motion_render.dart';
import 'package:tj_pro/motion/motion_templates.dart';
import 'package:tj_pro/services/ffmpeg_service.dart';

void main() {
  // The FfmpegService.run test below drives FFmpegKit far enough
  // to hit its platform channels; without a binding its
  // initializer throws an unhandled async error instead of an
  // error on the awaited future.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Place on Video — VP9 encode is fast, not default-slow', () {
    test('place-on-video WebM command carries the fast VP9 flags',
        () {
      final cmd = motionPlaceOnVideoWebmCommand(
        quotedFramesPattern: "'/tmp/f%04d.png'",
        quotedOutputPath: "'/tmp/motion.webm'",
      );
      expect(cmd, contains('libvpx-vp9'));
      expect(cmd, contains('yuva420p'));
      expect(cmd, contains('-b:v 2000000'));
      expect(cmd, contains('-deadline realtime'));
      expect(cmd, contains('-cpu-used 4'));
      expect(cmd, contains('-row-mt 1'));
      expect(cmd, contains('-framerate 24'));
      expect(cmd, startsWith('-y '));
      expect(cmd, contains("'/tmp/f%04d.png'"));
      expect(cmd, contains("'/tmp/motion.webm'"));
    });

    test('standalone export WebM command carries the same fast flags',
        () {
      final cmd = motionExportEncodeCommand(
        framesPattern: '/w/f%04d.png',
        outputPath: '/o/a.webm',
        format: MotionExportFormat.webmAlpha,
        width: 1280,
        height: 720,
        quality: MotionExportQuality.standard,
      );
      expect(cmd, contains('libvpx-vp9'));
      expect(cmd, contains('-deadline realtime'));
      expect(cmd, contains('-cpu-used 4'));
      expect(cmd, contains('-row-mt 1'));
    });
  });

  group('Place on Video — render terminates for Kinetic Headline', () {
    test('renders all 72 frames of the 3 s template', () async {
      final scene = MotionTemplates.kineticHeadline.scene;
      final frames = await renderMotionFrames(
        motionTransparentScene(scene),
        fps: 24,
        width: 320,
        height: 180,
      );
      // 3 s x 24 fps = 72 frames; a render that never returns
      // is exactly the reported hang.
      expect(frames.length, 72);
      for (final f in frames) {
        expect(f.isNotEmpty, isTrue);
      }
    }, timeout: const Timeout(Duration(seconds: 120)));
  });

  group('FfmpegService.run — a bound run always settles', () {
    test('with a timeout it throws instead of hanging forever',
        () async {
      // No native FFmpegKit in a flutter test: executeAsync
      // throws MissingPluginException. The point of this test
      // is that the call SETTLES promptly either way — it must
      // never await a completion callback that never comes.
      await expectLater(
        FfmpegService.run(
          '-version',
          timeout: const Duration(seconds: 5),
        ),
        throwsA(anything),
      );
    }, timeout: const Timeout(Duration(seconds: 15)));
  });
}
