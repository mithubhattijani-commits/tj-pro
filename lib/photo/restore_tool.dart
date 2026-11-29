// File: lib/photo/restore_tool.dart
//
// CHECKED v1.30.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (code) / BLOCKED (model packs not registered + DDColor I/O unverified).
// - FIXED — GPEN REPLACED: the original used GPEN-BFR-256, but
//   yangxy/GPEN has NO licence at all (GitHub API: "license": null),
//   so it is NOT safe for a commercial app. The master prompt asked
//   for GFPGAN v1.4 INT8 (Apache-2.0) — that is what this file now
//   uses. Pack id 'gfpgan_v14_int8'.
// - FIXED — whole-image face restore removed: the original ran the
//   ENTIRE photo through a 256x256 face model and upscaled it back,
//   which destroys all non-face detail. Face restore now crops each
//   detected face ([AiService.detectFaces], ML Kit — already a
//   dependency), restores the 512x512 crop, and pastes it back with a
//   feathered edge. No face found = original photo returned unchanged.
// - FIXED: ModelPackService calls rewritten to the real API
//   (isReady / ensurePack / packFile). The original called methods
//   that do not exist (isPackInstalled / downloadPack / getModelFilePath).
// - FIXED: tensor releases wrapped in try/finally.
// - DDColor licence: Apache-2.0 (confirmed — piddnad/DDColor and its
//   HF checkpoints declare Apache-2.0). DDColor I/O VERIFIED (Build 2,
//   2026-11-29) against the real export (see _runDDColor): input
//   'input' [1,3,512,512] Lab-L-as-grey, output 'output'
//   [1,2,512,512] Lab ab — the staged 3-channel-RGB-output code
//   was wrong and is fixed. GFPGAN I/O also verified: input
//   'input' [1,3,512,512] -1..1, output 'output' same shape.
// - PACKS (Build 2, VERIFIED): 'gfpgan_v14_int8' (85,567,123 B)
//   and 'ddcolor_tiny_512' (56,619,279 B) are registered in
//   ModelPackService.packs with pinned-commit HF URLs in
//   AppConfig.modelPackUrls (momoapps/optimix-models, Apache-2.0).
// - Memory: input capped at 2048 px long edge (same guard as the
//   reporter BG remover). Not yet wired into the photo editor.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:onnxruntime/onnxruntime.dart';
import '../services/ai_service.dart';
import '../services/model_pack_service.dart';

class PhotoRestoreEngine {
  // Packs registered in ModelPackService.packs (Build 2, verified):
  // GFPGAN v1.4 INT8 (Apache-2.0), 85,567,123 bytes;
  // DDColor paper-tiny INT8 (Apache-2.0), 56,619,279 bytes.
  static const String facePackId = 'gfpgan_v14_int8';
  static const String _faceModelFile = 'gfpgan_v1.4_int8.onnx';
  static const String colorizePackId = 'ddcolor_tiny_512';
  static const String _colorModelFile = 'ddcolor_tiny.onnx';
  static const int _maxLongEdge = 2048;
  static const int _faceNetSize = 512;

  final ModelPackService _modelPackService;
  OrtSession? _faceSession;
  OrtSession? _colorSession;

  PhotoRestoreEngine(this._modelPackService);

  Future<bool> areModelsReady() async {
    final bool f = await _modelPackService.isReady(facePackId);
    final bool c = await _modelPackService.isReady(colorizePackId);
    return f && c;
  }

  /// Downloads both packs. Returns false (fail-soft) when a pack is
  /// not registered/hosted yet — the caller must show
  /// ModelPackService.describeFailure.
  Future<bool> downloadModels({ValueChanged<double>? onProgress}) async {
    final bool faceOk = await _modelPackService.ensurePack(
      facePackId,
      onProgress:
          onProgress == null ? null : (double p) => onProgress(p * 0.4),
    );
    if (!faceOk) return false;
    return _modelPackService.ensurePack(
      colorizePackId,
      onProgress:
          onProgress == null ? null : (double p) => onProgress(0.4 + p * 0.6),
    );
  }

  /// Runs Face Restore (GFPGAN v1.4, face crops only) and/or Old Photo
  /// Colorize (DDColor-tiny, whole image).
  /// Automatically downscales input to 2048px max edge to prevent OOM.
  /// When face restore is on but no face is found, the photo is
  /// returned with only the colorize step applied (or unchanged).
  Future<Uint8List> processImage({
    required File sourceFile,
    required bool enableFaceRestore,
    required bool enableColorize,
    double blendStrength = 1.0,
  }) async {
    final Uint8List bytes = await sourceFile.readAsBytes();
    img.Image? working = img.decodeImage(bytes);
    if (working == null) {
      throw StateError('Invalid image file.');
    }

    // Memory guard: cap long edge at 2048px
    final int longest = math.max(working.width, working.height);
    double downscale = 1.0;
    if (longest > _maxLongEdge) {
      downscale = _maxLongEdge / longest;
      final double ratio = downscale;
      working = img.copyResize(
        working,
        width: (working.width * ratio).round(),
        height: (working.height * ratio).round(),
        interpolation: img.Interpolation.cubic,
      );
    }

    final img.Image originalCopy = working.clone();

    if (enableColorize) {
      working = await _runDDColor(working);
    }

    if (enableFaceRestore) {
      working = await _restoreFaces(working, sourceFile, downscale);
    }

    // Blend result with original based on user slider
    final double alpha = blendStrength.clamp(0.0, 1.0);
    if (alpha < 0.999) {
      for (int y = 0; y < working.height; y++) {
        for (int x = 0; x < working.width; x++) {
          final img.Pixel pNew = working.getPixel(x, y);
          final img.Pixel pOld = originalCopy.getPixel(x, y);
          working.setPixelRgb(
            x,
            y,
            (pOld.r + (pNew.r - pOld.r) * alpha).round(),
            (pOld.g + (pNew.g - pOld.g) * alpha).round(),
            (pOld.b + (pNew.b - pOld.b) * alpha).round(),
          );
        }
      }
    }

    return Uint8List.fromList(img.encodePng(working));
  }

  /// Detects faces, restores each face crop with GFPGAN, pastes back
  /// with a feathered edge. Non-face pixels are never touched.
  /// [downscale] maps the detection boxes (measured on the original
  /// file) onto the possibly-downscaled working image.
  Future<img.Image> _restoreFaces(
      img.Image input, File sourceFile, double downscale) async {
    final List<ui.Rect> faces = await AiService.detectFaces(sourceFile);
    if (faces.isEmpty) return input;

    final img.Image out = input.clone();
    for (final ui.Rect rawFace in faces) {
      // Scale the detection box onto the working image coordinates.
      final ui.Rect face = ui.Rect.fromLTWH(
        rawFace.left * downscale,
        rawFace.top * downscale,
        rawFace.width * downscale,
        rawFace.height * downscale,
      );
      // Pad the box by 30% and make it square, clamped to the image.
      final double cx = face.center.dx;
      final double cy = face.center.dy;
      double half = math.max(face.width, face.height) * 0.65;
      half = math.min(half, math.min(cx, input.width - cx));
      half = math.min(half, math.min(cy, input.height - cy));
      if (half < 16.0) continue;
      final int x0 = (cx - half).round();
      final int y0 = (cy - half).round();
      final int side = (half * 2).round();
      final img.Image crop = img.copyCrop(
        input,
        x: x0,
        y: y0,
        width: side,
        height: side,
      );
      final img.Image restored = await _runGfpgan(crop);
      _pasteFeathered(out, restored, x0, y0);
    }
    return out;
  }

  void _pasteFeathered(img.Image dst, img.Image patch, int x0, int y0) {
    const int feather = 8;
    for (int y = 0; y < patch.height; y++) {
      for (int x = 0; x < patch.width; x++) {
        final int dx = x0 + x;
        final int dy = y0 + y;
        if (dx < 0 || dy < 0 || dx >= dst.width || dy >= dst.height) continue;
        final int edgeDist = math.min(
          math.min(x, patch.width - 1 - x),
          math.min(y, patch.height - 1 - y),
        );
        final double alpha = (edgeDist / feather).clamp(0.0, 1.0);
        if (alpha <= 0.0) continue;
        final img.Pixel fg = patch.getPixel(x, y);
        final img.Pixel bg = dst.getPixel(dx, dy);
        dst.setPixelRgb(
          dx,
          dy,
          (bg.r + (fg.r - bg.r) * alpha).round(),
          (bg.g + (fg.g - bg.g) * alpha).round(),
          (bg.b + (fg.b - bg.b) * alpha).round(),
        );
      }
    }
  }

  // DDColor I/O — VERIFIED (Build 2, 2026-11-29) against the real
  // export (momoapps/optimix-models `ddcolor-paper-tiny-int8.onnx`,
  // 56,619,279 bytes; onnx checker + onnxruntime 1.32 CPU run,
  // 512x512, 20.2 s): input 'input' float32 [1,3,512,512] RGB 0..1,
  // built as DDColor's ColorizationPipeline does — resize to 512,
  // convert to Lab, keep L, set a=b=0, convert back to RGB (the
  // result is the L channel as grey, NOT plain sRGB luma);
  // output 'output' float32 [1,2,512,512] = predicted Lab a and b
  // channels (OpenCV float Lab scale, roughly -128..127). The
  // staged 3-channel-RGB-output assumption was WRONG and is fixed
  // below: ab is upscaled to full size, combined with the
  // ORIGINAL per-pixel L, and converted Lab -> RGB.
  Future<img.Image> _runDDColor(img.Image input) async {
    if (_colorSession == null) {
      final File? modelFile =
          await _modelPackService.packFile(colorizePackId, _colorModelFile);
      if (modelFile == null) {
        throw StateError('DDColor model pack is not downloaded yet.');
      }
      _colorSession = OrtSession.fromFile(
        modelFile,
        OrtSessionOptions()..setIntraOpNumThreads(4),
      );
    }

    const int netSize = 512;
    final img.Image resized = img.copyResize(
      input,
      width: netSize,
      height: netSize,
      interpolation: img.Interpolation.linear,
    );

    // Input: Lab L-only round-trip (DDColor pipeline): sRGB -> Lab,
    // keep L, a=b=0, Lab -> sRGB grey, replicated across 3 channels.
    final Float32List tensorData = Float32List(1 * 3 * netSize * netSize);
    const int hw = netSize * netSize;
    for (int y = 0; y < netSize; y++) {
      for (int x = 0; x < netSize; x++) {
        final img.Pixel p = resized.getPixel(x, y);
        final double grey =
            _labLToGrey(p.r.toDouble(), p.g.toDouble(), p.b.toDouble());
        final int idx = y * netSize + x;
        tensorData[idx] = grey;
        tensorData[hw + idx] = grey;
        tensorData[2 * hw + idx] = grey;
      }
    }

    final OrtValueTensor inTensor = OrtValueTensor.createTensorWithDataList(
      tensorData,
      <int>[1, 3, netSize, netSize],
    );
    final OrtRunOptions runOpts = OrtRunOptions();
    List<OrtValue?> outputs;
    try {
      outputs =
          _colorSession!.run(runOpts, <String, OrtValue>{'input': inTensor});
    } finally {
      inTensor.release();
      runOpts.release();
    }

    final OrtValue? outVal = outputs.first;
    if (outVal == null) return input;

    // Real output: [1,2,512,512] — channel 0 = Lab a, channel 1 = Lab b.
    final List<dynamic> batch = (outVal.value as List<dynamic>)[0] as List<dynamic>;
    final List<dynamic> aPlane = batch[0] as List<dynamic>;
    final List<dynamic> bPlane = batch[1] as List<dynamic>;
    final List<List<double>> aRows = <List<double>>[];
    final List<List<double>> bRows = <List<double>>[];
    for (int y = 0; y < netSize; y++) {
      final List<dynamic> ar = aPlane[y] as List<dynamic>;
      final List<dynamic> br = bPlane[y] as List<dynamic>;
      aRows.add(<double>[
        for (int x = 0; x < netSize; x++)
          (ar[x] as num).toDouble().clamp(-128.0, 127.0),
      ]);
      bRows.add(<double>[
        for (int x = 0; x < netSize; x++)
          (br[x] as num).toDouble().clamp(-128.0, 127.0),
      ]);
    }
    outVal.release();

    // Upscale ab to full size (bilinear, exact float planes) and
    // combine with the ORIGINAL per-pixel L, then Lab -> RGB.
    // Original luminance detail is preserved by construction.
    final List<List<double>> aFull =
        _bilinearUpscale(aRows, netSize, netSize, input.width, input.height);
    final List<List<double>> bFull =
        _bilinearUpscale(bRows, netSize, netSize, input.width, input.height);

    final img.Image merged = img.Image(width: input.width, height: input.height);
    for (int y = 0; y < input.height; y++) {
      for (int x = 0; x < input.width; x++) {
        final img.Pixel orig = input.getPixel(x, y);
        final double l = _srgbToLabL(
          orig.r.toDouble(),
          orig.g.toDouble(),
          orig.b.toDouble(),
        );
        final (double r, double g, double b) =
            _labToSrgb(l, aFull[y][x], bFull[y][x]);
        merged.setPixelRgb(x, y, r.round(), g.round(), b.round());
      }
    }
    return merged;
  }

  /// Bilinear upscale of one float plane [srcH][srcW] to [dstW]x[dstH].
  static List<List<double>> _bilinearUpscale(
    List<List<double>> src,
    int srcW,
    int srcH,
    int dstW,
    int dstH,
  ) {
    final List<List<double>> out = <List<double>>[];
    for (int y = 0; y < dstH; y++) {
      final double sy = dstH == 1
          ? 0.0
          : (y * (srcH - 1) / (dstH - 1)).clamp(0.0, (srcH - 1).toDouble());
      final int y0 = sy.floor().clamp(0, srcH - 1);
      final int y1 = math.min(y0 + 1, srcH - 1);
      final double fy = sy - y0;
      final List<double> row = <double>[];
      for (int x = 0; x < dstW; x++) {
        final double sx = dstW == 1
            ? 0.0
            : (x * (srcW - 1) / (dstW - 1)).clamp(0.0, (srcW - 1).toDouble());
        final int x0 = sx.floor().clamp(0, srcW - 1);
        final int x1 = math.min(x0 + 1, srcW - 1);
        final double fx = sx - x0;
        final double v = (src[y0][x0] * (1 - fx) + src[y0][x1] * fx) * (1 - fy) +
            (src[y1][x0] * (1 - fx) + src[y1][x1] * fx) * fy;
        row.add(v);
      }
      out.add(row);
    }
    return out;
  }

  // ---- CIE L*a*b* (D65) helpers for the DDColor pipeline. ----

  static double _fLab(double t) =>
      t > 0.008856 ? math.pow(t, 1 / 3).toDouble() : (7.787 * t) + (16 / 116);

  static double _fLabInv(double t) {
    final double t3 = t * t * t;
    return t3 > 0.008856 ? t3 : (t - 16 / 116) / 7.787;
  }

  static double _srgbToLinear(double c) {
    c /= 255.0;
    return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  static double _linearToSrgb(double c) {
    final double v = c <= 0.0031308
        ? 12.92 * c
        : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;
    return (v * 255.0).clamp(0.0, 255.0);
  }

  /// L* (0..100) of an sRGB pixel.
  static double _srgbToLabL(double r, double g, double b) {
    final double rl = _srgbToLinear(r.toDouble());
    final double gl = _srgbToLinear(g.toDouble());
    final double bl = _srgbToLinear(b.toDouble());
    final double y = 0.2126 * rl + 0.7152 * gl + 0.0722 * bl;
    return 116.0 * _fLab(y) - 16.0;
  }

  /// Grey (0..1) of the Lab round-trip with a=b=0 — the DDColor
  /// model's input for one pixel (L only, as grey RGB).
  static double _labLToGrey(double r, double g, double b) {
    final double l = _srgbToLabL(r, g, b);
    final (double gr, _, _) = _labToSrgb(l, 0.0, 0.0);
    return (gr / 255.0).clamp(0.0, 1.0);
  }

  /// Lab (L 0..100, a/b roughly -128..127) -> sRGB (0..255 each).
  static (double, double, double) _labToSrgb(double l, double a, double b) {
    final double fy = (l + 16.0) / 116.0;
    final double fx = fy + a / 500.0;
    final double fz = fy - b / 200.0;
    final double x = 0.95047 * _fLabInv(fx);
    final double y = _fLabInv(fy);
    final double z = 1.08883 * _fLabInv(fz);
    final double r = _linearToSrgb(3.2406 * x - 1.5372 * y - 0.4986 * z);
    final double g = _linearToSrgb(-0.9689 * x + 1.8758 * y + 0.0415 * z);
    final double bb = _linearToSrgb(0.0557 * x - 0.2040 * y + 1.0570 * z);
    return (r, g, bb);
  }

  /// GFPGAN v1.4: 512x512 face crop in, 512x512 restored face out.
  /// Input normalized to [-1, 1] (official GFPGAN preprocessing);
  /// output de-normalized back to [0, 255].
  Future<img.Image> _runGfpgan(img.Image faceCrop) async {
    if (_faceSession == null) {
      final File? modelFile =
          await _modelPackService.packFile(facePackId, _faceModelFile);
      if (modelFile == null) {
        throw StateError('GFPGAN model pack is not downloaded yet.');
      }
      _faceSession = OrtSession.fromFile(
        modelFile,
        OrtSessionOptions()..setIntraOpNumThreads(4),
      );
    }

    final img.Image resized = img.copyResize(
      faceCrop,
      width: _faceNetSize,
      height: _faceNetSize,
      interpolation: img.Interpolation.linear,
    );

    // Normalize [-1, 1] NCHW
    final Float32List data = Float32List(1 * 3 * _faceNetSize * _faceNetSize);
    const int hw = _faceNetSize * _faceNetSize;
    for (int y = 0; y < _faceNetSize; y++) {
      for (int x = 0; x < _faceNetSize; x++) {
        final img.Pixel p = resized.getPixel(x, y);
        final int idx = y * _faceNetSize + x;
        data[idx] = (p.r / 127.5) - 1.0;
        data[hw + idx] = (p.g / 127.5) - 1.0;
        data[2 * hw + idx] = (p.b / 127.5) - 1.0;
      }
    }

    final OrtValueTensor inTensor = OrtValueTensor.createTensorWithDataList(
      data,
      <int>[1, 3, _faceNetSize, _faceNetSize],
    );
    final OrtRunOptions runOpts = OrtRunOptions();
    List<OrtValue?> outputs;
    try {
      outputs =
          _faceSession!.run(runOpts, <String, OrtValue>{'input': inTensor});
    } finally {
      inTensor.release();
      runOpts.release();
    }

    final OrtValue? outVal = outputs.first;
    if (outVal == null) return faceCrop;

    final List<dynamic> batch = (outVal.value as List<dynamic>)[0] as List<dynamic>;
    final List<dynamic> rPlane = batch[0] as List<dynamic>;
    final List<dynamic> gPlane = batch[1] as List<dynamic>;
    final List<dynamic> bPlane = batch[2] as List<dynamic>;

    final img.Image restored = img.Image(width: _faceNetSize, height: _faceNetSize);
    for (int y = 0; y < _faceNetSize; y++) {
      final List<dynamic> rr = rPlane[y] as List<dynamic>;
      final List<dynamic> gg = gPlane[y] as List<dynamic>;
      final List<dynamic> bb = bPlane[y] as List<dynamic>;
      for (int x = 0; x < _faceNetSize; x++) {
        final int r = (((rr[x] as num).toDouble().clamp(-1.0, 1.0) + 1.0) * 127.5).round();
        final int g = (((gg[x] as num).toDouble().clamp(-1.0, 1.0) + 1.0) * 127.5).round();
        final int b = (((bb[x] as num).toDouble().clamp(-1.0, 1.0) + 1.0) * 127.5).round();
        restored.setPixelRgb(x, y, r, g, b);
      }
    }
    outVal.release();

    return img.copyResize(
      restored,
      width: faceCrop.width,
      height: faceCrop.height,
      interpolation: img.Interpolation.cubic,
    );
  }

  void dispose() {
    _faceSession?.release();
    _colorSession?.release();
    _faceSession = null;
    _colorSession = null;
  }
}

class PhotoRestoreSheet extends StatefulWidget {
  final PhotoRestoreEngine engine;
  final File imageFile;
  final ValueChanged<Uint8List> onResultReady;

  const PhotoRestoreSheet({
    super.key,
    required this.engine,
    required this.imageFile,
    required this.onResultReady,
  });

  @override
  State<PhotoRestoreSheet> createState() => _PhotoRestoreSheetState();
}

class _PhotoRestoreSheetState extends State<PhotoRestoreSheet> {
  bool _faceRestore = true;
  bool _colorize = false;
  double _strength = 0.85;
  bool _busy = false;
  double _downloadProgress = 0.0;
  String _status = 'Ready';

  Future<void> _apply() async {
    if (!_faceRestore && !_colorize) return;
    setState(() {
      _busy = true;
      _status = 'Checking models...';
    });

    try {
      final bool ready = await widget.engine.areModelsReady();
      if (!ready) {
        setState(() => _status = 'Downloading Restore Pack...');
        final bool ok = await widget.engine.downloadModels(
          onProgress: (double p) {
            if (mounted) setState(() => _downloadProgress = p);
          },
        );
        if (!ok) {
          if (mounted) {
            setState(() {
              _busy = false;
              _status = 'Restore pack is not available yet — try again later.';
            });
          }
          return;
        }
      }
      setState(() => _status = 'Enhancing photo...');
      final Uint8List out = await widget.engine.processImage(
        sourceFile: widget.imageFile,
        enableFaceRestore: _faceRestore,
        enableColorize: _colorize,
        blendStrength: _strength,
      );
      if (mounted) {
        widget.onResultReady(out);
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'Error: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      decoration: const BoxDecoration(
        color: Color(0xFF16181D),
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Text(
            'AI Photo Restore & Colorize',
            style: TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          SwitchListTile(
            title: const Text('Face Restore (GFPGAN)', style: TextStyle(color: Colors.white)),
            subtitle: const Text('Sharpen blurry faces', style: TextStyle(color: Colors.white54, fontSize: 12)),
            value: _faceRestore,
            onChanged: _busy ? null : (bool v) => setState(() => _faceRestore = v),
          ),
          SwitchListTile(
            title: const Text('Colorize B&W Photo (DDColor)', style: TextStyle(color: Colors.white)),
            subtitle: const Text('Restore natural colors to old photos', style: TextStyle(color: Colors.white54, fontSize: 12)),
            value: _colorize,
            onChanged: _busy ? null : (bool v) => setState(() => _colorize = v),
          ),
          Row(
            children: <Widget>[
              const Text('Strength', style: TextStyle(color: Colors.white70)),
              Expanded(
                child: Slider(
                  value: _strength,
                  onChanged: _busy ? null : (double v) => setState(() => _strength = v),
                ),
              ),
              Text('${(_strength * 100).round()}%', style: const TextStyle(color: Colors.white)),
            ],
          ),
          if (_busy) ...<Widget>[
            LinearProgressIndicator(value: _downloadProgress > 0 && _downloadProgress < 1 ? _downloadProgress : null),
            const SizedBox(height: 6),
            Text(_status, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ],
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _busy ? null : _apply,
              child: const Text('Restore Photo'),
            ),
          ),
        ],
      ),
    );
  }
}
