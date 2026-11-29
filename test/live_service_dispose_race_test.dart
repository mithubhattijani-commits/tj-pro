// Regression tests for crash report id 13 (2026-11-27):
// "A ValueNotifier<Map<String, LiveDestinationState>> was used after
// being disposed" from LiveService.stopLive (live_service.dart:196).
//
// Cause: LiveStudioScreen.dispose() fired stopLive() and dispose()
// concurrently (two unawaited calls). dispose() destroys the
// destination/status/stats notifiers synchronously, while stopLive()
// only writes destinations.value AFTER awaiting the camera stop
// calls — so it resumed on disposed notifiers and threw. A second
// path is the Stop-Live button's stopLive() still in flight when the
// screen is popped.
//
// The fix: every notifier write in LiveService is dispose-guarded,
// dispose() is idempotent, and the screen chains stop-then-dispose.
// These tests replay the exact interleavings; before the fix the
// first test throws the reported FlutterError.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/live/live_service.dart';

void main() {
  test('stopLive racing dispose does not throw (crash id 13)', () async {
    final service = LiveService();
    // Exactly what LiveStudioScreen.dispose() used to do: fire both
    // at once, without awaiting either first.
    final stopping = service.stopLive();
    final disposing = service.dispose();
    await stopping;
    await disposing;
    expect(service.isLive, isFalse);
  });

  test('stopLive after dispose is a silent no-op', () async {
    final service = LiveService();
    await service.dispose();
    await service.stopLive();
    expect(service.isLive, isFalse);
  });

  test('stopDestination and goLive after dispose are silent no-ops',
      () async {
    final service = LiveService();
    await service.dispose();
    await service.stopDestination('facebook');
    expect(await service.goLive(), isFalse);
  });

  test('dispose is idempotent', () async {
    final service = LiveService();
    await service.dispose();
    await service.dispose();
  });

  test('stopLive still clears state when the service is alive', () async {
    final service = LiveService();
    await service.stopLive();
    expect(service.destinations.value, isEmpty);
    expect(service.status.value, 'Live has ended.');
    await service.dispose();
  });

  testWidgets('screen-style chained dispose does not throw', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: _LiveOwner()));
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
  });
}

/// Minimal stand-in for LiveStudioScreen's ownership: the same
/// stop-then-dispose chain its dispose() now uses.
class _LiveOwner extends StatefulWidget {
  const _LiveOwner();

  @override
  State<_LiveOwner> createState() => _LiveOwnerState();
}

class _LiveOwnerState extends State<_LiveOwner> {
  final _service = LiveService();

  @override
  void dispose() {
    unawaited(_service.stopLive().whenComplete(_service.dispose));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}
