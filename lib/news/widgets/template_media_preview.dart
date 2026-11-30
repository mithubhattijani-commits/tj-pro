/// Template + user-media composite preview (v1.5.0, fix #32).
///
/// The Final template's main area exists for the USER's own news
/// video/photo, but v1.4.0 gave News Studio no way to put media
/// there. This widget composites the project's first clip UNDER the
/// template furniture exactly where the export puts it: the export
/// renders the clip full-frame and draws the ribbons / logo /
/// lower-third OVER it, so here the media layer is sized to the full
/// frame and clipped to the main-area shape — full width from the
/// top (below the classic top ticker) down to the ribbon stack,
/// with a notch cut out for the logo block, which hangs into the
/// main area above the middle ribbon. The furniture itself is the
/// REAL [NigraanFinalPreview] (unguessable parity geometry — this
/// file only replicates its published layout fractions from
/// [ParityGeometry] to compute the clip shape; it never re-draws a
/// ribbon).
///
/// Honest limits: only the FIRST clip is previewed (the export uses
/// all of them, in order); a video clip autoplays with sound + looped.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../live/parity_template.dart';
import '../../services/library_service.dart';
import '../channel_preset.dart';
import '../element_override.dart';
import 'nigraan_final_preview.dart';
import 'reporter_overlay.dart';

/// v1.5.1 (fix #52): the preview approximation of a grading
/// effect — one 4x5 colour matrix combining saturation, contrast,
/// brightness and temperature (the export applies the same
/// parameters through ffmpeg's eq + colorbalance; the numbers
/// are close cousins, not twins).
List<double> gradePreviewMatrix(LibraryGrade grade) {
  final s = grade.saturation;
  final c = grade.contrast;
  // Brightness/contrast pivot: out = (in - 0.5) * c + 0.5 + b.
  final t = (1 - c) * 0.5 * 255 + grade.brightness * 255;
  final warm = grade.temperature * 18; // ±~18/255 at temperature ±1
  return <double>[
    (0.213 + 0.787 * s) * c, (0.715 - 0.715 * s) * c,
    (0.072 - 0.072 * s) * c, 0, t + warm,
    (0.213 - 0.213 * s) * c, (0.715 + 0.285 * s) * c,
    (0.072 - 0.072 * s) * c, 0, t,
    (0.213 - 0.213 * s) * c, (0.715 - 0.715 * s) * c,
    (0.072 + 0.928 * s) * c, 0, t - warm,
    0, 0, 0, 1, 0,
  ];
}

/// True for file extensions the reel export treats as a still photo
/// (photoClipCommand path) rather than a video (normalize path).
bool isPhotoMediaPath(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.png') ||
      lower.endsWith('.webp') ||
      lower.endsWith('.bmp') ||
      lower.endsWith('.gif');
}

class TemplateMediaPreview extends StatefulWidget {
  const TemplateMediaPreview({
    super.key,
    required this.preset,
    required this.mediaPaths,
    this.fontReady = false,
    this.height = 300,
    this.elementOverrides = const {},
    this.tickerLabel,
    this.headlineFontFamily,
    this.tickerFontFamily,
    this.headlineTextColor,
    this.tickerTextColor,
    this.tickerLabelColor,
    this.headlineShadows,
    this.tickerShadows,
    this.reporterPhotoPath,
    this.reporterName,
    this.reporterFontFamily,
    this.logoRotate = true,
    this.gradeEffect,
    this.onPlayerController,
    this.aspectRatio = 9 / 16,
    this.mediaFitContain = false,
  });

  final ChannelPreset preset;

  /// Frame aspect (width / height) this preview lays out for —
  /// 9/16 portrait (default) or 16/9 landscape (News Maker
  /// aspect switch). Width, ParityGeometry reference frame and
  /// scale factors all follow it, matching the export at the
  /// same aspect.
  final double aspectRatio;

  /// §11 Item C — "Fit video to screen": when true the media
  /// layer renders the whole clip ([BoxFit.contain]); when
  /// false (default) it fills the frame ([BoxFit.cover]).
  /// Preview-only state from the Maker; the export always
  /// renders the clip full-frame.
  final bool mediaFitContain;

  /// v1.5.0 (#33): the project's manual element overrides — the
  /// furniture preview receives them, the media layer is moved /
  /// scaled / hidden by the media override, and the logo notch
  /// follows the logo + capsule overrides.
  final Map<String, ElementOverride> elementOverrides;

  /// The project's clip paths, in order; the first existing file is
  /// previewed in the main area.
  final List<String> mediaPaths;
  final bool fontReady;
  final double height;

  /// v1.5.1 opt-ins, passed straight through to the furniture
  /// preview (see [NigraanFinalPreview]): the editable ticker
  /// label (#49), the chosen fonts (#51), Text Style colours +
  /// shadows (#52), the Reporter block (#50) and the picked
  /// logo's rotation (#47). All default to the pre-1.5.1 render.
  final String? tickerLabel;
  final String? headlineFontFamily;
  final String? tickerFontFamily;
  final int? headlineTextColor;
  final int? tickerTextColor;
  final int? tickerLabelColor;
  final List<Shadow>? headlineShadows;
  final List<Shadow>? tickerShadows;
  final String? reporterPhotoPath;
  final String? reporterName;
  final String? reporterFontFamily;
  final bool logoRotate;

  /// Build 13 (point #19): reports the preview's video
  /// controller to the Maker so the timeline's transport row
  /// (play / pause / stop / time / playhead) can drive the SAME
  /// player the user is watching — no second player is created.
  /// Called with the controller when a video clip's player
  /// exists, and with null when it goes away (photo-only
  /// project, clip removed, dispose).
  final void Function(VideoPlayerController? controller)?
      onPlayerController;

  /// v1.5.1 (fix #52): the project's selected GRADING effect
  /// (Library 'Effects', kind 'grade') — the media layer gets an
  /// approximate colour filter so the preview hints at the
  /// export's grade. Overlay effects cannot be previewed here
  /// (no compositor in the preview path) — the export applies
  /// them for real.
  final LibraryGrade? gradeEffect;

  @override
  State<TemplateMediaPreview> createState() => _TemplateMediaPreviewState();
}

class _TemplateMediaPreviewState extends State<TemplateMediaPreview> {
  VideoPlayerController? _controller;
  String? _videoPath;

  String? get _firstExisting {
    for (final path in widget.mediaPaths) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _syncController();
  }

  @override
  void didUpdateWidget(TemplateMediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncController();
  }

  void _syncController() {
    final first = _firstExisting;
    final videoPath =
        (first != null && !isPhotoMediaPath(first)) ? first : null;
    if (videoPath == _videoPath) return;
    _videoPath = videoPath;
    final old = _controller;
    _controller = null;
    if (old != null) {
      unawaited(old.dispose());
    }
    widget.onPlayerController?.call(null);
    if (videoPath != null) {
      final controller = VideoPlayerController.file(File(videoPath));
      _controller = controller;
      widget.onPlayerController?.call(controller);
      unawaited(() async {
        try {
          await controller.initialize();
          await controller.setLooping(true);
          await controller.setVolume(1.0);
          await controller.play();
          if (mounted) setState(() {});
        } catch (_) {
          // A broken clip file must never break the preview — the
          // plain template preview underneath stays visible.
        }
      }());
    }
  }

  @override
  void dispose() {
    final controller = _controller;
    _controller = null;
    widget.onPlayerController?.call(null);
    if (controller != null) unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final h = widget.height;
    final w = h * widget.aspectRatio;
    final landscape = widget.aspectRatio >= 1;
    final first = _firstExisting;

    // --- Main-area geometry: the SAME fractions/clamps the real
    // preview uses (see NigraanFinalPreview.build), computed from
    // the shared ParityGeometry — replicated, never re-drawn.
    final isFinal3 = preset.finalIs3Ribbon;
    final g = ParityGeometry(
      landscape ? 1920 : 1080,
      landscape ? 1080 : 1920,
      variant: isFinal3 ? ParityVariant.final3 : ParityVariant.classic2,
      overrides: widget.elementOverrides,
    );
    final mediaOv = overrideFor(widget.elementOverrides, NewsElement.media);
    final scaleW = w / (landscape ? 1920 : 1080);
    final scaleH = h / (landscape ? 1080 : 1920);
    final ribbonH = (g.ribbonH * scaleH).clamp(22.0, 200.0);
    final f3TopH = (g.f3TopH * scaleH).clamp(12.0, 200.0);
    final f3MidH = (g.f3MidH * scaleH).clamp(18.0, 200.0);
    final f3BotH = (g.f3BotH * scaleH).clamp(12.0, 200.0);
    final tickerH = (h * 0.055).clamp(26.0, 44.0);
    const gap = 6.0;
    final ltH = (h * 0.10).clamp(36.0, 200.0);
    final plateH = (h * 0.08).clamp(56.0, 120.0);

    final showTicker = !isFinal3 && preset.topRibbon.enabled;
    final showTop = isFinal3 && preset.topRibbon.enabled;
    final showUrdu = preset.urduRibbon.enabled;
    final showEnglish = preset.englishRibbon.enabled;
    final hasLowerThird = preset.showLowerThird &&
        (preset.lowerThirdTitle.trim().isNotEmpty ||
            preset.lowerThirdSubtitle.trim().isNotEmpty);
    final hasInterviewPlate =
        preset.showInterviewPlate && preset.interviewName.trim().isNotEmpty;

    final midH = isFinal3 ? f3MidH : ribbonH;
    final botH = isFinal3 ? f3BotH : ribbonH;
    final englishTop = h - botH;
    final urduTop = (showEnglish ? englishTop : h) - midH;
    final stackBelowTop = showUrdu ? urduTop : (showEnglish ? englishTop : h);
    final topStackTop = stackBelowTop - f3TopH;
    final ribbonsTop = showTop ? topStackTop : stackBelowTop;
    final lowerThirdTop = ribbonsTop - gap - ltH;
    final interviewTop =
        (hasLowerThird ? lowerThirdTop : ribbonsTop) - gap - plateH;

    // The media's bottom edge: the topmost furniture element that
    // floats over the main area (interview plate > lower third >
    // ribbon stack).
    final mediaBottom = hasInterviewPlate
        ? interviewTop
        : hasLowerThird
            ? lowerThirdTop
            : ribbonsTop;
    final mediaTop = showTicker ? tickerH : 0.0;

    // Logo notch: the block hangs into the main area above the
    // capsule, which sits on the middle ribbon.
    //
    // v1.17.0 (G4, Point #36b): the notch is now derived from
    // [ParityGeometry.logoVisible] — the SAME override-adjusted
    // rect the painter draws and the hit-test uses. The old
    // replicated math rebuilt the position from the capsule and
    // applied only the logo's dx: its dy and scale were ignored,
    // so a moved or enlarged logo slid UNDER the media layer in
    // the preview (the export was already correct — its graph
    // overlays the logo last).
    final notch = mediaLogoNotch(g: g, scaleW: scaleW, scaleH: scaleH);
    final logoTop = notch.top;
    final logoLeft = notch.left;

    final reporterOv =
        overrideFor(widget.elementOverrides, NewsElement.reporter);
    // Bug 8: a name WITHOUT a photo still renders its ribbon.
    final showReporter =
        ((widget.reporterPhotoPath != null &&
                    widget.reporterPhotoPath!.isNotEmpty) ||
                (widget.reporterName ?? '').trim().isNotEmpty) &&
            !reporterOv.hidden;
    return SizedBox(
      width: w,
      height: h,
      child: Stack(
        children: [
          NigraanFinalPreview(
            preset: preset,
            fontReady: widget.fontReady,
            height: h,
            // Landscape fix (v1.32.0): the furniture preview MUST
            // get this widget's aspect. It used to fall back to
            // the 9/16 default, so with 16:9 selected the ribbons
            // / ticker / reporter / logo rendered as a portrait
            // strip at the left of the wide canvas, black on the
            // right — while the media layer (already aspect-aware)
            // filled the landscape main area. Preview and export
            // now agree at both aspects.
            aspectRatio: widget.aspectRatio,
            elementOverrides: widget.elementOverrides,
            tickerLabel: widget.tickerLabel,
            headlineFontFamily: widget.headlineFontFamily,
            tickerFontFamily: widget.tickerFontFamily,
            headlineTextColor: widget.headlineTextColor,
            tickerTextColor: widget.tickerTextColor,
            tickerLabelColor: widget.tickerLabelColor,
            headlineShadows: widget.headlineShadows,
            tickerShadows: widget.tickerShadows,
            reporterPhotoPath: widget.reporterPhotoPath,
            reporterName: widget.reporterName,
            reporterFontFamily: widget.reporterFontFamily,
            logoRotate: widget.logoRotate,
          ),
          if (first != null && !mediaOv.hidden)
            Positioned.fill(
              child: ClipPath(
                clipper: _MainAreaClipper(
                  top: mediaTop,
                  bottom: mediaBottom,
                  notchTop: logoTop,
                  notchLeft: logoLeft,
                ),
                child: Transform.translate(
                  offset: Offset(mediaOv.dx * w, mediaOv.dy * h),
                  child: Transform.scale(
                    scale: mediaOv.scale,
                    child: _mediaLayer(first),
                  ),
                ),
              ),
            ),
          // v1.5.1 (fix #50): the Reporter block rides ABOVE the
          // media (the furniture preview underneath draws it too,
          // but the media layer would cover the part of the photo
          // that hangs into the main area — the same reason the
          // logo gets a notch). Same geometry, same widget.
          if (showReporter)
            Positioned.fromRect(
              rect: Rect.fromLTWH(
                g.reporterBlockRect.left * scaleW,
                g.reporterBlockRect.top * scaleH,
                g.reporterBlockRect.width * scaleW,
                g.reporterBlockRect.height * scaleH,
              ),
              child: ReporterOverlay(
                photoRect: Rect.fromLTWH(
                  (g.reporterPhotoRect.left -
                          g.reporterBlockRect.left) *
                      scaleW,
                  (g.reporterPhotoRect.top - g.reporterBlockRect.top) *
                      scaleH,
                  g.reporterPhotoRect.width * scaleW,
                  g.reporterPhotoRect.height * scaleH,
                ),
                plateRect: Rect.fromLTWH(
                  (g.reporterPlateRect.left -
                          g.reporterBlockRect.left) *
                      scaleW,
                  (g.reporterPlateRect.top - g.reporterBlockRect.top) *
                      scaleH,
                  g.reporterPlateRect.width * scaleW,
                  g.reporterPlateRect.height * scaleH,
                ),
                photoPath: widget.reporterPhotoPath ?? '',
                name: widget.reporterName ?? '',
                fontFamily: widget.reporterFontFamily,
              ),
            ),
          if (first != null && widget.mediaPaths.length > 1)
            Positioned(
              left: 8,
              top: mediaTop + 8,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${widget.mediaPaths.length} clips — preview of the first clip',
                  style: const TextStyle(color: Colors.white, fontSize: 10),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _mediaLayer(String path) {
    // §11 Item C: contain (Fit on) shows the whole clip;
    // cover (default) fills the frame and crops the edges.
    final fit = widget.mediaFitContain ? BoxFit.contain : BoxFit.cover;
    final Widget layer;
    if (isPhotoMediaPath(path)) {
      layer = Image.file(
        File(path),
        fit: fit,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    } else {
      final controller = _controller;
      if (controller == null || !controller.value.isInitialized) {
        return const ColoredBox(color: Color(0xFF101018));
      }
      layer = FittedBox(
        fit: fit,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: controller.value.size.width,
          height: controller.value.size.height,
          child: VideoPlayer(controller),
        ),
      );
    }
    // v1.5.1 (fix #52): a selected GRADING effect tints the
    // media through an approximate colour matrix (saturation /
    // contrast / brightness / temperature) — a preview hint of
    // the export's eq + colorbalance grade, not a pixel match.
    final grade = widget.gradeEffect;
    if (grade == null) return layer;
    return ColorFiltered(
      colorFilter: ColorFilter.matrix(gradePreviewMatrix(grade)),
      child: layer,
    );
  }
}

/// Hotfix: the notch position of the main-area clip, clamped
/// into the band [top]..[bottom] — with the range ALWAYS valid.
///
/// The clipper used to call `notchTop.clamp(top, bottom)`
/// directly. During the first layout frames (or a zero-height
/// slot) `bottom` can be 0 while `top` is still positive, so
/// the clamp range is inverted and double.clamp THROWS
/// "Invalid argument(s): 0.0" — the recurring crash-report
/// fingerprint in v1.9.0 AND v1.10.0. Here the range is
/// normalised (min/max) before clamping and NaN inputs
/// degrade to 0, so this can never throw. For every valid
/// input (top ≤ bottom, finite values) the result is exactly
/// the old clamp's result.
double safeNotchFrom({
  required double top,
  required double bottom,
  required double notchTop,
}) {
  if (top.isNaN || bottom.isNaN || notchTop.isNaN) return 0;
  final lo = top < bottom ? top : bottom;
  final hi = top < bottom ? bottom : top;
  return notchTop.clamp(lo, hi).toDouble();
}

/// The main-area L-shape: the full-width band [top]..[bottom], with
/// the logo block's rectangle (from [notchTop] down, at the right)
/// cut out so the template's logo stays visible over the media —
/// the same stacking the export renders.
class _MainAreaClipper extends CustomClipper<Path> {
  const _MainAreaClipper({
    required this.top,
    required this.bottom,
    required this.notchTop,
    required this.notchLeft,
  });

  final double top;
  final double bottom;
  final double notchTop;
  final double notchLeft;

  @override
  Path getClip(Size size) => mainAreaClipPath(
        width: size.width,
        top: top,
        bottom: bottom,
        notchTop: notchTop,
        notchLeft: notchLeft,
      );

  @override
  bool shouldReclip(_MainAreaClipper oldClipper) =>
      top != oldClipper.top ||
      bottom != oldClipper.bottom ||
      notchTop != oldClipper.notchTop ||
      notchLeft != oldClipper.notchLeft;
}

/// v1.5.0 (#33): the Final template's element rectangles in a
/// [w]x[h] preview frame, WITH the project's overrides applied —
/// the News Maker's selection / drag layer hit-tests against
/// these, so what the user grabs is exactly what the preview
/// shows. Media = the main area (frame top down to the ribbon
/// stack); headline/ticker text share their band's rect.
Map<String, Rect> finalElementRects({
  required ChannelPreset preset,
  required Map<String, ElementOverride> overrides,
  required double w,
  required double h,
}) {
  final isFinal3 = preset.finalIs3Ribbon;
  // Reference frame follows the frame's orientation (1080×1920
  // portrait, 1920×1080 landscape) — the same split
  // ParityGeometry itself uses, so drag handles land on the
  // elements the preview draws at either aspect.
  final landscape = h < w;
  final refW = landscape ? 1920.0 : 1080.0;
  final refH = landscape ? 1080.0 : 1920.0;
  final g = ParityGeometry(
    refW,
    refH,
    variant: isFinal3 ? ParityVariant.final3 : ParityVariant.classic2,
    overrides: overrides,
  );
  final sx = w / refW;
  final sy = h / refH;
  Rect scale(Rect r) =>
      Rect.fromLTWH(r.left * sx, r.top * sy, r.width * sx, r.height * sy);
  final top =
      isFinal3 ? g.f3TopStrip : Rect.fromLTWH(0, 0, refW, refH * 0.055);
  final mid = isFinal3 ? g.f3MidStrip : g.urduStrip;
  final bot = isFinal3 ? g.f3BotStrip : g.englishStrip;
  return {
    NewsElement.media: Rect.fromLTWH(0, 0, w, mid.top * sy),
    NewsElement.topRibbon: scale(top),
    NewsElement.middleRibbon: scale(mid),
    NewsElement.headlineText: scale(mid),
    NewsElement.bottomRibbon: scale(bot),
    NewsElement.tickerText: scale(bot),
    NewsElement.logo: scale(g.logoVisible),
    // v1.5.1 (fix #50): the Reporter block's hit rect (photo ∪
    // plate, overrides applied by the geometry).
    NewsElement.reporter: scale(g.reporterBlockRect),
    NewsElement.capsule: scale(g.capsule),
    NewsElement.overlay: Rect.fromLTWH(
      w - w * 0.2 - 8,
      8,
      w * 0.2,
      w * 0.2,
    ),
  };
}

/// v1.17.0 (G4, Point #36b): the logo notch rect (preview
/// pixels) for the media clip — [ParityGeometry.logoVisible]
/// scaled into the preview. ONE source for the notch: the same
/// override-adjusted rect the painter draws, so the media can
/// never cover the logo in the preview, whatever move/scale
/// overrides the user applied.
Rect mediaLogoNotch({
  required ParityGeometry g,
  required double scaleW,
  required double scaleH,
}) {
  final r = g.logoVisible;
  return Rect.fromLTWH(
    r.left * scaleW,
    r.top * scaleH,
    r.width * scaleW,
    r.height * scaleH,
  );
}

/// The main-area L-shaped clip path (see [_MainAreaClipper]):
/// the full-width band [top]..[bottom] with the logo block's
/// rectangle cut out at the right. Public so the layer-order
/// parity is unit-testable.
Path mainAreaClipPath({
  required double width,
  required double top,
  required double bottom,
  required double notchTop,
  required double notchLeft,
}) {
  final notchFrom =
      safeNotchFrom(top: top, bottom: bottom, notchTop: notchTop);
  return Path()
    ..moveTo(0, top)
    ..lineTo(width, top)
    ..lineTo(width, notchFrom)
    ..lineTo(notchLeft, notchFrom)
    ..lineTo(notchLeft, bottom)
    ..lineTo(0, bottom)
    ..close();
}
