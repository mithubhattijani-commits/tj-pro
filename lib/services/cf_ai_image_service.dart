// File: lib/services/cf_ai_image_service.dart
//
// CHECKED v1.31.0 (2026-11-29) — ChatGPT-written, verified + fixed by Apk's checker.
// Verdict: FIXED (major — wrong Worker URL + missing timeout).
// - FIXED — WRONG URL: the original posted to
//   'https://nigraantv.workers.dev', which is not a real Workers
//   address (workers.dev URLs are <worker>.<account-subdomain>
//   .workers.dev). The existing website worker `nigraantv` serves
//   nigraantv.xyz and is assets-only (no fetch handler), so the AI
//   route cannot live there. This client now posts to the NEW
//   separate worker (same pattern as the existing TTS proxy
//   nigraan-tv-tts-proxy.mithubhattijani.workers.dev):
//   https://nigraan-tv-ai-image.mithubhattijani.workers.dev
//   Deploy worker.js there FIRST (Build 2/3), then verify live.
// - FIXED — no timeout: the original POST could hang forever on a
//   dead network. Both calls now time out after 120 s (FLUX/SD
//   generation takes 10-60 s) and map TimeoutException to a clear
//   StateError. Added dispose() to close the http client.
// - Contract with worker.js verified: {mode, prompt, imageBase64}
//   in, raw image bytes out (JPEG for generate, PNG for edit),
//   429 = daily limit, X-Quota-Remaining header (the http package
//   lowercases header names, so 'x-quota-remaining' is correct).
// - 512 px max-edge resize before upload is correct (saves mobile
//   bandwidth and Worker RAM). No API key anywhere — correct.
// - Not yet wired into any editor — Build 3 wiring.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

class CfAiQuotaException implements Exception {
  final String message;
  const CfAiQuotaException(this.message);
  @override
  String toString() => message;
}

class CfAiImageService {
  /// AI image Worker endpoint (zero API keys in APK).
  /// NEW separate worker — deploy worker.js there first, then verify.
  /// (The `nigraantv` website worker is assets-only and cannot host
  /// this route; the old 'https://nigraantv.workers.dev' URL in the
  /// first draft was not a real Workers address.)
  static const String _workerUrl =
      'https://nigraan-tv-ai-image.mithubhattijani.workers.dev';

  /// FLUX/SD generation takes 10-60 s; 120 s is a safe ceiling.
  static const Duration _requestTimeout = Duration(seconds: 120);

  final http.Client _client;
  int? remainingToday;

  CfAiImageService({http.Client? client}) : _client = client ?? http.Client();

  void dispose() => _client.close();

  /// Generates a sticker/layer image from [prompt] using Flux-1-Schnell.
  Future<Uint8List> generateTextToImage(String prompt) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse(_workerUrl),
            headers: const <String, String>{
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'mode': 'generate',
              'prompt': prompt.trim(),
            }),
          )
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw StateError('AI image generation timed out — try again.');
    }

    return _handleResponse(res);
  }

  /// Edits [sourceImage] using natural language [editPrompt] (e.g. "make the sky sunset").
  Future<Uint8List> editImageWithPrompt({
    required File sourceImage,
    required String editPrompt,
  }) async {
    final Uint8List raw = await sourceImage.readAsBytes();
    img.Image? decoded = img.decodeImage(raw);
    if (decoded == null) {
      throw StateError('Could not decode image for prompt editing.');
    }

    // Resize to 512px max edge before upload to save mobile bandwidth & Worker RAM
    if (decoded.width > 512 || decoded.height > 512) {
      decoded = img.copyResize(
        decoded,
        width: decoded.width >= decoded.height ? 512 : null,
        height: decoded.height > decoded.width ? 512 : null,
      );
    }

    final String b64 = base64Encode(img.encodeJpg(decoded, quality: 88));

    final http.Response res;
    try {
      res = await _client
          .post(
            Uri.parse(_workerUrl),
            headers: const <String, String>{
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'mode': 'edit',
              'prompt': editPrompt.trim(),
              'imageBase64': b64,
            }),
          )
          .timeout(_requestTimeout);
    } on TimeoutException {
      throw StateError('AI image editing timed out — try again.');
    }

    return _handleResponse(res);
  }

  Uint8List _handleResponse(http.Response res) {
    final String? remHeader = res.headers['x-quota-remaining'];
    if (remHeader != null) {
      remainingToday = int.tryParse(remHeader);
    }

    if (res.statusCode == 429) {
      throw const CfAiQuotaException(
        'Daily free limit (57 AI images/day) reached. Try again tomorrow after 00:00 UTC.',
      );
    }

    if (res.statusCode != 200) {
      String detail = 'Server error (${res.statusCode})';
      try {
        final Map<String, dynamic> err =
            jsonDecode(res.body) as Map<String, dynamic>;
        if (err['message'] != null) detail = err['message'].toString();
      } catch (_) {}
      throw StateError(detail);
    }

    return res.bodyBytes;
  }
}
