/// RestorePanel of the Photo Editor (v1.30.0).
///
/// AI Photo Restore & Colorize: GFPGAN v1.4 (Apache-2.0) sharpens
/// blurry faces (face crops only — the rest of the photo is never
/// touched) and DDColor-tiny (Apache-2.0) colorizes black & white
/// photos. Both models are downloadable packs, fetched once.
/// The sheet itself (PhotoRestoreSheet) owns the toggles,
/// strength slider, download progress and Apply.
library;

import 'package:flutter/material.dart';

import '../photo_editor_controller.dart';

class RestorePanel extends StatelessWidget {
  final PhotoEditorController host;
  const RestorePanel(this.host, {super.key});

  @override
  Widget build(BuildContext context) {
    final file = host.workingFile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'AI Restore & Colorize — sharpen blurry faces (GFPGAN) '
          'and bring old black & white photos back to colour '
          '(DDColor). First use downloads the models once, then '
          'they work offline.',
          style: TextStyle(color: Colors.grey, fontSize: 12),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed:
                file == null || host.busy ? null : host.openRestoreSheet,
            icon: const Icon(Icons.auto_fix_high),
            label: const Text('Restore & Colorize'),
          ),
        ),
      ],
    );
  }
}
