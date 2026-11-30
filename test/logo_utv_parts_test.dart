/// LOGO PARTS — UTV NEWS HD regression tests (v1.33.0 fix).
///
/// The user's complaint (2026-11-30, News Maker): the
/// "Suggest parts automatically" suggestion for his UTV NEWS
/// HD channel logo was "completely different" — it suggested
/// FIVE parts (U, T, V as separate letters, NEWS, HD) where
/// he wants THREE (UTV / News / HD), and the News Maker's
/// Rotate tab had no fixed per-part tilt control. The
/// v1.32.0 detector had the same letter-splitting behaviour.
///
/// Covered here, on a synthetic UTV-style logo (white
/// background; big "UTV" letters on top — U red, T blue, V
/// red, separate components; a blue strip below with white
/// "NEWS" bars; a small red "HD" box):
///   1. the old raw proposer still returns 5 boxes (the
///      wrong suggestion, documented — it is only the
///      detector's fallback now, never the suggestion);
///   2. the generic detector returns exactly 3 parts —
///      UTV (one word part), NEWS, HD;
///   3. the same 3 parts come back for a one-colour grey
///      version (fallback path + word grouping);
///   4. the manual count control ([adjustLogoPartsToCount])
///      turns 5 parts into 3 (UTV / NEWS / HD), splits 3
///      into 5, and clamps;
///   5. merge/split keep a part's fixed tilt;
///   6. the parts panel's count stepper reports the new
///      count (widget test).
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tj_pro/logo/logo_3d_import.dart';
import 'package:tj_pro/logo/logo_3d_parts_panel.dart';
import 'package:tj_pro/news/logo_parts.dart';
import 'package:tj_pro/services/logo_key_service.dart';

Uint8List _rgba(img.Image image) =>
    image.getBytes(order: img.ChannelOrder.rgba);

/// UTV NEWS HD, modelled on the user's screenshot. Set
/// [grey] to draw every element in one grey tone (the
/// fallback path: no colour to split on).
img.Image _utvStyleLogo({bool grey = false}) {
  final red = grey ? (120, 120, 120) : (220, 30, 30);
  final blue = grey ? (120, 120, 120) : (30, 80, 200);
  final image = img.Image(width: 200, height: 160);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  // U (red, with notch).
  img.fillRect(image, x1: 10, y1: 10, x2: 52, y2: 72,
      color: img.ColorRgb8(red.$1, red.$2, red.$3));
  img.fillRect(image, x1: 22, y1: 10, x2: 40, y2: 55,
      color: img.ColorRgb8(255, 255, 255));
  // T (blue): top bar + stem.
  img.fillRect(image, x1: 62, y1: 10, x2: 110, y2: 26,
      color: img.ColorRgb8(blue.$1, blue.$2, blue.$3));
  img.fillRect(image, x1: 80, y1: 26, x2: 92, y2: 72,
      color: img.ColorRgb8(blue.$1, blue.$2, blue.$3));
  // V (red): two bars joined at the bottom.
  img.fillRect(image, x1: 120, y1: 10, x2: 133, y2: 72,
      color: img.ColorRgb8(red.$1, red.$2, red.$3));
  img.fillRect(image, x1: 139, y1: 10, x2: 152, y2: 72,
      color: img.ColorRgb8(red.$1, red.$2, red.$3));
  img.fillRect(image, x1: 120, y1: 58, x2: 152, y2: 72,
      color: img.ColorRgb8(red.$1, red.$2, red.$3));
  // NEWS strip (blue) with white letter bars.
  img.fillRect(image, x1: 10, y1: 84, x2: 138, y2: 118,
      color: img.ColorRgb8(blue.$1, blue.$2, blue.$3));
  for (final x in [22, 44, 66, 88]) {
    img.fillRect(image, x1: x, y1: 90, x2: x + 8, y2: 112,
        color: img.ColorRgb8(255, 255, 255));
  }
  // HD box (red) with white bars.
  img.fillRect(image, x1: 146, y1: 84, x2: 190, y2: 118,
      color: img.ColorRgb8(red.$1, red.$2, red.$3));
  for (final x in [154, 170]) {
    img.fillRect(image, x1: x, y1: 90, x2: x + 6, y2: 112,
        color: img.ColorRgb8(255, 255, 255));
  }
  return image;
}

List<LogoPart> _detectedParts(img.Image logo) {
  final keyed = LogoKeyService.keyOutColor(
    _rgba(logo),
    logo.width,
    logo.height,
    keyArgb: 0xFFFFFFFF,
    tolerance: 0.12,
  );
  final detected = detectLogoParts(
    rgba: _rgba(logo),
    keyedRgba: keyed,
    width: logo.width,
    height: logo.height,
  );
  return logoPartsFromDetected(
    sourcePath: '/tmp/master.png',
    parts: detected,
  );
}

void main() {
  group('UTV-style logo detection', () {
    test('old raw proposer suggests 5 (the wrong suggestion)', () {
      final logo = _utvStyleLogo();
      final boxes = proposeLogoBoxes(
        rgba: _rgba(logo),
        width: logo.width,
        height: logo.height,
      );
      // U, T, V as three separate letter parts + NEWS + HD.
      expect(boxes.length, 5);
    });

    test('generic detector suggests 3: UTV / NEWS / HD', () {
      final logo = _utvStyleLogo();
      final parts = _detectedParts(logo);
      expect(parts.length, 3);
      // One wide word part on top (UTV), two parts below.
      final top = parts.where((p) => p.box.y < 0.3).toList();
      final bottom = parts.where((p) => p.box.y >= 0.3).toList();
      expect(top.length, 1);
      expect(top.single.box.w, greaterThan(0.6));
      expect(bottom.length, 2);
    });

    test('grey version (fallback path) also suggests 3', () {
      final logo = _utvStyleLogo(grey: true);
      final parts = _detectedParts(logo);
      expect(parts.length, 3);
    });
  });

  group('manual part count', () {
    test('5 raw parts adjust down to 3: UTV / NEWS / HD', () {
      final logo = _utvStyleLogo();
      final raw = logoPartsFromBoxes(
        sourcePath: '/tmp/master.png',
        boxes: proposeLogoBoxes(
          rgba: _rgba(logo),
          width: logo.width,
          height: logo.height,
        ),
      );
      expect(raw.length, 5);
      final adjusted = adjustLogoPartsToCount(raw, 3);
      expect(adjusted.length, 3);
      final top = adjusted.where((p) => p.box.y < 0.3).toList();
      expect(top.length, 1);
      expect(top.single.box.w, greaterThan(0.6));
    });

    test('3 parts adjust up to 5 by splitting the biggest', () {
      final parts = _detectedParts(_utvStyleLogo());
      expect(parts.length, 3);
      final adjusted = adjustLogoPartsToCount(parts, 5);
      expect(adjusted.length, 5);
    });

    test('count clamps: 0 -> 1, 99 -> 12, empty stays empty', () {
      final parts = _detectedParts(_utvStyleLogo());
      expect(adjustLogoPartsToCount(parts, 0).length, 1);
      expect(adjustLogoPartsToCount(parts, 99).length, 12);
      expect(adjustLogoPartsToCount(const [], 3), isEmpty);
    });

    test('merge keeps the first part tilt, split keeps the tilt',
        () {
      final a = LogoPart(
        id: 'a',
        name: 'A',
        sourcePath: '/tmp/master.png',
        box: const LogoBox(x: 0.05, y: 0.05, w: 0.2, h: 0.4),
        angleOffsetDeg: 30,
      );
      final b = LogoPart(
        id: 'b',
        name: 'B',
        sourcePath: '/tmp/master.png',
        box: const LogoBox(x: 0.3, y: 0.05, w: 0.2, h: 0.4),
        angleOffsetDeg: -10,
      );
      expect(mergeLogoParts(a, b).angleOffsetDeg, 30);
      final halves = splitLogoPart(a);
      expect(halves.length, 2);
      expect(halves[0].angleOffsetDeg, 30);
      expect(halves[1].angleOffsetDeg, 30);
    });
  });

  group('parts panel count stepper', () {
    const textScale = 0.7;

    Future<void> pumpPanel(
      WidgetTester tester, {
      required List<LogoPart> parts,
      required List<Logo3dDetectedPart> detected,
      required ValueChanged<List<LogoPart>> onPartsChanged,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              textScaler: TextScaler.linear(textScale),
            ),
            child: Scaffold(
              body: SizedBox(
                width: 400,
                height: 530,
                child: Logo3dPartsPanel(
                  parts: parts,
                  detected: detected,
                  scene: LogoPartsScene(),
                  onSceneChanged: (_) {},
                  onPartsChanged: onPartsChanged,
                  onRedetect: (_) {},
                  onClose: () {},
                  onSaveTemplate: () {},
                  saveLabel: 'Save as template — 300 coins (7 days)',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('minus twice turns 5 parts into 3',
        (WidgetTester tester) async {
      final logo = _utvStyleLogo();
      final raw = logoPartsFromBoxes(
        sourcePath: '/tmp/master.png',
        boxes: proposeLogoBoxes(
          rgba: _rgba(logo),
          width: logo.width,
          height: logo.height,
        ),
      );
      expect(raw.length, 5);
      var latest = raw;
      await pumpPanel(
        tester,
        parts: raw,
        detected: const [
          Logo3dDetectedPart(
            box: LogoBox(x: 0.04, y: 0.06, w: 0.23, h: 0.41),
            colorArgb: 0xFFDC1E1E,
            share: 0.18,
          ),
          Logo3dDetectedPart(
            box: LogoBox(x: 0.30, y: 0.06, w: 0.26, h: 0.41),
            colorArgb: 0xFF1E50C8,
            share: 0.14,
          ),
          Logo3dDetectedPart(
            box: LogoBox(x: 0.59, y: 0.06, w: 0.18, h: 0.41),
            colorArgb: 0xFFDC1E1E,
            share: 0.18,
          ),
          Logo3dDetectedPart(
            box: LogoBox(x: 0.04, y: 0.52, w: 0.66, h: 0.23),
            colorArgb: 0xFF1E50C8,
            share: 0.37,
          ),
          Logo3dDetectedPart(
            box: LogoBox(x: 0.72, y: 0.52, w: 0.24, h: 0.23),
            colorArgb: 0xFFDC1E1E,
            share: 0.12,
          ),
        ],
        onPartsChanged: (parts) => latest = parts,
      );
      expect(
        find.byKey(const Key('logo3dPartsCountMinus')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('logo3dPartsCountMinus')));
      await tester.pump();
      expect(latest.length, 4);
      await tester.tap(find.byKey(const Key('logo3dPartsCountMinus')));
      await tester.pump();
      expect(latest.length, 3);
      // The three parts are UTV (wide, on top), NEWS, HD.
      final top = latest.where((p) => p.box.y < 0.3).toList();
      expect(top.length, 1);
      expect(top.single.box.w, greaterThan(0.6));
      expect(tester.takeException(), isNull);
    });
  });
}
