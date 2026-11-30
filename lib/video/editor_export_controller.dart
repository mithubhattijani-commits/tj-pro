// Phase 4 (Master Plan): the Video Editor export pipeline, split out
// of video_editor_screen.dart. Behaviour is unchanged: this class
// drives the exact same staged render through the screen's State via
// the VideoEditorController contract.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import '../app_config.dart';
import '../live/news_template.dart';
import '../news/breaking_templates.dart';
import '../news/logo_parts.dart';
import '../news/project_handoff.dart';
import '../services/asset_download_service.dart';
import '../services/export_settings.dart';
import '../services/font_registry.dart';
import '../services/export_death_watcher.dart';
import '../services/logo_loop_service.dart';
import '../services/logo_parts_service.dart';
import '../live/parity_template.dart';
import '../services/unity_ads_service.dart';
import '../services/ffmpeg_service.dart';
import '../services/caption_service.dart';
import '../services/pro_editor.dart';
import '../services/fx_pack.dart';
import '../services/pro_vision.dart';
import '../services/reel_export_service.dart';
import '../services/video_export_service.dart';
import 'editor_models.dart';
import 'effects_pack.dart';
import 'editor_enhancements.dart';
import 'hevc_hardware_exporter.dart';
import 'keyframe_exporter.dart';
import 'video_editor_controller.dart';
import 'widgets/editor_stage.dart' show TimelineMath;

/// Phase 0: thrown inside the export pipeline when the user has
/// cancelled the export; caught by [_VideoEditorScreenState._export]
/// and turned into the "Export cancelled." status.
class ExportCancelled implements Exception {
  const ExportCancelled();
}

class VideoEditorExportController {
  final VideoEditorController host;
  const VideoEditorExportController(this.host);

  /// True when [e] reads like an encode/render failure (as
  /// opposed to a state or picker error): the pipeline's own
  /// exceptions say "FFmpeg failed" / "Final export failed" /
  /// "… prepare failed", and native OOM deaths mention
  /// memory/alloc. Only those earn the step-down retry.
  static bool looksLikeEncodeFailure(Object e) {
    final msg = e.toString().toLowerCase();
    return msg.contains('ffmpeg') ||
        msg.contains('failed') ||
        msg.contains('memory') ||
        msg.contains('alloc');
  }


  Future<void> _exportInner() async {
    try {
      final dir = await host.workDir();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      var out = p.join(dir.path, 'pve_export_$stamp.mp4');

      // Hotfix (export-crash audit C5): stage-output handoff.
      // Every post-pass below used to KEEP its input file, so a
      // long export accumulated a full extra video copy per
      // stage in the temp dir — wasted disk AND page-cache
      // pressure in the same process the encode runs in.
      // advanceTo moves [out] to the stage's output and deletes
      // the previous stage's file. Only files inside this
      // export's own temp dir are ever deleted — user media
      // lives elsewhere and is never touched.
      Future<void> advanceTo(String next) async {
        final prev = out;
        out = next;
        if (prev != next && p.isWithin(dir.path, prev)) {
          try {
            await File(prev).delete();
          } catch (_) {
            // Housekeeping only — never fail an export over it.
          }
        }
      }

      // Deletes a finished group of intermediates (the
      // per-clip normalize files once the join has consumed
      // them). Same temp-dir-only rule as [advanceTo].
      Future<void> discardIntermediates(Iterable<String> paths) async {
        for (final path in paths) {
          if (p.isWithin(dir.path, path)) {
            try {
              await File(path).delete();
            } catch (_) {
              // Housekeeping only.
            }
          }
        }
      }
      // v1.17.0 (G5, Point #37b/c): stabilization was BAKED when
      // the user picked the level in the Stabilizer tool — the
      // export only substitutes the baked file per clip (BEFORE
      // the volume pass below, whose hand-built copies would
      // drop the bake pointers; the baked file itself flows
      // through untouched either way). A clip without a usable
      // bake exports UNstabilized with an honest note — the
      // export NEVER runs a stabilization pass of its own.
      if (host.proStabilize && host.stabLevel > 0) {
        var unbaked = 0;
        for (var i = 0; i < host.clips.length; i++) {
          final c = host.clips[i];
          if (c.isPhoto) continue;
          if (c.stabBakeMatches(c.file.path, host.stabLevel) &&
              File(c.stabBakedPath!).existsSync()) {
            host.clips[i] = c.copyWithFile(File(c.stabBakedPath!));
          } else {
            // v1.30.0: stabilizer AUTO-BAKE at export — a clip
            // without a bake gets one rendered NOW (same proven
            // vidstab commands as the Stabilizer tool, via
            // AutoBakeStabilizer) instead of exporting
            // unstabilized. A failed bake keeps the original
            // clip + the honest note below; the export never
            // fails over a bake.
            var baked = false;
            try {
              host.setStatus('Auto-baking stabilization for clip ${i + 1}…');
              final bakeOut =
                  p.join(dir.path, 'stab_auto_${stamp}_$i.mp4');
              final ok = await AutoBakeStabilizer.stabilizeAndAutoBake(
                inputPath: c.file.path,
                outputBakedPath: bakeOut,
                workDir: dir.path,
                onStageChanged: (s) => host.setStatus(s),
              );
              if (ok && File(bakeOut).existsSync()) {
                final nc = c.copyWithFile(File(bakeOut));
                nc.stabBakedPath = bakeOut;
                nc.stabBakedFor = c.file.path;
                nc.stabBakedLevel = host.stabLevel;
                host.clips[i] = nc;
                baked = true;
              }
            } catch (_) {
              // Guarded: unbaked path below.
            }
            if (!baked) unbaked++;
          }
        }
        if (unbaked > 0) {
          host.setStatus(
            'Note: $unbaked clip(s) have no stabilization bake — '
            'exporting without stabilization for them. Open the '
            'Stabilizer tool and let the bake finish first if '
            'you need it.',
          );
        }
      }
      // v1.4.0: per-clip volume / mute materialisation — every clip
      // whose own gain is off 1.0 or that is muted is replaced by a
      // processed copy (video stream copied, audio gained/silenced)
      // before the main pipeline runs, the same replace-in-place
      // pattern as the reverse / silence passes below. Guarded per
      // clip: a failure keeps that clip's original file.
      for (var i = 0; i < host.clips.length; i++) {
        final c = host.clips[i];
        if (c.isPhoto || (c.volume == 1 && !c.muted)) continue;
        try {
          final proc = p.join(dir.path, 'clipvol_${stamp}_$i.mp4');
          final cmd = c.muted
              ? '-i ${FfmpegService.q(c.file.path)} -c:v copy -an '
                    '-y ${FfmpegService.q(proc)}'
              : '-i ${FfmpegService.q(c.file.path)} -c:v copy '
                    '-af volume=${c.volume.toStringAsFixed(2)} '
                    '-c:a aac -b:a 128k -y ${FfmpegService.q(proc)}';
          final r = await FfmpegService.run(cmd);
          if (r.ok) {
            host.clips[i] = c.copyWithFile(File(proc));
          }
        } catch (_) {
          // Keep the original clip — the export must not fail over
          // a per-clip gain.
        }
      }
      host.checkExportCancelled();
      if (host.clips.isNotEmpty) {
        final int idx = host.selected < host.clips.length ? host.selected : 0;
        if (host.fxSilenceRemove) {
          final String silOut = p.join(dir.path, 'fx_sil_$stamp.mp4');
          final VideoClip cur = host.clips[idx];
          final FfmpegResult r = await FfmpegService.run(
            silenceRemoveCommand(input: cur.file.path, output: silOut),
          );
          if (r.ok) {
            host.clips[idx] = cur.copyWithFile(File(silOut));
          }
        }
      }
      host.checkExportCancelled();
      host.fontFile ??= FfmpegService.findFontFile();
      // v1.17.0 (G3, Point #34): the Text overlay's style state
      // reaches the drawtext. When the Kasheeda house font is
      // chosen AND its TTF is cached, it becomes the text font
      // file (exact export); other registry fonts have no
      // stable file path, so the export keeps the system font
      // (the panel says so — no fake parity).
      var textFontFile = host.fontFile;
      if (host.textFontId == UrduFonts.jameelKasheeda.id) {
        final kasheeda = await AssetDownloadService().cachedFile(
          AssetDownloadService.kasheedaFileName,
        );
        if (kasheeda != null) textFontFile = kasheeda.path;
      }
      final textColorHex =
          (host.textColorArgb & 0xFFFFFF)
              .toRadixString(16)
              .padLeft(6, '0');
      final hasText = host.text.trim().isNotEmpty;
      if (hasText && host.fontFile == null) {
        host.setStatus(
          'Note: no system font found, exporting without text overlay.',
        );
      }
      final text = hasText ? host.text : null;

      // Auto captions: ASS subtitles (proper Urdu shaping) or, on the
      // fallback retry, timed drawtext (Latin scripts only).
      String? subsPath;
      String? capFilter;
      var useCaptions = host.captions.isNotEmpty;
      if (useCaptions) {
        final adjusted = host.adjustedCaptions();
        if (adjusted.isEmpty) {
          useCaptions = false;
        } else if (host.captionDrawtextFallback) {
          capFilter = CaptionService.buildDrawtextFilters(
            segments: adjusted,
            fontFile: host.fontFile,
            fontSize: host.clips.first.aspectRatio < 1.0 ? 56 : 40,
          );
          if (capFilter == null) {
            throw Exception(
              'Captions need the subtitles filter for Urdu text, which '
              'this build does not support.',
            );
          }
        } else {
          final assPath = p.join(dir.path, 'captions_$stamp.ass');
          final portrait = host.clips.first.aspectRatio < 1.0;
          await File(assPath).writeAsString(
            CaptionService.buildAss(
              segments: adjusted,
              portrait: portrait,
              style: host.captionStyle,
            ),
          );
          subsPath = assPath;
        }
      }

      // PRO: beat auto-cut (single clip only). Beats were detected on
      // the source file, so segment boundaries are intersected with
      // the clip's trim range, then each segment is trimmed with the
      // existing normalize primitive and concat-joined into one
      // intermediate clip. The normal pipeline then runs on that
      // intermediate as a one-clip export. Multi-clip + beat sync =
      // markers only (no cut).
      var clips = host.clips;
      // v1.30.0: multi-clip beat auto-cut (MultiClipBeatAutoCutter).
      // The single-clip path below keeps its own beat handling;
      // this runs FIRST for multi-clip timelines: beats split every
      // clip at its global timestamps, each span becomes a sub-clip
      // (copyWithTrim slices its keyframe tracks too). Photo clips
      // are excluded — they materialise to video first and cannot
      // be re-sliced here.
      if (host.beatAutoCut &&
          host.beats.isNotEmpty &&
          clips.length > 1 &&
          !clips.any((c) => c.isPhoto)) {
        final spans = <TimelineClipSpan>[
          for (var i = 0; i < clips.length; i++)
            TimelineClipSpan(
              clipId: 'clip_$i',
              sourcePath: clips[i].file.path,
              sourceStartSec: clips[i].trimStart,
              sourceEndSec: clips[i].effectiveEnd,
            ),
        ];
        final cut = MultiClipBeatAutoCutter.splitTimelineOnBeats(
          clips: spans,
          beatTimestampsSec: host.beats,
        );
        if (cut.length != clips.length) {
          final rebuilt = <VideoClip>[];
          var ok = true;
          for (final span in cut) {
            VideoClip? src;
            for (final c in clips) {
              if (c.file.path == span.sourcePath &&
                  c.trimStart <= span.sourceStartSec + 1e-6 &&
                  c.effectiveEnd >= span.sourceEndSec - 1e-6) {
                src = c;
                break;
              }
            }
            if (src == null) {
              ok = false;
              break;
            }
            rebuilt.add(
              src.copyWithTrim(span.sourceStartSec, span.sourceEndSec),
            );
          }
          if (ok && rebuilt.isNotEmpty) {
            host.setStatus(
              'Beat auto-cut: ${clips.length} clips split into '
              '${rebuilt.length} segments.',
            );
            clips = rebuilt;
          }
        }
      }
      // v1.3.0 (§6.1): photo clips are materialised to real video
      // segments first (Ken Burns zoom or a static hold), so every
      // later stage sees ordinary video clips.
      var hadPhoto = false;
      if (clips.any((c) => c.isPhoto)) {
        hadPhoto = true;
        final mat = <VideoClip>[];
        for (var i = 0; i < clips.length; i++) {
          final c = clips[i];
          if (!c.isPhoto) {
            mat.add(c);
            continue;
          }
          final portraitP = c.aspectRatio < 1.0;
          final pw = host.fxQuality == 2
              ? (portraitP ? 2160 : 3840)
              : host.fxQuality == 1
              ? (portraitP ? 1080 : 1920)
              : (portraitP ? 720 : 1280);
          final ph = host.fxQuality == 2
              ? (portraitP ? 3840 : 2160)
              : host.fxQuality == 1
              ? (portraitP ? 1920 : 1080)
              : (portraitP ? 1280 : 720);
          final seg = p.join(dir.path, 'photo_${stamp}_$i.mp4');
          host.setStatus('Preparing photo clip ${i + 1}…');
          final res = await FfmpegService.run(
            FfmpegService.photoClipCommand(
              imagePath: c.file.path,
              output: seg,
              width: pw,
              height: ph,
              durationSec: c.effectiveDuration,
              kenBurns: c.kenBurns,
              zoomIn: c.kbZoomIn,
            ),
            intermediate: true,
          );
          if (!res.ok) {
            throw Exception('Photo clip ${i + 1} failed. ${res.logs}');
          }
          mat.add(VideoClip(File(seg), c.duration, c.aspectRatio));
        }
        clips = mat;
      }
      if (host.beatAutoCut &&
          host.beats.isNotEmpty &&
          host.clips.length == 1 &&
          !hadPhoto) {
        final src = host.clips.first;
        final segments = beatSegments(
          host.beats,
          src.duration.inMilliseconds / 1000,
        );
        final portraitCut = src.aspectRatio < 1.0;
        final cw = portraitCut ? 720 : 1280;
        final ch = portraitCut ? 1280 : 720;
        final cutParts = <String>[];
        var cutTotalMs = 0;
        for (var i = 0; i < segments.length; i++) {
          final seg = segments[i];
          final s = math.min(
            math.max(seg.start, src.trimStart),
            src.effectiveEnd,
          );
          final e = math.min(
            math.max(seg.end, src.trimStart),
            src.effectiveEnd,
          );
          if (e - s < 0.2) continue;
          final part = p.join(dir.path, 'beatcut_${stamp}_$i.mp4');
          host.setStatus('Beat cut ${i + 1}/${segments.length}…');
          final res = await FfmpegService.run(
            FfmpegService.normalizeCommand(
              input: src.file.path,
              trimStart: s,
              trimEnd: e,
              width: cw,
              height: ch,
              output: part,
            ),
            intermediate: true,
          );
          if (!res.ok) {
            throw Exception('Beat cut part ${i + 1} failed. ${res.logs}');
          }
          cutParts.add(part);
          cutTotalMs += ((e - s) * 1000).round();
        }
        if (cutParts.isNotEmpty) {
          final cutList = p.join(dir.path, 'beatcut_$stamp.txt');
          await File(cutList).writeAsString(
            cutParts
                .map((f) => "file '${f.replaceAll("'", "'\\''")}'")
                .join('\n'),
          );
          final cutFile = p.join(dir.path, 'beatcut_$stamp.mp4');
          final cc = FfmpegService.concatCommand(
            listFile: cutList,
            output: cutFile,
          );
          host.setStatus('Adding beat cuts…');
          final res = await FfmpegService.run(cc);
          if (!res.ok) throw Exception('Beat cut join failed. ${res.logs}');
          // Hotfix (audit C5): the join consumed the cut parts.
          await discardIntermediates(cutParts);
          clips = [
            VideoClip(
              File(cutFile),
              Duration(milliseconds: cutTotalMs),
              src.aspectRatio,
            ),
          ];
        }
      }

      // PRO: grading + speed ramp, resolved once for the whole export.
      // The LUT asset file is resolved here; on failure the export
      // continues with sliders only (status note, never a failure).
      String? lutPath;
      if (host.proLut.isNotEmpty) {
        try {
          String? asset;
          for (final e in proLuts) {
            if ((e['name'] ?? '') == host.proLut) asset = e['asset'];
          }
          if (asset != null) {
            final f = await ensureLutFile(asset, dir);
            lutPath = f.path;
          }
        } catch (e) {
          host.setStatus(
            'Note: the LUT did not load; exporting without the LUT.',
          );
        }
      }
      final gradeStr = host.gradeActive
          ? gradeFilter(
              ProGrade(
                lutName: host.proLut,
                temperature: host.proTemperature,
                tint: host.proTint,
                saturation: host.proSaturation,
                vibrance: host.proVibrance,
                contrast: host.proContrast,
                shadows: host.proShadows,
                highlights: host.proHighlights,
                brightness: host.proBrightness,
                exposure: host.proExposure,
              ),
              lutFilePath: lutPath,
            )
          : '';
      final rampPreset = host.rampPreset();
      final exportDurSec = clips.fold<double>(
        0.0,
        (a, c) => a + c.effectiveDuration,
      );
      // v1.3.0 (§6.10): the 'Custom' ramp builds its segments from
      // the three point speeds (start / middle / end thirds).
      final customRamp = host.proRamp == 'Custom' && exportDurSec > 0;
      final hasRamp = rampPreset != null || customRamp;
      final rampSegs = rampPreset != null
          ? rampSegments(rampPreset, exportDurSec)
          : customRamp
          ? <RampSegment>[
              RampSegment(tStart: 0, tEnd: exportDurSec / 3, speed: host.rampStart),
              RampSegment(
                tStart: exportDurSec / 3,
                tEnd: exportDurSec * 2 / 3,
                speed: host.rampMid,
              ),
              RampSegment(
                tStart: exportDurSec * 2 / 3,
                tEnd: exportDurSec,
                speed: host.rampEnd,
              ),
            ]
          : <RampSegment>[];
      final List<String> extraParts = <String>[];
      if (gradeStr.isNotEmpty) extraParts.add(gradeStr);
      // v1.4.0 Adjust extras (sharpen / clarity / whites / blacks /
      // hue / fade / vignette / grain / auto) ride the same chain.
      final adjustExtra = host.adjustExtraFilter();
      if (adjustExtra.isNotEmpty) extraParts.add(adjustExtra);
      if (hasRamp) extraParts.add(rampSetpts(rampSegs));
      final String shakeStr = shakeFilter(host.fxShake);
      if (shakeStr.isNotEmpty) extraParts.add(shakeStr);
      // v1.30.0: Video Effects Pack. Every effect except dreamGlow
      // is a plain -vf chain and rides here. dreamGlow is a
      // filtergraph (';') — it CANNOT go in -vf, so it runs as a
      // -filter_complex post-pass after the main pass (see below);
      // [effectFilter] is null for it.
      final VideoEffectPreset effectPreset =
          VideoEffectsCatalog.presets.firstWhere(
        (e) => e.type == host.videoEffect,
        orElse: () => VideoEffectsCatalog.presets.first,
      );
      final bool effectIsDreamGlow =
          host.videoEffect != VideoEffectType.none &&
              effectPreset.needsFilterComplex;
      final String? effectFilter = effectIsDreamGlow ||
              host.videoEffect == VideoEffectType.none
          ? null
          : effectPreset.buildFfmpegFilter(host.videoEffectIntensity);
      if (effectFilter != null && effectFilter != 'null') {
        extraParts.add(effectFilter);
      }
      final String? extraVideoFilter = extraParts.isEmpty
          ? null
          : extraParts.join(',');
      // Ramp-failure retry filter: everything the main pass had
      // EXCEPT the ramp segment — the old retry passed only the
      // grade, silently dropping Adjust extras and Shake.
      final List<String> retryParts = <String>[];
      if (gradeStr.isNotEmpty) retryParts.add(gradeStr);
      if (adjustExtra.isNotEmpty) retryParts.add(adjustExtra);
      if (shakeStr.isNotEmpty) retryParts.add(shakeStr);
      if (effectFilter != null && effectFilter != 'null') {
        retryParts.add(effectFilter);
      }
      final String? retryVideoFilter =
          retryParts.isEmpty ? null : retryParts.join(',');
      // Ramp replaces the fixed speed: the video timing comes from the
      // ramp setpts, and the audio filter from the ramp (music exports
      // keep the music track untouched, so the ramp audio filter only
      // applies when no music is picked).
      final effectiveSpeed = hasRamp ? 1.0 : host.speed;
      // v1.3.0 (§6.8): auto-duck keeps the music OUT of the main
      // pass — a post-pass sidechain-ducks it under the clip audio.
      // v1.16.0 G3 (A3): the audio lane's mute binds BOTH music
      // branches — a muted lane's music never reaches the render.
      final duckMusic =
          host.autoDuck && host.musicPath != null && !host.musicMuted;
      final String? mainMusicPath =
          (duckMusic || host.musicMuted) ? null : host.musicPath;
      final String? rampAudio = (hasRamp && mainMusicPath == null)
          ? rampAudioFilter(rampSegs)
          : null;
      final String voiceStr = voiceFxFilter(host.fxVoice);
      final String fadeStr = audioFadeFilter(
        fadeInSec: host.fxFadeIn,
        fadeOutSec: host.fxFadeOut,
        durationSec: exportDurSec,
      );
      String fxAudioFilter = '';
      if (voiceStr.isNotEmpty) {
        fxAudioFilter = voiceStr;
      }
      if (fadeStr.isNotEmpty) {
        if (fxAudioFilter.isNotEmpty) {
          fxAudioFilter = '$fxAudioFilter,$fadeStr';
        } else {
          fxAudioFilter = fadeStr;
        }
      }
      String? finalAudioFilter;
      final bool isComplex = rampAudio != null && rampAudio.contains('[0:a]');
      if (isComplex) {
        finalAudioFilter = rampAudio;
      } else {
        final List<String> afParts = <String>[];
        // Mute original audio (CapCut/VN-style): silence the clip's own
        // audio at export. Ignored when music is picked — music already
        // replaces the clip audio track.
        if (host.muteOriginal && mainMusicPath == null) {
          afParts.add('volume=0');
        }
        if (effectiveSpeed != 1.0 && mainMusicPath == null) {
          afParts.add('atempo=$effectiveSpeed');
        }
        if (fxAudioFilter.isNotEmpty) {
          afParts.add(fxAudioFilter);
        }
        // Music track gain: with music picked, the output audio stream is
        // the music track, so volume= here adjusts music only.
        if (mainMusicPath != null && host.volumePoints.isNotEmpty) {
          // v1.3.0 (§6.9): music volume keyframes — a piecewise
          // linear gain envelope over the music track.
          afParts.add(
            "volume='${FfmpegService.volumeEnvelopeExpression(host.volumePoints, host.musicVolume)}':eval=frame",
          );
        } else if (mainMusicPath != null && host.musicVolume != 1.0) {
          afParts.add('volume=${host.musicVolume.toStringAsFixed(2)}');
        }
        if (afParts.isNotEmpty) {
          finalAudioFilter = afParts.join(',');
        }
      }

      host.checkExportCancelled();
      double progress = 0;
      void onProgress(double v) {
        if ((v - progress).abs() > 0.05) {
          progress = v;
          host.setStatus('Exporting… ${(v * 100).round()}%');
        }
      }

      // Export speed: which later stages re-encode the timeline.
      // A stage is an "intermediate" iff a later video-encode stage
      // runs — intermediates encode at ultrafast (same CRF 23, same
      // thread cap); the final video encode stays veryfast, so the
      // delivered quality is unchanged. Measured ~1.5x per
      // intermediate pass with no visible difference (PSNR 44 dB).
      final willBlurFill = clips.length == 1 &&
          host.canvasFill == 'blur' &&
          host.aspect != 'Original';
      // v1.30.0: gradient fill + clip keyframes + dreamGlow all run
      // as post-passes after the main pass (see below), so they
      // count for the intermediate-encode decision too.
      final willGradient = host.canvasFill == 'gradient' &&
          host.aspect != 'Original';
      final willKeyframes = clips.length == 1 &&
          clips.first.keyframes.values.any((t) => !t.isEmpty) &&
          effectiveSpeed == 1.0 &&
          !hasRamp;
      final willDreamGlow = effectIsDreamGlow;
      final willTransform = host.transformActive;
      final willBgChroma = host.proBgRemove || host.proChroma;
      final willMask = host.mainMask != 'none';
      final willTitles = host.proTitle.trim().isNotEmpty ||
          host.proSticker.trim().isNotEmpty ||
          (host.trackPoints.isNotEmpty &&
              host.trackSticker.trim().isNotEmpty);
      final willPip = host.fxPip && host.fxPipVideo.isNotEmpty;
      final willTemplate = host.newsEnabled;
      final postPassAny = willBlurFill ||
          willGradient ||
          willKeyframes ||
          willDreamGlow ||
          willTransform ||
          willBgChroma ||
          willMask ||
          willTitles ||
          willPip ||
          willTemplate;

      if (clips.length == 1) {
        final c = clips.first;
        final cmd = FfmpegService.singleClipCommand(
          input: c.file.path,
          trimStart: c.trimStart,
          trimEnd: c.effectiveEnd,
          speed: effectiveSpeed,
          filterPreset: host.filter,
          // §6.5 blur fill: the main pass keeps the original frame;
          // a post-pass reframes it over its own blurred copy.
          aspect: host.canvasFill == 'blur' ? 'Original' : host.aspect,
          text: text,
          fontFile: textFontFile,
          textSizeScale: host.textSizeScale,
          textColorHex: textColorHex,
          textBox: host.textBgPill,
          subtitlesPath: subsPath,
          captionFilter: capFilter,
          textAtTop: useCaptions,
          musicPath: mainMusicPath,
          extraVideoFilter: extraVideoFilter,
          audioFilter: finalAudioFilter,
          exportQuality: host.fxQuality,
          filterIntensity: host.filterIntensity,
          canvasFill: host.canvasFill == 'color' ? 'color' : 'none',
          fillColor: host.canvasFillColor,
          fps: host.exportFps,
          output: out,
        );
        final totalMs = ((c.effectiveDuration / effectiveSpeed) * 1000).round();
        final res = await FfmpegService.run(
          cmd,
          expectedMs: totalMs,
          onProgress: onProgress,
          intermediate: postPassAny,
        );
        if (!res.ok && hasRamp) {
          // PRO ramp fallback (contract in pro_editor.dart): a failed
          // ramp (e.g. a clip with no audio track for the ramp audio
          // chain) must NOT fail the whole export — retry un-ramped.
          host.setStatus(
            'Note: the speed ramp failed; saving without the ramp.',
          );
          final retryCmd = FfmpegService.singleClipCommand(
            input: c.file.path,
            trimStart: c.trimStart,
            trimEnd: c.effectiveEnd,
            speed: effectiveSpeed,
            filterPreset: host.filter,
            aspect: host.canvasFill == 'blur' ? 'Original' : host.aspect,
            text: text,
            fontFile: textFontFile,
            textSizeScale: host.textSizeScale,
            textColorHex: textColorHex,
            textBox: host.textBgPill,
            subtitlesPath: subsPath,
            captionFilter: capFilter,
            textAtTop: useCaptions,
            musicPath: mainMusicPath,
            extraVideoFilter: retryVideoFilter,
            audioFilter: null,
            exportQuality: host.fxQuality,
            filterIntensity: host.filterIntensity,
            canvasFill: host.canvasFill == 'color' ? 'color' : 'none',
            fillColor: host.canvasFillColor,
            fps: host.exportFps,
            output: out,
          );
          final retryRes = await FfmpegService.run(
            retryCmd,
            expectedMs: totalMs,
            onProgress: onProgress,
            intermediate: postPassAny,
          );
          if (!retryRes.ok) {
            throw Exception('FFmpeg failed (${res.returnCode}). ${res.logs}');
          }
        } else if (!res.ok) {
          throw Exception('FFmpeg failed (${res.returnCode}). ${res.logs}');
        }
      } else {
        // Step 1: normalize every clip (trim + common size/fps/codec).
        // Orientation comes from the FIRST clip's real aspect ratio.
        final bool portrait = clips.first.aspectRatio < 1.0;
        int w;
        int h;
        if (host.fxQuality == 2) {
          // 2160p 4K (slow): 2026 baseline export; needs more time on
          // low-end phones — the dropdown label says so.
          w = portrait ? 2160 : 3840;
          h = portrait ? 3840 : 2160;
        } else if (host.fxQuality == 1) {
          w = portrait ? 1080 : 1920;
          h = portrait ? 1920 : 1080;
        } else {
          w = portrait ? 720 : 1280;
          h = portrait ? 1280 : 720;
        }
        final normFiles = <String>[];
        final normDurMs = <int>[];
        for (var i = 0; i < clips.length; i++) {
          final c = clips[i];
          final nf = p.join(dir.path, 'norm_${stamp}_$i.mp4');
          final cmd = FfmpegService.normalizeCommand(
            input: c.file.path,
            trimStart: c.trimStart,
            trimEnd: c.effectiveEnd,
            width: w,
            height: h,
            output: nf,
            // §6.5: blur fill frames every clip over its own
            // blurred copy instead of cropping.
            blurFill: host.canvasFill == 'blur',
            // Build 3: normalize at the chosen export frame rate
            // so the join + final pass stay at one rate.
            fps: host.exportFps,
          );
          host.setStatus('Preparing clip ${i + 1}/${clips.length}…');
          final res = await FfmpegService.run(cmd, intermediate: true);
          if (!res.ok) {
            throw Exception('Clip ${i + 1} prepare failed. ${res.logs}');
          }
          normFiles.add(nf);
          normDurMs.add((c.effectiveDuration * 1000).round());
        }
        // Step 2: join.
        final merged = p.join(dir.path, 'merged_$stamp.mp4');
        String? joinCmd;
        if (host.crossfade) {
          // PRO: the selected transition + duration replace the fixed
          // fade; the cut-join fallback below is unchanged.
          joinCmd = proXfadeCommand(
            inputs: normFiles,
            durationsMs: normDurMs,
            transition: ProTransition(
              name: host.proTransition,
              durationSec: host.proTransitionDur,
            ),
            hasAudio: true,
            output: merged,
          );
        }
        if (joinCmd != null) {
          host.setStatus('Applying crossfade…');
          final res = await FfmpegService.run(joinCmd, intermediate: true);
          if (!res.ok) {
            // Fall back to a hard cut join rather than failing the export.
            host.setStatus('Crossfade failed, falling back to cut join…');
            joinCmd = null;
          }
        }
        if (joinCmd == null) {
          final listFile = p.join(dir.path, 'concat_$stamp.txt');
          final lines = normFiles
              .map((f) => "file '${f.replaceAll("'", "'\\''")}'")
              .join('\n');
          await File(listFile).writeAsString(lines);
          final cc = FfmpegService.concatCommand(
            listFile: listFile,
            output: merged,
          );
          final res = await FfmpegService.run(cc);
          if (!res.ok) throw Exception('Merge failed. ${res.logs}');
        }
        // Step 3: final pass (speed/filter/aspect/text/music).
        final totalMs = ((normDurMs.reduce((a, b) => a + b) / effectiveSpeed))
            .round();
        final fc = FfmpegService.finalPassCommand(
          input: merged,
          fps: host.exportFps,
          speed: effectiveSpeed,
          filterPreset: host.filter,
          // Blur fill already framed the clips in normalize.
          aspect: host.canvasFill == 'blur' ? 'Original' : host.aspect,
          text: text,
          fontFile: textFontFile,
          textSizeScale: host.textSizeScale,
          textColorHex: textColorHex,
          textBox: host.textBgPill,
          subtitlesPath: subsPath,
          captionFilter: capFilter,
          textAtTop: useCaptions,
          musicPath: mainMusicPath,
          extraVideoFilter: extraVideoFilter,
          audioFilter: finalAudioFilter,
          exportQuality: host.fxQuality,
          filterIntensity: host.filterIntensity,
          canvasFill: host.canvasFill == 'color' ? 'color' : 'none',
          fillColor: host.canvasFillColor,
          output: out,
        );
        final res = await FfmpegService.run(
          fc,
          expectedMs: totalMs,
          onProgress: onProgress,
          intermediate: postPassAny,
        );
        if (!res.ok && hasRamp) {
          // PRO ramp fallback, same contract as the single-clip branch.
          host.setStatus(
            'Note: the speed ramp failed; saving without the ramp.',
          );
          final retryFc = FfmpegService.finalPassCommand(
            input: merged,
            fps: host.exportFps,
            speed: effectiveSpeed,
            filterPreset: host.filter,
            aspect: host.canvasFill == 'blur' ? 'Original' : host.aspect,
            text: text,
            fontFile: textFontFile,
            textSizeScale: host.textSizeScale,
            textColorHex: textColorHex,
            textBox: host.textBgPill,
            subtitlesPath: subsPath,
            captionFilter: capFilter,
            textAtTop: useCaptions,
            musicPath: mainMusicPath,
            extraVideoFilter: retryVideoFilter,
            audioFilter: null,
            exportQuality: host.fxQuality,
            filterIntensity: host.filterIntensity,
            canvasFill: host.canvasFill == 'color' ? 'color' : 'none',
            fillColor: host.canvasFillColor,
            output: out,
          );
          final retryRes = await FfmpegService.run(
            retryFc,
            expectedMs: totalMs,
            onProgress: onProgress,
            intermediate: postPassAny,
          );
          if (!retryRes.ok) {
            throw Exception('Final export failed. ${res.logs}');
          }
        } else if (!res.ok) {
          throw Exception('Final export failed. ${res.logs}');
        }
        // Hotfix (audit C5): the final pass has consumed the
        // normalized clips and the merged file — free them
        // before the post-passes run.
        await discardIntermediates(normFiles);
        await discardIntermediates([merged]);
      }

      // v1.30.0: clip-keyframe export pass (single clip only).
      // The preview-only keyframe tracks (ClipKeyframeTrack per
      // property, on the clip) finally animate on export via
      // KeyframeExporter.buildFfmpegFilterChainFromTracks. Only
      // when no speed/ramp is active — keyframe times are
      // clip-local seconds and a speed change would shift them;
      // with a ramp/speed the export keeps the un-animated video
      // and says so. Guarded like every post-pass.
      host.checkExportCancelled();
      if (willKeyframes) {
        try {
          final size = await VideoExportService.probeVideoSize(File(out));
          if (size != null) {
            host.setStatus('Applying clip keyframes…');
            final chain =
                KeyframeExporter.buildFfmpegFilterChainFromTracks(
              inputLabel: '0:v',
              outputLabel: '[vout]',
              tracks: clips.first.keyframes,
              canvasWidth: size.width,
              canvasHeight: size.height,
              clipDurationSec: clips.first.effectiveDuration,
              fps: host.exportFps,
            );
            final kfOut =
                p.join(dir.path, 'pve_export_keyframes_$stamp.mp4');
            final cmd = '-y -i ${FfmpegService.q(out)} '
                '-filter_complex "$chain" -map "[vout]" -map 0:a? '
                '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
                '-movflags +faststart ${FfmpegService.q(kfOut)}';
            final res = await FfmpegService.run(
              cmd,
              intermediate: willGradient ||
                  willBlurFill ||
                  willTransform ||
                  willBgChroma ||
                  willMask ||
                  willTitles ||
                  willPip ||
                  willTemplate,
            );
            if (res.ok) {
              await advanceTo(kfOut);
            } else {
              host.setStatus(
                'Note: keyframe animation failed; saving without it.',
              );
            }
          }
        } catch (e) {
          host.setStatus(
            'Note: keyframe animation failed ($e); saving without it.',
          );
        }
      } else if (clips.length == 1 &&
          clips.first.keyframes.values.any((t) => !t.isEmpty) &&
          (effectiveSpeed != 1.0 || hasRamp)) {
        host.setStatus(
          'Note: clip keyframes need normal speed — exporting without '
          'the keyframe animation (speed/ramp is on).',
        );
      }

      // v1.30.0: dreamGlow (Video Effects Pack) — the ONE effect
      // that is a filtergraph, so it runs here as -filter_complex
      // instead of in the main pass's -vf chain. Guarded.
      host.checkExportCancelled();
      if (effectIsDreamGlow) {
        try {
          host.setStatus('Applying Dream Glow effect…');
          final glowFilter =
              effectPreset.buildFfmpegFilter(host.videoEffectIntensity);
          final glowOut =
              p.join(dir.path, 'pve_export_glow_$stamp.mp4');
          final cmd = '-y -i ${FfmpegService.q(out)} '
              '-filter_complex "[0:v]$glowFilter[vout]" -map "[vout]" '
              '-map 0:a? -c:v libx264 -preset veryfast -crf 23 -c:a copy '
              '-movflags +faststart ${FfmpegService.q(glowOut)}';
          final res = await FfmpegService.run(
            cmd,
            intermediate: willGradient ||
                willBlurFill ||
                willTransform ||
                willBgChroma ||
                willMask ||
                willTitles ||
                willPip ||
                willTemplate,
          );
          if (res.ok) {
            await advanceTo(glowOut);
          } else {
            host.setStatus(
              'Note: Dream Glow failed; saving without the effect.',
            );
          }
        } catch (e) {
          host.setStatus(
            'Note: Dream Glow failed ($e); saving without the effect.',
          );
        }
      }

      // v1.30.0: gradient canvas fill — the exported video is
      // composited over the gradient source (same linear gradient
      // as the stage preview). Guarded like the blur-fill pass.
      host.checkExportCancelled();
      if (willGradient) {
        try {
          final dims = FfmpegService.exportDims(host.aspect, host.fxQuality);
          final grad = host.canvasGradientBackground;
          if (dims != null && grad != null) {
            host.setStatus('Applying gradient canvas fill…');
            final src = grad.toFfmpegSource(
              label: 'bg',
              width: dims.$1,
              height: dims.$2,
              durationSec: exportDurSec,
              fps: host.exportFps,
            );
            final gradOut =
                p.join(dir.path, 'pve_export_gradient_$stamp.mp4');
            final cmd = '-y -i ${FfmpegService.q(out)} '
                '-filter_complex "$src;[bg][0:v]overlay=(W-w)/2:(H-h)/2:'
                'shortest=1[vout]" -map "[vout]" -map 0:a? '
                '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
                '-movflags +faststart ${FfmpegService.q(gradOut)}';
            final res = await FfmpegService.run(
              cmd,
              intermediate: willBlurFill ||
                  willTransform ||
                  willBgChroma ||
                  willMask ||
                  willTitles ||
                  willPip ||
                  willTemplate,
            );
            if (res.ok) {
              await advanceTo(gradOut);
            } else {
              host.setStatus(
                'Note: gradient fill failed; saving without it.',
              );
            }
          }
        } catch (e) {
          host.setStatus(
            'Note: gradient fill failed ($e); saving without it.',
          );
        }
      }

      // v1.3.0 (§6.5): blur-fill reframe for the SINGLE-clip path
      // (the main pass ran with aspect 'Original'). Guarded like
      // every post-pass.
      host.checkExportCancelled();
      if (clips.length == 1 && host.canvasFill == 'blur' && host.aspect != 'Original') {
        try {
          final dims = FfmpegService.exportDims(host.aspect, host.fxQuality);
          if (dims != null) {
            host.setStatus('Applying canvas blur fill…');
            final bfOut = p.join(dir.path, 'pve_export_blurfill_$stamp.mp4');
            final res = await FfmpegService.run(
              FfmpegService.blurFillPassCommand(
                input: out,
                output: bfOut,
                width: dims.$1,
                height: dims.$2,
              ),
              intermediate: willTransform || willBgChroma || willMask || willTitles || willPip || willTemplate,
            );
            if (res.ok) {
              await advanceTo(bfOut);
            } else {
              host.setStatus(
                'Note: blur fill failed; saving without it.',
              );
            }
          }
        } catch (e) {
          host.setStatus(
            'Note: blur fill failed ($e); saving without it.',
          );
        }
      }

      // v1.3.0 (§6.8): auto music ducking — the music was kept out
      // of the main pass; here it is sidechain-ducked under the
      // clip's own audio (or becomes the track when there is none).
      host.checkExportCancelled();
      if (duckMusic) {
        try {
          host.setStatus('Ducking music…');
          final hasAudio = await ReelExportService.probeHasAudio(File(out));
          final duckOut = p.join(dir.path, 'pve_export_duck_$stamp.mp4');
          final res = await FfmpegService.run(
            FfmpegService.musicDuckCommand(
              input: out,
              musicPath: host.musicPath!,
              output: duckOut,
              hasClipAudio: hasAudio,
              musicVolume: host.musicVolume,
            ),
          );
          if (res.ok) {
            await advanceTo(duckOut);
          } else {
            host.setStatus(
              'Note: music ducking failed; saving without the music.',
            );
          }
        } catch (e) {
          host.setStatus(
            'Note: music ducking failed ($e); saving without the music.',
          );
        }
      }

      // Timeline handoff (Phase 7): voiceover mix. The project
      // voiceover (Gemini WAV) is mixed over the clip audio, ducked
      // so the voice stays on top; when the video has no audio track
      // the voiceover simply becomes the track. Guarded like the
      // other post-passes: a failure keeps the unmixed export.
      host.checkExportCancelled();
      if (host.projectVoiceoverPath != null &&
          await File(host.projectVoiceoverPath!).exists()) {
        try {
          host.setStatus('Mixing voiceover…');
          final hasAudio = await ReelExportService.probeHasAudio(File(out));
          final mixOut = p.join(dir.path, 'pve_export_voicemix_$stamp.mp4');
          final res = await FfmpegService.run(
            FfmpegService.voiceoverMixCommand(
              input: out,
              voiceoverPath: host.projectVoiceoverPath!,
              output: mixOut,
              hasClipAudio: hasAudio,
            ),
          );
          if (res.ok) {
            await advanceTo(mixOut);
          } else {
            host.setStatus(
              'Note: the voiceover mix failed; saving without the voice.',
            );
          }
        } catch (e) {
          host.setStatus(
            'Note: the voiceover mix failed ($e); saving without the voice.',
          );
        }
      }

      // PRO post-passes, AFTER the main pipeline and BEFORE the news
      // template pass. Each is guarded: on failure the previous output
      // is kept, a status note is written, and the export continues —
      // a pro pass NEVER fails the whole export.
      // (a) v1.3.0 (§6.7): main-clip transform (scale / position /
      // rotation / opacity over a blurred backdrop).
      host.checkExportCancelled();
      if (host.transformActive) {
        try {
          final size = await VideoExportService.probeVideoSize(File(out));
          if (size != null) {
            host.setStatus('Applying transform…');
            final tfOut = p.join(dir.path, 'pve_export_transform_$stamp.mp4');
            final res = await FfmpegService.run(
              FfmpegService.transformPassCommand(
                input: out,
                output: tfOut,
                width: size.width,
                height: size.height,
                scale: host.tfScale,
                posX: host.tfX,
                posY: host.tfY,
                rotationDeg: host.tfRot,
                opacity: host.tfOpacity,
              ),
              intermediate: willBgChroma || willMask || willTitles || willPip || willTemplate,
            );
            if (res.ok) {
              await advanceTo(tfOut);
            } else {
              host.setStatus(
                'Note: transform failed; saving without it.',
              );
            }
          }
        } catch (e) {
          host.setStatus(
            'Note: transform failed ($e); saving without it.',
          );
        }
      }
      // (b) Chromakey OR video BG remover — mutually exclusive; if
      // both are on, the BG remover wins (status note).
      final useBgRemover = host.proBgRemove;
      host.checkExportCancelled();
      if (useBgRemover && host.proChroma) {
        host.setStatus(
          'Note: both BG remover and chromakey are on — the BG remover is being used.',
        );
      }
      if (useBgRemover) {
        // v1.4.0: MODNet HQ path FIRST — the exported video's
        // frames get MODNet mattes (OnnxImageService) composited
        // over the chosen background. Any failure falls through to
        // the long-standing ML Kit selfie-segmentation path below,
        // so Remove BG never regresses.
        var modnetDone = false;
        try {
          host.setStatus('Removing the video background (MODNet HQ)…');
          var lastPct = -1;
          final modnetOut = await VideoExportService.modnetRemoveBackground(
            input: out,
            backgroundKind: host.proBgKind,
            backgroundColor: host.proBgColor,
            backgroundImagePath: host.proBgKind == 'image' ? host.proBgImage : null,
            workDir: dir,
            onProgress: (v) {
              final pct = (v * 100).round();
              if (pct != lastPct) {
                lastPct = pct;
                host.setStatus(
                  'MODNet BG remover… $pct% done, ${100 - pct}% remaining',
                );
              }
            },
            onStep: (s) => host.setStatus(s),
          );
          await advanceTo(modnetOut);
          modnetDone = true;
          host.setStatus('Video background removed (MODNet HQ).');
        } catch (e) {
          host.setStatus(
            'Note: MODNet BG failed ($e) — the ML Kit method is being used.',
          );
        }
        if (!modnetDone) {
          try {
            host.setStatus(
              'Removing the video background… (long clips can take minutes)',
            );
            var lastPct = -1;
            final bgOut = await removeVideoBackground(
              input: out,
              backgroundKind: host.proBgKind,
              backgroundColor: host.proBgColor,
              backgroundImagePath: host.proBgKind == 'image' ? host.proBgImage : null,
              workDir: dir,
              onProgress: (v) {
                final pct = (v * 100).round();
                if (pct != lastPct) {
                  lastPct = pct;
                  host.setStatus(
                    'Video BG remover… $pct% done, ${100 - pct}% remaining',
                  );
                }
              },
              onStep: (s) => host.setStatus(s),
              intermediate:
                  willMask || willTitles || willPip || willTemplate,
            );
            await advanceTo(bgOut);
            host.setStatus('Video background removed.');
          } catch (e) {
            host.setStatus(
              'Note: the video BG remover failed ($e); the previous video is being saved.',
            );
          }
        }
      } else if (host.proChroma) {
        try {
          host.setStatus('Applying chromakey…');
          final chromaOut = p.join(dir.path, 'pve_export_chroma_$stamp.mp4');
          final c = ProChroma(
            color: host.proChromaColor,
            similarity: host.proChromaSimilarity,
            blend: host.proChromaBlend,
            spill: host.proChromaSpill,
            edge: host.proChromaEdge,
            backgroundKind: host.proChromaBgKind,
            backgroundColor: host.proChromaBgColor,
            backgroundImagePath: host.proChromaBgKind == 'image'
                ? host.proChromaBgImage
                : null,
          );
          // ONE builder for the chroma graph (shared with the reel
          // export) — the Template Studio sensitivity + background and
          // the editor's own chroma controls apply through it.
          final cmd = chromaPassCommand(input: out, c: c, output: chromaOut);
          final res = await FfmpegService.run(cmd, intermediate: willMask || willTitles || willPip || willTemplate);
          if (res.ok) {
            await advanceTo(chromaOut);
          } else {
            host.setStatus(
              'Note: chromakey failed; saving without it.',
            );
          }
        } catch (e) {
          host.setStatus(
            'Note: chromakey failed ($e); saving without it.',
          );
        }
      }
      // (b2) Build 3 (Phase 3): MAIN-clip mask — the mask model
      // (shape / feather / invert) applied to the main video
      // itself, composited over black (the stage backdrop). Runs
      // after the main picture is final (stabilize / transform /
      // BG passes) and BEFORE the title + PIP passes, so overlays
      // stay unmasked — the stage preview's exact layer order.
      // Guarded like every post-pass.
      host.checkExportCancelled();
      if (host.mainMask != 'none') {
        try {
          host.setStatus('Applying main mask…');
          final size = await VideoExportService.probeVideoSize(File(out));
          final maskPath = size == null
              ? null
              : await host.renderMainMaskPng(
                  dir: dir,
                  stamp: stamp,
                  width: size.width,
                  height: size.height,
                );
          if (size != null && maskPath != null) {
            final mmOut = p.join(dir.path, 'pve_export_mainmask_$stamp.mp4');
            final res = await FfmpegService.run(
              mainClipMaskCommand(
                input: out,
                maskPng: maskPath,
                width: size.width,
                height: size.height,
                output: mmOut,
              ),
              intermediate: willTitles || willPip || willTemplate,
            );
            if (res.ok) {
              await advanceTo(mmOut);
            } else {
              host.setStatus(
                'Note: main mask failed; saving without the mask.',
              );
            }
          } else {
            host.setStatus(
              'Note: no size/PNG found for the main mask — saving without the mask.',
            );
          }
        } catch (e) {
          host.setStatus(
            'Note: main mask failed ($e); saving without the mask.',
          );
        }
      }
      // (c) ONE combined animated-overlay pass (motion title/sticker +
      // keyframed overlay + tracked sticker). Skipped entirely when
      // none of them are set.
      host.checkExportCancelled();
      if (host.proTitle.trim().isNotEmpty ||
          host.proSticker.trim().isNotEmpty ||
          (host.trackPoints.isNotEmpty && host.trackSticker.trim().isNotEmpty)) {
        try {
          host.setStatus('Applying motion titles…');
          final ovOut = p.join(dir.path, 'pve_export_overlay_$stamp.mp4');
          final cmd = await host.buildOverlayCommand(
            dir: dir,
            stamp: stamp,
            input: out,
            output: ovOut,
            durationSec: exportDurSec,
          );
          if (cmd != null) {
            final res = await FfmpegService.run(cmd, intermediate: willPip || willTemplate);
            if (res.ok) {
              await advanceTo(ovOut);
            } else {
              host.setStatus(
                'Note: the motion title pass failed; saving without it.',
              );
            }
          }
        } catch (e) {
          host.setStatus(
            'Note: the motion title pass failed ($e); saving without it.',
          );
        }
      }

      // PIP (Phase 7): the inset IS composited for real in the export
      // ([pipOverlayFilter]) at the preset's position/scale when
      // opened via timeline handoff. SPLIT SCREEN stays deferred:
      // it needs a second concurrent video track, but this timeline
      // is a single sequential clip list — there is no second input
      // to composite (see the reel export header for the full reason).
      host.checkExportCancelled();
      if (host.fxPip && host.fxPipVideo.isNotEmpty) {
        final String pipOut = p.join(dir.path, 'pve_export_pip_$stamp.mp4');
        // v1.30.0: PIP trim + speed pre-pass (PipClipConfig). The
        // inset is trimmed and re-timed BEFORE the overlay
        // composite, so the existing snippet (position / scale /
        // mask / blend / keyframes) works unchanged on the trimmed
        // file. Guarded: a failed pre-pass keeps the original PIP.
        var pipInputPath = host.fxPipVideo;
        final bool pipTrimmed = host.pipTrimStartSec > 0.001 ||
            host.pipTrimEndSec > 0 ||
            (host.pipSpeed - 1.0).abs() > 0.001;
        if (pipTrimmed) {
          try {
            final trimCfg = PipClipConfig(
              filePath: host.fxPipVideo,
              trimStartSec: host.pipTrimStartSec,
              trimEndSec:
                  host.pipTrimEndSec > 0 ? host.pipTrimEndSec : 3600,
              speed: host.pipSpeed,
            );
            final pipTrimOut =
                p.join(dir.path, 'pve_pip_trim_$stamp.mp4');
            final hasPipAudio = await ReelExportService.probeHasAudio(
              File(host.fxPipVideo),
            );
            final String trimStart =
                trimCfg.trimStartSec.toStringAsFixed(3);
            final String trimEnd = trimCfg.trimEndSec.toStringAsFixed(3);
            final String trimSpeed =
                trimCfg.speed.toStringAsFixed(4);
            final String trimCmd = hasPipAudio
                ? '-y -i ${FfmpegService.q(host.fxPipVideo)} '
                    '-filter_complex "[0:v]trim=start=$trimStart:end=$trimEnd,'
                    'setpts=(PTS-STARTPTS)/$trimSpeed[vout];'
                    '${trimCfg.buildFfmpegAudioFilter(inputIndex: 0, outLabel: '[aout]')}" '
                    '-map "[vout]" -map "[aout]" -c:v libx264 -preset veryfast '
                    '-crf 23 -c:a aac -b:a 128k -movflags +faststart '
                    '${FfmpegService.q(pipTrimOut)}'
                : '-y -i ${FfmpegService.q(host.fxPipVideo)} '
                    '-vf "trim=start=$trimStart:end=$trimEnd,'
                    'setpts=(PTS-STARTPTS)/$trimSpeed" -an '
                    '-c:v libx264 -preset veryfast -crf 23 '
                    '-movflags +faststart ${FfmpegService.q(pipTrimOut)}';
            final tr = await FfmpegService.run(trimCmd, intermediate: true);
            if (tr.ok) {
              pipInputPath = pipTrimOut;
            } else {
              host.setStatus(
                'Note: PIP trim/speed failed; using the full PIP video.',
              );
            }
          } catch (e) {
            host.setStatus(
              'Note: PIP trim/speed failed ($e); using the full PIP video.',
            );
          }
        }
        // PIP position/scale: the long-standing defaults, or the
        // channel preset's settings when opened via timeline handoff
        // (Phase 7) — the inset is composited for real, never a
        // preview-only effect.
        // v1.3.0 (§6.11): opacity + circle mask. Completion fix
        // (user order 22 Nov 2026): blend modes + the full mask set
        // (shapes / linear / radial, feather, invert) via the
        // masked-blend chain in [_pipSnippetAdvanced]. The untouched
        // default (Normal + no mask + full opacity) still takes the
        // original stock snippet, byte-for-byte.
        final bool pipStock =
            host.pipBlend == 'normal' && host.pipMask == 'none' && host.pipOpacity >= 1;
        // Build 3 (Phase 3): PIP keyframes take their own graph
        // (position + opacity lerps, mask composed in). Blend
        // modes are not part of the keyframed graph in v1 — with
        // a blend chosen, the static advanced graph below runs
        // instead and the user is told.
        final bool pipKeyframed = host.pipKeyframes && host.pipBlend == 'normal';
        if (host.pipKeyframes && host.pipBlend != 'normal') {
          host.setStatus(
            'Note: PIP keyframes do not run with a blend mode — '
            'a static PIP with blend is being applied.',
          );
        }
        // v1.16.0 G2 (Motion M3): the PIP window — when the
        // inset is placed inside the timeline, the export gates
        // the overlay to [start, end) and shifts the inset input
        // by the start (-itsoffset below) so the inset's own 0
        // lands on the window start: the same window the stage
        // preview shows. A full window (the default) keeps the
        // historical command byte-for-byte.
        final pipWindow = TimelineMath.pipWindowIsFull(
          start: host.pipStartSec,
          end: host.pipEndSec,
          totalDur: exportDurSec,
        )
            ? null
            : TimelineMath.pipWindowClamp(
                start: host.pipStartSec,
                end: host.pipEndSec,
                totalDur: exportDurSec,
              );
        final String? pipEnable = pipWindow == null
            ? null
            : 'between(t,${pipWindow.start.toStringAsFixed(3)},'
                '${pipWindow.end.toStringAsFixed(3)})';
        String snippet;
        String? pipMaskPath;
        if (pipKeyframed) {
          final baseSize = await VideoExportService.probeVideoSize(File(out));
          final pipSize = await VideoExportService.probeVideoSize(
            File(pipInputPath),
          );
          if (baseSize == null || pipSize == null) {
            host.setStatus(
              'Note: no size found for PIP keyframes — '
              'a simple PIP is being applied.',
            );
            snippet = pipOverlayFilter(
              pipLabel: '[1:v]',
              position: host.pipPosition,
              pipScale: host.pipScale,
              margin: 24,
              outLabel: '[vout]',
              windowEnable: pipEnable,
            freeXNorm: host.pipFreePosActive ? host.pipFreeX : null,
            freeYNorm: host.pipFreePosActive ? host.pipFreeY : null,
            );
          } else {
            if (host.pipMask != 'none') {
              pipMaskPath = await host.renderPipMaskPng(
                dir: dir,
                stamp: stamp,
                width: pipSize.width,
                height: pipSize.height,
              );
            }
            // Same box math as _pipSnippetAdvanced (even dims,
            // clamped to the base).
            final s = host.pipScale.clamp(0.15, 0.5);
            var pw = ((pipSize.width * s) / 2).floor() * 2;
            var ph = ((pipSize.height * s) / 2).floor() * 2;
            if (pw > baseSize.width) pw = baseSize.width - (baseSize.width % 2);
            if (ph > baseSize.height) {
              ph = baseSize.height - (baseSize.height % 2);
            }
            if (pw < 2) pw = 2;
            if (ph < 2) ph = 2;
            snippet = keyframedPipFilter(
              baseLabel: '[0:v]',
              pipLabel: '[1:v]',
              track: KeyframeTrack(
                start: ProKeyframe(
                  timeSec: 0,
                  xNorm: host.pkStartX,
                  yNorm: host.pkStartY,
                  opacity: host.pkStartOpacity,
                ),
                end: ProKeyframe(
                  timeSec: exportDurSec,
                  xNorm: host.pkEndX,
                  yNorm: host.pkEndY,
                  opacity: host.pkEndOpacity,
                ),
              ),
              videoW: baseSize.width,
              videoH: baseSize.height,
              pipW: pw,
              pipH: ph,
              outLabel: '[vout]',
              easing: host.pkEasing,
              hasMask: pipMaskPath != null,
              windowEnable: pipEnable,
            );
          }
        } else if (pipStock) {
          snippet = pipOverlayFilter(
            pipLabel: '[1:v]',
            position: host.pipPosition,
            pipScale: host.pipScale,
            margin: 24,
            outLabel: '[vout]',
            windowEnable: pipEnable,
          freeXNorm: host.pipFreePosActive ? host.pipFreeX : null,
          freeYNorm: host.pipFreePosActive ? host.pipFreeY : null,
          );
        } else {
          final baseSize = await VideoExportService.probeVideoSize(File(out));
          final pipSize = await VideoExportService.probeVideoSize(
            File(pipInputPath),
          );
          if (baseSize == null || pipSize == null) {
            // Guarded fallback (FX-pass contract): without probed
            // geometry the advanced graph cannot be built, so the
            // stock composite runs and the user is told.
            host.setStatus(
              'Note: no size found for PIP blend/mask — '
              'a simple PIP is being applied.',
            );
            snippet = pipOverlayFilter(
              pipLabel: '[1:v]',
              position: host.pipPosition,
              pipScale: host.pipScale,
              margin: 24,
              outLabel: '[vout]',
              windowEnable: pipEnable,
            freeXNorm: host.pipFreePosActive ? host.pipFreeX : null,
            freeYNorm: host.pipFreePosActive ? host.pipFreeY : null,
            );
          } else {
            if (host.pipMask != 'none') {
              pipMaskPath = await host.renderPipMaskPng(
                dir: dir,
                stamp: stamp,
                width: pipSize.width,
                height: pipSize.height,
              );
            }
            snippet = host.pipSnippetAdvanced(
              base: baseSize,
              pip: pipSize,
              hasMask: pipMaskPath != null,
            );
          }
        }
        final StringBuffer pb = StringBuffer();
        pb.write('-y -i ');
        pb.write(FfmpegService.q(out));
        // v1.16.0 G2: with a PIP window, the inset input is
        // shifted by the window start so its own 0 lands on
        // the window start (pairs with the enable gate).
        if (pipWindow != null && pipWindow.start > 0.001) {
          pb.write(
            ' -itsoffset ${pipWindow.start.toStringAsFixed(3)}',
          );
        }
        pb.write(' -i ');
        pb.write(FfmpegService.q(pipInputPath));
        if (pipMaskPath != null) {
          // Build 3 termination fix: the mask PNG goes in as a
          // SINGLE frame, never looped — the alpha chain's
          // framesync filters (blend / alphamerge) repeat its last
          // frame for the whole inset, and a looped input never
          // reaches EOF, so blend would generate frames forever
          // (the main-mask render test hung 97 min on exactly
          // this). See mainClipMaskCommand's header note.
          pb.write(' -i ');
          pb.write(FfmpegService.q(pipMaskPath));
        }
        pb.write(' -filter_complex "');
        pb.write(snippet);
        pb.write('" -map "[vout]" -map 0:a? -c:v libx264 -preset veryfast ');
        pb.write('-crf 23 -c:a copy -movflags +faststart ');
        pb.write(FfmpegService.q(pipOut));
        final FfmpegResult pr = await FfmpegService.run(pb.toString(), intermediate: willTemplate);
        if (pr.ok) {
          await advanceTo(pipOut);
        }
      } else if (host.fxPip) {
        // PIP on but no inset video picked: the pass is skipped and
        // the user is told — never a fake PIP claim.
        host.setStatus(
          'Note: no PIP video chosen — saving without PIP.',
        );
      }

      // v2 news template + logo second pass (before gallery save).
      // The template frame is rendered by the same dart:ui renderer
      // the live view uses, so Urdu shaping stays correct. If the
      // pass fails, the clean export is saved instead of failing.
      //
      // v1.3.0 (§9): a 'nigraanFinal' HANDOFF project takes the
      // ANIMATED parity pass instead (both ribbons scroll, rotating
      // logo + flipping clock capsule — parity_template.dart), with
      // the Kasheeda font gate: no font, no template (a loud status,
      // never a fallback-font lookalike). The plain editor's live
      // design keeps the static pass; its ticker/clock note in the
      // News panel was updated accordingly.
      host.checkExportCancelled();
      if (host.newsEnabled) {
        var parityDone = false;
        if (host.projectTemplateKind == 'nigraanFinal' &&
            host.handoffProject != null &&
            host.handoffPreset != null) {
          final svc = const AssetDownloadService();
          final fontReady = await svc.ensureKasheedaFontReady(
            url: AppConfig.kasheedaFontUrl,
          );
          if (!fontReady) {
            host.setStatus(
              'Kasheeda font not found — the Final template was not applied, '
              'the clean video is being saved.',
            );
          } else {
            try {
              host.setStatus('Applying the Final template (animated)…');
              final size = await VideoExportService.probeVideoSize(File(out));
              if (size != null) {
                final effPreset = effectivePresetFor(
                  project: host.handoffProject!,
                  preset: host.handoffPreset!,
                );
                final assets = await renderParityAssets(
                  preset: effPreset,
                  dir: dir,
                  width: size.width,
                  height: size.height,
                  now: DateTime.now(),
                  fontReady: fontReady,
                );
                String? movPath;
                String? framesDir;
                String? stillPath;
                // Bugs 3+4 (R3-1): the cached .mov is consulted
                // ONLY when no user logo was picked — a picked
                // logo used to lose to the mov leg.
                final mov = host.news.logoPath == null
                    ? await svc.cachedLogoMov()
                    : null;
                if (mov != null) {
                  movPath = mov.path;
                } else if (host.news.logoPath != null &&
                    await File(host.news.logoPath!).exists()) {
                  // Logo parity (user spec 22 Nov 2026): a user-imported
                  // logo ROTATES in 3D exactly like the channel logo —
                  // generate its loop frames the same way the reel
                  // export does; the still is only a fallback.
                  // Bugs 3+4: parts dispatch + the Logo panel's
                  // cube settings (faces / tilt / speed /
                  // direction / pedestal) instead of
                  // default-only generateFrames.
                  try {
                    if (logoPartsAnimateAsParts(
                      effPreset.logoParts,
                      effPreset.logoPartsScene,
                    )) {
                      var stamp = 'nosrc';
                      try {
                        final stat =
                            File(host.news.logoPath!).statSync();
                        stamp =
                            '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
                      } catch (_) {}
                      final key = logoLoopCacheKey(
                        logoFile: File(host.news.logoPath!),
                        variant: logoPartsVariantKey(
                          sourceStamp: stamp,
                          parts: effPreset.logoParts,
                          scene: effPreset.logoPartsScene,
                        ),
                      );
                      final dirFrames = Directory(
                        p.join(dir.path, 'logo_loop_$key'),
                      );
                      await LogoPartsService.generatePartsFrames(
                        parts: effPreset.logoParts,
                        outDir: dirFrames,
                        scene: effPreset.logoPartsScene,
                      );
                      framesDir = dirFrames.path;
                    } else {
                      final key = logoLoopCacheKey(
                        logoFile: File(host.news.logoPath!),
                        variant: logoCubeVariantKey(
                          facePaths: effPreset.logoCubeFacePaths,
                          speedSec: effPreset.logoCubeSpeedSec,
                          clockwise:
                              effPreset.logoCubeDirection != 'ccw',
                          tiltX: effPreset.logoCubeTilt,
                          pedestal: effPreset.logoCubePedestal,
                        ),
                      );
                      final dirFrames = Directory(
                        p.join(dir.path, 'logo_loop_$key'),
                      );
                      await LogoLoopService.generateFrames(
                        logoFile: File(host.news.logoPath!),
                        outDir: dirFrames,
                        facePaths: effPreset.logoCubeFacePaths,
                        tiltX: effPreset.logoCubeTilt,
                        speedSec: effPreset.logoCubeSpeedSec,
                        clockwise:
                            effPreset.logoCubeDirection != 'ccw',
                        pedestal: effPreset.logoCubePedestal,
                      );
                      framesDir = dirFrames.path;
                    }
                  } catch (_) {
                    stillPath = host.news.logoPath;
                  }
                }
                // final3 default logo (demo v4): the user's
                // green-screen rotating-cube video — only when no
                // user logo was picked (a picked logo keeps its
                // generated-frames behaviour) and no .mov won
                // either. Missing bundle → null → the existing
                // path (fail soft).
                String? gsPath;
                if (effPreset.finalIs3Ribbon &&
                    host.news.logoPath == null &&
                    movPath == null &&
                    framesDir == null &&
                    stillPath == null) {
                  final gs = await svc.ensureLogoGsFile();
                  gsPath = gs?.path;
                }
                // Hotfix (audit C3): the mov's ping-pong is
                // pre-rendered as ONE finite cycle file; the
                // parity graph only loops that file (the
                // in-graph reverse over the infinite mov input
                // is gone). Skipped when the green-screen
                // source won; a failed render leaves the graph
                // to the frames/still sources above.
                String? pingPongPath;
                if (movPath != null && gsPath == null) {
                  pingPongPath =
                      await FfmpegService.prepareLogoPingPongCycle(
                    movPath: movPath,
                    outputPath:
                        p.join(dir.path, 'pve_logo_cycle_$stamp.mov'),
                    cropW: kParityLogoCropW,
                    cropH: kParityLogoCropH,
                    cropX: kParityLogoCropX,
                    cropY: kParityLogoCropY,
                  );
                }
                String? clockFont;
                final dejaVu = await svc.ensureDejaVuFile();
                clockFont = dejaVu?.path ?? FfmpegService.findFontFile();
                final parityOut = p.join(
                  dir.path,
                  'pve_export_parity_$stamp.mp4',
                );
                final cmd = buildParityTemplateCommand(
                  input: out,
                  output: parityOut,
                  assets: assets,
                  logoGsPath: gsPath,
                  logoPingPongPath: pingPongPath,
                  logoFramesDir: framesDir,
                  logoStillPng: stillPath,
                  clockFontFile: clockFont,
                  exportStart: DateTime.now(),
                  videoBitrateKbps: null,
                );
                final res = await FfmpegService.run(cmd);
                if (res.ok) {
                  await advanceTo(parityOut);
                  parityDone = true;
                } else {
                  host.setStatus(
                    'Note: the animated template failed, static '
                    'is being tried from the template.',
                  );
                }
              }
            } catch (e) {
              host.setStatus(
                'Note: the animated template failed ($e), static '
                'is being tried from the template.',
              );
            }
          }
        }
        if (!parityDone) {
          final useNews =
              host.news.breakingHeadline.trim().isNotEmpty ||
              host.news.lowerTitle.trim().isNotEmpty ||
              host.news.lowerSubtitle.trim().isNotEmpty ||
              host.news.tickerText.trim().isNotEmpty;
          String? templatePng;
          if (useNews) {
            host.setStatus('Applying news template…');
            // Timeline handoff (Phase 7): render the PROJECT's template
            // kind (nigraanFinal / breaking / classic) from its preset
            // instead of the live design, with the logo left out of the
            // PNG (the static logo comes from the overlay pass below,
            // as before). The plain editor keeps the live render.
            final tplFile = await renderLiveTemplateImage(
              template: host.news,
              tickerPx: 0,
              tickerAtStart: true,
              now: DateTime.now(),
              dir: dir,
              templateKind: host.projectTemplateKind ?? 'live',
              preset: host.handoffPreset,
              breakingTemplate:
                  host.projectTemplateKind == 'breaking' &&
                      host.handoffProject != null &&
                      host.handoffPreset != null
                  ? BreakingTemplate.fromProject(
                      host.handoffProject!,
                      host.handoffPreset!,
                    )
                  : null,
              includeLogo: host.handoffPreset == null,
              includeIntroMarker: host.handoffPreset == null,
            );
            templatePng = tplFile.path;
          }
          String? logoPath;
          final pickedLogo = host.news.logoPath;
          if (pickedLogo != null && await File(pickedLogo).exists()) {
            logoPath = pickedLogo;
          }
          final templated = p.join(dir.path, 'pve_export_templated_$stamp.mp4');
          final overlayCmd = FfmpegService.overlayPassCommand(
            input: out,
            templatePngPath: templatePng,
            logoPath: logoPath,
            logoPosition: host.news.logoPosition.name,
            output: templated,
          );
          if (overlayCmd != null) {
            final res = await FfmpegService.run(overlayCmd);
            if (!res.ok) {
              host.setStatus(
                'Note: the news template pass failed; the clean video is being saved.',
              );
            } else {
              await advanceTo(templated);
            }
          }
        }
      }

      // v1.3.0 (§6.1): intro / outro attach slots — the picked
      // videos are normalised to the export's own dims and joined
      // with the concat demuxer (intro first, outro last). Guarded:
      // a failed attach keeps the unattached export.
      if (host.introClipPath != null || host.outroClipPath != null) {
        try {
          final size = await VideoExportService.probeVideoSize(File(out));
          if (size != null) {
            final segments = <String>[];
            Future<String?> attach(String path, String tag) async {
              final hasAudio = await ReelExportService.probeHasAudio(
                File(path),
              );
              final norm = p.join(dir.path, 'attach_${tag}_$stamp.mp4');
              final res = await FfmpegService.run(
                FfmpegService.normalizeWithAudioCommand(
                  input: path,
                  trimStart: 0,
                  trimEnd: 3600,
                  width: size.width,
                  height: size.height,
                  output: norm,
                  addSilentAudio: !hasAudio,
                ),
              );
              return res.ok ? norm : null;
            }

            if (host.introClipPath != null) {
              final n = await attach(host.introClipPath!, 'intro');
              if (n != null) segments.add(n);
            }
            segments.add(out);
            if (host.outroClipPath != null) {
              final n = await attach(host.outroClipPath!, 'outro');
              if (n != null) segments.add(n);
            }
            if (segments.length > 1) {
              host.setStatus('Adding intro/outro…');
              final listFile = p.join(dir.path, 'attach_$stamp.txt');
              await File(listFile).writeAsString(
                segments
                    .map((f) => "file '${f.replaceAll("'", "'\\''")}'")
                    .join('\n'),
              );
              final joined = p.join(dir.path, 'pve_export_joined_$stamp.mp4');
              final res = await FfmpegService.run(
                FfmpegService.concatCommand(listFile: listFile, output: joined),
              );
              if (res.ok) {
                await advanceTo(joined);
              } else {
                host.setStatus(
                  'Note: intro/outro attach failed; saving without it.',
                );
              }
            }
          }
        } catch (e) {
          host.setStatus(
            'Note: intro/outro attach failed ($e); saving without it.',
          );
        }
      }

      // v1.30.0: H.265 (HEVC) export — the codec chosen in the
      // export dialog. Runs LAST, re-encoding the finished video
      // through the hardware encoder; the probe inside
      // HevcHardwareExporter gates it (Android-only) and any
      // failure falls back to H.264 automatically, so a failed
      // HEVC attempt never loses the export — the H.264 file is
      // saved instead, with an honest note.
      host.checkExportCancelled();
      if (host.exportCodec == 'h265') {
        try {
          host.setStatus('Exporting H.265 (HEVC)…');
          final hevcOut = p.join(dir.path, 'pve_export_hevc_$stamp.mp4');
          final res = await HevcHardwareExporter.exportVideo(
            inputPath: out,
            outputPath: hevcOut,
            bitrateKbps: ExportSettings.hevcBitrateKbps(host.fxQuality),
          );
          if (res.success) {
            await advanceTo(hevcOut);
            host.setStatus(res.userMessage);
          } else {
            host.setStatus(
              'Note: H.265 export failed (${res.userMessage}); '
              'saving the H.264 video.',
            );
          }
        } catch (e) {
          host.setStatus(
            'Note: H.265 export failed ($e); saving the H.264 video.',
          );
        }
      }

      host.checkExportCancelled();
      if (!await Gal.hasAccess()) {
        if (!await Gal.requestAccess()) {
          throw Exception('Gallery access was denied.');
        }
      }
      await Gal.putVideo(out);
      host.setStatus('Saved to gallery: ${p.basename(out)}');
      // v1.13.0 (user order 2026-11-25): export ads AFTER the
      // completed export — this is the export's ONLY ad call,
      // and it sits after the gallery save inside the try that
      // rethrows on any failure, so a failed / cancelled export
      // never reaches it. (The old code fired one interstitial
      // here for every quality AND, since v1.4.0, two more
      // before the render at 1080p+; both timings are replaced
      // by this single post-completion sequence.) Counts via
      // the shared mapping: 720p → 1, 1080p / 4K → 2
      // back-to-back. Pro users are suppressed inside
      // showExportAds (point #10). Fired unawaited — the export
      // is done; the completion snackbar below must not wait on
      // an ad.
      unawaited(
        UnityAdsService.showExportAds(
          UnityAdsService.exportAdCountForQuality(host.fxQuality),
        ),
      );
      final exportCtx = host.context;
      if (exportCtx.mounted) {
        // Build 3 (Phase 3, PRO-SPEC point 22): the saved video
        // can be shared straight from the completion snackbar.
        ScaffoldMessenger.of(exportCtx).showSnackBar(
          SnackBar(
            content: const Text('Video saved to gallery.'),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Share',
              onPressed: () => unawaited(
                SharePlus.instance.share(
                  ShareParams(files: [XFile(out)]),
                ),
              ),
            ),
          ),
        );
      }
    } catch (e) {
      rethrow;
    }
  }

  /// v1.16.0 G3 (A23): clip disable — for the duration of ONE
  /// export, every disabled clip is swapped for a generated
  /// black+silent stand-in of the same effective duration (its
  /// timeline space is preserved; its picture and sound are
  /// gone). Returns a restore closure that puts the user's
  /// original clips back, or null when nothing was swapped.
  /// Guarded per clip: a stand-in that fails to generate keeps
  /// that clip's original file — an export never breaks over
  /// a disabled clip.
  Future<void Function()?> _swapDisabledClips() async {
    final idx = <int>[
      for (var i = 0; i < host.clips.length; i++)
        if (host.clips[i].disabled) i,
    ];
    if (idx.isEmpty) return null;
    final originals = <int, VideoClip>{};
    try {
      final dir = await host.workDir();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      for (final i in idx) {
        final c = host.clips[i];
        final out = p.join(dir.path, 'disabled_${stamp}_$i.mp4');
        final ar = c.aspectRatio <= 0 ? 16 / 9 : c.aspectRatio;
        final h = ((1280 / ar) / 2).round() * 2;
        final res = await FfmpegService.run(
          FfmpegService.blackClipCommand(
            durationSec: c.effectiveDuration,
            width: 1280,
            height: h < 2 ? 2 : h,
            fps: host.exportFps,
            output: out,
          ),
        );
        if (!res.ok) continue;
        originals[i] = c;
        host.clips[i] = VideoClip(
          File(out),
          Duration(milliseconds: (c.effectiveDuration * 1000).round()),
          c.aspectRatio,
        );
      }
    } catch (_) {
      // Guarded: whatever was swapped is restored by the caller.
    }
    if (originals.isEmpty) return null;
    return () {
      originals.forEach((i, c) {
        if (i < host.clips.length) host.clips[i] = c;
      });
    };
  }

  Future<void> export() async {
    if (host.clips.isEmpty) {
      host.setStatus('Add at least one video first.');
      return;
    }
    if (host.busy) return;
    // Export settings live at the export step now (one-build):
    // the user confirms quality + frame rate here, CapCut-style,
    // before the render starts. v1.3.0: when the AppBar pill
    // already set them, the dialog is skipped. Build 3: the
    // dialog now carries the frame rate too (24/30/60).
    if (!host.qualityPicked) {
      final ok = await host.pickExportSettings();
      if (ok != true || !host.mounted) return;
    }
    // v1.13.0 (user order 2026-11-25): the v1.4.0 pre-render
    // double-ad gate is GONE. Export ads now run ONLY after a
    // completed export (see the post-save call in _exportInner):
    // 720p → 1 interstitial, 1080p / 4K → 2 back-to-back, and a
    // failed / cancelled export shows no ad at all. Pro users
    // are suppressed centrally in the ad service (point #10), so
    // no Pro check is needed here either.
    host.update(() {
      host.busy = true;
      host.exporting = true;
      host.exportCancelRequested = false;
      host.status = 'Exporting…';
    });
    // Build 10 (7D): this call's one quality step-down retry.
    var stepDownUsed = false;
    // v1.16.0 G3 (A23): disabled clips render as black+silent
    // stand-ins for this export only (restored in the finally).
    final restoreDisabled = await _swapDisabledClips();
    try {
      // Hotfix (audit C4): mark the export window — if the
      // process dies mid-encode, the next launch reports the
      // death (reason + timestamp) via ExportDeathWatcher.
      await ExportDeathWatcher.markExportStarted();
      // Phase 0 pre-run discipline: no zombie ffmpeg session from
      // an earlier abandoned run competes with this export.
      await FfmpegService.prepareForNewRun();
      host.captionDrawtextFallback = false;
      await _exportInner();
    } catch (e) {
      final msg = e.toString().toLowerCase();
      final subFail =
          msg.contains('subtitle') ||
          msg.contains('no such filter') ||
          msg.contains('libass');
      if (host.exportCancelRequested || e is ExportCancelled) {
        // Phase 0: a user cancel is not a failure.
        host.setStatus('Export cancelled.');
      } else if (host.captions.isNotEmpty &&
          subFail &&
          !CaptionService.containsArabicInSegments(host.captions)) {
        host.setStatus('Subtitles filter failed, retrying with text captions…');
        host.captionDrawtextFallback = true;
        try {
          await _exportInner();
        } catch (e2) {
          if (host.exportCancelRequested || e2 is ExportCancelled) {
            host.setStatus('Export cancelled.');
          } else {
            host.setStatus('Export failed: $e2');
          }
        }
      } else if (!stepDownUsed &&
          host.fxQuality > 0 &&
          looksLikeEncodeFailure(e)) {
        // Build 10 (7D): the fallback chain's editor rung —
        // an encode that died (classically OOM at 1080p/4K on
        // a weak phone) gets ONE automatic retry one quality
        // notch lower instead of a dead end. The user's chosen
        // quality is restored afterwards: the setting is not
        // silently changed, only this render stepped down.
        stepDownUsed = true;
        final originalQuality = host.fxQuality;
        host.fxQuality = originalQuality - 1;
        host.setStatus(
          'Export failed — lowering the quality and retrying '
          'in progress…',
        );
        try {
          await _exportInner();
        } catch (e2) {
          if (host.exportCancelRequested || e2 is ExportCancelled) {
            host.setStatus('Export cancelled.');
          } else {
            host.setStatus('Export failed: $e2');
          }
        } finally {
          host.fxQuality = originalQuality;
        }
      } else {
        host.setStatus('Export failed: $e');
      }
    } finally {
      // v1.16.0 G3: the disabled-clip stand-ins never persist —
      // the user's original clips come back whatever happened.
      restoreDisabled?.call();
      // Hotfix (audit C4): any graceful end (success, failure,
      // cancel) closes the export window — a marker that
      // survives to the next launch means the process died.
      unawaited(ExportDeathWatcher.markExportFinished());
      // Phase 0 sweep: this finally was an UNGUARDED setState —
      // leaving the screen mid-export made it throw on completion.
      if (host.mounted) {
        host.update(() {
          host.busy = false;
          host.exporting = false;
        });
      }
    }
  }
}
