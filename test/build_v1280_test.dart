/// BUILD v1.28.0 — the three swapped/integrated modules.
///
/// A. Per-clip multi-point keyframes (CHECK 12 integration):
///    * storage: the property-keyed JSON helpers round-trip
///      through the exact shapes the undo snapshot and the
///      session recovery persist, fail-soft on garbage;
///    * VideoClip.copy()/copyWithFile() carry the tracks
///      INDEPENDENTLY (deep copy — tracks are mutable);
///    * the preview pose resolver: no keyframes ⇒ all-null
///      pose (the parity gate), a keyframed property
///      interpolates with START-point easing, an unkeyframed
///      property never overrides;
///    * the stage hook: with a PIP inset live, keyframes on
///      the selected clip move/resize/fade the actual
///      Positioned/Opacity the stage builds — and change
///      nothing before they exist;
///    * the Keyframes panel section works end-to-end on the
///      real editor State: add (captures the current value)
///      → listed → easing change → undo/redo through the real
///      snapshot system → delete.
/// B. Motion M6 export swap (CHECK 10) is covered by
///    motion_export_gemini_test.dart (ported check suite) and
///    the adapted build_v1270_test.dart.
/// C. Timeline ops swap (CHECK 11) is covered by
///    timeline_edit_ops_test.dart running against the swapped
///    file.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tj_pro/video/clip_keyframes.dart';
import 'package:tj_pro/video/keyframe_track.dart';
import 'package:tj_pro/video/video_editor_controller.dart';
import 'package:tj_pro/video/video_editor_recovery.dart';
import 'package:tj_pro/video/video_editor_screen.dart';

void _mockPathProvider(String dir) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (MethodCall call) async {
      if (call.method == 'getApplicationDocumentsDirectory') return dir;
      if (call.method == 'getTemporaryDirectory') return '${dir}_tmp';
      return null;
    },
  );
}

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

VideoClip _photo(String name, double durSec) {
  final c = VideoClip(
    File('/tmp/tj_pro_v1280/$name'),
    Duration(milliseconds: (durSec * 1000).round()),
    16 / 9,
  );
  c.isPhoto = true;
  return c;
}

Map<KeyframeProperty, ClipKeyframeTrack> _sampleTracks() {
  return {
    KeyframeProperty.posX: ClipKeyframeTrack(
      KeyframeProperty.posX,
      const [
        KeyframePoint(timeSec: 0, value: 0.1),
        KeyframePoint(
          timeSec: 2,
          value: 0.9,
          easingToNext: KfEasing.bezier,
          bezierX1: 0.1,
          bezierY1: 0.2,
          bezierX2: 0.3,
          bezierY2: 0.4,
        ),
      ],
    ),
    KeyframeProperty.opacity: ClipKeyframeTrack(
      KeyframeProperty.opacity,
      const [KeyframePoint(timeSec: 1, value: 0.5)],
    ),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    _mockPathProvider('/tmp/tj_pro_v1280');
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ── A1: storage ──────────────────────────────────────────

  group('v1.28.0 A — keyframe storage', () {
    test('round-trip through the property-keyed JSON keeps '
        'points, easings and bezier coords', () {
      final json = clipKeyframesToJson(_sampleTracks());
      expect(json.keys, containsAll(['posX', 'opacity']));
      // Through a REAL JSON string, like the snapshot store.
      final revived = clipKeyframesFromJson(
        jsonDecode(jsonEncode(json)),
      );
      final posX = revived[KeyframeProperty.posX]!;
      expect(posX.length, 2);
      expect(posX.points[0].timeSec, 0);
      expect(posX.points[0].value, 0.1);
      expect(posX.points[1].timeSec, 2);
      expect(posX.points[1].value, 0.9);
      expect(posX.points[1].easingToNext, KfEasing.bezier);
      expect(posX.points[1].bezierX1, 0.1);
      expect(posX.points[1].bezierY2, 0.4);
      final opacity = revived[KeyframeProperty.opacity]!;
      expect(opacity.length, 1);
      expect(opacity.points.single.value, 0.5);
    });

    test('storage is keyed by property on the caller side: a '
        'track stored under the wrong key does not come back '
        'as that property', () {
      // CHECK 12: fromJson takes the property from the caller
      // and ignores the embedded 'property' field — so the
      // map key is the truth. Storing posX's JSON under the
      // opacity key yields an OPACITY track (the points are
      // just numbers), never a posX one.
      final posXJson =
          clipKeyframesToJson(_sampleTracks())['posX'];
      final revived = clipKeyframesFromJson({'opacity': posXJson});
      expect(revived.containsKey(KeyframeProperty.posX), isFalse);
      expect(revived[KeyframeProperty.opacity]!.length, 2);
    });

    test('empty tracks are omitted; a keyframe-free clip '
        'round-trips to an empty map', () {
      final tracks = <KeyframeProperty, ClipKeyframeTrack>{
        KeyframeProperty.scale: ClipKeyframeTrack(
          KeyframeProperty.scale,
        ),
      };
      expect(clipKeyframesToJson(tracks), isEmpty);
      expect(clipKeyframesToJson(const {}), isEmpty);
      expect(
        clipKeyframesFromJson(clipKeyframesToJson(const {})),
        isEmpty,
      );
    });

    test('fail-soft: garbage yields empty/partial, never throws', () {
      expect(clipKeyframesFromJson(null), isEmpty);
      expect(clipKeyframesFromJson('junk'), isEmpty);
      expect(clipKeyframesFromJson(42), isEmpty);
      expect(clipKeyframesFromJson({'posX': 'broken'}), isEmpty);
      expect(
        clipKeyframesFromJson({
          'nope': _sampleTracks()[KeyframeProperty.posX]!.toJson(),
        }),
        isEmpty,
        reason: 'unknown property names are dropped',
      );
      // One good + one broken entry: the good one survives.
      final mixed = clipKeyframesFromJson({
        'posX': _sampleTracks()[KeyframeProperty.posX]!.toJson(),
        'opacity': {'points': 'not-a-list'},
        'scale': {'points': [
          {'t': 'x', 'v': 1},
        ]},
      });
      expect(mixed.length, 1);
      expect(mixed[KeyframeProperty.posX]!.length, 2);
    });

    test('the snapshot shape (clip map inside a clips list) '
        'survives a full encode/decode', () {
      final snap = jsonEncode({
        'clips': [
          {
            'path': '/x/a.mp4',
            'ckf': clipKeyframesToJson(_sampleTracks()),
          },
          {'path': '/x/b.mp4', 'ckf': clipKeyframesToJson(const {})},
        ],
      });
      final m = jsonDecode(snap) as Map<String, dynamic>;
      final clips = m['clips'] as List;
      final first = clipKeyframesFromJson(
        (clips[0] as Map)['ckf'],
      );
      expect(first[KeyframeProperty.posX]!.length, 2);
      final second = clipKeyframesFromJson(
        (clips[1] as Map)['ckf'],
      );
      expect(second, isEmpty);
      // A pre-v1.28 snapshot has no 'ckf' key at all.
      expect(clipKeyframesFromJson((clips[1] as Map)['missing']), isEmpty);
    });

    test('session recovery maps carry the tracks both ways', () {
      final clip = _photo('a.png', 4);
      clip.keyframes = _sampleTracks();
      final map = VideoEditorSession.clipToMap(clip);
      final back = VideoEditorSession.clipFromMap(map)!;
      expect(back.keyframes[KeyframeProperty.posX]!.length, 2);
      expect(back.keyframes[KeyframeProperty.opacity]!.length, 1);
      // An old session map without the key restores clean.
      final old = Map<String, Object?>.of(map)..remove('ckf');
      expect(VideoEditorSession.clipFromMap(old)!.keyframes, isEmpty);
    });

    test('copy() and copyWithFile() carry INDEPENDENT tracks', () {
      final clip = _photo('a.png', 4);
      clip.keyframes = _sampleTracks();
      final dup = clip.copy();
      expect(dup.keyframes[KeyframeProperty.posX]!.length, 2);
      // Mutating the duplicate's track must not touch the
      // original (tracks are mutable objects).
      dup.keyframes[KeyframeProperty.posX]!.addOrReplace(
        const KeyframePoint(timeSec: 1, value: 0.3),
      );
      expect(dup.keyframes[KeyframeProperty.posX]!.length, 3);
      expect(clip.keyframes[KeyframeProperty.posX]!.length, 2);
      final moved = clip.copyWithFile(File('/tmp/tj_pro_v1280/b.png'));
      expect(moved.keyframes[KeyframeProperty.opacity]!.length, 1);
    });
  });

  // ── A2: the preview pose resolver ────────────────────────

  group('v1.28.0 A — clipKeyframePoseAt (parity + hook)', () {
    test('no keyframes ⇒ all-null pose: nothing overrides', () {
      final pose = clipKeyframePoseAt(const {}, 1.5);
      expect(pose.hasAny, isFalse);
      expect(pose.drivesPose, isFalse);
      expect(pose.posX, isNull);
      expect(pose.opacity, isNull);
    });

    test('an EMPTY track in the map counts as no track', () {
      final pose = clipKeyframePoseAt(
        {
          KeyframeProperty.posX:
              ClipKeyframeTrack(KeyframeProperty.posX),
        },
        1.5,
      );
      expect(pose.hasAny, isFalse);
      expect(pose.posX, isNull);
    });

    test('a keyframed property interpolates; an unkeyframed '
        'one stays null', () {
      final tracks = <KeyframeProperty, ClipKeyframeTrack>{
        KeyframeProperty.posX: ClipKeyframeTrack(
          KeyframeProperty.posX,
          const [
            KeyframePoint(timeSec: 0, value: 0),
            KeyframePoint(timeSec: 2, value: 1),
          ],
        ),
      };
      final mid = clipKeyframePoseAt(tracks, 1);
      expect(mid.posX, closeTo(0.5, 1e-9));
      expect(mid.posY, isNull);
      expect(mid.scale, isNull);
      expect(mid.rotationDeg, isNull);
      expect(mid.opacity, isNull);
      expect(mid.drivesPose, isTrue);
      // Holds at both ends.
      expect(clipKeyframePoseAt(tracks, -1).posX, 0);
      expect(clipKeyframePoseAt(tracks, 99).posX, 1);
    });

    test('segment easing comes from the START point', () {
      final tracks = <KeyframeProperty, ClipKeyframeTrack>{
        KeyframeProperty.opacity: ClipKeyframeTrack(
          KeyframeProperty.opacity,
          const [
            KeyframePoint(
              timeSec: 0,
              value: 0,
              easingToNext: KfEasing.easeInQuad,
            ),
            KeyframePoint(timeSec: 2, value: 100),
          ],
        ),
      };
      // easeInQuad(0.5) = 0.25 → a quarter of the way at the
      // midpoint (END-point easing would give 50).
      expect(clipKeyframePoseAt(tracks, 1).opacity, closeTo(25, 1e-9));
    });

    test('opacity-only pose animates but does not drive '
        'position/scale', () {
      final tracks = <KeyframeProperty, ClipKeyframeTrack>{
        KeyframeProperty.opacity: ClipKeyframeTrack(
          KeyframeProperty.opacity,
          const [KeyframePoint(timeSec: 0, value: 0.4)],
        ),
      };
      final pose = clipKeyframePoseAt(tracks, 0);
      expect(pose.hasAny, isTrue);
      expect(pose.drivesPose, isFalse);
      expect(pose.opacity, 0.4);
    });
  });

  // ── A3: the stage hook, on the real editor ───────────────

  Future<VideoEditorController> pumpEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: VideoEditorScreen()));
    await _frames(tester);
    expect(tester.takeException(), isNull);
    return tester.state(find.byType(VideoEditorScreen))
        as VideoEditorController;
  }

  Finder pipPositioned() => find
      .ancestor(
        of: find.byIcon(Icons.picture_in_picture_alt),
        matching: find.byType(Positioned),
      )
      .first;

  group('v1.28.0 A — stage hook', () {
    testWidgets('keyframes on the selected clip move, resize '
        'and fade the live PIP inset; before they exist the '
        'inset is untouched', (tester) async {
      final host = await pumpEditor(tester);
      final clip = _photo('a.png', 4);
      host.clips.add(clip);
      host.selected = 0;
      host.update(() {
        host.fxPip = true;
        host.fxPipVideo = '/tmp/tj_pro_v1280/pip.mp4';
      });
      await _frames(tester);

      // Baseline: corner preset (bottom-right), static opacity.
      expect(pipPositioned(), findsOneWidget);
      final base = tester.widget<Positioned>(pipPositioned());
      final baseOpacity = tester
          .widget<Opacity>(
            find.ancestor(
              of: find.byIcon(Icons.picture_in_picture_alt),
              matching: find.byType(Opacity),
            ).first,
          )
          .opacity;
      expect(baseOpacity, 1.0);

      // Keyframe Position X to the LEFT edge: the inset must
      // jump from the right side to the left edge, same size.
      clip.keyframes[KeyframeProperty.posX] = ClipKeyframeTrack(
        KeyframeProperty.posX,
        const [KeyframePoint(timeSec: 0, value: 0)],
      );
      host.update(() {});
      await _frames(tester);
      final moved = tester.widget<Positioned>(pipPositioned());
      expect(moved.left, lessThan(base.left! - 50));
      expect(moved.width, base.width);
      // An unkeyframed property does not override: opacity is
      // still the static value.
      expect(
        tester
            .widget<Opacity>(
              find.ancestor(
                of: find.byIcon(Icons.picture_in_picture_alt),
                matching: find.byType(Opacity),
              ).first,
            )
            .opacity,
        1.0,
      );

      // Keyframed scale 2× doubles the width; keyframed
      // opacity 0.5 fades the inset.
      clip.keyframes[KeyframeProperty.scale] = ClipKeyframeTrack(
        KeyframeProperty.scale,
        const [KeyframePoint(timeSec: 0, value: 2)],
      );
      clip.keyframes[KeyframeProperty.opacity] = ClipKeyframeTrack(
        KeyframeProperty.opacity,
        const [KeyframePoint(timeSec: 0, value: 0.5)],
      );
      host.update(() {});
      await _frames(tester);
      final scaled = tester.widget<Positioned>(pipPositioned());
      expect(scaled.width, closeTo(base.width! * 2, 1.0));
      expect(
        tester
            .widget<Opacity>(
              find.ancestor(
                of: find.byIcon(Icons.picture_in_picture_alt),
                matching: find.byType(Opacity),
              ).first,
            )
            .opacity,
        0.5,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  // ── A4: the panel, on the real editor ────────────────────

  group('v1.28.0 A — Keyframes panel section', () {
    testWidgets('add captures the current value and lists the '
        'point; easing edits it; undo/redo ride the real '
        'snapshot; delete removes it', (tester) async {
      final host = await pumpEditor(tester);
      final clip = _photo('a.png', 4);
      host.clips.add(clip);
      host.selected = 0;
      host.update(() {});
      await _frames(tester);

      host.openToolTab('overlay', 'keyframes');
      await _frames(tester);

      // Drill into the new section (Point #29 chip line).
      final chip = find.text('Clip keyframes (multi-point)');
      await tester.ensureVisible(chip);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(chip);
      await _frames(tester);

      expect(find.byKey(const Key('clipKfAddButton')), findsOneWidget);
      expect(
        find.text('No keyframes for this property yet.'),
        findsOneWidget,
      );

      // Add at the playhead (a photo clip rests at its start,
      // local time 0). The captured Position X is the corner
      // preset's value: bottom-right with the default PIP
      // scale 0.3 → 1 − 0.3 − 0.02 = 0.68.
      final addBtn = find.byKey(const Key('clipKfAddButton'));
      await tester.ensureVisible(addBtn);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(addBtn);
      await _frames(tester);
      final track = host.clips[0].keyframes[KeyframeProperty.posX];
      expect(track, isNotNull);
      expect(track!.length, 1);
      expect(track.points.single.timeSec, 0);
      expect(track.points.single.value, closeTo(0.68, 1e-9));
      expect(find.byKey(const Key('clipKfPoint-0.0')), findsOneWidget);
      expect(host.status, contains('Keyframe added'));

      // Undo through the REAL snapshot system removes the
      // track; redo restores it.
      await host.undo();
      await _frames(tester);
      expect(
        host.clips[0].keyframes[KeyframeProperty.posX],
        isNull,
      );
      await host.redo();
      await _frames(tester);
      expect(
        host.clips[0].keyframes[KeyframeProperty.posX]!.length,
        1,
      );

      // Select the point and change its easing.
      final pointRow = find.byKey(const Key('clipKfPoint-0.0'));
      await tester.ensureVisible(pointRow);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(pointRow);
      await _frames(tester);
      final easingChip = find.text('In quad');
      await tester.ensureVisible(easingChip);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(easingChip);
      await _frames(tester);
      expect(
        host.clips[0]
            .keyframes[KeyframeProperty.posX]!
            .points
            .single
            .easingToNext,
        KfEasing.easeInQuad,
      );

      // Delete removes the point and the track.
      final deleteBtn = find.byKey(const Key('clipKfDelete-0.0'));
      await tester.ensureVisible(deleteBtn);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(deleteBtn);
      await _frames(tester);
      expect(
        host.clips[0].keyframes[KeyframeProperty.posX],
        isNull,
      );
      expect(find.byKey(const Key('clipKfPoint-0.0')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
