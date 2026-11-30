/// In-place export panel (Bug 5, Part 1) — the full export UI
/// that used to live on a separate [ExportScreen] page, now
/// embedded in the Maker's Export panel (inside [ReelExportCard]).
///
/// Top Export → panel → Export starts the file directly: one tap
/// in the panel, no second page, no extra tap. The export itself
/// is owned by [NewsExportManager] (Bug 2), not this widget's
/// [State] — closing the panel only unsubscribes the UI.
///
/// The form's state lives in [ExportPanelController] so the Maker
/// can split the form across its drill-down sections (§10 Item A)
/// without losing the settings or the live progress when a section
/// unmounts. The form is also available as parts
/// ([ExportActionView], [ExportQualityPicker], [ExportAspectPicker],
/// [ExportFpsAudioRow], [ExportVideoBitratePicker],
/// [ExportEstimateView]) — the whole-form [ExportPanelContent]
/// just stacks them, so the AI Maker and the standalone tests
/// keep working unchanged. [ExportPosterContent] is the poster
/// section, a separate poster path from the Maker's "Save template
/// frame (poster)" button — keep both, do not silently merge.
///
/// Every widget key from the old screen is kept, so the existing
/// export tests keep finding them. Pricing is unchanged: export
/// resolution costs 0 coins (v1.2.0); only chroma key charges
/// (remote price_ns_chroma, fallback 50).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/coin_service.dart';
import '../../services/export_settings.dart';
import '../../services/feature_gate.dart';
import '../../services/news_export_manager.dart';
import '../../services/poster_export_service.dart';
import '../../services/pricing_service.dart';
import '../../services/reel_export_service.dart';
import '../../services/unity_ads_service.dart';
import '../channel_preset.dart';
import '../news_project.dart';

/// Maps the export quality index (0 = 720p, 1 = 1080p, 2 = 4K) to
/// the legacy priced [CoinFeature] (plan §15: 50 / 100 / 200 coins).
/// Pure — unit-tested in test/news_studio_phase10_test.dart.
///
/// v1.2.0: export resolution is NO LONGER charged in coins — Unity
/// interstitials play for the export instead (see
/// [UnityAdsService.showExportAds]; since v1.13.0 they run AFTER
/// the export has completed successfully — a failed or cancelled
/// export shows no ad). This mapping is retained only
/// for legacy compatibility; the export flow does not spend it.
CoinFeature coinFeatureForQuality(int quality) {
  switch (quality) {
    case 1:
      return CoinFeature.export1080p;
    case 2:
      return CoinFeature.export4k;
    default:
      return CoinFeature.export720p;
  }
}

/// The export form's state, hoisted out of the widget so the Maker
/// can render the form across its drill-down sections (§10 Item A)
/// without losing the settings or the live progress when a section
/// unmounts. The export itself stays owned by [NewsExportManager];
/// this only owns the panel's display state + the settings the user
/// picked. The Maker creates one controller per session and binds
/// the current project/preset on every build; [ExportPanelContent]
/// creates its own when none is passed, so the AI Maker and the
/// standalone tests keep working unchanged.
class ExportPanelController extends ChangeNotifier {
  ExportPanelController({
    required this.project,
    required this.preset,
    int initialQuality = 0,
  }) {
    // The Maker's aspect is the starting aspect: a project
    // switched to landscape in the Maker exports landscape unless
    // the user changes it here (audit 2026-11-29 — the screen
    // used to always start at 9:16, so a landscape project still
    // exported portrait unless the user re-picked it here).
    final aspect = project.aspect;
    _settings = ExportSettings(
      quality: initialQuality.clamp(0, 2),
      aspect: aspect == '16:9' || aspect == '1:1' ? aspect : '9:16',
    );
    // Bug 2: the export is owned by the manager, not this
    // controller — subscribe so closing the panel only
    // unsubscribes, and re-opening re-attaches to the live
    // progress / finished result instead of starting over.
    _manager.progress.addListener(_syncFromManager);
    _manager.status.addListener(_syncFromManager);
    _manager.lastResult.addListener(_syncFromManager);
    _syncFromManager();
  }

  NewsExportManager get _manager => NewsExportManager.instance;

  /// The bound project/preset — reassigned by [bind] when the
  /// Maker rebuilds with a new one. Public so the constructor can
  /// use initializing formals (the lint prefers them over an
  /// initializer-list copy).
  NewsProject project;
  ChannelPreset preset;
  late ExportSettings _settings;

  bool _exporting = false;
  double _progress = 0;
  String _status = '';
  String? _error;
  String? _failedStep;
  List<String> _notes = const [];
  String? _savedPath;
  int? _savedSizeBytes;
  // The path a size computation is already in flight for (the
  // manager notifies several times per finish — one lookup).
  String? _sizingPath;
  bool _disposed = false;

  ExportSettings get settings => _settings;
  bool get exporting => _exporting;
  bool get isManagerRunning => _manager.isRunning;
  double get progress => _progress;
  String get status => _status;
  String? get error => _error;
  String? get failedStep => _failedStep;
  List<String> get notes => _notes;
  String? get savedPath => _savedPath;
  int? get savedSizeBytes => _savedSizeBytes;

  /// Rebind to the current project/preset (the Maker calls this on
  /// every build, and [ExportPanelContent] on every update). A new
  /// project id resets the display state — a previous project's
  /// result must never paint here. Silent on purpose: it runs
  /// during build, and the parts read the fresh values in the
  /// same build; the manager listeners notify later when the
  /// export itself moves.
  void bind({
    required NewsProject project,
    required ChannelPreset preset,
  }) {
    final changed = project.id != this.project.id;
    this.project = project;
    this.preset = preset;
    if (changed) {
      _exporting = false;
      _progress = 0;
      _status = '';
      _error = null;
      _failedStep = null;
      _notes = const [];
      _savedPath = null;
      _savedSizeBytes = null;
      _sizingPath = null;
      _syncFromManager(notify: false);
    }
  }

  /// A setting changed in a picker. Ignored while an export runs
  /// (the pickers are disabled then anyway).
  void updateSettings(ExportSettings settings) {
    if (_exporting) return;
    _settings = settings;
    notifyListeners();
  }

  /// Mirrors the manager's state into this panel's display
  /// fields — but only for exports of THIS panel's project, so
  /// another project's export never paints here.
  void _syncFromManager({bool notify = true}) {
    if (_disposed) return;
    final manager = _manager;
    if (manager.currentProject?.id != project.id) return;
    final result = manager.lastResult.value;
    _exporting = manager.isRunning;
    _progress = manager.progress.value;
    _status = manager.status.value;
    if (!manager.isRunning && result != null) {
      _error = result.success ? null : result.error;
      _failedStep = result.failedStep;
      _notes = result.notes;
      _savedPath = result.outputPath;
    } else if (manager.isRunning) {
      _error = null;
      _failedStep = null;
      _notes = const [];
      _savedPath = null;
      _savedSizeBytes = null;
    }
    if (notify) notifyListeners();
    // Real file size from disk, once per finished export.
    if (!manager.isRunning &&
        result != null &&
        result.success &&
        result.outputPath != null &&
        _sizingPath != result.outputPath) {
      final path = result.outputPath!;
      _sizingPath = path;
      File(path).length().then((size) {
        if (!_disposed && _savedPath == path) {
          _savedSizeBytes = size;
          notifyListeners();
        }
      }).catchError((_) {});
    }
  }

  double? get _durationSec =>
      ReelExportService.estimatedDurationSec(project);

  /// Total coin cost of THIS export at the current settings.
  /// v1.2.0: resolution is FREE (720p / 1080p / 4K all cost 0 coins —
  /// Unity interstitials play alongside the export instead). The
  /// only remaining charge is the chroma-key price when the preset
  /// has chroma key on — that is the chroma feature's own price,
  /// not a resolution price. Shown on the Export button.
  /// Point #20: the chroma price is remote (price_ns_chroma,
  /// fallback 50); the button shows an amount only for a coin
  /// price — free / Pro-only / ad gates read 0 here and are
  /// enforced by PricingService.charge in [export].
  int get exportCostCoins {
    if (!preset.chromaEnabled) return 0;
    final PriceSpec s = PricingService.specOr(
      PricingService.keyNsChroma,
      fallbackCoins: CoinCosts.chromaKey,
    );
    return s.kind == PriceKind.coins ? s.coins : 0;
  }

  /// 'Estimated size: 13.3 MB (42s • 2500 kbps video + 128 kbps
  /// audio)' — or the honest no-estimate message when the
  /// duration is unknown.
  String get sizeEstimate {
    final label = _settings.estimatedSizeLabel(_durationSec);
    if (label == null) {
      return 'Size estimate: duration unknown — create the voiceover '
          'first.';
    }
    return 'Estimated size: $label '
        '(${_durationSec!.toStringAsFixed(0)}s • '
        '${_settings.effectiveVideoBitrateKbps} kbps video + '
        '${_settings.effectiveAudioBitrateKbps} kbps audio)';
  }

  /// 'Export: 720p • 30 fps • 720×1280 • H.264 + AAC'.
  String get estimateSummary =>
      'Export: ${_settings.qualityLabel} • ${_settings.fps} fps • '
      '${_settings.dims.$1}×${_settings.dims.$2} • H.264 + AAC';

  /// Starts the export (one tap). The export itself is owned by
  /// the manager — this only starts it and mirrors the result
  /// via [_syncFromManager]. The coin / kill-switch / ad rules
  /// below are the original [ExportPanelContent] ones, kept
  /// unchanged.
  Future<void> export() async {
    if (_exporting) return;
    // Bug 2: one export at a time, app-wide — never start (and
    // never charge chroma for) a second export while the manager
    // already runs one, even for another project.
    if (NewsExportManager.instance.isRunning) return;
    // Build 9 (v1.7.0, point #5): remote kill switch — a killed
    // export shows the polite closed message and never starts
    // (and never reaches the chroma charge below).
    if (FeatureGate.isKilled(KillableFeature.videoExport)) {
      _error = FeatureGate.killedMessage;
      _failedStep = 'Export';
      notifyListeners();
      return;
    }
    final validationError = _settings.error;
    if (validationError != null) {
      _error = validationError;
      _failedStep = 'Settings';
      notifyListeners();
      return;
    }
    // COINS (v1.2.0): export resolution costs NO coins any more —
    // the old 720p 50 / 1080p 100 / 4K 200 charge is abolished;
    // Unity interstitials play for the export instead — since
    // v1.13.0 ONLY after it completes successfully (see the end of
    // this method). The ONLY charge left here is chroma key
    // when the preset has chroma on — the chroma feature's own
    // price (plan §15), not a resolution price; the chroma pass runs
    // inside this export. A failed export does NOT auto-refund —
    // no refund function exists server-side; the charge is per
    // export attempt, stated on the button. Admins are waived
    // server-side.
    // Point #20: that chroma charge now resolves through
    // PricingService (price_ns_chroma, fallback 50) — a coin
    // price spends as before; free passes; "pro" gates the
    // export for non-Pro users; "ad" takes one rewarded ad
    // before the export starts. Any failure aborts BEFORE the
    // export (and before the alongside interstitials below).
    if (preset.chromaEnabled) {
      final spendResult = await PricingService.charge(
        PricingService.keyNsChroma,
        reason: CoinCosts.reasonFor(CoinFeature.chromaKey),
        fallbackCoins: CoinCosts.chromaKey,
      );
      if (!spendResult.ok) {
        if (_disposed) return;
        _error = spendResult.error == PricingService.errorProRequired
            ? 'Chroma key is for Pro users only — turn chroma '
                'turn it off and export, or get Pro.'
            : spendResult.error == PricingService.errorAdNotCompleted
                ? 'The ad for chroma key did not complete — '
                    'the export did not start.'
                : spendResult.error == 'insufficient_balance'
                    ? 'Not enough coins — for this export '
                        '$exportCostCoins coins are needed '
                        '(Chroma key). Watch Ads se kamayein.'
                    : 'Coins could not be charged (${spendResult.error}) '
                        '— the export did not start.';
        _failedStep = 'Coins';
        notifyListeners();
        return;
      }
    }
    _exporting = true;
    _progress = 0;
    _status = 'Export is starting…';
    _error = null;
    _failedStep = null;
    _notes = const [];
    _savedPath = null;
    _savedSizeBytes = null;
    _sizingPath = null;
    notifyListeners();
    // Bug 2: the export is owned by the manager now — this
    // panel only STARTS it and mirrors its progress/result via
    // [_syncFromManager]. Closing the panel unsubscribes the UI
    // only; the export runs on, and re-opening re-attaches.
    // Single-flight: if one is already running, startExport
    // returns that future (guarded above, so this is a fresh
    // start in practice).
    final result = await _manager.startExport(
      project: project,
      preset: preset,
      settings: _settings,
    );
    if (_disposed) return;
    // The display state was already mirrored by the manager
    // listener; this continuation only owns the success-only ad
    // sequence (v1.13.0: an ad is owed ONLY for a completed
    // export — a failed or cancelled export shows no ad at all).
    // Counts are the v1.2.0 ones via the shared mapping (720p →
    // 1, 1080p / 4K → 2 back-to-back); Pro users are suppressed
    // inside showExportAds (point #10). Awaited so the sequence
    // finishes while this panel is still up; showExportAds
    // swallows every failure, so a failed ad can never mark a
    // finished export as failed.
    if (result.success && !_manager.isCancelled) {
      await UnityAdsService.showExportAds(
        UnityAdsService.exportAdCountForQuality(_settings.quality),
      );
    }
  }

  /// Cancels the running export through the manager — it sets the
  /// flag the export checks between stages AND cancels only this
  /// export's ffmpeg pass. No dispose() cancel ever: closing the
  /// panel only unsubscribes the UI.
  void cancel() {
    if (!_exporting) return;
    _manager.cancel();
  }

  /// Opens the finished export in the system viewer. Returns the
  /// error text when it could not be opened (the caller shows
  /// it); null on success (or when there is nothing saved yet).
  Future<String?> openSaved() async {
    final path = _savedPath;
    if (path == null) return null;
    try {
      await OpenFilex.open(path);
      return null;
    } catch (e) {
      return '$e';
    }
  }

  /// Shares the finished export. Returns the error text when it
  /// could not be shared; null on success (or when there is
  /// nothing saved yet).
  Future<String?> shareSaved() async {
    final path = _savedPath;
    if (path == null) return null;
    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path)]),
      );
      return null;
    } catch (e) {
      return '$e';
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _manager.progress.removeListener(_syncFromManager);
    _manager.status.removeListener(_syncFromManager);
    _manager.lastResult.removeListener(_syncFromManager);
    super.dispose();
  }
}

/// The Export action + live progress / error / saved result — the
/// first block of the export form. Reads [ExportPanelController]
/// and rebuilds on its notifications, so the Maker can show it in
/// its own 'Export' section while the whole-form
/// [ExportPanelContent] keeps working unchanged. All keys kept.
class ExportActionView extends StatelessWidget {
  const ExportActionView({super.key, required this.controller});

  final ExportPanelController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The Export action FIRST — the panel host is short, so
            // the button + progress must be reachable without
            // scrolling; settings follow below.
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    key: const Key('startExportButton'),
                    onPressed: (c.exporting || c.isManagerRunning)
                        ? null
                        : () => unawaited(c.export()),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF7C3AED),
                    ),
                    child: Text(
                      c.exporting
                          ? 'Exporting…'
                          : c.exportCostCoins > 0
                              ? 'Export • ${c.settings.qualityLabel} • '
                                  '${c.exportCostCoins} coins'
                              : 'Export • ${c.settings.qualityLabel} • Free',
                    ),
                  ),
                ),
                if (c.exporting) ...[
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const Key('cancelExportButton'),
                    onPressed: c.cancel,
                    child: const Text('Cancel'),
                  ),
                ],
              ],
            ),
            if (c.exporting || c.status.isNotEmpty) ...[
              const SizedBox(height: 12),
              if (c.exporting) LinearProgressIndicator(value: c.progress),
              const SizedBox(height: 6),
              Text(
                c.status,
                key: const Key('exportStatusText'),
                style: TextStyle(
                  color: c.error != null ? Colors.red[300] : Colors.grey,
                  fontSize: 12,
                ),
              ),
              if (c.exporting)
                Text(
                  '${(c.progress * 100).toStringAsFixed(0)}%',
                  key: const Key('exportProgressText'),
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
            ],
            if (c.error != null) ...[
              const SizedBox(height: 12),
              Text(
                c.failedStep != null
                    ? 'Failed — step: ${c.failedStep}'
                    : 'Export failed.',
                style: TextStyle(
                  color: Colors.red[300],
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              // The error detail itself is already shown in the status
              // line above — not repeated here.
              const SizedBox(height: 8),
              OutlinedButton(
                key: const Key('retryExportButton'),
                onPressed:
                    c.exporting ? null : () => unawaited(c.export()),
                child: const Text('Retry'),
              ),
            ],
            if (c.savedPath != null) ...[
              const SizedBox(height: 12),
              const Text(
                'Export complete',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                c.savedPath!,
                style: const TextStyle(color: Colors.grey, fontSize: 12),
              ),
              if (c.savedSizeBytes != null)
                Text(
                  'Size: ${ExportSettings.formatBytes(c.savedSizeBytes!)}',
                  key: const Key('exportedFileSizeText'),
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('openExportedButton'),
                      onPressed: () => _openSaved(context, c),
                      child: const Text('Open'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('shareExportedButton'),
                      onPressed: () => _shareSaved(context, c),
                      child: const Text('Share'),
                    ),
                  ),
                ],
              ),
            ],
            if (c.notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final note in c.notes)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '• $note',
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _openSaved(
    BuildContext context,
    ExportPanelController c,
  ) async {
    final error = await c.openSaved();
    if (error != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('The file could not be opened: $error')),
      );
    }
  }

  Future<void> _shareSaved(
    BuildContext context,
    ExportPanelController c,
  ) async {
    final error = await c.shareSaved();
    if (error != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not share: $error')),
      );
    }
  }
}

/// Quality picker (720p / 1080p / 4K) — one block of the export
/// form, split out so the Maker can show it in its own 'Quality'
/// section. The 'Quality' title lives in the caller (the
/// whole-form [ExportPanelContent] shows it; the Maker's section
/// label says it).
class ExportQualityPicker extends StatelessWidget {
  const ExportQualityPicker({super.key, required this.controller});

  final ExportPanelController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => SegmentedButton<int>(
        key: const Key('exportQualitySelector'),
        segments: const [
          ButtonSegment(value: 0, label: Text('720p')),
          ButtonSegment(value: 1, label: Text('1080p')),
          ButtonSegment(value: 2, label: Text('4K')),
        ],
        selected: {controller.settings.quality},
        onSelectionChanged: controller.exporting
            ? null
            : (s) => controller.updateSettings(
                  controller.settings.copyWith(quality: s.first),
                ),
      ),
    );
  }
}

/// Aspect picker (9:16 / 16:9 / 1:1) — same split as
/// [ExportQualityPicker]. The 9:16 label is just '9:16' (not
/// '9:16 Reel'): the long label wrapped the SegmentedButton to
/// 96 px in a wide test font and the Quality section scrolled.
class ExportAspectPicker extends StatelessWidget {
  const ExportAspectPicker({super.key, required this.controller});

  final ExportPanelController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => SegmentedButton<String>(
        key: const Key('exportAspectSelector'),
        segments: const [
          ButtonSegment(value: '9:16', label: Text('9:16')),
          ButtonSegment(value: '16:9', label: Text('16:9')),
          ButtonSegment(value: '1:1', label: Text('1:1')),
        ],
        selected: {controller.settings.aspect},
        onSelectionChanged: controller.exporting
            ? null
            : (s) => controller.updateSettings(
                  controller.settings.copyWith(aspect: s.first),
                ),
      ),
    );
  }
}

/// FPS + audio-bitrate row — one block of the export form.
class ExportFpsAudioRow extends StatelessWidget {
  const ExportFpsAudioRow({super.key, required this.controller});

  final ExportPanelController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'FPS',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  DropdownButton<int>(
                    key: const Key('exportFpsDropdown'),
                    value: c.settings.fps,
                    isExpanded: true,
                    onChanged: c.exporting
                        ? null
                        : (v) => c.updateSettings(
                              c.settings.copyWith(fps: v ?? 30),
                            ),
                    items: const [
                      DropdownMenuItem(value: 24, child: Text('24 fps')),
                      DropdownMenuItem(value: 30, child: Text('30 fps')),
                      DropdownMenuItem(value: 60, child: Text('60 fps')),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 'Audio bitrate' (13 chars) wrapped to two lines
                  // in the 156 px half-column and the Options section
                  // scrolled — 'Audio' + the kbps items say the same.
                  const Text(
                    'Audio',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  DropdownButton<int?>(
                    key: const Key('exportAudioBitrateDropdown'),
                    value: c.settings.audioBitrateKbps,
                    isExpanded: true,
                    onChanged: c.exporting
                        ? null
                        : (v) => c.updateSettings(
                              c.settings.copyWith(audioBitrateKbps: v),
                            ),
                    items: const [
                      DropdownMenuItem<int?>(
                        value: null,
                        child: Text('Auto (128 kbps)'),
                      ),
                      DropdownMenuItem(value: 128, child: Text('128 kbps')),
                      DropdownMenuItem(value: 192, child: Text('192 kbps')),
                      DropdownMenuItem(value: 256, child: Text('256 kbps')),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Video-bitrate picker — one block of the export form.
class ExportVideoBitratePicker extends StatelessWidget {
  const ExportVideoBitratePicker({super.key, required this.controller});

  final ExportPanelController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Video bitrate',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            DropdownButton<int?>(
              key: const Key('exportVideoBitrateDropdown'),
              value: c.settings.videoBitrateKbps,
              isExpanded: true,
              onChanged: c.exporting
                  ? null
                  : (v) => c.updateSettings(
                        c.settings.copyWith(videoBitrateKbps: v),
                      ),
              items: const [
                DropdownMenuItem<int?>(
                  value: null,
                  child: Text('Auto (CRF 23)'),
                ),
                DropdownMenuItem(value: 2500, child: Text('2.5 Mbps')),
                DropdownMenuItem(value: 5000, child: Text('5 Mbps')),
                DropdownMenuItem(value: 8000, child: Text('8 Mbps')),
                DropdownMenuItem(value: 12000, child: Text('12 Mbps')),
                DropdownMenuItem(value: 20000, child: Text('20 Mbps')),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Size estimate + export summary — one block of the export form.
class ExportEstimateView extends StatelessWidget {
  const ExportEstimateView({super.key, required this.controller});

  final ExportPanelController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            controller.sizeEstimate,
            key: const Key('estimatedSizeText'),
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Text(
            controller.estimateSummary,
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// The export form, embedded in the Maker's Export panel.
///
/// Quality picker (720p / 1080p / 4K) + FPS (24/30/60) + video
/// bitrate (Auto / 2.5–20 Mbps) + audio bitrate (Auto /
/// 128/192/256 kbps) + aspect (9:16 / 16:9 / 1:1) — ALL real:
/// they travel as [ExportSettings] into every FFmpeg encoding
/// pass. Changing a setting changes the command, not just a label.
///
/// The form is a stack of the part widgets ([ExportActionView],
/// [ExportQualityPicker], [ExportAspectPicker], [ExportFpsAudioRow],
/// [ExportVideoBitratePicker], [ExportEstimateView]) over one
/// [ExportPanelController] — the Maker shows the same parts in its
/// own drill-down sections, so the two never drift.
///
/// Layout: the Export action row comes FIRST (the panel host is
/// only 212/272 px tall — the button + progress must be reachable
/// without scrolling), settings below it.
///
/// Honest limits shown in the footer, not hidden:
///   - the ticker in the exported video is STATIC (one PNG frame);
///     a scrolling ticker is deferred — the renderer has no
///     ticker-strip-only output (see `ReelExportService` header).
///   - max 20 clips per project; preview renders are capped at
///     720×1280; 2K/H.265 need a device codec check and are not
///     offered.
class ExportPanelContent extends StatefulWidget {
  const ExportPanelContent({
    super.key,
    required this.project,
    required this.preset,
    this.initialQuality = 0,
    this.controller,
  });

  final NewsProject project;
  final ChannelPreset preset;

  /// Quality the card had selected (0 = 720p, 1 = 1080p, 2 = 4K).
  final int initialQuality;

  /// A controller owned by the caller (the Maker passes its
  /// session controller so the form survives section switches);
  /// null creates + owns one here.
  final ExportPanelController? controller;

  @override
  State<ExportPanelContent> createState() => _ExportPanelContentState();
}

class _ExportPanelContentState extends State<ExportPanelContent> {
  late final ExportPanelController _controller;
  bool _ownsController = false;

  @override
  void initState() {
    super.initState();
    final passed = widget.controller;
    if (passed != null) {
      _controller = passed;
    } else {
      _controller = ExportPanelController(
        project: widget.project,
        preset: widget.preset,
        initialQuality: widget.initialQuality,
      );
      _ownsController = true;
    }
    _controller.bind(project: widget.project, preset: widget.preset);
  }

  @override
  void didUpdateWidget(ExportPanelContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.bind(project: widget.project, preset: widget.preset);
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExportActionView(controller: c),
        const SizedBox(height: 16),
        const Text(
          'Quality',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        ExportQualityPicker(controller: c),
        const SizedBox(height: 16),
        const Text(
          'Aspect',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        ExportAspectPicker(controller: c),
        const SizedBox(height: 16),
        ExportFpsAudioRow(controller: c),
        const SizedBox(height: 8),
        ExportVideoBitratePicker(controller: c),
        const SizedBox(height: 12),
        ExportEstimateView(controller: c),
        const SizedBox(height: 16),
        const Text(
          'Previews render capped at 720×1280; '
          'at most 20 clips in the project; in the export the ticker '
          'stays static (the scrolling ticker is deferred — the renderer '
          'has no ticker-strip output); 2K/H.265 without a device codec '
          'check are not given, so H.264 is used.',
          style: TextStyle(color: Colors.grey, fontSize: 11),
        ),
      ],
    );
  }
}

/// The poster section of the export panel (Bug 5): renders the
/// current template frame as a real PNG poster (720×1280 portrait
/// or 1280×720 landscape), saves it to the gallery, shareable.
/// A separate poster path from the Maker's "Save template frame
/// (poster)" button — keep both, do not silently merge.
class ExportPosterContent extends StatefulWidget {
  const ExportPosterContent({
    super.key,
    required this.project,
    required this.preset,
  });

  final NewsProject project;
  final ChannelPreset preset;

  @override
  State<ExportPosterContent> createState() => _ExportPosterContentState();
}

class _ExportPosterContentState extends State<ExportPosterContent> {
  PosterSize _posterSize = PosterSize.portrait;
  bool _posterBusy = false;
  String? _posterPath;
  String? _posterMessage;

  NewsExportManager get _manager => NewsExportManager.instance;

  @override
  void initState() {
    super.initState();
    // Bug 2: the poster controls gate on a running export too —
    // rebuild when the manager's state changes so the gate
    // follows the export.
    _manager.status.addListener(_refreshGate);
    _manager.lastResult.addListener(_refreshGate);
  }

  @override
  void dispose() {
    _manager.status.removeListener(_refreshGate);
    _manager.lastResult.removeListener(_refreshGate);
    super.dispose();
  }

  void _refreshGate() {
    if (mounted) setState(() {});
  }

  Future<void> _exportPoster() async {
    if (_posterBusy) return;
    setState(() {
      _posterBusy = true;
      _posterMessage = 'Rendering the poster…';
      _posterPath = null;
    });
    final result = await PosterExportService.renderPoster(
      project: widget.project,
      preset: widget.preset,
      size: _posterSize,
    );
    if (!mounted) return;
    if (!result.success || result.file == null) {
      setState(() {
        _posterBusy = false;
        _posterMessage = result.error ?? 'The poster did not render.';
      });
      return;
    }
    final saved = await PosterExportService.saveToGallery(result.file!);
    if (!mounted) return;
    setState(() {
      _posterBusy = false;
      _posterPath = result.file!.path;
      _posterMessage = saved.ok
          ? 'Poster saved in the gallery (${_posterSize.label}).'
          : 'Poster created, gallery save failed: ${saved.error}';
    });
  }

  Future<void> _sharePoster() async {
    final path = _posterPath;
    if (path == null) return;
    final result = await PosterExportService.sharePoster(File(path));
    if (!mounted) return;
    if (!result.ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Share failed: ${result.error}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final exportRunning = _manager.isRunning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // §10 Item A: no title/desc here — the Maker's 'Poster'
        // section labels it, and the size labels + button say the
        // rest; keeps the resting section under the 160 px budget.
        const Text(
          'Current template frame as a poster PNG.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
        const SizedBox(height: 8),
        SegmentedButton<PosterSize>(
          key: const Key('posterSizeSelector'),
          segments: const [
            // Short labels: 'Portrait 720×1280' / 'Landscape 1280×720'
            // wrapped the SegmentedButton to 96 px and the Poster
            // section scrolled. The dims are the standard ones for
            // the orientation (and the saved message confirms them).
            ButtonSegment(
              value: PosterSize.portrait,
              label: Text('Portrait'),
            ),
            ButtonSegment(
              value: PosterSize.landscape,
              label: Text('Landscape'),
            ),
          ],
          selected: {_posterSize},
          onSelectionChanged: (_posterBusy || exportRunning)
              ? null
              : (s) => setState(() => _posterSize = s.first),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const Key('exportPosterButton'),
                onPressed: (_posterBusy || exportRunning)
                    ? null
                    : _exportPoster,
                child: Text(
                  _posterBusy ? 'Creating the poster…' : 'Poster export',
                ),
              ),
            ),
            if (_posterPath != null) ...[
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  key: const Key('sharePosterButton'),
                  onPressed: _sharePoster,
                  child: const Text('Share poster'),
                ),
              ),
            ],
          ],
        ),
        if (_posterMessage != null) ...[
          const SizedBox(height: 6),
          Text(
            _posterMessage!,
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
        if (_posterPath != null) ...[
          const SizedBox(height: 4),
          Text(
            _posterPath!,
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      ],
    );
  }
}
