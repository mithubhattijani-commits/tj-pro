/// Engines (AI models) manager — audit 2026-11-29, user request.
///
/// The app's AI tools download ~300 MB of ONNX models the first time
/// they are used (automatic download, unchanged). This screen is the
/// ADDITIONAL manual option: every engine listed with its size and
/// its on-disk status (Downloaded / Partial / Not downloaded), and a
/// per-engine Download / Repair button. Nothing here removes the
/// automatic download — a tool still fetches its own model on first
/// use; this screen only lets the user do it ahead of time and SEE
/// what is already on the phone.
///
/// Status is read from disk ([ModelPackService.isReady] — exact-size
/// check, never assumed), and a download goes through the same
/// [ModelPackService.ensurePack] the tools use, so a manual download
/// and an automatic one can never disagree about what "ready" means.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/model_pack_service.dart';

/// Display name + what the engine powers, per pack id.
const Map<String, (String, String)> kEngineInfo = {
  'shruti_ur': (
    'Urdu Captions (Shruti)',
    'Urdu auto-captions for News Studio',
  ),
  'migan': ('Object Remove (Mi-GAN)', 'Photo object remove'),
  'birefnet_fp16': (
    'Background Remover (BiRefNet)',
    'Photo + reporter background remove',
  ),
  'esrgan': ('Photo Enhance (Real-ESRGAN)', '4x photo enhance'),
  'depth_v2_small': ('Depth / Bokeh', 'Portrait depth + bokeh'),
  'modnet': ('Portrait Matte (MODNet)', 'Portrait background matte'),
  'rife_v46': ('Slow-Mo (RIFE)', 'Export slow-motion interpolation'),
  'fns_udnie': ('Artistic Style — Udnie', 'Photo artistic style'),
  'fns_mosaic': ('Artistic Style — Mosaic', 'Photo artistic style'),
  'fns_rain': (
    'Artistic Style — Rain Princess',
    'Photo artistic style',
  ),
  'rnnoise_models': ('Noise Reduction (RNNoise)', 'Voice noise reduction'),
  // DFN3 (DeepFilterNet 3) — Voice Enhance upgrade: AI denoise +
  // dereverb, replaces RNNoise as the default enhance path.
  'dfn3': (
    'Voice Enhance (DeepFilterNet 3)',
    'AI voice cleanup — denoise + dereverb',
  ),
  // v1.30.0 — free photo upgrades (downloadable packs, fetched
  // once, then offline). Sizes are the exact pinned bytes from
  // ModelPackService.packs.
  'lama_outpaint_512': (
    'AI Outpaint (LaMa)',
    'Photo AI outpaint — grows the photo outward',
  ),
  'gfpgan_v14_int8': (
    'Face Restore (GFPGAN v1.4)',
    'Photo restore — sharpens blurry faces',
  ),
  'ddcolor_tiny_512': (
    'Photo Colorize (DDColor)',
    'Photo restore — colorizes black & white photos',
  ),
  'mobile_sam_vit_t': (
    'Smart Select (MobileSAM)',
    'Photo markup — tap an object to select it',
  ),
};

/// Human size: 114538221 -> "109.2 MB", 299741 -> "292.7 KB".
String formatEngineSize(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

enum _EngineStatus { downloaded, partial, missing, downloading, failed }

class EnginesScreen extends StatefulWidget {
  const EnginesScreen({super.key});

  @override
  State<EnginesScreen> createState() => _EnginesScreenState();
}

class _EnginesScreenState extends State<EnginesScreen> {
  final Map<String, _EngineStatus> _status = {};
  final Map<String, double> _progress = {};
  final Map<String, String?> _error = {};
  bool _loading = true;
  bool _downloadingAll = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final next = <String, _EngineStatus>{};
    for (final pack in ModelPackService.packs) {
      if (_status[pack.id] == _EngineStatus.downloading) {
        next[pack.id] = _EngineStatus.downloading;
        continue;
      }
      final ready =
          await ModelPackService.instance.isReady(pack.id).catchError(
                (_) => false,
              );
      if (ready) {
        next[pack.id] = _EngineStatus.downloaded;
      } else if (await ModelPackService.instance
          .hasPartialFiles(pack.id)
          .catchError((_) => false)) {
        next[pack.id] = _EngineStatus.partial;
      } else {
        next[pack.id] = _EngineStatus.missing;
      }
    }
    if (!mounted) return;
    setState(() {
      _status
        ..clear()
        ..addAll(next);
      _loading = false;
    });
  }

  int get _downloadedCount => _status.values
      .where((s) => s == _EngineStatus.downloaded)
      .length;

  int get _downloadedBytes {
    var total = 0;
    for (final pack in ModelPackService.packs) {
      if (_status[pack.id] == _EngineStatus.downloaded) {
        total += pack.files.fold<int>(0, (s, f) => s + f.expectedBytes);
      }
    }
    return total;
  }

  static int get _totalBytes => ModelPackService.packs.fold<int>(
        0,
        (t, p) => t + p.files.fold<int>(0, (s, f) => s + f.expectedBytes),
      );

  Future<void> _download(String packId) async {
    if (_status[packId] == _EngineStatus.downloading) return;
    setState(() {
      _status[packId] = _EngineStatus.downloading;
      _progress[packId] = 0;
      _error[packId] = null;
    });
    final ok = await ModelPackService.instance.ensurePack(
      packId,
      onProgress: (v) {
        if (mounted) setState(() => _progress[packId] = v);
      },
    ).catchError((_) => false);
    if (!mounted) return;
    setState(() {
      if (ok) {
        _status[packId] = _EngineStatus.downloaded;
        _progress.remove(packId);
      } else {
        _status[packId] = _EngineStatus.failed;
        _error[packId] = ModelPackService.describeFailure(
          ModelPackService.instance.lastFailure,
        );
      }
    });
  }

  Future<void> _downloadAllMissing() async {
    if (_downloadingAll) return;
    setState(() => _downloadingAll = true);
    for (final pack in ModelPackService.packs) {
      if (_status[pack.id] != _EngineStatus.downloaded) {
        await _download(pack.id);
      }
    }
    if (mounted) setState(() => _downloadingAll = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Engines')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$_downloadedCount of ${ModelPackService.packs.length} engines downloaded',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${formatEngineSize(_downloadedBytes)} of ${formatEngineSize(_totalBytes)} on this phone',
                          style: const TextStyle(color: Colors.grey),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Tools still download what they need automatically '
                          'the first time you use them — this screen is only '
                          'for downloading ahead of time and seeing what is '
                          'already here.',
                          style: TextStyle(color: Colors.grey, fontSize: 12),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          key: const Key('enginesDownloadAllButton'),
                          onPressed:
                              _downloadingAll ? null : _downloadAllMissing,
                          icon: const Icon(Icons.download, size: 18),
                          label: Text(
                            _downloadingAll
                                ? 'Downloading…'
                                : 'Download all missing',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                for (final pack in ModelPackService.packs)
                  _EngineRow(
                    pack: pack,
                    status: _status[pack.id] ?? _EngineStatus.missing,
                    progress: _progress[pack.id],
                    error: _error[pack.id],
                    onDownload: () => _download(pack.id),
                  ),
              ],
            ),
    );
  }
}

class _EngineRow extends StatelessWidget {
  const _EngineRow({
    required this.pack,
    required this.status,
    required this.progress,
    required this.error,
    required this.onDownload,
  });

  final ModelPack pack;
  final _EngineStatus status;
  final double? progress;
  final String? error;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    final info = kEngineInfo[pack.id];
    final name = info?.$1 ?? pack.id;
    final desc = info?.$2 ?? '';
    final size = pack.files.fold<int>(0, (s, f) => s + f.expectedBytes);
    final (label, color) = switch (status) {
      _EngineStatus.downloaded => ('Downloaded', Colors.green),
      _EngineStatus.partial => ('Partial', Colors.orange),
      _EngineStatus.missing => ('Not downloaded', Colors.grey),
      _EngineStatus.downloading => ('Downloading…', Colors.blue),
      _EngineStatus.failed => ('Failed', Colors.red),
    };
    return Card(
      key: Key('engineRow-${pack.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      if (desc.isNotEmpty)
                        Text(
                          desc,
                          style: const TextStyle(
                            color: Colors.grey,
                            fontSize: 12,
                          ),
                        ),
                      Text(
                        formatEngineSize(size),
                        style: const TextStyle(
                          color: Colors.grey,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Chip(
                  key: Key('engineStatus-${pack.id}'),
                  label: Text(label),
                  backgroundColor: color.withValues(alpha: 0.15),
                  labelStyle: TextStyle(color: color, fontSize: 12),
                ),
              ],
            ),
            if (status == _EngineStatus.downloading &&
                progress != null) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 4),
              Text('${(progress! * 100).round()}%'),
            ],
            if (error != null) ...[
              const SizedBox(height: 6),
              Text(
                error!,
                style: const TextStyle(color: Colors.red, fontSize: 12),
              ),
            ],
            if (status != _EngineStatus.downloaded &&
                status != _EngineStatus.downloading) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: Key('engineDownload-${pack.id}'),
                onPressed: onDownload,
                icon: const Icon(Icons.download, size: 16),
                label: Text(
                  status == _EngineStatus.failed
                      ? 'Retry download'
                      : status == _EngineStatus.partial
                          ? 'Repair download'
                          : 'Download',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
