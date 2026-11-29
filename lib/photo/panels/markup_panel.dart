/// MarkupPanel of the Photo Editor (v1.30.0).
///
/// Draw on the photo: tap-to-select (MobileSAM — tap an object to
/// highlight it), arrows, boxes, highlights and text. Drag on the
/// preview to draw; Apply bakes the annotations into the photo
/// (undoable like any other edit). The smart select downloads its
/// model once (44 MB), then works offline.
library;

import 'package:flutter/material.dart';

import '../markup_tool.dart';
import '../photo_editor_controller.dart';
import '../widgets/panel_helpers.dart';
import '../widgets/photo_widgets.dart';

class MarkupPanel extends StatelessWidget {
  final PhotoEditorController host;
  const MarkupPanel(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final file = host.workingFile;
    final hasMarks = host.markupAnnotations.isNotEmpty ||
        host.markupSamMasks.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Draw on the photo — drag on the preview. Smart Select '
          'highlights the object you tap. Apply bakes the markup '
          'into the photo.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
        const SizedBox(height: 8),
        host.photoIconChoiceRail([
          host.photoIconChoiceItem(
            icon: Icons.touch_app,
            label: 'Smart Select',
            selected: host.markupMode == MarkupMode.samSelect,
            onTap: () =>
                host.update(() => host.markupMode = MarkupMode.samSelect),
          ),
          host.photoIconChoiceItem(
            icon: Icons.arrow_outward,
            label: 'Arrow',
            selected: host.markupMode == MarkupMode.arrow,
            onTap: () =>
                host.update(() => host.markupMode = MarkupMode.arrow),
          ),
          host.photoIconChoiceItem(
            icon: Icons.crop_square,
            label: 'Box',
            selected: host.markupMode == MarkupMode.box,
            onTap: () =>
                host.update(() => host.markupMode = MarkupMode.box),
          ),
          host.photoIconChoiceItem(
            icon: Icons.highlight,
            label: 'Highlight',
            selected: host.markupMode == MarkupMode.highlight,
            onTap: () =>
                host.update(() => host.markupMode = MarkupMode.highlight),
          ),
          host.photoIconChoiceItem(
            icon: Icons.text_fields,
            label: 'Text',
            selected: host.markupMode == MarkupMode.text,
            onTap: () =>
                host.update(() => host.markupMode = MarkupMode.text),
          ),
        ]),
        const SizedBox(height: 8),
        host.photoIconChoiceRail([
          for (final e in const [
            (Colors.red, 'Red'),
            (Colors.yellow, 'Yellow'),
            (Colors.green, 'Green'),
            (Colors.blue, 'Blue'),
            (Colors.white, 'White'),
            (Colors.black, 'Black'),
          ])
            host.photoIconChoiceItem(
              icon: Icons.circle,
              iconColor: e.$1,
              label: e.$2,
              selected: host.markupColor == e.$1,
              onTap: () => host.update(() => host.markupColor = e.$1),
            ),
        ]),
        PhotoSliderRow(
          label: 'Line width',
          value: host.markupStrokeWidth * 1000,
          min: 4,
          max: 20,
          onChanged: (v) =>
              host.update(() => host.markupStrokeWidth = v / 1000),
        ),
        if (host.markupMode == MarkupMode.text)
          TextField(
            decoration: const InputDecoration(
              hintText: 'Markup text',
              hintStyle: TextStyle(color: Colors.white54),
            ),
            style: const TextStyle(color: Colors.white),
            controller: TextEditingController(text: host.markupText),
            onChanged: (v) => host.markupText = v,
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: file == null || host.busy || !hasMarks
                    ? null
                    : host.applyMarkup,
                icon: const Icon(Icons.check),
                label: const Text('Apply markup'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: host.busy || !hasMarks ? null : host.clearMarkup,
              icon: const Icon(Icons.clear),
              label: const Text('Clear'),
            ),
          ],
        ),
      ],
    );
  }
}
