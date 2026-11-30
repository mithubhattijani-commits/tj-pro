/// Logo ANIMATION MODE (2026-11-30) — the user's choice,
/// made AFTER the parts are set: the whole logo as the 3D
/// CUBE, or from the FRONT with the parts turning ONE BY
/// ONE, each part flipping up/down in its own turn of the
/// 12 s loop. Pure-model + painter-geometry tests, plus the
/// Logo Maker panel's mode chips (widget test).
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tj_pro/logo/logo_3d_import.dart';
import 'package:tj_pro/logo/logo_3d_parts_panel.dart';
import 'package:tj_pro/news/logo_parts.dart';
import 'package:tj_pro/services/logo_parts_service.dart';

LogoPart _part(String id, {bool rotate = true, String direction = 'cw'}) =>
    LogoPart(
      id: id,
      name: id,
      sourcePath: '/tmp/master.png',
      box: const LogoBox(x: 0, y: 0, w: 1, h: 0.3),
      rotate: rotate,
      direction: direction,
    );

void main() {
  group('animation mode model', () {
    test('normalize: each mode stays, everything else is all', () {
      expect(normalizeLogoAnimMode('cube'), kLogoAnimModeCube);
      expect(normalizeLogoAnimMode('front'), kLogoAnimModeFront);
      expect(normalizeLogoAnimMode('all'), kLogoAnimModeAll);
      expect(normalizeLogoAnimMode(null), kLogoAnimModeAll);
      expect(normalizeLogoAnimMode('bogus'), kLogoAnimModeAll);
    });

    test('default scene is all (the Builds 1–3 animation)', () {
      expect(LogoPartsScene().animationMode, kLogoAnimModeAll);
    });

    test('scene JSON round-trips the cube mode', () {
      final scene = LogoPartsScene(animationMode: kLogoAnimModeCube);
      final back = LogoPartsScene.fromJson(scene.toJson());
      expect(back.animationMode, kLogoAnimModeCube);
      expect(back, scene);
    });

    test('a pre-choice save (no mode field) reads as all', () {
      final back = LogoPartsScene.fromJson({'glowOn': false});
      expect(back.animationMode, kLogoAnimModeAll);
    });

    test('the mode survives the paid-save payload', () {
      final parts = [_part('p0')];
      final scene = LogoPartsScene(animationMode: kLogoAnimModeCube);
      final back = decodeLogoPartsSave(encodeLogoPartsSave(parts, scene));
      expect(back.scene.animationMode, kLogoAnimModeCube);
      expect(back.parts.length, 1);
    });

    test('logoPartsAnimateAsParts follows parts + mode', () {
      final parts = [_part('p0')];
      expect(logoPartsAnimateAsParts(const [], null), isFalse);
      // Null scene = the default 'all' — parts animate.
      expect(logoPartsAnimateAsParts(parts, null), isTrue);
      expect(
        logoPartsAnimateAsParts(parts, LogoPartsScene()),
        isTrue,
      );
      expect(
        logoPartsAnimateAsParts(
          parts,
          LogoPartsScene(animationMode: kLogoAnimModeFront),
        ),
        isTrue,
      );
      expect(
        logoPartsAnimateAsParts(
          parts,
          LogoPartsScene(animationMode: kLogoAnimModeCube),
        ),
        isFalse,
      );
      expect(logoPartsAnimateAsParts(const [], LogoPartsScene()), isFalse);
    });

    test('the frame-cache variant key changes with the mode', () {
      final parts = [_part('p0')];
      final front = logoPartsVariantKey(
        sourceStamp: 's',
        parts: parts,
        scene: LogoPartsScene(),
      );
      final cube = logoPartsVariantKey(
        sourceStamp: 's',
        parts: parts,
        scene: LogoPartsScene(animationMode: kLogoAnimModeCube),
      );
      expect(cube, isNot(front));
      expect(
        logoPartsVariantKey(
          sourceStamp: 's',
          parts: parts,
          scene: LogoPartsScene(),
        ),
        front,
      );
    });
  });

  group('sequential flip angle', () {
    // Three parts → 4 s slots: [0,4) UTV, [4,8) News, [8,12) HD.
    final parts = [_part('utv'), _part('news'), _part('hd')];

    test('each part flips once in its own slot, still outside it', () {
      expect(LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 0), 0);
      expect(
        LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 2),
        closeTo(math.pi, 1e-9),
      );
      expect(LogoPartsService.partSequentialFlipAt(parts[1], 1, 3, 2), 0);
      expect(LogoPartsService.partSequentialFlipAt(parts[2], 2, 3, 2), 0);
      expect(LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 6), 0);
      expect(
        LogoPartsService.partSequentialFlipAt(parts[1], 1, 3, 6),
        closeTo(math.pi, 1e-9),
      );
      expect(
        LogoPartsService.partSequentialFlipAt(parts[2], 2, 3, 10),
        closeTo(math.pi, 1e-9),
      );
    });

    test('the slot boundary is seamless (2pi on one side, 0 after)', () {
      final justBefore =
          LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 3.99);
      expect(justBefore, greaterThan(6.2));
      expect(justBefore, lessThanOrEqualTo(2 * math.pi));
      expect(LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 4), 0);
    });

    test('the loop wraps: t=12 is t=0', () {
      expect(LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 12), 0);
      expect(
        LogoPartsService.partSequentialFlipAt(parts[0], 0, 3, 14),
        closeTo(math.pi, 1e-9),
      );
    });

    test('a still part never flips — its slot stays a pause', () {
      final still = _part('still', rotate: false);
      expect(LogoPartsService.partSequentialFlipAt(still, 0, 3, 2), 0);
      expect(LogoPartsService.partSequentialFlipAt(still, 0, 1, 6), 0);
    });

    test('ccw flips the other way', () {
      final ccw = _part('ccw', direction: 'ccw');
      expect(
        LogoPartsService.partSequentialFlipAt(ccw, 0, 3, 2),
        closeTo(-math.pi, 1e-9),
      );
    });

    test('one part owns the whole loop', () {
      expect(
        LogoPartsService.partSequentialFlipAt(parts[0], 0, 1, 6),
        closeTo(math.pi, 1e-9),
      );
    });

    test('bad index / count never flips', () {
      expect(LogoPartsService.partSequentialFlipAt(parts[0], 3, 3, 2), 0);
      expect(LogoPartsService.partSequentialFlipAt(parts[0], -1, 3, 2), 0);
      expect(LogoPartsService.partSequentialFlipAt(parts[0], 0, 0, 2), 0);
    });
  });

  group('up/down flip geometry', () {
    const size = ui.Size(100, 100);
    const box = LogoBox(x: 0.25, y: 0.25, w: 0.5, h: 0.5);

    test('angle 0 is the box rect, with or without the flip', () {
      final flat = logoPart3DBoxCorners(size: size, box: box, angle: 0);
      final flip =
          logoPart3DBoxCorners(size: size, box: box, angle: 0, aroundX: true);
      for (var i = 0; i < 4; i++) {
        expect(flat[i].dx, closeTo(flip[i].dx, 1e-9));
        expect(flat[i].dy, closeTo(flip[i].dy, 1e-9));
      }
      expect(flat[0], const ui.Offset(25, 25));
      expect(flat[2], const ui.Offset(75, 75));
    });

    test('at 90 degrees the flip is edge-on as a HORIZONTAL line', () {
      final corners = logoPart3DBoxCorners(
        size: size,
        box: box,
        angle: math.pi / 2,
        aroundX: true,
      );
      // Every corner sits on the pivot's height (y = 50).
      for (final c in corners) {
        expect(c.dy, closeTo(50, 1e-9));
      }
      // ...and the line still has length (near/far perspective).
      final xs = corners.map((c) => c.dx);
      expect(xs.reduce(math.max) - xs.reduce(math.min), greaterThan(0));
    });

    test('at 180 degrees the flip swaps top and bottom', () {
      final corners = logoPart3DBoxCorners(
        size: size,
        box: box,
        angle: math.pi,
        aroundX: true,
      );
      expect(corners[0], const ui.Offset(25, 75));
      expect(corners[1], const ui.Offset(75, 75));
      expect(corners[2], const ui.Offset(75, 25));
      expect(corners[3], const ui.Offset(25, 25));
    });

    test('the old vertical turn is untouched (regression)', () {
      final corners = logoPart3DBoxCorners(
        size: size,
        box: box,
        angle: math.pi / 2,
      );
      // Edge-on as a VERTICAL line through the pivot (x = 50).
      for (final c in corners) {
        expect(c.dx, closeTo(50, 1e-9));
      }
    });

    test('a tilt turns the box in-plane before the flip', () {
      final corners = logoPart3DBoxCorners(
        size: size,
        box: box,
        angle: 0,
        aroundX: true,
        tiltRad: math.pi / 2,
      );
      // 90 degrees in-plane: TL takes TR's place, and so on.
      expect(corners[0], const ui.Offset(75, 25));
      expect(corners[1], const ui.Offset(75, 75));
      expect(corners[2], const ui.Offset(25, 75));
      expect(corners[3], const ui.Offset(25, 25));
    });
  });

  group('Logo Maker panel mode chips', () {
    List<LogoPart> panelParts() => [
          LogoPart(
            id: 'part0',
            name: 'UTV',
            sourcePath: '/tmp/master.png',
            box: const LogoBox(x: 0.05, y: 0.04, w: 0.9, h: 0.38),
          ),
          LogoPart(
            id: 'part1',
            name: 'News',
            sourcePath: '/tmp/master.png',
            box: const LogoBox(x: 0.05, y: 0.44, w: 0.9, h: 0.36),
          ),
          LogoPart(
            id: 'part2',
            name: 'HD',
            sourcePath: '/tmp/master.png',
            box: const LogoBox(x: 0.35, y: 0.77, w: 0.3, h: 0.19),
          ),
        ];

    Future<void> pumpPanel(
      WidgetTester tester, {
      required LogoPartsScene scene,
      required ValueChanged<LogoPartsScene> onSceneChanged,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              textScaler: TextScaler.linear(0.7),
            ),
            child: Scaffold(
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
                ],
                scene: scene,
                onSceneChanged: onSceneChanged,
                onPartsChanged: (_) {},
                onRedetect: (_) {},
                onClose: () {},
                saveLabel: 'Save as template — 300 coins (7 days)',
              ),
            ),
          ),
        ),
      ),
    );
      await tester.pumpAndSettle();
    }

    testWidgets('all three mode chips are present, Ek saath by default',
        (WidgetTester tester) async {
      await pumpPanel(
        tester,
        scene: LogoPartsScene(),
        onSceneChanged: (_) {},
      );
      expect(find.byKey(const Key('logo3dAnimModeCube')), findsOneWidget);
      expect(find.byKey(const Key('logo3dAnimModeFront')), findsOneWidget);
      expect(find.byKey(const Key('logo3dAnimModeAll')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping Cube reports a cube-mode scene',
        (WidgetTester tester) async {
      var latest = LogoPartsScene();
      await pumpPanel(
        tester,
        scene: latest,
        onSceneChanged: (s) => latest = s,
      );
      await tester.tap(find.byKey(const Key('logo3dAnimModeCube')));
      await tester.pump();
      expect(latest.animationMode, kLogoAnimModeCube);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping Front reports a front-mode scene',
        (WidgetTester tester) async {
      var latest = LogoPartsScene(animationMode: kLogoAnimModeCube);
      await pumpPanel(
        tester,
        scene: latest,
        onSceneChanged: (s) => latest = s,
      );
      await tester.tap(find.byKey(const Key('logo3dAnimModeFront')));
      await tester.pump();
      expect(latest.animationMode, kLogoAnimModeFront);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping Ek saath reports an all-mode scene',
        (WidgetTester tester) async {
      var latest = LogoPartsScene(animationMode: kLogoAnimModeCube);
      await pumpPanel(
        tester,
        scene: latest,
        onSceneChanged: (s) => latest = s,
      );
      await tester.tap(find.byKey(const Key('logo3dAnimModeAll')));
      await tester.pump();
      expect(latest.animationMode, kLogoAnimModeAll);
      expect(tester.takeException(), isNull);
    });
  });
}
