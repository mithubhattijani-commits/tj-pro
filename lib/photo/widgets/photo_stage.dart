/// PhotoStage of the Photo Editor (Master Plan Phase 7 split).
///
/// Was a method of `_PhotoEditorScreenState` in
/// photo_editor_screen.dart; now a real widget in its own file.
/// All editor state is reached through [PhotoEditorController] —
/// behaviour unchanged.
library;


import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../markup_tool.dart';
import '../photo_editor_controller.dart';
import 'layer_widgets.dart';
import 'photo_widgets.dart';

/// v1.30.0: paints the markup annotations + SAM masks over the
/// photo with the SAME renderer the export bake uses
/// (MarkupRenderer.paintAll), so preview == export.
class MarkupOverlayPainter extends CustomPainter {
  final List<ui.Image> masks;
  final List<MarkupAnnotation> annotations;
  final MarkupAnnotation? draft;

  const MarkupOverlayPainter({
    required this.masks,
    required this.annotations,
    required this.draft,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final all = List<MarkupAnnotation>.of(annotations);
    final MarkupAnnotation? d = draft;
    if (d != null) all.add(d);
    MarkupRenderer.paintAll(
      canvas: canvas,
      size: size,
      samMasks: masks,
      annotations: all,
    );
  }

  @override
  bool shouldRepaint(MarkupOverlayPainter oldDelegate) =>
      oldDelegate.masks != masks ||
      oldDelegate.annotations != annotations ||
      oldDelegate.draft != draft;
}

class PhotoStage extends StatelessWidget {
  final PhotoEditorController host;
  final File file;
  const PhotoStage(this.host, this.file, {super.key});

  @override
  Widget build(BuildContext context) {
    final aspect = (host.imgWidth > 0 && host.imgHeight > 0)
        ? host.imgWidth / host.imgHeight
        : 1.0;
    return Center(
      child: AspectRatio(
        aspectRatio: aspect,
        child: LayoutBuilder(
          builder: (ctx, cons) {
            final size = Size(cons.maxWidth, cons.maxHeight);
            return Stack(
              key: host.previewKey2,
              clipBehavior: Clip.none,
              children: [
                if (host.hasTransparency)
                  Positioned.fill(
                    child: CustomPaint(painter: PhotoCheckerPainter()),
                  ),
                Positioned.fill(
                  child: host.comparing && host.originalFile != null
                      ? Image.file(host.originalFile!, fit: BoxFit.fill)
                      : host.previewBytes != null && host.previewKey == file.path
                      ? Image.memory(host.previewBytes!, fit: BoxFit.fill)
                      : ColorFiltered(
                          colorFilter: ColorFilter.matrix(host.matrix),
                          child: Image.file(file, fit: BoxFit.fill),
                        ),
                ),
                for (var i = 0; i < host.overlays.length; i++)
                  OverlayWidget(host, host.overlays[i], i, size),
                for (var i = 0; i < host.layers.length; i++)
                  if (host.layers[i].text.isNotEmpty)
                    TextLayerWidget(host, host.layers[i], i, size),
                if (host.paintMode != null)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (d) => host.paintStart(d.localPosition, size),
                      onPanUpdate: (d) => host.paintUpdate(d.localPosition, size),
                      onPanEnd: (_) => host.paintEnd(),
                      child: CustomPaint(
                        painter: PhotoStrokePainter(
                          strokes: host.strokes,
                          current: host.currentStroke,
                          mode: host.paintMode!,
                          doodleColor: host.doodleColor,
                        ),
                        size: size,
                      ),
                    ),
                  ),
                // v1.30.0: markup overlay (annotations + SAM masks
                // + live drag draft) — same painter as the export
                // bake, so preview == export.
                if (host.markupAnnotations.isNotEmpty ||
                    host.markupSamMasks.isNotEmpty ||
                    host.markupDraft != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: MarkupOverlayPainter(
                          masks: host.markupSamMasks,
                          annotations: host.markupAnnotations,
                          draft: host.markupDraft,
                        ),
                        size: size,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
