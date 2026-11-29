/// BUILD v1.27.0 (Part 5B) — News Studio IMAGE logo chroma key.
///
/// The keying math is pure Dart (LogoKeyService.keyOutColor),
/// so it is proven here on synthetic pixels without FFmpeg:
///   * corners of a solid background become transparent, the
///     emblem's pixels stay byte-identical, the input is not
///     modified;
///   * a larger tolerance keys MORE pixels (monotonic);
///   * a pixel inside the soft band keeps partial alpha.
/// End-to-end on real files: a synthetic PNG (green border,
/// red emblem) is auto-detected, keyed to a PNG copy whose
/// corners decode transparent and whose centre stays opaque;
/// the eyedropper sampler reads the background colour.
/// Preset: the three key fields round-trip through JSON, and
/// an old save without them decodes to "not keyed" defaults.
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/services/logo_key_service.dart';

const int _green = 0xFF00C800; // (0,200,0)
const int _red = 0xFFC81E1E; // (200,30,30)

Uint8List _syntheticLogo() {
  // 16x16: green everywhere, red 8x8 emblem in the centre.
  final bytes = Uint8List(16 * 16 * 4);
  for (var y = 0; y < 16; y++) {
    for (var x = 0; x < 16; x++) {
      final o = (y * 16 + x) * 4;
      final emblem = x >= 4 && x < 12 && y >= 4 && y < 12;
      bytes[o] = emblem ? 200 : 0;
      bytes[o + 1] = emblem ? 30 : 200;
      bytes[o + 2] = emblem ? 30 : 0;
      bytes[o + 3] = 255;
    }
  }
  return bytes;
}

int _alphaAt(Uint8List rgba, int w, int x, int y) =>
    rgba[(y * w + x) * 4 + 3];

int _keyedCount(Uint8List rgba) {
  var n = 0;
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] == 0) n++;
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('keyOutColor (pure math)', () {
    test('corners key out, emblem intact, input untouched', () {
      final src = _syntheticLogo();
      final snapshot = Uint8List.fromList(src);
      final out = LogoKeyService.keyOutColor(
        src,
        16,
        16,
        keyArgb: _green,
        tolerance: 0.30,
      );
      expect(_alphaAt(out, 16, 0, 0), 0);
      expect(_alphaAt(out, 16, 15, 15), 0);
      expect(_alphaAt(out, 16, 8, 8), 255);
      // Emblem RGB unchanged.
      final o = (8 * 16 + 8) * 4;
      expect([out[o], out[o + 1], out[o + 2]], [200, 30, 30]);
      // Input never modified.
      expect(src, snapshot);
    });

    test('tolerance is monotonic: more tolerance keys more', () {
      // A horizontal ramp away from the key colour.
      final bytes = Uint8List(16 * 1 * 4);
      for (var x = 0; x < 16; x++) {
        final o = x * 4;
        bytes[o] = x * 16; // red channel ramps 0..240
        bytes[o + 1] = 200;
        bytes[o + 2] = 0;
        bytes[o + 3] = 255;
      }
      final low = LogoKeyService.keyOutColor(
        bytes,
        16,
        1,
        keyArgb: _green,
        tolerance: 0.10,
      );
      final mid = LogoKeyService.keyOutColor(
        bytes,
        16,
        1,
        keyArgb: _green,
        tolerance: 0.30,
      );
      final high = LogoKeyService.keyOutColor(
        bytes,
        16,
        1,
        keyArgb: _green,
        tolerance: 0.55,
      );
      expect(_keyedCount(low), lessThan(_keyedCount(mid)));
      expect(_keyedCount(mid), lessThan(_keyedCount(high)));
    });

    test('soft band: a pixel just past tolerance keeps partial alpha', () {
      // Distance 0.35 with tolerance 0.30 → inside the 0.10
      // soft band → alpha ≈ 255 * (0.05/0.10) ≈ 127.
      final bytes = Uint8List(4 * 4 * 4);
      for (var i = 0; i < 16; i++) {
        final o = i * 4;
        bytes[o] = (0.35 * 255).round(); // red diff vs key (0,200,0)
        bytes[o + 1] = 200;
        bytes[o + 2] = 0;
        bytes[o + 3] = 255;
      }
      final out = LogoKeyService.keyOutColor(
        bytes,
        4,
        4,
        keyArgb: _green,
        tolerance: 0.30,
      );
      final a = _alphaAt(out, 4, 0, 0);
      expect(a, greaterThan(0));
      expect(a, lessThan(255));
    });
  });

  group('end-to-end on real files', () {
    test('detect + key a synthetic PNG; eyedropper samples the bg',
        () async {
      final dir =
          await Directory.systemTemp.createTemp('tj_v1270_chroma');
      addTearDown(() => dir.delete(recursive: true));
      // Paint the synthetic logo: green field, red centre.
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 64, 64),
        ui.Paint()..color = const ui.Color(_green),
      );
      canvas.drawRect(
        const ui.Rect.fromLTWH(16, 16, 32, 32),
        ui.Paint()..color = const ui.Color(_red),
      );
      final pic = recorder.endRecording();
      final img = await pic.toImage(64, 64);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      final srcFile = File('${dir.path}/logo.png');
      await srcFile.writeAsBytes(png!.buffer.asUint8List());
      final srcBytesBefore = await srcFile.readAsBytes();

      // Auto-detection finds the green border.
      final detection = await LogoKeyService.detectImageBackground(srcFile);
      expect(detection, isNotNull);
      expect((detection!.argb >> 8) & 0xFF, greaterThan(150)); // green-ish
      expect((detection.argb >> 16) & 0xFF, lessThan(80));

      // Eyedropper at the corner reads the background colour.
      final sampled = await LogoKeyService.sampleImagePixel(srcFile, 0.03, 0.03);
      expect(sampled, isNotNull);
      expect((sampled! >> 8) & 0xFF, greaterThan(150));

      // Keying writes a NEW png; corners transparent, centre not.
      final outFile = File('${dir.path}/logo_keyed.png');
      final ok = await LogoKeyService.keyImageFile(
        source: srcFile,
        keyArgb: detection.argb,
        tolerance: 0.30,
        out: outFile,
      );
      expect(ok, isTrue);
      final decoded = await LogoKeyService.decodeImageFile(outFile);
      expect(decoded, isNotNull);
      expect(_alphaAt(decoded!.rgba, decoded.width, 1, 1), 0);
      expect(
        _alphaAt(decoded.rgba, decoded.width, 32, 32),
        255,
      );
      // The original file is byte-identical afterwards.
      expect(await srcFile.readAsBytes(), srcBytesBefore);
    });
  });

  group('preset persistence', () {
    test('key fields round-trip; old saves decode unkeyed', () {
      final p = ChannelPreset.fromJson(const {'id': 'x', 'name': 'y'});
      p.logoImageSourcePath = '/logos/logo_1.png';
      p.logoImageKeyColor = _green;
      p.logoImageKeyTolerance = 0.42;
      final back = ChannelPreset.fromJson(p.toJson());
      expect(back.logoImageSourcePath, '/logos/logo_1.png');
      expect(back.logoImageKeyColor, _green);
      expect(back.logoImageKeyTolerance, closeTo(0.42, 1e-9));

      final old = ChannelPreset.fromJson(const {'id': 'x', 'name': 'y'});
      expect(old.logoImageSourcePath, isNull);
      expect(old.logoImageKeyColor, isNull);
      expect(old.logoImageKeyTolerance, 0.30);
    });
  });
}
