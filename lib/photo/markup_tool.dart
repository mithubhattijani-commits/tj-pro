// File: lib/photo/markup_tool.dart
//
// CHECKED v1.30.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (code) / BLOCKED (model pack not registered yet — see below).
// - FIXED: ModelPackService calls rewritten to the real API
//   (isReady / ensurePack / packFile). The original called methods
//   that do not exist (isPackInstalled / downloadPack / getModelFilePath).
// - ONNX I/O (VERIFIED, Build 2, 2026-11-29, against the real
//   files hkn1304/mobilesam-onnx, onnx checker + onnxruntime 1.32
//   CPU runs): encoder input is 'input_image' [1,3,1024,1024]
//   (NOT 'images'), output 'image_embeddings' [1,256,64,64];
//   decoder inputs 'image_embeddings', 'point_coords' [1,2,2],
//   'point_labels' [1,2], 'mask_input' [1,1,256,256],
//   'has_mask_input' [1], 'orig_im_size' [2] — ALL float32 in
//   THIS export (point_labels / orig_im_size are NOT int64 here,
//   fixed below); outputs 'masks' [1,1,H,W] (ONE mask, raw
//   logits, already resized to orig_im_size — no 3-mask pick, no
//   256 resize), 'iou_predictions' [1,1], 'low_res_masks'
//   [1,1,256,256]. Mask threshold is logit > 0.
// - PACK (Build 2, VERIFIED): 'mobile_sam_vit_t' registered in
//   ModelPackService.packs: encoder 28,016,162 B, decoder
//   16,500,644 B, pinned-commit HF URLs in AppConfig.
// - MarkupRenderer (preview + export share one painter) was sound
//   and is unchanged — preview/export parity holds by construction.
// - Not yet wired into the photo editor — Build 2 wiring.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:onnxruntime/onnxruntime.dart';
import '../services/model_pack_service.dart';

enum MarkupMode { samSelect, arrow, box, highlight, text }

class MarkupAnnotation {
  final MarkupMode mode;
  final Offset startNorm;
  final Offset endNorm;
  final Color color;
  final double strokeWidthNorm;
  final String? text;

  const MarkupAnnotation({
    required this.mode,
    required this.startNorm,
    required this.endNorm,
    required this.color,
    this.strokeWidthNorm = 0.008,
    this.text,
  });
}

class MobileSamSegmenter {
  // Pack registered in ModelPackService.packs (Build 2, verified):
  // mobile_sam_encoder.onnx 28,016,162 B + mobile_sam_decoder.onnx
  // 16,500,644 B (hkn1304/mobilesam-onnx; upstream Apache-2.0).
  static const String modelPackId = 'mobile_sam_vit_t';
  static const String _encoderFile = 'mobile_sam_encoder.onnx';
  static const String _decoderFile = 'mobile_sam_decoder.onnx';
  static const int _samSize = 1024;

  final ModelPackService _modelPackService;
  OrtSession? _encoder;
  OrtSession? _decoder;
  Float32List? _cachedEmbedding;
  // Letterbox used for the last encodeImage call, so tap coordinates
  // map back into the 1024x1024 encoder space.
  double _encodeScale = 1.0;
  double _encodePadX = 0.0;
  double _encodePadY = 0.0;
  int _encodeSrcW = 0;
  int _encodeSrcH = 0;

  MobileSamSegmenter(this._modelPackService);

  Future<void> ensureLoaded() async {
    if (_encoder != null && _decoder != null) return;
    if (!await _modelPackService.isReady(modelPackId)) {
      final bool ok = await _modelPackService.ensurePack(modelPackId);
      if (!ok) {
        throw StateError('MobileSAM model pack is not available yet.');
      }
    }
    final File? encFile =
        await _modelPackService.packFile(modelPackId, _encoderFile);
    final File? decFile =
        await _modelPackService.packFile(modelPackId, _decoderFile);
    if (encFile == null || decFile == null) {
      throw StateError('MobileSAM model files are not downloaded yet.');
    }
    final OrtSessionOptions opts = OrtSessionOptions()..setIntraOpNumThreads(4);
    _encoder = OrtSession.fromFile(encFile, opts);
    _decoder = OrtSession.fromFile(decFile, opts);
  }

  /// Computes image embedding once per photo so subsequent taps run fast.
  /// SAM preprocessing: longest side -> 1024, pad to 1024x1024 (no squash).
  Future<void> encodeImage(img.Image source) async {
    await ensureLoaded();
    _encodeSrcW = source.width;
    _encodeSrcH = source.height;
    _encodeScale = _samSize / math.max(source.width, source.height);
    final int resizedW = (source.width * _encodeScale).round();
    final int resizedH = (source.height * _encodeScale).round();
    _encodePadX = (_samSize - resizedW) / 2.0;
    _encodePadY = (_samSize - resizedH) / 2.0;

    final img.Image resized = img.copyResize(
      source,
      width: resizedW,
      height: resizedH,
      interpolation: img.Interpolation.linear,
    );
    final img.Image padded = img.Image(width: _samSize, height: _samSize);
    img.fill(padded, color: img.ColorRgb8(0, 0, 0));
    img.compositeImage(padded, resized,
        dstX: _encodePadX.round(), dstY: _encodePadY.round());

    // ImageNet mean/std normalization
    const List<double> mean = <double>[123.675, 116.28, 103.53];
    const List<double> std = <double>[58.395, 57.12, 57.375];
    final Float32List inputData = Float32List(1 * 3 * _samSize * _samSize);
    const int hw = _samSize * _samSize;

    for (int y = 0; y < _samSize; y++) {
      for (int x = 0; x < _samSize; x++) {
        final img.Pixel p = padded.getPixel(x, y);
        final int idx = y * _samSize + x;
        inputData[idx] = (p.r - mean[0]) / std[0];
        inputData[hw + idx] = (p.g - mean[1]) / std[1];
        inputData[2 * hw + idx] = (p.b - mean[2]) / std[2];
      }
    }

    final OrtValueTensor imgTensor = OrtValueTensor.createTensorWithDataList(
      inputData,
      <int>[1, 3, _samSize, _samSize],
    );
    final OrtRunOptions runOpts = OrtRunOptions();
    List<OrtValue?> out;
    try {
      // VERIFIED: this export names its input 'input_image'.
      out = _encoder!.run(runOpts, <String, OrtValue>{'input_image': imgTensor});
    } finally {
      imgTensor.release();
      runOpts.release();
    }

    final OrtValue? embVal = out.first;
    if (embVal != null) {
      final List<dynamic> flat = _flatten(embVal.value);
      _cachedEmbedding = Float32List.fromList(
        flat.map((dynamic e) => (e as num).toDouble()).toList(),
      );
      embVal.release();
    }
  }

  /// Segments object at normalized [tapNorm] (0..1, in the ORIGINAL
  /// photo's coordinates) and returns a translucent [ui.Image]
  /// highlight overlay matching [outWidth] x [outHeight].
  Future<ui.Image?> segmentAtPoint({
    required Offset tapNorm,
    required int outWidth,
    required int outHeight,
    required Color tintColor,
  }) async {
    if (_cachedEmbedding == null || _decoder == null) return null;

    // Map the tap from original-photo space into 1024 encoder space:
    // original pixel -> scaled by letterbox scale -> plus padding.
    final double tapX =
        tapNorm.dx * _encodeSrcW * _encodeScale + _encodePadX;
    final double tapY =
        tapNorm.dy * _encodeSrcH * _encodeScale + _encodePadY;

    final OrtValueTensor embTensor = OrtValueTensor.createTensorWithDataList(
      _cachedEmbedding!,
      <int>[1, 256, 64, 64],
    );
    final OrtValueTensor coordsTensor = OrtValueTensor.createTensorWithDataList(
      Float32List.fromList(<double>[tapX, tapY, 0.0, 0.0]),
      <int>[1, 2, 2],
    );
    // VERIFIED: THIS export takes point_labels and orig_im_size
    // as FLOAT32 (not int64 — the canonical SAM export differs).
    final OrtValueTensor labelsTensor = OrtValueTensor.createTensorWithDataList(
      Float32List.fromList(<double>[1.0, -1.0]),
      <int>[1, 2],
    );
    final OrtValueTensor maskIn = OrtValueTensor.createTensorWithDataList(
      Float32List(1 * 1 * 256 * 256),
      <int>[1, 1, 256, 256],
    );
    final OrtValueTensor hasMask = OrtValueTensor.createTensorWithDataList(
      Float32List.fromList(<double>[0.0]),
      <int>[1],
    );
    final OrtValueTensor origSize = OrtValueTensor.createTensorWithDataList(
      Float32List.fromList(<double>[outHeight.toDouble(), outWidth.toDouble()]),
      <int>[2],
    );

    final OrtRunOptions runOpts = OrtRunOptions();
    List<OrtValue?> outputs;
    try {
      outputs = _decoder!.run(
        runOpts,
        <String, OrtValue>{
          'image_embeddings': embTensor,
          'point_coords': coordsTensor,
          'point_labels': labelsTensor,
          'mask_input': maskIn,
          'has_mask_input': hasMask,
          'orig_im_size': origSize,
        },
      );
    } finally {
      embTensor.release();
      coordsTensor.release();
      labelsTensor.release();
      maskIn.release();
      hasMask.release();
      origSize.release();
      runOpts.release();
    }

    final OrtValue? maskOut = outputs.first;
    if (maskOut == null) return null;
    // VERIFIED: this export returns ONE mask [1,1,H,W] of raw
    // logits, already resized to orig_im_size (outWidth x
    // outHeight) — no 3-mask pick, no 256x256 resize. The graph
    // has no Sigmoid, so the threshold is logit > 0.
    final List<dynamic> maskBatch = (maskOut.value as List<dynamic>)[0] as List<dynamic>;
    final List<dynamic> maskRows = maskBatch[0] as List<dynamic>;
    if (outputs.length > 1 && outputs[1] != null) outputs[1]!.release();

    final Uint8List rgba = Uint8List(outWidth * outHeight * 4);
    final int r = (tintColor.r * 255.0).round();
    final int g = (tintColor.g * 255.0).round();
    final int b = (tintColor.b * 255.0).round();

    final int maskH = maskRows.length;
    for (int y = 0; y < outHeight; y++) {
      final int my = (y * maskH ~/ outHeight).clamp(0, maskH - 1);
      final List<dynamic> row = maskRows[my] as List<dynamic>;
      final int maskW = row.length;
      for (int x = 0; x < outWidth; x++) {
        final int mx = (x * maskW ~/ outWidth).clamp(0, maskW - 1);
        final double logit = (row[mx] as num).toDouble();
        if (logit > 0.0) {
          final int off = (y * outWidth + x) * 4;
          rgba[off] = r;
          rgba[off + 1] = g;
          rgba[off + 2] = b;
          rgba[off + 3] = 110;
        }
      }
    }
    maskOut.release();

    final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    final ui.ImageDescriptor desc = ui.ImageDescriptor.raw(
      buffer,
      width: outWidth,
      height: outHeight,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final ui.Codec codec = await desc.instantiateCodec();
    final ui.FrameInfo frame = await codec.getNextFrame();
    return frame.image;
  }

  List<dynamic> _flatten(dynamic list) {
    if (list is! List) return <dynamic>[list];
    final List<dynamic> result = <dynamic>[];
    for (final dynamic item in list) {
      result.addAll(_flatten(item));
    }
    return result;
  }

  void dispose() {
    _encoder?.release();
    _decoder?.release();
    _encoder = null;
    _decoder = null;
    _cachedEmbedding = null;
  }
}

/// Shared renderer used by BOTH the live preview and final PNG export
/// so annotations align 100% identically across any screen/output size.
class MarkupRenderer {
  static void paintAll({
    required Canvas canvas,
    required Size size,
    required List<ui.Image> samMasks,
    required List<MarkupAnnotation> annotations,
  }) {
    for (final ui.Image mask in samMasks) {
      paintImage(
        canvas: canvas,
        rect: Offset.zero & size,
        image: mask,
        fit: BoxFit.fill,
      );
    }

    for (final MarkupAnnotation item in annotations) {
      final Offset p1 = Offset(item.startNorm.dx * size.width, item.startNorm.dy * size.height);
      final Offset p2 = Offset(item.endNorm.dx * size.width, item.endNorm.dy * size.height);
      final double sw = math.max(2.0, item.strokeWidthNorm * size.shortestSide);

      final Paint paint = Paint()
        ..color = item.color
        ..strokeWidth = sw
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;

      switch (item.mode) {
        case MarkupMode.samSelect:
          break;
        case MarkupMode.box:
          canvas.drawRect(Rect.fromPoints(p1, p2), paint);
          break;
        case MarkupMode.highlight:
          final Paint hiPaint = Paint()
            ..color = item.color.withValues(alpha: 0.35)
            ..style = PaintingStyle.fill;
          canvas.drawRect(Rect.fromPoints(p1, p2), hiPaint);
          break;
        case MarkupMode.arrow:
          canvas.drawLine(p1, p2, paint);
          final double angle = math.atan2(p2.dy - p1.dy, p2.dx - p1.dx);
          final double headLen = sw * 3.5;
          final Offset h1 = Offset(
            p2.dx - headLen * math.cos(angle - math.pi / 6),
            p2.dy - headLen * math.sin(angle - math.pi / 6),
          );
          final Offset h2 = Offset(
            p2.dx - headLen * math.cos(angle + math.pi / 6),
            p2.dy - headLen * math.sin(angle + math.pi / 6),
          );
          canvas.drawLine(p2, h1, paint);
          canvas.drawLine(p2, h2, paint);
          break;
        case MarkupMode.text:
          if (item.text != null && item.text!.isNotEmpty) {
            final TextPainter tp = TextPainter(
              text: TextSpan(
                text: item.text,
                style: TextStyle(
                  color: item.color,
                  fontSize: math.max(14.0, size.shortestSide * 0.042),
                  fontWeight: FontWeight.bold,
                  shadows: const <Shadow>[
                    Shadow(blurRadius: 4, color: Colors.black87, offset: Offset(1, 1)),
                  ],
                ),
              ),
              textDirection: TextDirection.ltr,
            )..layout(maxWidth: size.width * 0.85);
            tp.paint(canvas, p1);
          }
          break;
      }
    }
  }

  /// Renders the base photo + SAM masks + vector annotations at exact native resolution.
  static Future<Uint8List> exportExact({
    required ui.Image baseImage,
    required List<ui.Image> samMasks,
    required List<MarkupAnnotation> annotations,
  }) async {
    final Size fullSize = Size(baseImage.width.toDouble(), baseImage.height.toDouble());
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder, Offset.zero & fullSize);

    canvas.drawImage(baseImage, Offset.zero, Paint());
    paintAll(
      canvas: canvas,
      size: fullSize,
      samMasks: samMasks,
      annotations: annotations,
    );

    final ui.Picture picture = recorder.endRecording();
    final ui.Image rendered = await picture.toImage(baseImage.width, baseImage.height);
    final ByteData? pngBytes = await rendered.toByteData(format: ui.ImageByteFormat.png);
    return pngBytes!.buffer.asUint8List();
  }
}
