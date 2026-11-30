// Engines manager screen (audit 2026-11-29, user request): manual
// per-engine download with visible status, alongside the unchanged
// automatic download.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/services/model_pack_service.dart';
import 'package:tj_pro/widgets/engines_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('formatEngineSize', () {
    test('bytes and KB', () {
      expect(formatEngineSize(512), '512 B');
      expect(formatEngineSize(299741), '292.7 KB');
    });

    test('megabytes with one decimal', () {
      expect(formatEngineSize(114538221), '109.2 MB');
      expect(formatEngineSize(304892708), '290.8 MB');
    });
  });

  test('every registered pack has a display name + description', () {
    for (final pack in ModelPackService.packs) {
      expect(
        kEngineInfo.containsKey(pack.id),
        isTrue,
        reason: 'pack ${pack.id} has no Engines-screen entry',
      );
      expect(kEngineInfo[pack.id]!.$1.isNotEmpty, isTrue);
    }
    expect(ModelPackService.packs.length, 15);
  });

  testWidgets('Engines screen lists every engine with status + size',
      (tester) async {
    // The screen reads the packs dir via path_provider; without a
    // mock the channel call never completes under the test binding.
    // Sync dir creation: async dart:io never completes inside a
    // testWidgets fake-async body (known flutter_test gotcha).
    final tmp = Directory.systemTemp.createTempSync('engines_test_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationSupportDirectory') {
          return tmp.path;
        }
        return null;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
    });
    await tester.pumpWidget(
      const MaterialApp(home: EnginesScreen()),
    );
    // The screen reads the packs dir with real dart:io
    // (File.exists/length) — under the test binding's fake async
    // each runAsync+pump cycle advances about one wave of the
    // ~120 sequential awaits in _refresh (12 packs x isReady +
    // hasPartialFiles), so loop until the header lands (bounded;
    // the panel_audit tests use the same runAsync pattern).
    for (var i = 0; i < 300; i++) {
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
      if (find.textContaining('engines downloaded').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.textContaining('0 of 15 engines downloaded'), findsOneWidget);
    expect(find.textContaining('659.8 MB'), findsOneWidget);
    expect(find.byKey(const Key('enginesDownloadAllButton')), findsOneWidget);
    // In the test env no pack is on disk: every row reports it.
    await tester.scrollUntilVisible(
      find.text('Background Remover (BiRefNet)'),
      500,
    );
    expect(find.text('109.2 MB'), findsOneWidget);
    expect(
      find.byKey(const Key('engineDownload-birefnet_fp16')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('Urdu Captions (Shruti)'),
      500,
    );
    expect(find.text('51.4 MB'), findsOneWidget);
  });
}
