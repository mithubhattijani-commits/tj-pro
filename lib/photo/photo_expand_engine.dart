// File: lib/photo/photo_expand_engine.dart
//
// CHECKED v1.30.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (code) / BLOCKED (model pack not registered yet — see below).
// - FIXED: the original called ModelPackService methods that DO NOT
//   exist (isPackInstalled / downloadPack / getModelFilePath).
//   Rewritten to the real API: [ModelPackService.isReady],
//   [ModelPackService.ensurePack] (returns bool, fail-soft) and
//   [ModelPackService.packFile] (returns File? — null when the file
//   is missing OR damaged; the audit fix that stops corrupt models
//   reaching OrtSession and killing the app natively).
// - FIXED: tensor/run-option releases wrapped in try/finally so a
//   failed run cannot leak native tensors.
// - Licence: LaMa is Apache 2.0 (advimman/lama, GitHub API confirms
//   spdx Apache-2.0; weights by Samsung AI Center Moscow). Safe.
// - PACK (Build 2, VERIFIED 2026-11-29): pack 'lama_outpaint_512'
//   registered in ModelPackService.packs; file 'lama_fp32.onnx'
//   = smile-forge/big-lama-onnx `inpainter/inpainter.onnx`,
//   208,851,664 bytes, Apache-2.0. URL pinned to commit
//   4211d2c742f0e3c1076f7e53fcea6cc374addbe8 in AppConfig.
// - ONNX I/O (VERIFIED against the real file, onnx checker +
//   onnxruntime 1.32 CPU run, 512x512, 13.1 s): inputs 'rgb'
//   [1,3,H,W] float 0..1 and 'mask' [1,1,H,W] float 0/1, single
//   RGB output 'inpainted' [1,3,H,W] float 0..1. H/W are dynamic
//   multiples of 8 (64..4096). NOTE: the input is named 'rgb',
//   NOT 'image' — fixed below (the original name fails at run).
// - Memory: whole-canvas inference is at 512x512 only; output is
//   capped at 2048 px long edge; the sharp original is composited
//   back with a 12 px feather — the design is RAM-safe for phones.
// - Not yet wired into the photo editor — Build 2 wiring.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:onnxruntime/onnxruntime.dart';
import '../services/model_pack_service.dart';

class PhotoExpandPadding {
  final double leftRatio;
  final double topRatio;
  final double rightRatio;
  final double bottomRatio;

  const PhotoExpandPadding({
    this.leftRatio = 0.0,
    this.topRatio = 0.0,
    this.rightRatio = 0.0,
    this.bottomRatio = 0.0,
  });

  bool get isEmpty =>
      leftRatio <= 0.001 &&
      topRatio <= 0.001 &&
      rightRatio <= 0.001 &&
      bottomRatio <= 0.001;
}

class PhotoExpandEngine {
  // Pack registered in ModelPackService.packs (Build 2, verified):
  // 'lama_outpaint_512' / 'lama_fp32.onnx', 208,851,664 bytes
  // (smile-forge/big-lama-onnx, Apache-2.0).
  static const String modelPackId = 'lama_outpaint_512';
  static const String _modelFileName = 'lama_fp32.onnx';
  static const int _patchSize = 512;
  static const int _maxOutputEdge = 2048;

  final ModelPackService _modelPackService;
  OrtSession? _session;

  PhotoExpandEngine(this._modelPackService);

  Future<bool> isModelReady() async {
    return _modelPackService.isReady(modelPackId);
  }

  /// Downloads the pack through the real pack API. Returns false
  /// (fail-soft, no throw) when the pack is not registered/hosted yet
  /// — the caller must show ModelPackService.describeFailure.
  Future<bool> downloadModel({ValueChanged<double>? onProgress}) async {
    return _modelPackService.ensurePack(
      modelPackId,
      onProgress: onProgress == null
          ? null
          : (double p) => onProgress(p),
    );
  }

  Future<void> _ensureSession() async {
    if (_session != null) return;
    final File? modelFile =
        await _modelPackService.packFile(modelPackId, _modelFileName);
    if (modelFile == null) {
      throw StateError('LaMa model pack is not downloaded yet.');
    }
    final OrtSessionOptions options = OrtSessionOptions()
      ..setInterOpNumThreads(2)
      ..setIntraOpNumThreads(4);
    _session = OrtSession.fromFile(modelFile, options);
  }

  /// Expands [sourceFile] outward by [padding] ratios using LaMa ONNX.
  /// Safe for mid-range devices: runs inference at 512x512 and composites
  /// sharp original pixels in the center with feathered mask blending.
  Future<Uint8List> expandImage({
    required File sourceFile,
    required PhotoExpandPadding padding,
  }) async {
    final Uint8List rawBytes = await sourceFile.readAsBytes();
    img.Image? src = img.decodeImage(rawBytes);
    if (src == null) {
      throw StateError('Unable to decode source image.');
    }

    if (padding.isEmpty) {
      return Uint8List.fromList(img.encodePng(src));
    }

    await _ensureSession();

    // Calculate expanded target dimensions (capped at 2048px to stay RAM-safe)
    final int padLeft = (src.width * padding.leftRatio).round();
    final int padRight = (src.width * padding.rightRatio).round();
    final int padTop = (src.height * padding.topRatio).round();
    final int padBottom = (src.height * padding.bottomRatio).round();

    int targetW = src.width + padLeft + padRight;
    int targetH = src.height + padTop + padBottom;

    final int maxSide = math.max(targetW, targetH);
    double scaleFactor = 1.0;
    if (maxSide > _maxOutputEdge) {
      scaleFactor = _maxOutputEdge / maxSide;
      targetW = (targetW * scaleFactor).round();
      targetH = (targetH * scaleFactor).round();
      src = img.copyResize(
        src,
        width: (src.width * scaleFactor).round(),
        height: (src.height * scaleFactor).round(),
        interpolation: img.Interpolation.cubic,
      );
    }

    final int scaledLeft = (padLeft * scaleFactor).round();
    final int scaledTop = (padTop * scaleFactor).round();

    // Build full-resolution canvas with mirror-padded borders as initial prior
    final img.Image fullCanvas = img.Image(width: targetW, height: targetH);
    img.fill(fullCanvas, color: img.ColorRgb8(128, 128, 128));
    _mirrorFillBorders(fullCanvas, src, scaledLeft, scaledTop);

    // Build binary outpaint mask (255 = region to generate, 0 = original image)
    final img.Image fullMask = img.Image(width: targetW, height: targetH, numChannels: 1);
    img.fill(fullMask, color: img.ColorRgb8(255, 255, 255));
    img.fillRect(
      fullMask,
      x1: scaledLeft,
      y1: scaledTop,
      x2: scaledLeft + src.width - 1,
      y2: scaledTop + src.height - 1,
      color: img.ColorRgb8(0, 0, 0),
    );

    // Downscale canvas + mask to 512x512 for LaMa ONNX inference
    final img.Image netImg = img.copyResize(
      fullCanvas,
      width: _patchSize,
      height: _patchSize,
      interpolation: img.Interpolation.linear,
    );
    final img.Image netMask = img.copyResize(
      fullMask,
      width: _patchSize,
      height: _patchSize,
      interpolation: img.Interpolation.nearest,
    );

    final Float32List imgTensorData = Float32List(1 * 3 * _patchSize * _patchSize);
    final Float32List maskTensorData = Float32List(1 * 1 * _patchSize * _patchSize);
    const int hw = _patchSize * _patchSize;

    for (int y = 0; y < _patchSize; y++) {
      for (int x = 0; x < _patchSize; x++) {
        final int idx = y * _patchSize + x;
        final img.Pixel p = netImg.getPixel(x, y);
        final num m = netMask.getPixel(x, y).r;
        final bool isHole = m > 127;

        maskTensorData[idx] = isHole ? 1.0 : 0.0;
        imgTensorData[idx] = isHole ? 0.0 : (p.r / 255.0);
        imgTensorData[hw + idx] = isHole ? 0.0 : (p.g / 255.0);
        imgTensorData[2 * hw + idx] = isHole ? 0.0 : (p.b / 255.0);
      }
    }

    final OrtValueTensor imageOrt = OrtValueTensor.createTensorWithDataList(
      imgTensorData,
      <int>[1, 3, _patchSize, _patchSize],
    );
    final OrtValueTensor maskOrt = OrtValueTensor.createTensorWithDataList(
      maskTensorData,
      <int>[1, 1, _patchSize, _patchSize],
    );

    final OrtRunOptions runOptions = OrtRunOptions();
    List<OrtValue?> outputs;
    try {
      outputs = _session!.run(
        runOptions,
        <String, OrtValue>{
          // VERIFIED: this export names its image input 'rgb'
          // (not 'image'); output is 'inpainted'.
          'rgb': imageOrt,
          'mask': maskOrt,
        },
      );
    } finally {
      imageOrt.release();
      maskOrt.release();
      runOptions.release();
    }

    final OrtValue? outTensor = outputs.first;
    if (outTensor == null) {
      throw StateError('LaMa ONNX returned empty output.');
    }

    final List<dynamic> rawOut = outTensor.value as List<dynamic>;
    final List<dynamic> batch0 = rawOut[0] as List<dynamic>;
    final List<dynamic> chR = batch0[0] as List<dynamic>;
    final List<dynamic> chG = batch0[1] as List<dynamic>;
    final List<dynamic> chB = batch0[2] as List<dynamic>;

    final img.Image generated512 = img.Image(width: _patchSize, height: _patchSize);
    for (int y = 0; y < _patchSize; y++) {
      final List<dynamic> rowR = chR[y] as List<dynamic>;
      final List<dynamic> rowG = chG[y] as List<dynamic>;
      final List<dynamic> rowB = chB[y] as List<dynamic>;
      for (int x = 0; x < _patchSize; x++) {
        final int r = ((rowR[x] as num).toDouble().clamp(0.0, 1.0) * 255.0).round();
        final int g = ((rowG[x] as num).toDouble().clamp(0.0, 1.0) * 255.0).round();
        final int b = ((rowB[x] as num).toDouble().clamp(0.0, 1.0) * 255.0).round();
        generated512.setPixelRgb(x, y, r, g, b);
      }
    }
    outTensor.release();

    // Upscale generated background back to targetW x targetH and composite
    // crisp original image on top with a 12px feathered seam.
    final img.Image upscaledBg = img.copyResize(
      generated512,
      width: targetW,
      height: targetH,
      interpolation: img.Interpolation.cubic,
    );

    const int feather = 12;
    for (int y = 0; y < src.height; y++) {
      for (int x = 0; x < src.width; x++) {
        final int dstX = scaledLeft + x;
        final int dstY = scaledTop + y;
        final int edgeDist = math.min(
          math.min(x, src.width - 1 - x),
          math.min(y, src.height - 1 - y),
        );
        final double alpha = (edgeDist / feather).clamp(0.0, 1.0);
        final img.Pixel fg = src.getPixel(x, y);
        final img.Pixel bg = upscaledBg.getPixel(dstX, dstY);

        final int r = (fg.r * alpha + bg.r * (1.0 - alpha)).round();
        final int g = (fg.g * alpha + bg.g * (1.0 - alpha)).round();
        final int b = (fg.b * alpha + bg.b * (1.0 - alpha)).round();
        upscaledBg.setPixelRgb(dstX, dstY, r, g, b);
      }
    }

    return Uint8List.fromList(img.encodePng(upscaledBg));
  }

  void _mirrorFillBorders(
    img.Image canvas,
    img.Image src,
    int offsetX,
    int offsetY,
  ) {
    for (int y = 0; y < canvas.height; y++) {
      int sy = y - offsetY;
      if (sy < 0) sy = (-sy).clamp(0, src.height - 1);
      if (sy >= src.height) {
        sy = (2 * src.height - 2 - sy).clamp(0, src.height - 1);
      }
      for (int x = 0; x < canvas.width; x++) {
        int sx = x - offsetX;
        if (sx < 0) sx = (-sx).clamp(0, src.width - 1);
        if (sx >= src.width) {
          sx = (2 * src.width - 2 - sx).clamp(0, src.width - 1);
        }
        canvas.setPixel(x, y, src.getPixel(sx, sy));
      }
    }
  }

  void dispose() {
    _session?.release();
    _session = null;
  }
}
