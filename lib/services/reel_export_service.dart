/// Real FFmpeg reel export for News Studio (Phase 7).
///
/// ONE 720×1280 (or 1080p / 4K) 30 fps reel, composed from the news
/// project in this order:
///
///   clips (normalised + cut-joined)
///     → voiceover mix (clip audio ducked under the Gemini voiceover)
///     → chroma-key pass (preset sensitivity + background)
///     → template overlay (for 'nigraanFinal': the v1.3.0 ANIMATED
///       parity pass — both ribbons scroll, rotating logo + flipping
///       clock capsule, see lib/live/parity_template.dart; other
///       kinds: the 3-ribbon / breaking / classic PNG from
///       `renderLiveTemplateImage`, logo left OUT of the PNG)
///     → rotating-logo overlay (ping-ponged mov, or generated
///       frames) — SKIPPED for 'nigraanFinal' (the parity pass
///       already carries the logo + capsule)
///     → watermark overlay (Phase 8: preset toggle/position/size —
///       skipped entirely when the preset's watermark is off)
///     → intro/outro assembly (10 s intro prepended, 3 s outro card —
///       the branding end card with the channel's real social handles
///       when the preset has any, else the template frame)
///     → karaoke caption burn-in (styled ASS first, drawtext fallback)
///     → gallery save.
///
/// Every step that can be skipped is skipped with a NOTE, never a
/// crash and never a fake claim: a missing intro file means "intro
/// ke baghair export", a missing voiceover means "voiceover ke
/// baghair", a failed caption burn-in means "captions ke baghair" —
/// the notes travel back in [ReelExportResult.notes] and the UI shows
/// them. A step that MUST work (clip normalise/join, template
/// overlay) fails the export with a clear error instead.
///
/// On-device verification limits (honest): actual FFmpeg runs,
/// ExoPlayer playback and the ProRes decoder path need a real device
/// — the VM has none. What IS verified here without a device: every
/// filter graph / command string (unit tests), the PNG renders, and
/// the logo-frame generation.
///
/// What this export deliberately does NOT do (documented, not fake):
/// - Scrolling tickers: SINCE v1.3.0 the 'nigraanFinal' template
///   DOES scroll — both bottom ribbons animate in the export via
///   the parity pass (lib/live/parity_template.dart), matching the
///   real Nigraan videos. The BREAKING / CLASSIC kinds still use
///   one static PNG per export (their ribbons are headline strips,
///   pinned at their start — the export screen says so plainly).
///   Within the parity pass, the OPTIONAL top ribbon (off in the
///   parity preset) is drawn as a still layer — it does not scroll.
/// - Clip joins: a hard-cut concat by default; since v1.5.1
///   (fix #52) a project that picked a Library Transition joins
///   its clips with that recipe's xfade chain instead (falling
///   back to the concat, with a note, on any failure).
/// - No split screen (EXPLICITLY DEFERRED, Phase 7): split screen
///   needs a SECOND concurrent video track (two clips side by side
///   on the same timeline), but the editor timeline is a single
///   sequential clip list (normalise → concat) with no multi-input
///   track model — there is no second input to composite. PIP works
///   because its inset is one extra picked video overlaid on the
///   finished timeline, not a second timeline track. Split screen
///   stays deferred until the timeline gains a second video track.
/// - No 2K / H.265 (Phase 9 decision): H.265 needs a device codec
///   check (MediaCodec query) that cannot run on this VM and has no
///   test seam yet — the encoder stays libx264 (H.264). The three
///   offered qualities are the three the pipeline is tested for.
///
/// Phase 9 additions (see `lib/services/export_settings.dart`):
/// export settings (quality / fps / bitrate / audio / aspect) are
/// REAL values threaded into every encoding pass; progress is
/// per-stage from the live ffmpeg statistics callback; the result
/// names the failed step; the clip cap (20) is enforced; the
/// pipeline stays file-based/streaming (paths only, no video bytes
/// in Dart memory).
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app_config.dart';
import '../live/news_template.dart';
import '../live/parity_template.dart';
import 'asset_download_service.dart';
import 'caption_service.dart';
import 'caption_styles.dart';
import 'export_death_watcher.dart';
import 'export_settings.dart';
import 'ffmpeg_service.dart';
import 'font_registry.dart';
import 'library_service.dart';
import 'fx_pack.dart';
import 'logo_key_service.dart';
import '../news/logo_parts.dart';
import 'logo_loop_service.dart';
import 'logo_maker_export_service.dart';
import 'logo_reveal_intro_service.dart';
import 'logo_parts_service.dart';
import 'user_font_service.dart';
import 'pro_editor.dart';
import 'video_export_service.dart';
import '../news/breaking_templates.dart';
import '../news/channel_preset.dart';
import '../news/element_override.dart';
import '../news/news_project.dart';
import '../news/widgets/reporter_overlay.dart';
import '../news/widgets/template_media_preview.dart' show isPhotoMediaPath;
import '../news/project_handoff.dart';
import '../news/watermark.dart';

/// Bug 2: thrown by [_runStage] when a stage's ffmpeg run reports
/// cancelled, so a killed export unwinds to the cancelled result
/// instead of a generic "stage failed" — and instead of falling
/// through to a fallback stage that would keep encoding. The
/// helpers' local catches rethrow it; [exportReel]'s outer catch
/// turns it into the cancelled [ReelExportResult].
class _ExportCancelled implements Exception {
  const _ExportCancelled();
}

/// Result of one reel export.
class ReelExportResult {
  const ReelExportResult({
    required this.success,
    this.outputPath,
    this.error,
    this.notes = const [],
    this.failedStep,
  });

  final bool success;

  /// Gallery-saved MP4 path, when [success] is true.
  final String? outputPath;

  /// Human-readable failure reason, when [success] is false.
  final String? error;

  /// Honest notes about skipped steps ("intro ke baghair export…").
  /// Shown on screen; never hidden.
  final List<String> notes;

  /// Which pipeline step failed, when [success] is false
  /// (Phase 9: 'Preparing clips', 'Joining clips', 'Gallery
  /// save karna'…). The export screen shows it and offers a retry.
  final String? failedStep;
}

/// Intro asset state, for the export card (never a fake "intro added").
enum IntroAvailability {
  /// Cached on the device — the export will prepend it.
  ready,

  /// Not cached yet, but a download URL IS configured — the card
  /// offers a real download.
  notDownloaded,

  /// No download URL configured at all (not hosted yet) — the export
  /// runs without an intro and says so.
  notHosted,
}

class ReelExportService {
  /// Quality selector used by the export card: 0 = 720p, 1 = 1080p,
  /// 2 = 4K (2160p). Pure — unit-tested.
  static VideoExportQuality qualityFor(int quality) =>
      switch (quality.clamp(0, 2)) {
        1 => VideoExportQuality.p1080,
        2 => VideoExportQuality.p2160,
        _ => VideoExportQuality.p720,
      };

  /// Reel frame size for [quality] (always 9:16 portrait).
  static (int, int) reelDims(int quality) {
    final dims = FfmpegService.exportDims('9:16', quality.clamp(0, 2));
    return dims ?? (720, 1280);
  }

  /// Runs one FFmpeg command, mapping its live statistics progress
  /// (0..1 within the command) into the stage's [from]..[to] range.
  /// [expectedMs] is the duration this command processes; null means
  /// "no live sub-progress — report the stage end when the command
  /// finishes". The statistics callback inside [FfmpegService.run]
  /// is the real ffmpeg progress stream (time processed / expected
  /// duration) — Phase 9 wires it per stage instead of only
  /// reporting stage fractions.
  static Future<FfmpegResult> _runStage(
    String command,
    double from,
    double to, {
    int? expectedMs,
    void Function(double progress)? onProgress,
    // Export-speed: true when this stage's output is re-encoded
    // by a later stage of the same export (see
    // FfmpegService.applyEncodePolicy). The final encode of an
    // export always passes false.
    bool intermediate = false,
  }) async {
    final res = await FfmpegService.run(
      command,
      expectedMs: expectedMs,
      intermediate: intermediate,
      onProgress: expectedMs == null
          ? null
          : (p) => onProgress?.call(from + p * (to - from)),
    );
    // Bug 2: a killed stage is a CANCEL, not a failure — throw
    // so the export unwinds to the cancelled result (the
    // helpers' catches rethrow this; exportReel's outer catch
    // reports it). Never a generic '!res.ok' failure, never a
    // fallback stage that keeps encoding a dead export.
    if (res.cancelled) throw const _ExportCancelled();
    onProgress?.call(to);
    return res;
  }

  /// Reel duration estimate in ms for progress mapping + the size
  /// estimate: the voiceover length when known (the reel is cut to
  /// the voiceover), else the last subtitle end, else null (stage
  /// fractions only — never a fabricated duration).
  static int? _estimatedReelMs(NewsProject project) {
    final vo = project.voiceoverDurationSec;
    if (vo != null && vo > 0) return (vo * 1000).round();
    double last = 0;
    for (final s in project.subtitles) {
      if (s.endSec > last) last = s.endSec;
    }
    if (last > 0) return (last * 1000).round();
    return null;
  }

  /// Public seam for the export screen's size estimate: the reel
  /// duration in seconds (voiceover, else subtitles), or null when
  /// unknown.
  static double? estimatedDurationSec(NewsProject project) {
    final ms = _estimatedReelMs(project);
    return ms == null ? null : ms / 1000;
  }

  /// True when [video] has an audio stream (ffprobe). False on any
  /// probe failure — callers then treat the video as silent (the
  /// voiceover becomes the only audio track).
  static Future<bool> probeHasAudio(File video) async {
    try {
      final session = await FFprobeKit.getMediaInformation(video.path);
      final streams = session.getMediaInformation()?.getStreams();
      if (streams == null) return false;
      for (final s in streams) {
        if (s.getType() == 'audio') return true;
      }
    } catch (_) {}
    return false;
  }

  /// Intro state for the export card (cache check only, no download).
  static Future<IntroAvailability> introState({
    AssetDownloadService? assetService,
  }) async {
    final svc = assetService ?? const AssetDownloadService();
    try {
      final cached =
          await svc.cachedFile(AssetDownloadService.introFileName);
      if (cached != null) return IntroAvailability.ready;
    } catch (_) {}
    if (AppConfig.nigraanIntroUrl.trim().isEmpty) {
      return IntroAvailability.notHosted;
    }
    return IntroAvailability.notDownloaded;
  }

  /// The styled ASS for the project's subtitles, using the project's
  /// own caption style + controls (the same builder the Caption
  /// Studio uses — `CaptionService.buildStyledAss`). Null when the
  /// project has no subtitle lines.
  static String? styledAssForProject({
    required NewsProject project,
    required int playResX,
    required int playResY,
  }) {
    if (project.subtitles.isEmpty) return null;
    final segments = captionSegmentsFromSubtitles(project.subtitles);
    return CaptionService.buildStyledAss(
      segments,
      StudioCaptionStyles.byId(project.captionStyleId),
      position: project.captionPosition,
      size: project.captionSize,
      highlightColor: project.captionHighlight,
      fontFamily:
          CaptionFonts.byId(project.captionFontId).family ?? 'Arial',
      playResX: playResX,
      playResY: playResY,
      outline: project.captionOutline,
      shadow: project.captionShadow,
      background: project.captionBackground,
      dualLanguage: project.captionDualLanguage,
    );
  }

  /// Exports [project] with [preset] as one reel. See the file header
  /// for the pipeline. [onProgress] fires 0..1; [onStep] reports the
  /// current stage in the UI status line. [workDirOverride] is a test
  /// seam (a temp dir); production passes none.
  ///
  /// Phase 9 — [settings] carries the export screen's REAL choices
  /// (quality / fps / bitrate / audio / aspect). When null, [quality]
  /// builds the Phase 7 defaults (30 fps, CRF 23, 9:16). Progress is
  /// PER-STAGE and live: each FFmpeg run reports its real statistics
  /// progress (time processed / expected duration) mapped into that
  /// stage's range — the statistics callback is the hook that
  /// already existed in [FfmpegService.run]; what Phase 9 adds is
  /// wiring it per stage with a real expected duration (the clip's
  /// probed duration for normalise, the reel's estimated duration
  /// otherwise). When a duration cannot be probed (ffprobe fails),
  /// that stage reports only its start/end fractions — never a
  /// fabricated smooth bar.
  static Future<ReelExportResult> exportReel({
    required NewsProject project,
    required ChannelPreset preset,
    int quality = 0,
    ExportSettings? settings,
    void Function(double progress)? onProgress,
    void Function(String step)? onStep,
    Directory? workDirOverride,
    AssetDownloadService? assetService,
    // Phase 9 — cancellation: the export screen sets this when the
    // user taps Cancel. Checked between stages (and before each
    // clip); the in-flight ffmpeg pass is cancelled separately via
    // `FfmpegService.cancel()`.
    bool Function()? isCancelled,
    // Bug 2 — single-flight guard: true only when called through
    // [NewsExportManager], which already single-flights. A direct
    // call while a manager-owned export is running is refused
    // instead of starting a second run that would kill the first.
    bool managerOwned = false,
  }) async {
    final notes = <String>[];
    final effectiveSettings =
        settings ?? ExportSettings(quality: quality);
    void step(String s, double p) {
      onStep?.call(s);
      onProgress?.call(p);
    }

    /// Non-null when the user cancelled (checked between stages).
    ReelExportResult? cancelledResult() {
      if (isCancelled?.call() != true) return null;
      return ReelExportResult(
        success: false,
        error: 'Export cancelled.',
        failedStep: 'Export (cancel)',
        notes: notes,
      );
    }

    // Runs one FFmpeg command, mapping its live statistics progress
    // (0..1 within the command) into the stage's [from]..[to]
    // range. See [_runStage].
    Future<FfmpegResult> runStage(
      String command,
      double from,
      double to, {
      int? expectedMs,
      bool intermediate = false,
    }) =>
        _runStage(
          command,
          from,
          to,
          expectedMs: expectedMs,
          intermediate: intermediate,
          onProgress: onProgress,
        );

    // Export-speed (v1.28.0 audit): when the project has
    // subtitles, step 7 burns captions LAST, so every video
    // stage before it is an intermediate whose output is
    // re-encoded once more — those stages run at the ultrafast
    // preset (same CRF 23, same thread cap) instead of
    // veryfast. Measured ~1.5x per intermediate pass with no
    // visible quality change in the final file. When there are
    // no subtitles there is no guaranteed later encode, so
    // every stage keeps the historical veryfast preset.
    final bool fastIntermediates = project.subtitles.isNotEmpty;

    // Validate BEFORE touching path_provider, so a bad project fails
    // cleanly even in a plain unit test.
    final handoff = buildHandoff(project: project, preset: preset);
    if (handoff.clipPaths.isEmpty) {
      return ReelExportResult(
        success: false,
        error: 'No clips — add clips first.',
        failedStep: 'Preparing clips',
        notes: handoff.droppedClipPaths.isEmpty
            ? const []
            : [
                '${handoff.droppedClipPaths.length} clip file(s) not found.',
              ],
      );
    }
    if (handoff.droppedClipPaths.isNotEmpty) {
      notes.add(
        '${handoff.droppedClipPaths.length} clip file(s) not found — '
        'exporting without them.',
      );
    }
    if (handoff.cappedClipCount > 0) {
      notes.add(
        '${handoff.cappedClipCount} clip(s) exceeded the 20-clip limit '
        '— the first 20 are being exported.',
      );
    }
    final cancelledBeforeStart = cancelledResult();
    if (cancelledBeforeStart != null) return cancelledBeforeStart;

    // Bug 2 — guard the entry: a manager-owned export is already
    // running, so a second direct call is refused instead of
    // reaching prepareForNewRun() and killing the first run.
    // (The manager itself passes managerOwned: true and never
    // reaches this branch; its own single-flight returns the
    // in-flight future instead.)
    if (!managerOwned && FfmpegService.newsExportRunning) {
      return ReelExportResult(
        success: false,
        error: 'An export is already running — wait for it to finish.',
        failedStep: 'Export',
        notes: notes,
      );
    }

    try {
      final (w, h) = effectiveSettings.dims;
      final q = qualityFor(effectiveSettings.quality);
      final dir = workDirOverride ?? await _workDir();
      // Phase 0 pre-run discipline: cancel any ffmpeg session a
      // previous (crashed/abandoned) export left behind — the
      // registry in FfmpegService now tracks them all — and sweep
      // this work dir's stale scratch outputs from older runs
      // (this run's own files are fresh and never touched).
      // Hotfix (audit C4): mark the export window — if the
      // process dies mid-encode, the next launch reports the
      // death (reason + timestamp) via ExportDeathWatcher. The
      // finally at the end of this method clears the mark on
      // every graceful end.
      await ExportDeathWatcher.markExportStarted();
      await FfmpegService.prepareForNewRun();
      await FfmpegService.cleanStaleTempFiles(
        dir,
        prefixes: const ['reel_'],
      );
      final stamp = DateTime.now().millisecondsSinceEpoch;
      var out = p.join(dir.path, 'reel_export_$stamp.mp4');

      // Hotfix (export-crash audit C5): stage-output handoff —
      // same rule as the Video Editor's export: every stage
      // used to KEEP its input file, so a long export held a
      // full extra video copy per stage in the temp dir (disk +
      // page-cache pressure in the encode's own process).
      // advanceTo moves [out] to the stage's output and deletes
      // the previous stage's file; discardIntermediates frees a
      // consumed group (the normalize files after the join).
      // Only files inside this export's own work dir are ever
      // deleted — user media lives elsewhere, never touched.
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

      // Reel duration estimate for progress mapping: the voiceover
      // length when known (the reel is cut to the voiceover), else
      // the last subtitle end, else null (stage fractions only).
      final reelMs = _estimatedReelMs(project);

      // Kasheeda for the template renderer. v1.3.0 (§9 criterion
      // 7): the font ships BUNDLED with the app (cache → bundle →
      // download URL, in that order). For the Final template a
      // missing font FAILS the export loudly — the real template's
      // Urdu IS Kasheeda, and a silent system-font fallback would
      // ship a lookalike. Other kinds keep the best-effort path.
      final fontReady =
          await (assetService ?? const AssetDownloadService())
              .ensureKasheedaFontReady(url: AppConfig.kasheedaFontUrl);
      if (!fontReady && project.templateKind == 'nigraanFinal') {
        return ReelExportResult(
          success: false,
          error: 'Kasheeda font not found — the Final template\'s Urdu '
              'is rendered in that font, so the export was stopped'
              '. (The font is bundled with the app; check the assets'
              '.)',
          failedStep: 'Template font',
          notes: notes,
        );
      }

      // --- v1.5.1 (#51/#52): user fonts + Library selections. ---
      // User fonts register in this process too (an export can be
      // reached without opening the News Maker first); fail-soft.
      try {
        await UserFontService.instance.loadAll();
        await UserFontService.instance.syncIntoRegistry();
      } catch (_) {
        // Fonts are decorative here — never block an export.
      }
      final library = LibraryService.instance;
      final headlineStyle = await library.itemById(
        LibraryConfig.textStyles,
        project.headlineStyleId,
      );
      final tickerStyle = await library.itemById(
        LibraryConfig.textStyles,
        project.tickerStyleId,
      );
      final transitionItem = await library.itemById(
        LibraryConfig.transitions,
        project.transitionId,
      );
      final effectItem = await library.itemById(
        LibraryConfig.effects,
        project.effectId,
      );
      // A style's font ref wins over the surface's own font choice.
      final headlineFamily = newsFontFamilyForId(
        headlineStyle?.recipe.styleFontRef ?? project.headlineFontId,
      );
      final tickerFamily = newsFontFamilyForId(
        tickerStyle?.recipe.styleFontRef ?? project.tickerFontId,
      );
      final headlineShadows = headlineStyle == null
          ? null
          : libraryStyleShadows(headlineStyle.recipe);
      final tickerShadows = tickerStyle == null
          ? null
          : libraryStyleShadows(tickerStyle.recipe);

      // --- 1. Normalise + join clips (export fps + dims). ---
      step('Preparing clips…', 0.05);
      final normFiles = <String>[];
      // v1.5.1 (#52): per-clip durations for the transition
      // chain's xfade offsets (null = unknown → no transition).
      final normDurationsMs = <int?>[];
      final totalClips = handoff.clipPaths.length;
      for (var i = 0; i < totalClips; i++) {
        final cancelledClip = cancelledResult();
        if (cancelledClip != null) return cancelledClip;
        final nf = p.join(dir.path, 'reel_norm_${stamp}_$i.mp4');
        // Lazy probe: this clip's duration only, right before its
        // own stage — never for the whole project up front.
        final clipSize =
            await VideoExportService.probeVideoSize(
          File(handoff.clipPaths[i]),
        );
        final clipDuration = clipSize?.durationSeconds;
        // P1-3: this entry's trim range (full range for pre-trim
        // projects) — the normalised segment is the USED part of
        // the file, and its duration (for the xfade offsets) is
        // the trimmed length, not the file length.
        final trim = handoff.trimAt(i);
        final effClipMs = clipDuration == null
            ? null
            : (trim.effectiveDuration(clipDuration) * 1000).round();
        final stageFrom = 0.05 + 0.20 * i / totalClips;
        final stageTo = 0.05 + 0.20 * (i + 1) / totalClips;
        // v1.5.0 (#32): a PHOTO in the clip list becomes a real 5s
        // Ken Burns segment via photoClipCommand — normalizeCommand
        // on a still image would produce a one-frame file and break
        // the concat. Videos keep the normalize path unchanged.
        final isPhoto = isPhotoMediaPath(handoff.clipPaths[i]);
        final res = await runStage(
          isPhoto
              ? FfmpegService.photoClipCommand(
                  imagePath: handoff.clipPaths[i],
                  output: nf,
                  width: w,
                  height: h,
                  durationSec: 5,
                  kenBurns: true,
                )
              : FfmpegService.normalizeCommand(
                  input: handoff.clipPaths[i],
                  // P1-3: the clip's real trim range (was a hard
                  // 0/3600 full-range hardcode — a set trim had
                  // no effect on the export at all). A trim with
                  // no end keeps the generous 3600 cap: FFmpeg
                  // stops at EOF.
                  trimStart: trim.startSec,
                  trimEnd: trim.endSec ?? 3600,
                  width: w,
                  height: h,
                  output: nf,
                  fps: effectiveSettings.fps,
                  videoBitrateKbps: effectiveSettings.videoBitrateKbps,
                  audioBitrateKbps: effectiveSettings.audioBitrateKbps,
                ),
          stageFrom,
          stageTo,
          expectedMs: isPhoto ? 5000 : effClipMs,
          intermediate: fastIntermediates,
        );
        if (!res.ok) {
          return ReelExportResult(
            success: false,
            error: 'Clip ${i + 1} could not be prepared. ${res.logs}',
            failedStep: 'Preparing clips',
            notes: notes,
          );
        }
        normFiles.add(nf);
        normDurationsMs.add(isPhoto ? 5000 : effClipMs);
      }
      if (normFiles.length == 1) {
        await advanceTo(normFiles.first);
      } else if (transitionItem != null &&
          normDurationsMs.every((d) => d != null)) {
        // --- 1b. Library transition (#52): xfade chain instead
        // of the hard-cut concat. Any failure falls back to the
        // concat below with a note — never a failed export.
        step('Applying transition…', 0.25);
        var allAudio = true;
        for (final nf in normFiles) {
          if (!await probeHasAudio(File(nf))) {
            allAudio = false;
            break;
          }
        }
        final merged = p.join(dir.path, 'reel_merged_$stamp.mp4');
        final xfadeCmd = proXfadeCommand(
          inputs: normFiles,
          durationsMs: [for (final d in normDurationsMs) d!],
          transition: ProTransition(
            name: transitionItem.recipe.xfadeType,
            durationSec: transitionItem.recipe.xfadeDuration,
          ),
          hasAudio: allAudio,
          output: merged,
        );
        var transitionDone = false;
        if (xfadeCmd != null) {
          final res = await runStage(
            xfadeCmd,
            0.25,
            0.30,
            intermediate: fastIntermediates,
          );
          if (res.ok) {
            await advanceTo(merged);
            transitionDone = true;
          }
        }
        if (!transitionDone) {
          notes.add(
            'Library transition not applied — clips are being joined '
            'directly.',
          );
        }
        if (!transitionDone) {
          final listFile = p.join(dir.path, 'reel_concat_$stamp.txt');
          await File(listFile).writeAsString(
            normFiles
                .map((f) => "file '${f.replaceAll("'", "'\\''")}'")
                .join('\n'),
          );
          final res = await runStage(
            FfmpegService.concatCommand(listFile: listFile, output: merged),
            0.25,
            0.30,
            expectedMs: reelMs,
          );
          if (!res.ok) {
            return ReelExportResult(
              success: false,
              error: 'Clips could not be joined. ${res.logs}',
              failedStep: 'Joining clips',
              notes: notes,
            );
          }
          await advanceTo(merged);
        }
      } else {
        final listFile = p.join(dir.path, 'reel_concat_$stamp.txt');
        await File(listFile).writeAsString(
          normFiles
              .map((f) => "file '${f.replaceAll("'", "'\\''")}'")
              .join('\n'),
        );
        final merged = p.join(dir.path, 'reel_merged_$stamp.mp4');
        final res = await runStage(
          FfmpegService.concatCommand(listFile: listFile, output: merged),
          0.25,
          0.30,
          expectedMs: reelMs,
        );
        if (!res.ok) {
          return ReelExportResult(
            success: false,
            error: 'Clips could not be joined. ${res.logs}',
            failedStep: 'Joining clips',
            notes: notes,
          );
        }
        await advanceTo(merged);
      }
      // Hotfix (audit C5): the join consumed the normalized
      // clips — free them before the encode stages run. (The
      // single-clip path keeps its one norm file: it IS [out],
      // and the advanceTo chain owns it from here.)
      if (normFiles.length > 1) {
        await discardIntermediates(normFiles);
      }
      step('Clips joined.', 0.30);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 2. Voiceover mix (ducked under the voice). ---
      final voiceover = handoff.voiceoverPath;
      if (voiceover != null) {
        step('Mixing voiceover…', 0.35);
        final hasAudio = await probeHasAudio(File(out));
        final mixOut = p.join(dir.path, 'reel_voicemix_$stamp.mp4');
        final res = await runStage(
          FfmpegService.voiceoverMixCommand(
            input: out,
            voiceoverPath: voiceover,
            output: mixOut,
            hasClipAudio: hasAudio,
            audioBitrateKbps: effectiveSettings.audioBitrateKbps,
          ),
          0.35,
          0.45,
          expectedMs: reelMs,
        );
        if (res.ok) {
          await advanceTo(mixOut);
        } else {
          notes.add(
            'Voiceover mix failed — exporting with the clip audio '
            'is in progress.',
          );
        }
      } else {
        notes.add('Voiceover was not created — exporting without voice.');
      }
      step('Voiceover done.', 0.45);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 2b. Background music bed (v1.2.0, built-in news music). ---
      // The picked music loops quietly under whatever audio the
      // reel already has. Any failure is a NOTE — the export
      // continues without the bed, never fails.
      //
      // Build 12 (points #9a + #14f): the bed source is the
      // Online Store audio item the user picked in the Audio
      // tool (project.storeMusicPath) when one is set, else the
      // built-in track (project.backgroundMusicAsset) — and the
      // Voice panel's Background Music toggle
      // (project.voiceMusicEnabled) gates the whole bed: OFF =
      // no music under the voiceover, whatever is selected.
      final musicTrack =
          BuiltInNewsMusic.fromAsset(project.backgroundMusicAsset);
      final storeMusicFile = project.storeMusicPath == null ||
              project.storeMusicPath!.isEmpty
          ? null
          : File(project.storeMusicPath!);
      final hasStoreMusic =
          storeMusicFile != null && await storeMusicFile.exists();
      if (project.voiceMusicEnabled &&
          (storeMusicFile != null || musicTrack != null)) {
        step('Mixing background music…', 0.46);
        // A SET store item is the source, full stop: when its
        // file has gone missing the bed is skipped with a note
        // (never a silent swap to another track).
        final File? musicFile;
        if (storeMusicFile != null) {
          musicFile = hasStoreMusic ? storeMusicFile : null;
          if (!hasStoreMusic) {
            notes.add(
              'Store music file not found — exporting without music '
              'is in progress.',
            );
          }
        } else {
          musicFile = await _extractAsset(
            musicTrack!.assetPath,
            dir,
            'reel_music_$stamp.mp3',
          );
          if (musicFile == null) {
            notes.add(
              'Background music file not found — without music '
              'export is in progress.',
            );
          }
        }
        if (musicFile == null) {
          // Note already added above; the export continues
          // without the bed.
        } else {
          final hasAudio = await probeHasAudio(File(out));
          final bedOut = p.join(dir.path, 'reel_musicmix_$stamp.mp4');
          // v1.3.0 (§9 criterion 10): the Final template's bed
          // sits at the reference level 0.12 with 0.8 s / 1.5 s
          // fades; other kinds keep the v1.2.0 level.
          final bedVolume =
              project.templateKind == 'nigraanFinal' ? 0.12 : 0.18;
          final bedFadeIn =
              project.templateKind == 'nigraanFinal' ? 0.8 : 0.0;
          final bedFadeOut =
              project.templateKind == 'nigraanFinal' ? 1.5 : 0.0;
          final bedDuration = project.templateKind == 'nigraanFinal' &&
                  reelMs != null
              ? reelMs / 1000
              : null;
          // Build 13 (point 5 — Auto Ducking): when the toggle
          // is ON and the reel carries a voiceover, the bed is
          // sidechain-ducked under the voice (the Video Editor's
          // engine command) instead of sitting at a fixed level.
          // A ducking failure falls back to the fixed-level bed
          // below — never to no music.
          var ducked = false;
          if (project.musicDucking && handoff.voiceoverPath != null) {
            final duckOut = p.join(dir.path, 'reel_duckmix_$stamp.mp4');
            final duckRes = await runStage(
              FfmpegService.musicDuckCommand(
                input: out,
                musicPath: musicFile.path,
                output: duckOut,
                hasClipAudio: true,
                musicVolume: bedVolume,
                fadeInSec: bedFadeIn,
                fadeOutSec: bedFadeOut,
                durationSec: bedDuration,
                audioBitrateKbps: effectiveSettings.audioBitrateKbps,
              ),
              0.46,
              0.48,
              expectedMs: reelMs,
            );
            if (duckRes.ok) {
              await advanceTo(duckOut);
              ducked = true;
            }
          }
          if (!ducked) {
            final res = await runStage(
              FfmpegService.musicBedCommand(
                input: out,
                musicPath: musicFile.path,
                output: bedOut,
                hasClipAudio: hasAudio,
                musicVolume: bedVolume,
                fadeInSec: bedFadeIn,
                fadeOutSec: bedFadeOut,
                durationSec: bedDuration,
                audioBitrateKbps: effectiveSettings.audioBitrateKbps,
              ),
              0.46,
              0.48,
              expectedMs: reelMs,
            );
            if (res.ok) {
              await advanceTo(bedOut);
            } else {
              notes.add(
                'Background music could not be mixed — exporting without music '
                'is in progress.',
              );
            }
          }
        }
        step('Background music done.', 0.48);
      }

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 3. Chroma key (preset sensitivity + background). ---
      final chroma = handoff.chroma;
      if (chroma != null) {
        step('Applying chroma key…', 0.48);
        var chromaForExport = chroma;
        if (handoff.chromaBackgroundAsset != null) {
          try {
            final bgFile = await ensureLutFile(
              handoff.chromaBackgroundAsset!,
              dir,
            );
            chromaForExport = ProChroma(
              color: chroma.color,
              similarity: chroma.similarity,
              blend: chroma.blend,
              backgroundKind: 'image',
              backgroundImagePath: bgFile.path,
            );
          } catch (_) {
            notes.add(
              'Chroma background did not load — a solid background '
              'is being used for keying.',
            );
            chromaForExport = ProChroma(
              color: chroma.color,
              similarity: chroma.similarity,
              blend: chroma.blend,
              backgroundKind: 'color',
              backgroundColor: '#00FF00',
            );
          }
        }
        final chromaOut = p.join(dir.path, 'reel_chroma_$stamp.mp4');
        final res = await runStage(
          chromaPassCommand(
            input: out,
            c: chromaForExport,
            output: chromaOut,
          ),
          0.48,
          0.55,
          expectedMs: reelMs,
          intermediate: fastIntermediates,
        );
        if (res.ok) {
          await advanceTo(chromaOut);
        } else {
          notes.add(
            'Chroma key failed — exporting without chroma '
            'is in progress.',
          );
        }
      }
      step('Chroma done.', 0.55);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 3b. Manual MEDIA element adjustment (v1.5.0 #33):
      // the composited main video is scaled / shifted onto the
      // template's dark background colour, or covered entirely
      // when the user removed it — BEFORE the template furniture
      // is drawn over it, exactly like the preview's media layer.
      final mediaOv =
          overrideFor(project.elementOverrides, NewsElement.media);
      if (!mediaOv.isIdentity) {
        step('Adjusting media…', 0.56);
        final mediaOut = p.join(dir.path, 'reel_media_$stamp.mp4');
        final String mediaCmd;
        if (mediaOv.hidden) {
          mediaCmd = '-y -i ${FfmpegService.q(out)} '
              '-filter_complex "[0:v]drawbox=x=0:y=0:w=iw:h=ih:'
              'color=0x101018:t=fill[vout]" '
              '-map "[vout]" -map 0:a? '
              '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
              '-movflags +faststart ${FfmpegService.q(mediaOut)}';
        } else {
          final sw = (w * mediaOv.scale).round();
          final sh = (h * mediaOv.scale).round();
          final mx = ((w - sw) / 2 + mediaOv.dx * w).round();
          final my = ((h - sh) / 2 + mediaOv.dy * h).round();
          mediaCmd = '-y -i ${FfmpegService.q(out)} '
              '-f lavfi -i color=c=0x101018:s=${w}x$h:r=30 '
              '-filter_complex "[0:v]scale=$sw:$sh[m];'
              '[1:v][m]overlay=$mx:$my:shortest=1[vout]" '
              '-map "[vout]" -map 0:a? '
              '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
              '-movflags +faststart ${FfmpegService.q(mediaOut)}';
        }
        final res = await runStage(
          mediaCmd,
          0.56,
          0.58,
          expectedMs: reelMs,
          intermediate: fastIntermediates,
        );
        if (res.ok) {
          await advanceTo(mediaOut);
        } else {
          notes.add(
            'Media adjustment not applied — exporting with the default size/position '
            '.',
          );
        }
      }

      // --- 3c. Library effect on the main media (v1.5.1, #52):
      // a 'grade' recipe becomes an eq/colorbalance pass; an
      // 'overlay' recipe blends its (looped) asset over the media
      // at the recipe opacity. Applied BEFORE the template
      // furniture so the ribbons/logo stay crisp. Any failure is
      // a note — the export continues un-effected.
      if (effectItem != null) {
        step('Applying effect…', 0.57);
        final fxOut = p.join(dir.path, 'reel_effect_$stamp.mp4');
        String? fxCmd;
        if (effectItem.recipe.kind == 'grade') {
          final chain = libraryGradeFilterChain(effectItem.recipe.grade);
          if (chain.isNotEmpty) {
            fxCmd = '-y -i ${FfmpegService.q(out)} '
                '-vf "$chain" -map 0:v -map 0:a? '
                '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
                '-movflags +faststart ${FfmpegService.q(fxOut)}';
          }
        } else if (effectItem.recipe.kind == 'overlay') {
          final assetName = effectItem.recipe.overlayAsset;
          final assetFile = assetName == null
              ? null
              : await LibraryService.instance.ensureAsset(
                  effectItem,
                  assetName,
                );
          if (assetFile != null) {
            const blendModes = <String>{
              'screen',
              'overlay',
              'softlight',
              'addition',
              'multiply',
              'lighten',
              'darken',
            };
            final mode = blendModes.contains(effectItem.recipe.overlayBlend)
                ? effectItem.recipe.overlayBlend
                : 'screen';
            final opacity =
                effectItem.recipe.overlayOpacity.toStringAsFixed(2);
            fxCmd = '-y -i ${FfmpegService.q(out)} '
                '-stream_loop -1 -i ${FfmpegService.q(assetFile.path)} '
                '-filter_complex "[1:v]scale=$w:$h,format=yuv420p[fx];'
                '[0:v][fx]blend=all_mode=$mode:all_opacity=$opacity:'
                'shortest=1[vout]" '
                '-map "[vout]" -map 0:a? '
                '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
                '-movflags +faststart ${FfmpegService.q(fxOut)}';
          }
        }
        if (fxCmd == null) {
          notes.add(
            'Library effect (${effectItem.name}) not applied — exporting without '
            'the effect.',
          );
        } else {
          final res = await runStage(
            fxCmd,
            0.57,
            0.58,
            expectedMs: reelMs,
            intermediate: fastIntermediates,
          );
          if (res.ok) {
            await advanceTo(fxOut);
          } else {
            notes.add(
              'Library effect (${effectItem.name}) not applied — '
              'exporting without the effect.',
            );
          }
        }
      }

      // --- 4. Template overlay (logo left OUT of the PNG). ---
      // nigraanFinal still-frame contract: every other still caller
      // of renderLiveTemplateImage (Template Studio frame export,
      // poster export, video-editor template pass) passes
      // tickerAtStart: true, because this is ONE static PNG
      // (tickerPx: 0). In _renderNigraanFinalImage the non-pinned
      // RTL branch starts the top ticker at x = width and both loop
      // copies land outside the strip's clip rect, so with the top
      // ribbon's default RTL direction the pasted ticker text would
      // be INVISIBLE in the exported reel (strip + chip only).
      // Pinning the ticker at its start makes the Final 3-Ribbon
      // frame render in export exactly as it does in those stills.
      // Scoped to 'nigraanFinal' ONLY: the breaking / classic call
      // arguments are unchanged, so their frames render exactly as
      // they do today.
      step('Applying template…', 0.58);
      final effective = effectivePresetFor(project: project, preset: preset);
      final templatePng = await renderLiveTemplateImage(
        template: NewsTemplate(),
        tickerPx: 0,
        now: DateTime.now(),
        dir: dir,
        width: w,
        height: h,
        templateKind: project.templateKind,
        preset: effective,
        breakingTemplate: project.templateKind == 'breaking'
            ? BreakingTemplate.fromProject(project, effective)
            : null,
        tickerAtStart: project.templateKind == 'nigraanFinal',
        includeLogo: false,
        fontReady: fontReady,
        includeIntroMarker: false,
      );
      // v1.3.0 (§9): for 'nigraanFinal' the ANIMATED parity pass
      // replaces the static PNG overlay AND the separate logo step
      // — both ribbons scroll, the logo rotates bottom-right and
      // the capsule clock ticks/flips, exactly like the real
      // Nigraan videos. A failed parity pass falls back to the
      // static overlay below with a note (never a silent swap).
      var parityApplied = false;
      if (project.templateKind == 'nigraanFinal') {
        final parityOut = await _applyParityTemplate(
          input: out,
          dir: dir,
          stamp: stamp,
          preset: effective,
          width: w,
          height: h,
          fontReady: fontReady,
          assetService: assetService,
          notes: notes,
          settings: effectiveSettings,
          reelMs: reelMs,
          onProgress: onProgress,
          intermediate: fastIntermediates,
          overrides: project.elementOverrides,
          // v1.5.1 (#49/#51/#52): the project's editable ticker
          // label + chosen fonts + Library Text Styles.
          tickerLabel: project.tickerLabel,
          headlineFontFamily: headlineFamily,
          tickerFontFamily: tickerFamily,
          headlineTextColor: headlineStyle?.recipe.styleColor,
          tickerTextColor: tickerStyle?.recipe.styleColor,
          tickerLabelColor: tickerStyle?.recipe.styleLabelBackground,
          headlineShadows: headlineShadows,
          tickerShadows: tickerShadows,
        );
        if (parityOut != null) {
          await advanceTo(parityOut);
          parityApplied = true;
        } else {
          notes.add(
            'Animated Final template not applied — exporting with the static template '
            '.',
          );
          if (project.elementOverrides.isNotEmpty) {
            notes.add(
              'Manual element adjustments (Elements panel) apply only '
              'in the animated template pass — this static '
              'export uses the default layout.',
            );
          }
        }
      }
      if (!parityApplied) {
        final templated = p.join(dir.path, 'reel_templated_$stamp.mp4');
        final overlayCmd = FfmpegService.overlayPassCommand(
          input: out,
          templatePngPath: templatePng.path,
          output: templated,
          videoBitrateKbps: effectiveSettings.videoBitrateKbps,
        );
        if (overlayCmd == null) {
          notes.add('Template overlay skipped (no overlay was created).');
        } else {
          final res = await runStage(
            overlayCmd,
            0.58,
            0.68,
            expectedMs: reelMs,
            intermediate: fastIntermediates,
          );
          if (res.ok) {
            await advanceTo(templated);
          } else {
            notes.add(
              'Template overlay failed — exporting the clean video '
              'now.',
            );
          }
        }
      }
      step('Template done.', 0.68);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 5. Rotating logo overlay (inside the parity pass for
      // 'nigraanFinal' — skipped there, the logo + capsule are
      // already burned in at the reference position). ---
      if (!parityApplied) {
        step('Applying logo…', 0.70);
        final logoDone = await _overlayRotatingLogo(
          input: out,
          dir: dir,
          stamp: stamp,
          preset: preset,
          width: w,
          height: h,
          topRibbonEnabled: effective.topRibbon.enabled,
          assetService: assetService,
          notes: notes,
          settings: effectiveSettings,
          reelMs: reelMs,
          onProgress: onProgress,
          intermediate: fastIntermediates,
        );
        if (logoDone != null) await advanceTo(logoDone);
      }
      step('Logo done.', 0.78);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 5b. Watermark overlay (Phase 8). ---
      step('Applying watermark…', 0.78);
      final watermarkDone = await _overlayWatermark(
        input: out,
        dir: dir,
        stamp: stamp,
        preset: preset,
        width: w,
        height: h,
        notes: notes,
        settings: effectiveSettings,
        reelMs: reelMs,
        onProgress: onProgress,
        intermediate: fastIntermediates,
        overrides: project.elementOverrides,
      );
      if (watermarkDone != null) await advanceTo(watermarkDone);
      step('Watermark done.', 0.80);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 5c. Reporter block (v1.5.1, fix #50): the reporter
      // photo + name ribbon, rendered as a full-frame PNG at the
      // parity geometry's reporter rects (element overrides
      // included) and overlaid over the templated video. Bug 8: a
      // name WITHOUT a photo still renders its ribbon. Skipped
      // with a note when the block is removed or there is neither
      // a photo nor a name — never a failed export.
      final reporterPhotoPath = project.reporterPhotoPath;
      if (((reporterPhotoPath != null && reporterPhotoPath.isNotEmpty) ||
              project.reporterName.trim().isNotEmpty) &&
          !overrideFor(project.elementOverrides, NewsElement.reporter)
              .hidden) {
        step('Applying reporter…', 0.79);
        final reporterDone = await _applyReporterOverlay(
          input: out,
          dir: dir,
          stamp: stamp,
          preset: effective,
          width: w,
          height: h,
          photoPath: reporterPhotoPath ?? '',
          name: project.reporterName,
          fontFamily: newsFontFamilyForId(project.reporterFontId),
          overrides: project.elementOverrides,
          notes: notes,
          reelMs: reelMs,
          onProgress: onProgress,
          intermediate: fastIntermediates,
        );
        if (reporterDone != null) await advanceTo(reporterDone);
        step('Reporter done.', 0.80);
      }

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 5d. PIP inset (P0-3): the Template panel's PIP switch
      // finally has a source (the project's picked inset video)
      // and a composite pass. It runs on the templated reel,
      // BEFORE intro/outro assembly, so the captions burned in
      // step 7 stay OVER the inset — the broadcast order. PIP on
      // with no video picked (or the file gone) is an honest
      // note, never a fake inset.
      if (effective.pipEnabled) {
        final pipSource = handoff.pipVideoPath;
        if (pipSource == null) {
          notes.add(
            'PIP was on but no PIP video was chosen (or the file '
            'was not found) — exporting without PIP. '
            'Choose a video from the PIP section of the Template panel.',
          );
        } else {
          step('Applying PIP…', 0.80);
          final pipDone = await _applyPipOverlay(
            input: out,
            dir: dir,
            stamp: stamp,
            pipPath: pipSource,
            position: handoff.pipPosition,
            scale: handoff.pipScale,
            notes: notes,
            settings: effectiveSettings,
            reelMs: reelMs,
            onProgress: onProgress,
            intermediate: fastIntermediates,
          );
          if (pipDone != null) await advanceTo(pipDone);
          step('PIP done.', 0.80);
        }
      }

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 6. Intro / outro assembly. ---
      step('Adding intro/outro…', 0.80);
      // Built-in video intro template (v1.2.0): when the project has
      // one applied, extract its bundled MP4 so the assembly can
      // prepend it as the first segment. Missing/failed = note only.
      String? videoIntroPath;
      final vtpl = VideoIntroTemplate.fromId(project.videoTemplateId);
      if (vtpl != null) {
        final f = await _extractAsset(
          vtpl.assetPath,
          dir,
          'reel_vtpl_$stamp.mp4',
        );
        if (f != null) {
          videoIntroPath = f.path;
        } else {
          notes.add(
            'Video intro template file not found — without the intro '
            'export is in progress.',
          );
        }
      }
      // v1.25.0 (G1): the Logo Maker's reveal intro — when
      // the channel's maker settings name a reveal style, the
      // reveal + backdrop render ONCE as a segment that the
      // assembly prepends. Any failure is a note and the
      // export continues without it (never a failed export).
      String? makerRevealIntroPath;
      final makerSettings = logoMakerExportSettings(preset);
      if (LogoRevealIntroService.revealIntroApplies(makerSettings)) {
        step('Adding logo reveal intro…', 0.80);
        final seg = await LogoRevealIntroService.buildSegment(
          preset: preset,
          settings: makerSettings!,
          dir: dir,
          stamp: stamp,
          width: w,
          height: h,
          fps: effectiveSettings.fps,
          videoBitrateKbps: effectiveSettings.videoBitrateKbps,
          audioBitrateKbps: effectiveSettings.audioBitrateKbps,
        );
        if (seg != null) {
          makerRevealIntroPath = seg.path;
        } else {
          notes.add(
            'Logo reveal intro could not be made — exporting '
            'without it.',
          );
        }
      }
      final assembled = await _assembleIntroOutro(
        main: out,
        dir: dir,
        stamp: stamp,
        preset: preset,
        templatePng: templatePng,
        width: w,
        height: h,
        assetService: assetService,
        notes: notes,
        settings: effectiveSettings,
        reelMs: reelMs,
        onProgress: onProgress,
        videoIntroPath: videoIntroPath,
        makerRevealIntroPath: makerRevealIntroPath,
      );
      if (assembled != null) await advanceTo(assembled);
      step('Intro/outro done.', 0.86);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 7. Karaoke caption burn-in (ASS first, drawtext fallback). ---
      final ass = styledAssForProject(
        project: project,
        playResX: w,
        playResY: h,
      );
      if (ass != null) {
        step('Burning captions…', 0.88);
        final burned = await _burnInCaptions(
          input: out,
          assContent: ass,
          dir: dir,
          stamp: stamp,
          quality: q,
          notes: notes,
          settings: effectiveSettings,
          reelMs: reelMs,
          onProgress: onProgress,
        );
        if (burned != null) await advanceTo(burned);
      }
      step('Captions done.', 0.96);

      {
        final c = cancelledResult();
        if (c != null) return c;
      }
      // --- 8. Gallery save. ---
      if (!await Gal.hasAccess()) {
        if (!await Gal.requestAccess()) {
          return ReelExportResult(
            success: false,
            error: 'Gallery access denied — the video was not saved.',
            failedStep: 'Saving to gallery',
            notes: notes,
          );
        }
      }
      await Gal.putVideo(out);
      step('Saved to the gallery.', 1.0);
      return ReelExportResult(
        success: true,
        outputPath: out,
        notes: notes,
      );
    } on _ExportCancelled {
      // Bug 2: a stage's ffmpeg run was killed — report the
      // cancel, never a generic failure.
      return ReelExportResult(
        success: false,
        error: 'Export cancelled.',
        failedStep: 'Export (cancel)',
        notes: notes,
      );
    } catch (e) {
      return ReelExportResult(
        success: false,
        error: 'Export failed: $e',
        failedStep: 'Export',
        notes: notes,
      );
    } finally {
      // Hotfix (audit C4): every graceful end of the export
      // (success, failure return, cancel, throw) closes the
      // export window — see markExportStarted above.
      unawaited(ExportDeathWatcher.markExportFinished());
    }
  }

  static Future<Directory> _workDir() async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path, 'reel_export'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Extracts a bundled asset to a real file in [dir] (FFmpeg needs
  /// file paths, not asset keys). Returns null on any failure — the
  /// caller notes it and continues; never throws (v1.2.0).
  static Future<File?> _extractAsset(
    String assetPath,
    Directory dir,
    String name,
  ) async {
    try {
      final data = await rootBundle.load(assetPath);
      final f = File(p.join(dir.path, name));
      await f.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      return f;
    } catch (_) {
      return null;
    }
  }

  /// Step 5 — rotating logo overlay. Returns the new output path, or
  /// null when the logo pass was skipped (a note explains why).
  /// Source order (rotation-decision.md): user logo → generated
  /// frames; default logo → cached mov (ping-pong) when downloaded,
  /// else generated frames from the default initial tile.
  /// Step 4 (v1.3.0, 'nigraanFinal' only) — the ANIMATED parity
  /// template pass: renders the parity layers (lib/live/
  /// parity_template.dart) and burns them in with ONE ffmpeg pass —
  /// both ribbons scroll, the logo rotates bottom-right, the
  /// capsule clock ticks with seconds and flips to the Urdu date.
  /// Logo source order (Bugs 3+4): the user's logo FIRST —
  /// maker render → video logo → picked [preset.logoPath]
  /// parts/cube frames → picked logo as a still — and only when
  /// no user logo exists at all, the cached alpha .mov, then
  /// the green-screen default. The old order (cached .mov
  /// first, GS whenever the frames branch lost) let a bundled
  /// default win over a picked logo.
  /// Returns the new output path, or null on failure (the caller
  /// falls back to the static overlay with a note).
  /// Build 13 (point #19): the Logo Cube settings of [preset]
  /// as generateFrames arguments + cache variant — one helper
  /// so every NS logo-loop call site renders the cube the Logo
  /// panel configured (faces / speed / direction / view tilt /
  /// pedestal), identical to the preview.
  static String _logoCubeVariant(ChannelPreset preset) =>
      logoCubeVariantKey(
        facePaths: preset.logoCubeFacePaths,
        speedSec: preset.logoCubeSpeedSec,
        clockwise: preset.logoCubeDirection != 'ccw',
        tiltX: preset.logoCubeTilt,
        pedestal: preset.logoCubePedestal,
      );

  /// Build 13 (point 6): the parts-frames cache variant for
  /// [preset]'s working logo parts (source file stamp + every
  /// part's settings).
  static String _logoPartsVariant(ChannelPreset preset, File source) {
    var stamp = 'nosrc';
    try {
      final stat = source.statSync();
      stamp = '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
    } catch (_) {}
    return logoPartsVariantKey(
      sourceStamp: stamp,
      parts: preset.logoParts,
      scene: preset.logoPartsScene,
    );
  }

  static Future<String?> _applyParityTemplate({
    required String input,
    required Directory dir,
    required int stamp,
    required ChannelPreset preset,
    required int width,
    required int height,
    required bool fontReady,
    AssetDownloadService? assetService,
    required List<String> notes,
    ExportSettings settings = const ExportSettings(),
    int? reelMs,
    void Function(double progress)? onProgress,
    // Export-speed: true when a later stage re-encodes this output.
    bool intermediate = false,
    Map<String, ElementOverride> overrides = const {},
    // v1.5.1 opt-ins (fixes #49/#51/#52) — forwarded verbatim to
    // renderParityAssets; all default to the historic behaviour.
    String? tickerLabel,
    String? headlineFontFamily,
    String? tickerFontFamily,
    int? headlineTextColor,
    int? tickerTextColor,
    int? tickerLabelColor,
    List<ui.Shadow>? headlineShadows,
    List<ui.Shadow>? tickerShadows,
  }) async {
    try {
      final assets = await renderParityAssets(
        preset: preset,
        dir: dir,
        width: width,
        height: height,
        now: DateTime.now(),
        fontReady: fontReady,
        overrides: overrides,
        tickerLabel: tickerLabel,
        headlineFontFamily: headlineFontFamily,
        tickerFontFamily: tickerFontFamily,
        headlineTextColor: headlineTextColor,
        tickerTextColor: tickerTextColor,
        tickerLabelColor: tickerLabelColor,
        headlineShadows: headlineShadows,
        tickerShadows: tickerShadows,
      );
      final svc = assetService ?? const AssetDownloadService();
      String? movPath;
      String? framesDir;
      String? stillPath;
      // v1.5.0 (#33): a logo the user removed is never resolved —
      // all four sources stay null and the command skips the logo
      // stack (the capsule still renders, unless also removed).
      final logoHidden =
          overrideFor(overrides, NewsElement.logo).hidden;
      // v1.20.0 (Logo Maker export wiring): when the channel's
      // Logo Maker settings exist AND differ from the maker's
      // defaults, the export logo IS the maker's styled render
      // — its frames through the same image2 slot the cube /
      // parts loops use, or its styled still through the still
      // slot, at the same position and timing. The block below
      // only ever ASSIGNS framesDir/stillPath and suppresses
      // the historic sources; with default/absent settings it
      // is skipped wholesale and every line after it runs
      // exactly as before (byte-identical graph — pinned by
      // the v1.20.0 parity tests). A removed logo (logoHidden)
      // is never resurrected by the maker.
      final makerSettings = logoMakerExportSettings(preset);
      LogoMakerExportLogo? makerLogo;
      if (makerSettings != null && !logoHidden) {
        makerLogo = await LogoMakerExportService.resolveForExport(
          preset: preset,
          settings: makerSettings,
          dir: dir,
          stamp: stamp,
        );
        if (makerLogo == null) {
          notes.add(
            'Logo Maker look could not be rendered — exporting '
            'with the standard logo.',
          );
        } else {
          framesDir = makerLogo.framesDir;
          stillPath = makerLogo.stillPath;
        }
      }
      // Build 12 (point #13): a logo VIDEO source resolves
      // FIRST — its keyed frames (the same frames the preview
      // flipbook plays) feed the graph's frames input; without
      // frames, a keyed still; without a key colour, a plain
      // still (the parity graph has no raw-video logo input —
      // the note says so). A resolved video source suppresses
      // every other logo source below.
      var videoLogoResolved = false;
      if (!logoHidden &&
          makerLogo == null &&
          preset.logoMediaKind == 'video' &&
          preset.logoVideoPath != null) {
        videoLogoResolved = true;
        final videoFile = File(preset.logoVideoPath!);
        if (!await videoFile.exists()) {
          notes.add(
            'Logo video file not found — export without the logo '
            'is in progress.',
          );
        } else if (preset.logoKeyedFramesDir != null &&
            await File(
              p.join(preset.logoKeyedFramesDir!, 'frame_00.png'),
            ).exists()) {
          framesDir = preset.logoKeyedFramesDir;
        } else if (preset.logoVideoKeyColor != null) {
          final keyedStill = await LogoKeyService.extractKeyedStill(
            video: videoFile,
            workDir: dir,
            keyArgb: preset.logoVideoKeyColor!,
            name: 'reel_logo_keyed_$stamp.png',
          );
          stillPath = keyedStill?.path;
          if (stillPath == null) {
            notes.add(
              'Logo video could not be keyed — without the logo '
              'export is in progress.',
            );
          }
        } else {
          final still = await LogoKeyService.extractStill(
            video: videoFile,
            workDir: dir,
            name: 'reel_logo_still_$stamp.png',
          );
          stillPath = still?.path;
          notes.add(
            'Logo video background is not solid — in the export '
            'its first frame will be used as a still.',
          );
        }
      }
      // Bugs 3+4 (R3-1): the cached .mov is consulted ONLY when
      // no user logo exists at all — maker, video, or picked
      // logoPath. A picked logo used to lose to the mov leg.
      final mov = (logoHidden ||
              videoLogoResolved ||
              makerLogo != null ||
              preset.logoPath != null)
          ? null
          : await svc.cachedLogoMov();
      if (mov != null) {
        movPath = mov.path;
      } else if (!logoHidden &&
          !videoLogoResolved &&
          makerLogo == null &&
          preset.logoPath != null &&
          await File(preset.logoPath!).exists()) {
        // v1.5.1 (#47): rotation OFF keeps the picked logo a
        // still in the export too (the preview already honours
        // the switch) — no frames are generated.
        if (!preset.logoRotate) {
          stillPath = preset.logoPath;
        } else {
          try {
            // Build 13 (point 6): working logo parts replace
            // the cube loop — same frames contract, each part
            // animating on its own settings. ANIMATION MODE
            // (2026-11-30): Cube mode shows the whole logo as
            // the cube even though parts are defined.
            if (logoPartsAnimateAsParts(
              preset.logoParts,
              preset.logoPartsScene,
            )) {
              final key = logoLoopCacheKey(
                logoFile: File(preset.logoPath!),
                variant: _logoPartsVariant(
                  preset,
                  File(preset.logoPath!),
                ),
              );
              final dirFrames =
                  Directory(p.join(dir.path, 'logo_loop_$key'));
              await LogoPartsService.generatePartsFrames(
                parts: preset.logoParts,
                outDir: dirFrames,
                scene: preset.logoPartsScene,
              );
              framesDir = dirFrames.path;
            } else {
              final key = logoLoopCacheKey(
                logoFile: File(preset.logoPath!),
                variant: _logoCubeVariant(preset),
              );
              final dirFrames =
                  Directory(p.join(dir.path, 'logo_loop_$key'));
              await LogoLoopService.generateFrames(
                logoFile: File(preset.logoPath!),
                outDir: dirFrames,
                facePaths: preset.logoCubeFacePaths,
                tiltX: preset.logoCubeTilt,
                speedSec: preset.logoCubeSpeedSec,
                clockwise: preset.logoCubeDirection != 'ccw',
                pedestal: preset.logoCubePedestal,
              );
              framesDir = dirFrames.path;
            }
          } catch (_) {
            stillPath = preset.logoPath;
            notes.add(
              'Rotating logo could not be rendered — showing it as a still.',
            );
          }
        }
      }
      // final3 default logo (demo v4): the user's green-screen
      // rotating-cube video — only when no user logo was picked
      // (a picked logo keeps its generated-frames behaviour) and
      // no .mov won either. Missing bundle → null → the
      // existing path (fail soft).
      String? gsPath;
      if (!logoHidden &&
          !videoLogoResolved &&
          preset.logoPath == null &&
          movPath == null &&
          preset.finalIs3Ribbon &&
          preset.logoRotate &&
          framesDir == null &&
          stillPath == null) {
        final gs =
            await svc.ensureLogoGsFile(assetPath: preset.logoGsAssetPath);
        gsPath = gs?.path;
      }
      // v1.5.1 (#47): rotation OFF + default logo → the keyed
      // still frame of the same logo (the preview's still).
      if (!logoHidden &&
          !videoLogoResolved &&
          preset.finalIs3Ribbon &&
          !preset.logoRotate &&
          movPath == null &&
          framesDir == null &&
          stillPath == null) {
        final framePng = await _extractAsset(
          preset.logoGsFrameAssetPath,
          dir,
          'reel_logo_frame_$stamp.png',
        );
        if (framePng != null) stillPath = framePng.path;
      }
      // Clock font: bundled DejaVu → a system font → none (the
      // capsule then shows only its date face; a note says so).
      String? clockFont;
      final dejaVu = await svc.ensureDejaVuFile();
      clockFont = dejaVu?.path ?? FfmpegService.findFontFile();
      if (clockFont == null) {
        notes.add(
          'Clock font not found — only the date will show in the capsule '
          'aayegi.',
        );
      }
      // Hotfix (audit C3): the mov's ping-pong is pre-rendered
      // as ONE finite cycle file; the parity graph only loops
      // that file (the in-graph reverse over the infinite mov
      // input is gone). Skipped when the green-screen source
      // already won (it takes precedence in the graph). A
      // failed render leaves pingPongPath null — the graph
      // then uses the frames/still sources resolved above, or
      // skips the logo stack with this note.
      String? pingPongPath;
      if (movPath != null && gsPath == null) {
        pingPongPath = await FfmpegService.prepareLogoPingPongCycle(
          movPath: movPath,
          outputPath: p.join(dir.path, 'reel_logo_cycle_$stamp.mov'),
          cropW: kParityLogoCropW,
          cropH: kParityLogoCropH,
          cropX: kParityLogoCropX,
          cropY: kParityLogoCropY,
        );
        if (pingPongPath == null) {
          notes.add(
            'The rotating logo cycle did not render — exporting from another '
            'logo source.',
          );
        }
      }
      final parityOut = p.join(dir.path, 'reel_parity_$stamp.mp4');
      final cmd = buildParityTemplateCommand(
        input: input,
        output: parityOut,
        assets: assets,
        logoGsPath: gsPath,
        logoPingPongPath: pingPongPath,
        logoFramesDir: framesDir,
        logoStillPng: stillPath,
        clockFontFile: clockFont,
        exportStart: DateTime.now(),
        videoBitrateKbps: settings.videoBitrateKbps,
        // §9: the capsule TIME face prints in the style's text
        // colour (white for both historic looks).
        capsuleTextColor: preset.resolvedCapsuleStyle.textColor,
      );
      final res = await _runStage(
        cmd,
        0.58,
        0.76,
        expectedMs: reelMs,
        intermediate: intermediate,
        onProgress: onProgress,
      );
      if (res.ok) return parityOut;
      notes.add('Animated template pass failed. ${res.logs}');
      return null;
    } on _ExportCancelled {
      rethrow;
    } catch (e) {
      notes.add('Animated template pass failed ($e).');
      return null;
    }
  }

  /// Step 5c — the reporter block overlay (v1.5.1, fix #50).
  /// Renders the reporter PNG via [renderReporterOverlayPng] at
  /// the parity geometry for the EFFECTIVE preset's variant and
  /// overlays it at 0:0 (the PNG is full-frame). Returns the new
  /// output path, or null when skipped (a note explains why).
  static Future<String?> _applyReporterOverlay({
    required String input,
    required Directory dir,
    required int stamp,
    required ChannelPreset preset,
    required int width,
    required int height,
    required String photoPath,
    required String name,
    required String? fontFamily,
    required Map<String, ElementOverride> overrides,
    required List<String> notes,
    int? reelMs,
    void Function(double progress)? onProgress,
    // Export-speed: true when a later stage re-encodes this output.
    bool intermediate = false,
  }) async {
    try {
      // Bug 8: a name WITHOUT a photo still renders its ribbon —
      // only a PRESENT-but-missing photo file skips the block.
      if (photoPath.isNotEmpty && !await File(photoPath).exists()) {
        notes.add(
          'Reporter photo not found — exporting without the reporter '
          'is in progress.',
        );
        return null;
      }
      final g = ParityGeometry(
        width.toDouble(),
        height.toDouble(),
        variant: ParityVariant.fromId(preset.finalVariant),
        overrides: overrides,
      );
      final png = await renderReporterOverlayPng(
        dir: dir,
        g: g,
        photoPath: photoPath,
        name: name,
        fontFamily: fontFamily,
      );
      if (png == null) {
        notes.add(
          'Reporter photo did not render — without the reporter '
          'export is in progress.',
        );
        return null;
      }
      final reporterOut = p.join(dir.path, 'reel_reporter_$stamp.mp4');
      final cmd = '-y -i ${FfmpegService.q(input)} '
          '-i ${FfmpegService.q(png.path)} '
          '-filter_complex "[0:v][1:v]overlay=0:0[vout]" '
          '-map "[vout]" -map 0:a? '
          '-c:v libx264 -preset veryfast -crf 23 -c:a copy '
          '-movflags +faststart ${FfmpegService.q(reporterOut)}';
      final res = await _runStage(
        cmd,
        0.79,
        0.80,
        expectedMs: reelMs,
        intermediate: intermediate,
        onProgress: onProgress,
      );
      if (res.ok) return reporterOut;
      notes.add('Reporter overlay not applied. ${res.logs}');
      return null;
    } on _ExportCancelled {
      rethrow;
    } catch (e) {
      notes.add('Reporter overlay not applied ($e).');
      return null;
    }
  }

  static Future<String?> _overlayRotatingLogo({
    required String input,
    required Directory dir,
    required int stamp,
    required ChannelPreset preset,
    required int width,
    required int height,
    required bool topRibbonEnabled,
    AssetDownloadService? assetService,
    required List<String> notes,
    ExportSettings settings = const ExportSettings(),
    int? reelMs,
    void Function(double progress)? onProgress,
    // Export-speed: true when a later stage re-encodes this output.
    bool intermediate = false,
  }) async {
    final logoOut = p.join(dir.path, 'reel_logo_$stamp.mp4');
    try {
      // v1.20.0 (Logo Maker export wiring): the same maker
      // rule as the parity pass — non-default Logo Maker
      // settings style THIS overlay too, through the same two
      // commands and the same bug rect (frames via the loop
      // command, a styled still via the still command). A
      // failed maker pass falls through to the standard
      // sources below with a note; default/absent settings
      // skip the block and nothing here changes.
      final makerSettings = logoMakerExportSettings(preset);
      if (makerSettings != null) {
        final makerLogo = await LogoMakerExportService.resolveForExport(
          preset: preset,
          settings: makerSettings,
          dir: dir,
          stamp: stamp,
        );
        if (makerLogo == null) {
          notes.add(
            'Logo Maker look could not be rendered — exporting '
            'with the standard logo.',
          );
        } else {
          final makerCmd = makerLogo.framesDir != null
              ? FfmpegService.logoLoopOverlayCommand(
                  input: input,
                  output: logoOut,
                  width: width,
                  height: height,
                  topRibbonEnabled: topRibbonEnabled,
                  framesDir: makerLogo.framesDir,
                  videoBitrateKbps: settings.videoBitrateKbps,
                )
              : FfmpegService.logoStillOverlayCommand(
                  input: input,
                  output: logoOut,
                  width: width,
                  height: height,
                  topRibbonEnabled: topRibbonEnabled,
                  logoPath: makerLogo.stillPath!,
                  videoBitrateKbps: settings.videoBitrateKbps,
                );
          final makerRes = await _runStage(
            makerCmd,
            0.70,
            0.78,
            expectedMs: reelMs,
            intermediate: intermediate,
            onProgress: onProgress,
          );
          if (makerRes.ok) return logoOut;
          notes.add(
            'Logo Maker logo pass failed — exporting with the '
            'standard logo.',
          );
        }
      }
      // Build 12 (point #13): a logo VIDEO source — keyed
      // frames when they exist (the preview flipbook's own
      // frames), a keyed still when only the colour is known,
      // and the raw video (looped, unkeyed — it still moves as
      // the source does) when no solid background was found.
      if (preset.logoMediaKind == 'video' && preset.logoVideoPath != null) {
        final videoFile = File(preset.logoVideoPath!);
        if (!await videoFile.exists()) {
          notes.add(
            'Logo video file not found — export without the logo '
            'is in progress.',
          );
          return null;
        }
        final keyedDir = preset.logoKeyedFramesDir;
        final hasKeyedFrames = keyedDir != null &&
            await File(p.join(keyedDir, 'frame_00.png')).exists();
        final String cmd;
        if (hasKeyedFrames && preset.logoRotate) {
          cmd = FfmpegService.logoLoopOverlayCommand(
            input: input,
            output: logoOut,
            width: width,
            height: height,
            topRibbonEnabled: topRibbonEnabled,
            framesDir: keyedDir,
            videoBitrateKbps: settings.videoBitrateKbps,
          );
        } else if (hasKeyedFrames || preset.logoVideoKeyColor != null) {
          final still = hasKeyedFrames
              ? p.join(keyedDir, 'frame_00.png')
              : (await LogoKeyService.extractKeyedStill(
                  video: videoFile,
                  workDir: dir,
                  keyArgb: preset.logoVideoKeyColor!,
                  name: 'reel_logo_keyed_$stamp.png',
                ))?.path;
          if (still == null) {
            notes.add(
              'Logo video could not be keyed — without the logo '
              'export is in progress.',
            );
            return null;
          }
          cmd = FfmpegService.logoStillOverlayCommand(
            input: input,
            output: logoOut,
            width: width,
            height: height,
            topRibbonEnabled: topRibbonEnabled,
            logoPath: still,
            videoBitrateKbps: settings.videoBitrateKbps,
          );
        } else if (!preset.logoRotate) {
          final still = await LogoKeyService.extractStill(
            video: videoFile,
            workDir: dir,
            name: 'reel_logo_still_$stamp.png',
          );
          if (still == null) {
            notes.add(
              'Logo video overlay failed — without the logo '
              'export is in progress.',
            );
            return null;
          }
          cmd = FfmpegService.logoStillOverlayCommand(
            input: input,
            output: logoOut,
            width: width,
            height: height,
            topRibbonEnabled: topRibbonEnabled,
            logoPath: still.path,
            videoBitrateKbps: settings.videoBitrateKbps,
          );
        } else {
          cmd = FfmpegService.logoLoopOverlayCommand(
            input: input,
            output: logoOut,
            width: width,
            height: height,
            topRibbonEnabled: topRibbonEnabled,
            videoPath: videoFile.path,
            videoBitrateKbps: settings.videoBitrateKbps,
          );
        }
        final res = await _runStage(
          cmd,
          0.70,
          0.78,
          expectedMs: reelMs,
          intermediate: intermediate,
          onProgress: onProgress,
        );
        if (res.ok) return logoOut;
        notes.add(
          'Logo video overlay failed — exporting without the logo.',
        );
        return null;
      }
      final userLogo = preset.logoPath;
      if (userLogo != null && await File(userLogo).exists()) {
        // v1.5.1 (#47): rotation OFF → the still twin command at
        // the same bug rect; ON → the generated-frames loop.
        if (!preset.logoRotate) {
          final stillCmd = FfmpegService.logoStillOverlayCommand(
            input: input,
            output: logoOut,
            width: width,
            height: height,
            topRibbonEnabled: topRibbonEnabled,
            logoPath: userLogo,
            videoBitrateKbps: settings.videoBitrateKbps,
          );
          final res = await _runStage(
            stillCmd,
            0.70,
            0.78,
            expectedMs: reelMs,
            intermediate: intermediate,
            onProgress: onProgress,
          );
          if (res.ok) return logoOut;
          notes.add('Logo overlay failed — exporting without the logo.');
          return null;
        }
        // ANIMATION MODE (2026-11-30): Cube mode renders the
        // cube loop even though parts are defined; Front mode
        // renders the parts frames.
        final partsAnimate = logoPartsAnimateAsParts(
          preset.logoParts,
          preset.logoPartsScene,
        );
        final key = partsAnimate
            ? logoLoopCacheKey(
                logoFile: File(userLogo),
                variant: _logoPartsVariant(preset, File(userLogo)),
              )
            : logoLoopCacheKey(
                logoFile: File(userLogo),
                variant: _logoCubeVariant(preset),
              );
        final framesDir = Directory(p.join(dir.path, 'logo_loop_$key'));
        if (partsAnimate) {
          await LogoPartsService.generatePartsFrames(
            parts: preset.logoParts,
            outDir: framesDir,
            scene: preset.logoPartsScene,
          );
        } else {
          await LogoLoopService.generateFrames(
            logoFile: File(userLogo),
            outDir: framesDir,
            facePaths: preset.logoCubeFacePaths,
            tiltX: preset.logoCubeTilt,
            speedSec: preset.logoCubeSpeedSec,
            clockwise: preset.logoCubeDirection != 'ccw',
            pedestal: preset.logoCubePedestal,
          );
        }
        final cmd = FfmpegService.logoLoopOverlayCommand(
          input: input,
          output: logoOut,
          width: width,
          height: height,
          topRibbonEnabled: topRibbonEnabled,
          framesDir: framesDir.path,
          videoBitrateKbps: settings.videoBitrateKbps,
        );
        final res = await _runStage(
          cmd,
          0.70,
          0.78,
          expectedMs: reelMs,
          intermediate: intermediate,
          onProgress: onProgress,
        );
        if (res.ok) return logoOut;
        notes.add('Logo overlay failed — exporting without the logo.');
        return null;
      }
      // Default logo: the pre-rendered mov when it is on the device.
      final svc = assetService ?? const AssetDownloadService();
      final mov = await svc.cachedLogoMov();
      if (mov != null) {
        // Hotfix (audit C3): pre-render ONE finite ping-pong
        // cycle of the mov, then loop that small file in the
        // overlay graph. The old in-graph reverse over the
        // infinite mov input buffered without bound. A failed
        // cycle render falls through to the generated loop
        // below, like a failed mov pass did before.
        final cyclePath = await FfmpegService.prepareLogoPingPongCycle(
          movPath: mov.path,
          outputPath: p.join(dir.path, 'reel_logo_cycle_$stamp.mov'),
          cropW: FfmpegService.logoMovCropW,
          cropH: FfmpegService.logoMovCropH,
          cropX: FfmpegService.logoMovCropX,
          cropY: FfmpegService.logoMovCropY,
        );
        if (cyclePath != null) {
          final cmd = FfmpegService.logoLoopOverlayCommand(
            input: input,
            output: logoOut,
            width: width,
            height: height,
            topRibbonEnabled: topRibbonEnabled,
            pingPongPath: cyclePath,
            videoBitrateKbps: settings.videoBitrateKbps,
          );
          final res = await _runStage(
            cmd,
            0.70,
            0.78,
            expectedMs: reelMs,
            intermediate: intermediate,
            onProgress: onProgress,
          );
          if (res.ok) return logoOut;
          notes.add(
            'Rotating logo (mov) failed — trying with the generated loop '
            'is in progress.',
          );
        } else {
          notes.add(
            'The rotating logo cycle did not render — generated '
            'loop is being tried.',
          );
        }
      } else {
        notes.add(
          'Rotating logo mov has not downloaded yet — the generated '
          'rotating logo is being used.',
        );
      }
      final initial = preset.name.trim().isEmpty
          ? 'N'
          : preset.name.trim()[0].toUpperCase();
      final key = logoLoopCacheKey(
        initial: initial,
        variant: _logoCubeVariant(preset),
      );
      final framesDir = Directory(p.join(dir.path, 'logo_loop_$key'));
      // (No parts branch here: parts are split from a picked
      // logo file — the default initial tile has none.)
      await LogoLoopService.generateFrames(
        outDir: framesDir,
        initial: initial,
        facePaths: preset.logoCubeFacePaths,
        tiltX: preset.logoCubeTilt,
        speedSec: preset.logoCubeSpeedSec,
        clockwise: preset.logoCubeDirection != 'ccw',
        pedestal: preset.logoCubePedestal,
      );
      final cmd = FfmpegService.logoLoopOverlayCommand(
        input: input,
        output: logoOut,
        width: width,
        height: height,
        topRibbonEnabled: topRibbonEnabled,
        framesDir: framesDir.path,
        videoBitrateKbps: settings.videoBitrateKbps,
      );
      final res = await _runStage(
        cmd,
        0.70,
        0.78,
        expectedMs: reelMs,
        intermediate: intermediate,
        onProgress: onProgress,
      );
      if (res.ok) return logoOut;
      notes.add('Logo overlay failed — exporting without the logo.');
      return null;
    } on _ExportCancelled {
      rethrow;
    } catch (e) {
      notes.add('Logo overlay failed ($e) — exporting without the logo.');
      return null;
    }
  }

  /// Step 5b — watermark overlay (Phase 8). Returns the new output
  /// path, or null when the watermark is off (the normal case for a
  /// preset with the toggle off — no note) or the pass failed (a
  /// note explains it; the export continues without a watermark).
  static Future<String?> _overlayWatermark({
    required String input,
    required Directory dir,
    required int stamp,
    required ChannelPreset preset,
    required int width,
    required int height,
    required List<String> notes,
    ExportSettings settings = const ExportSettings(),
    int? reelMs,
    void Function(double progress)? onProgress,
    // Export-speed: true when a later stage re-encodes this output.
    bool intermediate = false,
    Map<String, ElementOverride> overrides = const {},
  }) async {
    if (!preset.watermarkEnabled) return null;
    // v1.5.0 (#33): a watermark the user removed in the Elements
    // panel is skipped exactly like the preset toggle being off.
    final wmOv = overrideFor(overrides, NewsElement.overlay);
    if (wmOv.hidden) return null;
    final wmOut = p.join(dir.path, 'reel_watermark_$stamp.mp4');
    try {
      final wmPng = await renderWatermarkImage(
        preset: preset,
        dir: dir,
        width: width,
        height: height,
      );
      // #33 move/resize: the watermark PNG is a full-frame layer —
      // scale it, re-pad it onto a transparent canvas and crop
      // the frame window at the shifted origin. Failure keeps the
      // designed PNG (with a note), never blocks the export.
      var wmPath = wmPng.path;
      if (!wmOv.isIdentity) {
        final tw = (width * wmOv.scale).round();
        final th = (height * wmOv.scale).round();
        final canvasW = tw > width ? tw : width;
        final canvasH = th > height ? th : height;
        final padX = (canvasW - tw) ~/ 2;
        final padY = (canvasH - th) ~/ 2;
        final cropX =
            (padX - (wmOv.dx * width).round()).clamp(0, canvasW - width);
        final cropY =
            (padY - (wmOv.dy * height).round()).clamp(0, canvasH - height);
        final moved = p.join(dir.path, 'watermark_moved_$stamp.png');
        final movedRes = await FfmpegService.run(
          '-y -i ${FfmpegService.q(wmPng.path)} '
          '-vf "format=rgba,scale=$tw:$th,'
          'pad=$canvasW:$canvasH:$padX:$padY:color=0x00000000,'
          'crop=$width:$height:$cropX:$cropY" '
          '${FfmpegService.q(moved)}',
        );
        if (movedRes.ok) {
          wmPath = moved;
        } else {
          notes.add(
            'The watermark\'s manual position/size was not applied — '
            'exporting with the designed position.',
          );
        }
      }
      final res = await _runStage(
        FfmpegService.watermarkOverlayCommand(
          input: input,
          watermarkPngPath: wmPath,
          output: wmOut,
          videoBitrateKbps: settings.videoBitrateKbps,
        ),
        0.78,
        0.80,
        expectedMs: reelMs,
        intermediate: intermediate,
        onProgress: onProgress,
      );
      if (res.ok) return wmOut;
      notes.add(
        'Watermark could not be applied — exporting without the watermark '
        'is in progress.',
      );
      return null;
    } on _ExportCancelled {
      rethrow;
    } catch (e) {
      notes.add(
        'Watermark could not be applied ($e) — exporting without the watermark '
        'is in progress.',
      );
      return null;
    }
  }

  /// The PIP composite command (P0-3) — a pure builder so tests
  /// can prove the position/scale actually reach the ffmpeg
  /// graph. The inset loops (`-stream_loop -1`) so a short PIP
  /// clip covers the whole reel; `-shortest` ends the pass with
  /// the main video. Audio is the main video's own.
  static String pipPassCommand({
    required String input,
    required String pipPath,
    required PipPosition position,
    required double scale,
    required String output,
    int? videoBitrateKbps,
  }) {
    final videoArgs = videoBitrateKbps == null
        ? '-c:v libx264 -preset veryfast -crf 23'
        : '-c:v libx264 -preset veryfast '
            '-b:v ${videoBitrateKbps}k '
            '-maxrate ${(videoBitrateKbps * 3 / 2).round()}k '
            '-bufsize ${videoBitrateKbps * 2}k';
    final filter = pipOverlayFilter(
      pipLabel: '[1:v]',
      position: position,
      pipScale: scale,
      margin: 24,
      outLabel: '[vout]',
    );
    return '-y -i ${FfmpegService.q(input)} '
        '-stream_loop -1 -i ${FfmpegService.q(pipPath)} '
        '-filter_complex "$filter" '
        '-map "[vout]" -map 0:a? '
        '$videoArgs -c:a aac -ar 48000 -ac 2 -shortest '
        '${FfmpegService.q(output)}';
  }

  /// Step 5d — PIP inset overlay (P0-3). Returns the new output
  /// path, or null when the pass failed (a note explains it; the
  /// export continues without the inset — never a failed export
  /// over a decorative inset, and never a silent skip either).
  static Future<String?> _applyPipOverlay({
    required String input,
    required Directory dir,
    required int stamp,
    required String pipPath,
    required PipPosition position,
    required double scale,
    required List<String> notes,
    ExportSettings settings = const ExportSettings(),
    int? reelMs,
    void Function(double progress)? onProgress,
    // Export-speed: true when a later stage re-encodes this output.
    bool intermediate = false,
  }) async {
    final pipOut = p.join(dir.path, 'reel_pip_$stamp.mp4');
    try {
      final res = await _runStage(
        pipPassCommand(
          input: input,
          pipPath: pipPath,
          position: position,
          scale: scale,
          output: pipOut,
          videoBitrateKbps: settings.videoBitrateKbps,
        ),
        0.80,
        0.80,
        expectedMs: reelMs,
        intermediate: intermediate,
        onProgress: onProgress,
      );
      if (res.ok) return pipOut;
      notes.add(
        'PIP could not be applied — exporting without PIP.',
      );
      return null;
    } on _ExportCancelled {
      rethrow;
    } catch (e) {
      notes.add(
        'PIP could not be applied ($e) — exporting without PIP.',
      );
      return null;
    }
  }

  /// Step 6 — intro/outro assembly. Returns the assembled path, or
  /// null when there is nothing to assemble (both off / intro
  /// unavailable). The intro is prepended only when its file is on
  /// the device; a missing intro is a NOTE, never a crash and never
  /// a fake "intro added". The outro is a 3 s end card — the branding
  /// end card (channel name + real social handles) when the preset
  /// has handles, else the template PNG as before.
  static Future<String?> _assembleIntroOutro({
    required String main,
    required Directory dir,
    required int stamp,
    required ChannelPreset preset,
    required File templatePng,
    required int width,
    required int height,
    AssetDownloadService? assetService,
    required List<String> notes,
    ExportSettings settings = const ExportSettings(),
    int? reelMs,
    void Function(double progress)? onProgress,
    String? videoIntroPath,
    String? makerRevealIntroPath,
  }) async {
    final segments = <String>[];

    // v1.25.0 (G1): the Logo Maker reveal segment — FIRST of
    // all: it is the channel logo's own sting, ahead of the
    // generic intro templates below (their relative order is
    // unchanged). It arrives already normalized (export dims
    // + fps + codecs, silent stereo track) from
    // LogoRevealIntroService, so it joins the concat directly
    // like the still outro segment does.
    if (makerRevealIntroPath != null) {
      segments.add(makerRevealIntroPath);
    }

    // Built-in video intro template segment (v1.2.0) — always FIRST
    // when the project has one applied. Normalized like the channel
    // intro; a failed normalize is a note, never a crash.
    final vtplPath = videoIntroPath;
    if (vtplPath != null) {
      final hasAudio = await probeHasAudio(File(vtplPath));
      final vtplNorm = p.join(dir.path, 'reel_vtpl_norm_$stamp.mp4');
      final res = await _runStage(
        FfmpegService.normalizeWithAudioCommand(
          input: vtplPath,
          trimStart: 0,
          trimEnd: 30,
          width: width,
          height: height,
          output: vtplNorm,
          addSilentAudio: !hasAudio,
          fps: settings.fps,
          videoBitrateKbps: settings.videoBitrateKbps,
          audioBitrateKbps: settings.audioBitrateKbps,
        ),
        0.80,
        0.82,
        expectedMs: 17000,
        onProgress: onProgress,
      );
      if (res.ok) {
        segments.add(vtplNorm);
      } else {
        notes.add(
          'Video intro template was not ready — without the intro '
          'export is in progress.',
        );
      }
    }

    if (preset.showIntro) {
      final svc = assetService ?? const AssetDownloadService();
      File? intro;
      try {
        // v1.3.0 (§9.9): the intro ships BUNDLED with the app —
        // cache → bundle first, the (currently unconfigured)
        // download URL only as a last resort.
        intro = await svc.ensureIntroFile(assetPath: preset.introAssetPath);
        intro ??= await svc.getIntroVideo(
          url: AppConfig.nigraanIntroUrl,
        );
      } catch (e) {
        intro = null;
        notes.add(
          'Intro did not download ($e) — exporting without the intro '
          'is in progress.',
        );
      }
      if (intro != null) {
        final hasAudio = await probeHasAudio(intro);
        final introNorm = p.join(dir.path, 'reel_intro_$stamp.mp4');
        final res = await _runStage(
          FfmpegService.normalizeWithAudioCommand(
            input: intro.path,
            trimStart: 0,
            trimEnd: 10,
            width: width,
            height: height,
            output: introNorm,
            addSilentAudio: !hasAudio,
            // v1.3.0 (§9.9): the Final template's intro is
            // normalised with BLURRED FILL (the reference
            // treatment), never centre-cropped.
            blurFill: preset.templateKind == 'nigraanFinal',
            fps: settings.fps,
            videoBitrateKbps: settings.videoBitrateKbps,
            audioBitrateKbps: settings.audioBitrateKbps,
          ),
          0.80,
          0.83,
          expectedMs: 10000,
          onProgress: onProgress,
        );
        if (res.ok) {
          segments.add(introNorm);
        } else {
          notes.add(
            'Intro was not ready — exporting without the intro.',
          );
        }
      }
    } else {
      notes.add('Intro is off — exporting without the intro.');
    }

    segments.add(main);

    if (preset.showOutro) {
      // Branding end card (Phase 8) when the channel has real social
      // handles — name + handles, never placeholders; otherwise the
      // template frame as before. A failed end-card render falls
      // back to the template frame with a note.
      var outroImage = templatePng;
      if (preset.hasSocialHandles) {
        try {
          outroImage = await renderBrandingEndCardImage(
            preset: preset,
            dir: dir,
            width: width,
            height: height,
          );
        } catch (_) {
          notes.add(
            'End card was not created — the template frame is being used as the outro '
            'is being used.',
          );
        }
      }
      final outroSeg = p.join(dir.path, 'reel_outro_$stamp.mp4');
      final res = await _runStage(
        FfmpegService.stillSegmentCommand(
          imagePath: outroImage.path,
          durationSec: 3,
          width: width,
          height: height,
          output: outroSeg,
          fps: settings.fps,
          videoBitrateKbps: settings.videoBitrateKbps,
          audioBitrateKbps: settings.audioBitrateKbps,
        ),
        0.83,
        0.86,
        expectedMs: 3000,
        onProgress: onProgress,
      );
      if (res.ok) {
        segments.add(outroSeg);
      } else {
        notes.add(
          'Outro card was not created — exporting without the outro.',
        );
      }
    }

    if (segments.length == 1) return null;
    final listFile = p.join(dir.path, 'reel_assemble_$stamp.txt');
    await File(listFile).writeAsString(
      segments
          .map((f) => "file '${f.replaceAll("'", "'\\''")}'")
          .join('\n'),
    );
    final assembled = p.join(dir.path, 'reel_assembled_$stamp.mp4');
    final res = await _runStage(
      FfmpegService.concatCommand(listFile: listFile, output: assembled),
      0.86,
      0.88,
      expectedMs: reelMs,
      onProgress: onProgress,
    );
    if (!res.ok) {
      notes.add(
        'Intro/outro join failed — the main video is being exported.',
      );
      return null;
    }
    return assembled;
  }

  /// Step 7 — caption burn-in: styled ASS first (full karaoke style),
  /// drawtext fallback second (Latin scripts only — drawtext cannot
  /// shape Urdu). Returns the burned path, or null when both attempts
  /// fail (a note explains it; the export continues without captions).
  static Future<String?> _burnInCaptions({
    required String input,
    required String assContent,
    required Directory dir,
    required int stamp,
    required VideoExportQuality quality,
    required List<String> notes,
    ExportSettings settings = const ExportSettings(),
    int? reelMs,
    void Function(double progress)? onProgress,
  }) async {
    final burned = p.join(
      dir.path,
      'reel_captioned_$stamp.mp4',
    );
    final assFile = File(p.join(dir.path, 'reel_captions_$stamp.ass'));
    await assFile.writeAsString(assContent);
    final scale = VideoExportService.scaleFor(quality, true);
    // Phase 9 — the export screen's real fps/bitrate: fps in the
    // filter chain, an explicit video bitrate replaces CRF 23, an
    // explicit audio bitrate re-encodes audio instead of `-c:a copy`.
    final videoArgs = settings.videoBitrateKbps == null
        ? '-c:v libx264 -preset veryfast -crf 23'
        : '-c:v libx264 -preset veryfast '
            '-b:v ${settings.videoBitrateKbps}k '
            '-maxrate ${(settings.videoBitrateKbps! * 3 / 2).round()}k '
            '-bufsize ${settings.videoBitrateKbps! * 2}k';
    final audioArgs = settings.audioBitrateKbps == null
        ? '-c:a copy'
        : '-c:a aac -b:a ${settings.audioBitrateKbps}k';
    final assCmd =
        '-y -i ${FfmpegService.q(input)} '
        '-vf "$scale,fps=${settings.fps},subtitles=${VideoExportService.escapeFilterPath(assFile.path)}" '
        '$videoArgs $audioArgs '
        '-movflags +faststart ${FfmpegService.q(burned)}';
    var res = await _runStage(
      assCmd,
      0.88,
      0.96,
      expectedMs: reelMs,
      onProgress: onProgress,
    );
    if (res.ok) return burned;
    final drawtext = await VideoExportService.buildDrawtextFilter(
      assContent: assContent,
      scale: scale,
      quality: quality,
      vertical: true,
    );
    if (drawtext != null) {
      final dtCmd =
          '-y -i ${FfmpegService.q(input)} '
          '-vf "$drawtext" '
          '$videoArgs $audioArgs '
          '-movflags +faststart ${FfmpegService.q(burned)}';
      res = await _runStage(
        dtCmd,
        0.88,
        0.96,
        expectedMs: reelMs,
        onProgress: onProgress,
      );
      if (res.ok) {
        notes.add(
          'Styled captions failed — plain captions were burned.',
        );
        return burned;
      }
    }
    notes.add(
      'Captions could not be burned — exporting without captions.',
    );
    return null;
  }
}
