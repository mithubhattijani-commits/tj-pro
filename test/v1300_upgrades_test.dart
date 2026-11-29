/// v1.30.0 (Build 2) glue-code tests: keyframe export chain,
/// PIP trim/speed config, multi-clip beat auto-cut, HEVC export
/// settings, effect filter strings, outpaint padding.
/// No model downloads, no device — pure filter/config logic.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:tj_pro/services/export_settings.dart';
import 'package:tj_pro/photo/photo_expand_engine.dart';
import 'package:tj_pro/video/effects_pack.dart';
import 'package:tj_pro/video/editor_enhancements.dart';
import 'package:tj_pro/video/keyframe_exporter.dart';
import 'package:tj_pro/video/keyframe_track.dart';

void main() {
  group('KeyframeExporter (v1.30.0)', () {
    Map<KeyframeProperty, ClipKeyframeTrack> sampleTracks() {
      return <KeyframeProperty, ClipKeyframeTrack>{
        KeyframeProperty.scale: ClipKeyframeTrack(
          KeyframeProperty.scale,
          <KeyframePoint>[
            KeyframePoint(timeSec: 0, value: 1.0),
            KeyframePoint(timeSec: 2, value: 1.5),
          ],
        ),
        KeyframeProperty.rotationDeg: ClipKeyframeTrack(
          KeyframeProperty.rotationDeg,
          <KeyframePoint>[
            KeyframePoint(timeSec: 0, value: 0),
            KeyframePoint(timeSec: 2, value: 30),
          ],
        ),
        KeyframeProperty.opacity: ClipKeyframeTrack(
          KeyframeProperty.opacity,
          <KeyframePoint>[
            KeyframePoint(timeSec: 0, value: 1.0),
            KeyframePoint(timeSec: 2, value: 0.5),
          ],
        ),
        KeyframeProperty.posX: ClipKeyframeTrack(
          KeyframeProperty.posX,
          <KeyframePoint>[
            KeyframePoint(timeSec: 0, value: 0.5),
            KeyframePoint(timeSec: 2, value: 0.7),
          ],
        ),
      };
    }

    test('animated chain: geq alpha uses UPPERCASE T', () {
      final chain = KeyframeExporter.buildFfmpegFilterChainFromTracks(
        inputLabel: '0:v',
        outputLabel: 'kf',
        tracks: sampleTracks(),
        canvasWidth: 640,
        canvasHeight: 360,
        clipDurationSec: 2.0,
        fps: 30,
      );
      // The chain is printed so a human (or the Build 2 ffmpeg
      // run) can feed it straight to ffmpeg -filter_complex.
      // ignore: avoid_print
      print('KEYFRAME_CHAIN_START\n$chain\nKEYFRAME_CHAIN_END');
      expect(chain, contains('geq='));
      expect(chain, contains('alpha(X,Y)*('));
      // geq's time variable is T, never lowercase t: the alpha
      // expression must reference T.
      final geq = chain.substring(chain.indexOf('geq='));
      expect(geq, contains('T'));
      expect(chain, contains('scale='));
      expect(chain, contains('rotate='));
      expect(chain, contains('overlay='));
      expect(chain, contains('[kf]'));
    });

    test('empty tracks fall back to scale+pad, no geq', () {
      final chain = KeyframeExporter.buildFfmpegFilterChainFromTracks(
        inputLabel: '0:v',
        outputLabel: 'kf',
        tracks: const <KeyframeProperty, ClipKeyframeTrack>{},
        canvasWidth: 640,
        canvasHeight: 360,
        clipDurationSec: 2.0,
      );
      expect(chain, contains('scale=640:360'));
      expect(chain, contains('pad=640:360'));
      expect(chain, isNot(contains('geq=')));
    });
  });

  group('PipClipConfig (v1.30.0)', () {
    test('effective duration divides by speed', () {
      const cfg = PipClipConfig(
        filePath: '/tmp/pip.mp4',
        trimStartSec: 2,
        trimEndSec: 8,
        speed: 2.0,
      );
      expect(cfg.effectiveDurationSec, closeTo(3.0, 1e-9));
    });

    test('4x audio filter chains atempo within 0.5..2.0', () {
      const cfg = PipClipConfig(
        filePath: '/tmp/pip.mp4',
        trimStartSec: 0,
        trimEndSec: 4,
        speed: 4.0,
      );
      final f = cfg.buildFfmpegAudioFilter(inputIndex: 1, outLabel: 'pa');
      // 4x = 2.0 x 2.0 (each stage within atempo's 0.5..2.0 range).
      expect(f, contains('atempo=2.0,atempo=2.0000'));
      expect(f, contains('adelay=0:all=1'));
    });

    test('video filter carries trim + setpts + scale', () {
      const cfg = PipClipConfig(
        filePath: '/tmp/pip.mp4',
        trimStartSec: 1,
        trimEndSec: 5,
        speed: 0.5,
      );
      final f = cfg.buildFfmpegVideoFilter(
        inputIndex: 1,
        outLabel: 'pv',
        canvasW: 720,
        canvasH: 1280,
      );
      expect(f, contains('trim=start=1.000:end=5.000'));
      expect(f, contains('setpts=(PTS-STARTPTS)/0.5000'));
      expect(f, contains('[pv]'));
    });
  });

  group('MultiClipBeatAutoCutter (v1.30.0)', () {
    test('splits each clip at its beats, skips boundary beats', () {
      final clips = <TimelineClipSpan>[
        const TimelineClipSpan(
          clipId: 'a',
          sourcePath: '/tmp/a.mp4',
          sourceStartSec: 0,
          sourceEndSec: 4,
        ),
        const TimelineClipSpan(
          clipId: 'b',
          sourcePath: '/tmp/b.mp4',
          sourceStartSec: 0,
          sourceEndSec: 4,
        ),
      ];
      final out = MultiClipBeatAutoCutter.splitTimelineOnBeats(
        clips: clips,
        beatTimestampsSec: const [2.0, 4.0, 6.0],
      );
      // Beat 4.0 sits exactly on the a/b boundary -> skipped.
      expect(out.length, 4);
      expect(out[0].sourceEndSec, closeTo(2.0, 1e-9));
      expect(out[1].sourceStartSec, closeTo(2.0, 1e-9));
      expect(out[3].sourceEndSec, closeTo(4.0, 1e-9));
    });

    test('no beats returns the clips untouched', () {
      const clips = <TimelineClipSpan>[
        TimelineClipSpan(
          clipId: 'a',
          sourcePath: '/tmp/a.mp4',
          sourceStartSec: 0,
          sourceEndSec: 4,
        ),
      ];
      final out = MultiClipBeatAutoCutter.splitTimelineOnBeats(
        clips: clips,
        beatTimestampsSec: const [],
      );
      expect(out, same(clips));
    });
  });

  group('ExportSettings codec (v1.30.0)', () {
    test('default is h264; copyWith switches to h265', () {
      const s = ExportSettings();
      expect(s.codec, 'h264');
      expect(s.copyWith(codec: 'h265').codec, 'h265');
      expect(s.copyWith().codec, 'h264');
    });

    test('HEVC uses the same bitrate ladder as H.264', () {
      for (var q = 0; q <= 2; q++) {
        expect(
          ExportSettings.hevcBitrateKbps(q),
          ExportSettings.defaultVideoBitrateKbps(q),
        );
      }
      expect(ExportSettings.hevcBitrateKbps(0), 2500);
      expect(ExportSettings.hevcBitrateKbps(1), 5000);
      expect(ExportSettings.hevcBitrateKbps(2), 12000);
    });
  });

  group('Video effects pack (v1.30.0)', () {
    test('only dreamGlow needs -filter_complex', () {
      for (final p in VideoEffectsCatalog.presets) {
        expect(
          p.needsFilterComplex,
          p.type == VideoEffectType.dreamGlow,
          reason: p.name,
        );
      }
    });

    test('none returns null filter; others return a chain', () {
      for (final p in VideoEffectsCatalog.presets) {
        final f = p.buildFfmpegFilter(0.7);
        if (p.type == VideoEffectType.none) {
          expect(f, 'null');
        } else if (p.type == VideoEffectType.dreamGlow) {
          // The one filtergraph: contains ';' by design.
          expect(f, contains(';'));
        } else {
          expect(f.isNotEmpty, true, reason: p.name);
          expect(f, isNot(contains(';')), reason: p.name);
        }
      }
    });
  });

  group('PhotoExpandPadding (v1.30.0)', () {
    test('isEmpty only when all sides are ~0', () {
      expect(const PhotoExpandPadding().isEmpty, true);
      expect(
        const PhotoExpandPadding(leftRatio: 0.25).isEmpty,
        false,
      );
    });
  });
}
