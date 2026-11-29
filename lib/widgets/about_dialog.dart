import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'help_whatsapp_button.dart';

/// About dialog — user order 2026-11-29 (staged for v1.32.0): this
/// dialog shows ONLY the app version, the developer, and a Help
/// option with the owner's WhatsApp number. It NEVER shows
/// diagnostics, logs or stack traces.
///
/// The old dialog rendered CrashGuard's stored diagnostics here, so
/// every recorded error — e.g. the RemoteConfig admin-banner fetch
/// timing out on a slow network — appeared in About as raw stack
/// traces. Diagnostics still exist for the bug-report flow
/// (FeedbackScreen), they just never surface in About.
///
/// The dialog opens immediately and the version line fills in when
/// the package-info read resolves: the version is nice to have, and
/// a slow (or failing) platform read must never delay or block
/// About from opening.
class JaaniAboutDialog extends StatefulWidget {
  const JaaniAboutDialog({super.key, this.versionLabel});

  /// Test seam: when given, this exact version string is shown
  /// instead of reading PackageInfo (no platform channel in
  /// widget tests).
  final String? versionLabel;

  /// Opens the About dialog at once. Never throws.
  static Future<void> show(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => const JaaniAboutDialog(),
    );
  }

  @override
  State<JaaniAboutDialog> createState() => _JaaniAboutDialogState();
}

class _JaaniAboutDialogState extends State<JaaniAboutDialog> {
  String? _version;

  @override
  void initState() {
    super.initState();
    if (widget.versionLabel != null) {
      _version = widget.versionLabel;
    } else {
      _loadVersion();
    }
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final String build = info.buildNumber;
      final String version =
          build.isEmpty ? info.version : '${info.version} ($build)';
      if (!mounted) return;
      setState(() => _version = version);
    } catch (_) {
      // Version unknown — the dialog stays open without the line.
    }
  }

  @override
  Widget build(BuildContext context) {
    final String number = SupportContact.displayNumber;
    final String? version = _version;
    return AlertDialog(
      title: const Text('About'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Jaani Studio',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          if (version != null && version.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Version $version'),
          ],
          const SizedBox(height: 14),
          const Text('Developed By Jaani Bhatti'),
          const SizedBox(height: 14),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.help_outline),
            title: const Text('Help'),
            subtitle: Text(number),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => SupportContact.openWhatsApp(context),
          ),
          const Text(
            'Tap Help to message us on WhatsApp.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    );
  }
}
