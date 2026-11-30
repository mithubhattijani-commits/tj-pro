// Cube logo export (Bugs 3+4) — regression tests.
//
// The rotating-cube logo must land CENTRED on the designed logo
// rect (never on the capsule — a hidden/moved capsule must not
// drag it), the green-screen harden must threshold the GRAY
// channel alphaextract outputs (lut=y=, not lut=a=), the still
// branch must keep its alpha plane (format=yuva420p), and the
// generated cube frames must be transparent outside the logo
// (no black background).
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/live/parity_template.dart';
import 'package:tj_pro/logo/logo_maker_section.dart';
import 'package:tj_pro/news/element_override.dart';
import 'package:tj_pro/services/ffmpeg_service.dart';
import 'package:tj_pro/services/logo_maker_export_service.dart';

/// A blue block logo on transparency (same fixture as
/// logo_maker_export_test.dart).
Future<ui.Image> _makeTestLogo() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(10, 20, 100, 40),
    ui.Paint()..color = const ui.Color(0xFF3366CC),
  );
  final picture = recorder.endRecording();
  return picture.toImage(120, 80);
}

Future<Uint8List> _fileRgba(File f) async {
  final bytes = await f.readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final rgba = data!.buffer.asUint8List();
  frame.image.dispose();
  codec.dispose();
  return rgba;
}

int _opaqueCount(Uint8List px) {
  var n = 0;
  for (var i = 3; i < px.length; i += 4) {
    if (px[i] > 8) n++;
  }
  return n;
}

ParityAssets _assets({
  ParityVariant variant = ParityVariant.final3,
  Map<String, ElementOverride> overrides = const {},
}) {
  final g = ParityGeometry(1080, 1920, variant: variant, overrides: overrides);
  return ParityAssets(
    geometry: g,
    ribbons: [
      for (var i = 0; i < 3; i++)
        ParityRibbonAssets(bg: File('/r$i.png'), y: i * 100.0),
    ],
    capBar: File('/capbar.png'),
    capDate: File('/capdate.png'),
    topRibbon: null,
  );
}

String _build({
  String? logoGsPath,
  String? logoFramesDir,
  String? logoStillPng,
  ParityAssets? assets,
}) =>
    buildParityTemplateCommand(
      input: '/in.mp4',
      output: '/out.mp4',
      assets: assets ?? _assets(),
      logoGsPath: logoGsPath,
      logoFramesDir: logoFramesDir,
      logoStillPng: logoStillPng,
      clockFontFile: null,
      exportStart: DateTime(2026, 11, 26, 10, 30),
    );

/// The `[logof]overlay=X:Y...` Y from a frames command.
String _framesOverlayY(String cmd) {
  final m = RegExp(r'\[logof\]overlay=[\d.]+:([\d.]+)').firstMatch(cmd);
  return m!.group(1)!;
}

void main() {
  group('parity graph: cube logo placement + alpha (Bugs 3+4)', () {
    test('GS harden thresholds luma (lut=y=), not alpha (lut=a=)',
        () {
      final cmd = _build(logoGsPath: '/gs.mov');
      expect(cmd, contains("lut=y='if(gt(val\\,70)\\,255\\,0)'"));
      expect(cmd, isNot(contains('lut=a=')));
    });

    test('still branch keeps the alpha plane (format=yuva420p)', () {
      final cmd = _build(logoStillPng: '/logo.png');
      expect(cmd, contains('[6:v]format=yuva420p,scale=196:-1[logof]'));
      // Centred on the designed logo rect: top + (height - h) / 2.
      expect(cmd, contains('[logof]overlay=884.25:1683.52+(165.04-h)/2'));
      // Never the old capsule-anchored Y.
      expect(cmd, isNot(contains(':1848.56-h')));
    });

    test('frames overlay Y is centred on the logo rect', () {
      final g = ParityGeometry(1080, 1920, variant: ParityVariant.final3);
      final expected =
          g.logoVisible.top + (g.logoVisible.height - g.logoVisibleW) / 2;
      final y = double.parse(_framesOverlayY(_build(logoFramesDir: '/frames')));
      expect(y, closeTo(expected, 0.01));
    });

    test('frames overlay Y ignores the capsule (hidden or dragged)',
        () {
      final plain = _framesOverlayY(_build(logoFramesDir: '/frames'));
      final dragged = _framesOverlayY(
        _build(
          logoFramesDir: '/frames',
          assets: _assets(overrides: {
            NewsElement.capsule: const ElementOverride(dy: 0.5),
          }),
        ),
      );
      final hidden = _framesOverlayY(
        _build(
          logoFramesDir: '/frames',
          assets: _assets(overrides: {
            NewsElement.capsule: const ElementOverride(hidden: true),
          }),
        ),
      );
      expect(dragged, plain);
      expect(hidden, plain);
    });

    test('frames overlay Y ignores the capsule (classic2 too)', () {
      final plain = _framesOverlayY(
        _build(
          logoFramesDir: '/frames',
          assets: _assets(variant: ParityVariant.classic2),
        ),
      );
      final hidden = _framesOverlayY(
        _build(
          logoFramesDir: '/frames',
          assets: _assets(
            variant: ParityVariant.classic2,
            overrides: {
              NewsElement.capsule: const ElementOverride(hidden: true),
            },
          ),
        ),
      );
      expect(hidden, plain);
    });
  });

  group('overlay pass: logo scale keeps alpha (Bug 4)', () {
    test('logo scale is format=yuva420p,scale=160:-1', () {
      final cmd = FfmpegService.overlayPassCommand(
        input: '/in.mp4',
        logoPath: '/logo.png',
        output: '/out.mp4',
      );
      expect(cmd, isNotNull);
      expect(cmd!, contains('[1:v]format=yuva420p,scale=160:-1[logo]'));
    });
  });

  group('cube frames carry transparency (Bug 4)', () {
    test('frame corners are transparent, logo is opaque', () async {
      final logo = await _makeTestLogo();
      final tmp =
          await Directory.systemTemp.createTemp('cube_frames_alpha_');
      try {
        const settings = LogoMakerSettings(spinSpeed: 3, depth: 24);
        final outDir = Directory('${tmp.path}/frames');
        final files = await LogoMakerExportService.generateFrames(
          image: logo,
          settings: settings,
          outDir: outDir,
        );
        expect(files, hasLength(48));
        final px = await _fileRgba(files[0]);
        // Frames are kLogoLoopFrameSize (512) square.
        expect(px.length, 512 * 512 * 4);
        const dim = 512;
        int alphaAt(int x, int y) => px[(y * dim + x) * 4 + 3];
        // Corners: transparent (no black background baked in).
        expect(alphaAt(0, 0), 0);
        expect(alphaAt(dim - 1, 0), 0);
        expect(alphaAt(0, dim - 1), 0);
        expect(alphaAt(dim - 1, dim - 1), 0);
        // The logo itself is drawn (well under half the frame is
        // opaque — a black background would make it ~100%).
        final opaque = _opaqueCount(px);
        expect(opaque, greaterThan(0));
        expect(opaque, lessThan(px.length ~/ 4 ~/ 2));
      } finally {
        logo.dispose();
        if (await tmp.exists()) await tmp.delete(recursive: true);
      }
    });
  });
}
