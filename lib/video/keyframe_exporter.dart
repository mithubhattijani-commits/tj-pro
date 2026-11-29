// File: lib/video/keyframe_exporter.dart
//
// CHECKED v1.30.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (major — one real bug + one model-integration fix).
// - BUG FIXED (verified on ffmpeg 8.1.2): the opacity expression was
//   built with the lowercase time variable `t` inside a `geq` filter.
//   geq's time variable is UPPERCASE `T` — with `t` ffmpeg fails with
//   "Undefined constant". The full filtergraph was tested end to end:
//   FAILS with `t`, PASSES with `T` (640x360 output verified).
//   [_buildPiecewiseExpr] now takes a [timeVar] parameter; scale /
//   rotation / overlay use `t`, the geq alpha channel uses `T`.
// - INTEGRATION FIXED: the app already has a keyframe model —
//   [ClipKeyframeTrack]/[KeyframePoint]/[KeyframeProperty] in
//   keyframe_track.dart (+ clip_keyframes.dart), with JSON save/load,
//   undo snapshots and preview evaluation ([clipKeyframePoseAt]).
//   This file no longer invents a parallel model as the primary API:
//   [buildFfmpegFilterChainFromTracks] consumes the REAL tracks.
//   The standalone [ClipKeyframe]/[evaluateAt] helpers are kept (no
//   name collision — no existing class is called ClipKeyframe) for
//   tests and for callers that build keyframes ad hoc.
// - Easing mapping: linear/quad/cubic map to ffmpeg eval expressions;
//   bounce/bezier have no ffmpeg equivalent and fall back to linear
//   (documented at [_ffmpegEasingExpr]).
// - Position mapping (documented assumption — verify against the
//   preview in Build 2): the existing model stores posX/posY as the
//   TOP-LEFT fraction of the base size, so the overlay offset from
//   centre is `frac*W - (W-w)/2` (and same for Y with H/h).
// - Not yet wired into editor_export_controller.dart — Build 2 wiring.
import 'dart:math' as math;

import 'keyframe_track.dart';

enum KeyframeEasing { linear, easeIn, easeOut, easeInOut }

class ClipKeyframe {
  /// Time offset in seconds from the start of the clip.
  final double timeSec;

  /// Normalized X/Y offset (-1.0 to 1.0, where 0.0 is centered).
  final double posX;
  final double posY;

  /// Scale multiplier (1.0 = 100%).
  final double scale;

  /// Rotation in degrees.
  final double rotationDeg;

  /// Opacity (0.0 to 1.0).
  final double opacity;

  final KeyframeEasing easing;

  const ClipKeyframe({
    required this.timeSec,
    this.posX = 0.0,
    this.posY = 0.0,
    this.scale = 1.0,
    this.rotationDeg = 0.0,
    this.opacity = 1.0,
    this.easing = KeyframeEasing.easeInOut,
  });

  ClipKeyframe copyWith({
    double? timeSec,
    double? posX,
    double? posY,
    double? scale,
    double? rotationDeg,
    double? opacity,
    KeyframeEasing? easing,
  }) {
    return ClipKeyframe(
      timeSec: timeSec ?? this.timeSec,
      posX: posX ?? this.posX,
      posY: posY ?? this.posY,
      scale: scale ?? this.scale,
      rotationDeg: rotationDeg ?? this.rotationDeg,
      opacity: opacity ?? this.opacity,
      easing: easing ?? this.easing,
    );
  }
}

class EvaluatedTransform {
  final double posX;
  final double posY;
  final double scale;
  final double rotationDeg;
  final double opacity;

  const EvaluatedTransform({
    required this.posX,
    required this.posY,
    required this.scale,
    required this.rotationDeg,
    required this.opacity,
  });
}

class KeyframeExporter {
  /// Evaluates the interpolated transform at exact timestamp [tSec].
  static EvaluatedTransform evaluateAt(
    List<ClipKeyframe> keyframes,
    double tSec,
  ) {
    if (keyframes.isEmpty) {
      return const EvaluatedTransform(
        posX: 0.0,
        posY: 0.0,
        scale: 1.0,
        rotationDeg: 0.0,
        opacity: 1.0,
      );
    }

    final List<ClipKeyframe> sorted = List<ClipKeyframe>.of(keyframes)
      ..sort((ClipKeyframe a, ClipKeyframe b) => a.timeSec.compareTo(b.timeSec));

    if (tSec <= sorted.first.timeSec) {
      final ClipKeyframe k = sorted.first;
      return EvaluatedTransform(
        posX: k.posX,
        posY: k.posY,
        scale: k.scale,
        rotationDeg: k.rotationDeg,
        opacity: k.opacity,
      );
    }

    if (tSec >= sorted.last.timeSec) {
      final ClipKeyframe k = sorted.last;
      return EvaluatedTransform(
        posX: k.posX,
        posY: k.posY,
        scale: k.scale,
        rotationDeg: k.rotationDeg,
        opacity: k.opacity,
      );
    }

    for (int i = 0; i < sorted.length - 1; i++) {
      final ClipKeyframe a = sorted[i];
      final ClipKeyframe b = sorted[i + 1];
      if (tSec >= a.timeSec && tSec <= b.timeSec) {
        final double span = b.timeSec - a.timeSec;
        if (span <= 1e-6) {
          return EvaluatedTransform(
            posX: b.posX,
            posY: b.posY,
            scale: b.scale,
            rotationDeg: b.rotationDeg,
            opacity: b.opacity,
          );
        }
        final double rawT = ((tSec - a.timeSec) / span).clamp(0.0, 1.0);
        final double easedT = _applyEasing(rawT, a.easing);
        return EvaluatedTransform(
          posX: _lerp(a.posX, b.posX, easedT),
          posY: _lerp(a.posY, b.posY, easedT),
          scale: _lerp(a.scale, b.scale, easedT),
          rotationDeg: _lerp(a.rotationDeg, b.rotationDeg, easedT),
          opacity: _lerp(a.opacity, b.opacity, easedT),
        );
      }
    }

    return const EvaluatedTransform(
      posX: 0.0,
      posY: 0.0,
      scale: 1.0,
      rotationDeg: 0.0,
      opacity: 1.0,
    );
  }

  /// Builds the export filtergraph from the app's REAL keyframe tracks
  /// ([ClipKeyframeTrack] per [KeyframeProperty]).
  /// Properties with no (or an empty) track keep the neutral value:
  /// scale 1, rotation 0, opacity 1, position centred.
  /// Position values are the model's top-left fractions of the base
  /// size, converted to a centre offset for the overlay (see header).
  static String buildFfmpegFilterChainFromTracks({
    required String inputLabel,
    required String outputLabel,
    required Map<KeyframeProperty, ClipKeyframeTrack> tracks,
    required int canvasWidth,
    required int canvasHeight,
    required double clipDurationSec,
    int fps = 30,
  }) {
    final List<ClipKeyframe> merged = _tracksToKeyframes(tracks);
    return buildFfmpegFilterChain(
      inputLabel: inputLabel,
      outputLabel: outputLabel,
      keyframes: merged,
      canvasWidth: canvasWidth,
      canvasHeight: canvasHeight,
      clipDurationSec: clipDurationSec,
      fps: fps,
    );
  }

  /// Merges the per-property tracks into one [ClipKeyframe] list.
  /// Every distinct timestamp becomes one keyframe; a property with
  /// no point at that timestamp holds its evaluated value there
  /// ([ClipKeyframeTrack.valueAt]), so the merged list is exact.
  /// Position values are converted from the model's top-left fraction
  /// to the centred -1..1 offset this exporter uses.
  static List<ClipKeyframe> _tracksToKeyframes(
    Map<KeyframeProperty, ClipKeyframeTrack> tracks,
  ) {
    final Set<double> times = <double>{};
    for (final ClipKeyframeTrack track in tracks.values) {
      for (final KeyframePoint p in track.points) {
        times.add(p.timeSec);
      }
    }
    if (times.isEmpty) return <ClipKeyframe>[];
    final List<double> sortedTimes = times.toList()..sort();
    return sortedTimes.map((double t) {
      double at(KeyframeProperty p, double fallback) {
        final ClipKeyframeTrack? track = tracks[p];
        if (track == null || track.isEmpty) return fallback;
        return track.valueAt(t, fallback: fallback);
      }

      final KeyframeEasing easing =
          _easingOf(tracks[KeyframeProperty.scale], t) ??
              _easingOf(tracks[KeyframeProperty.posX], t) ??
              _easingOf(tracks[KeyframeProperty.rotationDeg], t) ??
              _easingOf(tracks[KeyframeProperty.opacity], t) ??
              KeyframeEasing.linear;
      // Existing model: posX/posY = top-left fraction (0..1, 0.5 =
      // centred). Exporter: centred offset -1..1.
      final double posXFrac = at(KeyframeProperty.posX, 0.5);
      final double posYFrac = at(KeyframeProperty.posY, 0.5);
      return ClipKeyframe(
        timeSec: t,
        posX: (posXFrac - 0.5) * 2.0,
        posY: (posYFrac - 0.5) * 2.0,
        scale: at(KeyframeProperty.scale, 1.0),
        rotationDeg: at(KeyframeProperty.rotationDeg, 0.0),
        opacity: at(KeyframeProperty.opacity, 1.0),
        easing: easing,
      );
    }).toList();
  }

  /// The easing of the segment starting at [timeSec] in [track],
  /// mapped onto [KeyframeEasing]; null when the track has no point
  /// there. Bounce/bezier have no ffmpeg equivalent — linear.
  static KeyframeEasing? _easingOf(ClipKeyframeTrack? track, double timeSec) {
    if (track == null || track.isEmpty) return null;
    final KeyframePoint? point = track.pointAt(timeSec);
    if (point == null) return null;
    switch (point.easingToNext) {
      case KfEasing.linear:
        return KeyframeEasing.linear;
      case KfEasing.easeInQuad:
      case KfEasing.easeInCubic:
        return KeyframeEasing.easeIn;
      case KfEasing.easeOutQuad:
      case KfEasing.easeOutCubic:
        return KeyframeEasing.easeOut;
      case KfEasing.easeInOutQuad:
      case KfEasing.easeInOutCubic:
        return KeyframeEasing.easeInOut;
      case KfEasing.easeOutBounce:
      case KfEasing.easeInOutBounce:
      case KfEasing.bezier:
        return KeyframeEasing.linear;
    }
  }

  /// Generates a complete FFmpeg filter_complex segment that animates
  /// scale, rotation, opacity, and X/Y position frame-by-frame onto a
  /// [canvasWidth]x[canvasHeight] background pad.
  static String buildFfmpegFilterChain({
    required String inputLabel,
    required String outputLabel,
    required List<ClipKeyframe> keyframes,
    required int canvasWidth,
    required int canvasHeight,
    required double clipDurationSec,
    int fps = 30,
  }) {
    if (keyframes.isEmpty) {
      return '[$inputLabel]scale=$canvasWidth:$canvasHeight:force_original_aspect_ratio=decrease,'
          'pad=$canvasWidth:$canvasHeight:(ow-iw)/2:(oh-ih)/2:color=black@0[$outputLabel]';
    }

    final List<ClipKeyframe> sorted = List<ClipKeyframe>.of(keyframes)
      ..sort((ClipKeyframe a, ClipKeyframe b) => a.timeSec.compareTo(b.timeSec));

    final String scaleExpr = _buildPiecewiseExpr(
      sorted,
      (ClipKeyframe k) => k.scale.clamp(0.05, 8.0),
    );
    final String rotRadExpr = _buildPiecewiseExpr(
      sorted,
      (ClipKeyframe k) => k.rotationDeg * math.pi / 180.0,
    );
    final String posXExpr = _buildPiecewiseExpr(
      sorted,
      (ClipKeyframe k) => k.posX * (canvasWidth / 2.0),
    );
    final String posYExpr = _buildPiecewiseExpr(
      sorted,
      (ClipKeyframe k) => k.posY * (canvasHeight / 2.0),
    );
    // FIX: geq's time variable is UPPERCASE T, not lowercase t.
    final String alphaExpr = _buildPiecewiseExpr(
      sorted,
      (ClipKeyframe k) => k.opacity.clamp(0.0, 1.0),
      timeVar: 'T',
    );

    // 1. Ensure RGBA for alpha & rotation transparency.
    // 2. Dynamic per-frame scale (eval=frame).
    // 3. Dynamic per-frame rotation around center with transparent fill.
    // 4. Per-frame opacity modulation via geq alpha channel.
    // 5. Overlay onto transparent/canvas base at dynamic X/Y coordinates.
    final String basePad = '${outputLabel}_base';
    final String fgProc = '${outputLabel}_fg';

    return 'color=c=black@0.0:s=${canvasWidth}x$canvasHeight:r=$fps:d=${clipDurationSec.toStringAsFixed(3)},format=rgba[$basePad];'
        '[$inputLabel]format=rgba,'
        'scale=w=\'trunc(iw*($scaleExpr)/2)*2\':h=\'trunc(ih*($scaleExpr)/2)*2\':eval=frame,'
        'rotate=a=\'$rotRadExpr\':ow=rotw(iw):oh=roth(ih):c=black@0.0,'
        'geq=r=\'r(X,Y)\':g=\'g(X,Y)\':b=\'b(X,Y)\':a=\'alpha(X,Y)*($alphaExpr)\'[$fgProc];'
        '[$basePad][$fgProc]overlay='
        'x=\'(W-w)/2+($posXExpr)\':'
        'y=\'(H-h)/2+($posYExpr)\':'
        'eval=frame:shortest=1[$outputLabel]';
  }

  /// Builds a nested FFmpeg `if(lt(t, t1), ..., ...)` piecewise expression.
  /// [timeVar] is the ffmpeg time variable for the filter the expression
  /// lands in: 't' for scale/rotate/overlay, 'T' for geq.
  static String _buildPiecewiseExpr(
    List<ClipKeyframe> sorted,
    double Function(ClipKeyframe) selector, {
    String timeVar = 't',
  }) {
    if (sorted.length == 1) {
      return selector(sorted.first).toStringAsFixed(5);
    }

    final String firstVal = selector(sorted.first).toStringAsFixed(5);
    final String lastVal = selector(sorted.last).toStringAsFixed(5);

    String expr = lastVal;
    for (int i = sorted.length - 2; i >= 0; i--) {
      final ClipKeyframe a = sorted[i];
      final ClipKeyframe b = sorted[i + 1];
      final double t0 = a.timeSec;
      final double t1 = b.timeSec;
      final double v0 = selector(a);
      final double v1 = selector(b);
      final double dt = (t1 - t0).abs() < 1e-5 ? 1e-5 : (t1 - t0);

      final String normT =
          '(($timeVar-${t0.toStringAsFixed(4)})/${dt.toStringAsFixed(4)})';
      final String easedNormT = _ffmpegEasingExpr(normT, a.easing);
      final String interp =
          '(${v0.toStringAsFixed(5)}+(${(v1 - v0).toStringAsFixed(5)})*($easedNormT))';

      expr = 'if(lt($timeVar,${t1.toStringAsFixed(4)}),$interp,$expr)';
    }

    return 'if(lt($timeVar,${sorted.first.timeSec.toStringAsFixed(4)}),$firstVal,$expr)';
  }

  static String _ffmpegEasingExpr(String u, KeyframeEasing easing) {
    switch (easing) {
      case KeyframeEasing.linear:
        return u;
      case KeyframeEasing.easeIn:
        return '($u*$u)';
      case KeyframeEasing.easeOut:
        return '(1-(1-$u)*(1-$u))';
      case KeyframeEasing.easeInOut:
        return '($u*$u*(3-2*$u))';
    }
  }

  static double _applyEasing(double t, KeyframeEasing easing) {
    switch (easing) {
      case KeyframeEasing.linear:
        return t;
      case KeyframeEasing.easeIn:
        return t * t;
      case KeyframeEasing.easeOut:
        return 1.0 - (1.0 - t) * (1.0 - t);
      case KeyframeEasing.easeInOut:
        return t * t * (3.0 - 2.0 * t);
    }
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;
}
