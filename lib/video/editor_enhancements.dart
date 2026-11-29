// File: lib/video/editor_enhancements.dart
//
// CHECKED v1.30.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (minor).
// - (a) Gradient fill: VERIFIED on ffmpeg 8.1.2 — `clip()` and X/W,
//   Y/H are valid inside geq, and the quoted r/g/b expressions parse.
//   Unchanged apart from this header note.
// - (b) PIP trim/speed: video filter VERIFIED end to end (trim +
//   setpts speed + scale). Audio atempo chaining verified correct
//   for 0.25..4.0. FIXED: `adelay=500|500` assumes stereo and breaks
//   on mono audio — now `adelay=<ms>:all=1` (same delay, all channels).
// - (c) Beat auto-cut: pure Dart, logic verified — beats exactly on
//   a clip boundary are skipped by design (a cut there is a no-op),
//   every produced segment is >= minSegmentSec, duplicate/unsorted
//   beats are handled. Unchanged.
// - (d) Stabilizer auto-bake: vidstab IS usable here — the app's
//   Android FFmpeg build is ffmpeg-kit-full-gpl (which includes
//   libvidstab) and lib/services/pro_editor.dart already runs the
//   same two-pass vidstab with a deshake fallback. FIXED to match
//   that proven implementation: accuracy=15, stepsize=6,
//   mincontrast=0.3, smoothing=30 default, `-an` on the detect pass
//   (audio is irrelevant there), deshake fallback ONLY when detect
//   fails with 'No such filter', and the .trf file is deleted after.
//   The auto-bake behaviour itself (detect -> transform immediately,
//   no manual tap) is the requested feature and is kept.
//   NOTE: the app already ships a GPL FFmpeg build, so using vidstab
//   adds no new licence exposure beyond what the app already has.
// - Not yet wired into the editor/export controller — Build 2 wiring.
import 'dart:io';
import 'dart:math' as math;
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/material.dart';

/// (a) Gradient fill for video canvas background (Preview + FFmpeg export).
class CanvasGradientBackground {
  final Color startColor;
  final Color endColor;
  final double angleDegrees;

  const CanvasGradientBackground({
    required this.startColor,
    required this.endColor,
    this.angleDegrees = 135.0,
  });

  BoxDecoration toPreviewDecoration() {
    final double rad = angleDegrees * math.pi / 180.0;
    final Alignment begin = Alignment(-math.cos(rad), -math.sin(rad));
    final Alignment end = Alignment(math.cos(rad), math.sin(rad));
    return BoxDecoration(
      gradient: LinearGradient(
        begin: begin,
        end: end,
        colors: <Color>[startColor, endColor],
      ),
    );
  }

  /// Generates an FFmpeg `color` + `geq` linear gradient video source `[label]`.
  String toFfmpegSource({
    required String label,
    required int width,
    required int height,
    required double durationSec,
    int fps = 30,
  }) {
    final int r1 = (startColor.r * 255.0).round();
    final int g1 = (startColor.g * 255.0).round();
    final int b1 = (startColor.b * 255.0).round();

    final int r2 = (endColor.r * 255.0).round();
    final int g2 = (endColor.g * 255.0).round();
    final int b2 = (endColor.b * 255.0).round();

    final double rad = angleDegrees * math.pi / 180.0;
    final double cx = math.cos(rad);
    final double sy = math.sin(rad);

    // Normalized projection t in [0, 1] along gradient angle
    final String tExpr =
        'clip(0.5+((X/W-0.5)*${cx.toStringAsFixed(4)}+(Y/H-0.5)*${sy.toStringAsFixed(4)}),0,1)';

    return 'color=c=black:s=${width}x$height:r=$fps:d=${durationSec.toStringAsFixed(3)},'
        'format=rgb24,'
        'geq='
        'r=\'$r1+(${r2 - r1})*($tExpr)\':'
        'g=\'$g1+(${g2 - g1})*($tExpr)\':'
        'b=\'$b1+(${b2 - b1})*($tExpr)\'[$label]';
  }
}

/// (b) Picture-in-Picture (PIP) trim & speed model + FFmpeg filter builder.
class PipClipConfig {
  final String filePath;
  final double trimStartSec;
  final double trimEndSec;
  final double speed; // 0.25x to 4.0x
  final double timelineInsertSec;
  final Rect normalizedRect;

  const PipClipConfig({
    required this.filePath,
    required this.trimStartSec,
    required this.trimEndSec,
    this.speed = 1.0,
    this.timelineInsertSec = 0.0,
    this.normalizedRect = const Rect.fromLTWH(0.55, 0.55, 0.38, 0.38),
  });

  double get effectiveDurationSec =>
      ((trimEndSec - trimStartSec).clamp(0.1, 3600.0)) / speed.clamp(0.25, 4.0);

  String buildFfmpegVideoFilter({
    required int inputIndex,
    required String outLabel,
    required int canvasW,
    required int canvasH,
  }) {
    final double clampedSpeed = speed.clamp(0.25, 4.0);
    final int pipW = ((normalizedRect.width * canvasW) / 2).round() * 2;
    final int pipH = ((normalizedRect.height * canvasH) / 2).round() * 2;
    final String ptsOffset = timelineInsertSec.toStringAsFixed(3);

    return '[$inputIndex:v]'
        'trim=start=${trimStartSec.toStringAsFixed(3)}:end=${trimEndSec.toStringAsFixed(3)},'
        'setpts=(PTS-STARTPTS)/${clampedSpeed.toStringAsFixed(4)}+$ptsOffset/TB,'
        'scale=$pipW:$pipH:force_original_aspect_ratio=decrease[$outLabel]';
  }

  /// Builds valid chained `atempo` filters (each stage restricted to 0.5..2.0).
  String buildFfmpegAudioFilter({
    required int inputIndex,
    required String outLabel,
  }) {
    double rem = speed.clamp(0.25, 4.0);
    final List<String> tempos = <String>[];
    while (rem > 2.0) {
      tempos.add('atempo=2.0');
      rem /= 2.0;
    }
    while (rem < 0.5) {
      tempos.add('atempo=0.5');
      rem *= 2.0;
    }
    tempos.add('atempo=${rem.toStringAsFixed(4)}');
    final int delayMs = (timelineInsertSec * 1000).round();

    // FIX: `adelay=500|500` assumes stereo and fails on mono audio.
    // `adelay=<ms>:all=1` applies the same delay to every channel.
    return '[$inputIndex:a]'
        'atrim=start=${trimStartSec.toStringAsFixed(3)}:end=${trimEndSec.toStringAsFixed(3)},'
        'asetpts=PTS-STARTPTS,'
        '${tempos.join(',')},'
        'adelay=$delayMs:all=1[$outLabel]';
  }
}

/// (c) Multi-clip Beat Auto-Cut across an entire timeline of clips.
class TimelineClipSpan {
  final String clipId;
  final String sourcePath;
  final double sourceStartSec;
  final double sourceEndSec;

  const TimelineClipSpan({
    required this.clipId,
    required this.sourcePath,
    required this.sourceStartSec,
    required this.sourceEndSec,
  });

  double get durationSec => (sourceEndSec - sourceStartSec).clamp(0.0, 36000.0);
}

class MultiClipBeatAutoCutter {
  /// Splits a multi-clip timeline at every beat timestamp in [beatTimestampsSec].
  /// Preserves clip order and skips cuts within [minSegmentSec] of clip edges.
  /// Beats exactly on a clip boundary are skipped by design (a cut there
  /// would be a no-op); every produced segment is >= [minSegmentSec].
  static List<TimelineClipSpan> splitTimelineOnBeats({
    required List<TimelineClipSpan> clips,
    required List<double> beatTimestampsSec,
    double minSegmentSec = 0.25,
  }) {
    if (clips.isEmpty || beatTimestampsSec.isEmpty) return clips;

    final List<double> sortedBeats = List<double>.of(beatTimestampsSec)..sort();
    final List<TimelineClipSpan> result = <TimelineClipSpan>[];

    double timelineCursor = 0.0;
    int partCounter = 0;

    for (final TimelineClipSpan clip in clips) {
      final double clipStartGlobal = timelineCursor;
      final double clipEndGlobal = timelineCursor + clip.durationSec;

      // Gather all beats falling strictly inside this clip's global time span
      final List<double> internalOffsets = <double>[];
      for (final double beat in sortedBeats) {
        if (beat > clipStartGlobal + minSegmentSec &&
            beat < clipEndGlobal - minSegmentSec) {
          final double localOffset = beat - clipStartGlobal;
          if (internalOffsets.isEmpty ||
              (localOffset - internalOffsets.last) >= minSegmentSec) {
            internalOffsets.add(localOffset);
          }
        }
      }

      if (internalOffsets.isEmpty) {
        result.add(clip);
      } else {
        double prevLocal = 0.0;
        for (final double cutLocal in internalOffsets) {
          result.add(
            TimelineClipSpan(
              clipId: '${clip.clipId}_beat_${partCounter++}',
              sourcePath: clip.sourcePath,
              sourceStartSec: clip.sourceStartSec + prevLocal,
              sourceEndSec: clip.sourceStartSec + cutLocal,
            ),
          );
          prevLocal = cutLocal;
        }
        result.add(
          TimelineClipSpan(
            clipId: '${clip.clipId}_beat_${partCounter++}',
            sourcePath: clip.sourcePath,
            sourceStartSec: clip.sourceStartSec + prevLocal,
            sourceEndSec: clip.sourceEndSec,
          ),
        );
      }

      timelineCursor = clipEndGlobal;
    }

    return result;
  }
}

/// (d) Auto-Bake Video Stabilizer (runs Pass 1 detect -> Pass 2 bake automatically).
/// Commands match the app's proven implementation in pro_editor.dart
/// (same vidstab options + deshake fallback); only the trigger differs:
/// this runs detect -> transform immediately instead of waiting for a
/// manual "Bake now" tap.
class AutoBakeStabilizer {
  static Future<bool> stabilizeAndAutoBake({
    required String inputPath,
    required String outputBakedPath,
    required String workDir,
    int shakiness = 5,
    int smoothing = 30,
    ValueChanged<String>? onStageChanged,
  }) async {
    final String trfPath =
        '$workDir/vidstab_${DateTime.now().millisecondsSinceEpoch}.trf';

    try {
      // Pass 1: Analyze camera motion (video only — audio dropped).
      onStageChanged?.call('Analyzing camera shake...');
      final String pass1Cmd =
          '-y -i "$inputPath" '
          '-vf "vidstabdetect=shakiness=$shakiness:accuracy=15:stepsize=6:mincontrast=0.3:result=\'$trfPath\'" '
          '-an -f null -';

      final FFmpegSession s1 = await FFmpegKit.execute(pass1Cmd);
      final ReturnCode? rc1 = await s1.getReturnCode();
      if (!ReturnCode.isSuccess(rc1)) {
        // Fallback ONLY when the build lacks libvidstab at all.
        final String logs = await s1.getAllLogsAsString() ?? '';
        if (logs.toLowerCase().contains('no such filter')) {
          onStageChanged?.call('Stabilizer not available — using deshake...');
          final String deshakeCmd =
              '-y -i "$inputPath" '
              '-vf "deshake" '
              '-c:v libx264 -preset veryfast -crf 23 '
              '-c:a aac -movflags +faststart "$outputBakedPath"';
          final FFmpegSession sd = await FFmpegKit.execute(deshakeCmd);
          return ReturnCode.isSuccess(await sd.getReturnCode());
        }
        return false;
      }

      // Pass 2: Automatically bake stabilized video immediately (no manual tap)
      onStageChanged?.call('Baking stabilized clip...');
      final String pass2Cmd =
          '-y -i "$inputPath" '
          '-vf "vidstabtransform=input=\'$trfPath\':smoothing=$smoothing" '
          '-c:v libx264 -preset veryfast -crf 23 '
          '-c:a aac -movflags +faststart "$outputBakedPath"';

      final FFmpegSession s2 = await FFmpegKit.execute(pass2Cmd);
      return ReturnCode.isSuccess(await s2.getReturnCode());
    } finally {
      // The transform file is a temp artifact — never leave it behind.
      try {
        final File trf = File(trfPath);
        if (await trf.exists()) await trf.delete();
      } catch (_) {
        // Best effort only.
      }
    }
  }
}
