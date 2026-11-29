/// v1.28.0 — per-clip multi-point keyframes: the storage and
/// preview glue around the CHECK 12 model in
/// [keyframe_track.dart] (ClipKeyframeTrack).
///
/// Storage shape (undo snapshots + session recovery alike):
/// `{propertyName: trackJson}` — keyed by property on the
/// CALLER side, because [ClipKeyframeTrack.fromJson] takes the
/// property from the caller and ignores the `'property'` field
/// its own `toJson` writes (CHECK 12 finding). Only non-empty
/// tracks are serialized, so a clip without keyframes costs
/// nothing in a snapshot and old snapshots (which lack the key
/// entirely) restore to "no keyframes" — the historical
/// behaviour, byte for byte.
library;

import 'keyframe_track.dart';

/// The properties the Keyframes panel offers. The model also
/// knows [KeyframeProperty.volume]; it has no preview surface
/// in this build (the PIP inset's sound is not separately
/// controlled in the preview), so it is not offered — a volume
/// track arriving via JSON is still stored and evaluated by
/// [clipKeyframePoseAt] callers that ask for it.
const List<KeyframeProperty> clipKeyframePanelProperties = [
  KeyframeProperty.posX,
  KeyframeProperty.posY,
  KeyframeProperty.scale,
  KeyframeProperty.rotationDeg,
  KeyframeProperty.opacity,
];

/// Panel / chip label for a keyframe property.
String clipKeyframePropertyLabel(KeyframeProperty p) => switch (p) {
      KeyframeProperty.posX => 'Position X',
      KeyframeProperty.posY => 'Position Y',
      KeyframeProperty.scale => 'Scale',
      KeyframeProperty.rotationDeg => 'Rotation',
      KeyframeProperty.opacity => 'Opacity',
      KeyframeProperty.volume => 'Volume',
    };

/// Serializes [tracks] for the snapshot/recovery JSON: one
/// entry per NON-EMPTY track, keyed by the property's name.
Map<String, Object?> clipKeyframesToJson(
  Map<KeyframeProperty, ClipKeyframeTrack> tracks,
) {
  final out = <String, Object?>{};
  for (final e in tracks.entries) {
    if (e.value.isEmpty) continue;
    out[e.key.name] = e.value.toJson();
  }
  return out;
}

/// Fail-soft inverse of [clipKeyframesToJson]. A non-map input,
/// an unknown property name or a broken track entry loses only
/// itself; the result is whatever parsed cleanly (possibly
/// empty). Never throws — a corrupt snapshot must not take the
/// editor down.
Map<KeyframeProperty, ClipKeyframeTrack> clipKeyframesFromJson(
  Object? json,
) {
  final out = <KeyframeProperty, ClipKeyframeTrack>{};
  if (json is! Map) return out;
  for (final e in json.entries) {
    try {
      final name = e.key;
      if (name is! String) continue;
      KeyframeProperty? property;
      for (final p in KeyframeProperty.values) {
        if (p.name == name) property = p;
      }
      if (property == null) continue;
      final track = ClipKeyframeTrack.fromJson(property, e.value);
      if (!track.isEmpty) out[property] = track;
    } catch (_) {
      // One bad entry loses only itself (fail-soft rule).
    }
  }
  return out;
}

/// An independent deep copy of [tracks]: tracks are mutable
/// objects, so a duplicated clip must never share them with
/// its source (the Duplicate op's independence rule). Points
/// are immutable, so rebuilding each track from its points is
/// a true deep copy.
Map<KeyframeProperty, ClipKeyframeTrack> copyClipKeyframes(
  Map<KeyframeProperty, ClipKeyframeTrack> tracks,
) {
  final out = <KeyframeProperty, ClipKeyframeTrack>{};
  for (final e in tracks.entries) {
    out[e.key] = ClipKeyframeTrack(e.key, e.value.points);
  }
  return out;
}

/// The overlay pose a clip's keyframe tracks impose at
/// [localTimeSec] (seconds inside the clip's trimmed range).
/// A field is null when that property has no (or an empty)
/// track — null means "no override: whatever drives the
/// overlay today keeps driving it", which is what makes a
/// keyframe-free clip render exactly as before.
class ClipKeyframePose {
  const ClipKeyframePose({
    this.posX,
    this.posY,
    this.scale,
    this.rotationDeg,
    this.opacity,
  });

  /// Normalized top-left of the overlay, as a fraction of the
  /// base size (the [ProKeyframe] / PIP free-position
  /// convention).
  final double? posX;
  final double? posY;

  /// Zoom multiplier on the overlay's base size (1 = as-is).
  final double? scale;

  /// Clockwise rotation, degrees.
  final double? rotationDeg;

  /// Overlay opacity, 0..1 (clamped at the use site).
  final double? opacity;

  /// True when at least one property overrides.
  bool get hasAny =>
      posX != null ||
      posY != null ||
      scale != null ||
      rotationDeg != null ||
      opacity != null;

  /// True when the position or size is keyframed (the stage's
  /// drag/pinch stand down while a track owns them, exactly as
  /// they do for the two-pose track).
  bool get drivesPose => posX != null || posY != null || scale != null;
}

/// Evaluates [tracks] at [localTimeSec]: each property with a
/// non-empty track resolves through the track's own evaluator
/// (segment easing comes from the segment's START point — the
/// model's convention); every other property stays null.
ClipKeyframePose clipKeyframePoseAt(
  Map<KeyframeProperty, ClipKeyframeTrack> tracks,
  double localTimeSec,
) {
  double? value(KeyframeProperty p) {
    final track = tracks[p];
    if (track == null || track.isEmpty) return null;
    return track.valueAt(localTimeSec);
  }

  return ClipKeyframePose(
    posX: value(KeyframeProperty.posX),
    posY: value(KeyframeProperty.posY),
    scale: value(KeyframeProperty.scale),
    rotationDeg: value(KeyframeProperty.rotationDeg),
    opacity: value(KeyframeProperty.opacity),
  );
}
