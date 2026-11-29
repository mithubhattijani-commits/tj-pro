// Download-once guarantee (user requirement, 2026-11-29 ~14:18 PKT):
// engines/models download ONLY ONCE per device — an app update must
// never re-download them (app ~250 MB + models ~700 MB ≈ 1 GB).
//
// Pinned here:
//  * Packs live in persistent app storage
//    (<app support>/model_packs), never the cache dir — so an app
//    update (which keeps internal files) and a cache clear can
//    never wipe them.
//  * [ModelPackService.ensurePack] short-circuits on [isReady]
//    (exact-size disk check): an installed pack makes ZERO
//    network requests.
//  * After an update, only a MISSING pack (or one whose own
//    `vaultVersion` bumped) downloads — every other pack is
//    kept/adopted untouched (VaultPlanner: keep/adopt touch
//    nothing, refresh is per-pack only).
//  * The Engines screen's "Download all missing" skips
//    downloaded packs (its status filter) AND [ensurePack]
//    short-circuits anyway, so a stale status can never cause a
//    re-download.
//
// The mock-client + path_provider-mock setup follows the v1.24.0
// G4 precedent (build_v1240_g4_rnnoise_test.dart): real async IO
// runs under tester.runAsync.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tj_pro/services/engine_vault.dart';
import 'package:tj_pro/services/model_pack_service.dart';

/// The real rnnoise cb.rnnn size — the verified pin (G4).
const int _kCbSize = 299741;

/// Real esrgan file size (registry pin).
const int _kEsrganSize = 4866417;

List<int> _fixtureBytes(int length) =>
    List<int>.generate(length, (i) => (i * 31 + 7) % 256);

/// Serves the exact registered byte count for whatever pack file
/// the URL names, and records every requested URL. A request for
/// a file with no registered size fails loudly instead of
/// silently serving wrong bytes.
MockClient _servingClient(List<String> requestedUrls) {
  return MockClient.streaming((request, bodyStream) async {
    requestedUrls.add(request.url.toString());
    final fileName = request.url.pathSegments.isEmpty
        ? ''
        : request.url.pathSegments.last;
    var size = -1;
    for (final pack in ModelPackService.packs) {
      for (final f in pack.files) {
        if (f.name == fileName) size = f.expectedBytes;
      }
    }
    expect(size, greaterThan(0),
        reason: 'mock asked for an unregistered file: $fileName');
    final body = _fixtureBytes(size);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable(<List<int>>[body]),
      200,
      contentLength: size,
    );
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  late List<String> pathProviderMethods;

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp('tj_once_support_');
    pathProviderMethods = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        pathProviderMethods.add(call.method);
        return supportDir.path;
      },
    );
  });

  tearDown(() async {
    ModelPackService.instance.httpClientOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  testWidgets('packs live in persistent app storage, never the cache',
      (tester) async {
    await tester.runAsync(() async {
      final root = await ModelPackService.instance.packsRoot();
      expect(root.path, '${supportDir.path}/model_packs');
      expect(pathProviderMethods,
          contains('getApplicationSupportDirectory'));
      expect(pathProviderMethods, isNot(contains('getTemporaryDirectory')));
      expect(pathProviderMethods,
          isNot(contains('getApplicationCacheDirectory')));
    });
  });

  testWidgets('an already-installed pack makes ZERO network requests',
      (tester) async {
    await tester.runAsync(() async {
      // Seed rnnoise exactly as a previous install left it.
      final dir = Directory(
        '${supportDir.path}/model_packs/rnnoise_models',
      );
      await dir.create(recursive: true);
      await File('${dir.path}/cb.rnnn')
          .writeAsBytes(_fixtureBytes(_kCbSize), flush: true);
      expect(
        await ModelPackService.instance.isReady('rnnoise_models'),
        isTrue,
      );

      var requests = 0;
      ModelPackService.instance.httpClientOverride =
          MockClient.streaming((request, bodyStream) async {
        requests++;
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          200,
          contentLength: 0,
        );
      });

      final ok =
          await ModelPackService.instance.ensurePack('rnnoise_models');
      expect(ok, isTrue);
      expect(requests, 0,
          reason: 'an installed pack must not be re-downloaded');
    });
  });

  testWidgets(
      'after an update only the missing pack downloads — the ready '
      'one is never touched', (tester) async {
    await tester.runAsync(() async {
      // esrgan: already on the phone from the previous install.
      final esrganDir = Directory(
        '${supportDir.path}/model_packs/esrgan',
      );
      await esrganDir.create(recursive: true);
      await File('${esrganDir.path}/realesr-general-x4v3.onnx')
          .writeAsBytes(_fixtureBytes(_kEsrganSize), flush: true);
      expect(await ModelPackService.instance.isReady('esrgan'), isTrue);
      // rnnoise: missing (fresh pack added by the update).
      expect(
        await ModelPackService.instance.isReady('rnnoise_models'),
        isFalse,
      );

      final requestedUrls = <String>[];
      ModelPackService.instance.httpClientOverride =
          _servingClient(requestedUrls);

      final okMissing = await ModelPackService.instance
          .ensurePack('rnnoise_models');
      expect(okMissing, isTrue);
      expect(
        await ModelPackService.instance.isReady('rnnoise_models'),
        isTrue,
      );
      final okReady =
          await ModelPackService.instance.ensurePack('esrgan');
      expect(okReady, isTrue);

      // Exactly one download, for the missing pack only.
      expect(requestedUrls, hasLength(1));
      expect(requestedUrls.single, contains('cb.rnnn'));
      expect(requestedUrls.single, isNot(contains('realesr')));
    });
  });

  group('VaultPlanner (pure decision core)', () {
    const packA = VaultPackDef(
      id: 'pack_a',
      version: 1,
      files: <VaultFileDef>[VaultFileDef(name: 'a.bin', sizeBytes: 100)],
    );
    const packB = VaultPackDef(
      id: 'pack_b',
      version: 1,
      files: <VaultFileDef>[VaultFileDef(name: 'b.bin', sizeBytes: 200)],
    );

    test('update with a complete pack keeps it, downloads only the new one',
        () {
      final actions = VaultPlanner.plan(
        catalogue: const <VaultPackDef>[packA, packB],
        manifest: VaultManifest(packs: <String, VaultInstalledPack>{
          'pack_a': VaultInstalledPack(
            id: 'pack_a',
            version: 1,
            fileSizes: const <String, int>{'a.bin': 100},
          ),
        }),
        diskFiles: const <String, Map<String, int>>{
          'pack_a': <String, int>{'a.bin': 100},
          'pack_b': <String, int>{},
        },
      );
      final byId = <String, VaultAction>{
        for (final a in actions) a.packId: a,
      };
      expect(byId['pack_a']!.type, VaultActionType.keep,
          reason: 'a complete pack survives the update untouched');
      expect(byId['pack_b']!.type, VaultActionType.download,
          reason: 'only the new pack downloads');
    });

    test('a vaultVersion bump refreshes ONLY that pack', () {
      const packA2 = VaultPackDef(
        id: 'pack_a',
        version: 2,
        files: <VaultFileDef>[VaultFileDef(name: 'a.bin', sizeBytes: 100)],
      );
      final actions = VaultPlanner.plan(
        catalogue: const <VaultPackDef>[packA2, packB],
        manifest: VaultManifest(packs: <String, VaultInstalledPack>{
          'pack_a': VaultInstalledPack(
            id: 'pack_a',
            version: 1,
            fileSizes: const <String, int>{'a.bin': 100},
          ),
          'pack_b': VaultInstalledPack(
            id: 'pack_b',
            version: 1,
            fileSizes: const <String, int>{'b.bin': 200},
          ),
        }),
        diskFiles: const <String, Map<String, int>>{
          'pack_a': <String, int>{'a.bin': 100},
          'pack_b': <String, int>{'b.bin': 200},
        },
      );
      final byId = <String, VaultAction>{
        for (final a in actions) a.packId: a,
      };
      expect(byId['pack_a']!.type, VaultActionType.refresh,
          reason: 'only the bumped pack refreshes');
      expect(byId['pack_b']!.type, VaultActionType.keep,
          reason: 'the unchanged pack is not touched');
    });

    test('no manifest record + complete files on disk adopts, never downloads',
        () {
      final actions = VaultPlanner.plan(
        catalogue: const <VaultPackDef>[packA],
        manifest: VaultManifest.empty(),
        diskFiles: const <String, Map<String, int>>{
          'pack_a': <String, int>{'a.bin': 100},
        },
      );
      expect(actions, hasLength(1));
      expect(actions.single.type, VaultActionType.adopt,
          reason: 'existing users keep their packs on first vault launch');
    });
  });
}
