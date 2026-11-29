/// AiImagePanel of the Photo Editor (v1.31.0).
///
/// Text-to-image via the Cloudflare Workers AI worker
/// ([CfAiImageService]) + prompt-based editing of the current photo.
/// Generated images land as draggable overlay layers (the PIP path),
/// optionally cut out with the HQ Cutout (BiRefNet) pack first so
/// they behave like stickers. All editor state is reached through
/// [PhotoEditorController] — the panel owns only its text fields.
library;

import 'package:flutter/material.dart';

import '../photo_editor_controller.dart';
import '../widgets/panel_helpers.dart';

class AiImagePanel extends StatefulWidget {
  final PhotoEditorController host;
  const AiImagePanel(this.host, {super.key});

  @override
  State<AiImagePanel> createState() => _AiImagePanelState();
}

class _AiImagePanelState extends State<AiImagePanel> {
  final _genCtrl = TextEditingController();
  final _editCtrl = TextEditingController();

  /// On: the generated image is cut out with BiRefNet first, so it
  /// lands as a transparent sticker instead of a square photo.
  bool _cutoutSticker = true;

  @override
  void dispose() {
    _genCtrl.dispose();
    _editCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final busy = host.busy;
    final hasPhoto = host.workingFile != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Create an image',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _genCtrl,
          maxLines: 3,
          minLines: 2,
          decoration: const InputDecoration(
            hintText:
                'Describe the image, e.g. a yellow butterfly on a white background',
            border: OutlineInputBorder(),
          ),
        ),
        CheckboxListTile(
          value: _cutoutSticker,
          onChanged: (v) => setState(() => _cutoutSticker = v ?? true),
          title: const Text('Remove background — add as sticker'),
          subtitle: const Text(
            'Uses the HQ Cutout (BiRefNet) pack, downloaded the first time only',
            style: TextStyle(fontSize: 12),
          ),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          dense: true,
        ),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: !hasPhoto || busy
                ? null
                : () => host.generateAiImage(
                      _genCtrl.text,
                      cutoutSticker: _cutoutSticker,
                    ),
            icon: const Icon(Icons.auto_awesome),
            label: const Text('Generate image'),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          host.aiImageQuotaText,
          style: const TextStyle(color: Colors.grey, fontSize: 12),
        ),
        const Divider(height: 20),
        const Text(
          'Edit this photo with a prompt',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _editCtrl,
          maxLines: 2,
          minLines: 1,
          decoration: const InputDecoration(
            hintText: 'e.g. make the sky sunset',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: !hasPhoto || busy
                ? null
                : () => host.editPhotoWithAiPrompt(_editCtrl.text),
            icon: const Icon(Icons.edit),
            label: const Text('Apply edit to photo'),
          ),
        ),
        const SizedBox(height: 8),
        host.overlayControls(),
      ],
    );
  }
}
