/// BUILD v1.27.0 — Video Editor half: Slide / Insert / Paste
/// wired from the CHECK #9 planners (timeline_edit_ops.dart).
///
/// State-level proofs through the real editor State (grabbed
/// as its VideoEditorController, the build_v1160 pattern):
///   * Slide applies the planner's delta to exactly the three
///     involved clips, the total length is preserved, and an
///     UNTOUCHED clip's trimEnd == -1 sentinel survives
///     (the write-back discipline of the integration note).
///   * Slide on an edge clip refuses with its status message
///     and changes nothing.
///   * Paste at the playhead inserts an independent copy
///     (count +1, durations correct, selection follows), and
///     untouched clips keep their sentinel.
///   * The Trim panel's new drill section exists with honest
///     enable states (no clips / empty clipboard = disabled).
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

VideoClip _video(String name, double durSec,
    {double ts = 0, double te = -1}) {
  final c = VideoClip(
    File('/tmp/tj_pro_v1270/$name'),
    Duration(milliseconds: (durSec * 1000).round()),
    16 / 9,
  );
  c.trimStart = ts;
  c.trimEnd = te;
  return c;
}

VideoClip _photo(String name, double durSec) =>
    _video(name, durSec)..isPhoto = true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    _mockPathProvider('/tmp/tj_pro_v1270');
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

  group('v1.27.0 VE — Slide', () {
    testWidgets('delta applied to the three clips only; total '
        'preserved; untouched sentinel survives', (tester) async {
      final host = await pumpEditor(tester);
      final a = _video('a.mp4', 10, ts: 0, te: 6);
      final b = _video('b.mp4', 10, ts: 2, te: 8);
      final c = _video('c.mp4', 10, ts: 1, te: 9);
      final d = _video('d.mp4', 10); // trimEnd -1, not involved
      host.clips.addAll([a, b, c, d]);
      host.selected = 1;
      host.update(() {});
      await _frames(tester);
      final totalBefore = host.totalDurationSec;
      expect(totalBefore, 30);

      host.slideSelectedBy(-0.5);

      // The planner's write-back: prev end, own window, next
      // start — nothing else moves.
      expect(a.trimStart, 0);
      expect(a.trimEnd, 5.5);
      expect(b.trimStart, 1.5);
      expect(b.trimEnd, 7.5);
      expect(b.effectiveDuration, 6); // own length unchanged
      expect(c.trimStart, 0.5);
      expect(c.trimEnd, 9);
      // The sentinel discipline: clip D was not touched, so
      // its -1 (full file) survives exactly.
      expect(d.trimEnd, -1);
      expect(host.totalDurationSec, totalBefore);
      expect(host.status, contains('Slide done'));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('edge clip refuses with its message and '
        'changes nothing', (tester) async {
      final host = await pumpEditor(tester);
      final a = _video('a.mp4', 10, te: 6);
      final b = _video('b.mp4', 10, ts: 2, te: 8);
      host.clips.addAll([a, b]);
      host.selected = 0;
      host.update(() {});
      await _frames(tester);

      host.slideSelectedBy(0.1);

      expect(host.status, contains('Slide needs neighbours'));
      expect(a.trimStart, 0);
      expect(a.trimEnd, 6);
      expect(b.trimStart, 2);
      expect(b.trimEnd, 8);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('v1.27.0 VE — Paste', () {
    testWidgets('paste at the playhead inserts an independent '
        'copy; count +1, durations correct, sentinel survives',
        (tester) async {
      final host = await pumpEditor(tester);
      final a = _photo('a.png', 4);
      final b = _photo('b.png', 4);
      final c = _photo('c.png', 8); // trimEnd -1
      host.clips.addAll([a, b, c]);
      host.selected = 0;
      host.update(() {});
      await _frames(tester);

      host.copySelectedClip();
      expect(host.hasClipboardClip, isTrue);

      // Park the strip so the playhead (the strip-centre
      // second) sits exactly on the a|b boundary at 4s.
      expect(host.tlScroll.hasClients, isTrue);
      host.tlScroll.jumpTo(4 * host.tlPxPerSec);
      await _frames(tester);

      host.pasteAtPlayhead();

      expect(host.clips.length, 4);
      expect(host.clips[1].file.path, a.file.path);
      expect(host.clips[1].effectiveDuration, 4);
      expect(host.clips[1].isPhoto, isTrue);
      expect(host.clips[2].file.path, b.file.path);
      expect(host.selected, 1);
      expect(host.totalDurationSec, 20);
      // The pasted copy is independent of the original.
      expect(identical(host.clips[1], a), isFalse);
      // Untouched clips keep their sentinel.
      expect(c.trimEnd, -1);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('v1.27.0 VE — Trim panel section', () {
    testWidgets('the Slide / insert / paste drill section '
        'exists with honest enable states', (tester) async {
      final host = await pumpEditor(tester);
      // Open the Precut tool (its panel embeds the Trim panel),
      // like build_v1140's Trim-panel proof.
      final target = find.descendant(
        of: find.byType(MainToolRow),
        matching: find.text('Precut'),
      );
      for (var i = 0; i < 14 && target.evaluate().isEmpty; i++) {
        for (final rail in find.byType(ListView).evaluate()) {
          await tester.drag(find.byWidget(rail.widget), const Offset(-240, 0));
        }
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(target, findsWidgets);
      await tester.ensureVisible(target.first);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(target.first);
      await _frames(tester);

      // Drill into the new section (Point #29: one chip line).
      final chip = find.text('Slide / insert / paste');
      await tester.ensureVisible(chip);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(chip);
      await _frames(tester);

      expect(find.byKey(const Key('slideNudgeBack')), findsOneWidget);
      expect(find.byKey(const Key('slideNudgeNext')), findsOneWidget);
      expect(find.byKey(const Key('clipCopyButton')), findsOneWidget);
      expect(find.byKey(const Key('clipPasteButton')), findsOneWidget);
      expect(find.byKey(const Key('clipInsertButton')), findsOneWidget);
      // No clips + empty clipboard: Slide, Copy and Paste are
      // honestly disabled; Insert (a picker) stays available.
      expect(
        tester.widget<TextButton>(find.byKey(const Key('slideNudgeBack')))
            .onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(find.byKey(const Key('clipCopyButton')))
            .onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(find.byKey(const Key('clipPasteButton')))
            .onPressed,
        isNull,
      );
      // Add a clip and copy it: Paste enables.
      host.clips.add(_photo('a.png', 4));
      host.selected = 0;
      host.copySelectedClip();
      await _frames(tester);
      expect(
        tester.widget<TextButton>(find.byKey(const Key('clipPasteButton')))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
