// Ticker loop (Bug 7) — widget-level regression tests.
//
// loop: false = ONE pass, then the text parks off-screen (the
// controller holds at 1.0); loop: true = the pass repeats
// (wraps back to the start). Flipping loop false -> true AFTER a
// one-shot pass finished must restart the animation — the fix
// for the switch doing nothing once the text had parked.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tj_pro/news/channel_preset.dart';
import 'package:tj_pro/news/widgets/nigraan_final_preview.dart';

const _text =
    'Breaking news ticker text that is long enough to scroll across';
const _style = TextStyle(fontSize: 14, fontWeight: FontWeight.bold);
const _viewWidth = 300.0;

/// The scroll duration the widget computes (same formula as
/// [_ScrollingTickerTextState._restart]): distance / 90 px-per-sec,
/// clamped to 3..180 s.
Duration _scrollDuration() {
  final painter = TextPainter(
    text: const TextSpan(text: _text, style: _style),
    textDirection: TextDirection.rtl,
    maxLines: 1,
  )..layout();
  final seconds =
      ((painter.width + _viewWidth) / 90.0).clamp(3.0, 180.0);
  return Duration(milliseconds: (seconds * 1000).round());
}

Widget _ticker({required bool loop}) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: _viewWidth,
        height: 40,
        child: ScrollingTickerText(
          text: _text,
          speed: 1.0,
          direction: RibbonDirection.rtl,
          style: _style,
          loop: loop,
        ),
      ),
    ),
  );
}

void main() {
  group('ScrollingTickerText loop (Bug 7)', () {
    testWidgets('loop: false parks off-screen after one pass',
        (tester) async {
      await tester.pumpWidget(_ticker(loop: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final duration = _scrollDuration();
      // Past the full pass: the text has exited left and stays there.
      await tester.pump(duration + const Duration(seconds: 1));
      final parked = tester.getRect(find.text(_text));
      expect(parked.right, lessThan(1.0));
      // Still parked 2 s later — no wrap.
      await tester.pump(const Duration(seconds: 2));
      expect(tester.getRect(find.text(_text)), parked);
    });

    testWidgets('loop: true wraps back to the start', (tester) async {
      await tester.pumpWidget(_ticker(loop: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final duration = _scrollDuration();
      // One full pass + a little: wrapped, re-entering from the right.
      await tester.pump(duration + const Duration(milliseconds: 500));
      final wrapped = tester.getRect(find.text(_text));
      expect(wrapped.left, greaterThan(0));
      // Still moving (a later frame is further left).
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        tester.getRect(find.text(_text)).left,
        lessThan(wrapped.left),
      );
    });

    testWidgets('flipping loop false -> true restarts a parked ticker',
        (tester) async {
      await tester.pumpWidget(_ticker(loop: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final duration = _scrollDuration();
      await tester.pump(duration + const Duration(seconds: 1));
      expect(
        tester.getRect(find.text(_text)).right,
        lessThan(1.0),
      );

      // Same widget, loop on: the parked animation must restart.
      await tester.pumpWidget(_ticker(loop: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.getRect(find.text(_text)).left, greaterThan(0));
    });
  });
}
