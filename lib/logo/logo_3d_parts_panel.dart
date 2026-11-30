/// 3D LOGO IMPORT — the parts panel + the setup prompt
/// (v1.32.0).
///
/// Two rules drive this file:
///   1. ASK FIRST: after detection the user is asked how
///      they want the logo set up (which parts spin, which
///      stay still, which way) — [Logo3dSetupPrompt] — and
///      only then do the options open, starting from their
///      choice.
///   2. ONE LAYOUT, NO SCROLL: [Logo3dPartsPanel] shows
///      EVERY part's controls in one fixed panel — part
///      strip, animation mode, rotate, move, scale, spin,
///      style/motion, layer, save — without the user having
///      to scroll down to find an option. The panel is a plain
///      Column (no ScrollView anywhere); its height is fixed
///      by its content and verified by widget test.
///
/// The panel edits [LogoPart]s (the app's own parts model)
/// and the big preview above it paints them with the same
/// [LogoPartsService.paintParts] the export frames use —
/// preview ≡ export by construction. Saving goes through
/// the host's existing paid parts-save flow (unchanged
/// price/validity); this file only asks the host to run it.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../news/logo_parts.dart';
import '../services/logo_parts_service.dart';
import 'logo_3d_import.dart';

/// Compact text-button style for the panel's small action
/// buttons (Fewer/More, Split/Merge/Delete): small padding
/// and a shrink-wrapped tap target, so the rows fit on a
/// narrow phone without overflowing.
final ButtonStyle _compactTextButtonStyle = TextButton.styleFrom(
  padding: const EdgeInsets.symmetric(horizontal: 8),
  minimumSize: const Size(0, 32),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// The parts-animation preview painter: paints [parts] over
/// [master] at loop time [tSec] with the same painter the
/// export frames use ([LogoPartsService.paintParts]).
class Logo3dPartsPreviewPainter extends CustomPainter {
  Logo3dPartsPreviewPainter({
    required this.master,
    required this.parts,
    required this.tSec,
    this.scene,
  });

  final ui.Image? master;
  final List<LogoPart> parts;
  final double tSec;
  final LogoPartsScene? scene;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    LogoPartsService.paintParts(
      canvas,
      size,
      parts,
      master,
      tSec,
      scene: scene,
    );
  }

  @override
  bool shouldRepaint(Logo3dPartsPreviewPainter old) =>
      old.master != master ||
      old.parts != parts ||
      old.tSec != tSec ||
      old.scene != scene;
}

/// The setup prompt shown right after detection: "Found N
/// parts — how do you want to set this logo up?" The user
/// picks which parts spin (all / none / per part) and the
/// direction; the panel then opens from that choice.
class Logo3dSetupPrompt extends StatefulWidget {
  const Logo3dSetupPrompt({
    super.key,
    required this.detected,
    required this.backgroundNote,
  });

  final List<Logo3dDetectedPart> detected;
  final String backgroundNote;

  @override
  State<Logo3dSetupPrompt> createState() => _Logo3dSetupPromptState();
}

class _Logo3dSetupPromptState extends State<Logo3dSetupPrompt> {
  Logo3dSpinChoice _spin = Logo3dSpinChoice.all;
  String _direction = 'cw';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      // Scrollable, so the prompt fits even a short screen
      // (the no-scroll rule is for the options panel, not
      // for this ask-first dialog).
      scrollable: true,
      title: const Text('Set up your logo'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.backgroundNote,
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          const SizedBox(height: 8),
          Text(
            'Found ${widget.detected.length} parts:',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < widget.detected.length; i++)
                Chip(
                  visualDensity: VisualDensity.compact,
                  avatar: CircleAvatar(
                    radius: 7,
                    backgroundColor:
                        widget.detected[i].colorArgb != null
                            ? Color(widget.detected[i].colorArgb!)
                            : Colors.grey,
                  ),
                  label: Text('Part ${i + 1}'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'Which parts should spin?',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          RadioGroup<Logo3dSpinChoice>(
            groupValue: _spin,
            onChanged: (v) {
              if (v != null) setState(() => _spin = v);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RadioListTile<Logo3dSpinChoice>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Spin all parts'),
                  value: Logo3dSpinChoice.all,
                ),
                RadioListTile<Logo3dSpinChoice>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Keep all parts still'),
                  value: Logo3dSpinChoice.none,
                ),
                RadioListTile<Logo3dSpinChoice>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Choose per part'),
                  value: Logo3dSpinChoice.perPart,
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Direction',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            children: [
              ChoiceChip(
                key: const Key('logo3dDirection-cw'),
                label: const Text('Clockwise'),
                selected: _direction == 'cw',
                onSelected: (_) => setState(() => _direction = 'cw'),
              ),
              ChoiceChip(
                key: const Key('logo3dDirection-ccw'),
                label: const Text('Counter-clockwise'),
                selected: _direction == 'ccw',
                onSelected: (_) => setState(() => _direction = 'ccw'),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            Logo3dSetupChoice(spin: _spin, direction: _direction),
          ),
          child: const Text('Continue'),
        ),
      ],
    );
  }
}

/// The compact parts panel: EVERY part's controls in ONE
/// fixed layout, no scrolling. The panel owns the editing
/// state (scale factor + nudge offset per part, kept
/// against the detected baseline box) and reports the
/// derived parts list via [onPartsChanged] on every change.
class Logo3dPartsPanel extends StatefulWidget {
  const Logo3dPartsPanel({
    super.key,
    required this.parts,
    required this.detected,
    required this.scene,
    required this.onSceneChanged,
    required this.onPartsChanged,
    required this.onRedetect,
    required this.onClose,
    this.onSaveTemplate,
    this.saveLabel = 'Save as template',
    this.busy = false,
  });

  /// The current parts (the panel adopts a NEW list when
  /// the host re-detects; otherwise it edits in place and
  /// reports back through [onPartsChanged]).
  final List<LogoPart> parts;

  /// The raw detection (colours + shares for the chips).
  final List<Logo3dDetectedPart> detected;

  /// The parts SCENE — the host owns it; the animation mode
  /// lives here and the panel reports mode changes through
  /// [onSceneChanged]. The preview above the panel paints
  /// from this same scene, so the choice is visible at once.
  final LogoPartsScene scene;

  /// The host updates its scene when the user picks an
  /// animation mode.
  final ValueChanged<LogoPartsScene> onSceneChanged;

  final ValueChanged<List<LogoPart>> onPartsChanged;

  /// Re-run detection with a different peak share ("More" /
  /// "Fewer" parts). Receives the share to use.
  final ValueChanged<double> onRedetect;

  /// Back to the Logo menu (clears the import).
  final VoidCallback onClose;

  /// Save the finished logo as a template (the host runs
  /// the existing paid parts-save flow). Null = unavailable.
  final VoidCallback? onSaveTemplate;

  /// The save button label (price + validity, from the
  /// host's pricing service — this panel never prices).
  final String saveLabel;

  final bool busy;

  @override
  State<Logo3dPartsPanel> createState() => _Logo3dPartsPanelState();
}

class _Logo3dPartsPanelState extends State<Logo3dPartsPanel> {
  late List<LogoPart> _parts;
  final _baselines = <String, LogoBox>{};
  final _scales = <String, double>{};
  final _offsets = <String, Offset>{};
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _parts = widget.parts;
    _initMaps();
    _selectedId = _parts.isEmpty ? null : _parts.first.id;
  }

  @override
  void didUpdateWidget(Logo3dPartsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.parts, _parts)) {
      _parts = widget.parts;
      _initMaps();
      if (_selectedId == null ||
          !_parts.any((e) => e.id == _selectedId)) {
        _selectedId = _parts.isEmpty ? null : _parts.first.id;
      }
      // A re-detected part gets a fresh baseline; a part
      // the user already scaled keeps its factor.
      for (final part in _parts) {
        _baselines.putIfAbsent(part.id, () => part.box);
      }
    }
  }

  void _initMaps() {
    for (final part in _parts) {
      _baselines.putIfAbsent(part.id, () => part.box);
      _scales.putIfAbsent(part.id, () => 1.0);
      _offsets.putIfAbsent(part.id, () => Offset.zero);
    }
  }

  LogoPart? get _selected {
    if (_selectedId == null) return null;
    for (final part in _parts) {
      if (part.id == _selectedId) return part;
    }
    return null;
  }

  int get _selectedIndex =>
      _selected == null ? -1 : _parts.indexOf(_selected!);

  /// The part's box derived from its detected baseline:
  /// scaled around its centre, then nudged. The box is the
  /// truth that is saved — scale/offset are only editing
  /// aids, so nothing is lost when the panel closes.
  LogoBox _deriveBox(LogoPart part) {
    final base = _baselines[part.id] ?? part.box;
    final s = _scales[part.id] ?? 1.0;
    final off = _offsets[part.id] ?? Offset.zero;
    final w = (base.w * s).clamp(0.01, 1.0).toDouble();
    final h = (base.h * s).clamp(0.01, 1.0).toDouble();
    final x =
        (base.centreX - w / 2 + off.dx).clamp(0.0, (1.0 - w).clamp(0.0, 1.0));
    final y =
        (base.centreY - h / 2 + off.dy).clamp(0.0, (1.0 - h).clamp(0.0, 1.0));
    return LogoBox(x: x, y: y, w: w, h: h);
  }

  void _report() {
    widget.onPartsChanged(_parts);
  }

  void _updateSelected(LogoPart Function(LogoPart) change) {
    final i = _selectedIndex;
    if (i < 0) return;
    setState(() {
      _parts = [..._parts];
      _parts[i] = change(_parts[i]);
    });
    _report();
  }

  void _applyScale(double factor) {
    final i = _selectedIndex;
    if (i < 0) return;
    setState(() {
      _scales[_parts[i].id] = factor;
      _parts = [..._parts];
      _parts[i] = _parts[i].copyWith(box: _deriveBox(_parts[i]));
    });
    _report();
  }

  void _nudge(double dx, double dy) {
    final i = _selectedIndex;
    if (i < 0) return;
    setState(() {
      final id = _parts[i].id;
      final cur = _offsets[id] ?? Offset.zero;
      _offsets[id] = cur + Offset(dx, dy);
      _parts = [..._parts];
      _parts[i] = _parts[i].copyWith(box: _deriveBox(_parts[i]));
    });
    _report();
  }

  void _reorder(int delta) {
    final i = _selectedIndex;
    if (i < 0) return;
    final j = i + delta;
    if (j < 0 || j >= _parts.length) return;
    setState(() {
      _parts = [..._parts];
      final part = _parts.removeAt(i);
      _parts.insert(j, part);
    });
    _report();
  }

  void _splitSelected() {
    final i = _selectedIndex;
    if (i < 0) return;
    final halves = splitLogoPart(_parts[i]);
    setState(() {
      _parts = [..._parts];
      _parts.replaceRange(i, i + 1, halves);
      for (final half in halves) {
        _baselines[half.id] = half.box;
        _scales[half.id] = 1.0;
        _offsets[half.id] = Offset.zero;
      }
      _selectedId = halves.first.id;
    });
    _report();
  }

  void _mergeSelected() {
    final i = _selectedIndex;
    if (i < 0 || _parts.length < 2) return;
    final other = i + 1 < _parts.length ? i + 1 : i - 1;
    final merged = mergeLogoParts(_parts[i], _parts[other]);
    final at = i < other ? i : other;
    setState(() {
      _parts = [..._parts];
      _parts[at] = merged;
      _parts.removeAt(i < other ? other : i);
      _baselines[merged.id] = merged.box;
      _scales[merged.id] = 1.0;
      _offsets[merged.id] = Offset.zero;
      _selectedId = merged.id;
    });
    _report();
  }

  void _deleteSelected() {
    final i = _selectedIndex;
    if (i < 0) return;
    setState(() {
      _parts = [..._parts]..removeAt(i);
      _selectedId = _parts.isEmpty
          ? null
          : _parts[i >= _parts.length ? _parts.length - 1 : i].id;
    });
    _report();
  }

  /// MANUAL COUNT: the user picks how many parts the logo
  /// should have — auto-detect proposes, the user disposes.
  /// Fewer merges the closest pair, more splits the biggest
  /// part ([adjustLogoPartsToCount]). A part whose box
  /// changed gets a fresh baseline (its move/scale aids
  /// reset, like a re-detect); untouched parts keep theirs.
  void _setPartCount(int count) {
    final before = {for (final p in _parts) p.id: p.box};
    final adjusted = adjustLogoPartsToCount(_parts, count);
    if (adjusted.length == _parts.length) return;
    setState(() {
      _parts = adjusted;
      for (final part in _parts) {
        final old = before[part.id];
        final changed = old == null ||
            old.x != part.box.x ||
            old.y != part.box.y ||
            old.w != part.box.w ||
            old.h != part.box.h;
        if (changed) {
          _baselines[part.id] = part.box;
          _scales[part.id] = 1.0;
          _offsets[part.id] = Offset.zero;
        }
      }
      if (_selectedId == null ||
          !_parts.any((p) => p.id == _selectedId)) {
        _selectedId = _parts.isEmpty ? null : _parts.first.id;
      }
    });
    _report();
  }

  Color? _chipColor(int index) {
    if (index >= widget.detected.length) return null;
    final argb = widget.detected[index].colorArgb;
    return argb == null ? null : Color(argb);
  }

  @override
  Widget build(BuildContext context) {
    final part = _selected;
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header: count + re-detect + close. The title flexes
        // (ellipsis) so the buttons always fit — no row in
        // this panel may ever overflow, at any font size.
        Row(
          children: [
            Expanded(
              child: Text(
                'Imported logo — ${_parts.length} parts',
                style: const TextStyle(fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              key: const Key('logo3dFewerPartsButton'),
              style: _compactTextButtonStyle,
              onPressed: widget.busy
                  ? null
                  : () => widget.onRedetect(kLogo3dMinPeakShareFewer),
              child: const Text('Fewer'),
            ),
            TextButton(
              key: const Key('logo3dMorePartsButton'),
              style: _compactTextButtonStyle,
              onPressed: widget.busy
                  ? null
                  : () => widget.onRedetect(kLogo3dMinPeakShareMore),
              child: const Text('More'),
            ),
            IconButton(
              key: const Key('logo3dCloseButton'),
              icon: const Icon(Icons.close, size: 20),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 32,
              ),
              onPressed: widget.onClose,
              tooltip: 'Back to Logo menu',
            ),
          ],
        ),
        // MANUAL COUNT: the user picks how many parts the
        // logo should have (UTV / News / HD = 3). Fewer
        // merges the closest pair, more splits the biggest.
        Row(
          children: [
            const Text(
              'Parts:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            IconButton(
              key: const Key('logo3dPartsCountMinus'),
              icon: const Icon(Icons.remove, size: 18),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 32,
              ),
              tooltip: 'Fewer parts (merge closest)',
              onPressed: _parts.length <= 1
                  ? null
                  : () => _setPartCount(_parts.length - 1),
            ),
            Text(
              '${_parts.length}',
              key: const Key('logo3dPartsCountLabel'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            IconButton(
              key: const Key('logo3dPartsCountPlus'),
              icon: const Icon(Icons.add, size: 18),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 32,
              ),
              tooltip: 'More parts (split biggest)',
              onPressed: _parts.length >= kLogo3dImportMaxParts
                  ? null
                  : () => _setPartCount(_parts.length + 1),
            ),
            const Expanded(
              child: Text(
                'Auto-detected — set the count yourself.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        // ANIMATION MODE (2026-11-30): AFTER the parts are
        // set, the user chooses how the logo animates — the
        // whole logo as the 3D cube, or from the front with
        // the parts turning one by one (each part flipping
        // up/down in its own turn). Only when parts exist.
        if (_parts.isNotEmpty) ...[
          Row(
            children: [
              const Text(
                'Animation:',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              // The chips flow inside the Expanded, so the row
              // never overflows on a narrow phone. Three
              // choices: Cube (whole logo as the cube), Front
              // (parts one by one, up/down), Ek saath (all
              // parts on their own settings at once — the
              // Builds 1–3 animation).
              Expanded(
                child: Wrap(
                  spacing: 6,
                  children: [
                    for (final (mode, label, key)
                        in <(String, String, String)>[
                      (kLogoAnimModeCube, 'Cube', 'logo3dAnimModeCube'),
                      (kLogoAnimModeFront, 'Front', 'logo3dAnimModeFront'),
                      (kLogoAnimModeAll, 'Ek saath', 'logo3dAnimModeAll'),
                    ])
                      ChoiceChip(
                        key: Key(key),
                        visualDensity: VisualDensity.compact,
                        label: Text(label),
                        selected: widget.scene.animationMode == mode,
                        onSelected: (_) => widget.onSceneChanged(
                          widget.scene.copyWith(animationMode: mode),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const Text(
            'Cube: poora logo cube ki tarah ghoome. Front: har hissa '
            'ek ek kar ke upar/neeche ghoome. Ek saath: sab ek saath '
            '(purana style).',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
          const SizedBox(height: 4),
        ],
        // Part strip: one chip per part (colour swatch +
        // name + a spin dot when it spins).
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (var i = 0; i < _parts.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    key: Key('logo3dPartChip-${_parts[i].id}'),
                    visualDensity: VisualDensity.compact,
                    avatar: CircleAvatar(
                      radius: 7,
                      backgroundColor:
                          _chipColor(i) ?? theme.colorScheme.primary,
                    ),
                    label: Text(
                      _parts[i].name +
                          (_parts[i].rotate ? ' ↻' : ''),
                    ),
                    selected: _parts[i].id == _selectedId,
                    onSelected: (_) =>
                        setState(() => _selectedId = _parts[i].id),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        if (part == null)
          const Text(
            'No parts — tap "More" to detect again, or close.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          )
        else ...[
          // ROTATE: fixed tilt slider + presets.
          Row(
            children: [
              const SizedBox(
                width: 52,
                child: Text('Rotate', style: TextStyle(fontSize: 12)),
              ),
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: Slider(
                    key: const Key('logo3dAngleSlider'),
                    value: part.angleOffsetDeg,
                    min: -180,
                    max: 180,
                    divisions: 72,
                    label: '${part.angleOffsetDeg.round()}°',
                    onChanged: (v) => _updateSelected(
                      (p) => p.copyWith(angleOffsetDeg: v),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  '${part.angleOffsetDeg.round()}°',
                  style: const TextStyle(fontSize: 12),
                  textAlign: TextAlign.right,
                ),
              ),
              for (final preset in [0.0, 90.0, 180.0])
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: ActionChip(
                    key: Key('logo3dAnglePreset-${preset.toInt()}'),
                    visualDensity: VisualDensity.compact,
                    label: Text('${preset.toInt()}°'),
                    onPressed: () => _updateSelected(
                      (p) => p.copyWith(angleOffsetDeg: preset),
                    ),
                  ),
                ),
            ],
          ),
          // MOVE + SCALE: nudge pad + size slider.
          Row(
            children: [
              const SizedBox(
                width: 52,
                child: Text('Move', style: TextStyle(fontSize: 12)),
              ),
              // One row of four arrows (up/down/left/right) —
              // a 3x3 cross pad would cost 72 px of height.
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _nudgeButton(
                    Icons.keyboard_arrow_left,
                    () => _nudge(-0.01, 0),
                    'logo3dNudgeLeft',
                  ),
                  _nudgeButton(
                    Icons.keyboard_arrow_up,
                    () => _nudge(0, -0.01),
                    'logo3dNudgeUp',
                  ),
                  _nudgeButton(
                    Icons.keyboard_arrow_down,
                    () => _nudge(0, 0.01),
                    'logo3dNudgeDown',
                  ),
                  _nudgeButton(
                    Icons.keyboard_arrow_right,
                    () => _nudge(0.01, 0),
                    'logo3dNudgeRight',
                  ),
                ],
              ),
              const SizedBox(width: 8),
              const SizedBox(
                width: 36,
                child: Text('Size', style: TextStyle(fontSize: 12)),
              ),
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: Slider(
                    key: const Key('logo3dScaleSlider'),
                    value: _scales[part.id] ?? 1.0,
                    min: 0.5,
                    max: 1.5,
                    divisions: 20,
                    label:
                        '${((_scales[part.id] ?? 1.0) * 100).round()}%',
                    onChanged: _applyScale,
                  ),
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  '${((_scales[part.id] ?? 1.0) * 100).round()}%',
                  style: const TextStyle(fontSize: 12),
                  textAlign: TextAlign.right,
                ),
              ),
            ],
          ),
          // SPIN: switch + speed + direction. Speeds and
          // direction share one Wrap inside the Expanded, so
          // they flow to a second line instead of ever
          // overflowing the row.
          Row(
            children: [
              const SizedBox(
                width: 52,
                child: Text('Spin', style: TextStyle(fontSize: 12)),
              ),
              Switch(
                key: const Key('logo3dSpinSwitch'),
                value: part.rotate,
                onChanged: (v) => _updateSelected(
                  (p) => p.copyWith(rotate: v),
                ),
              ),
              Expanded(
                child: Wrap(
                  spacing: 4,
                  children: [
                    for (final speed in kLogoPartSpeeds)
                      ChoiceChip(
                        key: Key('logo3dSpeed-$speed'),
                        visualDensity: VisualDensity.compact,
                        label: Text('${speed.toInt()}s'),
                        selected: part.speedSec == speed && part.rotate,
                        onSelected: (_) => _updateSelected(
                          (p) => p.copyWith(
                            rotate: true,
                            speedSec: speed,
                          ),
                        ),
                      ),
                    ChoiceChip(
                      key: const Key('logo3dDirection-cw'),
                      visualDensity: VisualDensity.compact,
                      label: const Text('CW'),
                      selected: part.direction == 'cw',
                      onSelected: (_) => _updateSelected(
                        (p) => p.copyWith(direction: 'cw'),
                      ),
                    ),
                    ChoiceChip(
                      key: const Key('logo3dDirection-ccw'),
                      visualDensity: VisualDensity.compact,
                      label: const Text('CCW'),
                      selected: part.direction == 'ccw',
                      onSelected: (_) => _updateSelected(
                        (p) => p.copyWith(direction: 'ccw'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          // LOOK: style + motion. One Wrap, so the chips
          // flow instead of overflowing on a narrow screen.
          Row(
            children: [
              const SizedBox(
                width: 52,
                child: Text('Look', style: TextStyle(fontSize: 12)),
              ),
              Expanded(
                child: Wrap(
                  spacing: 4,
                  children: [
                    ChoiceChip(
                      key: const Key('logo3dStyle-flat'),
                      visualDensity: VisualDensity.compact,
                      label: const Text('Flat'),
                      selected: part.rotationStyle == kLogoPartStyleFlat,
                      onSelected: (_) => _updateSelected(
                        (p) =>
                            p.copyWith(rotationStyle: kLogoPartStyleFlat),
                      ),
                    ),
                    ChoiceChip(
                      key: const Key('logo3dStyle-3d'),
                      visualDensity: VisualDensity.compact,
                      label: const Text('3D'),
                      selected: part.rotationStyle == kLogoPartStyle3d,
                      onSelected: (_) => _updateSelected(
                        (p) =>
                            p.copyWith(rotationStyle: kLogoPartStyle3d),
                      ),
                    ),
                    ChoiceChip(
                      key: const Key('logo3dMotion-spin'),
                      visualDensity: VisualDensity.compact,
                      label: const Text('Spin'),
                      selected: part.motionMode == kLogoPartMotionSpin,
                      onSelected: (_) => _updateSelected(
                        (p) =>
                            p.copyWith(motionMode: kLogoPartMotionSpin),
                      ),
                    ),
                    ChoiceChip(
                      key: const Key('logo3dMotion-swing'),
                      visualDensity: VisualDensity.compact,
                      label: const Text('Swing'),
                      selected: part.motionMode == kLogoPartMotionSwing,
                      onSelected: (_) => _updateSelected(
                        (p) =>
                            p.copyWith(motionMode: kLogoPartMotionSwing),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          // LAYER: order + split + merge + delete. Compact
          // arrows and one Wrap for the buttons, so the row
          // flows instead of overflowing on a narrow screen.
          Row(
            children: [
              const SizedBox(
                width: 52,
                child: Text('Layer', style: TextStyle(fontSize: 12)),
              ),
              IconButton(
                key: const Key('logo3dLayerUpButton'),
                icon: const Icon(Icons.arrow_upward, size: 18),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 28,
                  minHeight: 28,
                ),
                onPressed: () => _reorder(-1),
                tooltip: 'Move layer up',
              ),
              IconButton(
                key: const Key('logo3dLayerDownButton'),
                icon: const Icon(Icons.arrow_downward, size: 18),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 28,
                  minHeight: 28,
                ),
                onPressed: () => _reorder(1),
                tooltip: 'Move layer down',
              ),
              Expanded(
                child: Wrap(
                  spacing: 4,
                  children: [
                    TextButton(
                      key: const Key('logo3dSplitButton'),
                      style: _compactTextButtonStyle,
                      onPressed: _splitSelected,
                      child: const Text('Split'),
                    ),
                    TextButton(
                      key: const Key('logo3dMergeButton'),
                      style: _compactTextButtonStyle,
                      onPressed:
                          _parts.length < 2 ? null : _mergeSelected,
                      child: const Text('Merge'),
                    ),
                    TextButton(
                      key: const Key('logo3dDeleteButton'),
                      style: _compactTextButtonStyle,
                      onPressed: _deleteSelected,
                      child: const Text('Delete'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        // SAVE: the template save (the host's paid flow).
        FilledButton.icon(
          key: const Key('logo3dSaveTemplateButton'),
          onPressed: widget.onSaveTemplate == null ||
                  widget.busy ||
                  _parts.isEmpty
              ? null
              : widget.onSaveTemplate,
          icon: const Icon(Icons.save_outlined, size: 18),
          label: Text(widget.saveLabel),
        ),
        const Text(
          'Saved templates stay valid for 7 days.',
          style: TextStyle(fontSize: 11, color: Colors.grey),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _nudgeButton(IconData icon, VoidCallback onTap, String key) {
    return SizedBox(
      width: 24,
      height: 24,
      child: IconButton(
        key: Key(key),
        padding: EdgeInsets.zero,
        iconSize: 18,
        icon: Icon(icon),
        onPressed: onTap,
      ),
    );
  }
}
