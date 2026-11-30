/// 3D LOGO IMPORT (v1.32.0) — generic detection proofs.
///
/// The Pehchan-style logo (blue top, red middle, cream badge
/// hanging below, green background) is only the EXAMPLE that
/// drove the design: the tests prove the detector is generic
/// — 3 parts there, 5 parts for five coloured circles, 2 for
/// two same-colour circles, 1 (fallback) for a one-colour
/// logo, 0 for a transparent image. No part count is ever
/// hardcoded in the implementation, and none is here either
/// beyond what the synthetic image actually contains.
///
/// Also covered: the setup prompt's choices, the per-part
/// tilt (angleOffsetDeg) in the angle math / variant key /
/// JSON, and the compact panel — every control present in
/// one fixed layout, no ScrollView, no overflow.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tj_pro/logo/logo_3d_import.dart';
import 'package:tj_pro/logo/logo_3d_parts_panel.dart';
import 'package:tj_pro/news/logo_parts.dart';
import 'package:tj_pro/services/logo_key_service.dart';
import 'package:tj_pro/services/logo_parts_service.dart';

/// A Pehchan-STYLE logo (example only): green background,
/// blue panel on top, red panel in the middle, white text
/// bars inside both panels, a cream badge hanging below the
/// red panel with black letters on it.
img.Image _pehchanStyleLogo() {
  final image = img.Image(width: 200, height: 240);
  img.fill(image, color: img.ColorRgb8(0, 180, 0));
  img.fillRect(
    image,
    x1: 10,
    y1: 10,
    x2: 189,
    y2: 100,
    color: img.ColorRgb8(30, 80, 200),
  );
  img.fillRect(
    image,
    x1: 10,
    y1: 105,
    x2: 189,
    y2: 190,
    color: img.ColorRgb8(220, 30, 30),
  );
  img.fillRect(
    image,
    x1: 30,
    y1: 40,
    x2: 170,
    y2: 55,
    color: img.ColorRgb8(255, 255, 255),
  );
  img.fillRect(
    image,
    x1: 30,
    y1: 130,
    x2: 170,
    y2: 145,
    color: img.ColorRgb8(255, 255, 255),
  );
  img.fillRect(
    image,
    x1: 70,
    y1: 185,
    x2: 130,
    y2: 230,
    color: img.ColorRgb8(240, 230, 200),
  );
  img.fillRect(
    image,
    x1: 90,
    y1: 200,
    x2: 110,
    y2: 215,
    color: img.ColorRgb8(20, 20, 20),
  );
  return image;
}

Uint8List _rgba(img.Image image) =>
    image.getBytes(order: img.ChannelOrder.rgba);

Uint8List _keyedGreen(img.Image image) => LogoKeyService.keyOutColor(
      _rgba(image),
      image.width,
      image.height,
      keyArgb: 0xFF00B400,
      tolerance: 0.12,
    );

/// Widget tests pump with the "Ahem" test font, whose every
/// glyph is exactly 1 em wide — about 1.4x wider than the
/// Roboto the app really renders. A 0.7 text scale brings the
/// test's glyph widths back to realistic (still slightly
/// wider than Roboto) so "fits in one fixed panel" is
/// verified at real-world widths, not test-font widths.
const double _kTestTextScale = 0.7;

Widget _scaledForTest(Widget child) => MediaQuery(
      data: const MediaQueryData(
        textScaler: TextScaler.linear(_kTestTextScale),
      ),
      child: child,
    );

void main() {
  group('generic detection', () {
    test('example-style logo: 3 parts (blue, red, badge), green gone',
        () {
      final logo = _pehchanStyleLogo();
      final parts = detectLogoParts(
        rgba: _rgba(logo),
        keyedRgba: _keyedGreen(logo),
        width: logo.width,
        height: logo.height,
      );
      expect(parts.length, 3);
      // The three parts sit in three different bands.
      final bands = parts.map((p) => p.box.y).toList()..sort();
      expect(bands[0], inInclusiveRange(0.0, 0.1)); // blue top
      expect(bands[1], inInclusiveRange(0.4, 0.5)); // red middle
      expect(bands[2], inInclusiveRange(0.7, 0.85)); // badge below
      // The badge hangs below the red panel (past 95% height).
      final badge =
          parts.reduce((a, b) => a.box.y > b.box.y ? a : b);
      expect(badge.box.y + badge.box.h, greaterThan(0.94));
      // No part is the green background.
      for (final part in parts) {
        final c = part.colorArgb;
        if (c == null) continue;
        final g = (c >> 8) & 0xFF;
        final r = (c >> 16) & 0xFF;
        expect(g > 150 && r < 100, isFalse);
      }
    });

    test('five different-colour circles become five parts', () {
      final image = img.Image(width: 300, height: 120);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      const colors = [
        (30, 250, 30, 30), // red
        (90, 230, 200, 30), // yellow
        (150, 30, 200, 30), // green
        (210, 30, 80, 200), // blue
        (270, 180, 30, 220), // purple
      ];
      for (final (x, r, g, b) in colors) {
        img.fillCircle(
          image,
          x: x,
          y: 60,
          radius: 24,
          color: img.ColorRgb8(r, g, b),
        );
      }
      final keyed = LogoKeyService.keyOutColor(
        _rgba(image),
        image.width,
        image.height,
        keyArgb: 0xFFFFFFFF,
        tolerance: 0.12,
      );
      final parts = detectLogoParts(
        rgba: _rgba(image),
        keyedRgba: keyed,
        width: image.width,
        height: image.height,
      );
      expect(parts.length, 5);
    });

    test('two same-colour circles become two parts', () {
      final image = img.Image(width: 200, height: 100);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      for (final x in [50, 150]) {
        img.fillCircle(
          image,
          x: x,
          y: 50,
          radius: 25,
          color: img.ColorRgb8(30, 80, 200),
        );
      }
      final keyed = LogoKeyService.keyOutColor(
        _rgba(image),
        image.width,
        image.height,
        keyArgb: 0xFFFFFFFF,
        tolerance: 0.12,
      );
      final parts = detectLogoParts(
        rgba: _rgba(image),
        keyedRgba: keyed,
        width: image.width,
        height: image.height,
      );
      expect(parts.length, 2);
    });

    test('a one-colour logo falls back to the box proposal', () {
      final image = img.Image(width: 100, height: 100);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      img.fillRect(
        image,
        x1: 20,
        y1: 20,
        x2: 79,
        y2: 79,
        color: img.ColorRgb8(20, 20, 20),
      );
      final keyed = LogoKeyService.keyOutColor(
        _rgba(image),
        image.width,
        image.height,
        keyArgb: 0xFFFFFFFF,
        tolerance: 0.12,
      );
      final parts = detectLogoParts(
        rgba: _rgba(image),
        keyedRgba: keyed,
        width: image.width,
        height: image.height,
      );
      expect(parts.length, 1);
    });

    test('a transparent image detects nothing', () {
      final image = img.Image(width: 50, height: 50);
      final parts = detectLogoParts(
        rgba: _rgba(image),
        width: image.width,
        height: image.height,
      );
      expect(parts, isEmpty);
    });

    test('"More parts" finds thinner colours than the default', () {
      final image = img.Image(width: 200, height: 100);
      img.fill(image, color: img.ColorRgb8(255, 255, 255));
      // A big blue field + a thin gold stripe touching it
      // (2 px tall ≈ 2.7% of the saturated pixels — below
      // the default 4% peak share). Touching, so the box
      // fallback sees ONE region.
      img.fillRect(
        image,
        x1: 10,
        y1: 10,
        x2: 189,
        y2: 80,
        color: img.ColorRgb8(30, 80, 200),
      );
      img.fillRect(
        image,
        x1: 10,
        y1: 81,
        x2: 189,
        y2: 82,
        color: img.ColorRgb8(220, 170, 30),
      );
      final keyed = LogoKeyService.keyOutColor(
        _rgba(image),
        image.width,
        image.height,
        keyArgb: 0xFFFFFFFF,
        tolerance: 0.12,
      );
      final few = detectLogoParts(
        rgba: _rgba(image),
        keyedRgba: keyed,
        width: image.width,
        height: image.height,
        minPeakShare: kLogo3dMinPeakShareFewer,
      );
      final more = detectLogoParts(
        rgba: _rgba(image),
        keyedRgba: keyed,
        width: image.width,
        height: image.height,
        minPeakShare: kLogo3dMinPeakShareMore,
      );
      expect(more.length, greaterThan(few.length));
    });
  });

  group('setup choice', () {
    List<LogoPart> parts() => logoPartsFromDetected(
          sourcePath: '/tmp/master.png',
          parts: [
            Logo3dDetectedPart(
              box: const LogoBox(x: 0, y: 0, w: 0.5, h: 0.5),
              colorArgb: 0xFF0000FF,
              share: 0.5,
            ),
            Logo3dDetectedPart(
              box: const LogoBox(x: 0, y: 0.5, w: 0.5, h: 0.5),
              colorArgb: 0xFFFF0000,
              share: 0.5,
            ),
          ],
        );

    test('all spins every part, counter-clockwise when asked', () {
      final out = applySetupChoice(
        parts(),
        const Logo3dSetupChoice(
          spin: Logo3dSpinChoice.all,
          direction: 'ccw',
        ),
      );
      expect(out.every((p) => p.rotate), isTrue);
      expect(out.every((p) => p.direction == 'ccw'), isTrue);
    });

    test('none holds every part still', () {
      final out = applySetupChoice(
        parts(),
        const Logo3dSetupChoice(
          spin: Logo3dSpinChoice.none,
          direction: 'cw',
        ),
      );
      expect(out.every((p) => !p.rotate), isTrue);
    });

    test('perPart also starts still (the user picks per part)', () {
      final out = applySetupChoice(
        parts(),
        const Logo3dSetupChoice(
          spin: Logo3dSpinChoice.perPart,
          direction: 'cw',
        ),
      );
      expect(out.every((p) => !p.rotate), isTrue);
    });
  });

  group('per-part tilt (angleOffsetDeg)', () {
    test('a still part sits at its tilt', () {
      final part = LogoPart(
        id: 'p',
        name: 'Part 1',
        sourcePath: '/tmp/m.png',
        box: const LogoBox(x: 0, y: 0, w: 0.5, h: 0.5),
        rotate: false,
        angleOffsetDeg: 90,
      );
      expect(
        LogoPartsService.partAngleAt(part, 0),
        closeTo(math.pi / 2, 1e-9),
      );
    });

    test('a spinning part spins around its tilt', () {
      final part = LogoPart(
        id: 'p',
        name: 'Part 1',
        sourcePath: '/tmp/m.png',
        box: const LogoBox(x: 0, y: 0, w: 0.5, h: 0.5),
        speedSec: 6,
        angleOffsetDeg: 90,
      );
      // t=0: tilt only. t=3s (half a 6s turn): tilt + 180°.
      expect(
        LogoPartsService.partAngleAt(part, 0),
        closeTo(math.pi / 2, 1e-9),
      );
      expect(
        LogoPartsService.partAngleAt(part, 3),
        closeTo(math.pi / 2 + math.pi, 1e-9),
      );
    });

    test('the variant key changes with the tilt', () {
      LogoPart part(double tilt) => LogoPart(
            id: 'p',
            name: 'Part 1',
            sourcePath: '/tmp/m.png',
            box: const LogoBox(x: 0, y: 0, w: 0.5, h: 0.5),
            angleOffsetDeg: tilt,
          );
      final a = logoPartsVariantKey(
        sourceStamp: 's',
        parts: [part(0)],
      );
      final b = logoPartsVariantKey(
        sourceStamp: 's',
        parts: [part(45)],
      );
      expect(a, isNot(b));
    });

    test('the tilt survives JSON', () {
      final part = LogoPart(
        id: 'p',
        name: 'Part 1',
        sourcePath: '/tmp/m.png',
        box: const LogoBox(x: 0, y: 0, w: 0.5, h: 0.5),
        angleOffsetDeg: 45,
      );
      final back = LogoPart.fromJson(part.toJson());
      expect(back.angleOffsetDeg, 45);
      // An old save without the field lands on 0 (no tilt).
      final old = LogoPart.fromJson({
        'id': 'p',
        'name': 'Part 1',
        'sourcePath': '/tmp/m.png',
        'box': {'x': 0, 'y': 0, 'w': 0.5, 'h': 0.5},
      });
      expect(old.angleOffsetDeg, 0);
    });
  });

  group('setup prompt', () {
    testWidgets('Keep all still returns none',
        (WidgetTester tester) async {
      Logo3dSetupChoice? result;
      await tester.pumpWidget(
        MaterialApp(
          home: _scaledForTest(
            Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    result = await showDialog<Logo3dSetupChoice>(
                      context: context,
                      builder: (_) => Logo3dSetupPrompt(
                        detected: const [
                          Logo3dDetectedPart(
                            box: LogoBox(x: 0, y: 0, w: 0.5, h: 0.5),
                            colorArgb: 0xFF0000FF,
                            share: 0.5,
                          ),
                          Logo3dDetectedPart(
                            box: LogoBox(x: 0, y: 0.5, w: 0.5, h: 0.5),
                            colorArgb: 0xFFFF0000,
                            share: 0.5,
                          ),
                        ],
                        backgroundNote:
                            'Background removed (solid colour).',
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Found 2 parts:'), findsOneWidget);
      await tester.tap(find.text('Keep all parts still'));
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(result?.spin, Logo3dSpinChoice.none);
    });
  });

  group('compact parts panel', () {
    List<LogoPart> panelParts() => logoPartsFromDetected(
          sourcePath: '/tmp/master.png',
          parts: const [
            Logo3dDetectedPart(
              box: LogoBox(x: 0.05, y: 0.04, w: 0.9, h: 0.38),
              colorArgb: 0xFF1E50C8,
              share: 0.45,
            ),
            Logo3dDetectedPart(
              box: LogoBox(x: 0.05, y: 0.44, w: 0.9, h: 0.36),
              colorArgb: 0xFFDC1E1E,
              share: 0.45,
            ),
            Logo3dDetectedPart(
              box: LogoBox(x: 0.35, y: 0.77, w: 0.3, h: 0.19),
              colorArgb: 0xFFF0E6C8,
              share: 0.1,
            ),
          ],
        );

    Future<void> pumpPanel(
      WidgetTester tester, {
      required ValueChanged<List<LogoPart>> onPartsChanged,
      VoidCallback? onSaveTemplate,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: _scaledForTest(
            Scaffold(
              body: SizedBox(
                width: 400,
                // 530 px: the panel gained the animation-mode row
                // (2026-11-30) on top of the 450 px manual-count
                // panel (measured 520 px at 0.7 text scale).
                height: 530,
                child: Logo3dPartsPanel(
                parts: panelParts(),
                detected: const [
                  Logo3dDetectedPart(
                    box: LogoBox(x: 0.05, y: 0.04, w: 0.9, h: 0.38),
                    colorArgb: 0xFF1E50C8,
                    share: 0.45,
                  ),
                  Logo3dDetectedPart(
                    box: LogoBox(x: 0.05, y: 0.44, w: 0.9, h: 0.36),
                    colorArgb: 0xFFDC1E1E,
                    share: 0.45,
                  ),
                  Logo3dDetectedPart(
                    box: LogoBox(x: 0.35, y: 0.77, w: 0.3, h: 0.19),
                    colorArgb: 0xFFF0E6C8,
                    share: 0.1,
                  ),
                ],
                onPartsChanged: onPartsChanged,
                scene: LogoPartsScene(),
                onSceneChanged: (_) {},
                onRedetect: (_) {},
                onClose: () {},
                onSaveTemplate: onSaveTemplate,
                saveLabel: 'Save as template — 300 coins (7 days)',
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('every control is present in one fixed layout',
        (WidgetTester tester) async {
      await pumpPanel(tester, onPartsChanged: (_) {});
      // No ScrollView anywhere in the panel — the options
      // must all be visible without scrolling down.
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(find.byType(ListView), findsOneWidget); // part strip only
      // Part strip.
      expect(find.byKey(const Key('logo3dPartChip-part0')), findsOneWidget);
      expect(find.byKey(const Key('logo3dPartChip-part2')), findsOneWidget);
      // Rotate: slider + preset.
      expect(find.byKey(const Key('logo3dAngleSlider')), findsOneWidget);
      expect(
        find.byKey(const Key('logo3dAnglePreset-90')),
        findsOneWidget,
      );
      // Move: all four nudge buttons + scale slider.
      expect(find.byKey(const Key('logo3dNudgeUp')), findsOneWidget);
      expect(find.byKey(const Key('logo3dNudgeDown')), findsOneWidget);
      expect(find.byKey(const Key('logo3dNudgeLeft')), findsOneWidget);
      expect(find.byKey(const Key('logo3dNudgeRight')), findsOneWidget);
      expect(find.byKey(const Key('logo3dScaleSlider')), findsOneWidget);
      // Spin: switch + speed + direction.
      expect(find.byKey(const Key('logo3dSpinSwitch')), findsOneWidget);
      expect(find.byKey(const Key('logo3dSpeed-6.0')), findsOneWidget);
      expect(find.byKey(const Key('logo3dDirection-cw')), findsOneWidget);
      expect(find.byKey(const Key('logo3dDirection-ccw')), findsOneWidget);
      // Look + layer + save.
      expect(find.byKey(const Key('logo3dStyle-3d')), findsOneWidget);
      expect(find.byKey(const Key('logo3dMotion-swing')), findsOneWidget);
      expect(find.byKey(const Key('logo3dSplitButton')), findsOneWidget);
      expect(find.byKey(const Key('logo3dMergeButton')), findsOneWidget);
      expect(find.byKey(const Key('logo3dDeleteButton')), findsOneWidget);
      expect(
        find.byKey(const Key('logo3dSaveTemplateButton')),
        findsOneWidget,
      );
      // The fixed panel fits its 450 px box with no overflow.
      expect(tester.takeException(), isNull);
    });

    testWidgets('a preset tilt updates the part',
        (WidgetTester tester) async {
      List<LogoPart> latest = panelParts();
      await pumpPanel(
        tester,
        onPartsChanged: (parts) => latest = parts,
      );
      await tester.tap(find.byKey(const Key('logo3dAnglePreset-90')));
      await tester.pump();
      expect(latest.first.angleOffsetDeg, 90);
    });

    testWidgets('nudge up moves the selected part up',
        (WidgetTester tester) async {
      List<LogoPart> latest = panelParts();
      await pumpPanel(
        tester,
        onPartsChanged: (parts) => latest = parts,
      );
      final before = latest.first.box.y;
      await tester.tap(find.byKey(const Key('logo3dNudgeUp')));
      await tester.pump();
      expect(latest.first.box.y, lessThan(before));
    });

    testWidgets('save calls the host callback',
        (WidgetTester tester) async {
      var saved = false;
      await pumpPanel(
        tester,
        onPartsChanged: (_) {},
        onSaveTemplate: () => saved = true,
      );
      await tester.tap(find.byKey(const Key('logo3dSaveTemplateButton')));
      await tester.pump();
      expect(saved, isTrue);
    });
  });
}
