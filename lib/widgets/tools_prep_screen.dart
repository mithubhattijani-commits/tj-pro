import 'dart:async';

import 'package:flutter/material.dart';

import '../services/first_run_prep_service.dart';

/// v1.17.0 (G5, Point #37d): the one-time "Preparing your
/// tools" screen. AUTO-DOWNLOAD (2026-11-29, staged for
/// v1.31.0): Home now starts the preparation in the background
/// with no screen — this screen is the DETAIL view, opened from
/// the Home banner or from Engines, and it joins the run already
/// in flight (single-flight [FirstRunPrepService.run] + the
/// shared [FirstRunPrepService.backgroundProgress] notifier, so
/// its progress is live from the first frame). It is also the
/// retry surface when items fail.
///
/// The user can leave with "Later" — the run keeps going in
/// the background, and whatever is missing is simply prepared
/// again on the next launch (readiness is verified on disk,
/// never assumed). Failures are listed by name at the end;
/// the owning tools keep their own honest at-use errors.
///
/// Point #38 (v1.24.0): the user's recording showed the
/// failure text and the progress UI alternating frame by
/// frame after Retry. Three root causes, all fixed here and
/// in the service: (1) _start had no re-entrancy guard, so a
/// fast double-tap ran two passes whose completions landed
/// interleaved state; (2) the service answered a concurrent
/// call with a fake failure label, which this screen rendered
/// as a real failed download while the true run was still
/// going; (3) a (re)start never cleared the previous run's
/// progress, so its label and percentage flashed inside the
/// new run, and every already-ready item re-emitted within a
/// few frames — a burst of label changes that read as
/// flicker. Now: one run at a time, a restart clears the old
/// run's state in the SAME setState that enters the running
/// state, and progress rebuilds only when the visible label
/// or percentage actually changes. The three visual states
/// stay mutually exclusive by construction.
typedef ToolsPrepRunner = Future<List<String>> Function({
  required String kasheedaUrl,
  void Function(PrepProgress progress)? onProgress,
});

class ToolsPrepScreen extends StatefulWidget {
  const ToolsPrepScreen({super.key, required this.kasheedaUrl, this.runner});

  final String kasheedaUrl;

  /// Test seam: replaces [FirstRunPrepService.run] so widget
  /// tests can drive the screen's states deterministically.
  /// Production passes nothing and gets the real service.
  final ToolsPrepRunner? runner;

  @override
  State<ToolsPrepScreen> createState() => _ToolsPrepScreenState();
}

class _ToolsPrepScreenState extends State<ToolsPrepScreen> {
  PrepProgress? _progress;
  bool _running = true;
  bool _starting = false;
  List<String> _failed = const [];

  @override
  void initState() {
    super.initState();
    // AUTO-DOWNLOAD (2026-11-29): the run may already be in
    // flight in the background (started by Home with no screen).
    // The single-flight run() joins it but does not wire its
    // onProgress to a second caller — so this screen also listens
    // to the shared notifier, and shows the live label +
    // percentage of the run it joined.
    FirstRunPrepService.backgroundProgress.addListener(
      _onBackgroundProgress,
    );
    unawaited(_start());
  }

  @override
  void dispose() {
    FirstRunPrepService.backgroundProgress.removeListener(
      _onBackgroundProgress,
    );
    super.dispose();
  }

  void _onBackgroundProgress() {
    final p = FirstRunPrepService.backgroundProgress.value;
    if (p != null) _onProgress(p);
  }

  /// One place for every progress emission (the runner's
  /// callback AND the background notifier): rebuild only when
  /// what the user can see (the label, the rounded percentage)
  /// actually changed.
  void _onProgress(PrepProgress p) {
    if (!mounted) return;
    final last = _progress;
    if (last != null &&
        last.label == p.label &&
        (last.overall * 100).round() == (p.overall * 100).round()) {
      return;
    }
    setState(() => _progress = p);
  }

  Future<void> _start() async {
    // Single-flight: a second tap while a run is live (or
    // while its first frame has not rebuilt yet) is ignored —
    // the live run's own completion lands the end state.
    if (_starting) return;
    _starting = true;
    try {
      // Atomic transition: entering the running state clears
      // the previous run's failures AND its progress in one
      // setState, so no frame ever mixes the two runs.
      setState(() {
        _running = true;
        _failed = const [];
        _progress = null;
      });
      final run = widget.runner ?? FirstRunPrepService.run;
      final failed = await run(
        kasheedaUrl: widget.kasheedaUrl,
        onProgress: _onProgress,
      );
      if (!mounted) return;
      setState(() {
        _running = false;
        _failed = failed;
      });
    } finally {
      _starting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalMb = FirstRunPrepService.items().fold<int>(
          0,
          (a, i) => a + i.weightBytes,
        ) ~/
        (1024 * 1024);
    final pct = ((_progress?.overall ?? 0) * 100).round();
    return Scaffold(
      appBar: AppBar(title: const Text('Preparing your tools')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'One-time setup',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Jaani Studio is downloading the AI models and assets its '
              'tools need (about $totalMb MB). This happens only '
              'once — afterwards every tool opens instantly, with '
              'no waiting in the middle of your work. Wi-Fi is '
              'recommended.',
              style: const TextStyle(fontSize: 13.5, height: 1.45),
            ),
            const SizedBox(height: 28),
            if (_running) ...[
              LinearProgressIndicator(value: _progress?.overall ?? 0),
              const SizedBox(height: 12),
              Text(
                _progress == null
                    ? 'Starting…'
                    : '${_progress!.label} — $pct%',
                style: const TextStyle(fontSize: 13),
              ),
              const Spacer(),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Later — continue in background'),
              ),
            ] else if (_failed.isEmpty) ...[
              const Icon(Icons.check_circle, size: 52, color: Colors.green),
              const SizedBox(height: 12),
              const Text(
                'All tools are ready.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Start using Jaani Studio'),
              ),
            ] else ...[
              const Text(
                'Some downloads did not finish (usually the '
                'internet). These tools will simply download '
                'their model when first opened, or you can retry '
                'now:',
                style: TextStyle(fontSize: 13.5, height: 1.45),
              ),
              const SizedBox(height: 12),
              for (final f in _failed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 16,
                        color: Colors.orange,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(f)),
                    ],
                  ),
                ),
              const Spacer(),
              FilledButton(
                onPressed: () => unawaited(_start()),
                child: const Text('Retry'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Continue anyway'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
