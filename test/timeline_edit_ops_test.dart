// CHECK #9 — externally generated Timeline Edit Ops (Slide / Insert / Paste).
// Tests written against MASTER-PROMPT-TIMELINE-EDIT-OPS.txt contracts.
// Base timeline A: durations [10,10,10], starts [0,2,1], ends [4,6,9]
//   effective [4,4,8], total 16, boundaries at 0 / 4 / 8 / 16.
import 'package:flutter_test/flutter_test.dart';

import 'package:tj_pro/video/timeline_edit_ops.dart';

const double _eps = 1e-9;

void expectList(List<double> actual, List<double> expected) {
  expect(actual.length, expected.length, reason: 'length: $actual vs $expected');
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i], closeTo(expected[i], _eps),
        reason: 'index $i: $actual vs $expected');
  }
}

double totalOf(List<double> starts, List<double> ends) {
  var t = 0.0;
  for (var i = 0; i < starts.length; i++) {
    t += ends[i] - starts[i];
  }
  return t;
}

/// Invariant sweep for a successful op result on a healthy timeline:
/// every piece within [0, duration], start < end, every piece >= minClipSec.
void expectHealthy(
  List<double> durations,
  List<double> starts,
  List<double> ends, {
  double minClipSec = 0.3,
}) {
  expect(starts.length, durations.length);
  expect(ends.length, durations.length);
  for (var i = 0; i < durations.length; i++) {
    expect(starts[i] >= 0, isTrue, reason: 'clip $i start < 0');
    expect(starts[i] < ends[i], isTrue, reason: 'clip $i start >= end');
    expect(ends[i] <= durations[i] + _eps, isTrue,
        reason: 'clip $i end > duration');
    expect(ends[i] - starts[i] >= minClipSec - _eps, isTrue,
        reason: 'clip $i below floor: ${ends[i] - starts[i]}');
  }
}

// Base timeline A factories (fresh lists per test).
List<double> aDur() => [10, 10, 10];
List<double> aTs() => [0, 2, 1];
List<double> aTe() => [4, 6, 9];

void main() {
  // ==========================================================
  // HELPERS
  // ==========================================================
  group('helpers', () {
    test('effectiveDurations on base A', () {
      expectList(effectiveDurations(aTs(), aTe()), [4, 4, 8]);
    });

    test('effectiveDurations of empty lists is empty', () {
      expect(effectiveDurations(const [], const []), isEmpty);
    });

    test('startOf prefix sums on base A', () {
      expect(startOf(aTs(), aTe(), 0), 0);
      expect(startOf(aTs(), aTe(), 1), closeTo(4, _eps));
      expect(startOf(aTs(), aTe(), 2), closeTo(8, _eps));
      expect(startOf(aTs(), aTe(), 3), closeTo(16, _eps));
    });

    test('startOf clamps: negative index -> 0, beyond end -> total', () {
      expect(startOf(aTs(), aTe(), -3), 0);
      expect(startOf(aTs(), aTe(), 99), closeTo(16, _eps));
    });

    test('startOf of empty lists is 0', () {
      expect(startOf(const [], const [], 2), 0);
    });
  });

  // ==========================================================
  // SLIDE
  // ==========================================================
  group('planSlide', () {
    test('happy path +2: window + both neighbours shift, delta applied', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 1, deltaSec: 2);
      expect(r.ok, isTrue);
      expect(r.refusal, isNull);
      expect(r.appliedDelta, closeTo(2, _eps));
      expectList(r.trimStarts, [0, 4, 3]);
      expectList(r.trimEnds, [6, 8, 9]);
    });

    test('happy path -0.5', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 1, deltaSec: -0.5);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(-0.5, _eps));
      expectList(r.trimStarts, [0, 1.5, 0.5]);
      expectList(r.trimEnds, [3.5, 5.5, 9]);
    });

    test('total length EXACTLY preserved and slid clip duration unchanged',
        () {
      for (final d in [2.0, -0.5, 4.0, -1.0]) {
        final r = planSlide(
            durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
            index: 1, deltaSec: d);
        expect(r.ok, isTrue, reason: 'delta $d');
        expect(totalOf(r.trimStarts, r.trimEnds), closeTo(16, _eps),
            reason: 'delta $d total');
        expect(r.trimEnds[1] - r.trimStarts[1], closeTo(4, _eps),
            reason: 'delta $d own duration');
      }
    });

    test('clamp by SELF TAIL room (+10 -> +4)', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 1, deltaSec: 10);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(4, _eps));
      expectList(r.trimStarts, [0, 6, 5]);
      expectList(r.trimEnds, [8, 10, 9]);
    });

    test('clamp by SELF HEAD room (-10 -> -2)', () {
      // next clip has trimStart 5, so its head room (5) does not bind first.
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [0, 2, 5],
          trimEnds: [4, 6, 9],
          index: 1,
          deltaSec: -10);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(-2, _eps));
      expectList(r.trimStarts, [0, 0, 3]);
      expectList(r.trimEnds, [2, 4, 9]);
    });

    test('clamp by PREV SOURCE room (+3 -> +1)', () {
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [0, 2, 1],
          trimEnds: [9, 6, 9],
          index: 1,
          deltaSec: 3);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(1, _eps));
      expectList(r.trimStarts, [0, 3, 2]);
      expectList(r.trimEnds, [10, 7, 9]);
    });

    test('clamp by PREV MIN-LENGTH (-2 -> -0.7, prev lands exactly on floor)',
        () {
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [3, 2, 1],
          trimEnds: [4, 6, 9],
          index: 1,
          deltaSec: -2);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(-0.7, _eps));
      expect(r.trimEnds[0] - r.trimStarts[0], closeTo(0.3, _eps));
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(13, _eps));
    });

    test('clamp by NEXT MIN-LENGTH (+3 -> +0.7, next lands exactly on floor)',
        () {
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [0, 2, 8],
          trimEnds: [4, 6, 9],
          index: 1,
          deltaSec: 3);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(0.7, _eps));
      expect(r.trimEnds[2] - r.trimStarts[2], closeTo(0.3, _eps));
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(9, _eps));
    });

    test('clamp by NEXT HEAD room (-10 -> -1, next trimStart lands on 0)', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 1, deltaSec: -10);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(-1, _eps));
      expect(r.trimStarts[2], closeTo(0, _eps));
    });

    test('custom minClipSec is honoured (0.5 floor -> clamp +0.5)', () {
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [0, 2, 8],
          trimEnds: [4, 6, 9],
          index: 1,
          deltaSec: 3,
          minClipSec: 0.5);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(0.5, _eps));
      expect(r.trimEnds[2] - r.trimStarts[2], closeTo(0.5, _eps));
    });

    test('first clip refused edgeClip', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 0, deltaSec: 1);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.edgeClip);
    });

    test('last clip refused edgeClip', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 2, deltaSec: -1);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.edgeClip);
    });

    test('single-clip timeline: its only clip is an edge clip', () {
      final r = planSlide(
          durations: [10], trimStarts: [0], trimEnds: [5],
          index: 0, deltaSec: 1);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.edgeClip);
    });

    test('bad index refused indexOutOfRange (negative, too big, empty)', () {
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: -1, deltaSec: 1)
              .refusal,
          EditRefusal.indexOutOfRange);
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: 3, deltaSec: 1)
              .refusal,
          EditRefusal.indexOutOfRange);
      expect(
          planSlide(
                  durations: const [],
                  trimStarts: const [],
                  trimEnds: const [],
                  index: 0,
                  deltaSec: 1)
              .refusal,
          EditRefusal.indexOutOfRange);
    });

    test('zero delta refused zeroDelta', () {
      final r = planSlide(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          index: 1, deltaSec: 0);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.zeroDelta);
    });

    test('no tail room at all (+1) refused zeroDelta', () {
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [0, 2, 1],
          trimEnds: [4, 10, 9],
          index: 1,
          deltaSec: 1);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.zeroDelta);
    });

    test('no head room at all (-1) refused zeroDelta', () {
      final r = planSlide(
          durations: [10, 10, 10],
          trimStarts: [0, 0, 0],
          trimEnds: [4, 6, 9],
          index: 1,
          deltaSec: -1);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.zeroDelta);
    });

    test('NaN / infinite delta refused invalidInput', () {
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: 1, deltaSec: double.nan)
              .refusal,
          EditRefusal.invalidInput);
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: 1, deltaSec: double.infinity)
              .refusal,
          EditRefusal.invalidInput);
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: 1, deltaSec: double.negativeInfinity)
              .refusal,
          EditRefusal.invalidInput);
    });

    test('invalid timelines refused invalidInput', () {
      // NaN inside a list
      expect(
          planSlide(
                  durations: aDur(),
                  trimStarts: [0, double.nan, 1],
                  trimEnds: aTe(),
                  index: 1,
                  deltaSec: 1)
              .refusal,
          EditRefusal.invalidInput);
      // mismatched lengths
      expect(
          planSlide(
                  durations: [10, 10],
                  trimStarts: aTs(),
                  trimEnds: aTe(),
                  index: 1,
                  deltaSec: 1)
              .refusal,
          EditRefusal.invalidInput);
      // trimStart >= trimEnd
      expect(
          planSlide(
                  durations: aDur(),
                  trimStarts: [0, 6, 1],
                  trimEnds: aTe(),
                  index: 1,
                  deltaSec: 1)
              .refusal,
          EditRefusal.invalidInput);
      // trimEnd beyond source duration
      expect(
          planSlide(
                  durations: aDur(),
                  trimStarts: aTs(),
                  trimEnds: [4, 6, 11],
                  index: 1,
                  deltaSec: 1)
              .refusal,
          EditRefusal.invalidInput);
      // bad minClipSec
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: 1, deltaSec: 1, minClipSec: 0)
              .refusal,
          EditRefusal.invalidInput);
      expect(
          planSlide(
                  durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
                  index: 1, deltaSec: 1, minClipSec: double.nan)
              .refusal,
          EditRefusal.invalidInput);
    });

    test('4-clip timeline, slide index 2: non-adjacent clip 0 untouched', () {
      // eff [4,4,8,5], total 21. Slide clip 2 by +1 (self tail room binds).
      final r = planSlide(
          durations: [10, 10, 10, 10],
          trimStarts: [0, 2, 1, 3],
          trimEnds: [4, 6, 9, 8],
          index: 2,
          deltaSec: 1);
      expect(r.ok, isTrue);
      expect(r.appliedDelta, closeTo(1, _eps));
      expectList(r.trimStarts, [0, 2, 2, 4]);
      expectList(r.trimEnds, [4, 7, 10, 8]);
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(21, _eps));
    });

    test('inputs are NOT mutated', () {
      final dur = aDur(), ts = aTs(), te = aTe();
      final r = planSlide(
          durations: dur, trimStarts: ts, trimEnds: te, index: 1, deltaSec: 2);
      expect(r.ok, isTrue);
      expectList(dur, [10, 10, 10]);
      expectList(ts, [0, 2, 1]);
      expectList(te, [4, 6, 9]);
      // Result lists are fresh objects, not the inputs.
      expect(identical(r.trimStarts, ts), isFalse);
      expect(identical(r.trimEnds, te), isFalse);
    });
  });

  // ==========================================================
  // INSERT — new clip: duration 20, trim [3,7] (effective 4)
  // ==========================================================
  group('planInsert', () {
    InsertResult ins(double t,
            {double nd = 20, double nts = 3, double nte = 7}) =>
        planInsert(
            durations: aDur(),
            trimStarts: aTs(),
            trimEnds: aTe(),
            atTimeSec: t,
            newDuration: nd,
            newTrimStart: nts,
            newTrimEnd: nte);

    test('at t=0 inserts at the very start, no split', () {
      final r = ins(0);
      expect(r.ok, isTrue);
      expect(r.splitIndex, isNull);
      expect(r.insertedIndex, 0);
      expectList(r.durations, [20, 10, 10, 10]);
      expectList(r.trimStarts, [3, 0, 2, 1]);
      expectList(r.trimEnds, [7, 4, 6, 9]);
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(20, _eps));
    });

    test('at t=total appends at the end, no split', () {
      final r = ins(16);
      expect(r.ok, isTrue);
      expect(r.splitIndex, isNull);
      expect(r.insertedIndex, 3);
      expectList(r.durations, [10, 10, 10, 20]);
      expectList(r.trimStarts, [0, 2, 1, 3]);
      expectList(r.trimEnds, [4, 6, 9, 7]);
    });

    test('at an interior boundary (t=4 and t=8) inserts between, no split',
        () {
      final r4 = ins(4);
      expect(r4.ok, isTrue);
      expect(r4.splitIndex, isNull);
      expect(r4.insertedIndex, 1);
      expectList(r4.durations, [10, 20, 10, 10]);

      final r8 = ins(8);
      expect(r8.ok, isTrue);
      expect(r8.splitIndex, isNull);
      expect(r8.insertedIndex, 2);
      expectList(r8.durations, [10, 10, 20, 10]);
    });

    test('mid-clip split (t=10 inside clip 2): halves + indices + growth',
        () {
      final r = ins(10);
      expect(r.ok, isTrue);
      expect(r.splitIndex, 2);
      expect(r.insertedIndex, 3);
      expectList(r.durations, [10, 10, 10, 20, 10]);
      expectList(r.trimStarts, [0, 2, 1, 3, 3]);
      expectList(r.trimEnds, [4, 6, 3, 7, 9]);
      // Total grows by exactly the new clip's effective duration (4).
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(20, _eps));
      // The two halves re-join to the original window [1,9].
      expect(r.trimEnds[2] - r.trimStarts[2], closeTo(2, _eps));
      expect(r.trimEnds[4] - r.trimStarts[4], closeTo(6, _eps));
    });

    test('mid-clip split inside the FIRST clip (t=2)', () {
      final r = ins(2);
      expect(r.ok, isTrue);
      expect(r.splitIndex, 0);
      expect(r.insertedIndex, 1);
      expectList(r.durations, [10, 20, 10, 10, 10]);
      expectList(r.trimStarts, [0, 3, 2, 2, 1]);
      expectList(r.trimEnds, [2, 7, 4, 6, 9]);
    });

    test('split too close to the LEFT edge refused pieceTooShort', () {
      final r = ins(8.2); // offset 0.2 into clip 2
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.pieceTooShort);
    });

    test('split too close to the RIGHT edge refused pieceTooShort', () {
      final r = ins(15.8); // right piece would be 0.2
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.pieceTooShort);
    });

    test('split exactly at the floor (offset 0.3) succeeds', () {
      final r = ins(8.3);
      expect(r.ok, isTrue);
      expect(r.splitIndex, 2);
      expect(r.trimEnds[2] - r.trimStarts[2], closeTo(0.3, _eps));
    });

    test('position outside [0,total] refused positionOutOfRange', () {
      expect(ins(-1).refusal, EditRefusal.positionOutOfRange);
      expect(ins(17).refusal, EditRefusal.positionOutOfRange);
      expect(ins(16.5).refusal, EditRefusal.positionOutOfRange);
    });

    test('position within 1e-6 beyond an end counts as that boundary', () {
      final rEnd = ins(16 + 5e-7);
      expect(rEnd.ok, isTrue);
      expect(rEnd.insertedIndex, 3);
      expect(rEnd.splitIndex, isNull);
      final rStart = ins(-5e-7);
      expect(rStart.ok, isTrue);
      expect(rStart.insertedIndex, 0);
      expect(rStart.splitIndex, isNull);
    });

    test('invalid new-clip specs refused invalidInput', () {
      expect(ins(4, nts: 3, nte: 3.2).refusal, EditRefusal.invalidInput,
          reason: 'effective 0.2 < floor');
      expect(ins(4, nts: 5, nte: 5).refusal, EditRefusal.invalidInput,
          reason: 'start == end');
      expect(ins(4, nts: 3, nte: 21).refusal, EditRefusal.invalidInput,
          reason: 'end beyond duration');
      expect(ins(4, nts: -1, nte: 7).refusal, EditRefusal.invalidInput,
          reason: 'negative start');
      expect(ins(4, nd: 0, nts: 0, nte: 0).refusal,
          EditRefusal.invalidInput,
          reason: 'zero duration');
      expect(ins(4, nte: double.nan).refusal, EditRefusal.invalidInput,
          reason: 'NaN end');
    });

    test('NaN position and invalid timeline refused invalidInput', () {
      expect(ins(double.nan).refusal, EditRefusal.invalidInput);
      final r = planInsert(
          durations: [10, 10],
          trimStarts: aTs(),
          trimEnds: aTe(),
          atTimeSec: 0,
          newDuration: 20,
          newTrimStart: 3,
          newTrimEnd: 7);
      expect(r.refusal, EditRefusal.invalidInput);
    });

    test('new clip of exactly floor length (0.3) is accepted', () {
      final r = ins(4, nd: 5, nts: 1, nte: 1.3);
      expect(r.ok, isTrue);
      expect(r.insertedIndex, 1);
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(16.3, _eps));
    });

    test('insert into an EMPTY timeline at t=0 works', () {
      final r = planInsert(
          durations: const [],
          trimStarts: const [],
          trimEnds: const [],
          atTimeSec: 0,
          newDuration: 10,
          newTrimStart: 0,
          newTrimEnd: 5);
      expect(r.ok, isTrue);
      expect(r.insertedIndex, 0);
      expectList(r.durations, [10]);
    });

    test('inputs are NOT mutated (boundary and split paths)', () {
      final dur = aDur(), ts = aTs(), te = aTe();
      final rb = planInsert(
          durations: dur, trimStarts: ts, trimEnds: te,
          atTimeSec: 4, newDuration: 20, newTrimStart: 3, newTrimEnd: 7);
      final rs = planInsert(
          durations: dur, trimStarts: ts, trimEnds: te,
          atTimeSec: 10, newDuration: 20, newTrimStart: 3, newTrimEnd: 7);
      expect(rb.ok && rs.ok, isTrue);
      expectList(dur, [10, 10, 10]);
      expectList(ts, [0, 2, 1]);
      expectList(te, [4, 6, 9]);
      expect(identical(rb.durations, dur), isFalse);
      expect(identical(rs.trimStarts, ts), isFalse);
    });
  });

  // ==========================================================
  // PASTE
  // ==========================================================
  group('planPaste', () {
    test('paste clip 0 at a boundary: identical spec, copiedFrom set', () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 0, atTimeSec: 8);
      expect(r.ok, isTrue);
      expect(r.copiedFrom, 0);
      expect(r.splitIndex, isNull);
      expect(r.insertedIndex, 2);
      expectList(r.durations, [10, 10, 10, 10]);
      expectList(r.trimStarts, [0, 2, 0, 1]);
      expectList(r.trimEnds, [4, 6, 4, 9]);
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(20, _eps));
    });

    test('paste clip 2 at t=0 lands first with its own trims', () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 2, atTimeSec: 0);
      expect(r.ok, isTrue);
      expect(r.copiedFrom, 2);
      expect(r.insertedIndex, 0);
      expect(r.durations[0], closeTo(10, _eps));
      expect(r.trimStarts[0], closeTo(1, _eps));
      expect(r.trimEnds[0], closeTo(9, _eps));
    });

    test('paste mid-clip takes the split path', () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 1, atTimeSec: 10);
      expect(r.ok, isTrue);
      expect(r.copiedFrom, 1);
      expect(r.splitIndex, 2);
      expect(r.insertedIndex, 3);
      // Inserted piece is clip 1's exact spec.
      expect(r.durations[3], closeTo(10, _eps));
      expect(r.trimStarts[3], closeTo(2, _eps));
      expect(r.trimEnds[3], closeTo(6, _eps));
      // Halves of clip 2 surround it.
      expectList(r.trimStarts, [0, 2, 1, 2, 3]);
      expectList(r.trimEnds, [4, 6, 3, 6, 9]);
    });

    test('paste at the end appends a copy', () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 1, atTimeSec: 16);
      expect(r.ok, isTrue);
      expect(r.insertedIndex, 3);
      expect(r.splitIndex, isNull);
      expect(totalOf(r.trimStarts, r.trimEnds), closeTo(20, _eps));
    });

    test('bad copyIndex refused indexOutOfRange, copiedFrom echoes input', () {
      final rNeg = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: -1, atTimeSec: 0);
      expect(rNeg.ok, isFalse);
      expect(rNeg.refusal, EditRefusal.indexOutOfRange);
      expect(rNeg.copiedFrom, -1);
      final rBig = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 3, atTimeSec: 0);
      expect(rBig.refusal, EditRefusal.indexOutOfRange);
      expect(rBig.copiedFrom, 3);
      final rEmpty = planPaste(
          durations: const [], trimStarts: const [], trimEnds: const [],
          copyIndex: 0, atTimeSec: 0);
      expect(rEmpty.refusal, EditRefusal.indexOutOfRange);
    });

    test('insert refusal propagates with its reason (pieceTooShort)', () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 0, atTimeSec: 8.2);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.pieceTooShort);
      expect(r.copiedFrom, 0);
    });

    test('insert refusal propagates with its reason (positionOutOfRange)',
        () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 0, atTimeSec: 99);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.positionOutOfRange);
    });

    test('NaN position refused invalidInput', () {
      final r = planPaste(
          durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
          copyIndex: 0, atTimeSec: double.nan);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.invalidInput);
    });

    test('pasting a pre-existing sub-floor clip (eff 0.2) is refused', () {
      // A clip below the 0.3 floor can only exist as a pre-existing input
      // (cf. the range-delete 0.05 sliver precedent). Insert's new-clip rule
      // (>= minClipSec) refuses to duplicate it — documented edge behaviour.
      final r = planPaste(
          durations: [10, 10],
          trimStarts: [0, 0],
          trimEnds: [4, 0.2],
          copyIndex: 1,
          atTimeSec: 4);
      expect(r.ok, isFalse);
      expect(r.refusal, EditRefusal.invalidInput);
      expect(r.copiedFrom, 1);
    });

    test('inputs are NOT mutated', () {
      final dur = aDur(), ts = aTs(), te = aTe();
      final r = planPaste(
          durations: dur, trimStarts: ts, trimEnds: te,
          copyIndex: 1, atTimeSec: 10);
      expect(r.ok, isTrue);
      expectList(dur, [10, 10, 10]);
      expectList(ts, [0, 2, 1]);
      expectList(te, [4, 6, 9]);
    });
  });

  // ==========================================================
  // INVARIANT SWEEP — every successful result stays healthy
  // ==========================================================
  group('invariant sweep', () {
    test('all successful slides on base A keep every piece healthy', () {
      for (final d in [0.5, 1.0, 2.0, 3.9, -0.5, -1.0]) {
        final r = planSlide(
            durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
            index: 1, deltaSec: d);
        expect(r.ok, isTrue, reason: 'delta $d');
        expectHealthy(aDur(), r.trimStarts, r.trimEnds);
        expect(totalOf(r.trimStarts, r.trimEnds), closeTo(16, _eps));
      }
    });

    test('all successful inserts on base A keep every piece healthy', () {
      for (final t in [0.0, 2.0, 4.0, 8.3, 10.0, 12.0, 16.0]) {
        final r = planInsert(
            durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
            atTimeSec: t, newDuration: 20, newTrimStart: 3, newTrimEnd: 7);
        expect(r.ok, isTrue, reason: 't=$t');
        expectHealthy(r.durations, r.trimStarts, r.trimEnds);
        expect(totalOf(r.trimStarts, r.trimEnds), closeTo(20, _eps),
            reason: 't=$t growth');
      }
    });

    test('all successful pastes on base A keep every piece healthy', () {
      for (var c = 0; c < 3; c++) {
        for (final t in [0.0, 4.0, 10.0, 16.0]) {
          final r = planPaste(
              durations: aDur(), trimStarts: aTs(), trimEnds: aTe(),
              copyIndex: c, atTimeSec: t);
          expect(r.ok, isTrue, reason: 'copy $c at $t');
          expectHealthy(r.durations, r.trimStarts, r.trimEnds);
        }
      }
    });
  });
}
