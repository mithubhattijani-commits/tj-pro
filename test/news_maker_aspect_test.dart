// News Maker portrait/landscape (audit 2026-11-29): the Maker used
// to be 9:16-only while the export screen offered 16:9, so landscape
// existed only at export. These tests pin the fix: the project
// carries its aspect, the preview geometry follows it, and the
// export starts from it.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/live/parity_template.dart';
import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/news_project.dart';
import 'package:tj_pro/news/widgets/template_media_preview.dart';
import 'package:tj_pro/services/export_settings.dart';

void main() {
  group('NewsProject.aspect', () {
    test('defaults to 9:16 portrait', () {
      final p = NewsProject(id: 'p1');
      expect(p.aspect, '9:16');
      expect(p.aspectRatio, closeTo(9 / 16, 0.0001));
      expect(p.isLandscape, isFalse);
    });

    test('16:9 project reports landscape + 16/9 ratio', () {
      final p = NewsProject(id: 'p1', aspect: '16:9');
      expect(p.aspectRatio, closeTo(16 / 9, 0.0001));
      expect(p.isLandscape, isTrue);
    });

    test('JSON round-trips the aspect', () {
      final p = NewsProject(id: 'p1', aspect: '16:9');
      final back = NewsProject.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
      );
      expect(back.aspect, '16:9');
      expect(back.isLandscape, isTrue);
    });

    test('old JSON without aspect loads as 9:16', () {
      final p = NewsProject(id: 'p1');
      final json = p.toJson()..remove('aspect');
      final back = NewsProject.fromJson(json);
      expect(back.aspect, '9:16');
    });

    test('copyWith carries the aspect', () {
      final p = NewsProject(id: 'p1').copyWith(aspect: '16:9');
      expect(p.aspect, '16:9');
    });
  });

  group('export honours the Maker aspect', () {
    test('16:9 dims at 720p are 1280x720', () {
      expect(
        const ExportSettings(quality: 0, aspect: '16:9').dims,
        (1280, 720),
      );
    });

    test('9:16 dims at 720p are 720x1280', () {
      expect(
        const ExportSettings(quality: 0, aspect: '9:16').dims,
        (720, 1280),
      );
    });

    test('a 16:9 project maps to 16:9 export dims', () {
      final p = NewsProject(id: 'p1', aspect: '16:9');
      final settings = ExportSettings(
        quality: 0,
        aspect: p.aspect == '16:9' || p.aspect == '1:1'
            ? p.aspect
            : '9:16',
      );
      expect(settings.dims, (1280, 720));
    });
  });

  group('preview geometry follows the aspect', () {
    test('ParityGeometry landscape branch: 1920x1080 is not portrait',
        () {
      final g = ParityGeometry(1920, 1080);
      expect(g.portrait, isFalse);
      expect(g.refW, 1280);
    });

    test('ParityGeometry portrait branch unchanged', () {
      final g = ParityGeometry(1080, 1920);
      expect(g.portrait, isTrue);
      expect(g.refW, 1080);
    });

    test('finalElementRects spans the full frame at both aspects', () {
      final preset = ChannelPreset.nigraanTv();
      final portrait = finalElementRects(
        preset: preset,
        overrides: const {},
        w: 540,
        h: 960,
      );
      expect(portrait['media']!.width, 540);
      final landscape = finalElementRects(
        preset: preset,
        overrides: const {},
        w: 960,
        h: 540,
      );
      expect(landscape['media']!.width, 960);
      // The media area ends where the ribbon stack starts. The
      // f3 stack heights are width-based (31/43/28 of 720 of the
      // frame width), so on the wider landscape frame the stack
      // takes a bigger height fraction and the media area a
      // smaller one — the drag layer must follow the same rule.
      expect(
        landscape['media']!.height / 540,
        lessThan(portrait['media']!.height / 960),
      );
    });
  });
}
