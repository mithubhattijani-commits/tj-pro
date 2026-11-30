import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'asset_download_service.dart';
import 'caption_service.dart';
import 'caption_translator_service.dart';
import 'crash_reporter.dart';
import 'engine_vault.dart';
import 'engine_vault_service.dart';
import 'model_pack_service.dart';

/// v1.17.0 (G5, Point #37d): first-run tools preparation.
///
/// The user's rule: every feature model/asset the app needs
/// downloads ONCE, up front, with visible progress — so no
/// tool ever stalls on a download mid-use (the click-time
/// 114 MB BiRefNet download was one of the roots of the
/// Point #37a ANR). The item list is DERIVED from the real
/// registries (every [ModelPackService] pack + the Whisper
/// captions model + the Kasheeda font + the ML Kit Urdu/English
/// translation models), so a future pack joins the preparation
/// automatically.
///
/// Honesty rules: readiness is always verified against the
/// disk, never just a flag; a failed item is reported by name
/// and the preparation still completes (the owning tool keeps
/// its own at-use retry + honest error); nothing here can hang
/// a tool — worst case the tool downloads at use, as before.
///
/// v1.23.0 — Engine Vault: model packs are prepared through the
/// vault planner ([EngineVaultService]). Packs already on disk
/// verify by exact size and are kept/adopted with NO download —
/// an app update alone therefore never re-downloads an engine;
/// only a pack whose own `vaultVersion` changed refreshes, and
/// only a damaged pack repairs (and then only its damaged
/// files). The non-pack items (Whisper, Kasheeda, ML Kit) keep
/// their existing checks below.
class PrepItem {
  const PrepItem(this.id, this.label, this.weightBytes);

  /// 'pack:' + pack id for model packs; 'whisper' / 'kasheeda' /
  /// 'translate' for the non-pack assets.
  final String id;
  final String label;

  /// Expected download size — only used to weight the overall
  /// progress bar.
  final int weightBytes;
}

class PrepProgress {
  const PrepProgress({
    required this.label,
    required this.itemFraction,
    required this.overall,
  });

  /// The item currently downloading.
  final String label;

  /// 0..1 within the current item.
  final double itemFraction;

  /// 0..1 across the whole preparation (byte-weighted).
  final double overall;
}

class FirstRunPrepService {
  FirstRunPrepService._();

  /// Set when a full run finished with zero failures. The flag
  /// is only a fast path — [isComplete] re-verifies the disk,
  /// so a cleared cache re-triggers the preparation.
  static const String doneKey = 'tools_prep_v1_done';

  /// Process-level guard for the Home hook: the preparation
  /// screen is offered at most once per app launch.
  static bool offeredThisProcess = false;

  /// AUTO-DOWNLOAD (2026-11-29, user requirement — staged for
  /// v1.31.0): ALL AI models must start downloading by
  /// themselves in the BACKGROUND when the app is installed /
  /// first launched, with no tap and no blocking screen. These
  /// notifiers carry the background run's live state so Home can
  /// show a slim, dismissible progress banner and the
  /// ToolsPrepScreen / Engines screen can show the same run:
  /// [backgroundRunning] is true while a background run is in
  /// flight, [backgroundProgress] is its latest progress (null
  /// before the first emission). The run itself is the same
  /// single-flight [run] — a second caller joins it instead of
  /// starting a second download pass.
  static final ValueNotifier<PrepProgress?> backgroundProgress =
      ValueNotifier<PrepProgress?>(null);
  static final ValueNotifier<bool> backgroundRunning =
      ValueNotifier<bool>(false);

  /// Starts the background preparation once per process when
  /// anything is missing — no screen, no tap, no blocking. Safe
  /// to call on every launch: already-complete returns at once,
  /// an in-flight run is joined (not restarted), and a failed
  /// item simply stays missing for its tool's at-use retry.
  /// Never throws. Callers must not await this on the launch
  /// path — it runs for as long as the downloads take.
  static Future<void> startBackgroundIfNeeded({
    required String kasheedaUrl,
  }) async {
    try {
      if (backgroundRunning.value) return;
      if (_inFlight != null) return;
      if (await isComplete(kasheedaUrl: kasheedaUrl)) return;
      // run() is single-flight and drives backgroundRunning /
      // backgroundProgress itself; this call just starts it and
      // lets it run for as long as the downloads take.
      unawaited(run(kasheedaUrl: kasheedaUrl));
    } catch (_) {
      // Background preparation must never disturb launch.
    }
  }

  /// The one run currently in flight, if any (v1.24.0,
  /// Point #38). A concurrent [run] call JOINS this future
  /// instead of racing a second pass — and instead of the old
  /// behaviour, which returned a fake failure label
  /// ('Preparation already running') that the screen went on
  /// to render as a failed download.
  static Future<List<String>>? _inFlight;

  static const Map<String, String> _packLabels = {
    'shruti_ur': 'Urdu speech model (Shruti)',
    'migan': 'Object remover model (MI-GAN)',
    'birefnet_fp16': 'Background remover model (BiRefNet)',
    'esrgan': 'AI enhance model (ESRGAN)',
    'depth_v2_small': 'Portrait depth model',
    'modnet': 'Video background model (MODNet)',
    'rife_v46': 'Smooth slow-motion model (RIFE)',
    'fns_udnie': 'Artistic style — Udnie',
    'fns_mosaic': 'Artistic style — Mosaic',
    'fns_rain': 'Artistic style — Rain',
    'rnnoise_models': 'Noise reduction model (RNNoise)',
    // DFN3 (DeepFilterNet 3) — Voice Enhance upgrade.
    'dfn3': 'Voice enhance model (DeepFilterNet 3)',
    // v1.30.0 — free photo upgrades (packs registered in
    // ModelPackService; the prep list derives from the registry,
    // so they join automatically — these labels only name them).
    'lama_outpaint_512': 'AI outpaint model (LaMa)',
    'gfpgan_v14_int8': 'Face restore model (GFPGAN)',
    'ddcolor_tiny_512': 'Photo colorize model (DDColor)',
    'mobile_sam_vit_t': 'Smart select model (MobileSAM)',
  };

  /// The full preparation list, derived from the registries.
  static List<PrepItem> items() {
    final list = <PrepItem>[];
    for (final pack in ModelPackService.packs) {
      var bytes = 0;
      for (final f in pack.files) {
        bytes += f.expectedBytes;
      }
      list.add(
        PrepItem(
          'pack:${pack.id}',
          _packLabels[pack.id] ?? 'AI model (${pack.id})',
          bytes > 0 ? bytes : 1024 * 1024,
        ),
      );
    }
    list.addAll(const [
      // ggml-tiny.bin ≈ 75 MB.
      PrepItem('whisper', 'Captions speech model (Whisper)', 75 * 1024 * 1024),
      PrepItem('kasheeda', 'Urdu Kasheeda font', 256 * 1024),
      // Two ML Kit on-device models ≈ 30 MB each.
      PrepItem(
        'translate',
        'Urdu ⇄ English translation models',
        60 * 1024 * 1024,
      ),
    ]);
    return list;
  }

  /// Byte-weighted overall progress from per-item fractions.
  /// Pure — unit-tested.
  static double overallFor(List<double> fractions, List<int> weights) {
    var totalWeight = 0;
    var acc = 0.0;
    for (var i = 0; i < fractions.length; i++) {
      final w = i < weights.length ? weights[i] : 0;
      if (w <= 0) continue;
      totalWeight += w;
      acc += fractions[i].clamp(0.0, 1.0) * w;
    }
    if (totalWeight == 0) {
      if (fractions.isEmpty) return 1;
      var sum = 0.0;
      for (final f in fractions) {
        sum += f.clamp(0.0, 1.0);
      }
      return sum / fractions.length;
    }
    return acc / totalWeight;
  }

  /// True only when EVERY item verifies on disk right now.
  ///
  /// Packs go through the Engine Vault plan: a pack counts
  /// complete only when its planned action is keep/adopt AND the
  /// registry disk check passes (the latter also covers any file
  /// without a pinned size). When no plan can be computed the
  /// disk check alone decides — exactly the pre-vault behaviour.
  static Future<bool> isComplete({required String kasheedaUrl}) async {
    final planByPack = await EngineVaultService.planByPack();
    for (final item in items()) {
      if (item.id.startsWith('pack:')) {
        final packId = item.id.substring(5);
        final action = planByPack[packId];
        if (action != null &&
            action.type != VaultActionType.keep &&
            action.type != VaultActionType.adopt) {
          return false;
        }
        if (!await ModelPackService.instance.isReady(packId)) return false;
      } else if (!await _itemReady(item, kasheedaUrl: kasheedaUrl)) {
        return false;
      }
    }
    return true;
  }

  /// Engine Vault pack flow (v1.23.0): the planner's action for
  /// [packId] decides what happens — keep/adopt touch nothing,
  /// download fetches the pack, repair deletes exactly the
  /// planner-named files first so [ModelPackService.ensurePack]
  /// re-downloads only those, and refresh clears the whole pack
  /// first so no stale file of the old pack version can linger.
  /// A null action (no plan could be computed) falls back to
  /// plain ensurePack, whose own isReady short-circuit preserves
  /// the pre-vault behaviour exactly.
  static Future<bool> _ensurePackWithVault(
    String packId,
    VaultAction? action,
    void Function(double progress) onProgress,
  ) async {
    final svc = ModelPackService.instance;
    final a = action;
    if (a == null || a.type == VaultActionType.download) {
      return svc.ensurePack(packId, onProgress: onProgress);
    }
    switch (a.type) {
      case VaultActionType.keep:
      case VaultActionType.adopt:
        // The exact catalogue files already verify on disk;
        // isReady additionally covers any registry file without
        // a pinned size (kept outside the exact-size catalogue).
        if (await svc.isReady(packId)) {
          onProgress(1);
          return true;
        }
        return svc.ensurePack(packId, onProgress: onProgress);
      case VaultActionType.repair:
        await svc.deletePackFiles(packId, a.files);
        return svc.ensurePack(packId, onProgress: onProgress);
      case VaultActionType.refresh:
        final pack = ModelPackService.packById(packId);
        if (pack != null) {
          await svc.deletePackFiles(
            packId,
            <String>[for (final f in pack.files) f.name],
          );
        }
        return svc.ensurePack(packId, onProgress: onProgress);
      case VaultActionType.download:
        return svc.ensurePack(packId, onProgress: onProgress);
    }
  }

  static Future<bool> _itemReady(
    PrepItem item, {
    required String kasheedaUrl,
  }) async {
    try {
      if (item.id.startsWith('pack:')) {
        return await ModelPackService.instance.isReady(
          item.id.substring(5),
        );
      }
      switch (item.id) {
        case 'whisper':
          return await FileCaptionEngine.whisperModelReady();
        case 'kasheeda':
          return await AssetDownloadService().ensureKasheedaFontReady(
            url: kasheedaUrl,
          );
        case 'translate':
          return await CaptionTranslatorService.modelsReady();
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// Runs the preparation once, sequentially, fail-soft per
  /// item. Returns the labels of the items that did NOT become
  /// ready (empty = fully prepared). Never throws.
  ///
  /// Single-flight (v1.24.0, Point #38): while a run is in
  /// flight, further calls return the SAME future — the
  /// second caller's [onProgress] is not wired (the run
  /// already reports to its first caller), but its result is
  /// the run's real result, never a fabricated failure.
  static Future<List<String>> run({
    required String kasheedaUrl,
    void Function(PrepProgress progress)? onProgress,
  }) {
    final running = _inFlight;
    if (running != null) return running;
    // AUTO-DOWNLOAD (2026-11-29): every run — background or
    // from the prep screen — reports to the shared notifiers, so
    // Home's banner and the ToolsPrepScreen always show the same
    // live progress of the same single-flight run.
    backgroundRunning.value = true;
    final future = _run(
      kasheedaUrl: kasheedaUrl,
      onProgress: (p) {
        backgroundProgress.value = p;
        onProgress?.call(p);
      },
    );
    _inFlight = future;
    future.then<void>(
      (_) {
        if (identical(_inFlight, future)) _inFlight = null;
        backgroundRunning.value = false;
      },
      onError: (_) {
        if (identical(_inFlight, future)) _inFlight = null;
        backgroundRunning.value = false;
      },
    );
    return future;
  }

  static Future<List<String>> _run({
    required String kasheedaUrl,
    void Function(PrepProgress progress)? onProgress,
  }) async {
    final failed = <String>[];
    try {
      // Engine Vault (v1.23.0): ONE plan for all packs, computed
      // from the persisted manifest + a fresh disk scan. An empty
      // map (any failure) degrades every pack to plain ensurePack
      // behaviour — preparation can never get worse than before.
      final planByPack = await EngineVaultService.planByPack();
      final list = items();
      final weights = [for (final i in list) i.weightBytes];
      final fractions = List<double>.filled(list.length, 0);
      void emit(int index) {
        onProgress?.call(
          PrepProgress(
            label: list[index].label,
            itemFraction: fractions[index],
            overall: overallFor(fractions, weights),
          ),
        );
      }

      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        emit(i);
        var ok = false;
        try {
          if (item.id.startsWith('pack:')) {
            final packId = item.id.substring(5);
            ok = await _ensurePackWithVault(
              packId,
              planByPack[packId],
              (f) {
                fractions[i] = f;
                emit(i);
              },
            );
          } else if (await _itemReady(item, kasheedaUrl: kasheedaUrl)) {
            fractions[i] = 1;
            ok = true;
          } else if (item.id == 'whisper') {
            await FileCaptionEngine.ensureWhisperModel(
              onProgress: (f) {
                fractions[i] = f;
                emit(i);
              },
            );
            ok = await FileCaptionEngine.whisperModelReady();
          } else if (item.id == 'kasheeda') {
            ok = await AssetDownloadService().ensureKasheedaFontReady(
              url: kasheedaUrl,
            );
          } else if (item.id == 'translate') {
            try {
              await CaptionTranslatorService.ensureModels(
                fromLang: 'ur',
                toLang: 'en',
              );
              // Re-verify like the other branches (Whisper/Kasheeda
              // check their …Ready() after download): a no-throw
              // ensure used to count as success even when the
              // models never actually landed.
              ok = await CaptionTranslatorService.modelsReady();
            } catch (_) {
              ok = false;
            }
          }
        } catch (_) {
          ok = false;
        }
        if (ok) {
          fractions[i] = 1;
        } else {
          if (item.id.startsWith('pack:')) {
            // v1.24.0 (G4, Fix 3): the typed reason leaves the
            // device. Until now a failed pack's PackFailure
            // stayed on the phone — the prep screen shows only
            // the pack's name — which is why the RNNoise
            // diagnosis needed a screen recording and a manual
            // replication. enqueue() only RECORDS: queued,
            // persisted, flushed to the crash inbox, deduped
            // hourly; it never throws and shows no UI (the
            // prep screen is already telling the user, and
            // CrashGuard.report would add a banner on top).
            CrashReporter.instance.enqueue(
              StateError(
                'Pack ${item.id.substring(5)} failed during tools '
                'prep: '
                '${ModelPackService.instance.lastFailure?.name ?? 'unknown'}',
              ),
              StackTrace.current,
              source: 'tools_prep.pack',
            );
          }
          failed.add(item.label);
        }
        emit(i);
      }
      // Record the vault manifest from disk truth: this ADOPTS
      // the complete packs of existing users on the first vault
      // launch (zero re-download) and records every pack that
      // just finished downloading. Never throws; buildManifest
      // only records packs that fully verify on disk.
      await EngineVaultService.persistManifest();
      if (failed.isEmpty) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(doneKey, true);
        } catch (_) {
          // The flag is only a fast path; the disk check rules.
        }
      }
      return failed;
    } finally {
      // _inFlight is cleared by run()'s completion hook.
    }
  }
}
