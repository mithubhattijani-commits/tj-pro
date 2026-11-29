/// BUILD v1.27.0 (Part 5A) — Video Editor PIP: free drag
/// positioning + pinch zoom + Mask/Blend surfacing.
///
/// Audit summary (what existed): corner-preset position only;
/// drag SNAPPED to the nearest corner on release; pinch zoom
/// and the Size slider already shared pipScale; blend + mask
/// already existed in the panel, the preview and the export
/// graph. What this build adds: the drag COMMITS a free
/// position (normalized, persisted) that the preview and BOTH
/// export snippets consume exactly; corner chips clear it.
///
/// Proofs:
///   * pipOverlayFilter: free fractions become the overlay
///     expressions; the stock corner string is byte-unchanged.
///   * TimelineMath.pipFreePosAfterDrag: drop math + clamps.
///   * pipSnippetAdvanced (the real State method): position,
///     scale, blend and mask all land in the generated graph.
///   * Stage gestures: a drag on the inset commits the free
///     position; a two-finger pinch grows pipScale.
///   * Panel inventory on the real PIP tab: Blend mode + Mask
///     sections exist in the drill; the feather slider appears
///     with a mask; the free-position reset shows and works;
///     the Size slider and pipScale stay in sync.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tj_pro/services/fx_pack.dart';
import 'package:tj_pro/services/video_export_service.dart';
import 'package:tj_pro/video/video_editor_controller.dart';
import 'package:tj_pro/video/video_editor_screen.dart';
import 'package:tj_pro/video/widgets/editor_stage.dart';

void _mockPathProvider(String dir) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') return dir;
      if (call.method == 'getTemporaryDirectory') return '${dir}_tmp';
      return null;
    },
  );
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    _mockPathProvider('/tmp/tj_pro_v1270_pip');
    Directory('/tmp/tj_pro_v1270_pip').createSync(recursive: true);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<VideoEditorController> pumpEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: VideoEditorScreen()));
    await _frames(tester);
    expect(tester.takeException(), isNull);
    return tester.state(find.byType(VideoEditorScreen))
        as VideoEditorController;
  }

  group('export graph builders (pure)', () {
    test('pipOverlayFilter: free fractions override the corner', () {
      final s = pipOverlayFilter(
        pipLabel: '[1:v]',
        position: PipPosition.bottomRight,
        pipScale: 0.3,
        margin: 24,
        outLabel: '[vout]',
        freeXNorm: 0.25,
        freeYNorm: 0.5,
      );
      expect(s, contains("overlay=x='trunc(0.2500*W)':y='trunc(0.5000*H)'"));
      expect(s, contains('scale=iw*0.3:ih*0.3'));
    });

    test('pipOverlayFilter: stock corner output is byte-unchanged', () {
      final s = pipOverlayFilter(
        pipLabel: '[1:v]',
        position: PipPosition.bottomRight,
        pipScale: 0.3,
        margin: 24,
        outLabel: '[vout]',
      );
      expect(
        s,
        "[1:v] scale=iw*0.3:ih*0.3[pip];"
        "[0:v][pip]overlay=x='W-w-24':y='H-h-24'[vout]",
      );
    });

    test('pipFreePosAfterDrag: drop math + inside clamps', () {
      // Rect 800x600, inset 200x150 dropped at (200,150).
      final p = TimelineMath.pipFreePosAfterDrag(
        baseLeft: 24,
        baseTop: 24,
        dragDx: 176,
        dragDy: 126,
        rectX: 0,
        rectY: 0,
        rectW: 800,
        rectH: 600,
        pipW: 200,
        pipH: 150,
      );
      expect(p.x, closeTo(0.25, 1e-9));
      expect(p.y, closeTo(0.25, 1e-9));
      // Flung past the corner: clamps so the inset stays inside.
      final q = TimelineMath.pipFreePosAfterDrag(
        baseLeft: 24,
        baseTop: 24,
        dragDx: 5000,
        dragDy: 5000,
        rectX: 0,
        rectY: 0,
        rectW: 800,
        rectH: 600,
        pipW: 200,
        pipH: 150,
      );
      expect(q.x, closeTo(0.75, 1e-9));
      expect(q.y, closeTo(0.75, 1e-9));
      // Flung out top-left: clamps to 0.
      final r = TimelineMath.pipFreePosAfterDrag(
        baseLeft: 24,
        baseTop: 24,
        dragDx: -5000,
        dragDy: -5000,
        rectX: 0,
        rectY: 0,
        rectW: 800,
        rectH: 600,
        pipW: 200,
        pipH: 150,
      );
      expect(r.x, 0);
      expect(r.y, 0);
    });
  });

  group('advanced snippet parity (real State method)', () {
    testWidgets('free position + scale + blend + mask in the graph',
        (tester) async {
      final host = await pumpEditor(tester);
      host.update(() {
        host.pipFreeX = 0.25;
        host.pipFreeY = 0.45;
        host.pipBlend = 'screen';
        host.pipScale = 0.3;
      });
      const base = VideoSize(width: 1000, height: 600);
      const pip = VideoSize(width: 400, height: 300);
      final plain = host.pipSnippetAdvanced(
        base: base,
        pip: pip,
        hasMask: false,
      );
      // pw = 400*0.3 = 120, ph = 90; x = 0.25*1000, y = 0.45*600.
      expect(plain, contains('scale=120:90'));
      expect(plain, contains('blend=all_mode=screen'));
      expect(plain, contains('overlay=x=250:y=270'));
      final masked = host.pipSnippetAdvanced(
        base: base,
        pip: pip,
        hasMask: true,
      );
      expect(masked, contains('[2:v]scale=120:90,format=gray[mg]'));
      expect(masked, contains('blend=all_mode=multiply'));
      // No free position: the corner preset drives (bottomRight).
      host.update(() {
        host.pipFreeX = null;
        host.pipFreeY = null;
        host.pipPosition = PipPosition.bottomRight;
      });
      final corner = host.pipSnippetAdvanced(
        base: base,
        pip: pip,
        hasMask: false,
      );
      expect(corner, contains('overlay=x=856:y=486'));
      expect(tester.takeException(), isNull);
    });
  });

  group('stage gestures', () {
    testWidgets('drag commits a free position; pinch grows the scale',
        (tester) async {
      final host = await pumpEditor(tester);
      // A main clip so the stage frame (and with it the PIP
      // layer) is built.
      host.clips.add(VideoClip(
        File('/tmp/tj_pro_v1270_pip/main.mp4'),
        const Duration(seconds: 10),
        16 / 9,
      ));
      host.update(() {
        host.fxPip = true;
        host.fxPipVideo = '/tmp/tj_pro_v1270_pip/inset.mp4';
      });
      await _frames(tester);
      // The inset layer renders (placeholder — the file does
      // not exist, so no video texture; the gesture layer is
      // the same widget the real inset uses). The placeholder
      // icon is the size-28 one; smaller matches are tool-row
      // chrome using the same glyph.
      final inset = find.byWidgetPredicate(
        (w) =>
            w is Icon && w.icon == Icons.picture_in_picture_alt && w.size == 28,
      );
      expect(inset, findsOneWidget);
      expect(host.pipFreePosActive, isFalse);
      await tester.drag(inset, const Offset(70, 45));
      await _frames(tester);
      expect(host.pipFreePosActive, isTrue,
          reason: 'the drop point must be committed, not snapped');
      expect(host.pipDragOffset, Offset.zero);
      expect(host.pipFreeX, inInclusiveRange(0.0, 1.0));
      expect(host.pipFreeY, inInclusiveRange(0.0, 1.0));

      // Pinch: two fingers spreading apart grow pipScale.
      final before = host.pipScale;
      final centre = tester.getCenter(inset);
      final g1 = await tester.startGesture(centre + const Offset(-18, 0));
      final g2 = await tester.startGesture(centre + const Offset(18, 0));
      await g1.moveBy(const Offset(-30, 0));
      await g2.moveBy(const Offset(30, 0));
      await tester.pump();
      await g1.up();
      await g2.up();
      await _frames(tester);
      expect(host.pipScale, greaterThan(before));
      expect(host.pipScale, lessThanOrEqualTo(0.5));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('PIP panel inventory (real tab surface)', () {
    testWidgets('blend + mask sections, feather, free-pos reset, '
        'size slider sync', (tester) async {
      final host = await pumpEditor(tester);
      host.update(() {
        host.fxPip = true;
        host.fxPipVideo = '/tmp/tj_pro_v1270_pip/inset.mp4';
      });
      host.openToolTab('overlay', 'pip');
      await _frames(tester);
      final drill = find.byKey(const Key('panelDrillDown'));
      expect(drill, findsOneWidget);
      Finder inDrill(String text) =>
          find.descendant(of: drill, matching: find.text(text));
      // Blend + Mask are sections of the PIP tab itself.
      expect(inDrill('Blend mode'), findsWidgets);
      expect(inDrill('Mask'), findsWidgets);

      // Mask section: shapes are offered; choosing one reveals
      // the feather slider.
      await tester.ensureVisible(inDrill('Mask').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(inDrill('Mask').first);
      await _frames(tester);
      expect(inDrill('Circle'), findsWidgets);
      await tester.tap(inDrill('Circle').first);
      await _frames(tester);
      expect(host.pipMask, 'circle');
      expect(inDrill('Mask feather (soft edge)'), findsWidgets);

      // Blend section: the ffmpeg mode rail is offered and a
      // tap writes the state the export consumes.
      await tester.ensureVisible(inDrill('Blend mode').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(inDrill('Blend mode').first);
      await _frames(tester);
      expect(inDrill('Screen'), findsWidgets);
      await tester.tap(inDrill('Screen').first);
      await _frames(tester);
      expect(host.pipBlend, 'screen');

      // Position section: with a free position committed, the
      // reset shows; tapping it returns to corner mode.
      host.update(() {
        host.pipFreeX = 0.3;
        host.pipFreeY = 0.2;
      });
      await _frames(tester);
      await tester.ensureVisible(inDrill('PIP position').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(inDrill('PIP position').first);
      await _frames(tester);
      final reset = find.byKey(const Key('pipFreePosReset'));
      expect(reset, findsOneWidget);
      await tester.ensureVisible(reset);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(reset);
      await _frames(tester);
      expect(host.pipFreePosActive, isFalse);

      // Size slider and the pinch share ONE field, both ways.
      await tester.ensureVisible(inDrill('PIP size').first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(inDrill('PIP size').first);
      await _frames(tester);
      final slider = find.byKey(const Key('pipScaleSlider'));
      expect(slider, findsOneWidget);
      host.update(() => host.pipScale = 0.42);
      await _frames(tester);
      expect(tester.widget<Slider>(slider).value, closeTo(0.42, 1e-9));
      tester.widget<Slider>(slider).onChanged!(0.5);
      await _frames(tester);
      expect(host.pipScale, 0.5);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
