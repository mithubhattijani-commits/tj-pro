/// KeyframesPanel of the Video Editor (Master Plan Phase 4 split).
///
/// Was part of the panels extension on the editor State; now a
/// real widget in its own file. All editor state is reached
/// through [VideoEditorController] — behaviour unchanged.
library;

import 'package:flutter/material.dart';
import '../../theme.dart';
import '../../services/pro_editor.dart';
import '../clip_keyframes.dart';
import '../keyframe_track.dart';
import '../video_editor_controller.dart';
import '../video_editor_panels.dart';
import '../widgets/panel_controls.dart';

/// KeyframesPanel.
class KeyframesPanel extends StatelessWidget {
  final VideoEditorController host;
  const KeyframesPanel(this.host, {super.key});

  /// Overlay › Keyframes: easing chips + curve graph on top, then
  /// the Start OR End keyframe sliders (§5A — one page at a time).
  List<Widget> buildChildren(BuildContext context) {
    final body = panelBody(host, context, 'stickers');
    final kfIdx =
        anchorIndex(body, (w) => isTextStarting(w, 'Keyframes animate'));
    if (kfIdx < 0) return body;
    final slice = body.sublist(kfIdx);
    final startIdx =
        anchorIndex(slice, (w) => isTextStarting(w, 'Start keyframe'));
    final endIdx =
        anchorIndex(slice, (w) => isTextStarting(w, 'End keyframe'));
    if (startIdx < 0 || endIdx < 0) return slice;
    final header = slice.sublist(0, startIdx);
    final startSliders = slice.sublist(startIdx, endIdx);
    final endSliders = slice.sublist(endIdx);
    return [
      ...header,
      if (host.proKeyframes &&
          (host.proTitle.trim().isNotEmpty || host.proSticker.trim().isNotEmpty)) ...[
        const Text('Motion easing',
            style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        iconChoiceRail(host, [
          for (final e in KeyframeEasing.values)
            iconChoiceItem(host, 
              icon: switch (e) {
                KeyframeEasing.linear => Icons.trending_flat,
                KeyframeEasing.easeIn => Icons.trending_up,
                KeyframeEasing.easeOut => Icons.trending_down,
                KeyframeEasing.easeInOut => Icons.show_chart,
              },
              label: keyframeEasingLabel(e).split(' (').first,
              selected: host.kfEasing == e,
              onTap: () => host.update(() => host.kfEasing = e),
            ),
        ]),
        Container(
          height: 56,
          margin: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: TjProTheme.motionPanelRaised,
            borderRadius: BorderRadius.circular(8),
          ),
          child: CustomPaint(
            painter: EasingCurvePainter(host.kfEasing),
            child: const SizedBox.expand(),
          ),
        ),
        const SizedBox(height: 4),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Start keyframe')),
            ButtonSegment(value: 1, label: Text('End keyframe')),
          ],
          selected: {host.kfPage},
          onSelectionChanged: (v) => host.update(() => host.kfPage = v.first),
        ),
        const SizedBox(height: 8),
      ],
      if (host.kfPage == 0) ...startSliders else ...endSliders,
      ..._pipKeyframeWidgets(context),
    ];
  }

  /// Build 3 (Phase 3): the PIP layer's keyframes — a second
  /// two-keyframe track (position + opacity, the v1 scope for
  /// video layers) edited beside the title/sticker track in the
  /// Animation panel, with its own Start/End page ([_pkPage]) and
  /// easing ([_pkEasing]). The export runs [keyframedPipFilter];
  /// the stage preview interpolates with [keyframePoseAt] — the
  /// same lerp on both sides.
  List<Widget> _pipKeyframeWidgets(BuildContext context) {
    if (!host.fxPip) {
      return [
        const Divider(height: 32),
        SectionTitle('PIP keyframes'),
        const Text(
          'For PIP keyframes, add PIP first — then the inset '
          'ki position / opacity yahan start se end tak animate '
          'will be.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
      ];
    }
    return [
      const Divider(height: 32),
      SectionTitle('PIP keyframes'),
      SwitchListTile(
        title: const Text('PIP keyframes (position + opacity)'),
        subtitle: const Text(
          'The inset will move / fade from the start pose to the end pose — '
          'poori video ki lambai par.',
        ),
        value: host.pipKeyframes,
        onChanged: (v) => host.update(() => host.pipKeyframes = v),
      ),
      if (host.pipKeyframes) ...[
        const Text(
          'Motion easing',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        iconChoiceRail(host, [
          for (final e in KeyframeEasing.values)
            iconChoiceItem(host, 
              icon: switch (e) {
                KeyframeEasing.linear => Icons.trending_flat,
                KeyframeEasing.easeIn => Icons.trending_up,
                KeyframeEasing.easeOut => Icons.trending_down,
                KeyframeEasing.easeInOut => Icons.show_chart,
              },
              label: keyframeEasingLabel(e).split(' (').first,
              selected: host.pkEasing == e,
              onTap: () => host.update(() => host.pkEasing = e),
            ),
        ]),
        const SizedBox(height: 4),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Start keyframe')),
            ButtonSegment(value: 1, label: Text('End keyframe')),
          ],
          selected: {host.pkPage},
          onSelectionChanged: (v) => host.update(() => host.pkPage = v.first),
        ),
        const SizedBox(height: 8),
        if (host.pkPage == 0) ...[
          ProSlider(
            label: 'Start X',
            value: host.pkStartX,
            min: 0,
            max: 1,
            divisions: 20,
            onChanged: (v) => host.update(() => host.pkStartX = v),
          ),
          ProSlider(
            label: 'Start Y',
            value: host.pkStartY,
            min: 0,
            max: 1,
            divisions: 20,
            onChanged: (v) => host.update(() => host.pkStartY = v),
          ),
          ProSlider(
            label: 'Start opacity',
            value: host.pkStartOpacity,
            min: 0,
            max: 1,
            divisions: 20,
            onChanged: (v) => host.update(() => host.pkStartOpacity = v),
          ),
        ] else ...[
          ProSlider(
            label: 'End X',
            value: host.pkEndX,
            min: 0,
            max: 1,
            divisions: 20,
            onChanged: (v) => host.update(() => host.pkEndX = v),
          ),
          ProSlider(
            label: 'End Y',
            value: host.pkEndY,
            min: 0,
            max: 1,
            divisions: 20,
            onChanged: (v) => host.update(() => host.pkEndY = v),
          ),
          ProSlider(
            label: 'End opacity',
            value: host.pkEndOpacity,
            min: 0,
            max: 1,
            divisions: 20,
            onChanged: (v) => host.update(() => host.pkEndOpacity = v),
          ),
        ],
        const Text(
          'When keyframes are on, instead of the static PIP opacity, the track '
          'opacity applies. With blend mode, keyframes do not '
          'chalte — static PIP lagega. Timeline ki Keyframes lane '
          '◆ points show.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
      ],
    ];
  }
  /// v1.28.0 (CapCut programme, CHECK 12): per-clip MULTI-POINT
  /// keyframes. Unlike the two tracks above (whole timeline,
  /// exactly two poses), these live ON the selected clip — one
  /// [ClipKeyframeTrack] per property, at clip-local times,
  /// with any number of points and a per-segment easing. The
  /// stage preview evaluates them at the playhead; the export
  /// does not render them yet (stated on the section itself —
  /// no fake promise).
  List<Widget> _clipKeyframeWidgets(BuildContext context) {
    final property = host.ckfProperty;
    final points = host.clipKeyframePoints(property);
    final selectedTime = host.ckfSelectedTime;
    KeyframePoint? selectedPoint;
    if (selectedTime != null) {
      for (final pt in points) {
        if ((pt.timeSec - selectedTime).abs() <= 1e-4) {
          selectedPoint = pt;
        }
      }
    }
    final hasClips = host.clips.isNotEmpty;
    return [
      const Divider(height: 32),
      SectionTitle('Clip keyframes (multi-point)'),
      const Text(
        'Animate the PIP inset for the SELECTED clip: pick a '
        'property, move the playhead inside the clip, and add a '
        'keyframe — it captures the value the inset has right '
        'now. Add more points for multi-step motion; each '
        'point\'s easing shapes the move to the next point.',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
      const SizedBox(height: 8),
      iconChoiceRail(host, [
        for (final p in clipKeyframePanelProperties)
          iconChoiceItem(
            host,
            icon: switch (p) {
              KeyframeProperty.posX => Icons.swap_horiz,
              KeyframeProperty.posY => Icons.swap_vert,
              KeyframeProperty.scale => Icons.aspect_ratio,
              KeyframeProperty.rotationDeg => Icons.rotate_right,
              KeyframeProperty.opacity => Icons.opacity,
              KeyframeProperty.volume => Icons.volume_up,
            },
            label: clipKeyframePropertyLabel(p),
            selected: property == p,
            onTap: () => host.update(() {
              host.ckfProperty = p;
              host.ckfSelectedTime = null;
            }),
          ),
      ]),
      const SizedBox(height: 8),
      if (hasClips)
        Text(
          'Playhead in clip: '
          '${host.selectedClipLocalTimeSec.toStringAsFixed(2)}s · '
          'current ${clipKeyframePropertyLabel(property)}: '
          '${host.clipKeyframeCurrentValue(property).toStringAsFixed(2)}',
          style: const TextStyle(color: Colors.grey, fontSize: 12),
        )
      else
        const Text(
          'Add a clip first — keyframes live on the selected clip.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
      const SizedBox(height: 6),
      ElevatedButton.icon(
        key: const Key('clipKfAddButton'),
        onPressed: hasClips
            ? () => host.addClipKeyframeAtPlayhead()
            : null,
        icon: const Icon(Icons.add, size: 18),
        label: Text(
          'Add keyframe at playhead '
          '(${host.selectedClipLocalTimeSec.toStringAsFixed(2)}s)',
        ),
      ),
      const SizedBox(height: 8),
      if (points.isEmpty)
        const Text(
          'No keyframes for this property yet.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
      for (final pt in points)
        ListTile(
          key: Key('clipKfPoint-${pt.timeSec}'),
          dense: true,
          selected: selectedPoint != null &&
              (pt.timeSec - selectedPoint.timeSec).abs() <= 1e-4,
          title: Text(
            '${pt.timeSec.toStringAsFixed(2)}s → '
            '${pt.value.toStringAsFixed(2)}',
          ),
          subtitle: Text('Easing: ${_ckfEasingLabel(pt.easingToNext)}'),
          onTap: () =>
              host.update(() => host.ckfSelectedTime = pt.timeSec),
          trailing: IconButton(
            key: Key('clipKfDelete-${pt.timeSec}'),
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: () => host.removeClipKeyframe(property, pt.timeSec),
          ),
        ),
      if (selectedPoint != null) ...[
        const SizedBox(height: 4),
        const Text(
          'Easing from the selected point',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        iconChoiceRail(host, [
          for (final e in KfEasing.values)
            iconChoiceItem(
              host,
              icon: switch (e) {
                KfEasing.linear => Icons.trending_flat,
                KfEasing.easeInQuad ||
                KfEasing.easeInCubic =>
                  Icons.trending_up,
                KfEasing.easeOutQuad ||
                KfEasing.easeOutCubic =>
                  Icons.trending_down,
                KfEasing.easeInOutQuad ||
                KfEasing.easeInOutCubic =>
                  Icons.show_chart,
                KfEasing.easeOutBounce ||
                KfEasing.easeInOutBounce =>
                  Icons.bubble_chart,
                KfEasing.bezier => Icons.gesture,
              },
              label: _ckfEasingLabel(e),
              selected: selectedPoint.easingToNext == e,
              onTap: () => host.setClipKeyframeEasing(
                property,
                selectedPoint!.timeSec,
                e,
              ),
            ),
        ]),
      ],
      const SizedBox(height: 8),
      const Text(
        'Preview only for now: clip keyframes move the inset in '
        'the preview; the export does not render them yet — the '
        'two-pose tracks above DO export.',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => panelDrillOrColumn(host, [
        ...buildChildren(context),
        // v1.28.0: appended HERE (not in buildChildren) so the
        // section exists even on buildChildren's early-return
        // path (anchor miss returns the raw legacy body).
        ..._clipKeyframeWidgets(context),
      ]);
}

/// Short chip label for a [KfEasing] (v1.28.0 clip keyframes).
String _ckfEasingLabel(KfEasing e) => switch (e) {
      KfEasing.linear => 'Linear',
      KfEasing.easeInQuad => 'In quad',
      KfEasing.easeOutQuad => 'Out quad',
      KfEasing.easeInOutQuad => 'In-out quad',
      KfEasing.easeInCubic => 'In cubic',
      KfEasing.easeOutCubic => 'Out cubic',
      KfEasing.easeInOutCubic => 'In-out cubic',
      KfEasing.easeOutBounce => 'Bounce out',
      KfEasing.easeInOutBounce => 'Bounce in-out',
      KfEasing.bezier => 'Bezier',
    };
