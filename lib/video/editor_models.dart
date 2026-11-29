/// Video Editor data models (Master Plan Phase 4, step 1).
///
/// [VideoClip] and [TimelineClock] moved here VERBATIM from
/// `video_editor_screen.dart` — same fields, same logic, same
/// defaults. The screen library re-exports this file, so every
/// existing import of the screen keeps working unchanged.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

import 'clip_keyframes.dart';
import 'keyframe_track.dart';

class VideoClip {
  VideoClip(this.file, this.duration, this.aspectRatio);
  final File file;
  final Duration duration;
  final double aspectRatio; // width / height, from the real video stream
  double trimStart = 0;
  double trimEnd = -1; // -1 = full duration
  double get effectiveEnd =>
      trimEnd < 0 ? duration.inMilliseconds / 1000 : trimEnd;
  double get effectiveDuration => effectiveEnd - trimStart;

  // v1.3.0 (§6.1): a still PHOTO can sit on the timeline as a clip.
  // It is materialised to a real video segment at export
  // (photoClipCommand); [kenBurns] adds the slow zoom.
  bool isPhoto = false;
  bool kenBurns = true;
  bool kbZoomIn = true;

  // v1.4.0 (clip-selected row): per-clip audio state. [volume] is
  // the clip's own gain (1.0 = unchanged) and [muted] silences the
  // clip entirely; both are materialised onto a processed copy of
  // the clip file at export (see _exportInner), the same pattern
  // the reverse / silence-remove passes already use.
  double volume = 1;
  bool muted = false;
  // v1.16.0 G3 (A23 + C3): [disabled] takes the clip out of the
  // render without deleting it — preview shows black/silence
  // and the export swaps in a black+silent stand-in of the
  // same effective duration (its timeline space is preserved).
  // [colorLabel] is a user-picked colour tag (0 = none,
  // 1..6 = the TimelineMath.clipLabelColors palette) painted
  // on the timeline block. Both default to the historical
  // values, so old snapshots/projects are unaffected.
  bool disabled = false;
  int colorLabel = 0;
  // v1.4.0 Unlink audio: the clip's audio, extracted to its own
  // file; the clip itself is muted and the detached file becomes
  // the music track (when none is picked) so it stays editable.
  String? detachedAudioPath;

  // v1.17.0 (G5, Point #37b/c): stabilization is BAKED at apply
  // time, never processed at export. [stabBakedPath] is the
  // rendered stabilized copy of THIS clip's source file,
  // [stabBakedFor] the source path it was baked from (a replaced
  // or re-picked source invalidates the bake) and
  // [stabBakedLevel] the Stabilizer level it was baked at.
  // Trim/speed changes do NOT invalidate the bake: the bake is
  // of the full source and both apply after it, exactly as the
  // old export-time pass received them.
  String? stabBakedPath;
  String? stabBakedFor;
  int stabBakedLevel = 0;

  // v1.28.0 (CapCut programme, CHECK 12): per-clip multi-point
  // keyframes for the PIP overlay's pose — one
  // [ClipKeyframeTrack] per animatable property, the map keyed
  // BY property (the model's fromJson takes the property from
  // the caller, so the map is the storage key). Times are
  // clip-local: seconds inside the clip's trimmed range. An
  // absent or empty track means "not keyframed" — the overlay
  // then behaves exactly as before this build. Preview-only in
  // v1.28.0: the export graph does not render these tracks yet
  // (the Guide's ve.overlay entry says so plainly).
  Map<KeyframeProperty, ClipKeyframeTrack> keyframes = {};

  /// True when a bake exists that matches [sourcePath] at
  /// [level] (file existence is the caller's check — it needs
  /// dart:io at the use site, this stays pure).
  bool stabBakeMatches(String sourcePath, int level) =>
      stabBakedPath != null &&
      stabBakedFor == sourcePath &&
      stabBakedLevel == level &&
      level > 0;

  /// A full copy of this clip (same file + every editable field) —
  /// the Duplicate op on the clip-selected row.
  VideoClip copy() {
    final c = VideoClip(file, duration, aspectRatio);
    c.trimStart = trimStart;
    c.trimEnd = trimEnd;
    c.isPhoto = isPhoto;
    c.kenBurns = kenBurns;
    c.kbZoomIn = kbZoomIn;
    c.volume = volume;
    c.muted = muted;
    c.detachedAudioPath = detachedAudioPath;
    c.disabled = disabled;
    c.colorLabel = colorLabel;
    c.stabBakedPath = stabBakedPath;
    c.stabBakedFor = stabBakedFor;
    c.stabBakedLevel = stabBakedLevel;
    c.keyframes = copyClipKeyframes(keyframes);
    return c;
  }

  /// A full copy pointing at a different [newFile] — every
  /// editable field carried over (the export's baked-source
  /// substitution uses this so no per-clip state is silently
  /// dropped).
  ///
  /// [duration]/[aspectRatio] override the new clip's dimensions
  /// (baked outputs usually cover only the trimmed range, so pass
  /// the baked duration). With [resetTrims] the baked file IS the
  /// trimmed range, so trims reset to full — and the old
  /// stabilization pointers are dropped: the bake was of the old
  /// source file, so it can never match the new one.
  VideoClip copyWithFile(
    File newFile, {
    Duration? duration,
    double? aspectRatio,
    bool resetTrims = false,
  }) {
    final c = VideoClip(
      newFile,
      duration ?? this.duration,
      aspectRatio ?? this.aspectRatio,
    );
    if (resetTrims) {
      c.trimStart = 0;
      c.trimEnd = -1;
    } else {
      c.trimStart = trimStart;
      c.trimEnd = trimEnd;
    }
    c.isPhoto = isPhoto;
    c.kenBurns = kenBurns;
    c.kbZoomIn = kbZoomIn;
    c.volume = volume;
    c.muted = muted;
    c.detachedAudioPath = detachedAudioPath;
    c.disabled = disabled;
    c.colorLabel = colorLabel;
    // The stabilization pointers are carried as-is — EXCEPT with
    // [resetTrims], where the new file is a fresh encode of the
    // trimmed range: the bake was of the OLD source file, so it
    // can never match the new one (stabBakeMatches compares the
    // source path) and carrying it would wrongly claim the new
    // file is stabilized. (The unconditional drop broke
    // build_v1170's "copyWithFile carries every field incl. the
    // bake" — the export's bake substitution calls this WITHOUT
    // resetTrims, with the bake file itself as the new file.)
    if (resetTrims) {
      c.stabBakedPath = null;
      c.stabBakedFor = null;
      c.stabBakedLevel = 0;
    } else {
      c.stabBakedPath = stabBakedPath;
      c.stabBakedFor = stabBakedFor;
      c.stabBakedLevel = stabBakedLevel;
    }
    c.keyframes = copyClipKeyframes(keyframes);
    return c;
  }

  /// Re-slices this clip's keyframe tracks to the clip-local range
  /// [localStart, localEnd) (seconds inside the trimmed range),
  /// rebasing surviving points to the new origin. Call after
  /// changing a clip's trims so keyframes outside the surviving
  /// range stop evaluating (clamped to the last value).
  void sliceKeyframes(double localStart, double localEnd) {
    keyframes = {
      for (final MapEntry<KeyframeProperty, ClipKeyframeTrack> e
          in keyframes.entries)
        e.key: e.value.sliced(localStart, localEnd),
    };
  }

  /// A full copy whose trim range becomes [newTrimStart, newTrimEnd)
  /// (file seconds), with the keyframe tracks sliced to that range
  /// and rebased to the new clip-local origin. Use for every
  /// split/cut that produces a sub-clip — never a bare copy() with
  /// hand-set trims, which used to carry the FULL un-sliced track.
  VideoClip copyWithTrim(double newTrimStart, double newTrimEnd) {
    final double localStart = newTrimStart - trimStart;
    final double localEnd = newTrimEnd - trimStart;
    final c = copy();
    c.trimStart = newTrimStart;
    c.trimEnd = newTrimEnd;
    c.sliceKeyframes(localStart, localEnd);
    return c;
  }
}

/// v1.5.0 (#5/#29/#30): THE one playback clock for the editor.
///
/// v1.4.0 read `controller.value.position` once per build() — with
/// nothing ever listening, the counter froze and three different
/// duration readouts drifted apart. This clock attaches to the
/// selected clip's controller (see _loadPreview) and notifies on
/// every position/playing change; the transport row, the timeline
/// playhead and every total derive from it + the ONE timeline
/// model on the State (clip effective durations summed in order).
class TimelineClock extends ChangeNotifier {
  VideoPlayerController? _controller;

  /// The controller currently driving the clock (null for a photo
  /// clip / no clips).
  VideoPlayerController? get controller => _controller;

  void attach(VideoPlayerController? controller) {
    if (_controller == controller) return;
    _controller?.removeListener(_tick);
    _controller = controller;
    _controller?.addListener(_tick);
    notifyListeners();
  }

  void _tick() => notifyListeners();

  bool get isInitialized => _controller?.value.isInitialized ?? false;

  bool get isPlaying => _controller?.value.isPlaying ?? false;

  /// Raw position inside the selected clip's FILE (seconds).
  double get filePositionSec =>
      (_controller?.value.position.inMilliseconds ?? 0) / 1000.0;

  @override
  void dispose() {
    _controller?.removeListener(_tick);
    _controller = null;
    super.dispose();
  }
}
