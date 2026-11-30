/// News export manager (Bug 2) — the export's owner OUTSIDE any
/// screen's [State].
///
/// The old flow owned the export [Future] on [_ExportScreenState]:
/// popping the Export screen discarded the result (it looked
/// "failed"), while the orphaned native FFmpeg session kept
/// running — and a retry started a new run whose
/// `prepareForNewRun()` globally cancelled the first one. This
/// singleton owns the in-flight export for the app's lifetime:
///
///   - popping only unsubscribes the UI; re-pushing re-attaches
///     and shows live progress / the finished Open/Share state.
///   - single-flight: [startExport] while one is running returns
///     the existing future — a retry can never kill run 1.
///   - [cancel] sets the flag the export checks between stages
///     AND cancels only this export's FFmpeg sessions (scoped —
///     see [FfmpegService.cancelNewsExport]).
///   - a killed stage is reported as cancelled, not a generic
///     failure (see [ReelExportService] `_runStage`).
///
/// Progress / step / last result are [ValueNotifier]s so any UI
/// (the Export screen now, the in-place export panel next) can
/// subscribe and re-attach. No local-notification plugin: completion
/// surfaces by re-opening the export UI / in-app state.
///
/// The [runner] seam exists for tests: production runs the real
/// [ReelExportService.exportReel]; tests inject a fake that
/// completes from a [Completer].
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../news/channel_preset.dart';
import '../news/news_project.dart';
import 'crash_guard.dart';
import 'export_settings.dart';
import 'ffmpeg_service.dart';
import 'reel_export_service.dart';

/// The export work itself: production = [ReelExportService.exportReel].
typedef NewsExportRunner = Future<ReelExportResult> Function({
  required NewsProject project,
  required ChannelPreset preset,
  required ExportSettings settings,
  required bool Function() isCancelled,
  required void Function(double progress) onProgress,
  required void Function(String step) onStep,
});

Future<ReelExportResult> _defaultRunner({
  required NewsProject project,
  required ChannelPreset preset,
  required ExportSettings settings,
  required bool Function() isCancelled,
  required void Function(double progress) onProgress,
  required void Function(String step) onStep,
}) =>
    ReelExportService.exportReel(
      project: project,
      preset: preset,
      settings: settings,
      isCancelled: isCancelled,
      onProgress: onProgress,
      onStep: onStep,
      managerOwned: true,
    );

class NewsExportManager {
  NewsExportManager._();

  static final NewsExportManager instance = NewsExportManager._();

  NewsExportRunner _runner = _defaultRunner;

  /// Test seam: replace the real FFmpeg runner with a fake.
  /// Restored by [debugReset].
  @visibleForTesting
  void debugSetRunner(NewsExportRunner? runner) {
    _runner = runner ?? _defaultRunner;
  }

  /// Test seam: clear all state and restore the real runner.
  /// Force-clears even when an export is in flight — a test
  /// that failed mid-export must not poison the next test in
  /// the file (the orphaned runner's completion is ignored by
  /// the identical(_inFlight, tracked) guard in startExport,
  /// so it cannot clobber the next test's state).
  @visibleForTesting
  void debugReset() {
    _runner = _defaultRunner;
    _inFlight = null;
    _cancelRequested = false;
    _currentProject = null;
    _currentPreset = null;
    _currentSettings = null;
    progress.value = 0;
    status.value = '';
    lastResult.value = null;
  }

  Future<ReelExportResult>? _inFlight;
  bool _cancelRequested = false;

  NewsProject? _currentProject;
  ChannelPreset? _currentPreset;
  ExportSettings? _currentSettings;

  /// 0..1 progress of the in-flight (or last finished) export.
  final ValueNotifier<double> progress = ValueNotifier<double>(0);

  /// Human-readable stage text of the in-flight (or last) export.
  final ValueNotifier<String> status = ValueNotifier<String>('');

  /// The last finished export's result (null while one runs or
  /// before any export). Re-attaching UI reads this.
  final ValueNotifier<ReelExportResult?> lastResult =
      ValueNotifier<ReelExportResult?>(null);

  bool get isRunning => _inFlight != null;

  /// True once [cancel] was called for the in-flight export —
  /// the flag [ReelExportService.exportReel] checks between
  /// stages (passed as its `isCancelled`).
  bool get isCancelled => _cancelRequested;

  /// The in-flight export's future, when one is running.
  Future<ReelExportResult>? get inFlight => _inFlight;

  NewsProject? get currentProject => _currentProject;
  ChannelPreset? get currentPreset => _currentPreset;
  ExportSettings? get currentSettings => _currentSettings;

  /// True when the in-flight export (if any) belongs to [project].
  bool isExportingProject(NewsProject project) =>
      isRunning && _currentProject?.id == project.id;

  /// Starts the export — or, when one is already running,
  /// returns the existing future/state (single-flight: a retry
  /// can never kill run 1, and a second project waits its turn
  /// behind the same future).
  Future<ReelExportResult> startExport({
    required NewsProject project,
    required ChannelPreset preset,
    required ExportSettings settings,
  }) {
    final existing = _inFlight;
    if (existing != null) return existing;
    _cancelRequested = false;
    _currentProject = project;
    _currentPreset = preset;
    _currentSettings = settings;
    // Register the flight BEFORE any notifier assignment or the
    // runner call: both the status/progress assignments below
    // and the runner's synchronous onStep/onProgress fire
    // notifications, and subscribers must already see
    // isRunning=true when those land. (Before this, the panel
    // mirrored a stale isRunning=false — the status text showed
    // but the Cancel button never appeared until the next stage
    // update.)
    final flight = Completer<ReelExportResult>();
    _inFlight = flight.future;
    progress.value = 0;
    status.value = 'Export is starting…';
    lastResult.value = null;
    // Scoped-ffmpeg ownership: while this is set, other entry
    // points' prepareForNewRun()/cancel() leave this export's
    // sessions alone (see FfmpegService).
    FfmpegService.setNewsExportActive(true);
    // Future.sync: a runner that throws synchronously (instead
    // of returning a failed future) lands on the onError path
    // below instead of escaping startExport with the flight
    // left pending.
    final started = Future<ReelExportResult>.sync(() => _runner(
          project: project,
          preset: preset,
          settings: settings,
          isCancelled: () => _cancelRequested,
          onProgress: (v) => progress.value = v,
          onStep: (s) => status.value = s,
        ));
    started.then<ReelExportResult>(
      (result) {
        // Only the CURRENT flight may finish the manager: a
        // force-reset (debugReset) or a newer export must never
        // have its state clobbered by a stale completion.
        if (identical(_inFlight, flight.future)) _finish(result);
        if (!flight.isCompleted) flight.complete(result);
        return result;
      },
      onError: (Object e, StackTrace s) {
        // A runner that THROWS (instead of returning a failed
        // result) lands on the same failure UI a failed result
        // uses — and is reported, like the old screen's catch.
        CrashGuard.report(e, s, source: 'export.start');
        final result = ReelExportResult(
          success: false,
          error: 'Export failed: $e',
          failedStep: 'Export',
        );
        if (identical(_inFlight, flight.future)) _finish(result);
        if (!flight.isCompleted) flight.complete(result);
        return result;
      },
    );
    return flight.future;
  }

  void _finish(ReelExportResult result) {
    _inFlight = null;
    lastResult.value = result;
    progress.value = result.success ? 1.0 : 0;
    status.value = _cancelRequested
        ? 'Export cancelled.'
        : result.success
            ? 'Saved to the gallery.'
            : (result.error ?? 'Export failed.');
    FfmpegService.setNewsExportActive(false);
  }

  /// Cancels the in-flight export: sets the flag the export
  /// checks between stages and cancels only this export's
  /// in-flight FFmpeg pass. Never disposes anything — the export
  /// unwinds to the cancelled result on its own.
  void cancel() {
    if (!isRunning) return;
    _cancelRequested = true;
    status.value = 'Cancelling export…';
    unawaited(FfmpegService.cancelNewsExport());
  }
}
