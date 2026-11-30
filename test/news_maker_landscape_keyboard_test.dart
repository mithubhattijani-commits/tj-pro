// News Maker landscape + keyboard-overflow (v1.32.0, user reports
// 2026-11-29, app 1.30.0):
//
// 1. LANDSCAPE: tapping 16:9 Landscape in the Format toggle left
//    the preview as a small PORTRAIT frame on the left, black on
//    the right. Root cause: TemplateMediaPreview (the clips-present
//    path) built its inner NigraanFinalPreview WITHOUT aspectRatio,
//    so the furniture fell back to the 9/16 default while the outer
//    box and the media layer were already landscape. These tests pin
//    the fix at widget level and at the Maker level (switching format
//    AFTER a clip is added reflows the composition).
//
// 2. KEYBOARD: opening the Tehreer / Ticker inspector with the
//    keyboard open showed "BOTTOM OVERFLOWED BY 33 PIXELS" stripes
//    and a CrashGuard "Something went wrong" banner. Root cause:
//    the Maker's outer Column has ~452 px of fixed chrome (project
//    bar + Format row + lower zone + tool/sub bar) and only the
//    preview flexes — with the keyboard shrinking the body below
//    that, the Column overflowed. The lower zone is now
//    keyboard-aware (shrinks to what fits). These tests reproduce
//    the keyboard-open layout and fail on any render exception.
//
// Bounded pumps only — the Maker previews embed the repeating
// ticker animation, so pumpAndSettle would never settle.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/news_maker_screen.dart';
import 'package:tj_pro/news/news_project.dart';
import 'package:tj_pro/news/widgets/nigraan_final_preview.dart';
import 'package:tj_pro/news/widgets/template_media_preview.dart';

void _mockPathProvider() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return '/tmp/tj_pro_landscape';
      }
      if (call.method == 'getTemporaryDirectory') {
        return '/tmp/tj_pro_landscape_tmp';
      }
      return null;
    },
  );
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

void _expectNoRenderError(WidgetTester tester, String what) {
  final error = tester.takeException();
  expect(error, isNull, reason: 'render exception in $what: $error');
}

/// Opens a News Maker tool: closes any open panel first, drags the
/// tool line until the tool is built, then taps it.
Future<void> _openMakerTool(WidgetTester tester, String id) async {
  final done = find.byKey(const Key('makerPanelDone'));
  if (done.evaluate().isNotEmpty) {
    await tester.tap(done);
    await _frames(tester);
  }
  final target = find.byKey(Key('makerTool-$id'));
  for (var i = 0; i < 12; i++) {
    if (target.evaluate().isNotEmpty) break;
    await tester.drag(
      find.byKey(const Key('makerToolLine')),
      const Offset(-240, 0),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
  expect(target, findsOneWidget, reason: 'maker tool $id not found');
  await tester.tap(target);
  await _frames(tester);
  _expectNoRenderError(tester, 'News Maker tool $id');
}

/// Opens one drill-down section of the open tool's panel by
/// tapping its sub-bar item (drags the sub-bar rail until the
/// item is built). §10 Item A: panels are split into sections.
Future<void> _openSection(WidgetTester tester, String id) async {
  final target = find.byKey(Key('makerSubBarItem-$id'));
  final subBar = find.byKey(const Key('makerSubBar'));
  for (var i = 0; i < 12; i++) {
    if (target.evaluate().isNotEmpty) break;
    await tester.drag(subBar, const Offset(-240, 0));
    await tester.pump(const Duration(milliseconds: 60));
  }
  expect(target, findsOneWidget, reason: 'section $id not found');
  await tester.ensureVisible(target);
  await _frames(tester);
  await tester.tap(target);
  await _frames(tester);
}

void main() {
  setUpAll(() {
    _mockPathProvider();
    SharedPreferences.setMockInitialValues({});
    Directory('/tmp/tj_pro_landscape').createSync(recursive: true);
    Directory('/tmp/tj_pro_landscape_tmp').createSync(recursive: true);
    // A real tiny PNG for the Maker's clip path.
    File('/tmp/tj_pro_landscape/pixel.png').writeAsBytesSync(const [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00,
      0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01,
      0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F,
      0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
      0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00,
      0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]);
  });

  group('TemplateMediaPreview follows the aspect', () {
    Future<Size> pumpPreview(WidgetTester tester, double aspect) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TemplateMediaPreview(
                preset: ChannelPreset.nigraanTv(),
                mediaPaths: const [],
                height: 300,
                aspectRatio: aspect,
              ),
            ),
          ),
        ),
      );
      await _frames(tester);
      return tester.getSize(find.byType(NigraanFinalPreview));
    }

    testWidgets('16:9 preview furniture is 16:9 wide', (tester) async {
      final size = await pumpPreview(tester, 16 / 9);
      expect(size.width / size.height, closeTo(16 / 9, 0.01));
      _expectNoRenderError(tester, 'TemplateMediaPreview 16:9');
    });

    testWidgets('9:16 preview furniture is 9:16 tall', (tester) async {
      final size = await pumpPreview(tester, 9 / 16);
      expect(size.width / size.height, closeTo(9 / 16, 0.01));
      _expectNoRenderError(tester, 'TemplateMediaPreview 9:16');
    });
  });

  group('Maker format switch reflows the composition', () {
    Future<void> pumpMaker(WidgetTester tester, NewsProject project) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: NewsMakerScreen(
            initialPreset: ChannelPreset.nigraanTv(),
            initialProject: project,
          ),
        ),
      );
      await _frames(tester);
      _expectNoRenderError(tester, 'News Maker initial build');
    }

    double previewRatio(WidgetTester tester) {
      final size =
          tester.getSize(find.byKey(const Key('makerMediaPreview')));
      return size.width / size.height;
    }

    testWidgets('16:9 project with a clip previews 16:9', (tester) async {
      final project = NewsProject.create()
        ..aspect = '16:9'
        ..clipPaths = ['/tmp/tj_pro_landscape/pixel.png'];
      await pumpMaker(tester, project);
      expect(previewRatio(tester), closeTo(16 / 9, 0.01));
    });

    testWidgets('switching to 9:16 after a clip reflows to 9:16',
        (tester) async {
      final project = NewsProject.create()
        ..aspect = '16:9'
        ..clipPaths = ['/tmp/tj_pro_landscape/pixel.png'];
      await pumpMaker(tester, project);
      expect(previewRatio(tester), closeTo(16 / 9, 0.01));
      await tester.tap(find.text('9:16 Reel'));
      await _frames(tester);
      _expectNoRenderError(tester, 'switch to 9:16');
      expect(previewRatio(tester), closeTo(9 / 16, 0.01));
      // And back: landscape again, no portrait strip left.
      await tester.tap(find.text('16:9 Landscape'));
      await _frames(tester);
      _expectNoRenderError(tester, 'switch back to 16:9');
      expect(previewRatio(tester), closeTo(16 / 9, 0.01));
    });
  });

  group('Maker inspector with the keyboard open never overflows', () {
    Future<void> pumpMakerWithKeyboard(
      WidgetTester tester,
      Size phone,
      double keyboardHeight,
    ) async {
      tester.view.physicalSize = phone;
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
      addTearDown(tester.view.reset);
      final project = NewsProject.create()
        ..tehreer = 'اسلام آباد: وزیراعظم نے نئے صوبوں کے قیام پر '
            'کابینہ اجلاس طلب کر لیا۔'
        ..tickerText = 'تازہ ترین: ملک بھر میں موسم خشک'
        ..englishTickerText = 'Pakistan weather update: dry conditions'
        ..tickerLabel = 'BREAKING NEWS'
        ..clipPaths = ['/tmp/tj_pro_landscape/pixel.png'];
      await tester.pumpWidget(
        MaterialApp(
          home: NewsMakerScreen(
            initialPreset: ChannelPreset.nigraanTv(),
            initialProject: project,
          ),
        ),
      );
      await _frames(tester);
      _expectNoRenderError(tester, 'Maker with keyboard $phone/$keyboardHeight');
    }

    testWidgets('Tehreer panel, keyboard open, 360x640', (tester) async {
      // Without the fix this overflows: fixed chrome (~452 px)
      // exceeds the keyboard-shrunken body (~340 px).
      await pumpMakerWithKeyboard(tester, const Size(360, 640), 300);
      await _openMakerTool(tester, 'tehreer');
      await tester.tap(find.byKey(const Key('tehreerField')));
      await _frames(tester);
      expect(find.byKey(const Key('tehreerField')), findsOneWidget);
      _expectNoRenderError(tester, 'Tehreer with keyboard open');
    });

    testWidgets('Ticker panel, keyboard open, 360x740', (tester) async {
      await pumpMakerWithKeyboard(tester, const Size(360, 740), 350);
      await _openMakerTool(tester, 'ticker');
      // §10 Item A (P3): the English field is in the 'English'
      // section now, not the first ('Urdu') one.
      await _openSection(tester, 'english');
      await tester.tap(find.byKey(const Key('englishTickerField')));
      await _frames(tester);
      expect(find.byKey(const Key('englishTickerField')), findsOneWidget);
      _expectNoRenderError(tester, 'Ticker with keyboard open');
    });
  });
}
