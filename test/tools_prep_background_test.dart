// AUTO-DOWNLOAD (2026-11-29, staged for v1.31.0) + reporter
// crash follow-up: the background preparation's pure contracts.
//
// Pinned here:
//  * The preparation list is DERIVED from the real registry —
//    every [ModelPackService] pack (including BiRefNet, the
//    reporter BG remover's model) is in the list, so a new pack
//    joins the auto-download with no code change.
//  * Every pack has a real human label — no 'AI model (<id>)'
//    fallback leaking into the progress banner / prep screen.
//  * The background notifiers start idle (no phantom banner).
import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/services/first_run_prep_service.dart';
import 'package:tj_pro/services/model_pack_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('auto-download preparation list (derived from registry)', () {
    test('every registered pack is in the list, incl. BiRefNet', () {
      final ids = <String>{
        for (final item in FirstRunPrepService.items()) item.id,
      };
      for (final pack in ModelPackService.packs) {
        expect(ids, contains('pack:${pack.id}'));
      }
      expect(ids, contains('pack:birefnet_fp16'));
      expect(ids, contains('whisper'));
      expect(ids, contains('kasheeda'));
      expect(ids, contains('translate'));
    });

    test('every pack has a real label (no id fallback)', () {
      for (final item in FirstRunPrepService.items()) {
        if (!item.id.startsWith('pack:')) continue;
        expect(item.label, isNot(startsWith('AI model (')));
        expect(item.label, isNotEmpty);
      }
    });

    test('every item carries a positive download weight', () {
      for (final item in FirstRunPrepService.items()) {
        expect(item.weightBytes, greaterThan(0));
      }
    });
  });

  group('background notifiers start idle', () {
    test('no run in flight, no progress yet', () {
      expect(FirstRunPrepService.backgroundRunning.value, isFalse);
      expect(FirstRunPrepService.backgroundProgress.value, isNull);
    });
  });

  group('overallFor (progress math)', () {
    test('byte-weighted overall across items', () {
      expect(
        FirstRunPrepService.overallFor(
          <double>[1, 0.5, 0],
          <int>[100, 100, 100],
        ),
        closeTo(0.5, 0.001),
      );
      expect(
        FirstRunPrepService.overallFor(<double>[1, 1], <int>[1, 1]),
        1,
      );
    });
  });
}
