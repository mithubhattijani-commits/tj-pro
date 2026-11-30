// News Maker portrait/landscape (audit 2026-11-29): the Maker used
// to be 9:16-only while the export screen offered 16:9, so landscape
// existed only at export. These tests pin the fix: the project
// carries its aspect, the preview geometry follows it, and the
// export starts from it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tj_pro/live/parity_template.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/element_override.dart';
import 'package:tj_pro/news/news_maker_screen.dart';
import 'package:tj_pro/news/news_project.dart';
import 'package:tj_pro/news/widgets/template_media_preview.dart';
import 'package:tj_pro/services/export_settings.dart';

void main() {
  group('NewsProject.aspect', () {
    test('defaults to 9:16 portrait', () {
      final p = NewsProject(id: 'p1');
      expect(p.aspect, '9:16');
      expect(p.aspectRatio, closeTo(9 / 16, 0.0001));
      expect(p.isLandscape, isFalse);
    });

    test('16:9 project reports landscape + 16/9 ratio', () {
      final p = NewsProject(id: 'p1', aspect: '16:9');
      expect(p.aspectRatio, closeTo(16 / 9, 0.0001));
      expect(p.isLandscape, isTrue);
    });

    test('JSON round-trips the aspect', () {
      final p = NewsProject(id: 'p1', aspect: '16:9');
      final back = NewsProject.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
      );
      expect(back.aspect, '16:9');
      expect(back.isLandscape, isTrue);
    });

    test('old JSON without aspect loads as 9:16', () {
      final p = NewsProject(id: 'p1');
      final json = p.toJson()..remove('aspect');
      final back = NewsProject.fromJson(json);
      expect(back.aspect, '9:16');
    });

    test('copyWith carries the aspect', () {
      final p = NewsProject(id: 'p1').copyWith(aspect: '16:9');
      expect(p.aspect, '16:9');
    });
  });

  group('export honours the Maker aspect', () {
    test('16:9 dims at 720p are 1280x720', () {
      expect(
        const ExportSettings(quality: 0, aspect: '16:9').dims,
        (1280, 720),
      );
    });

    test('9:16 dims at 720p are 720x1280', () {
      expect(
        const ExportSettings(quality: 0, aspect: '9:16').dims,
        (720, 1280),
      );
    });

    test('a 16:9 project maps to 16:9 export dims', () {
      final p = NewsProject(id: 'p1', aspect: '16:9');
      final settings = ExportSettings(
        quality: 0,
        aspect: p.aspect == '16:9' || p.aspect == '1:1'
            ? p.aspect
            : '9:16',
      );
      expect(settings.dims, (1280, 720));
    });
  });

  group('preview geometry follows the aspect', () {
    test('ParityGeometry landscape branch: 1920x1080 is not portrait',
        () {
      final g = ParityGeometry(1920, 1080);
      expect(g.portrait, isFalse);
      expect(g.refW, 1280);
    });

    test('ParityGeometry portrait branch unchanged', () {
      final g = ParityGeometry(1080, 1920);
      expect(g.portrait, isTrue);
      expect(g.refW, 1080);
    });

    test('finalElementRects spans the full frame at both aspects', () {
      final preset = ChannelPreset.nigraanTv();
      final portrait = finalElementRects(
        preset: preset,
        overrides: const {},
        w: 540,
        h: 960,
      );
      expect(portrait['media']!.width, 540);
      final landscape = finalElementRects(
        preset: preset,
        overrides: const {},
        w: 960,
        h: 540,
      );
      expect(landscape['media']!.width, 960);
      // The media area ends where the ribbon stack starts. The
      // f3 stack heights are width-based (31/43/28 of 720 of the
      // frame width), so on the wider landscape frame the stack
      // takes a bigger height fraction and the media area a
      // smaller one — the drag layer must follow the same rule.
      expect(
        landscape['media']!.height / 540,
        lessThan(portrait['media']!.height / 960),
      );
    });
  });

  // §11 Item B — fittedPreviewSize (pure helper).
  group('fittedPreviewSize', () {
    test('portrait 9:16 is height-bound', () {
      // A tall, WIDE region: the 9:16 box fits by height.
      final s = fittedPreviewSize(400, 600, 9 / 16);
      expect(s.height, 600);
      expect(s.width, closeTo(600 * 9 / 16, 0.01));
    });

    test('landscape 16:9 is width-bound', () {
      // A tall region: the 16:9 box is limited by width.
      final s = fittedPreviewSize(336, 600, 16 / 9);
      expect(s.width, 336);
      expect(s.height, closeTo(336 * 9 / 16, 0.01));
    });

    test('landscape stays width-bound when the height shrinks '
        '(keyboard open)', () {
      // Keyboard-open: less height, landscape still width-bound.
      final s = fittedPreviewSize(336, 200, 16 / 9);
      expect(s.width, 336);
      expect(s.height, closeTo(336 * 9 / 16, 0.01));
    });

    test('portrait stays height-bound when the height shrinks', () {
      final s = fittedPreviewSize(336, 200, 9 / 16);
      expect(s.height, 200);
      expect(s.width, closeTo(200 * 9 / 16, 0.01));
    });

    test('square-ish region: 16:9 still width-bound, 9:16 '
        'height-bound', () {
      expect(fittedPreviewSize(336, 200, 16 / 9).width, 336);
      expect(fittedPreviewSize(336, 200, 9 / 16).height, 200);
    });
  });

  // §11 Items B+C — Maker widget tests (pump the real screen).
  group('landscape fit + Fit button (§11/12)', () {
    late Directory tmp;
    late File photoFile;

    setUpAll(() async {
      tmp = await Directory.systemTemp.createTemp('tjpro_aspect_fit');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async {
          if (call.method == 'getApplicationDocumentsDirectory') {
            return tmp.path;
          }
          if (call.method == 'getTemporaryDirectory') {
            return '${tmp.path}_tmp';
          }
          return null;
        },
      );
      // A tiny real PNG as a photo clip (16:9 content is not
      // needed — BoxFit.cover/contain is about the LAYER box,
      // and the caveat test asserts the layer fills the frame).
      photoFile = File('${tmp.path}/photo.png');
      await photoFile.writeAsBytes(const [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00,
        0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
        0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89,
        0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63,
        0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4,
        0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60,
        0x82,
      ]);
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    Future<void> frames(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    Future<(ChannelPreset, NewsProject)> pumpMaker(
      WidgetTester tester, {
      required Size size,
      NewsProject? project,
      ChannelPreset? preset,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final p = preset ?? ChannelPreset.nigraanTv();
      final proj = project ?? NewsProject.create(presetId: p.id);
      await tester.pumpWidget(
        MaterialApp(
          home: NewsMakerScreen(initialPreset: p, initialProject: proj),
        ),
      );
      await frames(tester);
      return (p, proj);
    }

    Future<void> selectAspect(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await frames(tester);
    }

    // The media Image: the Image.file rendering the photo clip,
    // inside the preview. (The clip file also renders as a
    // thumbnail outside the preview, and the preview holds other
    // Images — logo/furniture — so scope to both.)
    Finder mediaImage(WidgetTester t) => find.descendant(
          of: find.byKey(const Key('makerMediaPreview')),
          matching: find.byWidgetPredicate((w) {
            if (w is! Image) return false;
            final img = w.image;
            return img is FileImage && img.file.path == photoFile.path;
          }),
        );

    testWidgets('landscape: preview shrink-wraps, no black bars '
        '(360x800)', (tester) async {
      final project = NewsProject.create()
        ..clipPaths = [photoFile.path];
      await pumpMaker(
        tester,
        size: const Size(360, 800),
        project: project,
      );
      await selectAspect(tester, '16:9 Landscape');
      // Shrink-wrap: the slot hugs the fitted preview (Padding
      // 12 + card border 2 = 14 px around the box), and the box
      // is 16:9. The old bug stretched the region to ~331 px
      // with ~60 px black bars; the slot here must be ~201 px.
      final slot = tester.getSize(find.byKey(const Key('makerPreviewSlot')));
      final box = tester.getSize(find.byKey(const Key('makerMediaPreview')));
      expect(slot.height, lessThan(250));
      expect(slot.height, closeTo(box.height + 14, 2.0));
      expect(box.width / box.height, closeTo(16 / 9, 0.02));
      expect(box.height, closeTo((slot.width - 24) / (16 / 9) - 2, 2.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('landscape: preview shrink-wraps (393x852)',
        (tester) async {
      final project = NewsProject.create()
        ..clipPaths = [photoFile.path];
      await pumpMaker(
        tester,
        size: const Size(393, 852),
        project: project,
      );
      await selectAspect(tester, '16:9 Landscape');
      final slot = tester.getSize(find.byKey(const Key('makerPreviewSlot')));
      final box = tester.getSize(find.byKey(const Key('makerMediaPreview')));
      expect(slot.height, lessThan(260));
      expect(slot.height, closeTo(box.height + 14, 2.0));
      expect(box.width / box.height, closeTo(16 / 9, 0.02));
      expect(box.height, closeTo((slot.width - 24) / (16 / 9) - 2, 2.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('portrait 9:16 still fills the region; switching '
        '9:16 → 16:9 → 9:16 restores', (tester) async {
      final project = NewsProject.create()
        ..clipPaths = [photoFile.path];
      await pumpMaker(
        tester,
        size: const Size(360, 800),
        project: project,
      );
      // Portrait first: the box fills the card (slot − 14).
      final slotP = tester.getSize(find.byKey(const Key('makerPreviewSlot')));
      final boxP = tester.getSize(find.byKey(const Key('makerMediaPreview')));
      expect(boxP.height, closeTo(slotP.height - 14, 2.0));
      expect(boxP.width / boxP.height, closeTo(9 / 16, 0.02));
      // Landscape: shrink-wrapped.
      await selectAspect(tester, '16:9 Landscape');
      final slotL = tester.getSize(find.byKey(const Key('makerPreviewSlot')));
      final boxL = tester.getSize(find.byKey(const Key('makerMediaPreview')));
      expect(slotL.height, lessThan(250));
      expect(slotL.height, closeTo(boxL.height + 14, 2.0));
      expect(boxL.width / boxL.height, closeTo(16 / 9, 0.02));
      // Back to portrait: restores the tall box.
      await selectAspect(tester, '9:16 Reel');
      final boxP2 = tester.getSize(find.byKey(const Key('makerMediaPreview')));
      expect(boxP2.height, closeTo(boxP.height, 1.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('caveat: the media layer fills the frame '
        'edge-to-edge', (tester) async {
      // A known-geometry photo clip: the media layer must fill
      // its allotted main area (BoxFit.cover, no letterboxing
      // inside it) — the bright media starting at x≈46 in the
      // frames is the letterboxed frame (Item B), not a media
      // inset in _mediaLayer.
      final project = NewsProject.create()
        ..clipPaths = [photoFile.path];
      await pumpMaker(
        tester,
        size: const Size(360, 800),
        project: project,
      );
      await selectAspect(tester, '16:9 Landscape');
      final box = tester.getRect(find.byKey(const Key('makerMediaPreview')));
      final image = tester.widget<Image>(mediaImage(tester));
      final imageRect = tester.getRect(mediaImage(tester));
      expect(image.fit, BoxFit.cover);
      // The media layer sits inside the preview box (the main
      // area, surrounded by the template furniture) and is not
      // a sliver: it spans most of the box.
      expect(imageRect.left, greaterThanOrEqualTo(box.left));
      expect(imageRect.top, greaterThanOrEqualTo(box.top));
      expect(imageRect.right, lessThanOrEqualTo(box.right));
      expect(imageRect.bottom, lessThanOrEqualTo(box.bottom));
      expect(imageRect.width, greaterThan(box.width * 0.8));
      expect(imageRect.height, greaterThan(box.height * 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Fit button: resets the override, toggles '
        'contain/cover, undo restores', (tester) async {
      final project = NewsProject.create()
        ..clipPaths = [photoFile.path]
        ..elementOverrides = {
          NewsElement.media: const ElementOverride(
            dx: 0.2,
            dy: 0.0,
            scale: 0.5,
          ),
        };
      await pumpMaker(
        tester,
        size: const Size(360, 800),
        project: project,
      );
      // Baseline: the media is cover (default), and the override
      // (scale 0.5, dx 0.2) shrinks/shifts the media rect.
      expect(
        tester.widget<Image>(mediaImage(tester)).fit,
        BoxFit.cover,
      );
      final baselineRect = tester.getRect(mediaImage(tester));
      // First tap: override is identity (removed) + contain.
      await tester.tap(find.byKey(const Key('nsFitVideoButton')));
      await frames(tester);
      expect(project.elementOverrides[NewsElement.media], isNull);
      expect(
        tester.widget<Image>(mediaImage(tester)).fit,
        BoxFit.contain,
      );
      // The media rect grows: the override no longer shrinks it.
      final fittedRect = tester.getRect(mediaImage(tester));
      expect(fittedRect.width, greaterThan(baselineRect.width));
      // Second tap: back to cover (override stays identity).
      await tester.tap(find.byKey(const Key('nsFitVideoButton')));
      await frames(tester);
      expect(project.elementOverrides[NewsElement.media], isNull);
      expect(
        tester.widget<Image>(mediaImage(tester)).fit,
        BoxFit.cover,
      );
      // Undo restores the prior override (scale 0.5, dx 0.2).
      // Two Fit taps pushed two snapshots, so two undos: the
      // first pops the cover snapshot (still no override), the
      // second pops the contain snapshot (the original override).
      // _restoreProject swaps in a NEW project object, so the
      // test's `project` reference goes stale — verify through
      // the media rect, which finalElementRects derives from the
      // live override.
      await tester.tap(find.byIcon(Icons.undo));
      await frames(tester);
      expect(
        tester.getRect(mediaImage(tester)).width,
        closeTo(fittedRect.width, 1.0),
      );
      await tester.tap(find.byIcon(Icons.undo));
      await frames(tester);
      final restoredRect = tester.getRect(mediaImage(tester));
      expect(restoredRect.width, closeTo(baselineRect.width, 1.0));
      expect(restoredRect.height, closeTo(baselineRect.height, 1.0));
      expect(restoredRect.left, closeTo(baselineRect.left, 1.0));
      expect(restoredRect.top, closeTo(baselineRect.top, 1.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Fit button (Media panel): same handler, '
        'toggles the label', (tester) async {
      final project = NewsProject.create()
        ..clipPaths = [photoFile.path];
      await pumpMaker(
        tester,
        size: const Size(360, 800),
        project: project,
      );
      await tester.tap(find.byKey(const Key('makerTool-media')));
      await frames(tester);
      // The Fit section lives in the Media panel's sub-bar.
      final fitItem = find.byKey(const Key('makerSubBarItem-fit'));
      await tester.ensureVisible(fitItem);
      await tester.tap(fitItem);
      await frames(tester);
      expect(find.byKey(const Key('mediaFitToScreenButton')), findsOneWidget);
      expect(find.text('Fit to screen'), findsOneWidget);
      await tester.tap(find.byKey(const Key('mediaFitToScreenButton')));
      await frames(tester);
      expect(
        tester.widget<Image>(mediaImage(tester)).fit,
        BoxFit.contain,
      );
      expect(find.text('Fill the frame'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
