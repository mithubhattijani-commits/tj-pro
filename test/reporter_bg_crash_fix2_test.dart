// Reporter BG crash fix #2 (2026-11-30, v1.33.0).
//
// The user's phone: BG Remove shows "Downloading the AI model —
// 100%…" forever, then the app CRASHES — even though the model
// is already downloaded, and the v1.31.0 fix did not help.
// Root causes, proven from code (see REPORTER-BG-CRASH-FIX2-REPORT.md):
//
//  * ensurePack had NO in-flight guard: first-run prep + a BG job
//    could download the same `<name>.part` at once, leaving
//    zero-filled holes in a RIGHT-SIZE file — and the size-only
//    check passed it to OrtSession.fromFile, which aborts the
//    process outright (no Dart exception, no CrashGuard report).
//  * ensurePack's download stream had NO stall timeout: a
//    half-open connection hung the job at its last percent.
//  * A right-size-but-corrupt model already on disk was trusted
//    forever (size-only check) — the crash repeated on every tap.
//  * The matte composite ran a per-pixel getPixel/setPixelRgba
//    loop over the full 2048 px photo (tens of seconds) — the
//    long "stuck at 100%" window after the model was already there.
//  * The manual chroma key (the model-free route for solid
//    backgrounds) decoded at FULL camera resolution on the UI
//    thread and keyed pixel-by-pixel there too.
//
// Tests pinned here:
//  * concurrent ensurePack calls join ONE download (no race).
//  * a stalled download stream fails fast with PackFailure.network.
//  * a right-size-but-corrupt BiRefNet file is rejected on disk
//    AND at download time (SHA-256), so it is re-downloaded.
//  * the bulk despill composite is byte-identical to the old
//    per-pixel loop, and fast at 2048 px.
//  * the chroma decode is capped at 2048 px and keyImageFile
//    keys a solid background out (off the UI thread).
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:tj_pro/services/logo_key_service.dart';
import 'package:tj_pro/services/model_pack_service.dart';
import 'package:tj_pro/services/onnx_image_service.dart';

/// The verified BiRefNet pins.
const int _kBirefSize = 114538221;

/// rnnoise cb.rnnn — the smallest pinned pack file (299,741 B).
const int _kCbSize = 299741;

List<int> _fixtureBytes(int length) =>
    List<int>.generate(length, (i) => (i * 31 + 7) % 256);

/// Zero bytes in 1 MB chunks, lazily — a 114 MB body without a
/// 114 MB allocation.
Stream<List<int>> _zeroChunks(int total) async* {
  var remaining = total;
  while (remaining > 0) {
    final n = remaining >= 1048576 ? 1048576 : remaining;
    yield Uint8List(n);
    remaining -= n;
  }
}

/// The OLD per-pixel composite loop (removed from
/// alphaMatteWithModelSync) — the reference the bulk form must
/// match byte for byte.
img.Image _oldDespillLoop(img.Image input, img.Image matteFull) {
  final img.Image out = img.Image(
    width: input.width,
    height: input.height,
    numChannels: 4,
  );
  for (int y = 0; y < input.height; y++) {
    for (int x = 0; x < input.width; x++) {
      final img.Pixel px = input.getPixel(x, y);
      final int r = px.r.toInt().clamp(0, 255);
      final int g = px.g.toInt().clamp(0, 255);
      int b = px.b.toInt().clamp(0, 255);
      final int a = matteFull.getPixel(x, y).r.toInt().clamp(0, 255);
      if (a < 255) {
        final int maxRg = r > g ? r : g;
        if (b > maxRg) {
          b = maxRg + ((b - maxRg) * (a / 255.0)).round();
        }
      }
      out.setPixelRgba(x, y, r, g, b, a);
    }
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp('tj_fix2_support_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => supportDir.path,
    );
  });

  tearDown(() async {
    ModelPackService.instance.httpClientOverride = null;
    ModelPackService.downloadStallTimeout = const Duration(seconds: 60);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  group('ensurePack in-flight guard (no .part race)', () {
    testWidgets('two concurrent calls download ONCE and both succeed',
        (tester) async {
      await tester.runAsync(() async {
        var sends = 0;
        ModelPackService.instance.httpClientOverride =
            MockClient.streaming((request, bodyStream) async {
          sends++;
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable([_fixtureBytes(_kCbSize)]),
            200,
            contentLength: _kCbSize,
          );
        });
        final results = await Future.wait([
          ModelPackService.instance.ensurePack('rnnoise_models'),
          ModelPackService.instance.ensurePack('rnnoise_models'),
        ]);
        expect(results, [true, true]);
        expect(sends, 1,
            reason: 'the second caller must join the first download, '
                'not open a second .part writer');
        expect(
          await ModelPackService.instance.isReady('rnnoise_models'),
          isTrue,
        );
      });
    });
  });

  group('download stall timeout', () {
    testWidgets('a stream that goes silent fails fast with network',
        (tester) async {
      await tester.runAsync(() async {
        ModelPackService.downloadStallTimeout =
            const Duration(milliseconds: 150);
        final controller = StreamController<List<int>>();
        controller.add(Uint8List.fromList(_fixtureBytes(1024)));
        // Never another chunk, never closed — the old code hung
        // here forever at the last reported percent.
        ModelPackService.instance.httpClientOverride =
            MockClient.streaming((request, bodyStream) async {
          return http.StreamedResponse(
            controller.stream,
            200,
            contentLength: _kCbSize,
          );
        });
        final stopwatch = Stopwatch()..start();
        final ok =
            await ModelPackService.instance.ensurePack('rnnoise_models');
        stopwatch.stop();
        expect(ok, isFalse);
        expect(
          ModelPackService.instance.lastFailure,
          PackFailure.network,
          reason: 'a stalled stream is a network failure, not a hang',
        );
        expect(stopwatch.elapsed.inSeconds, lessThan(10),
            reason: 'must fail on the stall budget, not the 15-min '
                'client timeout');
        final part = File(
          '${supportDir.path}/model_packs/rnnoise_models/cb.rnnn.part',
        );
        expect(await part.exists(), isFalse,
            reason: 'the partial file is always removed');
        await controller.close();
      });
    });
  });

  group('SHA-256 content check (BiRefNet — the crash vector)', () {
    testWidgets('a right-size-but-corrupt model on disk is rejected',
        (tester) async {
      await tester.runAsync(() async {
        final dir =
            Directory('${supportDir.path}/model_packs/birefnet_fp16');
        await dir.create(recursive: true);
        // Sparse file: exactly the pinned size, all zeros — the
        // exact shape a raced .part write leaves behind. Instant
        // to create, no 114 MB allocation.
        final file = File('${dir.path}/model_fp16.onnx');
        final raf = await file.open(mode: FileMode.write);
        await raf.truncate(_kBirefSize);
        await raf.close();
        expect(await file.length(), _kBirefSize);
        expect(
          await ModelPackService.instance.packFile(
            'birefnet_fp16',
            'model_fp16.onnx',
          ),
          isNull,
          reason: 'size matches but content does not — this file must '
              'never reach OrtSession.fromFile',
        );
        expect(
          await ModelPackService.instance.isReady('birefnet_fp16'),
          isFalse,
        );
      });
    });

    testWidgets('a right-size-but-corrupt download is rejected too',
        (tester) async {
      await tester.runAsync(() async {
        ModelPackService.instance.httpClientOverride =
            MockClient.streaming((request, bodyStream) async {
          return http.StreamedResponse(
            _zeroChunks(_kBirefSize),
            200,
            contentLength: _kBirefSize,
          );
        });
        final ok =
            await ModelPackService.instance.ensurePack('birefnet_fp16');
        expect(ok, isFalse);
        expect(
          ModelPackService.instance.lastFailure,
          PackFailure.incomplete,
          reason: 'the hash gate must catch a corrupt download '
              'before the rename',
        );
        final target = File(
          '${supportDir.path}/model_packs/birefnet_fp16/model_fp16.onnx',
        );
        expect(await target.exists(), isFalse,
            reason: 'a corrupt download must never become the target');
        final part = File('${target.path}.part');
        expect(await part.exists(), isFalse);
      });
    });
  });

  group('reporterDespillCutout (bulk composite)', () {
    test('byte-identical to the old per-pixel loop (3-channel input)',
        () {
      final input = img.Image(width: 37, height: 23, numChannels: 3);
      final matte = img.Image(width: 37, height: 23, numChannels: 3);
      for (int y = 0; y < 23; y++) {
        for (int x = 0; x < 37; x++) {
          // Blue-dominant pixels (the despill case) + varied alpha.
          input.setPixelRgb(x, y, (x * 7) % 256, (y * 11) % 256,
              200 + ((x + y) % 55));
          final a = (x * 13 + y * 29) % 256;
          matte.setPixelRgb(x, y, a, a, a);
        }
      }
      final bulk = OnnxImageService.reporterDespillCutout(input, matte);
      final old = _oldDespillLoop(input, matte);
      expect(bulk.getBytes(), old.getBytes());
    });

    test('byte-identical to the old per-pixel loop (4-channel input)',
        () {
      final input = img.Image(width: 41, height: 19, numChannels: 4);
      final matte = img.Image(width: 41, height: 19, numChannels: 3);
      for (int y = 0; y < 19; y++) {
        for (int x = 0; x < 41; x++) {
          input.setPixelRgba(x, y, (x * 5) % 256, (y * 17) % 256,
              255 - ((x + y) % 200), 255);
          final a = (x * 31 + y * 7) % 256;
          matte.setPixelRgb(x, y, a, a, a);
        }
      }
      final bulk = OnnxImageService.reporterDespillCutout(input, matte);
      final old = _oldDespillLoop(input, matte);
      expect(bulk.getBytes(), old.getBytes());
    });

    testWidgets('fast at 2048 px (the old loop took tens of seconds)',
        (tester) async {
      await tester.runAsync(() async {
        final input = img.Image(width: 2048, height: 1536, numChannels: 3);
        img.fill(input, color: img.ColorRgb8(30, 60, 220));
        final matte = img.Image(width: 2048, height: 1536, numChannels: 3);
        img.fill(matte, color: img.ColorRgb8(128, 128, 128));
        final stopwatch = Stopwatch()..start();
        final out = OnnxImageService.reporterDespillCutout(input, matte);
        stopwatch.stop();
        expect(out.width, 2048);
        expect(out.height, 1536);
        // The blue-dominant pixel at half alpha is despilled
        // toward max(r, g): 220 -> 60 + (220 - 60) * 128/255 = 140.
        final px = out.getPixel(0, 0);
        expect(px.r.toInt(), 30);
        expect(px.g.toInt(), 60);
        expect(px.b.toInt(), 140);
        expect(px.a.toInt(), 128);
        expect(stopwatch.elapsed.inSeconds, lessThan(5),
            reason: 'the bulk form must finish in well under the '
                'old loop\'s tens of seconds');
      });
    });
  });

  group('manual chroma key (model-free route)', () {
    testWidgets('decodeImageFile caps a 3000x2000 photo at 2048 px',
        (tester) async {
      await tester.runAsync(() async {
        final big = img.Image(width: 3000, height: 2000);
        img.fill(big, color: img.ColorRgb8(0, 177, 64));
        final file = File('${supportDir.path}/big_green.png');
        await file.writeAsBytes(img.encodePng(big));
        final decoded = await LogoKeyService.decodeImageFile(file);
        expect(decoded, isNotNull);
        expect(decoded!.width, 2048);
        expect(decoded.height, lessThanOrEqualTo(2048));
        expect(decoded.height, greaterThanOrEqualTo(1300));
      });
    });

    testWidgets('decodeImageFile does NOT upscale a small logo (64x64)',
        (tester) async {
      await tester.runAsync(() async {
        // Regression: the codec upscales small images to the
        // target box — a 64 px logo came back 2048 px, which
        // broke the v1270 chroma test's pixel math.
        final small = img.Image(width: 64, height: 64);
        img.fill(small, color: img.ColorRgb8(0, 200, 83));
        final file = File('${supportDir.path}/small_logo.png');
        await file.writeAsBytes(img.encodePng(small));
        final decoded = await LogoKeyService.decodeImageFile(file);
        expect(decoded, isNotNull);
        expect(decoded!.width, 64);
        expect(decoded.height, 64);
      });
    });

    testWidgets('decodeImageFile caps a large JPEG via its header',
        (tester) async {
      await tester.runAsync(() async {
        final big = img.Image(width: 3000, height: 2000);
        img.fill(big, color: img.ColorRgb8(0, 177, 64));
        final file = File('${supportDir.path}/big_green.jpg');
        await file.writeAsBytes(img.encodeJpg(big, quality: 90));
        final decoded = await LogoKeyService.decodeImageFile(file);
        expect(decoded, isNotNull);
        expect(decoded!.width, 2048);
        expect(decoded.height, lessThanOrEqualTo(2048));
      });
    });

    testWidgets('keyImageFile keys a solid background out (off UI thread)',
        (tester) async {
      await tester.runAsync(() async {
        final photo = img.Image(width: 3000, height: 2000);
        img.fill(photo, color: img.ColorRgb8(0, 177, 64));
        // A red subject in the middle — must survive the key.
        img.fillRect(photo,
            x1: 1200, y1: 800, x2: 1800, y2: 1200,
            color: img.ColorRgb8(200, 30, 30));
        final src = File('${supportDir.path}/reporter_green.png');
        await src.writeAsBytes(img.encodePng(photo));
        final out = File('${supportDir.path}/reporter_keyed.png');
        final ok = await LogoKeyService.keyImageFile(
          source: src,
          keyArgb: 0xFF00B140,
          tolerance: 0.2,
          out: out,
        );
        expect(ok, isTrue);
        expect(await out.exists(), isTrue);
        final keyed = img.decodeImage(await out.readAsBytes());
        expect(keyed, isNotNull);
        expect(keyed!.width, lessThanOrEqualTo(2048));
        // Corner = keyed-out green (transparent); centre = red
        // subject, fully opaque.
        expect(keyed.getPixel(0, 0).a.toInt(), 0);
        final centre =
            keyed.getPixel(keyed.width ~/ 2, keyed.height ~/ 2);
        expect(centre.a.toInt(), 255);
        expect(centre.r.toInt(), greaterThan(150));
      });
    });
  });
}
