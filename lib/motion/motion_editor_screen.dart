/// MOTION GRAPHICS STUDIO — Editor (Build M2, v1.14.0).
///
/// Opens from a Gallery template (via the Preview screen's
/// "Edit") or from a saved My Template. Everything here
/// edits the REAL scene model through copyWith: text, fonts,
/// colours, background, size/position, timing, entrance/exit
/// style, ticker speed/direction, counter numbers, and the
/// image on image layers. "Save Template" writes the scene to
/// the My Templates store; "Video par Lagao" renders the scene
/// to a transparent WebM (VP9 alpha — the format the M1 probe
/// verifies) and hands it to the Video Editor as a PIP overlay;
/// when the alpha encode fails it falls back to an MP4 on the
/// scene's own background and SAYS so — no fake buttons, no
/// silent format swap (the master prompt's honesty rule).
///
/// M5 (v1.26.0): the blank-canvas Creator (the Gallery's +
/// button opens [MotionEditorScreen.blank] — add/delete
/// layers of every kind), multi-point KEYFRAMES per layer
/// property (the Gemini track model, edited through
/// `motion_keyframe_convert.dart`; the preview still renders
/// the converted SCENE through the shared evaluator, so
/// Creator preview and export can never drift), and
/// Undo/Redo/Reset over scene snapshots (CHECK #8 note §6:
/// every edit pushes the pre-edit scene; playhead/selection
/// are NOT history).
///
/// M6 (v1.27.0): the EXPORT section at the panel's end —
/// the design leaves the app as a real file (MP4, or the
/// transparent formats the M1 probe proved on this phone:
/// WebM alpha / MOV ProRes, plus a PNG sequence), with
/// resolution + quality choices that map to real renderer /
/// encoder parameters, an estimated size shown up front,
/// progress while it renders, and a Share button for the
/// finished file. See `motion_export.dart` for the honesty
/// rules the option lists are built from.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

// UndoHistory is hidden from material: the name belongs to
// the Motion track model (motion_keyframes.dart) here.
import 'package:flutter/material.dart' hide UndoHistory;
import 'package:flutter/scheduler.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../news/channel_preset.dart';
import '../services/feature_gate.dart';
import '../services/ffmpeg_service.dart';
import '../services/pro_service.dart';
import '../video/video_editor_screen.dart';
import 'motion_export.dart';
import 'motion_hit_test.dart';
import 'motion_keyframe_convert.dart';
import 'motion_keyframes.dart';
import 'motion_my_templates.dart';
import 'motion_painter.dart';
import 'motion_render.dart';
import 'motion_scene.dart';
import 'motion_templates.dart';

const Color _kBg = Color(0xFF04060F);
const Color _kCyan = Color(0xFF00C6FF);
const Color _kBlue = Color(0xFF2F7BFF);
const Color _kPurple = Color(0xFF7B2FFF);
const Color _kCard = Color(0xFF0C1428);

/// Place-on-Video time bounds (v1.32.0 hang fix). Every stage
/// is generously above its measured cost — 72 frames render in
/// seconds, the fast VP9 encode in ~6 s on a VM and well under
/// a minute on a phone — so a timeout here means something is
/// genuinely stuck, and the spinner must end with a real error
/// instead of spinning forever.
const Duration _kLagaoOverallTimeout = Duration(minutes: 4);
const Duration _kLagaoRenderTimeout = Duration(minutes: 2);
const Duration _kLagaoWebmTimeout = Duration(seconds: 150);
const Duration _kLagaoMp4Timeout = Duration(seconds: 120);

/// Thrown inside [_MotionEditorScreenState._lagaoWork] when the
/// user taps Cancel; caught in `_lagao`, which reports
/// "Cancelled." instead of a generic failure.
class _LagaoCancelled implements Exception {
  const _LagaoCancelled();
}

/// Colour palette offered by every colour control.
const List<int> _kPalette = [
  0xFFFFFFFF,
  0xFF000000,
  0xFFFFC800,
  0xFF2979FF,
  0xFF00E5FF,
  0xFF7C4DFF,
  0xFFFF1744,
  0xFF880C03,
  0xFF00E676,
  0xFFFF9100,
  0xFF0B1026,
  0xFF081E46,
];

/// Entrance/exit style ids (AnimPresets) the Editor offers.
/// 'none' clears the preset.
const List<String> _kStyleIds = [
  'none',
  'fadeIn',
  'slideUp',
  'slideDown',
  'slideLeft',
  'slideRight',
  'popIn',
  'zoomIn',
  'bounceIn',
  'flashLabel',
  'pulse',
];

/// Exit-only style ids. Entrances must never be offered as exits:
/// e.g. 'fadeIn' as an exit makes the layer vanish at the exit
/// window's start and fade back in. 'fadeOut' is the only true
/// fade exit in AnimPresets.
const List<String> _kExitStyleIds = [
  'none',
  'fadeOut',
  'slideUp',
  'slideDown',
  'slideLeft',
  'slideRight',
];

/// Font choices: null = the template's default rendering.
const List<(String?, String)> _kFonts = [
  (null, 'Default'),
  ('Noto Nastaliq Urdu', 'Nastaliq'),
  ('Noto Naskh Arabic', 'Naskh'),
  ('Gulzar', 'Gulzar'),
  ('Amiri', 'Amiri'),
];

class MotionEditorScreen extends StatefulWidget {
  const MotionEditorScreen({super.key, required this.template})
      : saved = null,
        blank = false;

  const MotionEditorScreen.fromSaved({super.key, required this.saved})
      : template = null,
        blank = false;

  /// v1.26.0 M5: the blank-canvas Creator — a fresh scene
  /// with one starter text layer; Save lands it in My
  /// Templates like any other design.
  const MotionEditorScreen.blank({super.key})
      : template = null,
        saved = null,
        blank = true;

  final MotionTemplate? template;
  final MotionMyTemplate? saved;
  final bool blank;

  @override
  State<MotionEditorScreen> createState() => _MotionEditorScreenState();
}

class _MotionEditorScreenState extends State<MotionEditorScreen>
    with SingleTickerProviderStateMixin {
  late MotionScene _scene;
  late String _name;
  late String _category;
  String? _baseId;
  String? _savedId;
  Map<String, String> _imagePaths = {};
  final Map<String, ui.Image> _images = {};

  String _selId = '';

  /// v1.17.0 (G3): the selected layer's size at pinch start
  /// (fontSize for text, scale for the rest).
  double? _pinchBase;
  Ticker? _ticker;
  Duration _last = Duration.zero;
  double _t = 0;
  bool _playing = true;
  bool _lagaoBusy = false;

  /// v1.32.0 (Place-on-Video hang fix): set by the Cancel button
  /// while a Place on Video is running; [_lagaoWork] checks it
  /// after every stage and bails instead of falling through to
  /// the MP4 fallback.
  bool _lagaoCancelled = false;
  String _status = '';

  /// v1.26.0 M5: scene-level undo/redo (CHECK #8 note §6) and
  /// the scene as it was opened (Reset's target).
  late MotionScene _initialScene;
  final UndoHistory<MotionScene> _history =
      UndoHistory<MotionScene>();

  /// v1.26.0 M5: keyframe editor state — which property's
  /// track is being edited, and the selected keyframe's time
  /// on it (null = none selected).
  MotionProperty _kfProperty = MotionProperty.opacity;
  double? _kfTime;

  /// v1.27.0 M6: standalone-export state (see
  /// `motion_export.dart`). The format/resolution selections
  /// are re-validated against the probe verdicts and the 4K
  /// gate on every build — a selection the phone cannot
  /// honour is never what gets exported.
  MotionExportFormat _expFormat = MotionExportFormat.mp4;
  MotionExportResolution _expRes = MotionExportResolution.fullHd1080;
  MotionExportQuality _expQuality = MotionExportQuality.standard;
  bool _expBusy = false;
  bool _probeBusy = false;
  double _expProgress = 0;
  MotionExportResult? _expResult;

  MotionLayer? get _layer {
    for (final l in _scene.layers) {
      if (l.id == _selId) return l;
    }
    return _scene.layers.isEmpty ? null : _scene.layers.first;
  }

  @override
  void initState() {
    super.initState();
    final saved = widget.saved;
    if (widget.blank) {
      // M5 Creator: a fresh canvas with one starter text
      // layer — enough to see, select and animate something
      // at once; everything else is added from "Add Layer".
      _scene = const MotionScene(
        width: 1280,
        height: 720,
        durationSec: 5,
        bgColor: 0xFF050914,
        bgColor2: 0xFF0B1B3F,
        layers: [
          MotionLayer(
            id: 'text1',
            type: MotionLayerType.text,
            x: 640,
            y: 360,
            width: 1000,
            text: 'Your Text',
            fontSize: 84,
            entrance: 'fadeIn',
          ),
        ],
      );
      _name = 'My Design';
      _category = 'titles';
      _baseId = null;
    } else if (saved != null) {
      _scene = saved.scene;
      _name = saved.name;
      _category = saved.category;
      _baseId = saved.baseTemplateId;
      _savedId = saved.id;
      _imagePaths = Map<String, String>.from(saved.imagePaths);
    } else {
      final t = widget.template!;
      _scene = t.scene;
      _name = t.name;
      _category = t.category;
      _baseId = t.id;
      // v1.32.0: bind the channel logo into the template's
      // logo layer (see [_bindChannelLogo]).
      _bindChannelLogo();
    }
    _initialScene = _scene;
    _selId = _scene.layers.isEmpty ? '' : _scene.layers.first.id;
    _ticker = createTicker(_onTick)..start();
    for (final e in _imagePaths.entries) {
      _decodeImage(e.key, e.value);
    }
    // M6: load the cached alpha-probe verdicts so the Export
    // section offers only the transparent formats this phone
    // has PROVEN it can encode (never probed = not offered
    // until the user runs the check in the Export section).
    MotionAlphaProbe.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  /// v1.32.0: binds the channel logo into a freshly opened
  /// template's logo layer. Templates ship with a 'TJ'
  /// placeholder badge for their logo layer; the channel logo
  /// (News Studio's preset — the same file the Logo Maker
  /// styles) is the honest content for it. Only the 'logo'
  /// imageKey layer is filled, only when the user has not
  /// already picked an image for it, and only for a fresh
  /// template open (saved designs keep their own images).
  /// No logo file on the channel → the badge shows the
  /// channel's own initial instead of the hardcoded 'TJ'.
  /// Never throws; a failure leaves the template exactly as
  /// it was. The bound state also becomes the Reset baseline.
  Future<void> _bindChannelLogo() async {
    try {
      final presets = await ChannelPresetStore.loadAll();
      if (presets.isEmpty) return;
      final selectedId = await ChannelPresetStore.loadSelectedId();
      final preset = presets.firstWhere(
        (p) => p.id == selectedId,
        orElse: () => presets.first,
      );
      if (!mounted) return;
      final bool hasLogoLayer = _scene.layers.any(
        (l) => l.type == MotionLayerType.image && l.imageKey == 'logo',
      );
      if (!hasLogoLayer || _imagePaths.containsKey('logo')) return;
      final String? logoFile = preset.logoMediaKind == 'video'
          ? preset.logoVideoStillPath
          : preset.logoPath;
      if (logoFile != null && await File(logoFile).exists()) {
        setState(() {
          _imagePaths['logo'] = logoFile;
        });
        await _decodeImage('logo', logoFile);
        return;
      }
      final String initial = preset.name.trim().isEmpty
          ? 'N'
          : preset.name.trim()[0].toUpperCase();
      if (!mounted) return;
      // Capture before reassigning: once _scene is replaced,
      // _sceneChanged can no longer tell whether the user had
      // edited anything before this bind ran.
      final bool untouched = !_sceneChanged;
      final MotionScene bound = _scene.copyWith(
        layers: <MotionLayer>[
          for (final l in _scene.layers)
            if (l.imageKey == 'logo')
              l.copyWith(placeholderText: initial)
            else
              l,
        ],
      );
      setState(() {
        _scene = bound;
        // Only when the user has not edited anything yet does
        // the bound state become the Reset baseline.
        if (untouched) _initialScene = bound;
      });
    } catch (_) {
      // The template stands as shipped.
    }
  }

  void _onTick(Duration elapsed) {
    final delta = elapsed - _last;
    _last = elapsed;
    if (!_playing || _scene.durationSec <= 0) return;
    setState(() {
      _t = (_t + delta.inMicroseconds / 1000000.0) % _scene.durationSec;
    });
  }

  @override
  void dispose() {
    _ticker?.dispose();
    for (final img in _images.values) {
      img.dispose();
    }
    super.dispose();
  }

  Future<void> _decodeImage(String key, String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _images[key]?.dispose();
        _images[key] = frame.image;
      });
    } catch (_) {
      // A missing file keeps the honest placeholder badge.
    }
  }

  void _updateLayer(MotionLayer Function(MotionLayer) f) {
    final sel = _layer;
    if (sel == null) return;
    // M5 (CHECK #8 note §6): EVERY edit pushes the pre-edit
    // scene first — undo always lands on "before this change".
    _history.push(_scene);
    setState(() {
      _scene = _scene.copyWith(
        layers: [
          for (final l in _scene.layers) l.id == sel.id ? f(l) : l,
        ],
      );
    });
  }

  /// Whether the scene differs from the one that was opened
  /// (Reset's enable state; scenes are immutable values, so
  /// the JSON form is the honest comparison).
  bool get _sceneChanged =>
      _scene.toJson().toString() != _initialScene.toJson().toString();

  void _restoreScene(MotionScene scene) {
    setState(() {
      _scene = scene;
      if (_scene.layers.every((l) => l.id != _selId)) {
        _selId = _scene.layers.isEmpty ? '' : _scene.layers.first.id;
      }
      _kfTime = null;
    });
  }

  void _undo() {
    final prev = _history.undo(_scene);
    if (prev != null) _restoreScene(prev);
  }

  void _redo() {
    final next = _history.redo(_scene);
    if (next != null) _restoreScene(next);
  }

  void _resetScene() {
    if (!_sceneChanged) return;
    _history.push(_scene);
    _restoreScene(_initialScene);
  }

  // ── Save / Duplicate / Delete ─────────────────────────────

  MotionMyTemplate _record(String id, String name) => MotionMyTemplate(
        id: id,
        name: name,
        category: _category,
        baseTemplateId: _baseId,
        scene: _scene,
        imagePaths: Map<String, String>.from(_imagePaths),
        savedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

  Future<void> _save() async {
    final id = _savedId ?? MotionMyTemplates.newId();
    await MotionMyTemplates.save(_record(id, _name));
    if (!mounted) return;
    setState(() {
      _savedId = id;
      _status = 'Saved — in the Gallery\'s "My Templates" '
          'category.';
    });
  }

  Future<void> _duplicate() async {
    final id = MotionMyTemplates.newId();
    final name = '$_name (copy)';
    await MotionMyTemplates.save(_record(id, name));
    if (!mounted) return;
    setState(() {
      _savedId = id;
      _name = name;
      _status = 'A copy was made and saved.';
    });
  }

  Future<void> _delete() async {
    final id = _savedId;
    if (id == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: const Text('Delete template?',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Text(
          '"$_name" will be deleted forever from My Templates.',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('No'),
          ),
          TextButton(
            key: const Key('motionDeleteConfirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete',
                style: TextStyle(color: Color(0xFFFF5252))),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await MotionMyTemplates.delete(id);
    if (!mounted) return;
    Navigator.pop(context);
  }

  // ── Video par Lagao ───────────────────────────────────────

  /// Renders the scene to frames, encodes WebM VP9 with alpha;
  /// on failure falls back to MP4 on the scene background and
  /// reports which format was made. The result opens in the
  /// Video Editor as the PIP overlay (its initState applies
  /// [VideoEditorScreen.initialPipVideoPath]).
  ///
  /// v1.32.0 (Place-on-Video hang fix): the old flow awaited the
  /// VP9 encode with libvpx defaults (deadline good, cpu-used 0
  /// — the slowest setting), no progress, no timeout and no
  /// cancel, so a 3 s design spun "Creating frames…" for minutes
  /// on a phone and looked hung forever. Now: fast VP9 flags
  /// (see [kMotionVp9FastFlags]), a stage status line, a hard
  /// timeout per stage plus an overall bound, and a Cancel button
  /// while busy. A stuck render always ends in success, a real
  /// error, or "Cancelled." — never an endless spinner. The
  /// navigation to the Video Editor happens OUTSIDE the timed
  /// work, so sitting in the editor can never trip the timeout.
  Future<void> _lagao() async {
    if (FeatureGate.isKilled(KillableFeature.motion)) {
      setState(() => _status = 'Motion is off right now (kill switch).');
      return;
    }
    setState(() {
      _lagaoBusy = true;
      _lagaoCancelled = false;
      _status = 'Creating frames…';
    });
    String? outPath;
    try {
      outPath = await _lagaoWork().timeout(_kLagaoOverallTimeout);
    } on _LagaoCancelled {
      if (mounted) setState(() => _status = 'Cancelled.');
    } on TimeoutException {
      if (mounted) {
        setState(() => _status =
            'Video creation took too long — try again.');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status =
            'Video could not be created — try again.');
      }
    } finally {
      if (mounted) setState(() => _lagaoBusy = false);
    }
    if (outPath == null || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => VideoEditorScreen(initialPipVideoPath: outPath),
      ),
    );
  }

  /// The Place-on-Video work: returns the created video path,
  /// or null when nothing was created (failure status already
  /// set). Throws [_LagaoCancelled] when the user cancels, and
  /// [TimeoutException] when a stage exceeds its bound.
  Future<String?> _lagaoWork() async {
    // A previous (possibly abandoned) run must never compete
    // with this one for CPU/RAM — same discipline as the export
    // entry points (see FfmpegService.prepareForNewRun).
    await FfmpegService.prepareForNewRun();
    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(
      tmp.path,
      'motion_lagao_${DateTime.now().millisecondsSinceEpoch}',
    ));
    await dir.create(recursive: true);
    // The overlay must be TRANSPARENT: render the scene with its
    // background removed (the M6 export's motionTransparentScene),
    // or the PIP is a solid 1280x720 rectangle covering the video.
    if (mounted) setState(() => _status = 'Creating frames…');
    final frames = await renderMotionFrames(
      motionTransparentScene(_scene),
      fps: 24,
      images: _images,
    ).timeout(_kLagaoRenderTimeout);
    _throwIfLagaoCancelled();
    for (var i = 0; i < frames.length; i++) {
      await File(p.join(
              dir.path, 'f${i.toString().padLeft(4, '0')}.png'))
          .writeAsBytes(frames[i]);
    }
    final pattern = p.join(dir.path, 'f%04d.png');
    final webmPath = p.join(dir.path, 'motion.webm');
    // Only attempt the transparent WebM when the probe has not
    // already proven it unsupported on this device.
    final webmSupported = MotionAlphaProbe.webmAlpha != false;
    var webmOk = false;
    if (webmSupported) {
      if (mounted) setState(() => _status = 'Encoding video…');
      final webm = await FfmpegService.run(
        motionPlaceOnVideoWebmCommand(
          quotedFramesPattern: FfmpegService.q(pattern),
          quotedOutputPath: FfmpegService.q(webmPath),
        ),
        timeout: _kLagaoWebmTimeout,
      );
      _throwIfLagaoCancelled();
      final webmFile = File(webmPath);
      webmOk = webm.ok &&
          await webmFile.exists() &&
          (await webmFile.length()) > 0;
    }
    if (webmOk) {
      if (mounted) {
        setState(() => _status = 'Transparent (WebM) overlay created '
            '— added to the Video Editor as a PIP layer.');
      }
      return webmPath;
    }
    // MP4 has no alpha channel: re-render the frames WITH the
    // scene's background, or the fallback would be a black box.
    if (mounted) setState(() => _status = 'Encoding fallback video…');
    final opaqueFrames = await renderMotionFrames(
      _scene,
      fps: 24,
      images: _images,
    ).timeout(_kLagaoRenderTimeout);
    _throwIfLagaoCancelled();
    for (var i = 0; i < opaqueFrames.length; i++) {
      await File(p.join(
              dir.path, 'f${i.toString().padLeft(4, '0')}.png'))
          .writeAsBytes(opaqueFrames[i]);
    }
    final mp4Path = p.join(dir.path, 'motion.mp4');
    final mp4 = await FfmpegService.run(
      '-y -framerate 24 -i ${FfmpegService.q(pattern)} '
      '-c:v libx264 -pix_fmt yuv420p '
      '${FfmpegService.q(mp4Path)}',
      timeout: _kLagaoMp4Timeout,
    );
    _throwIfLagaoCancelled();
    final mp4File = File(mp4Path);
    if (mp4.ok &&
        await mp4File.exists() &&
        (await mp4File.length()) > 0) {
      if (mounted) {
        setState(() => _status = 'Transparent encode is not available '
            'on this device — added as an MP4 with the scene\'s '
            'background instead.');
      }
      return mp4Path;
    }
    if (mounted) {
      setState(() => _status = 'Video could not be created — try again.');
    }
    return null;
  }

  void _throwIfLagaoCancelled() {
    if (_lagaoCancelled) throw const _LagaoCancelled();
  }

  /// Cancels an in-flight Place on Video: the running encode
  /// (if any) is stopped at the FFmpeg level, and the flow bails
  /// at the next checkpoint with "Cancelled." instead of falling
  /// through to the MP4 fallback.
  void _cancelLagao() {
    _lagaoCancelled = true;
    unawaited(FfmpegService.cancelCurrent());
  }

  // ── Standalone export (M6) ────────────────────────────────

  /// The format that would actually be exported right now:
  /// the user's pick when the probe proved it, else MP4.
  MotionExportFormat get _effectiveExpFormat =>
      motionExportFormatAvailable(
        _expFormat,
        webmProbed: MotionAlphaProbe.webmAlpha,
        movProbed: MotionAlphaProbe.movAlpha,
      )
          ? _expFormat
          : MotionExportFormat.mp4;

  /// The resolution that would actually be exported: the
  /// user's pick when the 4K gate allows it, else 1080p.
  MotionExportResolution get _effectiveExpRes =>
      motionExportResolutionAvailable(
        _expRes,
        durationSec: _scene.durationSec,
        proActive: ProService.instance.proActive,
      )
          ? _expRes
          : MotionExportResolution.fullHd1080;

  Future<void> _runProbe() async {
    setState(() => _probeBusy = true);
    await MotionAlphaProbe.probe();
    if (mounted) setState(() => _probeBusy = false);
  }

  Future<void> _export() async {
    if (FeatureGate.isKilled(KillableFeature.motion)) {
      setState(() => _status = 'Motion is off right now (kill switch).');
      return;
    }
    final format = _effectiveExpFormat;
    final res = _effectiveExpRes;
    // Never silently export something other than what the UI
    // showed: say so up front when the pick falls back.
    final String fallbackNote;
    if (format != _expFormat && res != _expRes) {
      fallbackNote = ' (${_expFormat.label} / ${_expRes.label} not '
          'available — exporting ${format.label} / ${res.label})';
    } else if (format != _expFormat) {
      fallbackNote =
          ' (${_expFormat.label} not available — exporting ${format.label})';
    } else if (res != _expRes) {
      fallbackNote =
          ' (${_expRes.label} not available — exporting ${res.label})';
    } else {
      fallbackNote = '';
    }
    setState(() {
      _expBusy = true;
      _expProgress = 0;
      _status = 'Exporting…$fallbackNote';
    });
    try {
      final r = await MotionExportService.exportDesign(
        scene: _scene,
        name: _name,
        format: format,
        resolution: res,
        quality: _expQuality,
        images: _images,
        onProgress: (f) {
          if (mounted) setState(() => _expProgress = f);
        },
      );
      if (!mounted) return;
      setState(() {
        _expResult = r;
        _status = r.format.isSequence
            ? 'Exported ${r.frameCount} PNG frames '
                '(${r.width}×${r.height}) — saved in the '
                'app\'s Motion Exports folder.'
            : 'Exported ${p.basename(r.path)} '
                '(${(r.bytes / 1000000).toStringAsFixed(1)} MB, '
                '${r.width}×${r.height}) — saved in the app\'s '
                'Motion Exports folder.';
      });
    } on StateError catch (e) {
      if (mounted) setState(() => _status = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'Export failed — try again.');
      }
    } finally {
      if (mounted) setState(() => _expBusy = false);
    }
  }

  Future<void> _shareExport() async {
    final r = _expResult;
    if (r == null || r.format.isSequence) return;
    final res = await MotionExportService.shareExport(File(r.path));
    if (!mounted) return;
    if (!res.ok) {
      setState(() => _status = 'Share failed: ${res.error}');
    }
  }

  Widget _expChip({
    required String keyName,
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
    return GestureDetector(
      key: Key(keyName),
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.35 : 1,
        child: Container(
          padding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            gradient: selected
                ? const LinearGradient(colors: [_kBlue, _kPurple])
                : null,
            color: selected ? null : _kCard,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? Colors.transparent : Colors.white12,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : Colors.white70,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _exportControls() {
    final webmOk = MotionAlphaProbe.webmAlpha;
    final movOk = MotionAlphaProbe.movAlpha;
    final format = _effectiveExpFormat;
    final res = _effectiveExpRes;
    final size = motionExportSize(_scene, res);
    // v1.28.0 (CHECK 10 swap): the regenerated module's
    // estimate is scene-based (it derives the size itself).
    final est = estimateMotionExportBytes(
      scene: _scene,
      format: format,
      resolution: res,
      quality: _expQuality,
    );
    final estText = est >= 1000000
        ? '~${(est / 1000000).toStringAsFixed(1)} MB'
        : '~${(est / 1000).round()} KB';
    final fourKGated = !motionExportResolutionAvailable(
      MotionExportResolution.uhd4k,
      durationSec: _scene.durationSec,
      proActive: ProService.instance.proActive,
    );
    final result = _expResult;
    return [
      _sectionTitle('Export'),
      const Text(
        'Save this design as a file — for another editor, a '
        'client, or backup. MP4 includes the background; the '
        'transparent formats keep an alpha channel.',
        style: TextStyle(color: Colors.white54, fontSize: 12.5),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final f in MotionExportFormat.values)
            if (motionExportFormatAvailable(
              f,
              webmProbed: webmOk,
              movProbed: movOk,
            ))
              _expChip(
                keyName: 'motionExpFmt-${f.name}',
                label: f.label,
                selected: format == f,
                onTap: _expBusy
                    ? null
                    : () => setState(() => _expFormat = f),
              ),
        ],
      ),
      if ((webmOk == null || movOk == null) && !_probeBusy)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: OutlinedButton.icon(
            key: const Key('motionExpProbe'),
            onPressed: _runProbe,
            icon: const Icon(Icons.fact_check_outlined, size: 17),
            label: const Text('Check transparent formats'),
          ),
        ),
      if (_probeBusy)
        const Padding(
          padding: EdgeInsets.only(top: 10),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 8),
              Text(
                'Testing this phone\'s encoders…',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
        ),
      if (webmOk == false && movOk == false)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            'Transparent video formats are not supported on '
            'this phone — MP4 and PNG Sequence still work.',
            key: Key('motionExpNoAlpha'),
            style: TextStyle(color: Colors.white38, fontSize: 11.5),
          ),
        ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final r in MotionExportResolution.values)
            _expChip(
              keyName: 'motionExpRes-${r.name}',
              label: r.label,
              selected: res == r,
              onTap: _expBusy ||
                      !motionExportResolutionAvailable(
                        r,
                        durationSec: _scene.durationSec,
                        proActive: ProService.instance.proActive,
                      )
                  ? null
                  : () => setState(() => _expRes = r),
            ),
        ],
      ),
      if (fourKGated)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '4K needs a design of 6 seconds or less — or Pro.',
            key: Key('motionExp4kNote'),
            style: TextStyle(color: Colors.white38, fontSize: 11.5),
          ),
        ),
      if (motionExportQualityApplies(format)) ...[
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final q in MotionExportQuality.values)
              _expChip(
                keyName: 'motionExpQ-${q.name}',
                label: q.label,
                selected: _expQuality == q,
                onTap: _expBusy
                    ? null
                    : () => setState(() => _expQuality = q),
              ),
          ],
        ),
      ],
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(
          'Estimated size $estText · ${size.width}×${size.height} '
          '· $kMotionExportFps fps',
          key: const Key('motionExpEstimate'),
          style: const TextStyle(color: Colors.white38, fontSize: 11.5),
        ),
      ),
      const SizedBox(height: 8),
      SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          key: const Key('motionExpRun'),
          onPressed: _expBusy ? null : _export,
          style: ElevatedButton.styleFrom(
            backgroundColor: _kPurple,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: _expBusy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.file_download_outlined, size: 19),
          label: Text(
            _expBusy
                ? 'Exporting… ${(_expProgress * 100).round()}%'
                : 'Export File',
            style: const TextStyle(
                fontWeight: FontWeight.w700, fontSize: 14),
          ),
        ),
      ),
      if (result != null && !result.format.isSequence)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: OutlinedButton.icon(
            key: const Key('motionExpShare'),
            onPressed: _shareExport,
            icon: const Icon(Icons.share_outlined, size: 17),
            label: Text('Share ${p.basename(result.path)}'),
          ),
        ),
    ];
  }

  // ── Build ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (FeatureGate.isKilled(KillableFeature.motion)) {
      return Scaffold(
        backgroundColor: _kBg,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: const Text('Motion Editor', style: TextStyle(fontSize: 16)),
        ),
        body: const KilledFeatureNotice(),
      );
    }
    final layer = _layer;
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          'Motion Editor',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('motionUndo'),
            tooltip: 'Undo',
            onPressed: _history.canUndo ? _undo : null,
            icon: const Icon(Icons.undo, size: 20),
          ),
          IconButton(
            key: const Key('motionRedo'),
            tooltip: 'Redo',
            onPressed: _history.canRedo ? _redo : null,
            icon: const Icon(Icons.redo, size: 20),
          ),
          IconButton(
            key: const Key('motionReset'),
            tooltip: 'Reset to the opened design',
            onPressed: _sceneChanged ? _resetScene : null,
            icon: const Icon(Icons.restart_alt, size: 20),
          ),
          IconButton(
            key: const Key('motionEditorDuplicate'),
            tooltip: 'Duplicate',
            onPressed: _duplicate,
            icon: const Icon(Icons.copy, size: 20),
          ),
          if (_savedId != null)
            IconButton(
              key: const Key('motionEditorDelete'),
              tooltip: 'Delete',
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
          TextButton(
            key: const Key('motionEditorSave'),
            onPressed: _save,
            child: const Text(
              'SAVE',
              style: TextStyle(
                color: _kCyan,
                fontWeight: FontWeight.w800,
                letterSpacing: 1,
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                // v1.17.0 (G3, Point #34): the preview itself is
                // tappable — a tap hit-tests the layers (topmost
                // first), selects the hit layer AND brings it to
                // the front; a pinch resizes the selected layer
                // (text: font size; others: scale) — the same
                // values the sliders below edit.
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final viewSize = constraints.biggest;
                    return GestureDetector(
                      key: const Key('motionEditorGesture'),
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (details) {
                        final hit = motionLayerAtPoint(
                          scene: _scene,
                          t: _t,
                          point: details.localPosition,
                          viewSize: viewSize,
                        );
                        if (hit == null) return;
                        _history.push(_scene);
                        setState(() {
                          _selId = hit.id;
                          // Bring to front: painter order = list
                          // order, so the hit layer moves last.
                          _scene = _scene.copyWith(
                            layers: [
                              for (final l in _scene.layers)
                                if (l.id != hit.id) l,
                              hit,
                            ],
                          );
                        });
                      },
                      onScaleStart: (details) {
                        final sel = _layer;
                        _pinchBase = sel == null
                            ? null
                            : (sel.type == MotionLayerType.text
                                ? sel.fontSize
                                : sel.scale);
                      },
                      onScaleUpdate: (details) {
                        final base = _pinchBase;
                        if (base == null || details.scale == 1.0) {
                          return;
                        }
                        final sel = _layer;
                        if (sel == null) return;
                        if (sel.type == MotionLayerType.text) {
                          final next = (base * details.scale)
                              .clamp(12.0, 400.0);
                          _updateLayer((l) => l.copyWith(fontSize: next));
                        } else {
                          final next = (base * details.scale)
                              .clamp(0.2, 4.0);
                          _updateLayer((l) => l.copyWith(scale: next));
                        }
                      },
                      onScaleEnd: (_) => _pinchBase = null,
                      child: CustomPaint(
                        key: const Key('motionEditorCanvas'),
                        painter: MotionScenePainter(
                          scene: _scene,
                          t: _t,
                          images: _images,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
            child: Row(
              children: [
                IconButton(
                  key: const Key('motionEditorPlayPause'),
                  onPressed: () =>
                      setState(() => _playing = !_playing),
                  icon: Icon(
                    _playing ? Icons.pause_circle : Icons.play_circle,
                    color: _kCyan,
                    size: 30,
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _t = 0),
                  icon: const Icon(Icons.replay,
                      color: Colors.white70, size: 22),
                ),
                Expanded(
                  child: Slider(
                    key: const Key('motionEditorScrubber'),
                    value: _t.clamp(0, _scene.durationSec),
                    min: 0,
                    max: _scene.durationSec,
                    onChanged: (v) => setState(() {
                      _t = v;
                      _playing = false;
                    }),
                  ),
                ),
                Text(
                  '${_t.toStringAsFixed(1)} / '
                  '${_scene.durationSec.toStringAsFixed(1)}s',
                  style: const TextStyle(
                      color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          _layerChips(),
          // v1.26.0: the status line lives OUTSIDE the scroll
          // area — with the Add-Layer + Keyframes sections the
          // panel grew long enough that save feedback at the
          // top of the list could scroll out of view entirely.
          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _status,
                  key: const Key('motionEditorStatus'),
                  style: const TextStyle(
                      color: Colors.white70, fontSize: 12.5),
                ),
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
              children: [
                _nameField(),
                const SizedBox(height: 10),
                _lagaoButton(),
                ..._addLayerControls(),
                if (layer != null) ..._layerControls(layer),
                ..._sceneControls(),
                // v1.27.0 verification fix: the M6 draft placed
                // the Export section directly under Place on
                // Video, pushing the selected layer's editing
                // controls ~350px down the lazy list — off the
                // first screen and out of the build window
                // (build_v1140/build_v1170 text-layer tests
                // failed). Export is a finishing action: it
                // belongs at the END of the panel, after the
                // editing controls it used to displace.
                ..._exportControls(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _layerChips() {
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        itemCount: _scene.layers.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (ctx, i) {
          final l = _scene.layers[i];
          final selected = _layer?.id == l.id;
          return GestureDetector(
            key: Key('motionLayerChip-${l.id}'),
            onTap: () => setState(() => _selId = l.id),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                gradient: selected
                    ? const LinearGradient(colors: [_kBlue, _kPurple])
                    : null,
                color: selected ? null : _kCard,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: selected ? Colors.transparent : Colors.white12,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_layerIcon(l.type),
                      size: 14,
                      color: selected ? Colors.white : Colors.white54),
                  const SizedBox(width: 6),
                  Text(
                    _layerLabel(l),
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontSize: 12,
                      fontWeight:
                          selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  IconData _layerIcon(MotionLayerType type) => switch (type) {
        MotionLayerType.text => Icons.text_fields,
        MotionLayerType.shape => Icons.square_outlined,
        MotionLayerType.image => Icons.image_outlined,
        MotionLayerType.counter => Icons.numbers,
        MotionLayerType.ticker => Icons.short_text,
        MotionLayerType.chart => Icons.bar_chart,
      };

  String _layerLabel(MotionLayer l) {
    final text = l.text?.trim();
    if (text != null && text.isNotEmpty) {
      return text.length > 14 ? '${text.substring(0, 14)}…' : text;
    }
    return switch (l.type) {
      MotionLayerType.text => 'Text',
      MotionLayerType.shape => 'Shape ${l.shape ?? ''}'.trim(),
      MotionLayerType.image => 'Logo/Image',
      MotionLayerType.counter => 'Counter',
      MotionLayerType.ticker => 'Ticker',
      MotionLayerType.chart => 'Chart',
    };
  }

  Widget _nameField() {
    return TextFormField(
      key: const Key('motionNameField'),
      initialValue: _name,
      onChanged: (v) => _name = v,
      style: const TextStyle(color: Colors.white, fontSize: 14),
      decoration: const InputDecoration(
        labelText: 'Template naam',
        labelStyle: TextStyle(color: Colors.white54, fontSize: 12),
        filled: true,
        fillColor: _kCard,
        border: OutlineInputBorder(
          borderSide: BorderSide(color: Colors.white12),
        ),
        contentPadding:
            EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }

  Widget _lagaoButton() {
    // v1.32.0: while busy the button is the escape hatch —
    // tapping it cancels the in-flight Place on Video instead
    // of leaving the user staring at an endless spinner.
    final busy = _lagaoBusy;
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        key: const Key('motionEditorLagao'),
        onPressed: busy ? _cancelLagao : _lagao,
        style: ElevatedButton.styleFrom(
          backgroundColor: _kBlue,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: busy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.video_library_outlined, size: 19),
        label: Text(
          busy ? 'Cancel' : 'Place on Video',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
        ),
      ),
    );
  }

  // ── Controls ──────────────────────────────────────────────

  List<Widget> _layerControls(MotionLayer layer) {
    final dur = _scene.durationSec;
    return [
      _sectionTitle('Layer — ${_layerLabel(layer)}'),
      // Type-specific controls first: they are what the user
      // came to change.
      ..._typeControls(layer),
      _sectionTitle('Position / Size'),
      _slider(
        'Left-right (X)',
        layer.x / _scene.width,
        0,
        1,
        (v) => _updateLayer((l) => l.copyWith(x: v * _scene.width)),
        format: (v) => '${(v * 100).round()}%',
      ),
      _slider(
        'Up-down (Y)',
        layer.y / _scene.height,
        0,
        1,
        (v) => _updateLayer((l) => l.copyWith(y: v * _scene.height)),
        format: (v) => '${(v * 100).round()}%',
      ),
      _slider(
        'Scale',
        layer.scale,
        0.2,
        3,
        (v) => _updateLayer((l) => l.copyWith(scale: v)),
        format: (v) => '${(v * 100).round()}%',
      ),
      _slider(
        'Opacity',
        layer.opacity,
        0,
        1,
        (v) => _updateLayer((l) => l.copyWith(opacity: v)),
        format: (v) => '${(v * 100).round()}%',
      ),
      _slider(
        'Rotation',
        layer.rotation * 180 / math.pi,
        -180,
        180,
        (v) => _updateLayer((l) => l.copyWith(rotation: v * math.pi / 180)),
        format: (v) => '${v.round()}°',
      ),
      _sectionTitle('Timing'),
      _slider(
        'Start',
        layer.start,
        0,
        dur,
        (v) => _updateLayer((l) => l.copyWith(start: v)),
        format: (v) => '${v.toStringAsFixed(1)}s',
      ),
      _slider(
        'End',
        layer.end ?? dur,
        0,
        dur,
        (v) => _updateLayer(
            (l) => l.copyWith(end: v >= dur ? null : v)),
        format: (v) => '${v.toStringAsFixed(1)}s',
      ),
      _sectionTitle('Animation Style'),
      _styleChips(
        layer.entrance,
        layer.type == MotionLayerType.text
            ? [..._kStyleIds, 'typewriter']
            : _kStyleIds,
        (id) => _updateLayer(
            (l) => l.copyWith(entrance: id == 'none' ? null : id)),
      ),
      _slider(
        'Style speed',
        layer.entranceSec,
        0.1,
        2.5,
        (v) => _updateLayer((l) => l.copyWith(entranceSec: v)),
        format: (v) => '${v.toStringAsFixed(1)}s',
      ),
      const Padding(
        padding: EdgeInsets.only(top: 6, bottom: 2),
        child: Text('Exit style',
            style: TextStyle(color: Colors.white54, fontSize: 12)),
      ),
      _styleChips(
        layer.exit,
        _kExitStyleIds,
        (id) => _updateLayer(
            (l) => l.copyWith(exit: id == 'none' ? null : id)),
      ),
      ..._keyframeControls(layer),
    ];
  }

  List<Widget> _typeControls(MotionLayer layer) {
    switch (layer.type) {
      case MotionLayerType.text:
        return [
          _textField(
            'motionTextField',
            'Text',
            layer.text ?? '',
            (v) => _updateLayer((l) => l.copyWith(text: v)),
          ),
          _slider(
            'Font size',
            layer.fontSize,
            20,
            160,
            (v) => _updateLayer((l) => l.copyWith(fontSize: v)),
            format: (v) => v.round().toString(),
          ),
          _slider(
            'Letter spacing',
            layer.letterSpacing,
            0,
            20,
            (v) => _updateLayer((l) => l.copyWith(letterSpacing: v)),
            format: (v) => v.toStringAsFixed(1),
          ),
          _swatches(
            'Text colour',
            layer.color,
            (c) => _updateLayer((l) => l.copyWith(color: c)),
          ),
          _fontChips(layer),
          SwitchListTile(
            key: const Key('motionBoldSwitch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Bold',
                style: TextStyle(color: Colors.white, fontSize: 13)),
            value: layer.bold,
            onChanged: (v) =>
                _updateLayer((l) => l.copyWith(bold: v)),
          ),
        ];
      case MotionLayerType.shape:
        return [
          _swatches(
            'Fill colour',
            layer.fill,
            (c) => _updateLayer((l) => l.copyWith(fill: c)),
          ),
          _swatches(
            'Gradient end (second colour)',
            layer.fill2,
            (c) => _updateLayer((l) => l.copyWith(fill2: c)),
            allowNone: true,
          ),
          _slider(
            'Corner radius',
            layer.cornerRadius,
            0,
            80,
            (v) => _updateLayer((l) => l.copyWith(cornerRadius: v)),
            format: (v) => v.round().toString(),
          ),
          _swatches(
            'Glow colour',
            layer.glowColor,
            (c) => _updateLayer((l) => l.copyWith(glowColor: c)),
            allowNone: true,
          ),
          _slider(
            'Glow blur',
            layer.glowBlur,
            0,
            60,
            (v) => _updateLayer((l) => l.copyWith(glowBlur: v)),
            format: (v) => v.round().toString(),
          ),
        ];
      case MotionLayerType.image:
        return [
          const Text(
            'Attach your logo or photo to this layer — the file '
            'is saved with the template.',
            style: TextStyle(color: Colors.white54, fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('motionPickImage'),
              onPressed: () => _pickImage(layer),
              icon: const Icon(Icons.image_outlined, size: 18),
              label: Text(
                _imagePaths[layer.imageKey] != null
                    ? 'Photo badlein'
                    : 'Choose logo / photo',
              ),
            ),
          ),
          if (_imagePaths[layer.imageKey] != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                p.basename(_imagePaths[layer.imageKey]!),
                style: const TextStyle(
                    color: Colors.white38, fontSize: 11.5),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ];
      case MotionLayerType.counter:
        return [
          _textField(
            'motionCounterFrom',
            'Start number',
            layer.from.round().toString(),
            (v) => _updateLayer(
                (l) => l.copyWith(from: double.tryParse(v) ?? l.from)),
            numeric: true,
          ),
          _textField(
            'motionCounterTo',
            'Last number',
            layer.to.round().toString(),
            (v) => _updateLayer(
                (l) => l.copyWith(to: double.tryParse(v) ?? l.to)),
            numeric: true,
          ),
          _textField(
            'motionCounterPrefix',
            'Before (prefix)',
            layer.prefix,
            (v) => _updateLayer((l) => l.copyWith(prefix: v)),
          ),
          _textField(
            'motionCounterSuffix',
            'After (suffix)',
            layer.suffix,
            (v) => _updateLayer((l) => l.copyWith(suffix: v)),
          ),
          _textField(
            'motionCounterLabel',
            'Bottom label',
            layer.label ?? '',
            (v) => _updateLayer((l) => l.copyWith(label: v)),
          ),
          _slider(
            'Font size',
            layer.fontSize,
            20,
            160,
            (v) => _updateLayer((l) => l.copyWith(fontSize: v)),
            format: (v) => v.round().toString(),
          ),
          _swatches(
            'Number colour',
            layer.color,
            (c) => _updateLayer((l) => l.copyWith(color: c)),
          ),
        ];
      case MotionLayerType.ticker:
        return [
          _textField(
            'motionTickerText',
            'Ticker text',
            layer.text ?? '',
            (v) => _updateLayer((l) => l.copyWith(text: v)),
          ),
          _slider(
            'Speed',
            layer.speedPxPerSecond,
            40,
            400,
            (v) =>
                _updateLayer((l) => l.copyWith(speedPxPerSecond: v)),
            format: (v) => '${v.round()} px/s',
          ),
          SwitchListTile(
            key: const Key('motionTickerDirSwitch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Urdu direction (right se scroll)',
                style: TextStyle(color: Colors.white, fontSize: 13)),
            value: layer.scrollRight,
            onChanged: (v) =>
                _updateLayer((l) => l.copyWith(scrollRight: v)),
          ),
          _swatches(
            'Band colour',
            layer.bandColor,
            (c) => _updateLayer((l) => l.copyWith(bandColor: c)),
          ),
          _swatches(
            'Text colour',
            layer.color,
            (c) => _updateLayer((l) => l.copyWith(color: c)),
          ),
          _fontChips(layer),
        ];
      case MotionLayerType.chart:
        return [
          _swatches(
            'Bar colour',
            layer.barColor,
            (c) => _updateLayer((l) => l.copyWith(barColor: c)),
          ),
          const Text(
            'Bar values stay the template\'s at this stage '
            'are (values editor in the next stage).',
            style: TextStyle(color: Colors.white38, fontSize: 11.5),
          ),
        ];
    }
  }

  Future<void> _pickImage(MotionLayer layer) async {
    final key = layer.imageKey;
    if (key == null) return;
    final picked =
        await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    // Copy into the app's documents so the saved template keeps
    // working after the gallery cache moves on.
    var path = picked.path;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dest = p.join(
        docs.path,
        'motion_img_${DateTime.now().millisecondsSinceEpoch}'
        '${p.extension(picked.path)}',
      );
      await File(picked.path).copy(dest);
      path = dest;
    } catch (_) {
      // The original path still works for this session.
    }
    if (!mounted) return;
    setState(() => _imagePaths[key] = path);
    await _decodeImage(key, path);
  }

  // ── M5: add/delete layers + keyframes ─────────────────────

  Widget _miniChip({
    Key? key,
    required IconData? icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Color accent = _kCyan,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          gradient: selected
              ? const LinearGradient(colors: [_kBlue, _kPurple])
              : null,
          color: selected ? null : _kCard,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? Colors.transparent : Colors.white12,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon,
                  size: 14,
                  color: selected ? Colors.white : accent),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : Colors.white70,
                fontSize: 12,
                fontWeight:
                    selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _addLayerControls() {
    return [
      _sectionTitle('Add layer'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _miniChip(
            key: const Key('motionAddText'),
            icon: Icons.text_fields,
            label: 'Text',
            selected: false,
            onTap: () => _addLayer(MotionLayerType.text),
          ),
          _miniChip(
            key: const Key('motionAddShape'),
            icon: Icons.square_outlined,
            label: 'Shape',
            selected: false,
            onTap: () => _addLayer(MotionLayerType.shape),
          ),
          _miniChip(
            key: const Key('motionAddImage'),
            icon: Icons.image_outlined,
            label: 'Logo/Image',
            selected: false,
            onTap: () => _addLayer(MotionLayerType.image),
          ),
          _miniChip(
            key: const Key('motionAddCounter'),
            icon: Icons.numbers,
            label: 'Counter',
            selected: false,
            onTap: () => _addLayer(MotionLayerType.counter),
          ),
          _miniChip(
            key: const Key('motionAddTicker'),
            icon: Icons.short_text,
            label: 'Ticker',
            selected: false,
            onTap: () => _addLayer(MotionLayerType.ticker),
          ),
          _miniChip(
            key: const Key('motionAddChart'),
            icon: Icons.bar_chart,
            label: 'Chart',
            selected: false,
            onTap: () => _addLayer(MotionLayerType.chart),
          ),
        ],
      ),
      if (_layer != null) ...[
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: _miniChip(
            key: const Key('motionDeleteLayer'),
            icon: Icons.delete_outline,
            label: 'Delete selected layer',
            selected: false,
            accent: const Color(0xFFFF5A76),
            onTap: _deleteSelectedLayer,
          ),
        ),
      ],
    ];
  }

  void _addLayer(MotionLayerType type) {
    final id =
        'layer${DateTime.now().millisecondsSinceEpoch}';
    final cx = _scene.width / 2;
    final cy = _scene.height / 2;
    final layer = switch (type) {
      MotionLayerType.text => MotionLayer(
          id: id,
          type: type,
          x: cx,
          y: cy,
          width: 900,
          text: 'New Text',
          fontSize: 72,
          entrance: 'fadeIn',
        ),
      MotionLayerType.shape => MotionLayer(
          id: id,
          type: type,
          x: cx,
          y: cy,
          width: 320,
          height: 190,
          shape: 'rounded',
          fill: 0xFF2E7CF6,
          entrance: 'zoomIn',
        ),
      MotionLayerType.image => MotionLayer(
          id: id,
          type: type,
          x: cx,
          y: cy,
          width: 260,
          height: 260,
          // Its own image key: the picker fills THIS layer only.
          imageKey: id,
          placeholderText: 'TJ',
          entrance: 'zoomIn',
        ),
      MotionLayerType.counter => MotionLayer(
          id: id,
          type: type,
          x: cx,
          y: cy,
          width: 700,
          from: 0,
          to: 1000,
          label: 'COUNT',
          fontSize: 92,
        ),
      MotionLayerType.ticker => MotionLayer(
          id: id,
          type: type,
          x: cx,
          y: _scene.height - 60,
          width: _scene.width,
          height: 64,
          text: 'Type ticker text • ',
          bandColor: 0xFFB00020,
          bandHeight: 64,
          fontSize: 34,
        ),
      MotionLayerType.chart => MotionLayer(
          id: id,
          type: type,
          x: cx,
          y: cy,
          width: 720,
          height: 320,
          values: const [0.4, 0.7, 0.55],
          barColor: 0xFF22D3EE,
        ),
    };
    _history.push(_scene);
    setState(() {
      _scene = _scene.copyWith(layers: [..._scene.layers, layer]);
      _selId = id;
      _kfTime = null;
    });
  }

  void _deleteSelectedLayer() {
    final sel = _layer;
    if (sel == null) return;
    _history.push(_scene);
    setState(() {
      final layers = [
        for (final l in _scene.layers)
          if (l.id != sel.id) l,
      ];
      _scene = _scene.copyWith(layers: layers);
      _selId = layers.isEmpty ? '' : layers.first.id;
      _kfTime = null;
    });
  }

  static const _kfPropertyLabels = <MotionProperty, String>{
    MotionProperty.opacity: 'Opacity',
    MotionProperty.scale: 'Scale',
    MotionProperty.positionX: 'Position X',
    MotionProperty.positionY: 'Position Y',
    MotionProperty.rotationDeg: 'Rotation',
  };

  static const _kfEasingLabels = <MotionEasing, String>{
    MotionEasing.linear: 'Linear',
    MotionEasing.easeIn: 'Ease In',
    MotionEasing.easeOut: 'Ease Out',
    MotionEasing.easeInOut: 'Ease In-Out',
    MotionEasing.bounceOut: 'Bounce',
  };

  (double, double) _kfRange(MotionProperty p) => switch (p) {
        MotionProperty.opacity => (0.0, 1.0),
        MotionProperty.scale => (0.2, 3.0),
        MotionProperty.positionX => (0.0, _scene.width),
        MotionProperty.positionY => (0.0, _scene.height),
        MotionProperty.rotationDeg => (-180.0, 180.0),
      };

  String _kfFormat(MotionProperty p, double v) => switch (p) {
        MotionProperty.opacity => '${(v * 100).round()}%',
        MotionProperty.scale => '${(v * 100).round()}%',
        MotionProperty.positionX => '${v.round()} px',
        MotionProperty.positionY => '${v.round()} px',
        MotionProperty.rotationDeg => '${v.round()}°',
      };

  /// The KEYFRAMES section for [layer]. The track model is
  /// DERIVED from the scene layer on every build
  /// (keyframeSetFromLayer) and every edit writes the whole
  /// set back through the converter — the scene stays the
  /// single source of truth, so the preview (which paints the
  /// scene via the shared evaluator) always shows exactly
  /// what export will render.
  List<Widget> _keyframeControls(MotionLayer layer) {
    final set = keyframeSetFromLayer(layer);
    final track = set.trackFor(_kfProperty);
    MotionTrackKeyframe? selKf;
    if (_kfTime != null) {
      for (final kf in track.keyframes) {
        if (kf.timeSec == _kfTime) {
          selKf = kf;
          break;
        }
      }
    }
    // Final alias: promotable to non-null inside the
    // selected-keyframe controls (closures capture it).
    final sk = selKf;
    final range = _kfRange(_kfProperty);

    void writeSet(MotionKeyframeSet next) =>
        _updateLayer((l) => layerWithKeyframeSet(l, next));

    return [
      _sectionTitle('Keyframes'),
      Wrap(
        spacing: 7,
        runSpacing: 7,
        children: [
          for (final p in MotionProperty.values)
            _miniChip(
              key: Key('motionKfProp-${p.name}'),
              icon: null,
              label: _kfPropertyLabels[p]!,
              selected: _kfProperty == p,
              onTap: () => setState(() {
                _kfProperty = p;
                _kfTime = null;
              }),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerLeft,
        child: _miniChip(
          key: const Key('motionKfAdd'),
          icon: Icons.add,
          label:
              'Add keyframe at ${_t.toStringAsFixed(1)}s',
          selected: false,
          onTap: () {
            final t = _t.clamp(0.0, _scene.durationSec).toDouble();
            final value =
                scenePropertyValueAt(layer, _kfProperty, t);
            writeSet(
                addKeyframeSeeded(set, layer, _kfProperty, t, value));
            setState(() => _kfTime = t);
          },
        ),
      ),
      if (track.isEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            'No keyframes on this property yet — the layer '
            'holds its base value.',
            style: TextStyle(color: Colors.white38, fontSize: 12),
          ),
        )
      else ...[
        const SizedBox(height: 10),
        for (final kf in track.keyframes)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GestureDetector(
              key: Key(
                  'motionKfRow-${(kf.timeSec * 1000).round()}'),
              onTap: () => setState(() {
                _t = kf.timeSec;
                _playing = false;
                _kfTime = kf.timeSec;
              }),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _kCard,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: selKf?.timeSec == kf.timeSec
                        ? _kCyan
                        : Colors.white12,
                    width: selKf?.timeSec == kf.timeSec ? 1.6 : 1,
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.diamond,
                        size: 12, color: _kCyan),
                    const SizedBox(width: 8),
                    Text(
                      '${kf.timeSec.toStringAsFixed(1)}s',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _kfFormat(_kfProperty, kf.value),
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12.5),
                      ),
                    ),
                    Text(
                      _kfEasingLabels[kf.easing]!,
                      style: const TextStyle(
                          color: Colors.white38, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
      if (sk != null) ...[
        _slider(
          'Keyframe value',
          sk.value.clamp(range.$1, range.$2).toDouble(),
          range.$1,
          range.$2,
          (v) => writeSet(set.withTrack(
              track.addOrReplace(sk.copyWith(value: v)))),
          format: (v) => _kfFormat(_kfProperty, v),
        ),
        const Padding(
          padding: EdgeInsets.only(top: 6, bottom: 6),
          child: Text(
            'Easing — how this point flows into the NEXT one',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            for (final e in MotionEasing.values)
              _miniChip(
                key: Key('motionKfEase-${e.name}'),
                icon: null,
                label: _kfEasingLabels[e]!,
                selected: sk.easing == e,
                onTap: () => writeSet(set.withTrack(track
                    .addOrReplace(sk.copyWith(easing: e)))),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: _miniChip(
            key: const Key('motionKfDelete'),
            icon: Icons.delete_outline,
            label: 'Delete this keyframe',
            selected: false,
            accent: const Color(0xFFFF5A76),
            onTap: () {
              writeSet(set.withTrack(track.removeAt(sk.timeSec)));
              setState(() => _kfTime = null);
            },
          ),
        ),
      ],
    ];
  }

  List<Widget> _sceneControls() {
    // M5: scene-level edits join the same undo history.
    void sceneEdit(MotionScene Function(MotionScene) f) {
      _history.push(_scene);
      setState(() => _scene = f(_scene));
    }

    return [
      _sectionTitle('Scene'),
      _slider(
        'Duration',
        _scene.durationSec,
        2,
        10,
        (v) => sceneEdit((s) => s.copyWith(durationSec: v)),
        format: (v) => '${v.toStringAsFixed(1)}s',
      ),
      _swatches(
        'Background colour',
        _scene.bgColor,
        (c) => sceneEdit((s) => s.copyWith(bgColor: c)),
      ),
      _swatches(
        'Background gradient end',
        _scene.bgColor2,
        (c) => sceneEdit((s) => s.copyWith(bgColor2: c)),
        allowNone: true,
      ),
    ];
  }

  // ── Small building blocks ─────────────────────────────────

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 6),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          color: _kCyan,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.4,
        ),
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged, {
    required String Function(double) format,
  }) {
    final v = value.clamp(min, max);
    return Row(
      children: [
        SizedBox(
          width: 108,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Expanded(
          child: Slider(
            value: v,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            format(v),
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _swatches(
    String label,
    int? current,
    ValueChanged<int?> onPick, {
    bool allowNone = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style:
                  const TextStyle(color: Colors.white70, fontSize: 12.5)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (allowNone)
                GestureDetector(
                  onTap: () => onPick(null),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: current == null ? _kCyan : Colors.white24,
                        width: current == null ? 2.4 : 1,
                      ),
                    ),
                    child: const Icon(Icons.block,
                        size: 15, color: Colors.white54),
                  ),
                ),
              for (final c in _kPalette)
                GestureDetector(
                  onTap: () => onPick(c),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(c),
                      border: Border.all(
                        color: current == c ? _kCyan : Colors.white24,
                        width: current == c ? 2.6 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _styleChips(
    String? current,
    List<String> ids,
    ValueChanged<String> onPick,
  ) {
    final value = current ?? 'none';
    return Wrap(
      spacing: 7,
      runSpacing: 7,
      children: [
        for (final id in ids)
          GestureDetector(
            onTap: () => onPick(id),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                gradient: value == id
                    ? const LinearGradient(colors: [_kBlue, _kPurple])
                    : null,
                color: value == id ? null : _kCard,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: value == id ? Colors.transparent : Colors.white12,
                ),
              ),
              child: Text(
                id,
                style: TextStyle(
                  color: value == id ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight:
                      value == id ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _fontChips(MotionLayer layer) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Font',
              style: TextStyle(color: Colors.white70, fontSize: 12.5)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final f in _kFonts)
                GestureDetector(
                  onTap: () =>
                      _updateLayer((l) => l.copyWith(fontFamily: f.$1)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      gradient: layer.fontFamily == f.$1
                          ? const LinearGradient(
                              colors: [_kBlue, _kPurple])
                          : null,
                      color: layer.fontFamily == f.$1 ? null : _kCard,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: layer.fontFamily == f.$1
                            ? Colors.transparent
                            : Colors.white12,
                      ),
                    ),
                    child: Text(
                      f.$2,
                      style: TextStyle(
                        color: layer.fontFamily == f.$1
                            ? Colors.white
                            : Colors.white70,
                        fontSize: 12,
                        fontWeight: layer.fontFamily == f.$1
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _textField(
    String key,
    String label,
    String initial,
    ValueChanged<String> onChanged, {
    bool numeric = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: TextFormField(
        // Keyed by field + selected layer: switching layers
        // rebuilds the field with that layer's value (no shared
        // controller to leak or dispose early).
        key: Key('$key-${_layer?.id ?? ''}'),
        initialValue: initial,
        onChanged: onChanged,
        keyboardType: numeric ? TextInputType.number : TextInputType.text,
        style: const TextStyle(color: Colors.white, fontSize: 13.5),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(color: Colors.white54, fontSize: 12),
          filled: true,
          fillColor: _kCard,
          border: const OutlineInputBorder(
            borderSide: BorderSide(color: Colors.white12),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
      ),
    );
  }
}
