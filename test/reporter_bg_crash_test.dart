// Reporter BG remover crash (audit 2026-11-29, top priority).
//
// Root cause, proven from code: the BG job processed the picked
// photo at FULL camera resolution — a 12 MP photo means ~48 MB per
// RGBA buffer, and the chain held six to eight of them at once
// (decode + matte upscale + two full-res composites + PNG encode)
// plus the 109 MB BiRefNet model in native memory. Android's
// low-memory killer killed the process mid-run: the app just
// closed, with no exception and nothing for CrashGuard (Dart-side)
// to catch. A second, latent vector: ModelPackService.packFile
// returned any existing file without verification, so a truncated
// model could reach OrtSession.fromFile and abort natively.
//
// Fixes pinned here:
//  * reporterDownscaleForMatte caps the working photo at 2048 px
//    long edge (the reporter is a small corner element — 2048 px
//    is far beyond what the frame shows).
//  * the isolate job uses alphaMatteWithModelSync's cutout directly
//    (the old second full-res composite was byte-identical work).
//  * packFile verifies exact size and returns null for a damaged
//    file instead of handing it to native code.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:tj_pro/news/widgets/reporter_overlay.dart';
import 'package:tj_pro/services/model_pack_service.dart';

img.Image _solid(int w, int h, int r, int g, int b) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('reporterDownscaleForMatte (crash fix)', () {
    test('caps a 4000x3000 photo at 2048 long edge, keeps aspect', () {
      final out = reporterDownscaleForMatte(_solid(4000, 3000, 10, 20, 30));
      expect(out.width, 2048);
      expect(out.height, 1536);
    });

    test('caps a portrait photo on its long edge', () {
      final out = reporterDownscaleForMatte(_solid(2000, 4000, 10, 20, 30));
      expect(out.width, 1024);
      expect(out.height, 2048);
    });

    test('leaves a small photo untouched (same instance)', () {
      final photo = _solid(800, 600, 10, 20, 30);
      expect(identical(reporterDownscaleForMatte(photo), photo), isTrue);
    });

    test('a photo exactly at the cap is untouched', () {
      final photo = _solid(2048, 1024, 10, 20, 30);
      expect(identical(reporterDownscaleForMatte(photo), photo), isTrue);
    });
  });

  group('reporterBgIsolateJob fail-soft at full camera size', () {
    test('big photo + unusable model returns null (no blow-up)', () {
      final photo = _solid(4000, 3000, 120, 120, 120);
      final bytes = img.encodePng(photo);
      final out = reporterBgIsolateJob(
        <dynamic>[bytes, '/nonexistent/model_fp16.onnx', 'remove', -1, null],
      );
      expect(out, isNull);
    });
  });

  group('reporterPreparePhotoBytes (move-path gap fix, 2026-11-29)', () {
    test('caps a 4000x3000 camera photo at 2048 long edge', () {
      final bytes = img.encodeJpg(_solid(4000, 3000, 10, 20, 30));
      final prepared = reporterPreparePhotoBytes(bytes, sourceExt: '.jpg');
      expect(prepared, isNotNull);
      final out = img.decodeImage(prepared!);
      expect(out, isNotNull);
      expect(out!.width, 2048);
      expect(out.height, 1536);
    });

    test('leaves a small photo at its own size', () {
      final bytes = img.encodeJpg(_solid(800, 600, 10, 20, 30));
      final prepared = reporterPreparePhotoBytes(bytes, sourceExt: '.jpg');
      final out = img.decodeImage(prepared!);
      expect(out!.width, 800);
      expect(out.height, 600);
    });

    test('a PNG source stays a PNG (transparency survives)', () {
      final bytes = img.encodePng(_solid(400, 300, 10, 20, 30));
      final prepared = reporterPreparePhotoBytes(bytes, sourceExt: '.png');
      expect(prepared, isNotNull);
      // PNG magic: 0x89 'P' 'N' 'G'.
      expect(prepared!.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
    });

    test('a JPG source stays a JPG', () {
      final bytes = img.encodeJpg(_solid(400, 300, 10, 20, 30));
      final prepared = reporterPreparePhotoBytes(bytes, sourceExt: '.jpg');
      expect(prepared, isNotNull);
      // JPEG magic: 0xFF 0xD8.
      expect(prepared!.sublist(0, 2), <int>[0xFF, 0xD8]);
    });

    test('undecodable bytes return null (caller falls back to copy)', () {
      expect(
        reporterPreparePhotoBytes(
          Uint8List.fromList(<int>[1, 2, 3, 4]),
          sourceExt: '.jpg',
        ),
        isNull,
      );
    });
  });

  group('packFile verifies the model before native code sees it', () {
    late Directory tmp;

    setUpAll(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return tmp.path;
          }
          return null;
        },
      );
    });

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('packfile_test_');
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    tearDownAll(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
    });

    test('a truncated model file is rejected (null)', () async {
      // rnnoise cb.rnnn is the smallest pinned pack file (299741 B).
      final dir = Directory('${tmp.path}/model_packs/rnnoise_models');
      await dir.create(recursive: true);
      await File('${dir.path}/cb.rnnn').writeAsBytes(List.filled(1000, 0));
      final file = await ModelPackService.instance.packFile(
        'rnnoise_models',
        'cb.rnnn',
      );
      expect(file, isNull);
    });

    test('an exact-size model file is returned', () async {
      final dir = Directory('${tmp.path}/model_packs/rnnoise_models');
      await dir.create(recursive: true);
      await File('${dir.path}/cb.rnnn')
          .writeAsBytes(List.filled(299741, 0));
      final file = await ModelPackService.instance.packFile(
        'rnnoise_models',
        'cb.rnnn',
      );
      expect(file, isNotNull);
      expect(file!.path.endsWith('cb.rnnn'), isTrue);
    });

    test('a missing file is null', () async {
      final file = await ModelPackService.instance.packFile(
        'rnnoise_models',
        'cb.rnnn',
      );
      expect(file, isNull);
    });
  });
}
