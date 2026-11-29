import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/ffmpeg_service.dart';
import 'motion_render.dart';
import 'motion_scene.dart';

const int kMotionExportFps = 24;
const int kMotionExportMaxFrames = 240;

/// libvpx-vp9 speed flags (v1.32.0, motion Place-on-Video hang
/// fix). The encoder defaults are deadline=good + cpu-used=0
/// (slowest, best quality): 72 frames of 720p took ~18 s on a
/// fast VM and minutes on a phone, with no progress shown, so
/// "Place on Video" looked hung forever. realtime + cpu-used 4
/// + row-mt 1 encodes the same frames ~3x faster (measured
/// 18.5 s -> 6.5 s at 2M bitrate); flat motion graphics (text,
/// shapes, gradients) lose nothing visible.
const String kMotionVp9FastFlags = '-deadline realtime -cpu-used 4 -row-mt 1';

/// The transparent-WebM encode for Place on Video (the motion
/// editor's `_lagao` flow). Single-sourced so the command the
/// UI runs is exactly the command the tests pin: same fast
/// flags as the standalone export. Paths must already be quoted
/// (see [FfmpegService.q]) — the builder does not quote.
String motionPlaceOnVideoWebmCommand({
  required String quotedFramesPattern,
  required String quotedOutputPath,
  int bitrate = 2000000,
}) =>
    '-y -framerate $kMotionExportFps -i $quotedFramesPattern '
    '-c:v libvpx-vp9 -pix_fmt yuva420p -b:v $bitrate '
    '$kMotionVp9FastFlags $quotedOutputPath';

enum MotionExportFormat {
  mp4,
  webmAlpha,
  movAlpha,
  pngSequence;

  String get label {
    switch (this) {
      case MotionExportFormat.mp4:
        return 'MP4 (H.264)';
      case MotionExportFormat.webmAlpha:
        return 'WebM (VP9 Alpha)';
      case MotionExportFormat.movAlpha:
        return 'MOV (ProRes 4444)';
      case MotionExportFormat.pngSequence:
        return 'PNG Sequence';
    }
  }

  String get extension {
    switch (this) {
      case MotionExportFormat.mp4:
        return 'mp4';
      case MotionExportFormat.webmAlpha:
        return 'webm';
      case MotionExportFormat.movAlpha:
        return 'mov';
      case MotionExportFormat.pngSequence:
        return 'png';
    }
  }

  bool get transparent => this != MotionExportFormat.mp4;

  bool get isSequence => this == MotionExportFormat.pngSequence;
}

enum MotionExportResolution {
  hd720(720),
  fullHd1080(1080),
  uhd4k(2160);

  const MotionExportResolution(this.height);

  final int height;

  String get label {
    switch (this) {
      case MotionExportResolution.hd720:
        return '720p HD';
      case MotionExportResolution.fullHd1080:
        return '1080p Full HD';
      case MotionExportResolution.uhd4k:
        return '4K UHD';
    }
  }
}

enum MotionExportQuality {
  standard,
  high;

  String get label {
    switch (this) {
      case MotionExportQuality.standard:
        return 'Standard';
      case MotionExportQuality.high:
        return 'High';
    }
  }
}

int _roundEvenMin2(num value) {
  final rounded = (value / 2).round() * 2;
  return rounded < 2 ? 2 : rounded;
}

({int width, int height}) motionExportSize(
  MotionScene scene,
  MotionExportResolution res,
) {
  final double aspect =
      (scene.width > 0 && scene.height > 0) ? scene.width / scene.height : 16 / 9;
  final int height = _roundEvenMin2(res.height);
  final int width = _roundEvenMin2(height * aspect);
  return (width: width, height: height);
}

int motionExportFrameCount(MotionScene scene) {
  final int raw = (scene.durationSec * kMotionExportFps).round();
  if (raw < 1) return 1;
  if (raw > kMotionExportMaxFrames) return kMotionExportMaxFrames;
  return raw;
}

bool motionExportFormatAvailable(
  MotionExportFormat format, {
  required bool? webmProbed,
  required bool? movProbed,
}) {
  switch (format) {
    case MotionExportFormat.mp4:
    case MotionExportFormat.pngSequence:
      return true;
    case MotionExportFormat.webmAlpha:
      return webmProbed == true;
    case MotionExportFormat.movAlpha:
      return movProbed == true;
  }
}

bool motionExportResolutionAvailable(
  MotionExportResolution res, {
  required double durationSec,
  required bool proActive,
}) {
  switch (res) {
    case MotionExportResolution.hd720:
    case MotionExportResolution.fullHd1080:
      return true;
    case MotionExportResolution.uhd4k:
      return durationSec <= 6.0 || proActive;
  }
}

bool motionExportQualityApplies(MotionExportFormat format) {
  return format == MotionExportFormat.mp4 ||
      format == MotionExportFormat.webmAlpha;
}

MotionScene motionTransparentScene(MotionScene scene) {
  return scene.copyWith(bgColor: 0, bgColor2: null);
}

int motionExportVideoBitrate({
  required int width,
  required int height,
  required MotionExportQuality quality,
}) {
  final int safeW = width > 0 ? width : 2;
  final int safeH = height > 0 ? height : 2;
  const double refPixels = 1920.0 * 1080.0;
  const double refStandardBps = 5000000.0;
  final double qualityFactor = quality == MotionExportQuality.high ? 2.0 : 1.0;
  final int bps =
      (refStandardBps * ((safeW * safeH) / refPixels) * qualityFactor).round();
  return bps < 500000 ? 500000 : bps;
}

int estimateMotionExportBytes({
  required MotionScene scene,
  required MotionExportFormat format,
  required MotionExportResolution resolution,
  required MotionExportQuality quality,
}) {
  final size = motionExportSize(scene, resolution);
  final int frameCount = motionExportFrameCount(scene);

  if (format == MotionExportFormat.pngSequence) {
    final double perFrameBytes = size.width * size.height * 0.6;
    final int total = (perFrameBytes * frameCount).round();
    return total < 1 ? 1 : total;
  }

  final double durationSec =
      scene.durationSec > 0 ? scene.durationSec : frameCount / kMotionExportFps;
  final int baseBitrate = motionExportVideoBitrate(
    width: size.width,
    height: size.height,
    quality: quality,
  );
  final double codecMultiplier =
      format == MotionExportFormat.movAlpha ? 6.0 : 1.0;
  final int bytes = ((baseBitrate * codecMultiplier * durationSec) / 8.0).round();
  return bytes < 1 ? 1 : bytes;
}

String motionExportEncodeCommand({
  required String framesPattern,
  required String outputPath,
  required MotionExportFormat format,
  required int width,
  required int height,
  required MotionExportQuality quality,
}) {
  switch (format) {
    case MotionExportFormat.mp4:
      final int crf = quality == MotionExportQuality.high ? 16 : 23;
      return '-framerate $kMotionExportFps -i "$framesPattern" '
          '-c:v libx264 -pix_fmt yuv420p -crf $crf '
          '-movflags +faststart -y "$outputPath"';
    case MotionExportFormat.webmAlpha:
      final int bitrate = motionExportVideoBitrate(
        width: width,
        height: height,
        quality: quality,
      );
      return '-framerate $kMotionExportFps -i "$framesPattern" '
          '-c:v libvpx-vp9 -pix_fmt yuva420p -b:v $bitrate '
          '$kMotionVp9FastFlags -y "$outputPath"';
    case MotionExportFormat.movAlpha:
      return '-framerate $kMotionExportFps -i "$framesPattern" '
          '-c:v prores_ks -profile:v 4444 -pix_fmt yuva444p10le '
          '-y "$outputPath"';
    case MotionExportFormat.pngSequence:
      throw ArgumentError(
        'MotionExportFormat.pngSequence does not have an FFmpeg encode command.',
      );
  }
}

@immutable
class MotionExportResult {
  const MotionExportResult({
    required this.format,
    required this.path,
    required this.bytes,
    required this.width,
    required this.height,
    required this.frameCount,
  });

  final MotionExportFormat format;
  final String path;
  final int bytes;
  final int width;
  final int height;
  final int frameCount;
}

class MotionExportService {
  MotionExportService._();

  static const String folderName = 'motion_exports';

  static String slug(String name) {
    final String lower = name.toLowerCase();
    final String replaced = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    String trimmed = replaced.replaceAll(RegExp(r'^-+|-+$'), '');
    if (trimmed.length > 40) {
      trimmed = trimmed.substring(0, 40).replaceAll(RegExp(r'-+$'), '');
    }
    return trimmed.isEmpty ? 'design' : trimmed;
  }

  static Future<MotionExportResult> exportDesign({
    required MotionScene scene,
    required String name,
    required MotionExportFormat format,
    required MotionExportResolution resolution,
    required MotionExportQuality quality,
    Map<String, ui.Image> images = const {},
    void Function(double progress)? onProgress,
    Directory? dirOverride,
  }) async {
    final Directory outDir = dirOverride ??
        Directory(
          p.join((await getApplicationDocumentsDirectory()).path, folderName),
        );
    if (!await outDir.exists()) {
      await outDir.create(recursive: true);
    }

    final MotionScene renderScene =
        format.transparent ? motionTransparentScene(scene) : scene;
    final ({int width, int height}) size =
        motionExportSize(renderScene, resolution);
    final int frameCount = motionExportFrameCount(renderScene);
    final int stamp = DateTime.now().millisecondsSinceEpoch;
    final String safeSlug = slug(name);

    final Directory tempDir = Directory(
      p.join(outDir.path, '.tmp_${safeSlug}_$stamp'),
    );
    File? partialOutputFile;
    Directory? partialSequenceDir;
    bool keepTempAsDeliverable = false;

    try {
      await tempDir.create(recursive: true);
      onProgress?.call(0.0);

      int renderedBytes = 0;
      for (int i = 0; i < frameCount; i++) {
        final double t = i / kMotionExportFps;
        final Uint8List pngBytes = await renderMotionFramePng(
          renderScene,
          t,
          width: size.width,
          height: size.height,
          images: images,
        );
        final String frameName = 'f${i.toString().padLeft(4, '0')}.png';
        final File frameFile = File(p.join(tempDir.path, frameName));
        await frameFile.writeAsBytes(pngBytes, flush: true);
        renderedBytes += pngBytes.length;
        onProgress?.call(((i + 1) / frameCount) * 0.7);
      }

      if (format == MotionExportFormat.pngSequence) {
        final String targetPath = p.join(outDir.path, '${safeSlug}_${stamp}_png');
        final Directory targetDir = Directory(targetPath);
        partialSequenceDir = targetDir;
        await tempDir.rename(targetDir.path);
        keepTempAsDeliverable = true;
        onProgress?.call(1.0);
        return MotionExportResult(
          format: format,
          path: targetDir.path,
          bytes: renderedBytes,
          width: size.width,
          height: size.height,
          frameCount: frameCount,
        );
      }

      final String outPath =
          p.join(outDir.path, '${safeSlug}_$stamp.${format.extension}');
      partialOutputFile = File(outPath);

      final String framesPattern = p.join(tempDir.path, 'f%04d.png');
      final String command = motionExportEncodeCommand(
        framesPattern: framesPattern,
        outputPath: outPath,
        format: format,
        width: size.width,
        height: size.height,
        quality: quality,
      );

      onProgress?.call(0.75);
      final encodeResult = await FfmpegService.run(command);
      if (!encodeResult.ok) {
        throw StateError(
          'Encoding failed: ${encodeResult.logs}',
        );
      }

      if (!await partialOutputFile.exists()) {
        throw StateError('Encoded output file was not created.');
      }
      final int outBytes = await partialOutputFile.length();
      if (outBytes <= 0) {
        throw StateError('Encoded output file is empty.');
      }

      onProgress?.call(1.0);
      return MotionExportResult(
        format: format,
        path: outPath,
        bytes: outBytes,
        width: size.width,
        height: size.height,
        frameCount: frameCount,
      );
    } catch (e) {
      await _safeDeleteFile(partialOutputFile);
      await _safeDeleteDir(partialSequenceDir);
      await _safeDeleteDir(tempDir);
      final String reason = e is StateError ? e.message : e.toString();
      throw StateError('Motion export failed: $reason');
    } finally {
      if (!keepTempAsDeliverable) {
        await _safeDeleteDir(tempDir);
      }
    }
  }

  static Future<({bool ok, String? error})> shareExport(File file) async {
    try {
      if (!await file.exists()) {
        return (ok: false, error: 'Export file does not exist.');
      }
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path)]),
      );
      return (ok: true, error: null);
    } catch (e) {
      return (ok: false, error: e.toString());
    }
  }

  static Future<void> _safeDeleteFile(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static Future<void> _safeDeleteDir(Directory? dir) async {
    if (dir == null) return;
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }
}
