import 'dart:math' as math;

const double _kBoundaryEps = 1e-6;

/// Reason an edit operation was refused without modifying the timeline.
enum EditRefusal {
  indexOutOfRange,
  invalidInput,
  edgeClip,
  insufficientSource,
  neighbourTooShort,
  pieceTooShort,
  zeroDelta,
  positionOutOfRange,
}

/// Result of [planSlide], carrying new trim lists on success or a refusal.
class SlideResult {
  const SlideResult({
    required this.ok,
    this.refusal,
    required this.trimStarts,
    required this.trimEnds,
    required this.appliedDelta,
  });

  factory SlideResult.refused(EditRefusal reason) => SlideResult(
        ok: false,
        refusal: reason,
        trimStarts: const <double>[],
        trimEnds: const <double>[],
        appliedDelta: 0.0,
      );

  final bool ok;
  final EditRefusal? refusal;
  final List<double> trimStarts;
  final List<double> trimEnds;
  final double appliedDelta;
}

/// Result of [planInsert], carrying new clip lists and insertion metadata.
class InsertResult {
  const InsertResult({
    required this.ok,
    this.refusal,
    required this.durations,
    required this.trimStarts,
    required this.trimEnds,
    required this.insertedIndex,
    this.splitIndex,
  });

  factory InsertResult.refused(EditRefusal reason) => InsertResult(
        ok: false,
        refusal: reason,
        durations: const <double>[],
        trimStarts: const <double>[],
        trimEnds: const <double>[],
        insertedIndex: -1,
        splitIndex: null,
      );

  final bool ok;
  final EditRefusal? refusal;
  final List<double> durations;
  final List<double> trimStarts;
  final List<double> trimEnds;
  final int insertedIndex;
  final int? splitIndex;
}

/// Result of [planPaste], matching [InsertResult] plus the copied clip index.
class PasteResult {
  const PasteResult({
    required this.ok,
    this.refusal,
    required this.durations,
    required this.trimStarts,
    required this.trimEnds,
    required this.insertedIndex,
    this.splitIndex,
    required this.copiedFrom,
  });

  factory PasteResult.refused(EditRefusal reason, int copyIndex) => PasteResult(
        ok: false,
        refusal: reason,
        durations: const <double>[],
        trimStarts: const <double>[],
        trimEnds: const <double>[],
        insertedIndex: -1,
        splitIndex: null,
        copiedFrom: copyIndex,
      );

  final bool ok;
  final EditRefusal? refusal;
  final List<double> durations;
  final List<double> trimStarts;
  final List<double> trimEnds;
  final int insertedIndex;
  final int? splitIndex;
  final int copiedFrom;
}

bool _isValidTimeline(
  List<double> durations,
  List<double> trimStarts,
  List<double> trimEnds,
) {
  final int n = durations.length;
  if (trimStarts.length != n || trimEnds.length != n) return false;
  for (int i = 0; i < n; i++) {
    final double d = durations[i];
    final double s = trimStarts[i];
    final double e = trimEnds[i];
    if (!d.isFinite || !s.isFinite || !e.isFinite) return false;
    if (d <= 0.0 || s < 0.0 || s >= e || e > d) return false;
  }
  return true;
}

/// Returns the effective timeline duration (`trimEnds[i] - trimStarts[i]`)
/// for each clip, safely returning `0.0` for any non-finite or inverted pair.
List<double> effectiveDurations(
  List<double> trimStarts,
  List<double> trimEnds,
) {
  final int n = math.min(trimStarts.length, trimEnds.length);
  final List<double> out = List<double>.filled(n, 0.0);
  for (int i = 0; i < n; i++) {
    final double s = trimStarts[i];
    final double e = trimEnds[i];
    if (s.isFinite && e.isFinite && e > s) {
      out[i] = e - s;
    }
  }
  return out;
}

/// Returns the timeline start position in seconds of clip [index] by summing
/// the effective durations of all preceding clips.
double startOf(
  List<double> trimStarts,
  List<double> trimEnds,
  int index,
) {
  if (index <= 0) return 0.0;
  final int limit = math.min(index, math.min(trimStarts.length, trimEnds.length));
  double sum = 0.0;
  for (int i = 0; i < limit; i++) {
    final double s = trimStarts[i];
    final double e = trimEnds[i];
    if (s.isFinite && e.isFinite && e > s) {
      sum += e - s;
    }
  }
  return sum;
}

/// Plans a classic NLE slide of clip [index] by [deltaSec] without changing
/// total timeline length, clamping the move to available media and [minClipSec].
SlideResult planSlide({
  required List<double> durations,
  required List<double> trimStarts,
  required List<double> trimEnds,
  required int index,
  required double deltaSec,
  double minClipSec = 0.3,
}) {
  if (!minClipSec.isFinite ||
      minClipSec <= 0.0 ||
      !deltaSec.isFinite ||
      !_isValidTimeline(durations, trimStarts, trimEnds)) {
    return SlideResult.refused(EditRefusal.invalidInput);
  }

  final int n = durations.length;
  if (index < 0 || index >= n) {
    return SlideResult.refused(EditRefusal.indexOutOfRange);
  }
  if (index == 0 || index == n - 1) {
    return SlideResult.refused(EditRefusal.edgeClip);
  }
  if (deltaSec == 0.0) {
    return SlideResult.refused(EditRefusal.zeroDelta);
  }

  final int prev = index - 1;
  final int next = index + 1;

  // Feasible [minD, maxD] satisfying source bounds and minClipSec for all 3 clips.
  final double minD = math.max(
    -trimStarts[index],
    math.max(
      (trimStarts[prev] + minClipSec) - trimEnds[prev],
      -trimStarts[next],
    ),
  );
  final double maxD = math.min(
    durations[index] - trimEnds[index],
    math.min(
      durations[prev] - trimEnds[prev],
      (trimEnds[next] - minClipSec) - trimStarts[next],
    ),
  );

  final double applied;
  if (deltaSec > 0.0) {
    if (maxD <= 0.0) {
      return SlideResult.refused(EditRefusal.zeroDelta);
    }
    applied = math.min(deltaSec, maxD);
  } else {
    if (minD >= 0.0) {
      return SlideResult.refused(EditRefusal.zeroDelta);
    }
    applied = math.max(deltaSec, minD);
  }

  if (applied == 0.0) {
    return SlideResult.refused(EditRefusal.zeroDelta);
  }

  final List<double> newStarts = List<double>.of(trimStarts);
  final List<double> newEnds = List<double>.of(trimEnds);

  newStarts[index] += applied;
  newEnds[index] += applied;
  newEnds[prev] += applied;
  newStarts[next] += applied;

  return SlideResult(
    ok: true,
    trimStarts: newStarts,
    trimEnds: newEnds,
    appliedDelta: applied,
  );
}

/// Plans inserting a new clip at [atTimeSec], either between clips on a
/// boundary or by splitting the clip containing [atTimeSec] into two pieces.
InsertResult planInsert({
  required List<double> durations,
  required List<double> trimStarts,
  required List<double> trimEnds,
  required double atTimeSec,
  required double newDuration,
  required double newTrimStart,
  required double newTrimEnd,
  double minClipSec = 0.3,
}) {
  if (!minClipSec.isFinite ||
      minClipSec <= 0.0 ||
      !atTimeSec.isFinite ||
      !newDuration.isFinite ||
      !newTrimStart.isFinite ||
      !newTrimEnd.isFinite ||
      !_isValidTimeline(durations, trimStarts, trimEnds)) {
    return InsertResult.refused(EditRefusal.invalidInput);
  }

  if (newDuration <= 0.0 ||
      newTrimStart < 0.0 ||
      newTrimStart >= newTrimEnd ||
      newTrimEnd > newDuration ||
      (newTrimEnd - newTrimStart) < minClipSec) {
    return InsertResult.refused(EditRefusal.invalidInput);
  }

  final int n = durations.length;
  final List<double> boundaries = List<double>.filled(n + 1, 0.0);
  for (int i = 0; i < n; i++) {
    boundaries[i + 1] = boundaries[i] + (trimEnds[i] - trimStarts[i]);
  }
  final double total = boundaries[n];

  if (atTimeSec < -_kBoundaryEps || atTimeSec > total + _kBoundaryEps) {
    return InsertResult.refused(EditRefusal.positionOutOfRange);
  }

  // Check if atTimeSec lands on an existing clip boundary (within 1e-6).
  for (int i = 0; i <= n; i++) {
    if ((atTimeSec - boundaries[i]).abs() <= _kBoundaryEps) {
      final List<double> outDurations = List<double>.of(durations)
        ..insert(i, newDuration);
      final List<double> outStarts = List<double>.of(trimStarts)
        ..insert(i, newTrimStart);
      final List<double> outEnds = List<double>.of(trimEnds)
        ..insert(i, newTrimEnd);

      return InsertResult(
        ok: true,
        durations: outDurations,
        trimStarts: outStarts,
        trimEnds: outEnds,
        insertedIndex: i,
        splitIndex: null,
      );
    }
  }

  // Otherwise atTimeSec falls strictly inside some clip k.
  int k = 0;
  for (int i = 0; i < n; i++) {
    if (atTimeSec > boundaries[i] && atTimeSec < boundaries[i + 1]) {
      k = i;
      break;
    }
  }

  final double offset = atTimeSec - boundaries[k];
  final double clipLen = trimEnds[k] - trimStarts[k];
  final double rightLen = clipLen - offset;

  if (offset < minClipSec || rightLen < minClipSec) {
    return InsertResult.refused(EditRefusal.pieceTooShort);
  }

  final double splitSourceTime = trimStarts[k] + offset;

  final List<double> outDurations = <double>[
    ...durations.sublist(0, k),
    durations[k],
    newDuration,
    durations[k],
    ...durations.sublist(k + 1),
  ];
  final List<double> outStarts = <double>[
    ...trimStarts.sublist(0, k),
    trimStarts[k],
    newTrimStart,
    splitSourceTime,
    ...trimStarts.sublist(k + 1),
  ];
  final List<double> outEnds = <double>[
    ...trimEnds.sublist(0, k),
    splitSourceTime,
    newTrimEnd,
    trimEnds[k],
    ...trimEnds.sublist(k + 1),
  ];

  return InsertResult(
    ok: true,
    durations: outDurations,
    trimStarts: outStarts,
    trimEnds: outEnds,
    insertedIndex: k + 1,
    splitIndex: k,
  );
}

/// Plans duplicating clip [copyIndex] and inserting the independent copy at
/// [atTimeSec] using [planInsert] semantics.
PasteResult planPaste({
  required List<double> durations,
  required List<double> trimStarts,
  required List<double> trimEnds,
  required int copyIndex,
  required double atTimeSec,
  double minClipSec = 0.3,
}) {
  if (!minClipSec.isFinite ||
      minClipSec <= 0.0 ||
      !atTimeSec.isFinite ||
      !_isValidTimeline(durations, trimStarts, trimEnds)) {
    return PasteResult.refused(EditRefusal.invalidInput, copyIndex);
  }

  if (copyIndex < 0 || copyIndex >= durations.length) {
    return PasteResult.refused(EditRefusal.indexOutOfRange, copyIndex);
  }

  final InsertResult inserted = planInsert(
    durations: durations,
    trimStarts: trimStarts,
    trimEnds: trimEnds,
    atTimeSec: atTimeSec,
    newDuration: durations[copyIndex],
    newTrimStart: trimStarts[copyIndex],
    newTrimEnd: trimEnds[copyIndex],
    minClipSec: minClipSec,
  );

  if (!inserted.ok) {
    return PasteResult.refused(
      inserted.refusal ?? EditRefusal.invalidInput,
      copyIndex,
    );
  }

  return PasteResult(
    ok: true,
    durations: inserted.durations,
    trimStarts: inserted.trimStarts,
    trimEnds: inserted.trimEnds,
    insertedIndex: inserted.insertedIndex,
    splitIndex: inserted.splitIndex,
    copiedFrom: copyIndex,
  );
}
