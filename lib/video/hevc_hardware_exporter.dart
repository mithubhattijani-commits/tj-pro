// File: lib/video/hevc_hardware_exporter.dart
//
// CHECKED v1.30.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (minor).
// - Verified: `-vf "null"` is valid (tested on ffmpeg 8.1.2);
//   `-tag:v hvc1` is the correct tag for HEVC in MP4; fallback is
//   libx264 (never libx265 — no libx265 anywhere in this file).
// - FFmpegKit.execute / ReturnCode.isSuccess match the app's
//   ffmpeg_kit_flutter_new 4.6.7 usage. The app's Android FFmpeg
//   build is ffmpeg-kit-full-gpl, which includes the MediaCodec
//   encoders, so hevc_mediacodec is available on Android devices
//   that expose an HEVC encoder. It CANNOT be tested on this Linux
//   VM (no MediaCodec here) — the probe below is the runtime gate
//   and must be run on a real phone in Build 2.
// - FIXED: the fallback message used to say "H.265 hardware encoder
//   not supported" even when HEVC was supported but the encode
//   itself failed. The two cases are now reported separately.
// - FIXED: probe now passes `-an` (audio is irrelevant to the probe)
//   and the HEVC command keeps `-pix_fmt yuv420p` (required by
//   most MediaCodec HEVC encoders).
// - Note: fixed 6000 kbps is a default; Build 2 wiring should scale
//   it with resolution (e.g. 4K needs more). Not yet wired into the
//   export controller — Build 2 wiring.
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';

class HevcExportResult {
  final bool success;
  final bool usedHevc;
  final String outputPath;
  final String userMessage;

  const HevcExportResult({
    required this.success,
    required this.usedHevc,
    required this.outputPath,
    required this.userMessage,
  });
}

class HevcHardwareExporter {
  static bool? _cachedHevcSupport;

  /// Probes whether the Android device exposes a hardware HEVC MediaCodec encoder.
  /// Android-only: on any other platform this returns false.
  static Future<bool> isHardwareHevcSupported() async {
    if (_cachedHevcSupport != null) return _cachedHevcSupport!;

    // Test-encode a 1-frame 64x64 black frame via hevc_mediacodec to null muxer.
    const String probeCmd =
        '-f lavfi -i color=c=black:s=64x64:d=0.04 '
        '-an -c:v hevc_mediacodec -f null -';

    final FFmpegSession session = await FFmpegKit.execute(probeCmd);
    final ReturnCode? rc = await session.getReturnCode();
    _cachedHevcSupport = ReturnCode.isSuccess(rc);
    return _cachedHevcSupport!;
  }

  /// Exports [inputPath] to [outputPath] using Android MediaCodec H.265.
  /// Automatically falls back to H.264 if hardware HEVC is unavailable or fails.
  static Future<HevcExportResult> exportVideo({
    required String inputPath,
    required String outputPath,
    String videoFilterChain = 'null',
    int bitrateKbps = 6000,
    bool preferHevc = true,
  }) async {
    final bool canUseHevc = preferHevc && await isHardwareHevcSupported();

    if (canUseHevc) {
      final String hevcCmd =
          '-y -i "$inputPath" '
          '-vf "$videoFilterChain" '
          '-c:v hevc_mediacodec -b:v ${bitrateKbps}k -tag:v hvc1 '
          '-pix_fmt yuv420p '
          '-c:a aac -b:a 192k '
          '-movflags +faststart "$outputPath"';

      final FFmpegSession hevcSession = await FFmpegKit.execute(hevcCmd);
      final ReturnCode? hevcRc = await hevcSession.getReturnCode();

      if (ReturnCode.isSuccess(hevcRc)) {
        return HevcExportResult(
          success: true,
          usedHevc: true,
          outputPath: outputPath,
          userMessage: 'Exported in H.265 (HEVC) using hardware acceleration.',
        );
      }
      // HEVC was supported but this encode failed — fall through to
      // H.264, but do NOT misreport it as "not supported".
      return _exportH264(
        inputPath: inputPath,
        outputPath: outputPath,
        videoFilterChain: videoFilterChain,
        hevcFailed: true,
      );
    }

    // Automatic fallback to H.264 (never libx265)
    return _exportH264(
      inputPath: inputPath,
      outputPath: outputPath,
      videoFilterChain: videoFilterChain,
      hevcFailed: false,
    );
  }

  static Future<HevcExportResult> _exportH264({
    required String inputPath,
    required String outputPath,
    required String videoFilterChain,
    required bool hevcFailed,
  }) async {
    final String h264Cmd =
        '-y -i "$inputPath" '
        '-vf "$videoFilterChain" '
        '-c:v libx264 -preset veryfast -crf 23 '
        '-pix_fmt yuv420p '
        '-c:a aac -b:a 192k '
        '-movflags +faststart "$outputPath"';

    final FFmpegSession h264Session = await FFmpegKit.execute(h264Cmd);
    final ReturnCode? h264Rc = await h264Session.getReturnCode();

    final bool ok = ReturnCode.isSuccess(h264Rc);
    final String msg;
    if (!ok) {
      msg = 'Video export failed.';
    } else if (hevcFailed) {
      msg = 'H.265 hardware encode failed on this phone — exported in H.264 instead.';
    } else {
      msg = 'H.265 hardware encoder not supported on this phone — automatically exported in H.264.';
    }

    return HevcExportResult(
      success: ok,
      usedHevc: false,
      outputPath: outputPath,
      userMessage: msg,
    );
  }
}
