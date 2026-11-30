/// BUILD v1.28.0 — News Studio Parts D + E.
///
/// D / Point #42: while a tool is open the main tool line
/// HIDES and the tool's own sub-bar takes the same bottom
/// slot; the panel shows ONLY the selected section; ✓/✗
/// restore the tool line exactly; the lower zone (and so the
/// preview) keeps its size. The Video Editor already swaps
/// its tool row the same way — asserted here too.
///
/// E1 / Point #43: the Reporter panel exposes the AI remove
/// AND the new manual chroma (auto detect + tolerance), the
/// chroma keys a COPY and leaves the source untouched; the
/// Logo panel's chroma lives in its Background section for
/// image logos, and a VIDEO logo gets manual re-key controls.
///
/// E2 / Point #44a: the Ticker panel's duplicated band-colour
/// swatches are gone; the control survives in the Ribbons
/// panel's Bottom ribbon editor (same preset field).
///
/// E3 / Point #44b: pasting a long Urdu ticker in the Maker
/// puts it on the RED (middle) band of the Final 3-Ribbon
/// preview, SCROLLING; the yellow top band keeps the headline.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/news_maker_screen.dart';
import 'package:tj_pro/news/news_project.dart';
import 'package:tj_pro/services/logo_key_service.dart';
import 'package:tj_pro/video/video_editor_controller.dart';
import 'package:tj_pro/video/video_editor_screen.dart';
import 'package:tj_pro/video/widgets/tool_rows.dart';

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
  // The Maker's State constructs an AudioRecorder eagerly;
  // the record plugin has no test implementation, and its
  // uncaught MissingPluginException otherwise lands inside
  // whichever test happens to be waiting on real async work.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('com.llfbandit.record/messages'),
    (MethodCall call) async => null,
  );
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<(ChannelPreset, NewsProject)> _pumpMaker(
  WidgetTester tester, {
  ChannelPreset? preset,
  NewsProject? project,
}) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final p = preset ?? ChannelPreset.nigraanTv();
  final proj = project ?? NewsProject.create(presetId: p.id);
  await tester.pumpWidget(
    MaterialApp(
      home: NewsMakerScreen(initialPreset: p, initialProject: proj),
    ),
  );
  await _frames(tester);
  expect(tester.takeException(), isNull);
  return (p, proj);
}

Future<void> _openTool(WidgetTester tester, String id) async {
  final target = find.byKey(Key('makerTool-$id'));
  for (var i = 0; i < 12; i++) {
    if (target.evaluate().isNotEmpty) {
      final rect = tester.getRect(target);
      if (rect.left >= 0 && rect.right <= 393) break;
    }
    await tester.drag(
      find.byKey(const Key('makerToolLine')),
      const Offset(-240, 0),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
  await tester.tap(target);
  await _frames(tester);
}

Future<void> _openSection(WidgetTester tester, String id) async {
  final target = find.byKey(Key('makerSubBarItem-$id'));
  // Reset the rail to the start first — the ListView builds
  // lazily, so a section left of the current view is not in the
  // tree and dragging left can never reveal it (same pattern as
  // panel_overflow_test's openSubBarSection).
  for (var i = 0; i < 12; i++) {
    await tester.drag(
      find.descendant(
        of: find.byKey(const Key('makerSubBar')),
        matching: find.byType(ListView),
      ),
      const Offset(240, 0),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
  for (var i = 0; i < 12; i++) {
    if (target.evaluate().isNotEmpty) {
      final rect = tester.getRect(target);
      if (rect.left >= 48 && rect.right <= 345) break;
    }
    await tester.drag(
      find.descendant(
        of: find.byKey(const Key('makerSubBar')),
        matching: find.byType(ListView),
      ),
      const Offset(-240, 0),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
  await tester.tap(target);
  await _frames(tester);
}

/// A 64×64 PNG: green field, red centre — a solid-background
/// photo/logo stand-in (the v1.27.0 chroma test's recipe).
Future<File> _greenPng(Directory dir, String name) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 64, 64),
    ui.Paint()..color = const ui.Color(0xFF00B140),
  );
  canvas.drawRect(
    const ui.Rect.fromLTWH(16, 16, 32, 32),
    ui.Paint()..color = const ui.Color(0xFFD50000),
  );
  final pic = recorder.endRecording();
  final img = await pic.toImage(64, 64);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  final f = File('${dir.path}/$name');
  await f.writeAsBytes(png!.buffer.asUint8List());
  return f;
}

double? _bandX(WidgetTester tester, Key bandKey) {
  final band = find.byKey(bandKey);
  if (band.evaluate().isEmpty) return null;
  final transforms = find
      .descendant(of: band, matching: find.byType(Transform))
      .evaluate()
      .map((e) => e.widget as Transform)
      .toList();
  for (final t in transforms) {
    final dx = t.transform.getTranslation().x;
    if (dx != 0) return dx;
  }
  return transforms.isEmpty
      ? null
      : transforms.first.transform.getTranslation().x;
}

const _longUrdu =
    'مولانا فضل الرحمن کی جماعت علماء اسلام (ف) کے اب تک گوجرانوالہ '
    'میں بڑا جلسہ عام منعقد ہوا جس میں ہزاروں کارکنان نے شرکت کی';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  // Generated ONCE in setUpAll (the real async zone): painting
  // a PNG awaits dart:ui futures, which deadlock inside a
  // testWidgets body's FakeAsync zone.
  late File logoPng;
  late File reporterPng;
  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('tj_v1280_ns');
    _mockPathProvider(tmp.path);
    logoPng = await _greenPng(tmp, 'logo.png');
    reporterPng = await _greenPng(tmp, 'reporter.png');
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Point #42 — the NS dock swap', () {
    testWidgets('tool open: tool line hides, sub-bar takes its '
        'slot, sections switch the panel, tick restores the '
        'line, lower zone size unchanged', (tester) async {
      final preset = ChannelPreset.nigraanTv()..logoPath = logoPng.path;
      await _pumpMaker(tester, preset: preset);

      expect(find.byKey(const Key('makerToolLine')), findsOneWidget);
      expect(find.byKey(const Key('makerSubBar')), findsNothing);
      final zoneBefore =
          tester.getSize(find.byKey(const Key('makerLowerZone')));

      await _openTool(tester, 'logo');
      expect(find.byKey(const Key('makerToolLine')), findsNothing);
      expect(find.byKey(const Key('makerSubBar')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('makerLowerZone'))),
        zoneBefore,
      );
      // The Logo tool's own sub-options, in the bottom row.
      // §10 Item A (P1): the Cube split made 8 sections, so the
      // rail scrolls — drag it and collect every section id it
      // builds instead of expecting all of them at once.
      // §10 Item A (P4): the Logo + Parts splits added source,
      // key, the part-* dock-tab sections, and method (25 here:
      // picker is absent — pick not armed — and glow color/level
      // are absent — glow off, so their conditional children are
      // dropped by _splitNsSections).
      final sectionIds = <String>{};
      for (var i = 0; i < 12; i++) {
        for (final w in tester.widgetList<InkWell>(find.byType(InkWell))) {
          final k = w.key;
          if (k is ValueKey<String> &&
              k.value.startsWith('makerSubBarItem-')) {
            sectionIds.add(k.value.substring('makerSubBarItem-'.length));
          }
        }
        await tester.drag(
          find.descendant(
            of: find.byKey(const Key('makerSubBar')),
            matching: find.byType(ListView),
          ),
          const Offset(-240, 0),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        sectionIds,
        {
          'logo',
          'source',
          'background',
          'key',
          'cube',
          'spin',
          'faces',
          'position',
          'parts',
          'part-logo',
          'part-logo-key',
          'part-hisay',
          'part-hisay-count',
          'part-hisay-help',
          'part-ghumao',
          'part-waqt',
          'part-glow',
          'part-glow-note',
          'part-glow-sweep',
          'part-glow-base',
          'part-glow-bg',
          'part-save',
          'part-save-size',
          'saved',
          'method',
        },
      );
      // Reset the rail to the start — the section switches below
      // assume it starts there (they only drag left).
      for (var i = 0; i < 12; i++) {
        await tester.drag(
          find.descendant(
            of: find.byKey(const Key('makerSubBar')),
            matching: find.byType(ListView),
          ),
          const Offset(240, 0),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      // Default section = Logo (the source controls).
      expect(
        find.byKey(const Key('logoMakerOpenButton')),
        findsOneWidget,
      );

      // Switching sections swaps ONLY the panel's content.
      await _openSection(tester, 'cube');
      expect(find.byKey(const Key('logoRotateSwitch')), findsOneWidget);
      expect(find.byKey(const Key('logoMakerOpenButton')), findsNothing);
      await _openSection(tester, 'logo');
      expect(
        find.byKey(const Key('logoMakerOpenButton')),
        findsOneWidget,
      );

      // The tick restores the main tool line exactly.
      await tester.tap(find.byKey(const Key('makerSubBarDone')));
      await _frames(tester);
      expect(find.byKey(const Key('makerToolLine')), findsOneWidget);
      expect(find.byKey(const Key('makerSubBar')), findsNothing);

      // And the cross does the same.
      await _openTool(tester, 'logo');
      expect(find.byKey(const Key('makerSubBar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('makerSubBarClose')));
      await _frames(tester);
      expect(find.byKey(const Key('makerToolLine')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('Video Editor: the tool row already swaps for '
        'the open panel', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: VideoEditorScreen()),
      );
      await _frames(tester);
      expect(find.byType(MainToolRow), findsOneWidget);
      final host = tester.state(find.byType(VideoEditorScreen))
          as VideoEditorController;
      host.openToolTab('overlay', 'keyframes');
      await _frames(tester);
      expect(find.byType(MainToolRow), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('Point #44b — pasted ticker scrolls on the red band', () {
    testWidgets('Maker: the Urdu ticker lands on the middle '
        'band and its scroll offset moves; the top band does '
        'not carry it', (tester) async {
      await _pumpMaker(tester);
      await _openTool(tester, 'ticker');
      await tester.enterText(
        find.byKey(const Key('tickerField')),
        _longUrdu,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const Key('makerPanelDone')));
      await _frames(tester);

      final midTexts = find
          .descendant(
            of: find.byKey(const Key('preview-middle-ribbon')),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((e) => (e.widget as Text).data ?? '')
          .toList();
      expect(
        midTexts.any((t) => t.contains('مولانا فضل الرحمن')),
        isTrue,
        reason: 'the pasted ticker is on the red band: $midTexts',
      );
      final topTexts = find
          .descendant(
            of: find.byKey(const Key('preview-top-stack-ribbon')),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((e) => (e.widget as Text).data ?? '')
          .toList();
      expect(
        topTexts.any((t) => t.contains('مولانا فضل الرحمن')),
        isFalse,
        reason: 'the yellow band keeps the headline, not the ticker',
      );

      final x0 = _bandX(tester, const Key('preview-middle-ribbon'));
      await tester.pump(const Duration(seconds: 2));
      final x1 = _bandX(tester, const Key('preview-middle-ribbon'));
      expect(x0, isNotNull);
      expect(x1, isNotNull);
      expect(
        x1,
        isNot(closeTo(x0!, 0.5)),
        reason: 'the red band scrolls ($x0 → $x1)',
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('Point #43 — BG remover + chroma surfaces', () {
    testWidgets('Reporter: AI remove + manual chroma exposed; '
        'auto chroma keys a copy, source untouched; remove key '
        'restores', (tester) async {
      final photo = reporterPng;
      final sourceBytes = photo.readAsBytesSync();
      final project = NewsProject.create()
        ..reporterPhotoPath = photo.path
        ..reporterKeySourcePath = photo.path;
      await _pumpMaker(tester, project: project);

      await _openTool(tester, 'reporter');
      // §10 Item A (P3): the AI path moved out of Name into
      // the BG remove section.
      await _openSection(tester, 'bgremove');
      expect(
        find.byKey(const Key('reporterBgRemoveButton')),
        findsOneWidget,
      );
      // The manual chroma lives in the Key section.
      await _openSection(tester, 'key');
      expect(
        find.byKey(const Key('reporterKeyAutoButton')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('reporterKeyPickButton')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('reporterKeyToleranceSlider')),
        findsOneWidget,
      );

      // The buttons sit below the fold in the panel's scroll view
      // (the explainer + picker grew the section) — scroll them
      // into view first, like the Remove-key tap below does.
      await tester.ensureVisible(
        find.byKey(const Key('reporterKeyAutoButton')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('reporterKeyAutoButton')));
      // The key chain does REAL file IO + image decoding
      // started from a tap (fake zone): it only progresses
      // when the test alternates real-async slices (where the
      // IO/codec work runs) with pumps (where the chain's
      // continuations and setStates land).
      for (var i = 0; i < 40 && project.reporterKeyColor == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _frames(tester);
      expect(project.reporterKeyColor, isNotNull);
      expect(
        (project.reporterKeyColor! >> 8) & 0xFF,
        greaterThan(120),
        reason: 'the detected colour is the green background',
      );
      expect(project.reporterPhotoPath, isNot(photo.path));
      final keyed = await tester.runAsync(
        () => LogoKeyService.decodeImageFile(
          File(project.reporterPhotoPath!),
        ),
      );
      expect(keyed, isNotNull);
      // Corner = keyed out (alpha 0); centre = the subject.
      expect(keyed!.rgba[3], 0);
      final centre = ((32 * 64) + 32) * 4;
      expect(keyed.rgba[centre + 3], 255);
      // The source file was never modified.
      expect(photo.readAsBytesSync(), sourceBytes);

      // Remove key restores the original photo.
      final removeBtn = find.byKey(const Key('reporterKeyRemoveButton'));
      await tester.ensureVisible(removeBtn);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(removeBtn);
      await _frames(tester);
      expect(project.reporterKeyColor, isNull);
      expect(project.reporterPhotoPath, photo.path);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('Reporter: colour picker swatches key the chosen colour',
        (tester) async {
      final photo = reporterPng;
      final project = NewsProject.create()
        ..reporterPhotoPath = photo.path
        ..reporterKeySourcePath = photo.path;
      await _pumpMaker(tester, project: project);

      await _openTool(tester, 'reporter');
      // §10 Item A (P3): the swatches + hue slider moved from
      // Background into the Custom section.
      await _openSection(tester, 'custom');
      // The picker: six swatches + the rainbow hue slider.
      expect(
        find.byKey(Key('reporterKeySwatch-${0xFF00B140}')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('reporterKeySwatch-${0xFF0047BB}')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('reporterKeyHueSlider')),
        findsOneWidget,
      );

      // Tap the GREEN swatch: the green background is keyed
      // out — same result as the auto-detect, but the colour
      // came from the picker, not the detector. The swatches
      // sit below the fold — scroll them into view first.
      await tester.ensureVisible(
        find.byKey(Key('reporterKeySwatch-${0xFF00B140}')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(
        find.byKey(Key('reporterKeySwatch-${0xFF00B140}')),
      );
      for (var i = 0; i < 40 && project.reporterKeyColor == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _frames(tester);
      expect(project.reporterKeyColor, 0xFF00B140);
      expect(project.reporterPhotoPath, isNot(photo.path));
      final keyed = await tester.runAsync(
        () => LogoKeyService.decodeImageFile(
          File(project.reporterPhotoPath!),
        ),
      );
      expect(keyed, isNotNull);
      expect(keyed!.rgba[3], 0, reason: 'corner = keyed-out green');
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('Logo: image chroma in the Background section; '
        'a video logo exposes manual re-key controls',
        (tester) async {
      final preset = ChannelPreset.nigraanTv()..logoPath = logoPng.path;
      await _pumpMaker(tester, preset: preset);
      await _openTool(tester, 'logo');
      // §10 Item A (P4): tolerance stays in Background; the
      // auto/pick buttons moved to the Key section.
      await _openSection(tester, 'background');
      expect(
        find.byKey(const Key('logoKeyToleranceSlider')),
        findsOneWidget,
      );
      await _openSection(tester, 'key');
      expect(find.byKey(const Key('logoKeyAutoButton')), findsOneWidget);
      expect(find.byKey(const Key('logoKeyPickButton')), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));

      // A video logo: auto at pick + the new manual controls.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await _frames(tester);
      final videoFile = File('${tmp.path}/logo.mp4')
        ..writeAsBytesSync(const [0, 1, 2, 3]);
      final vPreset = ChannelPreset.nigraanTv()
        ..logoMediaKind = 'video'
        ..logoVideoPath = videoFile.path;
      await _pumpMaker(tester, preset: vPreset);
      await _openTool(tester, 'logo');
      await _openSection(tester, 'key');
      expect(
        find.byKey(const Key('logoVideoKeyAutoButton')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('logoVideoKeyPickButton')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });

    test('NewsProject JSON round-trips the reporter key fields', () {
      final p = NewsProject.create()
        ..reporterPhotoPath = '/x/keyed.png'
        ..reporterKeySourcePath = '/x/source.png'
        ..reporterKeyColor = 0xFF00B140
        ..reporterKeyTolerance = 0.42;
      final back = NewsProject.fromJson(p.toJson());
      expect(back.reporterKeySourcePath, '/x/source.png');
      expect(back.reporterKeyColor, 0xFF00B140);
      expect(back.reporterKeyTolerance, 0.42);
      // A pre-v1.28 project JSON has none of the keys.
      final old = NewsProject.fromJson({'id': 'old'});
      expect(old.reporterKeyColor, isNull);
      expect(old.reporterKeyTolerance, 0.30);
    });
  });

  group('Point #44a — the band-colour duplicate is gone', () {
    testWidgets('Ticker panel has no band-colour swatches in '
        'any section; Ribbons keeps the editor', (tester) async {
      await _pumpMaker(tester);
      await _openTool(tester, 'ticker');
      // §10 Item A (P3): the ticker sections are Urdu / English /
      // Label / Style / Text style / Motion / Size now.
      for (final section in [
        'urdu',
        'english',
        'label',
        'style',
        'textstyle',
        'motion',
        'size',
      ]) {
        await _openSection(tester, section);
        expect(
          find.text('Ticker band colour (the bottom strip)'),
          findsNothing,
        );
      }
      await tester.tap(find.byKey(const Key('makerPanelDone')));
      await _frames(tester);
      await _openTool(tester, 'ribbons');
      // §10 Item A: the English editor is its own section now.
      await _openSection(tester, 'english');
      final swatch = find.byKey(Key('swatch-english-${0xFFD50000}'));
      await tester.ensureVisible(swatch);
      expect(swatch, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
