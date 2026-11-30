/// Audio enhance — noise reduction + voice enhance (v1.4.0).
///
/// [reduceNoise] runs ffmpeg's `arnndn` filter (RNNoise, BSD — the
/// tool-test battery's PASS at RTF 0.080, +4.5 dB SNR) with the
/// official `cb.rnnn` model from the downloadable `rnnoise_models`
/// pack. When the model pack is unavailable, or the bundled ffmpeg
/// rejects arnndn, it falls back to the built-in `afftdn` FFT
/// denoiser — a weaker but always-present path.
///
/// [enhanceVoice] — DeepFilterNet3 (DFN3) is the denoise stage
/// (v1.34.0): a faithful Dart port of the OFFICIAL libDF DSP
/// pipeline (ERB filterbank, running normalisation states,
/// ERB→FFT gain interpolation, deep-filter stage, 48 kHz STFT/
/// ISTFT) around the DeepFilterNet3 ONNX graphs, in
/// [Dfn3Service]. VERIFIED against the official `deep-filter`
/// v0.5.6 binary on the user's real voice note (see
/// ~/workspace/dfn3-poc/dfn3_ref.py + dfn3_stream_ref.py):
/// streaming (600-frame chunks, GRU state carried) matches the
/// binary at 30.11 dB, same as the full-file batch (30.16 dB).
/// The models are the streaming graphs (GRU state surgery only,
/// no weight changes) in the downloadable `dfn3` pack (8.6 MB,
/// on-demand — NOT auto-downloaded; the tool downloads it on
/// first use). After DFN3, the polish chain runs in ffmpeg:
/// presence EQ -> gentle compression -> loudnorm -16 LUFS. The
/// old `afftdn` step is GONE from this path — DFN3 already
/// denoised (noise floor -28 dB vs the old chain's -3 dB), so a
/// second denoise is redundant and risks musical-noise artefacts
/// on the already-clean audio. When the pack is missing or DFN3
/// fails for any reason, [enhanceVoice] falls back to the old
/// full ffmpeg chain (highpass -> afftdn -> EQ -> compressor ->
/// loudnorm), so the tool never breaks.
///
/// Both methods NEVER throw: false means "could not enhance, keep
/// the original file".
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'dfn3_service.dart';
import 'ffmpeg_service.dart';
import 'model_pack_service.dart';

class AudioEnhanceService {
  AudioEnhanceService._();

  /// Shared instance (the contract API).
  static final AudioEnhanceService instance = AudioEnhanceService._();

  /// Polish chain after DFN3 (EQ -> compressor -> loudnorm). NO
  /// `afftdn`: DFN3 already denoised (noise floor -28 dB), so a
  /// second denoise is redundant and risks musical-noise artefacts.
  static const String kDfn3PolishChain =
      'equalizer=f=3000:width_type=o:width=2:g=3,'
      'acompressor=threshold=0.5:ratio=3:attack=20:release=200,'
      'loudnorm=I=-16:TP=-1.5:LRA=11';

  /// Legacy full chain (highpass -> afftdn -> EQ -> compressor ->
  /// loudnorm). Used only when DFN3 cannot run.
  static const String kLegacyVoiceChain =
      'highpass=f=80,afftdn=nf=-25,'
      'equalizer=f=3000:width_type=o:width=2:g=3,'
      'acompressor=threshold=0.5:ratio=3:attack=20:release=200,'
      'loudnorm=I=-16:TP=-1.5:LRA=11';

  /// Output codec for a path: WAV keeps PCM, everything else AAC
  /// (the app's audio exports are wav/m4a in practice).
  static String _codecFor(String outPath) =>
      outPath.toLowerCase().endsWith('.wav') ? 'pcm_s16le' : 'aac';

  static Future<bool> _outputOk(String outPath) async {
    try {
      final File f = File(outPath);
      return await f.exists() && await f.length() > 0;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _runChain(String inPath, String outPath, String af) async {
    try {
      final FfmpegResult result = await FfmpegService.run(
        '-y -i ${FfmpegService.q(inPath)} -vn -af "$af" '
        '-c:a ${_codecFor(outPath)} ${FfmpegService.q(outPath)}',
      );
      return result.ok && await _outputOk(outPath);
    } catch (_) {
      return false;
    }
  }

  /// Reduces background noise in [inPath], writing [outPath].
  /// RNNoise (arnndn + the pack's cb.rnnn model) first; the afftdn
  /// FFT denoiser as fallback. RNNoise operates at 48 kHz, so the
  /// chain resamples first (the battery's clips were 48 kHz too).
  Future<bool> reduceNoise(String inPath, String outPath) async {
    try {
      File? model;
      try {
        if (await ModelPackService.instance
            .ensurePack('rnnoise_models')) {
          model = await ModelPackService.instance
              .packFile('rnnoise_models', 'cb.rnnn');
        }
      } catch (_) {
        model = null;
      }
      if (model != null) {
        final bool ok = await _runChain(
          inPath,
          outPath,
          'aresample=48000,arnndn=m=${FfmpegService.q(model.path)}',
        );
        if (ok) return true;
        // arnndn missing/rejected in this ffmpeg build -> fallback.
      }
      return await _runChain(
        inPath,
        outPath,
        'aresample=48000,afftdn=nf=-25',
      );
    } catch (_) {
      return false;
    }
  }

  /// Enhances a voice recording in [inPath], writing [outPath]:
  /// DeepFilterNet3 AI denoise + presence lift + compression +
  /// loudness normalization to -16 LUFS (podcast/voice level).
  /// DFN3 runs in a background isolate (blocking ONNX FFI + Dart
  /// DSP — see [dfn3IsolateJob]); the pack downloads on first use.
  /// On ANY DFN3 failure the old ffmpeg chain runs instead, so the
  /// tool never breaks. If the full chain fails, a plain loudnorm
  /// pass is tried.
  Future<bool> enhanceVoice(String inPath, String outPath) async {
    if (await _enhanceVoiceDfn3(inPath, outPath)) return true;
    return await _enhanceVoiceLegacy(inPath, outPath);
  }

  /// DFN3 path: pack -> decode to 48 kHz mono -> DFN3 (isolate) ->
  /// polish chain (EQ -> compressor -> loudnorm). No `afftdn`:
  /// DFN3 already denoised (see file header). Returns false on any
  /// failure so the caller falls back to the legacy chain.
  Future<bool> _enhanceVoiceDfn3(String inPath, String outPath) async {
    try {
      if (!await ModelPackService.instance.ensurePack(kDfn3PackId)) {
        return false;
      }
      final File? enc = await ModelPackService.instance
          .packFile(kDfn3PackId, kDfn3EncFile);
      final File? erb = await ModelPackService.instance
          .packFile(kDfn3PackId, kDfn3ErbDecFile);
      final File? df = await ModelPackService.instance
          .packFile(kDfn3PackId, kDfn3DfDecFile);
      if (enc == null || erb == null || df == null) return false;
      final String stamp =
          DateTime.now().millisecondsSinceEpoch.toString();
      final String tmpDir = Directory.systemTemp.path;
      final String in48k = '$tmpDir/dfn3_${stamp}_in48k.wav';
      final String out48k = '$tmpDir/dfn3_${stamp}_out48k.wav';
      try {
        // DFN3's fixed format: 48 kHz mono PCM.
        final FfmpegResult dec = await FfmpegService.run(
          '-y -i ${FfmpegService.q(inPath)} -vn -ac 1 -ar 48000 '
          '-c:a pcm_s16le ${FfmpegService.q(in48k)}',
        );
        if (!dec.ok || !await _outputOk(in48k)) return false;
        final bool enhanced = await compute(dfn3IsolateJob, <dynamic>[
          enc.path,
          erb.path,
          df.path,
          in48k,
          out48k,
        ]);
        if (!enhanced || !await _outputOk(out48k)) return false;
        // Polish only (no second denoise — DFN3 already denoised).
        return await _runChain(out48k, outPath, kDfn3PolishChain);
      } finally {
        try {
          await File(in48k).delete();
        } catch (_) {}
        try {
          await File(out48k).delete();
        } catch (_) {}
      }
    } catch (_) {
      return false;
    }
  }

  /// Legacy path (unchanged): the old full ffmpeg chain with
  /// `afftdn` denoise. Used only when DFN3 cannot run.
  Future<bool> _enhanceVoiceLegacy(String inPath, String outPath) async {
    try {
      final bool ok = await _runChain(inPath, outPath, kLegacyVoiceChain);
      if (ok) return true;
      return await _runChain(
        inPath,
        outPath,
        'loudnorm=I=-16:TP=-1.5:LRA=11',
      );
    } catch (_) {
      return false;
    }
  }
}
