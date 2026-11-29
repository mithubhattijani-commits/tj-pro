import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/widgets/about_dialog.dart';

void main() {
  group('About dialog (v1.32.0: version + developer + Help only)', () {
    testWidgets('shows version, developer and Help with the number',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: JaaniAboutDialog(versionLabel: '1.30.0 (2049)'),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('About'), findsOneWidget);
      expect(find.text('Jaani Studio'), findsOneWidget);
      expect(find.text('Version 1.30.0 (2049)'), findsOneWidget);
      expect(find.text('Developed By Jaani Bhatti'), findsOneWidget);
      expect(find.text('Help'), findsOneWidget);
      // The owner's WhatsApp number (AppConfig default).
      expect(find.text('03090808180'), findsOneWidget);
      expect(find.text('OK'), findsOneWidget);
    });

    testWidgets('never shows diagnostics, logs or the report action',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: JaaniAboutDialog(versionLabel: '1.30.0 (2049)'),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Diagnostics — last error'), findsNothing);
      expect(find.text('No error recorded yet.'), findsNothing);
      expect(find.text('Copy'), findsNothing);
      expect(find.text('Report bhejo'), findsNothing);
      expect(find.byType(SelectableText), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Help tap opens WhatsApp without throwing',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: JaaniAboutDialog(versionLabel: '1.30.0 (2049)'),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Help'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // url_launcher has no plugin in tests: openWhatsApp catches
      // it and shows a snackbar instead of throwing.
      expect(tester.takeException(), isNull);
    });

    testWidgets('opens without a version when PackageInfo is unavailable',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: JaaniAboutDialog()),
        ),
      );
      await tester.pump();

      expect(find.text('Developed By Jaani Bhatti'), findsOneWidget);
      expect(find.text('Help'), findsOneWidget);
      expect(find.textContaining('Version'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
