/// Tests for the DeepFilterNet 3 integration (Jaani Studio).
///
///   * ERB filterbank band sizes match the libDF reference
///     (computed by ~/workspace/dfn3-poc/dfn3_ref.py).
///   * The `dfn3` pack is registered with the streaming graphs
///     (exact sizes + SHA-256) and the website URLs exist.
///   * The DFN3 polish chain has NO `afftdn` (DFN3 already
///     denoised); the legacy chain keeps it (fallback only).
library;
///   * [Dfn3Service.enhanceSync] fails soft (false) when the
///     model files are missing — a missing pack never breaks the
///     tool.
///   * End-to-end: the Dart DFN3 pipeline on the user's real voice
///     note matches the official `deep-filter` v0.5.6 binary output
///     at >= 25 dB SNR (the Python streaming reference achieves
///     30.11 dB; a wrong DSP port would be ~0 dB). This test needs
///     the streaming model files + the PoC WAVs on this VM; it is
///     skipped (not failed) when they are absent, so CI stays green.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/app_config.dart';
import 'package:tj_pro/services/audio_enhance_service.dart';
import 'package:tj_pro/services/dfn3_service.dart';
import 'package:tj_pro/services/model_pack_service.dart';

// VM-local paths (PoC harness + website model mirror). The
// end-to-end test is skipped when they are absent.
const String _modelsDir =
    '/home/hatch/workspace/nigraan-tv/deploy/dist/apps/models';
const String _pocDir = '/home/hatch/workspace/dfn3-poc';
const String _userSample = '$_pocDir/user-sample.wav';
const String _officialOut = '$_pocDir/dfn3_user/user-sample.wav';

/// Reads a 48 kHz mono 16-bit PCM WAV into float samples (-1..1).
/// Assumes the standard 44-byte header ffmpeg writes (the PoC files
/// and Dfn3Service's own writer both produce it).
Float32List? readWav48kMono(String path) {
  final Uint8List bytes = File(path).readAsBytesSync();
  if (bytes.length < 44) return null;
  final int dataLen =
      bytes.buffer.asByteData().getUint32(40, Endian.little);
  final int n = dataLen ~/ 2;
  final Float32List pcm = Float32List(n);
  final ByteData data = bytes.buffer.asByteData(44, dataLen);
  for (int i = 0; i < n; i++) {
    pcm[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return pcm;
}

void main() {
  test('ERB filterbank band sizes match the libDF reference', () {
    // Computed by dfn3_ref.py erb_fb(48000, 960, 32, 2); sums to 481.
    const List<int> expected = <int>[
      2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
      5, 5, 7, 7, 8, 10, 12, 13, 15, 18, 20, 24, 28, 31, 37, 42, 50, 56, 67,
    ];
    expect(Dfn3Service.erbBandSizesForTest(), expected);
  });

  test('dfn3 pack is registered with streaming graphs + sizes', () {
    final ModelPack? pack = ModelPackService.packById(kDfn3PackId);
    expect(pack, isNotNull);
    final Map<String, ModelPackFile> byName = <String, ModelPackFile>{
      for (final ModelPackFile f in pack!.files) f.name: f,
    };
    expect(byName.keys.toSet(), <String>{
      'enc_stream.onnx',
      'erb_dec_stream.onnx',
      'df_dec_stream.onnx',
      'config.ini',
    });
    expect(byName['enc_stream.onnx']!.expectedBytes, 1954108);
    expect(byName['erb_dec_stream.onnx']!.expectedBytes, 3292553);
    expect(byName['df_dec_stream.onnx']!.expectedBytes, 3340971);
    expect(byName['config.ini']!.expectedBytes, 2067);
    // The ONNX files are SHA-256 pinned (BiRefNet lesson: a
    // right-size-but-corrupt ONNX file aborts the app).
    expect(byName['enc_stream.onnx']!.expectedSha256, isNotNull);
    expect(byName['erb_dec_stream.onnx']!.expectedSha256, isNotNull);
    expect(byName['df_dec_stream.onnx']!.expectedSha256, isNotNull);
    // URLs exist for every pack file.
    for (final ModelPackFile f in pack.files) {
      expect(AppConfig.modelPackUrls.containsKey('dfn3/${f.name}'), isTrue,
          reason: 'missing URL for dfn3/${f.name}');
    }
    // The pack is on-demand only: it must NOT be in any
    // auto-download list. (There is no auto-download list in the
    // codebase — the pack is only fetched by ensurePack from the
    // tool — so this asserts the registry has 16 packs total,
    // i.e. dfn3 is one of the 15 + dfn3.)
    expect(ModelPackService.packs.length, 16);
  });

  test('DFN3 polish chain has no afftdn; legacy chain keeps it', () {
    expect(AudioEnhanceService.kDfn3PolishChain.contains('afftdn'),
        isFalse,
        reason: 'DFN3 already denoised — a second denoise is '
            'redundant and risks musical-noise artefacts');
    expect(AudioEnhanceService.kDfn3PolishChain.contains('loudnorm'),
        isTrue);
    expect(AudioEnhanceService.kDfn3PolishChain.contains('equalizer'),
        isTrue);
    expect(AudioEnhanceService.kDfn3PolishChain.contains('acompressor'),
        isTrue);
    expect(AudioEnhanceService.kLegacyVoiceChain.contains('afftdn'),
        isTrue,
        reason: 'the legacy fallback must keep its denoise step');
  });

  test('enhanceSync fails soft when model files are missing', () {
    final Directory tmp =
        Directory.systemTemp.createTempSync('dfn3_missing_');
    final String out = '${tmp.path}/out.wav';
    final bool ok = Dfn3Service.enhanceSync(
      _userSample,
      out,
      encModelPath: '${tmp.path}/nope.onnx',
      erbDecModelPath: '${tmp.path}/nope.onnx',
      dfDecModelPath: '${tmp.path}/nope.onnx',
    );
    expect(ok, isFalse);
    expect(File(out).existsSync(), isFalse);
    tmp.deleteSync(recursive: true);
  });

  test('end-to-end: Dart DFN3 matches the official binary', () async {
    final File enc = File('$_modelsDir/enc_stream.onnx');
    final File erb = File('$_modelsDir/erb_dec_stream.onnx');
    final File df = File('$_modelsDir/df_dec_stream.onnx');
    final File input = File(_userSample);
    final File reference = File(_officialOut);
    if (!enc.existsSync() ||
        !erb.existsSync() ||
        !df.existsSync() ||
        !input.existsSync() ||
        !reference.existsSync()) {
      markTestSkipped('DFN3 models / PoC WAVs not present on this machine');
      return;
    }
    final Directory tmp =
        Directory.systemTemp.createTempSync('dfn3_e2e_');
    final String outPath = '${tmp.path}/enhanced.wav';
    final bool ok = Dfn3Service.enhanceSync(
      _userSample,
      outPath,
      encModelPath: enc.path,
      erbDecModelPath: erb.path,
      dfDecModelPath: df.path,
    );
    expect(ok, isTrue, reason: 'DFN3 enhance failed on the user sample');
    final Float32List? out = readWav48kMono(outPath);
    final Float32List? ref = readWav48kMono(_officialOut);
    expect(out, isNotNull);
    expect(ref, isNotNull);
    final int n = math.min(out!.length, ref!.length);
    double sig = 0.0, err = 0.0;
    for (int i = 0; i < n; i++) {
      final double d = out[i] - ref[i];
      sig += ref[i] * ref[i];
      err += d * d;
    }
    final double snr = 10 * (math.log(sig / err) / math.ln10);
    // The Python streaming reference achieves 30.11 dB on this
    // file; 25 dB is a safe bar that a wrong DSP port (~0 dB)
    // cannot reach.
    expect(snr, greaterThanOrEqualTo(25.0),
        reason: 'Dart DFN3 output diverges from the official binary '
            '(SNR ${snr.toStringAsFixed(2)} dB)');
    tmp.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
