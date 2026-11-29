import 'dart:math' as math;

const double _kTimeEps = 1e-4;

/// Animatable clip properties supported by [ClipKeyframeTrack].
enum KeyframeProperty { posX, posY, scale, rotationDeg, opacity, volume }

/// Easing curves applied to the segment starting at a [KeyframePoint].
enum KfEasing {
  linear,
  easeInQuad,
  easeOutQuad,
  easeInOutQuad,
  easeInCubic,
  easeOutCubic,
  easeInOutCubic,
  easeOutBounce,
  easeInOutBounce,
  bezier,
}

/// A single keyframe at a clip-local timestamp with an outgoing easing curve.
class KeyframePoint {
  /// Creates a keyframe at [timeSec] with [value] and optional [easingToNext].
  const KeyframePoint({
    required this.timeSec,
    required this.value,
    this.easingToNext = KfEasing.linear,
    this.bezierX1 = 0.42,
    this.bezierY1 = 0.0,
    this.bezierX2 = 0.58,
    this.bezierY2 = 1.0,
  });

  final double timeSec;
  final double value;
  final KfEasing easingToNext;
  final double bezierX1;
  final double bezierY1;
  final double bezierX2;
  final double bezierY2;

  /// Serializes this keyframe to JSON, including `"b"` only for [KfEasing.bezier].
  Map<String, Object?> toJson() {
    final Map<String, Object?> map = <String, Object?>{
      't': timeSec,
      'v': value,
      'e': easingToNext.name,
    };
    if (easingToNext == KfEasing.bezier) {
      map['b'] = <double>[bezierX1, bezierY1, bezierX2, bezierY2];
    }
    return map;
  }

  /// Parses a [KeyframePoint] from JSON, returning `null` on malformed input.
  static KeyframePoint? fromJson(Object? json) {
    if (json is! Map) return null;

    final Object? rawT = json['t'];
    final Object? rawV = json['v'];
    final Object? rawE = json['e'];
    if (rawT is! num || rawV is! num) return null;

    final double t = rawT.toDouble();
    final double v = rawV.toDouble();
    if (!t.isFinite || t < 0.0 || !v.isFinite) return null;

    KfEasing easing = KfEasing.linear;
    if (rawE != null) {
      if (rawE is! String) return null;
      final KfEasing? parsed = _easingByName(rawE);
      if (parsed == null) return null;
      easing = parsed;
    }

    double x1 = 0.42;
    double y1 = 0.0;
    double x2 = 0.58;
    double y2 = 1.0;

    if (easing == KfEasing.bezier) {
      final Object? rawB = json['b'];
      if (rawB is! List || rawB.length != 4) return null;
      final Object? bx1 = rawB[0];
      final Object? by1 = rawB[1];
      final Object? bx2 = rawB[2];
      final Object? by2 = rawB[3];
      if (bx1 is! num || by1 is! num || bx2 is! num || by2 is! num) {
        return null;
      }
      x1 = bx1.toDouble();
      y1 = by1.toDouble();
      x2 = bx2.toDouble();
      y2 = by2.toDouble();
      if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
        return null;
      }
    }

    return KeyframePoint(
      timeSec: t,
      value: v,
      easingToNext: easing,
      bezierX1: x1,
      bezierY1: y1,
      bezierX2: x2,
      bezierY2: y2,
    );
  }
}

/// Ordered, unique-time collection of [KeyframePoint]s for one [KeyframeProperty].
class ClipKeyframeTrack {
  /// Creates a track for [property], inserting any valid points from [initial].
  ClipKeyframeTrack(this.property, [Iterable<KeyframePoint>? initial]) {
    if (initial != null) {
      for (final KeyframePoint pt in initial) {
        addOrReplace(pt);
      }
    }
  }

  final KeyframeProperty property;
  final List<KeyframePoint> _points = <KeyframePoint>[];

  /// Unmodifiable view of the track's points, always sorted by `timeSec`.
  List<KeyframePoint> get points => List<KeyframePoint>.unmodifiable(_points);

  /// Whether this track contains no keyframes.
  bool get isEmpty => _points.isEmpty;

  /// Number of keyframes in this track.
  int get length => _points.length;

  /// Adds [point] or replaces an existing point within `1e-4` s.
  /// Returns `false` without mutating if [point] has invalid or non-finite values.
  bool addOrReplace(KeyframePoint point) {
    if (!point.timeSec.isFinite ||
        point.timeSec < 0.0 ||
        !point.value.isFinite) {
      return false;
    }
    if (point.easingToNext == KfEasing.bezier &&
        (!point.bezierX1.isFinite ||
            !point.bezierY1.isFinite ||
            !point.bezierX2.isFinite ||
            !point.bezierY2.isFinite)) {
      return false;
    }

    final int existing = _findIndexAt(point.timeSec);
    if (existing >= 0) {
      _points[existing] = point;
      return true;
    }

    final int insertAt = _lowerBound(point.timeSec);
    _points.insert(insertAt, point);
    return true;
  }

  /// Removes the keyframe within `1e-4` s of [timeSec]. Returns `true` if removed.
  bool removeAt(double timeSec) {
    if (!timeSec.isFinite || timeSec < 0.0) return false;
    final int idx = _findIndexAt(timeSec);
    if (idx < 0) return false;
    _points.removeAt(idx);
    return true;
  }

  /// Returns the keyframe within `1e-4` s of [timeSec], or `null` if none exists.
  KeyframePoint? pointAt(double timeSec) {
    if (!timeSec.isFinite || timeSec < 0.0) return null;
    final int idx = _findIndexAt(timeSec);
    return idx >= 0 ? _points[idx] : null;
  }

  /// Evaluates the animated property value at [timeSec] without allocating.
  double valueAt(double timeSec, {double fallback = 0.0}) {
    final int n = _points.length;
    if (n == 0) return fallback;
    if (!timeSec.isFinite) return fallback;

    final KeyframePoint first = _points[0];
    if (timeSec <= first.timeSec) return first.value;

    final KeyframePoint last = _points[n - 1];
    if (timeSec >= last.timeSec) return last.value;

    // Binary search for the largest index lo with _points[lo].timeSec <= timeSec.
    int lo = 0;
    int hi = n - 1;
    while (lo + 1 < hi) {
      final int mid = (lo + hi) >> 1;
      final double mt = _points[mid].timeSec;
      if (mt == timeSec) return _points[mid].value;
      if (mt < timeSec) {
        lo = mid;
      } else {
        hi = mid;
      }
    }

    final KeyframePoint a = _points[lo];
    final KeyframePoint b = _points[hi];
    if (timeSec == a.timeSec) return a.value;
    if (timeSec == b.timeSec) return b.value;

    final double span = b.timeSec - a.timeSec;
    if (span <= 0.0) return a.value;

    final double u = (timeSec - a.timeSec) / span;
    final double eased = applyEasing(
      a.easingToNext,
      u,
      bezierX1: a.bezierX1,
      bezierY1: a.bezierY1,
      bezierX2: a.bezierX2,
      bezierY2: a.bezierY2,
    );
    return a.value + (b.value - a.value) * eased;
  }

  /// Returns a new track with all points shifted by [deltaSec], dropping points < 0.
  ClipKeyframeTrack shifted(double deltaSec) {
    final ClipKeyframeTrack out = ClipKeyframeTrack(property);
    if (!deltaSec.isFinite) return out;

    for (int i = 0; i < _points.length; i++) {
      final KeyframePoint p = _points[i];
      final double newTime = p.timeSec + deltaSec;
      if (newTime < 0.0) continue;
      out.addOrReplace(
        KeyframePoint(
          timeSec: newTime == 0.0 ? 0.0 : newTime,
          value: p.value,
          easingToNext: p.easingToNext,
          bezierX1: p.bezierX1,
          bezierY1: p.bezierY1,
          bezierX2: p.bezierX2,
          bezierY2: p.bezierY2,
        ),
      );
    }
    return out;
  }

  /// Returns a new track with points in `[startSec, endSec)` rebased by `-startSec`.
  ClipKeyframeTrack sliced(double startSec, double endSec) {
    final ClipKeyframeTrack out = ClipKeyframeTrack(property);
    if (!startSec.isFinite || !endSec.isFinite || endSec <= startSec) {
      return out;
    }

    for (int i = 0; i < _points.length; i++) {
      final KeyframePoint p = _points[i];
      if (p.timeSec < startSec || p.timeSec >= endSec) continue;
      final double rebased = p.timeSec - startSec;
      out.addOrReplace(
        KeyframePoint(
          timeSec: rebased <= 0.0 ? 0.0 : rebased,
          value: p.value,
          easingToNext: p.easingToNext,
          bezierX1: p.bezierX1,
          bezierY1: p.bezierY1,
          bezierX2: p.bezierX2,
          bezierY2: p.bezierY2,
        ),
      );
    }
    return out;
  }

  /// Serializes this track to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
        'property': property.name,
        'points': _points.map((KeyframePoint p) => p.toJson()).toList(),
      };

  /// Parses a [ClipKeyframeTrack] from JSON, skipping malformed entries and never throwing.
  static ClipKeyframeTrack fromJson(KeyframeProperty property, Object? json) {
    final ClipKeyframeTrack track = ClipKeyframeTrack(property);
    if (json is! Map) return track;

    final Object? rawPoints = json['points'];
    if (rawPoints is! List) return track;

    for (final Object? entry in rawPoints) {
      final KeyframePoint? point = KeyframePoint.fromJson(entry);
      if (point != null) {
        track.addOrReplace(point);
      }
    }
    return track;
  }

  int _lowerBound(double timeSec) {
    int lo = 0;
    int hi = _points.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (_points[mid].timeSec < timeSec) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  int _findIndexAt(double timeSec) {
    final int n = _points.length;
    if (n == 0) return -1;
    final int idx = _lowerBound(timeSec);
    if (idx < n && (_points[idx].timeSec - timeSec).abs() <= _kTimeEps) {
      return idx;
    }
    if (idx > 0 && (_points[idx - 1].timeSec - timeSec).abs() <= _kTimeEps) {
      return idx - 1;
    }
    return -1;
  }
}

/// Maps normalized progress [u] in `[0, 1]` through [easing] with exact endpoints.
double applyEasing(
  KfEasing easing,
  double u, {
  double bezierX1 = 0.42,
  double bezierY1 = 0.0,
  double bezierX2 = 0.58,
  double bezierY2 = 1.0,
}) {
  if (!u.isFinite || u <= 0.0) return 0.0;
  if (u >= 1.0) return 1.0;

  switch (easing) {
    case KfEasing.linear:
      return u;
    case KfEasing.easeInQuad:
      return u * u;
    case KfEasing.easeOutQuad:
      final double inv = 1.0 - u;
      return 1.0 - inv * inv;
    case KfEasing.easeInOutQuad:
      if (u < 0.5) return 2.0 * u * u;
      final double inv = -2.0 * u + 2.0;
      return 1.0 - (inv * inv) / 2.0;
    case KfEasing.easeInCubic:
      return u * u * u;
    case KfEasing.easeOutCubic:
      final double inv = 1.0 - u;
      return 1.0 - inv * inv * inv;
    case KfEasing.easeInOutCubic:
      if (u < 0.5) return 4.0 * u * u * u;
      final double inv = -2.0 * u + 2.0;
      return 1.0 - (inv * inv * inv) / 2.0;
    case KfEasing.easeOutBounce:
      return _easeOutBounce(u);
    case KfEasing.easeInOutBounce:
      if (u < 0.5) {
        return (1.0 - _easeOutBounce(1.0 - 2.0 * u)) / 2.0;
      }
      return (1.0 + _easeOutBounce(2.0 * u - 1.0)) / 2.0;
    case KfEasing.bezier:
      return _solveCubicBezier(u, bezierX1, bezierY1, bezierX2, bezierY2);
  }
}

double _easeOutBounce(double x) {
  const double n1 = 7.5625;
  const double d1 = 2.75;
  if (x < 1.0 / d1) {
    return n1 * x * x;
  } else if (x < 2.0 / d1) {
    final double t = x - 1.5 / d1;
    return n1 * t * t + 0.75;
  } else if (x < 2.5 / d1) {
    final double t = x - 2.25 / d1;
    return n1 * t * t + 0.9375;
  } else {
    final double t = x - 2.625 / d1;
    return n1 * t * t + 0.984375;
  }
}

double _cubicCoord(double t, double p1, double p2) {
  final double inv = 1.0 - t;
  return 3.0 * inv * inv * t * p1 + 3.0 * inv * t * t * p2 + t * t * t;
}

double _cubicDeriv(double t, double p1, double p2) {
  final double inv = 1.0 - t;
  return 3.0 * inv * inv * p1 +
      6.0 * inv * t * (p2 - p1) +
      3.0 * t * t * (1.0 - p2);
}

double _solveCubicBezier(
  double u,
  double x1,
  double y1,
  double x2,
  double y2,
) {
  if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) {
    return u;
  }
  final double cx1 = math.min(1.0, math.max(0.0, x1));
  final double cx2 = math.min(1.0, math.max(0.0, x2));

  // Newton-Raphson iterations for x(t) = u.
  double t = u;
  for (int i = 0; i < 8; i++) {
    final double err = _cubicCoord(t, cx1, cx2) - u;
    if (err.abs() < 1e-7) {
      return _cubicCoord(t, y1, y2);
    }
    final double d = _cubicDeriv(t, cx1, cx2);
    if (d.abs() < 1e-6) break;
    final double next = t - err / d;
    if (next < 0.0 || next > 1.0) break;
    t = next;
  }

  // Bisection fallback for guaranteed convergence on [0, 1].
  double lo = 0.0;
  double hi = 1.0;
  t = u;
  for (int i = 0; i < 24; i++) {
    final double x = _cubicCoord(t, cx1, cx2);
    final double err = x - u;
    if (err.abs() < 1e-7) break;
    if (err < 0.0) {
      lo = t;
    } else {
      hi = t;
    }
    t = 0.5 * (lo + hi);
  }

  return _cubicCoord(t, y1, y2);
}

KfEasing? _easingByName(String name) {
  for (final KfEasing value in KfEasing.values) {
    if (value.name == name) return value;
  }
  return null;
}
