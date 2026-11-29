/// CHECK 10 — contract tests for the externally generated
/// lib/motion/motion_export.dart (gemini-inbox/motion_export.dart),
/// written against the master prompt's API spec and run against
/// the REAL app classes (MotionScene, renderMotionFramePng,
/// FfmpegService) in this isolated check copy.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/motion/motion_export.dart';
import 'package:tj_pro/motion/motion_scene.dart';

MotionScene scene({
  double width = 1280,
  double height = 720,
  double durationSec = 5,
  int bgColor = 0xFF050914,
  int? bgColor2,
  List<MotionLayer> layers = const [],
}) {
  return MotionScene(
    width: width,
    height: height,
    durationSec: durationSec,
    layers: layers,
    bgColor: bgColor,
    bgColor2: bgColor2,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('format availability honesty', () {
    test('mp4 and pngSequence are always available', () {
      for (final webm in <bool?>[null, false, true]) {
        for (final mov in <bool?>[null, false, true]) {
          expect(
            motionExportFormatAvailable(MotionExportFormat.mp4,
                webmProbed: webm, movProbed: mov),
            isTrue,
          );
          expect(
            motionExportFormatAvailable(MotionExportFormat.pngSequence,
                webmProbed: webm, movProbed: mov),
            isTrue,
          );
        }
      }
    });

    test('webm only when webmProbed == true (null and false both deny)', () {
      expect(
        motionExportFormatAvailable(MotionExportFormat.webmAlpha,
            webmProbed: true, movProbed: null),
        isTrue,
      );
      expect(
        motionExportFormatAvailable(MotionExportFormat.webmAlpha,
            webmProbed: false, movProbed: true),
        isFalse,
      );
      expect(
        motionExportFormatAvailable(MotionExportFormat.webmAlpha,
            webmProbed: null, movProbed: true),
        isFalse,
      );
    });

    test('mov only when movProbed == true (null and false both deny)', () {
      expect(
        motionExportFormatAvailable(MotionExportFormat.movAlpha,
            webmProbed: null, movProbed: true),
        isTrue,
      );
      expect(
        motionExportFormatAvailable(MotionExportFormat.movAlpha,
            webmProbed: true, movProbed: false),
        isFalse,
      );
      expect(
        motionExportFormatAvailable(MotionExportFormat.movAlpha,
            webmProbed: true, movProbed: null),
        isFalse,
      );
    });
  });

  group('4K gate', () {
    test('720 and 1080 always available', () {
      expect(
        motionExportResolutionAvailable(MotionExportResolution.hd720,
            durationSec: 60, proActive: false),
        isTrue,
      );
      expect(
        motionExportResolutionAvailable(MotionExportResolution.fullHd1080,
            durationSec: 60, proActive: false),
        isTrue,
      );
    });

    test('4K: <=6s yes, >6s no without Pro, >6s yes with Pro', () {
      expect(
        motionExportResolutionAvailable(MotionExportResolution.uhd4k,
            durationSec: 6, proActive: false),
        isTrue,
      );
      expect(
        motionExportResolutionAvailable(MotionExportResolution.uhd4k,
            durationSec: 3, proActive: false),
        isTrue,
      );
      expect(
        motionExportResolutionAvailable(MotionExportResolution.uhd4k,
            durationSec: 6.1, proActive: false),
        isFalse,
      );
      expect(
        motionExportResolutionAvailable(MotionExportResolution.uhd4k,
            durationSec: 30, proActive: true),
        isTrue,
      );
    });
  });

  group('quality applicability + format getters', () {
    test('quality applies only to mp4 and webmAlpha', () {
      expect(motionExportQualityApplies(MotionExportFormat.mp4), isTrue);
      expect(motionExportQualityApplies(MotionExportFormat.webmAlpha), isTrue);
      expect(motionExportQualityApplies(MotionExportFormat.movAlpha), isFalse);
      expect(
          motionExportQualityApplies(MotionExportFormat.pngSequence), isFalse);
    });

    test('transparent / isSequence / extension per format', () {
      expect(MotionExportFormat.mp4.transparent, isFalse);
      expect(MotionExportFormat.webmAlpha.transparent, isTrue);
      expect(MotionExportFormat.movAlpha.transparent, isTrue);
      expect(MotionExportFormat.pngSequence.transparent, isTrue);
      expect(MotionExportFormat.pngSequence.isSequence, isTrue);
      expect(MotionExportFormat.mp4.isSequence, isFalse);
      expect(MotionExportFormat.mp4.extension, 'mp4');
      expect(MotionExportFormat.webmAlpha.extension, 'webm');
      expect(MotionExportFormat.movAlpha.extension, 'mov');
      expect(MotionExportFormat.pngSequence.extension, 'png');
      for (final f in MotionExportFormat.values) {
        expect(f.label, isNotEmpty);
      }
    });
  });

  group('motionExportSize', () {
    test('1280x720 at 1080 -> 1920x1080', () {
      final s = motionExportSize(scene(), MotionExportResolution.fullHd1080);
      expect(s.width, 1920);
      expect(s.height, 1080);
    });

    test('portrait scene keeps aspect, even dims', () {
      final s = motionExportSize(
        scene(width: 720, height: 1280),
        MotionExportResolution.fullHd1080,
      );
      expect(s.height, 1080);
      expect(s.width.isEven, isTrue);
      expect((s.width / s.height), closeTo(720 / 1280, 0.01));
    });

    test('odd aspect still yields even dims >= 2', () {
      final s = motionExportSize(
        scene(width: 1000, height: 562),
        MotionExportResolution.hd720,
      );
      expect(s.width.isEven, isTrue);
      expect(s.height.isEven, isTrue);
      expect(s.width, greaterThanOrEqualTo(2));
      expect(s.height, 720);
    });
  });

  group('frame count clamps', () {
    test('0.01s -> 1, 5s -> 120, 30s -> 240', () {
      expect(motionExportFrameCount(scene(durationSec: 0.01)), 1);
      expect(motionExportFrameCount(scene(durationSec: 5)), 120);
      expect(motionExportFrameCount(scene(durationSec: 30)), 240);
    });
  });

  group('CRITICAL: motionTransparentScene vs real copyWith', () {
    test('bgColor becomes 0 AND bgColor2 is CLEARED to null', () {
      final original = scene(bgColor: 0xFF050914, bgColor2: 0xFF0B1B3F);
      final t = motionTransparentScene(original);
      expect(t.bgColor, 0);
      expect(t.bgColor2, isNull,
          reason:
              'copyWith must clear bgColor2, not keep the old gradient stop');
      // Layers and timing untouched.
      expect(t.durationSec, original.durationSec);
      expect(t.width, original.width);
      expect(t.height, original.height);
    });
  });

  group('encode commands', () {
    const pattern = '/tmp/frames/f%04d.png';
    const out = '/tmp/out.mp4';

    test('mp4 standard: libx264 + yuv420p + crf 23 + faststart, no yuva', () {
      final cmd = motionExportEncodeCommand(
        framesPattern: pattern,
        outputPath: out,
        format: MotionExportFormat.mp4,
        width: 1920,
        height: 1080,
        quality: MotionExportQuality.standard,
      );
      expect(cmd, contains('libx264'));
      expect(cmd, contains('yuv420p'));
      expect(cmd, contains('-crf 23'));
      expect(cmd, contains('faststart'));
      expect(cmd, isNot(contains('yuva')));
    });

    test('mp4 high: crf 16', () {
      final cmd = motionExportEncodeCommand(
        framesPattern: pattern,
        outputPath: out,
        format: MotionExportFormat.mp4,
        width: 1920,
        height: 1080,
        quality: MotionExportQuality.high,
      );
      expect(cmd, contains('-crf 16'));
    });

    test('webm: libvpx-vp9 + yuva420p + bitrate from motionExportVideoBitrate',
        () {
      final expectedBitrate = motionExportVideoBitrate(
        width: 1280,
        height: 720,
        quality: MotionExportQuality.standard,
      );
      final cmd = motionExportEncodeCommand(
        framesPattern: pattern,
        outputPath: '/tmp/out.webm',
        format: MotionExportFormat.webmAlpha,
        width: 1280,
        height: 720,
        quality: MotionExportQuality.standard,
      );
      expect(cmd, contains('libvpx-vp9'));
      expect(cmd, contains('yuva420p'));
      expect(cmd, contains('-b:v $expectedBitrate'));
    });

    test('mov: prores_ks + 4444 + yuva444p10le', () {
      final cmd = motionExportEncodeCommand(
        framesPattern: pattern,
        outputPath: '/tmp/out.mov',
        format: MotionExportFormat.movAlpha,
        width: 1920,
        height: 1080,
        quality: MotionExportQuality.standard,
      );
      expect(cmd, contains('prores_ks'));
      expect(cmd, contains('4444'));
      expect(cmd, contains('yuva444p10le'));
    });

    test('pngSequence throws ArgumentError', () {
      expect(
        () => motionExportEncodeCommand(
          framesPattern: pattern,
          outputPath: out,
          format: MotionExportFormat.pngSequence,
          width: 1920,
          height: 1080,
          quality: MotionExportQuality.standard,
        ),
        throwsArgumentError,
      );
    });
  });

  group('bitrate', () {
    test('floor of 500000 at tiny sizes', () {
      expect(
        motionExportVideoBitrate(
            width: 320, height: 180, quality: MotionExportQuality.standard),
        500000,
      );
    });

    test('high == 2x standard at 1080p; scales with pixels', () {
      final std = motionExportVideoBitrate(
          width: 1920, height: 1080, quality: MotionExportQuality.standard);
      final high = motionExportVideoBitrate(
          width: 1920, height: 1080, quality: MotionExportQuality.high);
      expect(std, 5000000);
      expect(high, 2 * std);
      final hd = motionExportVideoBitrate(
          width: 1280, height: 720, quality: MotionExportQuality.standard);
      expect(hd, lessThan(std));
      expect(hd, greaterThanOrEqualTo(500000));
    });
  });

  group('estimate monotonicity', () {
    test('higher resolution >= lower; high quality >= standard; png > 0', () {
      final s = scene(durationSec: 5);
      final mp4Hd = estimateMotionExportBytes(
        scene: s,
        format: MotionExportFormat.mp4,
        resolution: MotionExportResolution.hd720,
        quality: MotionExportQuality.standard,
      );
      final mp4Fhd = estimateMotionExportBytes(
        scene: s,
        format: MotionExportFormat.mp4,
        resolution: MotionExportResolution.fullHd1080,
        quality: MotionExportQuality.standard,
      );
      final mp4FhdHigh = estimateMotionExportBytes(
        scene: s,
        format: MotionExportFormat.mp4,
        resolution: MotionExportResolution.fullHd1080,
        quality: MotionExportQuality.high,
      );
      expect(mp4Fhd, greaterThanOrEqualTo(mp4Hd));
      expect(mp4FhdHigh, greaterThanOrEqualTo(mp4Fhd));
      final png = estimateMotionExportBytes(
        scene: s,
        format: MotionExportFormat.pngSequence,
        resolution: MotionExportResolution.hd720,
        quality: MotionExportQuality.standard,
      );
      expect(png, greaterThan(0));
      final mov = estimateMotionExportBytes(
        scene: s,
        format: MotionExportFormat.movAlpha,
        resolution: MotionExportResolution.hd720,
        quality: MotionExportQuality.standard,
      );
      expect(mov, greaterThan(0));
    });
  });

  group('slug', () {
    test('basic, empty, truncation, unsafe chars', () {
      expect(MotionExportService.slug('Breaking News!'), 'breaking-news');
      expect(MotionExportService.slug(''), 'design');
      expect(MotionExportService.slug('!!!'), 'design');
      expect(MotionExportService.slug('Hello   World!! 2026'),
          'hello-world-2026');
      final long = MotionExportService.slug('a' * 50);
      expect(long.length, 40);
      final tricky = MotionExportService.slug('${'a' * 39}-${'b' * 10}');
      expect(tricky.length, lessThanOrEqualTo(40));
      expect(tricky.endsWith('-'), isFalse);
    });
  });

  group('end-to-end PNG sequence (real renderer)', () {
    test('frames land on disk with real alpha', () async {
      final tmp = await Directory.systemTemp.createTemp('m6export_e2e_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final s = scene(
        width: 640,
        height: 360,
        durationSec: 0.25,
        bgColor2: 0xFF0B1B3F,
        layers: const [
          MotionLayer(
            id: 'box',
            type: MotionLayerType.shape,
            x: 320,
            y: 180,
            width: 200,
            height: 200,
            shape: 'rect',
            fill: 0xFF2979FF,
          ),
        ],
      );
      final result = await MotionExportService.exportDesign(
        scene: s,
        name: 'E2E Test!',
        format: MotionExportFormat.pngSequence,
        resolution: MotionExportResolution.hd720,
        quality: MotionExportQuality.standard,
        dirOverride: tmp,
      );
      expect(result.frameCount, 6);
      expect(result.bytes, greaterThan(0));
      expect(result.width, 1280);
      expect(result.height, 720);
      final dir = Directory(result.path);
      expect(await dir.exists(), isTrue);
      final frames = await dir
          .list()
          .where((e) => e is File && e.path.endsWith('.png'))
          .cast<File>()
          .toList();
      expect(frames.length, result.frameCount);
      // Real alpha: the canvas backdrop is dropped, so the corner
      // pixel of frame 0 is transparent while the centre (the
      // shape) is opaque.
      frames.sort((a, b) => a.path.compareTo(b.path));
      final bytes = await frames.first.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final rgba = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      expect(rgba, isNotNull);
      final w = frame.image.width;
      final cornerAlpha = rgba!.getUint8(3);
      final centreOffset = ((frame.image.height ~/ 2) * w + (w ~/ 2)) * 4 + 3;
      final centreAlpha = rgba.getUint8(centreOffset);
      expect(cornerAlpha, 0,
          reason: 'transparent scene must drop the canvas backdrop');
      expect(centreAlpha, greaterThan(200));
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
