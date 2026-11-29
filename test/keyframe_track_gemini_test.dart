// CHECK #12 — externally generated Keyframe Track (CapCut-timeline module 1).
// Tests written against MASTER-PROMPT-KEYFRAME-TRACK.txt contracts.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:tj_pro/video/keyframe_track.dart';

KeyframePoint pt(
  double t,
  double v, {
  KfEasing easing = KfEasing.linear,
  double x1 = 0.42,
  double y1 = 0.0,
  double x2 = 0.58,
  double y2 = 1.0,
}) =>
    KeyframePoint(
      timeSec: t,
      value: v,
      easingToNext: easing,
      bezierX1: x1,
      bezierY1: y1,
      bezierX2: x2,
      bezierY2: y2,
    );

List<double> timesOf(ClipKeyframeTrack t) =>
    t.points.map((p) => p.timeSec).toList();

void main() {
  group('addOrReplace', () {
    test('inserts keep points sorted by time', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX);
      expect(track.addOrReplace(pt(2.0, 20)), isTrue);
      expect(track.addOrReplace(pt(0.5, 5)), isTrue);
      expect(track.addOrReplace(pt(1.0, 10)), isTrue);
      expect(timesOf(track), [0.5, 1.0, 2.0]);
      expect(track.length, 3);
      expect(track.isEmpty, isFalse);
    });

    test('replaces a point within the 1e-4s epsilon (no length growth)', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10)]);
      expect(track.addOrReplace(pt(1.0 + 0.5e-4, 99)), isTrue);
      expect(track.length, 1);
      expect(track.points[0].value, 99);
    });

    test('just outside the epsilon inserts a new point', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10)]);
      expect(track.addOrReplace(pt(1.0 + 2e-4, 20)), isTrue);
      expect(track.length, 2);
      expect(timesOf(track), [1.0, 1.0 + 2e-4]);
    });

    test('rejects invalid points without mutating', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10)]);
      expect(track.addOrReplace(pt(double.nan, 5)), isFalse);
      expect(track.addOrReplace(pt(double.infinity, 5)), isFalse);
      expect(track.addOrReplace(pt(-0.5, 5)), isFalse);
      expect(track.addOrReplace(pt(2.0, double.nan)), isFalse);
      expect(track.addOrReplace(pt(2.0, double.infinity)), isFalse);
      expect(
        track.addOrReplace(
            pt(2.0, 5, easing: KfEasing.bezier, x1: double.nan)),
        isFalse,
      );
      expect(
        track.addOrReplace(
            pt(2.0, 5, easing: KfEasing.bezier, y2: double.infinity)),
        isFalse,
      );
      expect(track.length, 1);
      expect(track.points[0].value, 10);
    });

    test(
        'CHECK 8 lesson: an invalid point aimed at an existing time must NOT '
        'delete or alter the existing point', () {
      final track = ClipKeyframeTrack(KeyframeProperty.opacity, [pt(1.0, 5)]);
      // NaN value at exactly the existing time.
      expect(track.addOrReplace(pt(1.0, double.nan)), isFalse);
      expect(track.length, 1);
      expect(track.pointAt(1.0)?.value, 5);
      // Bezier point with NaN coord at the existing time.
      expect(
        track.addOrReplace(
            pt(1.0, 7, easing: KfEasing.bezier, x2: double.nan)),
        isFalse,
      );
      expect(track.length, 1);
      expect(track.pointAt(1.0)?.value, 5);
      // Infinite value at the existing time.
      expect(track.addOrReplace(pt(1.0, double.infinity)), isFalse);
      expect(track.length, 1);
      expect(track.pointAt(1.0)?.value, 5);
    });

    test('constructor sorts unsorted initial points and dedupes duplicates',
        () {
      final track = ClipKeyframeTrack(KeyframeProperty.scale, [
        pt(2.0, 20),
        pt(0.5, 5),
        pt(2.0, 22), // duplicate time: later point replaces earlier
        pt(1.0, 10),
        pt(7.0, double.nan), // invalid: skipped
      ]);
      expect(timesOf(track), [0.5, 1.0, 2.0]);
      expect(track.length, 3);
      expect(track.pointAt(2.0)?.value, 22);
      expect(track.property, KeyframeProperty.scale);
    });

    test('points view is unmodifiable', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(0.0, 0)]);
      expect(() => track.points.add(pt(1.0, 1)), throwsUnsupportedError);
    });
  });

  group('valueAt', () {
    test('empty track returns the fallback (default and custom)', () {
      final track = ClipKeyframeTrack(KeyframeProperty.volume);
      expect(track.valueAt(0.0), 0.0);
      expect(track.valueAt(3.0, fallback: 42.0), 42.0);
    });

    test('before first returns first value, after last returns last value',
        () {
      final track =
          ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10), pt(3.0, 30)]);
      expect(track.valueAt(0.0), 10);
      expect(track.valueAt(0.5), 10);
      expect(track.valueAt(-5.0), 10);
      expect(track.valueAt(99.0), 30);
    });

    test('exact time hits return the point values', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX,
          [pt(1.0, 10), pt(2.0, 20), pt(3.0, 30)]);
      expect(track.valueAt(1.0), 10);
      expect(track.valueAt(2.0), 20);
      expect(track.valueAt(3.0), 30);
    });

    test('linear midpoint interpolates', () {
      final track =
          ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10), pt(3.0, 30)]);
      expect(track.valueAt(2.0), 20);
      expect(track.valueAt(1.5), 15);
    });

    test('segment easing comes from the START point, not the end point', () {
      final eased = ClipKeyframeTrack(KeyframeProperty.posX, [
        pt(0.0, 0.0, easing: KfEasing.easeInQuad),
        pt(2.0, 100.0, easing: KfEasing.linear),
      ]);
      // u = 0.5, easeInQuad(0.5) = 0.25 -> 25. End-point easing would give 50.
      expect(eased.valueAt(1.0), 25.0);

      final linear = ClipKeyframeTrack(KeyframeProperty.posX, [
        pt(0.0, 0.0, easing: KfEasing.linear),
        pt(2.0, 100.0, easing: KfEasing.easeInQuad),
      ]);
      expect(linear.valueAt(1.0), 50.0);
    });

    test('NaN time returns the fallback', () {
      final track =
          ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10), pt(3.0, 30)]);
      expect(track.valueAt(double.nan), 0.0);
      expect(track.valueAt(double.nan, fallback: 7.0), 7.0);
    });

    test('single-point track returns that value everywhere', () {
      final track = ClipKeyframeTrack(KeyframeProperty.rotationDeg, [pt(2.0, 45)]);
      expect(track.valueAt(0.0), 45);
      expect(track.valueAt(2.0), 45);
      expect(track.valueAt(100.0), 45);
    });
  });

  group('applyEasing', () {
    test('every easing has exact endpoints f(0)==0 and f(1)==1', () {
      for (final e in KfEasing.values) {
        expect(applyEasing(e, 0.0), 0.0, reason: '$e at 0');
        expect(applyEasing(e, 1.0), 1.0, reason: '$e at 1');
      }
    });

    test('linear is the identity inside (0,1)', () {
      expect(applyEasing(KfEasing.linear, 0.37), 0.37);
    });

    test('quad/cubic exact midpoint values', () {
      expect(applyEasing(KfEasing.easeInQuad, 0.5), 0.25);
      expect(applyEasing(KfEasing.easeOutQuad, 0.5), 0.75);
      expect(applyEasing(KfEasing.easeInCubic, 0.5), 0.125);
      expect(applyEasing(KfEasing.easeOutCubic, 0.5), 0.875);
      expect(applyEasing(KfEasing.easeInOutQuad, 0.5), 0.5);
      expect(applyEasing(KfEasing.easeInOutCubic, 0.5), 0.5);
    });

    test('easeOutBounce stays within [0,1] across a fine sweep', () {
      expect(applyEasing(KfEasing.easeOutBounce, 1.0), 1.0);
      for (var i = 0; i <= 100; i++) {
        final u = i / 100;
        final v = applyEasing(KfEasing.easeOutBounce, u);
        expect(v >= -1e-12 && v <= 1.0 + 1e-12, isTrue,
            reason: 'easeOutBounce($u) = $v');
        final w = applyEasing(KfEasing.easeInOutBounce, u);
        expect(w >= -1e-12 && w <= 1.0 + 1e-12, isTrue,
            reason: 'easeInOutBounce($u) = $w');
      }
    });

    test('easeInOutBounce(0.5) == 0.5', () {
      expect(applyEasing(KfEasing.easeInOutBounce, 0.5), 0.5);
    });

    test('bezier default control points are symmetric: f(0.5) ~= 0.5', () {
      expect(applyEasing(KfEasing.bezier, 0.5), closeTo(0.5, 1e-6));
    });

    test('bezier (0,0,1,1) is the identity curve', () {
      for (final u in [0.25, 0.5, 0.75]) {
        expect(
          applyEasing(KfEasing.bezier, u,
              bezierX1: 0, bezierY1: 0, bezierX2: 1, bezierY2: 1),
          closeTo(u, 1e-4),
          reason: 'u=$u',
        );
      }
    });

    test('bezier CSS ease (0.25,0.1,0.25,1) at 0.5 ~= 0.8024', () {
      expect(
        applyEasing(KfEasing.bezier, 0.5,
            bezierX1: 0.25, bezierY1: 0.1, bezierX2: 0.25, bezierY2: 1.0),
        closeTo(0.8024, 2e-3),
      );
    });

    test('out-of-range bezier x inputs are clamped, result stays in [0,1]',
        () {
      final v = applyEasing(KfEasing.bezier, 0.5,
          bezierX1: -0.5, bezierY1: 0.0, bezierX2: 1.5, bezierY2: 1.0);
      expect(v, closeTo(0.5, 1e-3)); // clamped to the (0,0,1,1) identity curve
      for (var i = 0; i <= 20; i++) {
        final u = i / 20;
        final w = applyEasing(KfEasing.bezier, u,
            bezierX1: -2, bezierY1: 0.2, bezierX2: 3, bezierY2: 0.8);
        expect(w >= -1e-12 && w <= 1.0 + 1e-12, isTrue, reason: 'u=$u -> $w');
      }
    });

    test('non-finite u maps to 0; out-of-range u clamps to the endpoints',
        () {
      expect(applyEasing(KfEasing.linear, double.nan), 0.0);
      expect(applyEasing(KfEasing.linear, double.infinity), 0.0);
      expect(applyEasing(KfEasing.easeInCubic, double.nan), 0.0);
      expect(applyEasing(KfEasing.linear, -0.2), 0.0);
      expect(applyEasing(KfEasing.linear, 1.5), 1.0);
    });
  });

  group('JSON', () {
    test('non-bezier point round-trips and has NO b key', () {
      final p = pt(1.5, 42, easing: KfEasing.easeInCubic);
      final json = p.toJson();
      expect(json['t'], 1.5);
      expect(json['v'], 42.0);
      expect(json['e'], 'easeInCubic');
      expect(json.containsKey('b'), isFalse);
      final back = KeyframePoint.fromJson(json);
      expect(back, isNotNull);
      expect(back!.timeSec, 1.5);
      expect(back.value, 42.0);
      expect(back.easingToNext, KfEasing.easeInCubic);
    });

    test('bezier point round-trips with its b array', () {
      final p = pt(0.25, 7,
          easing: KfEasing.bezier, x1: 0.1, y1: 0.2, x2: 0.3, y2: 0.4);
      final json = p.toJson();
      expect(json['b'], [0.1, 0.2, 0.3, 0.4]);
      final back = KeyframePoint.fromJson(json)!;
      expect(back.easingToNext, KfEasing.bezier);
      expect(back.bezierX1, 0.1);
      expect(back.bezierY1, 0.2);
      expect(back.bezierX2, 0.3);
      expect(back.bezierY2, 0.4);
    });

    test('point fromJson accepts int t/v and defaults easing to linear', () {
      final back = KeyframePoint.fromJson({'t': 2, 'v': 10});
      expect(back, isNotNull);
      expect(back!.timeSec, 2.0);
      expect(back.value, 10.0);
      expect(back.easingToNext, KfEasing.linear);
    });

    test('point fromJson is fail-soft on malformed input', () {
      expect(KeyframePoint.fromJson(null), isNull);
      expect(KeyframePoint.fromJson('nope'), isNull);
      expect(KeyframePoint.fromJson(42), isNull);
      expect(KeyframePoint.fromJson({'v': 1}), isNull); // missing t
      expect(KeyframePoint.fromJson({'t': 1}), isNull); // missing v
      expect(KeyframePoint.fromJson({'t': 'x', 'v': 1}), isNull);
      expect(KeyframePoint.fromJson({'t': 1, 'v': 1, 'e': 'wobble'}), isNull);
      expect(KeyframePoint.fromJson({'t': 1, 'v': 1, 'e': 5}), isNull);
      expect(KeyframePoint.fromJson({'t': -1, 'v': 1}), isNull); // negative t
      expect(KeyframePoint.fromJson({'t': double.nan, 'v': 1}), isNull);
      expect(KeyframePoint.fromJson({'t': 1, 'v': double.infinity}), isNull);
      // bezier without a valid b array
      expect(KeyframePoint.fromJson({'t': 1, 'v': 1, 'e': 'bezier'}), isNull);
      expect(
          KeyframePoint.fromJson({
            't': 1,
            'v': 1,
            'e': 'bezier',
            'b': [0.1, 0.2, 0.3]
          }),
          isNull);
      expect(
          KeyframePoint.fromJson({
            't': 1,
            'v': 1,
            'e': 'bezier',
            'b': [0.1, 0.2, 0.3, double.nan]
          }),
          isNull);
    });

    test('track round-trip preserves times, values, easings, bezier coords',
        () {
      final track = ClipKeyframeTrack(KeyframeProperty.posY, [
        pt(0.0, 0.0, easing: KfEasing.easeOutBounce),
        pt(1.0, 50.0,
            easing: KfEasing.bezier, x1: 0.1, y1: 0.2, x2: 0.3, y2: 0.4),
        pt(2.5, 100.0, easing: KfEasing.easeInOutCubic),
      ]);
      final json = track.toJson();
      expect(json['property'], 'posY');
      // Round-trip through a real JSON string as well.
      final decoded = jsonDecode(jsonEncode(json));
      final back = ClipKeyframeTrack.fromJson(KeyframeProperty.posY, decoded);
      expect(back.length, 3);
      expect(timesOf(back), [0.0, 1.0, 2.5]);
      expect(back.points[0].easingToNext, KfEasing.easeOutBounce);
      expect(back.points[1].easingToNext, KfEasing.bezier);
      expect(back.points[1].bezierX1, 0.1);
      expect(back.points[1].bezierY2, 0.4);
      expect(back.points[2].value, 100.0);
      expect(back.points[2].easingToNext, KfEasing.easeInOutCubic);
    });

    test('track fromJson skips malformed entries but keeps valid ones', () {
      final back = ClipKeyframeTrack.fromJson(KeyframeProperty.posX, {
        'property': 'posX',
        'points': [
          {'t': 0, 'v': 1},
          'garbage',
          {'t': -3, 'v': 9}, // negative t: dropped
          {'t': 2, 'v': 5, 'e': 'easeInQuad'},
          {'v': 3}, // missing t: dropped
          null,
        ],
      });
      expect(back.length, 2);
      expect(timesOf(back), [0.0, 2.0]);
      expect(back.points[1].easingToNext, KfEasing.easeInQuad);
    });

    test('track fromJson on non-map / missing points yields an empty track',
        () {
      expect(ClipKeyframeTrack.fromJson(KeyframeProperty.posX, null).isEmpty,
          isTrue);
      expect(ClipKeyframeTrack.fromJson(KeyframeProperty.posX, 'x').isEmpty,
          isTrue);
      expect(
          ClipKeyframeTrack.fromJson(KeyframeProperty.posX, {'points': 'no'})
              .isEmpty,
          isTrue);
      expect(ClipKeyframeTrack.fromJson(KeyframeProperty.posX, {}).isEmpty,
          isTrue);
    });

    test(
        'track fromJson takes the property from the CALLER, ignoring the '
        'JSON property field', () {
      final src = ClipKeyframeTrack(KeyframeProperty.posX, [pt(0, 0), pt(1, 10)]);
      final json = src.toJson();
      expect(json['property'], 'posX');
      final restored = ClipKeyframeTrack.fromJson(KeyframeProperty.opacity, json);
      expect(restored.property, KeyframeProperty.opacity);
      expect(restored.length, 2);
    });
  });

  group('shifted', () {
    test('positive shift moves all points and preserves easing/bezier data',
        () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [
        pt(0.5, 1, easing: KfEasing.easeInQuad),
        pt(1.0, 2,
            easing: KfEasing.bezier, x1: 0.1, y1: 0.2, x2: 0.3, y2: 0.4),
        pt(3.0, 3),
      ]);
      final out = track.shifted(2.0);
      expect(timesOf(out), [2.5, 3.0, 5.0]);
      expect(out.points[0].easingToNext, KfEasing.easeInQuad);
      expect(out.points[1].easingToNext, KfEasing.bezier);
      expect(out.points[1].bezierX1, 0.1);
      expect(out.points[1].bezierY2, 0.4);
      expect(out.property, KeyframeProperty.posX);
    });

    test('negative shift drops points that would go below zero', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX,
          [pt(0.5, 1), pt(1.5, 2), pt(2.0, 3), pt(3.0, 4)]);
      final out = track.shifted(-1.5);
      expect(timesOf(out), [0.0, 0.5, 1.5]);
      expect(out.points.map((p) => p.value).toList(), [2, 3, 4]);
    });

    test('shifted does not mutate the original track', () {
      final track =
          ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 1), pt(2.0, 2)]);
      track.shifted(5.0);
      track.shifted(-0.5);
      expect(timesOf(track), [1.0, 2.0]);
    });

    test('non-finite shift yields an empty track', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 1)]);
      expect(track.shifted(double.nan).isEmpty, isTrue);
      expect(track.shifted(double.infinity).isEmpty, isTrue);
    });
  });

  group('sliced', () {
    test('keeps only [start, end) points, rebased by -start', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX,
          [pt(0, 0), pt(1, 10), pt(2, 20), pt(3, 30), pt(4, 40)]);
      final out = track.sliced(1.0, 3.0);
      expect(timesOf(out), [0.0, 1.0]); // start -> 0, end-exclusive drops t=3
      expect(out.points.map((p) => p.value).toList(), [10, 20]);
      expect(out.property, KeyframeProperty.posX);
    });

    test('invalid ranges yield an empty track', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 1)]);
      expect(track.sliced(3.0, 3.0).isEmpty, isTrue);
      expect(track.sliced(4.0, 2.0).isEmpty, isTrue);
      expect(track.sliced(double.nan, 5.0).isEmpty, isTrue);
      expect(track.sliced(0.0, double.infinity).isEmpty, isTrue);
    });

    test('sliced does not mutate the original track', () {
      final track =
          ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 1), pt(2.0, 2)]);
      track.sliced(1.0, 2.0);
      expect(timesOf(track), [1.0, 2.0]);
    });
  });

  group('removeAt / pointAt', () {
    test('pointAt hits within epsilon and misses outside it', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10)]);
      expect(track.pointAt(1.0)?.value, 10);
      expect(track.pointAt(1.0 + 0.5e-4)?.value, 10);
      expect(track.pointAt(1.0 + 2e-4), isNull);
      expect(track.pointAt(0.5), isNull);
      expect(track.pointAt(double.nan), isNull);
      expect(track.pointAt(-1.0), isNull);
    });

    test('removeAt removes within epsilon, reports misses honestly', () {
      final track =
          ClipKeyframeTrack(KeyframeProperty.posX, [pt(1.0, 10), pt(2.0, 20)]);
      expect(track.removeAt(1.0 + 0.5e-4), isTrue);
      expect(track.length, 1);
      expect(track.removeAt(1.0), isFalse); // already gone
      expect(track.removeAt(9.0), isFalse);
      expect(track.removeAt(double.nan), isFalse);
      expect(track.removeAt(-1.0), isFalse);
    });

    test('removeAt on an empty track returns false', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX);
      expect(track.removeAt(0.0), isFalse);
      expect(track.pointAt(0.0), isNull);
    });
  });

  group('scale sanity', () {
    double referenceValueAt(List<KeyframePoint> pts, double t) {
      if (t <= pts.first.timeSec) return pts.first.value;
      if (t >= pts.last.timeSec) return pts.last.value;
      for (var i = 0; i + 1 < pts.length; i++) {
        final a = pts[i];
        final b = pts[i + 1];
        if (t >= a.timeSec && t <= b.timeSec) {
          if (t == a.timeSec) return a.value;
          if (t == b.timeSec) return b.value;
          final u = (t - a.timeSec) / (b.timeSec - a.timeSec);
          return a.value + (b.value - a.value) * u;
        }
      }
      return pts.last.value;
    }

    test('1000-point linear track matches a brute-force reference', () {
      final track = ClipKeyframeTrack(KeyframeProperty.posX);
      for (var i = 0; i < 1000; i++) {
        expect(track.addOrReplace(pt(i * 0.1, i.toDouble())), isTrue);
      }
      expect(track.length, 1000);
      final pts = track.points;
      for (final t in [0.0, 0.05, 12.34, 50.0, 55.55, 99.9, 99.95, 500.0]) {
        expect(track.valueAt(t), closeTo(referenceValueAt(pts, t), 1e-9),
            reason: 't=$t');
      }
    });
  });
}
