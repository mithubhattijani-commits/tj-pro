/// BUILD v1.27.0 — Motion M6 (Motion half of the build;
/// the Video Editor half arrives separately).
///
/// 1. Export options are HONEST: formats are offered only
///    where the engine/probe can really deliver them, the
///    4K gate follows plan §7/§8, and every encode command
///    carries the encoder/pixel-format it claims.
/// 2. The PNG-sequence export works END-TO-END with no
///    encoder at all — real frames on disk, real alpha.
/// 3. The Editor's Export section shows exactly the
///    available options (probe-gated chips appear only
///    after a passed probe; the 4K gate disables + explains).
/// 4. News Broadcasting Pack audit: all 14 plan §5 items
///    (#20–#33) exist in the registry with the plan's tiers
///    — plus #34 Headline Flash — registry total stays 34.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide UndoHistory;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tj_pro/motion/motion_editor_screen.dart';
import 'package:tj_pro/motion/motion_export.dart';
import 'package:tj_pro/motion/motion_render.dart';
import 'package:tj_pro/motion/motion_scene.dart';
import 'package:tj_pro/motion/motion_templates.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MotionAlphaProbe.webmAlpha = null;
    MotionAlphaProbe.movAlpha = null;
  });

  // ── Option honesty (pure logic) ───────────────────────────

  group('M6 export options — availability gates', () {
    test('MP4 + PNG sequence are always real; alpha formats '
        'need a PASSED probe', () {
      // v1.28.0 (CHECK 10 swap): the regenerated module makes
      // both probe verdicts REQUIRED named parameters — every
      // call below passes both explicitly (null = never probed).
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.mp4,
          webmProbed: null,
          movProbed: null,
        ),
        isTrue,
      );
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.pngSequence,
          webmProbed: null,
          movProbed: null,
        ),
        isTrue,
      );
      // Never probed (null) offers nothing.
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.webmAlpha,
          webmProbed: null,
          movProbed: null,
        ),
        isFalse,
      );
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.webmAlpha,
          webmProbed: false,
          movProbed: null,
        ),
        isFalse,
      );
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.webmAlpha,
          webmProbed: true,
          movProbed: null,
        ),
        isTrue,
      );
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.movAlpha,
          webmProbed: null,
          movProbed: true,
        ),
        isTrue,
      );
      // One format's verdict never leaks into the other.
      expect(
        motionExportFormatAvailable(
          MotionExportFormat.movAlpha,
          webmProbed: true,
          movProbed: null,
        ),
        isFalse,
      );
    });

    test('4K gate: ≤6s designs or Pro only (plan §7/§8)', () {
      expect(
        motionExportResolutionAvailable(
          MotionExportResolution.uhd4k,
          durationSec: 6,
          proActive: false,
        ),
        isTrue,
      );
      expect(
        motionExportResolutionAvailable(
          MotionExportResolution.uhd4k,
          durationSec: 8,
          proActive: false,
        ),
        isFalse,
      );
      expect(
        motionExportResolutionAvailable(
          MotionExportResolution.uhd4k,
          durationSec: 8,
          proActive: true,
        ),
        isTrue,
      );
      expect(
        motionExportResolutionAvailable(
          MotionExportResolution.fullHd1080,
          durationSec: 12,
          proActive: false,
        ),
        isTrue,
      );
    });

    test('quality applies only to the bitrate/CRF formats', () {
      expect(motionExportQualityApplies(MotionExportFormat.mp4), isTrue);
      expect(
        motionExportQualityApplies(MotionExportFormat.webmAlpha),
        isTrue,
      );
      expect(
        motionExportQualityApplies(MotionExportFormat.movAlpha),
        isFalse,
      );
      expect(
        motionExportQualityApplies(MotionExportFormat.pngSequence),
        isFalse,
      );
    });
  });

  group('M6 export options — sizes, commands, estimates', () {
    const scene = MotionScene(
      width: 1280,
      height: 720,
      durationSec: 5,
      layers: [],
    );

    test('output size keeps the scene aspect, both dims even', () {
      final hd = motionExportSize(scene, MotionExportResolution.hd720);
      expect((hd.width, hd.height), (1280, 720));
      final fhd =
          motionExportSize(scene, MotionExportResolution.fullHd1080);
      expect((fhd.width, fhd.height), (1920, 1080));
      final uhd = motionExportSize(scene, MotionExportResolution.uhd4k);
      expect((uhd.width, uhd.height), (3840, 2160));
      // A 9:16 scene stays 9:16.
      const portrait = MotionScene(
        width: 720,
        height: 1280,
        durationSec: 5,
        layers: [],
      );
      final p = motionExportSize(portrait, MotionExportResolution.hd720);
      expect(p.height, 720);
      expect(p.width, 405 + 1); // 405 → evened to 406
    });

    test('frame count follows duration at 24 fps, capped', () {
      expect(motionExportFrameCount(scene), 120);
      const long = MotionScene(
        width: 1280,
        height: 720,
        durationSec: 30,
        layers: [],
      );
      expect(motionExportFrameCount(long), kMotionExportMaxFrames);
    });

    test('encode commands carry the claimed encoder + pix_fmt', () {
      final mp4 = motionExportEncodeCommand(
        format: MotionExportFormat.mp4,
        quality: MotionExportQuality.standard,
        framesPattern: '/w/f%04d.png',
        outputPath: '/o/a.mp4',
        width: 1920,
        height: 1080,
      );
      expect(mp4, contains('libx264'));
      expect(mp4, contains('yuv420p'));
      expect(mp4, contains('-crf 23'));
      final mp4High = motionExportEncodeCommand(
        format: MotionExportFormat.mp4,
        quality: MotionExportQuality.high,
        framesPattern: '/w/f%04d.png',
        outputPath: '/o/a.mp4',
        width: 1920,
        height: 1080,
      );
      expect(mp4High, contains('-crf 16'));
      final webm = motionExportEncodeCommand(
        format: MotionExportFormat.webmAlpha,
        quality: MotionExportQuality.standard,
        framesPattern: '/w/f%04d.png',
        outputPath: '/o/a.webm',
        width: 1920,
        height: 1080,
      );
      expect(webm, contains('libvpx-vp9'));
      expect(webm, contains('yuva420p'));
      final mov = motionExportEncodeCommand(
        format: MotionExportFormat.movAlpha,
        quality: MotionExportQuality.standard,
        framesPattern: '/w/f%04d.png',
        outputPath: '/o/a.mov',
        width: 1920,
        height: 1080,
      );
      // The MOV command is the probe's own encoder string —
      // the format is offered only where THIS passed.
      expect(mov, contains('prores_ks -profile:v 4444'));
      expect(mov, contains('yuva444p10le'));
      expect(
        () => motionExportEncodeCommand(
          format: MotionExportFormat.pngSequence,
          quality: MotionExportQuality.standard,
          framesPattern: '/w/f%04d.png',
          outputPath: '/o/a',
          width: 320,
          height: 180,
        ),
        throwsArgumentError,
      );
    });

    test('estimates grow with quality, resolution and format '
        'weight', () {
      // v1.28.0 (CHECK 10 swap): the regenerated module's
      // estimate is scene-based — it derives width/height from
      // the scene + resolution itself.
      int est(MotionExportFormat f, MotionExportQuality q,
              MotionExportResolution r) =>
          estimateMotionExportBytes(
            scene: scene,
            format: f,
            resolution: r,
            quality: q,
          );
      expect(
        est(MotionExportFormat.mp4, MotionExportQuality.high,
            MotionExportResolution.fullHd1080),
        greaterThan(est(MotionExportFormat.mp4,
            MotionExportQuality.standard,
            MotionExportResolution.fullHd1080)),
      );
      expect(
        est(MotionExportFormat.mp4, MotionExportQuality.standard,
            MotionExportResolution.fullHd1080),
        greaterThan(est(MotionExportFormat.mp4,
            MotionExportQuality.standard, MotionExportResolution.hd720)),
      );
      // ProRes dwarfs the compressed formats at the same size.
      expect(
        est(MotionExportFormat.movAlpha, MotionExportQuality.standard,
            MotionExportResolution.fullHd1080),
        greaterThan(est(MotionExportFormat.mp4,
            MotionExportQuality.high,
            MotionExportResolution.fullHd1080)),
      );
      expect(
        est(MotionExportFormat.pngSequence,
            MotionExportQuality.standard,
            MotionExportResolution.hd720),
        greaterThan(0),
      );
    });

    test('transparent scene drops ONLY the canvas backdrop', () {
      const layered = MotionScene(
        width: 320,
        height: 180,
        durationSec: 1,
        bgColor: 0xFF112233,
        bgColor2: 0xFF445566,
        layers: [
          MotionLayer(
            id: 'box',
            type: MotionLayerType.shape,
            x: 160,
            y: 90,
            width: 80,
            height: 40,
            fill: 0xFFFF0000,
          ),
        ],
      );
      final t = motionTransparentScene(layered);
      expect(t.bgColor, 0x00000000);
      expect(t.bgColor2, isNull);
      expect(t.layers, hasLength(1));
      expect(t.layers.single.fill, 0xFFFF0000);
      // The original is untouched (immutable model).
      expect(layered.bgColor, 0xFF112233);
    });

    test('slug is filesystem-safe', () {
      // v1.28.0 (CHECK 10 swap): the regenerated module's slug
      // joins with '-' (the draft used '_') and its empty-name
      // fallback is 'design' (the draft used 'motion_design').
      // Expectations updated to the swapped-in module's spec.
      expect(MotionExportService.slug('Breaking News!'), 'breaking-news');
      expect(MotionExportService.slug('  '), 'design');
      expect(MotionExportService.slug('میرا ڈیزائن'), 'design');
    });
  });

  // ── End-to-end: PNG sequence (no encoder involved) ────────

  group('M6 PNG sequence export — end to end', () {
    test('writes real frames with real alpha', () async {
      final tmp =
          await Directory.systemTemp.createTemp('m6_export_test');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      const scene = MotionScene(
        width: 320,
        height: 180,
        durationSec: 0.25,
        bgColor: 0xFF112233,
        bgColor2: 0xFF445566,
        layers: [
          MotionLayer(
            id: 'box',
            type: MotionLayerType.shape,
            x: 160,
            y: 90,
            width: 80,
            height: 40,
            fill: 0xFFFF0000,
          ),
        ],
      );
      var lastProgress = 0.0;
      final r = await MotionExportService.exportDesign(
        scene: scene,
        name: 'Proof',
        format: MotionExportFormat.pngSequence,
        resolution: MotionExportResolution.hd720,
        quality: MotionExportQuality.standard,
        dirOverride: tmp,
        onProgress: (f) => lastProgress = f,
      );
      expect(r.frameCount, 6); // 0.25s × 24fps
      expect(r.width, 1280);
      expect(r.height, 720);
      expect(lastProgress, 1.0);
      final dir = Directory(r.path);
      expect(await dir.exists(), isTrue);
      final files = await dir
          .list()
          .where((e) => e.path.endsWith('.png'))
          .toList();
      expect(files, hasLength(6));
      expect(r.bytes, greaterThan(0));

      // Decode frame 0: the canvas corners must be fully
      // transparent (backdrop dropped), the box centre red.
      final bytes = await File(files.first.path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      expect((img.width, img.height), (1280, 720));
      final data =
          await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = data!.buffer.asUint8List();
      int alphaAt(int x, int y) => px[(y * img.width + x) * 4 + 3];
      int redAt(int x, int y) => px[(y * img.width + x) * 4];
      expect(alphaAt(2, 2), 0);
      expect(alphaAt(1277, 717), 0);
      // Scene centre (640,360 in output space) is the box.
      expect(alphaAt(640, 360), 255);
      expect(redAt(640, 360), greaterThan(200));
      img.dispose();
    });
  });

  // ── Editor widget: the Export section ─────────────────────

  group('M6 Editor — Export section', () {
    Finder verticalScrollable() => find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.vertical,
        );

    Future<void> pumpEditor(
      WidgetTester tester,
      MotionTemplate template,
    ) async {
      // A tall viewport: the whole Export section (~450px)
      // fits the ListView window at once — scrolling to its
      // FIRST row keeps every chip built (the lazy ListView
      // disposes rows that scroll far above the window).
      tester.view.physicalSize = const Size(1179, 3300);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(home: MotionEditorScreen(template: template)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.scrollUntilVisible(
        find.byKey(const Key('motionExpFmt-mp4')),
        200,
        scrollable: verticalScrollable(),
      );
      await tester.pump();
    }

    testWidgets('before any probe: MP4 + PNG only, probe '
        'button offered, estimate shown', (tester) async {
      await pumpEditor(tester, MotionTemplates.kineticHeadline);
      expect(find.byKey(const Key('motionExpFmt-mp4')), findsOneWidget);
      expect(
        find.byKey(const Key('motionExpFmt-pngSequence')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('motionExpFmt-webmAlpha')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('motionExpFmt-movAlpha')),
        findsNothing,
      );
      expect(find.byKey(const Key('motionExpProbe')), findsOneWidget);
      expect(
        find.byKey(const Key('motionExpEstimate')),
        findsOneWidget,
      );
      // Quality chips exist for MP4 (the default format).
      expect(
        find.byKey(const Key('motionExpQ-standard')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('motionExpQ-high')), findsOneWidget);
    });

    testWidgets('after a passed probe the alpha chips appear; '
        'after a failed one they never do', (tester) async {
      // The Editor loads the probe's cached verdicts from
      // SharedPreferences on open — seed them there.
      SharedPreferences.setMockInitialValues({
        'tjpro_motion_alpha_webm_v1': true,
        'tjpro_motion_alpha_mov_v1': false,
      });
      await pumpEditor(tester, MotionTemplates.kineticHeadline);
      expect(
        find.byKey(const Key('motionExpFmt-webmAlpha')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('motionExpFmt-movAlpha')),
        findsNothing,
      );
      // Selecting WebM keeps the quality choice (VP9 bitrate).
      await tester.tap(find.byKey(const Key('motionExpFmt-webmAlpha')));
      await tester.pump();
      expect(
        find.byKey(const Key('motionExpQ-high')),
        findsOneWidget,
      );
    });

    testWidgets('4K gate: an 8s design disables 4K + explains; '
        'a 3s design enables it', (tester) async {
      await pumpEditor(tester, MotionTemplates.newsTicker);
      final chip = find.byKey(const Key('motionExpRes-uhd4k'));
      expect(chip, findsOneWidget);
      final gesture = tester.widget<GestureDetector>(chip);
      expect(gesture.onTap, isNull);
      expect(find.byKey(const Key('motionExp4kNote')), findsOneWidget);
    });

    testWidgets('4K enabled for a short design', (tester) async {
      await pumpEditor(tester, MotionTemplates.kineticHeadline);
      final chip = find.byKey(const Key('motionExpRes-uhd4k'));
      final gesture = tester.widget<GestureDetector>(chip);
      expect(gesture.onTap, isNotNull);
      expect(find.byKey(const Key('motionExp4kNote')), findsNothing);
    });
  });

  // ── News Broadcasting Pack audit (plan §5 #20–#33) ────────

  group('M6 News Broadcasting Pack — audit vs plan §5', () {
    // id → (tier, listed coin price). For PRO rows the price
    // is the registry's non-Pro coin-unlock default (plan §6).
    const expected = <String, (MotionTier, int)>{
      'breaking_news_intro': (MotionTier.pro, 50), // #20
      'live_news_intro': (MotionTier.free, 0), // #21
      'headline_lower_third': (MotionTier.free, 0), // #22
      'reporter_name_strip': (MotionTier.free, 0), // #23
      'channel_logo_reveal_news': (MotionTier.coins, 50), // #24
      'news_ticker': (MotionTier.free, 0), // #25
      'weather_forecast_card': (MotionTier.coins, 25), // #26
      'election_results_bars': (MotionTier.pro, 50), // #27
      'news_countdown': (MotionTier.free, 0), // #28
      'location_name_graphic': (MotionTier.free, 0), // #29
      'exclusive_animation': (MotionTier.coins, 25), // #30
      'special_report_intro': (MotionTier.pro, 50), // #31
      'news_bulletin_opening': (MotionTier.pro, 50), // #32
      'social_media_news_card': (MotionTier.free, 0), // #33
    };

    test('all 14 pack items exist with the plan tiers/prices', () {
      expect(expected, hasLength(14));
      for (final e in expected.entries) {
        final t = MotionTemplates.byId(e.key);
        expect(t, isNotNull, reason: 'missing pack item ${e.key}');
        expect(t!.category, MotionCategories.news,
            reason: '${e.key} category');
        expect(t.tier, e.value.$1, reason: '${e.key} tier');
        expect(t.coinPrice, e.value.$2, reason: '${e.key} price');
      }
    });

    test('#34 Headline Flash exists; registry total is 34 '
        'with 15 news-category templates', () {
      final flash = MotionTemplates.byId('headline_flash');
      expect(flash, isNotNull);
      expect(flash!.tier, MotionTier.free);
      expect(MotionTemplates.all, hasLength(34));
      final news = MotionTemplates.all
          .where((t) => t.category == MotionCategories.news)
          .toList();
      expect(news, hasLength(15)); // 14 pack + Headline Flash
    });
  });
}
