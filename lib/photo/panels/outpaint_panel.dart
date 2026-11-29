/// OutpaintPanel of the Photo Editor (v1.30.0).
///
/// AI outpainting with LaMa (Apache-2.0, downloadable pack
/// `lama_outpaint_512`): the photo grows outward by the chosen
/// padding and the new edges are generated from the picture
/// around them. This is the AI tool — the plain canvas Expand
/// (blur / mirror fill) stays in the Expand panel.
library;

import 'package:flutter/material.dart';

import '../photo_expand_engine.dart';
import '../photo_editor_controller.dart';
import '../widgets/photo_widgets.dart';

class OutpaintPanel extends StatefulWidget {
  final PhotoEditorController host;
  const OutpaintPanel(this.host, {super.key});

  @override
  State<OutpaintPanel> createState() => _OutpaintPanelState();
}

class _OutpaintPanelState extends State<OutpaintPanel> {
  double _left = 0.25;
  double _right = 0.25;
  double _top = 0.0;
  double _bottom = 0.0;

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final file = host.workingFile;
    final empty = _left <= 0.001 &&
        _right <= 0.001 &&
        _top <= 0.001 &&
        _bottom <= 0.001;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'AI Outpaint (LaMa) — grow the photo outward; the new '
          'edges are generated from the picture. First use downloads '
          'the model once (209 MB), then it works offline.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
        PhotoSliderRow(
          label: 'Left',
          value: _left * 100,
          min: 0,
          max: 50,
          onChanged: (v) => setState(() => _left = v / 100),
        ),
        PhotoSliderRow(
          label: 'Right',
          value: _right * 100,
          min: 0,
          max: 50,
          onChanged: (v) => setState(() => _right = v / 100),
        ),
        PhotoSliderRow(
          label: 'Top',
          value: _top * 100,
          min: 0,
          max: 50,
          onChanged: (v) => setState(() => _top = v / 100),
        ),
        PhotoSliderRow(
          label: 'Bottom',
          value: _bottom * 100,
          min: 0,
          max: 50,
          onChanged: (v) => setState(() => _bottom = v / 100),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: file == null || host.busy || empty
                ? null
                : () => host.applyAiOutpaint(
                      PhotoExpandPadding(
                        leftRatio: _left,
                        topRatio: _top,
                        rightRatio: _right,
                        bottomRatio: _bottom,
                      ),
                    ),
            icon: const Icon(Icons.open_in_full),
            label: const Text('AI Outpaint'),
          ),
        ),
      ],
    );
  }
}
