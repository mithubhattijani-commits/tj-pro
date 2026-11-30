// Reporter name ribbon (Bug 8) — regression tests.
//
// The name ribbon must sit FULLY below the photo (flush with its
// left edge, exactly its width), never straddling it; a name
// WITHOUT a photo must still render its ribbon in the previews
// and in the export PNG.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/live/parity_template.dart';
import 'package:tj_pro/news/breaking_templates.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/widgets/breaking_preview.dart';
import 'package:tj_pro/news/widgets/reporter_overlay.dart';

/// A small valid PNG file in [dir] (a blue square), usable as a
/// reporter photo path.
Future<String> _writeTestPhoto(Directory dir) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 40, 40),
    ui.Paint()..color = const ui.Color(0xFF3366CC),
  );
  final img = await recorder.endRecording().toImage(40, 40);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  final file = File('${dir.path}/reporter.png');
  await file.writeAsBytes(bytes!.buffer.asUint8List());
  return file.path;
}

void main() {
  group('ParityGeometry reporter ribbon (Bug 8)', () {
    for (final (w, h) in [(720.0, 1280.0), (1080.0, 1920.0)]) {
      for (final variant in ParityVariant.values) {
        test(
          'plate fully below photo, flush-left, ${variant.name} '
          '${w.toInt()}x${h.toInt()}',
          () {
            final g = ParityGeometry(w, h, variant: variant);
            final photo = g.reporterPhotoRect;
            final plate = g.reporterPlateRect;
            // The ribbon's top IS the photo's bottom.
            expect(plate.top, photo.bottom);
            // Flush with the photo's left edge, exactly its width.
            expect(plate.left, photo.left);
            expect(plate.width, photo.width);
            // The ribbon ends where the ribbon stack begins — it
            // never covers the ribbons.
            final stackTop = variant == ParityVariant.final3
                ? g.f3StackTop
                : g.urduStrip.top;
            expect(plate.bottom, lessThanOrEqualTo(stackTop));
          },
        );
      }
    }
  });

  group('ReporterOverlay widget (Bug 8)', () {
    late Directory dir;
    late String photoPath;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('reporter_ribbon_');
      photoPath = await _writeTestPhoto(dir);
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    testWidgets('name sits below the photo', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 200,
              height: 200,
              child: ReporterOverlay(
                photoRect: const Rect.fromLTWH(0, 0, 100, 108),
                plateRect: const Rect.fromLTWH(0, 108, 100, 30),
                photoPath: photoPath,
                name: 'Ali Raza',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Ali Raza'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      final photoRect = tester.getRect(find.byType(Image));
      final nameRect = tester.getRect(find.text('Ali Raza'));
      expect(photoRect.bottom, lessThan(nameRect.top));
    });

    testWidgets('name without a photo still renders its ribbon',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 200,
              height: 200,
              child: ReporterOverlay(
                photoRect: const Rect.fromLTWH(0, 0, 100, 108),
                plateRect: const Rect.fromLTWH(0, 108, 100, 30),
                photoPath: '',
                name: 'Ali Raza',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Ali Raza'), findsOneWidget);
      // No photo box is drawn at all (not even an error placeholder).
      expect(find.byType(Image), findsNothing);
    });
  });

  group('BreakingTemplatePreview reporter (Bug 8, fix 5)', () {
    testWidgets('name-only reporter shows in the Breaking preview',
        (tester) async {
      final template = BreakingTemplate.defaults().first;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BreakingTemplatePreview(
              template: template,
              preset: ChannelPreset.nigraanTv(),
              height: 320,
              reporterName: 'Ali Raza',
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Ali Raza'), findsOneWidget);
    });

    // NOTE: a reporter WITH a photo in the Breaking preview is
    // NOT tested here on purpose — pumping BreakingTemplatePreview
    // with a real Image.file photo wedges the test isolate
    // (>4 min, no output; the same photo pumps fine in the
    // direct ReporterOverlay test above and in the
    // renderReporterOverlayPng tests below, and the name-only
    // variant above passes in ~24 s). The photo path through
    // this preview is therefore covered by those tests, not by
    // re-pumping the whole Breaking tree with a decoding image.
  });

  group('renderReporterOverlayPng (Bug 8, export parity)', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('reporter_ribbon_');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('name-only renders a ribbon PNG (not null)', () async {
      final g = ParityGeometry(1080, 1920, variant: ParityVariant.final3);
      final file = await renderReporterOverlayPng(
        dir: dir,
        g: g,
        photoPath: '',
        name: 'Ali Raza',
      );
      expect(file, isNotNull);
      final bytes = await file!.readAsBytes();
      expect(bytes.length, greaterThan(0));

      // Decode and confirm the plate region actually has opaque
      // pixels — the ribbon is drawn, not an empty frame.
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      expect(image.width, 1080);
      expect(image.height, 1920);
      final data =
          await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final pixels = data!.buffer.asUint8List();
      final plate = g.reporterPlateRect;
      var opaque = 0;
      for (var y = plate.top.toInt() + 2;
          y < plate.bottom.toInt() - 2;
          y += 2) {
        for (var x = plate.left.toInt() + 2;
            x < plate.right.toInt() - 2;
            x += 2) {
          if (pixels[(y * 1080 + x) * 4 + 3] > 0) opaque++;
        }
      }
      expect(opaque, greaterThan(0));
      image.dispose();
    });

    test('name + photo renders a PNG', () async {
      final photoPath = await _writeTestPhoto(dir);
      final g = ParityGeometry(1080, 1920, variant: ParityVariant.final3);
      final file = await renderReporterOverlayPng(
        dir: dir,
        g: g,
        photoPath: photoPath,
        name: 'Ali Raza',
      );
      expect(file, isNotNull);
      expect(await file!.length(), greaterThan(0));
    });

    test('present-but-missing photo still returns null (skip, '
        'never a failed export)', () async {
      final g = ParityGeometry(1080, 1920, variant: ParityVariant.final3);
      final file = await renderReporterOverlayPng(
        dir: dir,
        g: g,
        photoPath: '${dir.path}/does-not-exist.png',
        name: 'Ali Raza',
      );
      expect(file, isNull);
    });
  });
}
