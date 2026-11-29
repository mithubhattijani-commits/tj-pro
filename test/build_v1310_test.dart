/// v1.31.0 glue tests — CF AI image client + offline TTS service.
///
/// The live Worker round trip is covered separately (see
/// BUILD-3-v1.31.0-REPORT.md); these tests pin the CLIENT contract
/// with an injected MockClient so no quota is spent: generate/edit
/// request shape, quota-header tracking, the 429 daily-limit error,
/// and server-error surfacing. OfflineTtsService is only pinned
/// where it needs no platform channel (voice list, isInstalled);
/// synthesizeToWav needs the real flutter_tts engine on a phone.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:tj_pro/services/cf_ai_image_service.dart';
import 'package:tj_pro/services/offline_tts_service.dart';

void main() {
  // OfflineTtsService constructs a FlutterTts (a MethodChannel) at
  // construction time, so the binding must exist even in unit tests.
  TestWidgetsFlutterBinding.ensureInitialized();
  group('CfAiImageService', () {
    const workerUrl =
        'https://nigraan-tv-ai-image.mithubhattijani.workers.dev';

    test('generate posts mode=generate to the live worker URL and tracks quota',
        () async {
      String? seenUrl;
      Map<String, dynamic>? seenBody;
      final client = MockClient((http.Request request) async {
        seenUrl = request.url.toString();
        seenBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response.bytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
          200,
          headers: {'x-quota-remaining': '56'},
        );
      });
      final service = CfAiImageService(client: client);
      final bytes = await service.generateTextToImage('a yellow butterfly');
      expect(bytes, [0xFF, 0xD8, 0xFF, 0xE0]);
      expect(seenUrl, workerUrl);
      expect(seenBody, {'mode': 'generate', 'prompt': 'a yellow butterfly'});
      expect(service.remainingToday, 56);
      service.dispose();
    });

    test('edit posts mode=edit with a base64 image and returns PNG bytes',
        () async {
      Map<String, dynamic>? seenBody;
      final client = MockClient((http.Request request) async {
        seenBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response.bytes(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
          200,
          headers: {'x-quota-remaining': '55'},
        );
      });
      // 1x1 red JPEG as the source photo.
      final dir = await Directory.systemTemp.createTemp('v1310_');
      final source = File('${dir.path}/src.jpg');
      await source.writeAsBytes(
        base64Decode(
          '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////////////2wBDAf//////////////////////////////////////////////////////////////////////////////////////wAARCAABAAEDASIAAhEBAxEB/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/xAAUAQEAAAAAAAAAAAAAAAAAAAAA/8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAwDAQACEQMRAD8AvwH/2Q==',
        ),
      );
      final service = CfAiImageService(client: client);
      final bytes = await service.editImageWithPrompt(
        sourceImage: source,
        editPrompt: 'make the sky sunset',
      );
      expect(bytes, [0x89, 0x50, 0x4E, 0x47]);
      expect(seenBody?['mode'], 'edit');
      expect(seenBody?['prompt'], 'make the sky sunset');
      expect(seenBody?['imageBase64'], isA<String>());
      expect((seenBody?['imageBase64'] as String).isNotEmpty, isTrue);
      expect(service.remainingToday, 55);
      service.dispose();
      await dir.delete(recursive: true);
    });

    test('429 throws CfAiQuotaException with the daily-limit message',
        () async {
      final client = MockClient((_) async => http.Response(
            jsonEncode({
              'error': 'DAILY_LIMIT_REACHED',
              'message': 'Daily free AI image limit (57/day) reached.',
            }),
            429,
          ));
      final service = CfAiImageService(client: client);
      await expectLater(
        service.generateTextToImage('a cat'),
        throwsA(
          predicate(
            (e) => e is CfAiQuotaException && e.message.contains('57'),
          ),
        ),
      );
      service.dispose();
    });

    test('server error surfaces the worker message as StateError', () async {
      final client = MockClient((_) async => http.Response(
            jsonEncode({
              'error': 'AI_GENERATION_FAILED',
              'message': 'AiError: boom',
            }),
            500,
          ));
      final service = CfAiImageService(client: client);
      await expectLater(
        service.generateTextToImage('a cat'),
        throwsA(
          predicate((e) => e is StateError && e.message.contains('AiError: boom')),
        ),
      );
      service.dispose();
    });

    test('undecodable source image fails before any request', () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response.bytes(Uint8List(0), 200);
      });
      final dir = await Directory.systemTemp.createTemp('v1310_');
      final source = File('${dir.path}/bad.jpg');
      await source.writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));
      final service = CfAiImageService(client: client);
      await expectLater(
        service.editImageWithPrompt(
          sourceImage: source,
          editPrompt: 'make it sunset',
        ),
        throwsStateError,
      );
      expect(calls, 0);
      service.dispose();
      await dir.delete(recursive: true);
    });
  });

  group('OfflineTtsService (decided v1.31.0: device flutter_tts)', () {
    test('lists one Device Voice (English) and needs no download', () async {
      expect(OfflineTtsService.englishVoices, hasLength(1));
      expect(OfflineTtsService.englishVoices.first.name, 'Device Voice');
      expect(OfflineTtsService.englishVoices.first.speakerId, 0);
      final service = OfflineTtsService();
      expect(await service.isInstalled(), isTrue);
      service.dispose();
    });

    test('empty text fails fast without touching the engine', () async {
      final service = OfflineTtsService();
      await expectLater(
        service.synthesizeToWav(text: '   ', outputWavPath: '/tmp/x.wav'),
        throwsArgumentError,
      );
      service.dispose();
    });
  });
}
