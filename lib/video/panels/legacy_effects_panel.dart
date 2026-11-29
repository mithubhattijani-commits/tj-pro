/// LegacyEffectsPanel of the Video Editor (Master Plan Phase 4 split).
///
/// Was part of the panels extension on the editor State; now a
/// real widget in its own file. All editor state is reached
/// through [VideoEditorController] — behaviour unchanged.
library;

import 'package:flutter/material.dart';
import '../../services/fx_pack.dart';
import '../effects_pack.dart';
import '../video_editor_controller.dart';
import '../widgets/panel_controls.dart';

/// Legacy 'effects' panel.
class LegacyEffectsPanel extends StatelessWidget {
  final VideoEditorController host;
  const LegacyEffectsPanel(this.host, {super.key});

  List<Widget> buildChildren(BuildContext context) {
        return [
          // v1.17.0 (G2): the old first 'Effects' section was
          // EMPTY (a title + divider, no controls under it) —
          // it only manufactured a phantom drill section. The
          // shake controls below are the panel's real content.
          SectionTitle('Shake effect'),
          const SizedBox(height: 4),
          const Text('Shake intensity'),
          const SizedBox(height: 4),
          iconChoiceRail(host, [
            for (final e in const [
              (ShakeFx.none, 'None', Icons.block),
              (ShakeFx.light, 'Light', Icons.air),
              (ShakeFx.medium, 'Medium', Icons.waves),
              (ShakeFx.strong, 'Strong', Icons.vibration),
            ])
              iconChoiceItem(host,
                icon: e.$3,
                label: e.$2,
                selected: host.fxShake == e.$1,
                onTap: () => host.update(() => host.fxShake = e.$1),
              ),
          ]),
          const SizedBox(height: 8),
          // v1.30.0: Video Effects Pack — 7 real FFmpeg effects
          // with an intensity slider. It sits BELOW the shake
          // controls in the same (single) section on purpose:
          // the panel zone only builds ~1 viewport of children,
          // so anything above the shake section would push it
          // out of the tree (G2 Point #33 test). The preview
          // uses the matching ColorFilter on the stage; the
          // export applies the filter in the main pass
          // (dreamGlow runs as a -filter_complex post-pass —
          // see the export controller).
          VideoEffectsSheet(
            selectedEffect: host.videoEffect,
            intensity: host.videoEffectIntensity,
            onEffectSelected: (t) =>
                host.update(() => host.videoEffect = t),
            onIntensityChanged: (v) =>
                host.update(() => host.videoEffectIntensity = v),
          ),
          const SizedBox(height: 8),
        ];
  }

  @override
  Widget build(BuildContext context) => PanelColumn(children: buildChildren(context));
}
