/// 3D LOGO IMPORT — generic auto-detect + auto-segment (v1.32.0).
///
/// The user imports ANY logo (a photo from the gallery) and the
/// system immediately:
///   1. removes the background — a solid border colour (green
///      screen included) is keyed out instantly with the app's
///      own border sampling; anything else goes through the
///      BiRefNet background remover that already lives in the
///      app, off the UI thread; when neither works the logo is
///      used as-is and the result says so honestly;
///   2. detects the logo's parts GENERICALLY — no logo is
///      special-cased and no part count is hardcoded. Parts are
///      found by colour: the distinct saturated hues of the
///      logo become parts (a blue block, a red block, a gold
///      frame, ...), low-saturation pixels (white text, cream
///      badges, black letters) join the part of their row band,
///      and a big low-saturation element that sticks out past
///      its band (e.g. a badge hanging below its panel) becomes
///      its own part. Letters of one word join into a single
///      word part (UTV — not U, T, V as three parts — while
///      News and HD stay separate parts): the word grouping.
///      Circles, cubes, badges — anything made of pixels —
///      are found the same way, because the method reads
///      pixels, never shapes. When colour finds fewer than
///      2 parts (a one-colour or grey logo) the proven
///      box proposal ([proposeLogoBoxes] — connected regions +
///      word rule + container rule) takes over as the fallback.
///   3. hands back [LogoPart]s (the app's own parts model, so
///      the existing parts painter, export frames and the paid
///      save all work unchanged) over the keyed master file.
///
/// The Pehchan Digital TV logo (blue "Pehchan", red "Digital",
/// cream "TV" badge, green background) was only the example
/// that drove this design — nothing in here knows about it.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../news/logo_parts.dart';
import '../services/logo_key_service.dart';
import '../services/model_pack_service.dart';
import '../services/onnx_isolate.dart';

/// Longest edge an imported logo is processed at — the same
/// 2048 px memory guard the reporter background remover uses,
/// so a 12 MP camera photo can never kill the app here.
const int kLogo3dImportMaxEdge = 2048;

/// Most parts the generic detector returns for any logo.
const int kLogo3dImportMaxParts = 12;

/// Working resolution for detection (the same cap
/// [proposeLogoBoxes] uses — detection is geometry, not
/// pixels, so 256 px is plenty and keeps it instant).
const int kLogo3dDetectMaxSide = 256;

/// Default hue-peak share: a colour must own at least this
/// share of the logo's saturated pixels to become its own
/// part. Below it, its pixels join the nearest big colour
/// (a thin gold outline joins its panel instead of becoming
/// a frame part of its own).
const double kLogo3dMinPeakShareDefault = 0.04;

/// "More parts" re-detect: thinner colours count as parts.
const double kLogo3dMinPeakShareMore = 0.02;

/// "Fewer parts" re-detect: only the big colours count.
const double kLogo3dMinPeakShareFewer = 0.08;

/// One detected part: its box over the master, the colour
/// that defines it (ARGB, for the UI swatch) and its share
/// of the logo's opaque pixels.
class Logo3dDetectedPart {
  const Logo3dDetectedPart({
    required this.box,
    required this.colorArgb,
    required this.share,
  });

  final LogoBox box;

  /// Dominant colour of the part (null = could not be read).
  final int? colorArgb;

  /// Fraction of the logo's opaque pixels in this part.
  final double share;
}

/// WORD GROUPING: the letters of one word are separate
/// connected components (U, T, V) but the user means ONE part
/// ("UTV" — while "News" and "HD" stay separate parts). The
/// old word rule only joined small glyphs (≤35% of the
/// frame), so big display letters were suggested as separate
/// parts — the "completely different" suggestion.
///
/// Two neighbouring parts (left to right) join into one word
/// when ALL of these hold: they share a text line (vertical
/// overlap ≥ half the smaller height), their heights are
/// close (within 25%), the gap between them is tight (≤20%
/// of their height), and BOTH are letter-like — taller than
/// wide, and not a solid block (fill ≤ 0.90: a panel or a
/// badge fills its box, a letter leaves its corners empty).
/// A row of spaced shapes (circles with wide gaps) fails the
/// gap test; a strip or badge fails the taller-than-wide
/// test — so only real word letters group.
///
/// [fills] parallels [boxes]: each part's opaque pixels over
/// its box area. [width]/[height] are the working
/// resolution — the gap test is done in pixels, because the
/// boxes are fractions of two different axes (a 12 px gap
/// in a 300 px-wide image is not the same fraction as a
/// 48 px height in a 120 px-tall one). Returns groups of
/// indices (a group of one = a part on its own).
List<List<int>> _groupWordPartIndices({
  required List<LogoBox> boxes,
  required List<double> fills,
  required int width,
  required int height,
}) {
  // 1. Bands: parts are grouped by text line FIRST — a part
  // in another band (the NEWS strip below the UTV letters)
  // must never break the word chain of the band above it.
  // A part joins a band when it overlaps the band's running
  // union box vertically by at least half its smaller
  // height.
  final byTop = List<int>.generate(boxes.length, (i) => i)
    ..sort((a, b) => boxes[a].centreY.compareTo(boxes[b].centreY));
  final bands = <List<int>>[];
  final bandUnions = <LogoBox>[];
  for (final i in byTop) {
    final box = boxes[i];
    var placed = false;
    for (var b = 0; b < bands.length; b++) {
      final union = bandUnions[b];
      final overlapY =
          math.min(box.bottom, union.bottom) - math.max(box.y, union.y);
      if (overlapY >= 0.5 * math.min(box.h, union.h)) {
        bands[b].add(i);
        bandUnions[b] = union.union(box);
        placed = true;
        break;
      }
    }
    if (!placed) {
      bands.add([i]);
      bandUnions.add(box);
    }
  }
  // 2. Within each band, left to right: a part joins the
  // running word when it sits close beside the previous
  // letter, at a similar height, and both are letter-like.
  final groups = <List<int>>[];
  for (final band in bands) {
    final inBand = [...band]
      ..sort((a, b) => boxes[a].x.compareTo(boxes[b].x));
    var current = <int>[];
    LogoBox? lastBox;
    double? lastFill;
    for (final i in inBand) {
      final box = boxes[i];
      final fill = fills[i];
      var joins = false;
      if (lastBox != null && lastFill != null) {
        final maxH = math.max(box.h, lastBox.h);
        // Gap and height in PIXELS (see the doc comment).
        final gapPx = (box.x - lastBox.right) * width;
        joins = (maxH - math.min(box.h, lastBox.h)) <= 0.25 * maxH &&
            gapPx <= 0.20 * maxH * height &&
            box.h > box.w &&
            lastBox.h > lastBox.w &&
            fill <= 0.90 &&
            lastFill <= 0.90;
      }
      if (joins) {
        current.add(i);
      } else {
        if (current.isNotEmpty) groups.add(current);
        current = [i];
      }
      lastBox = box;
      lastFill = fill;
    }
    if (current.isNotEmpty) groups.add(current);
  }
  return groups;
}

/// The fraction of [box]'s area that is opaque in [pixels]
/// (RGBA at [width]×[height]) — 1.0 is a solid block (a
/// panel, a badge); a letter leaves its box corners empty.
double _fillOfBox({
  required Uint8List pixels,
  required int width,
  required int height,
  required LogoBox box,
}) {
  final x0 = (box.x * width).floor().clamp(0, width - 1);
  final x1 = ((box.x + box.w) * width).ceil().clamp(0, width);
  final y0 = (box.y * height).floor().clamp(0, height - 1);
  final y1 = ((box.y + box.h) * height).ceil().clamp(0, height);
  var opaque = 0;
  var total = 0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      total++;
      if (pixels[(y * width + x) * 4 + 3] >= 128) opaque++;
    }
  }
  return total > 0 ? opaque / total : 0;
}

/// Detects the parts of a logo GENERICALLY from its pixels.
///
/// [rgba] is the logo's raw RGBA (row-major). When
/// [keyedRgba] is given it is the same image with the
/// background already removed — the colour path reads its
/// alpha directly and never re-keys (re-keying a keyed image
/// would eat dark pixels: transparent border pixels read as
/// black). The [proposeLogoBoxes] fallback always runs on
/// the ORIGINAL [rgba] (it does its own keying).
///
/// Returns the parts in layer order (largest first). Never
/// throws on bad input — empty or tiny images read as no
/// parts.
List<Logo3dDetectedPart> detectLogoParts({
  required Uint8List rgba,
  Uint8List? keyedRgba,
  required int width,
  required int height,
  int maxParts = kLogo3dImportMaxParts,
  double minPeakShare = kLogo3dMinPeakShareDefault,
  // Border-keying tolerance (the Logo tab's Keying mazbooti
  // slider drives it through the suggest path; the default
  // 42 is the exact tolerance detection always used).
  double keyTolerance = 42,
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return const [];
  }
  final int cap = maxParts < 1 ? 1 : maxParts;
  // --- Working resolution (nearest-neighbour downscale). ---
  const maxSide = kLogo3dDetectMaxSide;
  var scale = 1;
  while ((width / scale) > maxSide || (height / scale) > maxSide) {
    scale++;
  }
  final w = (width / scale).ceil();
  final h = (height / scale).ceil();
  Uint8List downscale(Uint8List src) {
    final out = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final sx = (x * scale).clamp(0, width - 1);
        final sy = (y * scale).clamp(0, height - 1);
        final si = (sy * width + sx) * 4;
        final di = (y * w + x) * 4;
        out[di] = src[si];
        out[di + 1] = src[si + 1];
        out[di + 2] = src[si + 2];
        out[di + 3] = src[si + 3];
      }
    }
    return out;
  }

  final Uint8List work = keyedRgba != null
      ? downscale(keyedRgba)
      : keyLogoBackgroundRgba(
          rgba: downscale(rgba),
          width: w,
          height: h,
          tolerance: keyTolerance,
        );
  // --- Opaque mask. ---
  final opaque = Uint8List(w * h);
  var opaqueCount = 0;
  for (var i = 0; i < w * h; i++) {
    if (work[i * 4 + 3] >= 128) {
      opaque[i] = 1;
      opaqueCount++;
    }
  }
  if (opaqueCount < 16) return const [];

  // --- Hue histogram of the saturated pixels. ---
  const bins = 36;
  final binCount = List<int>.filled(bins, 0);
  var satCount = 0;
  // Per-pixel hue (degrees, -1 = not saturated) and the
  // low-saturation flag, kept for the assignment below.
  final hueOf = Float32List(w * h)..fillRange(0, w * h, -1);
  final lowSat = Uint8List(w * h);
  for (var i = 0; i < w * h; i++) {
    if (opaque[i] == 0) continue;
    final o = i * 4;
    final r = work[o] / 255.0;
    final g = work[o + 1] / 255.0;
    final b = work[o + 2] / 255.0;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    if (mx <= 0.15) {
      lowSat[i] = 1;
      continue;
    }
    final sat = (mx - mn) / mx;
    if (sat <= 0.25) {
      lowSat[i] = 1;
      continue;
    }
    final delta = mx - mn;
    double hue;
    if (mx == r) {
      hue = 60 * (g - b) / delta;
    } else if (mx == g) {
      hue = 60 * (2 + (b - r) / delta);
    } else {
      hue = 60 * (4 + (r - g) / delta);
    }
    if (hue < 0) hue += 360;
    hueOf[i] = hue;
    binCount[(hue ~/ 10).clamp(0, bins - 1)]++;
    satCount++;
  }

  List<LogoBox> fallbackBoxes() {
    final boxes = proposeLogoBoxes(
      rgba: rgba,
      width: width,
      height: height,
      maxBoxes: cap,
      keyTolerance: keyTolerance,
    );
    return boxes;
  }

  List<Logo3dDetectedPart> partsFromBoxes(
    List<LogoBox> boxes,
    Uint8List pixels,
  ) {
    // Word grouping applies to the fallback too: a
    // one-colour wordmark's letters join into one word part
    // instead of being suggested letter by letter.
    var grouped = boxes;
    if (boxes.length > 1) {
      final fills = <double>[
        for (final box in boxes)
          _fillOfBox(pixels: pixels, width: w, height: h, box: box),
      ];
      final groups = _groupWordPartIndices(
        boxes: boxes,
        fills: fills,
        width: w,
        height: h,
      );
      if (groups.length < boxes.length) {
        grouped = [
          for (final group in groups)
            group.fold<LogoBox>(
              boxes[group.first],
              (box, i) => box.union(boxes[i]),
            ),
        ];
      }
    }
    final out = <Logo3dDetectedPart>[];
    for (final box in grouped) {
      final crop = cropLogoBoxRgba(
        rgba: pixels,
        width: w,
        height: h,
        box: box,
      );
      final share =
          opaqueCount > 0 ? crop.pixelCount / opaqueCount : 0.0;
      out.add(Logo3dDetectedPart(
        box: box,
        colorArgb: crop.pixelCount > 0
            ? dominantLogoColorArgb(crop.rgba)
            : null,
        share: share,
      ));
    }
    return out;
  }

  if (satCount < 16) {
    // No colour to split on (a grey / one-tone logo) — the
    // box proposal is the honest fallback.
    return partsFromBoxes(fallbackBoxes(), work);
  }

  // --- Hue peaks: bins that beat both neighbours and own
  // at least [minPeakShare] of the saturated pixels. Peaks
  // closer than 30° merge into the bigger one. ---
  final minPeak = math.max(8, (satCount * minPeakShare).ceil());
  final peakBins = <int>[];
  for (var b = 0; b < bins; b++) {
    final c = binCount[b];
    if (c < minPeak) continue;
    final left = binCount[(b - 1 + bins) % bins];
    final right = binCount[(b + 1) % bins];
    if (c >= left && c >= right) peakBins.add(b);
  }
  if (peakBins.isEmpty) {
    return partsFromBoxes(fallbackBoxes(), work);
  }
  peakBins.sort((a, b) => binCount[b].compareTo(binCount[a]));
  final peaks = <double>[];
  for (final b in peakBins) {
    final centre = b * 10.0 + 5.0;
    var tooClose = false;
    for (final kept in peaks) {
      var d = (centre - kept).abs();
      if (d > 180) d = 360 - d;
      if (d < 30) {
        tooClose = true;
        break;
      }
    }
    if (!tooClose) peaks.add(centre);
    if (peaks.length >= 6) break;
  }
  if (peaks.isEmpty) {
    return partsFromBoxes(fallbackBoxes(), work);
  }

  // --- Assign every opaque pixel to a peak. Saturated
  // pixels go to the nearest hue; low-saturation pixels
  // (white text, cream badges, black letters) go to the
  // part of their row band — the saturated colour that
  // dominates their row (nearest row with one, when their
  // own row has none; the biggest part when no row has one).
  // ---
  final groupOf = Int32List(w * h)..fillRange(0, w * h, -1);
  final rowMajority = List<int>.filled(h, -1);
  for (var y = 0; y < h; y++) {
    final counts = List<int>.filled(peaks.length, 0);
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (opaque[i] == 0 || hueOf[i] < 0) continue;
      var best = 0;
      var bestD = 360.0;
      for (var g = 0; g < peaks.length; g++) {
        var d = (hueOf[i] - peaks[g]).abs();
        if (d > 180) d = 360 - d;
        if (d < bestD) {
          bestD = d;
          best = g;
        }
      }
      groupOf[i] = best;
      counts[best]++;
    }
    var maj = -1;
    var majCount = 0;
    for (var g = 0; g < peaks.length; g++) {
      if (counts[g] > majCount) {
        majCount = counts[g];
        maj = g;
      }
    }
    rowMajority[y] = maj;
  }
  // Biggest group (the fallback for rows with no colour).
  final groupSize = List<int>.filled(peaks.length, 0);
  for (var i = 0; i < w * h; i++) {
    if (groupOf[i] >= 0) groupSize[groupOf[i]]++;
  }
  var biggestGroup = 0;
  for (var g = 1; g < peaks.length; g++) {
    if (groupSize[g] > groupSize[biggestGroup]) biggestGroup = g;
  }
  int groupForRow(int y) {
    if (rowMajority[y] >= 0) return rowMajority[y];
    for (var d = 1; d < h; d++) {
      if (y - d >= 0 && rowMajority[y - d] >= 0) {
        return rowMajority[y - d];
      }
      if (y + d < h && rowMajority[y + d] >= 0) {
        return rowMajority[y + d];
      }
    }
    return biggestGroup;
  }

  for (var i = 0; i < w * h; i++) {
    if (opaque[i] == 0 || groupOf[i] >= 0) continue;
    groupOf[i] = groupForRow(i ~/ w);
  }

  // --- Connected components per group (4-connectivity).
  // EVERY component is a part of its own — two same-colour
  // circles are two parts, not one box spanning both. Inside
  // one component the low-saturation pixels (white text,
  // cream badges, black letters) can SPLIT OFF as their own
  // part — but only as CONNECTED low components: when one
  // low component is big (≥2% of the logo) AND sticks out
  // past the component's SATURATED box by more than 2% of
  // the frame on any side, it becomes a part — that is how
  // a badge hanging below its panel (or a circle sitting on
  // top) is found as a separate element instead of being
  // swallowed by the band it overlaps. Text inside a panel
  // never splits off: it stays inside the saturated box, so
  // it rides with its panel.
  // ---
  final compBoxes = <LogoBox>[];
  final compShares = <double>[];
  final promoted = <bool>[];
  final minComponent =
      math.max(4, (opaqueCount * 0.0005).ceil());
  final minPromote = math.max(4, (opaqueCount * 0.02).ceil());
  final compId = Int32List(w * h)..fillRange(0, w * h, -1);
  final lowSeen = Int32List(w * h)..fillRange(0, w * h, -1);
  final queue = <int>[];
  var nextCompId = 0;
  LogoBox boxOf(int minX, int minY, int maxX, int maxY) => LogoBox(
        x: minX / w,
        y: minY / h,
        w: (maxX - minX + 1) / w,
        h: (maxY - minY + 1) / h,
      ).pad(0.006);
  for (var start = 0; start < w * h; start++) {
    if (opaque[start] == 0 || compId[start] != -1) continue;
    final g = groupOf[start];
    if (g < 0) continue;
    final id = nextCompId++;
    var size = 0;
    var minX = w, minY = h, maxX = -1, maxY = -1;
    var sMinX = w, sMinY = h, sMaxX = -1, sMaxY = -1;
    queue
      ..clear()
      ..add(start);
    compId[start] = id;
    while (queue.isNotEmpty) {
      final cur = queue.removeLast();
      size++;
      final cx = cur % w, cy = cur ~/ w;
      if (cx < minX) minX = cx;
      if (cx > maxX) maxX = cx;
      if (cy < minY) minY = cy;
      if (cy > maxY) maxY = cy;
      if (lowSat[cur] == 0) {
        if (cx < sMinX) sMinX = cx;
        if (cx > sMaxX) sMaxX = cx;
        if (cy < sMinY) sMinY = cy;
        if (cy > sMaxY) sMaxY = cy;
      }
      for (final (nx, ny) in [
        (cx - 1, cy),
        (cx + 1, cy),
        (cx, cy - 1),
        (cx, cy + 1),
      ]) {
        if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
        final ni = ny * w + nx;
        if (opaque[ni] == 0 || compId[ni] != -1) continue;
        if (groupOf[ni] != g) continue;
        compId[ni] = id;
        queue.add(ni);
      }
    }
    if (size < minComponent) continue;
    final hasSat = sMaxX >= 0;
    // Kept box: the saturated box, extended by the low
    // components that stay (small ones, or ones inside the
    // saturated box — the panel's text rides with it).
    var kMinX = hasSat ? sMinX : minX;
    var kMinY = hasSat ? sMinY : minY;
    var kMaxX = hasSat ? sMaxX : maxX;
    var kMaxY = hasSat ? sMaxY : maxY;
    var keptSize = size;
    // Pass 2: connected low components inside this one.
    for (var y = minY; y <= maxY; y++) {
      for (var x = minX; x <= maxX; x++) {
        final i = y * w + x;
        if (compId[i] != id || lowSat[i] == 0 || lowSeen[i] == id) {
          continue;
        }
        var lSize = 0;
        var lMinX = w, lMinY = h, lMaxX = -1, lMaxY = -1;
        queue
          ..clear()
          ..add(i);
        lowSeen[i] = id;
        while (queue.isNotEmpty) {
          final cur = queue.removeLast();
          lSize++;
          final cx = cur % w, cy = cur ~/ w;
          if (cx < lMinX) lMinX = cx;
          if (cx > lMaxX) lMaxX = cx;
          if (cy < lMinY) lMinY = cy;
          if (cy > lMaxY) lMaxY = cy;
          for (final (nx, ny) in [
            (cx - 1, cy),
            (cx + 1, cy),
            (cx, cy - 1),
            (cx, cy + 1),
          ]) {
            if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
            final ni = ny * w + nx;
            if (compId[ni] != id || lowSat[ni] == 0) continue;
            if (lowSeen[ni] == id) continue;
            lowSeen[ni] = id;
            queue.add(ni);
          }
        }
        final sticksOut = hasSat &&
            lSize >= minPromote &&
            (lMinX < sMinX - (0.02 * w).round() ||
                lMaxX > sMaxX + (0.02 * w).round() ||
                lMinY < sMinY - (0.02 * h).round() ||
                lMaxY > sMaxY + (0.02 * h).round());
        if (sticksOut) {
          // The badge: its own part, painted above the panel.
          // The container rule must never eat it, even though
          // most of it overlaps the panel it hangs from.
          compBoxes.add(boxOf(lMinX, lMinY, lMaxX, lMaxY));
          compShares.add(lSize / opaqueCount);
          promoted.add(true);
          keptSize -= lSize;
        } else {
          if (lMinX < kMinX) kMinX = lMinX;
          if (lMaxX > kMaxX) kMaxX = lMaxX;
          if (lMinY < kMinY) kMinY = lMinY;
          if (lMaxY > kMaxY) kMaxY = lMaxY;
        }
      }
    }
    compBoxes.add(boxOf(kMinX, kMinY, kMaxX, kMaxY));
    compShares.add(keptSize / opaqueCount);
    promoted.add(false);
  }

  // Fewer than 2 components → the colour path has nothing
  // to split; the box proposal is the honest fallback.
  if (compBoxes.length < 2) {
    return partsFromBoxes(fallbackBoxes(), work);
  }
  // The merge works on the non-promoted boxes only;
  // promoted parts (badges) join after it, above the rest,
  // and are never eaten by the container rule.
  var boxes = <LogoBox>[];
  var shares = <double>[];
  final promotedBoxes = <LogoBox>[];
  final promotedShares = <double>[];
  for (var i = 0; i < compBoxes.length; i++) {
    if (promoted[i]) {
      promotedBoxes.add(compBoxes[i]);
      promotedShares.add(compShares[i]);
    } else {
      boxes.add(compBoxes[i]);
      shares.add(compShares[i]);
    }
  }
  // Container rule (same as proposeLogoBoxes): a box ≥80%
  // inside another (non-frame) box merges into it. A
  // frame-sized box (≥80% of the opaque extent in both
  // axes — a full outline around the logo) is never
  // consumed, and never absorbs another box.
  var oMinX = w, oMinY = h, oMaxX = -1, oMaxY = -1;
  for (var i = 0; i < w * h; i++) {
    if (opaque[i] == 0) continue;
    final x = i % w, y = i ~/ w;
    if (x < oMinX) oMinX = x;
    if (x > oMaxX) oMaxX = x;
    if (y < oMinY) oMinY = y;
    if (y > oMaxY) oMaxY = y;
  }
  final opaqueW = (oMaxX - oMinX + 1) / w;
  final opaqueH = (oMaxY - oMinY + 1) / h;
  bool isFrame(LogoBox b) =>
      b.w >= 0.8 * opaqueW && b.h >= 0.8 * opaqueH;
  var changed = true;
  while (changed) {
    changed = false;
    outer:
    for (var i = 0; i < boxes.length; i++) {
      if (isFrame(boxes[i])) continue;
      for (var j = 0; j < boxes.length; j++) {
        if (i == j || isFrame(boxes[j])) continue;
        if (boxes[i].coveredFractionBy(boxes[j]) >= 0.8) {
          boxes.removeAt(i);
          shares.removeAt(i);
          changed = true;
          break outer;
        }
      }
    }
  }
  if (boxes.length + promotedBoxes.length < 2) {
    return partsFromBoxes(fallbackBoxes(), work);
  }
  // WORD GROUPING: letters of one word (U, T, V) become one
  // word part ("UTV") instead of three letter parts. Fill
  // comes from the share: pixels over the box's pixel area.
  final fills = <double>[
    for (var i = 0; i < boxes.length; i++)
      shares[i] * opaqueCount / (boxes[i].w * w * boxes[i].h * h),
  ];
  final wordGroups = _groupWordPartIndices(
    boxes: boxes,
    fills: fills,
    width: w,
    height: h,
  );
  if (wordGroups.length < boxes.length) {
    final groupedBoxes = <LogoBox>[];
    final groupedShares = <double>[];
    for (final group in wordGroups) {
      var box = boxes[group.first];
      var share = 0.0;
      for (final i in group) {
        box = box.union(boxes[i]);
        share += shares[i];
      }
      groupedBoxes.add(box);
      groupedShares.add(share);
    }
    boxes = groupedBoxes;
    shares = groupedShares;
  }
  // Promoted parts join after the merge, above the rest.
  boxes = [...boxes, ...promotedBoxes];
  shares = [...shares, ...promotedShares];
  // Largest first (back to front); cap.
  final order = List<int>.generate(boxes.length, (i) => i)
    ..sort((a, b) => boxes[b].area.compareTo(boxes[a].area));
  boxes = [for (final i in order) boxes[i]];
  shares = [for (final i in order) shares[i]];
  if (boxes.length > cap) {
    boxes = boxes.sublist(0, cap);
    shares = shares.sublist(0, cap);
  }
  // Colours: dominant colour of each part's crop.
  final out = <Logo3dDetectedPart>[];
  for (var i = 0; i < boxes.length; i++) {
    final crop = cropLogoBoxRgba(
      rgba: work,
      width: w,
      height: h,
      box: boxes[i],
    );
    out.add(Logo3dDetectedPart(
      box: boxes[i],
      colorArgb: crop.pixelCount > 0
          ? dominantLogoColorArgb(crop.rgba)
          : null,
      share: shares[i],
    ));
  }
  return out;
}

/// Builds the default [LogoPart]s for detected [parts] —
/// every part spins continuously (clockwise, 6 s per turn,
/// flat style) until the user says otherwise in the setup
/// prompt. Names are "Part 1..N" (the existing parts
/// convention); the master file is shared by all parts.
List<LogoPart> logoPartsFromDetected({
  required String sourcePath,
  required List<Logo3dDetectedPart> parts,
}) => [
      for (var i = 0; i < parts.length; i++)
        LogoPart(
          id: 'part$i',
          name: 'Part ${i + 1}',
          sourcePath: sourcePath,
          box: parts[i].box,
        ),
    ];

/// The user's answer to the setup prompt shown right after
/// detection — asked BEFORE the options panel opens, so the
/// panel starts from the user's own choice, not a guess.
enum Logo3dSpinChoice { all, none, perPart }

class Logo3dSetupChoice {
  const Logo3dSetupChoice({
    required this.spin,
    required this.direction,
  });

  /// Which parts spin continuously.
  final Logo3dSpinChoice spin;

  /// 'cw' or 'ccw' for the parts that spin.
  final String direction;

  static const Logo3dSetupChoice defaults =
      Logo3dSetupChoice(spin: Logo3dSpinChoice.all, direction: 'cw');
}

/// Applies a setup [choice] to [parts] (pure): "all" spins
/// every part, "none" holds every part still, "perPart"
/// holds every part still too — the user then switches each
/// part on by hand in the panel. Direction applies to the
/// parts that spin.
List<LogoPart> applySetupChoice(
  List<LogoPart> parts,
  Logo3dSetupChoice choice,
) {
  final spin = choice.spin == Logo3dSpinChoice.all;
  return [
    for (final part in parts)
      part.copyWith(rotate: spin, direction: choice.direction),
  ];
}

/// How the background was removed (reported honestly).
enum Logo3dBackgroundMethod { chroma, birefnet, asIs }

/// The result of a 3D logo import.
class Logo3dImportResult {
  const Logo3dImportResult({
    required this.masterFile,
    required this.pickedPath,
    required this.masterImage,
    required this.parts,
    required this.detected,
    required this.backgroundMethod,
    required this.backgroundNote,
  });

  /// The keyed master PNG (temp file — the host copies it
  /// into news_logos when the user saves as a template).
  final File masterFile;

  /// The original picked file (for "More"/"Fewer parts"
  /// re-detection — the raw pixels are re-read from it).
  final String pickedPath;

  /// The decoded keyed master (for the preview).
  final ui.Image masterImage;

  /// The detected parts with default settings.
  final List<LogoPart> parts;

  /// The raw detection (boxes + colours + shares).
  final List<Logo3dDetectedPart> detected;

  /// Which background removal ran.
  final Logo3dBackgroundMethod backgroundMethod;

  /// One honest line about the background, shown in the UI.
  final String backgroundNote;
}

/// Imports a 3D logo: pick → downscale → background removal
/// → detect parts. Returns null when the user cancels the
/// picker or the file cannot be decoded. Throws a [StateError]
/// with a user-readable reason when the background removal
/// or the detection itself fails — the caller shows it.
///
/// [onStage] reports progress ("Picking…", "Removing
/// background…", "Detecting parts…"); [onPackProgress]
/// reports the BiRefNet download (0..1) when it runs.
class Logo3dImport {
  Logo3dImport._();

  static Future<Logo3dImportResult?> pickAndImport({
    required void Function(String stage) onStage,
    void Function(double progress)? onPackProgress,
  }) async {
    onStage('Picking a logo…');
    final picked = await FilePicker.pickFiles(type: FileType.image);
    if (picked.isEmpty || picked.first.path == null) return null;
    final pickedFile = File(picked.first.path!);
    final bytes = await pickedFile.readAsBytes();
    img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw StateError('That file could not be read as an image.');
    }
    // Memory guard: cap the long edge at 2048 px.
    final longest = math.max(decoded.width, decoded.height);
    if (longest > kLogo3dImportMaxEdge) {
      final ratio = kLogo3dImportMaxEdge / longest;
      decoded = img.copyResize(
        decoded,
        width: (decoded.width * ratio).round(),
        height: (decoded.height * ratio).round(),
        interpolation: img.Interpolation.cubic,
      );
    }
    final int w = decoded.width;
    final int h = decoded.height;
    final Uint8List rgba =
        decoded.getBytes(order: img.ChannelOrder.rgba);

    onStage('Removing background…');
    Uint8List keyedRgba = rgba;
    var method = Logo3dBackgroundMethod.asIs;
    var note = 'Background kept as-is.';
    // 1. Chroma key first: a solid border colour (a green
    // screen included) keys out instantly, no download.
    final border = LogoKeyService.sampleBorderColor(rgba, w, h);
    if (border != null && border.solidity >= LogoKeyDetection.minSolidity) {
      keyedRgba = LogoKeyService.keyOutColor(
        rgba,
        w,
        h,
        keyArgb: border.argb,
        tolerance: 0.12,
      );
      method = Logo3dBackgroundMethod.chroma;
      note = 'Background removed (solid colour).';
    } else {
      // 2. BiRefNet (the app's own background remover),
      // off the UI thread. Fail-soft: a missing pack or a
      // failed run leaves the logo as-is.
      final ready = await ModelPackService.instance.ensurePack(
        'birefnet_fp16',
        onProgress: onPackProgress,
      );
      if (ready) {
        final pngBytes = img.encodePng(decoded);
        final cutout = await runOnnxOpOffThread(
          op: kOnnxOpMatteBiref,
          packId: 'birefnet_fp16',
          inputBytes: pngBytes,
        );
        if (cutout != null) {
          final cut = img.decodeImage(cutout);
          if (cut != null && cut.width == w && cut.height == h) {
            keyedRgba = cut.getBytes(order: img.ChannelOrder.rgba);
            method = Logo3dBackgroundMethod.birefnet;
            note = 'Background removed (AI).';
          }
        }
      }
    }

    // Master file: the keyed image as a PNG in temp.
    final keyedImage = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: keyedRgba.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final tempDir = await getTemporaryDirectory();
    final masterFile = File(
      p.join(
        tempDir.path,
        'logo_3d_import_${DateTime.now().millisecondsSinceEpoch}.png',
      ),
    );
    await masterFile.writeAsBytes(img.encodePng(keyedImage));

    onStage('Detecting parts…');
    final detected = detectLogoParts(
      rgba: rgba,
      keyedRgba: keyedRgba,
      width: w,
      height: h,
    );
    final ui.Image masterUiImage;
    {
      final codec = await ui.instantiateImageCodec(
        img.encodePng(keyedImage),
      );
      final frame = await codec.getNextFrame();
      masterUiImage = frame.image;
      codec.dispose();
    }
    final parts = logoPartsFromDetected(
      sourcePath: masterFile.path,
      parts: detected,
    );
    return Logo3dImportResult(
      masterFile: masterFile,
      pickedPath: pickedFile.path,
      masterImage: masterUiImage,
      parts: parts,
      detected: detected,
      backgroundMethod: method,
      backgroundNote: note,
    );
  }

  /// Re-runs detection on an already-imported logo with a
  /// different peak share ("More parts" / "Fewer parts"):
  /// the raw pixels come from the picked file, the keyed
  /// pixels from the master file. Returns fresh default
  /// parts AND the raw detection (for the chips), or null
  /// when either file cannot be decoded. The caller
  /// re-applies the user's setup choice.
  static Future<
      ({
        List<LogoPart> parts,
        List<Logo3dDetectedPart> detected,
      })?> redetectFromFiles({
    required String pickedPath,
    required String masterPath,
    required double minPeakShare,
  }) async {
    final raw = await File(pickedPath).readAsBytes();
    final rawDecoded = img.decodeImage(raw);
    final masterBytes = await File(masterPath).readAsBytes();
    final masterDecoded = img.decodeImage(masterBytes);
    if (rawDecoded == null || masterDecoded == null) return null;
    final w = rawDecoded.width;
    final h = rawDecoded.height;
    final detected = detectLogoParts(
      rgba: rawDecoded.getBytes(order: img.ChannelOrder.rgba),
      keyedRgba:
          masterDecoded.getBytes(order: img.ChannelOrder.rgba),
      width: w,
      height: h,
      minPeakShare: minPeakShare,
    );
    return (
      parts: logoPartsFromDetected(
        sourcePath: masterPath,
        parts: detected,
      ),
      detected: detected,
    );
  }
}
