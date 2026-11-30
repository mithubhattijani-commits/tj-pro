/// Shared reel-export card for the News Maker and the One Click AI
/// News Maker (Phase 7).
///
/// REAL controls, no fake buttons:
///   - The full export form, embedded in place
///     ([ExportPanelContent]: quality / fps / bitrate / audio /
///     aspect + size estimate + live progress + retry + poster
///     export) — Bug 5: no second page any more. Top Export →
///     panel → Export starts the file directly, one tap in the
///     panel. The card's old quality selector is gone; the
///     panel's selector is the single source.
///   - "Open in Timeline" is GONE (Bug 6): it was the door out of
///     export into the Video Editor, whose tool rail carries the
///     Split the user saw inside export. Split itself is untouched
///     — it lives where it belongs, in the editor and the Media
///     panel's clip controls.
///   - Intro state row — shows whether the 10 s intro is cached, and
///     offers a real download only when a download URL is configured;
///     when the intro is not hosted yet the row says so plainly and
///     the export runs without it (never a fake "intro added").
///
/// The music picker and the intro row are also public widgets
/// ([ExportMusicPicker], [ExportIntroRow]) — the Maker's Export
/// panel shows them in its own drill-down sections (§10 Item A),
/// so the card and the Maker never drift.
library;

import 'package:flutter/material.dart';

import '../../app_config.dart';
import '../../services/asset_download_service.dart';
import '../../services/reel_export_service.dart';
import '../breaking_templates.dart';
import '../channel_preset.dart';
import '../news_project.dart';
import 'export_panel.dart';

class ReelExportCard extends StatefulWidget {
  const ReelExportCard({
    super.key,
    required this.project,
    required this.preset,
  });

  final NewsProject project;
  final ChannelPreset preset;

  @override
  State<ReelExportCard> createState() => _ReelExportCardState();
}

class _ReelExportCardState extends State<ReelExportCard> {
  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Export Reel',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 4),
            Text(
              '${widget.project.clipPaths.length} clips • '
              '${widget.project.voiceoverPath == null ? 'voiceover nahi bani' : 'voiceover tayyar'} • '
              '${widget.project.templateKind == 'nigraanFinal' ? 'Final 3-Ribbon' : widget.project.templateKind == 'breaking' ? 'Breaking' : 'Classic'} template',
              style: const TextStyle(color: Colors.grey, fontSize: 12),
            ),
            if (widget.project.videoTemplateId.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Video intro: '
                '${VideoIntroTemplate.fromId(widget.project.videoTemplateId)?.label ?? widget.project.videoTemplateId}'
                ' • Ticker direction: '
                '${widget.project.effectiveTickerDirection == RibbonDirection.rtl ? 'Left' : 'Right'}',
                key: const Key('exportVideoIntroLine'),
                style: const TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ],
            const SizedBox(height: 12),
            // Bug 5: the export form, embedded in place — the
            // Export button is its first row, so it stays
            // reachable in the panel's short viewport.
            ExportPanelContent(
              project: widget.project,
              preset: widget.preset,
            ),
            const SizedBox(height: 12),
            const Text(
              'Background music — built-in (FREE)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
            const SizedBox(height: 8),
            ExportMusicPicker(project: widget.project),
            const SizedBox(height: 12),
            const ExportIntroRow(),
          ],
        ),
      ),
    );
  }
}

/// Built-in background music picker (v1.2.0 §2.4): a
/// [BuiltInNewsMusic] asset path, or null = none. Persisted on
/// the project the moment it changes. Built-in music is FREE.
/// Just the chips — the caller supplies the title (the card's
/// 'Background music — built-in (FREE)' or the Maker's 'Music'
/// section label).
class ExportMusicPicker extends StatefulWidget {
  const ExportMusicPicker({super.key, required this.project});

  final NewsProject project;

  @override
  State<ExportMusicPicker> createState() => _ExportMusicPickerState();
}

class _ExportMusicPickerState extends State<ExportMusicPicker> {
  String? _musicAsset;

  @override
  void initState() {
    super.initState();
    _musicAsset = widget.project.backgroundMusicAsset;
  }

  void _selectMusic(String? assetPath) {
    setState(() => _musicAsset = assetPath);
    widget.project.backgroundMusicAsset = assetPath;
    NewsProjectStore.save(widget.project);
  }

  @override
  Widget build(BuildContext context) {
    // §10 Item A: ONE horizontal rail, the editors' choice row
    // (same as the Library transition picker) — a Wrap stacked
    // the five chips into 272 px in a wide test font and the
    // Music section scrolled. The rail is one row tall.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            key: const Key('exportMusic-none'),
            label: const Text('No music'),
            selected: _musicAsset == null,
            onSelected: (_) => _selectMusic(null),
          ),
          const SizedBox(width: 8),
          ...BuiltInNewsMusic.defaults().map((music) {
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: Key('exportMusic-${music.id}'),
                label: Text('${music.label} • FREE'),
                selected: _musicAsset == music.assetPath,
                onSelected: (_) => _selectMusic(music.assetPath),
              ),
            );
          }),
        ],
      ),
    );
  }
}

/// Intro state row — shows whether the 10 s intro is cached, and
/// offers a real download only when a download URL is configured;
/// when the intro is not hosted yet the row says so plainly and
/// the export runs without it (never a fake "intro added").
class ExportIntroRow extends StatefulWidget {
  const ExportIntroRow({super.key});

  @override
  State<ExportIntroRow> createState() => _ExportIntroRowState();
}

class _ExportIntroRowState extends State<ExportIntroRow> {
  IntroAvailability? _intro;
  bool _introBusy = false;
  String _introMessage = '';

  @override
  void initState() {
    super.initState();
    _checkIntro();
  }

  Future<void> _checkIntro() async {
    final state = await ReelExportService.introState();
    if (!mounted) return;
    setState(() => _intro = state);
  }

  Future<void> _downloadIntro() async {
    if (_introBusy) return;
    setState(() {
      _introBusy = true;
      _introMessage = 'Intro is downloading…';
    });
    try {
      await const AssetDownloadService().getIntroVideo(
        url: AppConfig.nigraanIntroUrl,
      );
      if (!mounted) return;
      setState(() {
        _intro = IntroAvailability.ready;
        _introMessage = 'Intro downloaded — it will apply in the export.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _introMessage = 'Intro did not download: $e');
    } finally {
      if (mounted) setState(() => _introBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final intro = _intro;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                intro == null
                    ? 'Checking the intro…'
                    : intro == IntroAvailability.ready
                        ? 'Intro (10s): ready — it will apply in the export.'
                        : intro == IntroAvailability.notDownloaded
                            ? 'Intro (10s): not downloaded yet.'
                            : 'Intro (10s): not hosted yet — the export will happen without the intro.',
                style: const TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ),
            if (intro == IntroAvailability.notDownloaded)
              TextButton(
                key: const Key('downloadIntroButton'),
                onPressed: _introBusy ? null : _downloadIntro,
                child: Text(
                  _introBusy ? 'Download…' : 'Download',
                ),
              ),
          ],
        ),
        if (_introMessage.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            _introMessage,
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      ],
    );
  }
}
