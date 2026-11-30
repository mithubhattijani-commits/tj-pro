// §9 — time/date capsule styles + custom capsule import.
//
// (1) Default parity: an old preset JSON without the new keys
//     resolves to the historic look per variant; the bar PNG's
//     centre pixel is still solid 0xFF000000 (final3) /
//     0xAA000000 (classic2) + gold line, and the default command
//     string is byte-identical (fontcolor=white, same flip
//     windows).
// (2) Style applies: every built-in style's bg colour lands in
//     the bar PNG's centre pixel, its text colour in the
//     drawtext command and in the date PNG.
// (3) Custom import fallback: a missing image file falls back
//     to the built-in style (no throw); a real PNG renders its
//     own pixels in the bar.
// (4) Round-trip: fromJson(toJson()) preserves capsuleStyleId +
//     capsuleImagePath (and the effective-preset clone carries
//     them — both clone via toJson/fromJson).
// (5) Flip timing untouched: the DATE/TIME enable windows are
//     identical for every style.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/live/parity_template.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/news_project.dart';
import 'package:tj_pro/news/project_handoff.dart';
import 'package:tj_pro/services/asset_download_service.dart';

Future<(int, int, Uint8List)> _fileRgba(File f) async {
  final bytes = await f.readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = data!.buffer.asUint8List();
  final w = img.width;
  final h = img.height;
  img.dispose();
  return (w, h, px);
}

/// RGBA at (x, y) of a raw-RGBA image [w] wide.
(int, int, int, int) _at(Uint8List px, int w, int x, int y) {
  final i = (y * w + x) * 4;
  return (px[i], px[i + 1], px[i + 2], px[i + 3]);
}

bool _hasPixelInRect(
  Uint8List px,
  int w,
  ui.Rect r,
  bool Function(int r, int g, int b, int a) matches,
) {
  final x0 = r.left.floor().clamp(0, w - 1);
  final x1 = r.right.ceil().clamp(0, w - 1);
  final h = px.length ~/ (w * 4);
  final y0 = r.top.floor().clamp(0, h - 1);
  final y1 = r.bottom.ceil().clamp(0, h - 1);
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final (rr, gg, bb, aa) = _at(px, w, x, y);
      if (matches(rr, gg, bb, aa)) return true;
    }
  }
  return false;
}

ParityAssets _assetsFor(ParityVariant variant) {
  final g = ParityGeometry(1080, 1920, variant: variant);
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

/// A solid-colour PNG file (the fake imported capsule image).
Future<File> _solidPng(
  Directory dir,
  String name,
  int argb,
  int w,
  int h,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = ui.Color(argb),
  );
  final img = await recorder.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes!.buffer.asUint8List());
  return file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('capsule styles — defaults stay historic', () {
    test('old JSON without the new keys resolves per variant', () {
      final preset = ChannelPreset.fromJson({});
      expect(preset.capsuleStyleId, '');
      expect(preset.capsuleImagePath, isNull);
      // Default preset is final3.
      expect(preset.finalIs3Ribbon, isTrue);
      expect(preset.resolvedCapsuleStyle, CapsuleStyleDef.blackSolid);
      final classic = ChannelPreset.fromJson({
        'finalVariant': kFinalVariantClassic2,
      });
      expect(
        classic.resolvedCapsuleStyle,
        CapsuleStyleDef.blackGold,
      );
      // An unknown id also falls back to the variant default.
      final unknown = ChannelPreset.fromJson({
        'capsuleStyleId': 'nope',
      });
      expect(unknown.resolvedCapsuleStyle, CapsuleStyleDef.blackSolid);
    });

    test('default bar PNG: final3 solid black, classic2 black + gold',
        () async {
      final dir = await Directory.systemTemp.createTemp('capsule_bar');
      try {
        for (final variant in ParityVariant.values) {
          final g = ParityGeometry(1080, 1920, variant: variant);
          final bar = await renderParityCapsuleBar(dir: dir, g: g);
          final (w, _, px) = await _fileRgba(bar);
          final cap = g.capsule;
          final cx = cap.center.dx.round();
          final cy = cap.center.dy.round();
          final (r, gg, b, a) = _at(px, w, cx, cy);
          if (variant == ParityVariant.final3) {
            expect(
              (r, gg, b, a),
              (0, 0, 0, 255),
              reason: 'final3 centre must stay solid black',
            );
          } else {
            expect(
              (r, gg, b, a),
              (0, 0, 0, 170),
              reason: 'classic2 centre must stay 0xAA000000',
            );
            // Gold top line: 4 px strip at the capsule's top.
            final (gr, ggg, gb, ga) =
                _at(px, w, cx, cap.top.round() + 2);
            expect(
              (gr, ggg, gb, ga),
              (0xF5, 0xC5, 0x42, 255),
              reason: 'classic2 keeps its gold top line',
            );
          }
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('default command string: fontcolor=white, same flip windows',
        () {
      final start = DateTime(2026, 11, 26, 10, 30);
      final cmd = buildParityTemplateCommand(
        input: '/in.mp4',
        output: '/out.mp4',
        assets: _assetsFor(ParityVariant.final3),
        logoFramesDir: '/frames',
        clockFontFile: '/font.ttf',
        exportStart: start,
      );
      expect(cmd, contains('fontcolor=white'));
      expect(cmd, isNot(contains('fontcolor=0x')));
      expect(cmd, contains("enable='gte(mod(t-0\\,6)\\,3)'"));
      final classic = buildParityTemplateCommand(
        input: '/in.mp4',
        output: '/out.mp4',
        assets: _assetsFor(ParityVariant.classic2),
        logoFramesDir: '/frames',
        clockFontFile: '/font.ttf',
        exportStart: start,
      );
      expect(classic, contains('fontcolor=white'));
      expect(classic, contains("enable='lt(mod(t-0\\,6)\\,3)'"));
      // Explicit white == omitted (the default).
      final explicit = buildParityTemplateCommand(
        input: '/in.mp4',
        output: '/out.mp4',
        assets: _assetsFor(ParityVariant.final3),
        logoFramesDir: '/frames',
        clockFontFile: '/font.ttf',
        exportStart: start,
        capsuleTextColor: 0xFFFFFFFF,
      );
      expect(explicit, cmd);
    });
  });

  group('capsule styles — a picked style applies', () {
    test('every built-in: bar centre == bg, command has text colour',
        () async {
      final dir = await Directory.systemTemp.createTemp('capsule_styles');
      final start = DateTime(2026, 11, 26, 10, 30);
      try {
        for (final style in CapsuleStyleDef.builtIns) {
          for (final variant in ParityVariant.values) {
            final g = ParityGeometry(1080, 1920, variant: variant);
            final bar = await renderParityCapsuleBar(
              dir: dir,
              g: g,
              style: style,
            );
            final (w, _, px) = await _fileRgba(bar);
            final cap = g.capsule;
            final (r, gg, b, a) = _at(
              px,
              w,
              cap.center.dx.round(),
              cap.center.dy.round(),
            );
            final bg = style.bgColor;
            expect(
              (r, gg, b, a),
              (
                (bg >> 16) & 0xFF,
                (bg >> 8) & 0xFF,
                bg & 0xFF,
                (bg >> 24) & 0xFF,
              ),
              reason: '${style.id} on $variant',
            );
          }
          final cmd = buildParityTemplateCommand(
            input: '/in.mp4',
            output: '/out.mp4',
            assets: _assetsFor(ParityVariant.final3),
            logoFramesDir: '/frames',
            clockFontFile: '/font.ttf',
            exportStart: start,
            capsuleTextColor: style.textColor,
          );
          if (style.textColor == 0xFFFFFFFF) {
            expect(cmd, contains('fontcolor=white'));
          } else {
            final hex = (style.textColor & 0xFFFFFF)
                .toRadixString(16)
                .padLeft(6, '0')
                .toUpperCase();
            expect(cmd, contains('fontcolor=0x$hex'));
          }
        }
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('date face renders in the style text colour', () async {
      // The Urdu date renders no glyphs at all in the test
      // environment (no Arabic font) — load the subsetted
      // Noto Naskh fixture under the Kasheeda family name so
      // the date face actually draws.
      final loader = FontLoader(AssetDownloadService.kasheedaFamily);
      loader.addFont(
        File('test/fixtures/NotoNaskhArabic-Bold-subset.ttf')
            .readAsBytes()
            .then((b) => ByteData.view(b.buffer)),
      );
      await loader.load();
      final dir = await Directory.systemTemp.createTemp('capsule_date');
      try {
        final now = DateTime(2026, 11, 30, 10, 30);
        // White text (default): white glyph pixels in the capsule.
        final g = ParityGeometry(1080, 1920, variant: ParityVariant.final3);
        final white = await renderParityCapsuleDate(
          dir: dir,
          g: g,
          now: now,
          fontReady: true,
        );
        final (w, _, whitePx) = await _fileRgba(white);
        expect(
          _hasPixelInRect(
            whitePx,
            w,
            g.capsule,
            (r, gg, b, a) => a > 200 && r > 200 && gg > 200 && b > 200,
          ),
          isTrue,
          reason: 'white date glyphs present',
        );
        // Black text (yellow style): black glyph pixels instead.
        final black = await renderParityCapsuleDate(
          dir: dir,
          g: g,
          now: now,
          fontReady: true,
          textColor: 0xFF000000,
        );
        final (_, _, blackPx) = await _fileRgba(black);
        expect(
          _hasPixelInRect(
            blackPx,
            w,
            g.capsule,
            (r, gg, b, a) => a > 200 && r < 55 && gg < 55 && b < 55,
          ),
          isTrue,
          reason: 'black date glyphs present',
        );
        expect(
          _hasPixelInRect(
            blackPx,
            w,
            g.capsule,
            (r, gg, b, a) => a > 200 && r > 200 && gg > 200 && b > 200,
          ),
          isFalse,
          reason: 'no white glyphs when the text is black',
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('capsule styles — custom image import', () {
    test('missing image file falls back to the built-in style',
        () async {
      final dir = await Directory.systemTemp.createTemp('capsule_missing');
      try {
        final preset = ChannelPreset.nigraanTv()
          ..capsuleStyleId = 'custom'
          ..capsuleImagePath = '${dir.path}/does_not_exist.png';
        final assets = await renderParityAssets(
          dir: dir,
          preset: preset,
          width: 1080,
          height: 1920,
          now: DateTime(2026, 11, 30, 10, 30),
          fontReady: false,
        );
        final (w, _, px) = await _fileRgba(assets.capBar);
        final cap = assets.geometry.capsule;
        // final3 design default: solid black.
        expect(
          _at(px, w, cap.center.dx.round(), cap.center.dy.round()),
          (0, 0, 0, 255),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('a real PNG renders its own pixels in the bar', () async {
      final dir = await Directory.systemTemp.createTemp('capsule_custom');
      try {
        final image = await _solidPng(dir, 'capsule.png', 0xFFFF0000, 200, 40);
        final preset = ChannelPreset.nigraanTv()
          ..capsuleStyleId = 'custom'
          ..capsuleImagePath = image.path;
        final assets = await renderParityAssets(
          dir: dir,
          preset: preset,
          width: 1080,
          height: 1920,
          now: DateTime(2026, 11, 30, 10, 30),
          fontReady: false,
        );
        final (w, _, px) = await _fileRgba(assets.capBar);
        final cap = assets.geometry.capsule;
        expect(
          _at(px, w, cap.center.dx.round(), cap.center.dy.round()),
          (255, 0, 0, 255),
          reason: 'the imported red image fills the capsule',
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('capsule styles — persistence', () {
    test('JSON round-trip preserves style id + image path', () {
      final preset = ChannelPreset.nigraanTv()
        ..capsuleStyleId = 'yellow'
        ..capsuleImagePath = '/docs/news_capsules/capsule_1.png'
        ..capsuleImageSourcePath = '/gallery/pick.png';
      final restored = ChannelPreset.fromJson(preset.toJson());
      expect(restored.capsuleStyleId, 'yellow');
      expect(restored.capsuleImagePath, '/docs/news_capsules/capsule_1.png');
      expect(restored.capsuleImageSourcePath, '/gallery/pick.png');
      // The effective-preset clone (preview == export) carries them.
      final project = NewsProject.create();
      final effective = effectivePresetFor(project: project, preset: preset);
      expect(effective.capsuleStyleId, 'yellow');
      expect(effective.capsuleImagePath, '/docs/news_capsules/capsule_1.png');
      expect(effective.resolvedCapsuleStyle.id, 'custom');
    });

    test('flip timing is identical for every style', () {
      final start = DateTime(2026, 11, 26, 10, 30);
      String cmdFor(int textColor) => buildParityTemplateCommand(
            input: '/in.mp4',
            output: '/out.mp4',
            assets: _assetsFor(ParityVariant.final3),
            logoFramesDir: '/frames',
            clockFontFile: '/font.ttf',
            exportStart: start,
            capsuleTextColor: textColor,
          );
      final baseline = cmdFor(0xFFFFFFFF);
      for (final style in CapsuleStyleDef.builtIns) {
        final cmd = cmdFor(style.textColor);
        // Same enable windows — only the fontcolor differs.
        expect(
          cmd.contains("enable='gte(mod(t-0\\,6)\\,3)'"),
          isTrue,
          reason: '${style.id} keeps the final3 flip window',
        );
        expect(
          cmd.replaceAll(RegExp(r'fontcolor=[^:]*'), 'fontcolor=X'),
          baseline.replaceAll(RegExp(r'fontcolor=[^:]*'), 'fontcolor=X'),
          reason: '${style.id} changes nothing but the text colour',
        );
      }
    });
  });
}
