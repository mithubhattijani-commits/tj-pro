// File: lib/services/offline_tts_service.dart
//
// DECIDED v1.31.0 (2026-11-29) — REPLACES the Kokoro-82M version.
// See TTS-DECISION.md in this staged folder for the full record.
//
// Decision: offline English voiceover = the DEVICE system voice via
// flutter_tts (already a dependency, already used as the fallback in
// gemini_voice_service.dart and tts_studio_service.dart). NO new
// dependency, NO model download, NO licence risk.
//
// Why not Kokoro: weights are Apache-2.0 (safe), but sherpa-onnx's
// Kokoro path phonemizes through espeak-ng (GPL-3.0) — the Kokoro
// model card itself lists "GPLv3 dependency in espeak-ng". Shipping
// it in this commercial app would pull GPL code into use.
// Why not Piper: the original rhasspy/piper code is MIT (archived
// Oct 2025, confirmed via the GitHub API), but the Piper binary
// embeds the same GPL espeak-ng, and the maintained fork
// (OHF-Voice/piper1-gpl) is GPL-3.0. The only clean Flutter route
// (dart_piper_tts, MIT, neural G2P) is a young playback-only
// package with no WAV export — a fork, not a drop-in.
// Why not Kokoro-on-onnxruntime with a non-GPL G2P: feasible in
// principle (Leokani G2P: MIT code / CC BY 4.0 data), but it means
// porting a whole G2P front end to Dart plus hand-rolling Kokoro
// inference — a multi-day job, not a staged file.
//
// What this loses vs Kokoro: voice quality/consistency. The system
// voice sounds robotic next to a neural voice, and the exact voice
// varies by phone (whatever en-US voice the device has installed).
// Acceptable because this is only the OFFLINE BACKUP: online, the
// app still uses Gemini TTS (high quality, Urdu + English). Urdu
// stays on Gemini TTS — untouched by this file.
//
// Interface kept from the Kokoro version so Build 3 wires it in
// unchanged: synthesizeToWav({text, outputWavPath, speakerId,
// speed}) -> WAV file ready for the editor audio track. Differences:
// - No constructor argument (no ModelPackService — nothing to
//   download). Construct with OfflineTtsService().
// - No downloadPack() (nothing to download). isInstalled() is
//   always true; a missing en-US voice on the device surfaces as a
//   StateError from synthesizeToWav instead.
// - speakerId picks among the device's installed en-US voices
//   (index into getVoices, wrapped); it is NOT a Kokoro voice.
// - speed maps onto the system rate the same way the existing
//   fallbacks do (0.9 at 1.0x).
// - Not yet wired into News Studio / video editor — Build 3 wiring.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'wav_utils.dart';

class TtsVoiceOption {
  final int speakerId;
  final String name;
  final String style;

  const TtsVoiceOption({
    required this.speakerId,
    required this.name,
    required this.style,
  });
}

class OfflineTtsService {
  /// The device voice is the only offline English voice now: no
  /// model pack, no download, no licence exposure. speakerId
  /// selects among the phone's installed en-US voices when there
  /// is more than one; 0 is the system default.
  static const List<TtsVoiceOption> englishVoices = <TtsVoiceOption>[
    TtsVoiceOption(
      speakerId: 0,
      name: 'Device Voice',
      style: 'System English (en-US)',
    ),
  ];

  /// Same chunk ceiling as the existing device-voice fallbacks
  /// (GeminiVoiceService.chunkText): system TTS engines cap a
  /// single utterance, so long scripts are split on sentence
  /// boundaries and joined back into one WAV.
  static const int maxChunkChars = 2000;

  final FlutterTts _tts = FlutterTts();

  OfflineTtsService();

  /// Always true: there is no model pack to download. (A phone
  /// with no en-US voice data installed fails later, in
  /// synthesizeToWav, with a clear StateError.)
  Future<bool> isInstalled() async => true;

  /// Splits [text] on sentence boundaries only (`. ! ?` and
  /// newlines) so no sentence is ever cut mid-way. A single
  /// over-long sentence is hard-split. Same rule as
  /// GeminiVoiceService.chunkText, self-contained here so this
  /// service has no dependency on the Gemini service.
  static List<String> _chunkText(String text, {int maxChars = maxChunkChars}) {
    final sentences = <String>[];
    final buffer = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      buffer.write(ch);
      if ('.!?\n'.contains(ch)) {
        final sentence = buffer.toString().trim();
        if (sentence.isNotEmpty) sentences.add(sentence);
        buffer.clear();
      }
    }
    final tail = buffer.toString().trim();
    if (tail.isNotEmpty) sentences.add(tail);

    final chunks = <String>[];
    final current = StringBuffer();
    for (final sentence in sentences) {
      if (sentence.length > maxChars) {
        if (current.isNotEmpty) {
          chunks.add(current.toString().trim());
          current.clear();
        }
        for (var i = 0; i < sentence.length; i += maxChars) {
          final end =
              (i + maxChars < sentence.length) ? i + maxChars : sentence.length;
          chunks.add(sentence.substring(i, end));
        }
        continue;
      }
      if (current.isEmpty) {
        current.write(sentence);
      } else if (current.length + 1 + sentence.length <= maxChars) {
        current.write(' $sentence');
      } else {
        chunks.add(current.toString().trim());
        current.clear();
        current.write(sentence);
      }
    }
    if (current.isNotEmpty) chunks.add(current.toString().trim());
    return chunks.where((c) => c.isNotEmpty).toList();
  }

  /// Picks the [speakerId]-th installed en-US system voice, if the
  /// phone reports any. Never throws: on any failure the caller
  /// keeps the plain setLanguage('en-US') default voice.
  Future<void> _selectVoice(int speakerId) async {
    try {
      await _tts.setLanguage('en-US');
      final voices = await _tts.getVoices;
      final enVoices = <Map<String, String>>[];
      for (final v in voices) {
        if (v is! Map) continue;
        final locale = v['locale']?.toString() ?? '';
        final name = v['name']?.toString() ?? '';
        if (locale.toLowerCase().startsWith('en') && name.isNotEmpty) {
          enVoices.add({'name': name, 'locale': locale});
        }
      }
      if (enVoices.isEmpty) return;
      // Prefer en-US first, then en-GB, then any other en-*.
      enVoices.sort((a, b) {
        int rank(String locale) {
          final l = locale.toLowerCase();
          if (l.startsWith('en-us')) return 0;
          if (l.startsWith('en-gb')) return 1;
          return 2;
        }

        return rank(a['locale']!).compareTo(rank(b['locale']!));
      });
      final picked = enVoices[speakerId % enVoices.length];
      await _tts.setVoice(picked);
    } catch (_) {
      // Default en-US voice stays in effect.
    }
  }

  /// Synthesizes [text] offline with the device system voice to a
  /// WAV file at [outputWavPath], ready to drop directly onto the
  /// Video Editor or News Studio audio track. English only — Urdu
  /// stays on Gemini TTS (online, Worker proxy). Throws
  /// [StateError] when the device voice cannot produce audio
  /// (e.g. no en-US voice data installed on the phone).
  Future<File> synthesizeToWav({
    required String text,
    required String outputWavPath,
    int speakerId = 0,
    double speed = 1.0,
  }) async {
    final String cleaned = text.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError('Voiceover text cannot be empty.');
    }

    final double clampedSpeed = speed.clamp(0.6, 1.6);
    // flutter_tts rate is 0.0–1.0; the existing fallbacks use 0.9
    // at 1.0x, so scale from there.
    final double rate = (0.9 * clampedSpeed).clamp(0.1, 1.0);

    final Directory tmp = await getTemporaryDirectory();
    final String stamp = DateTime.now().microsecondsSinceEpoch.toString();
    final Directory workDir =
        Directory(p.join(tmp.path, 'offline_tts_$stamp'));
    await workDir.create(recursive: true);
    try {
      await _tts.setSpeechRate(rate);
      await _tts.setPitch(1.0);
      await _selectVoice(speakerId);

      final chunks = _chunkText(cleaned);
      final wavs = <Uint8List>[];
      for (var i = 0; i < chunks.length; i++) {
        final File chunkFile = File(p.join(workDir.path, 'tts_$i.wav'));
        final result = await _tts.synthesizeToFile(chunks[i], chunkFile.path);
        if (result != 1 || !await chunkFile.exists()) {
          throw StateError(
            'Device voice could not create audio. The phone may have '
            'no English voice data installed.',
          );
        }
        wavs.add(await chunkFile.readAsBytes());
      }
      if (wavs.isEmpty) {
        throw StateError('Device voice produced no audio.');
      }
      final File output = File(outputWavPath);
      if (wavs.length == 1) {
        await output.writeAsBytes(wavs.first);
      } else {
        // Same Dart-side join as the shipped device-voice fallback
        // in tts_studio_service.dart (no resampling: all chunks
        // come from one engine session in one format).
        await output.writeAsBytes(concatWav(wavs));
      }
      return output;
    } finally {
      await workDir.delete(recursive: true).catchError((_) => workDir);
    }
  }

  void dispose() {
    _tts.stop().catchError((_) {});
  }
}
