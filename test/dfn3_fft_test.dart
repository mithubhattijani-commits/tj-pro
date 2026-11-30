/// Tests for the 960-point FFT used by DeepFilterNet 3.
///
/// The FFT is validated against a direct O(N^2) DFT computed in
/// the test itself (an independent implementation — if both agree,
/// the Cooley-Tukey factorisation is right), and the round-trip
/// rfft -> irfft is checked to be the identity (up to the known
/// 1/960 analysis scaling, which the DFN3 engine applies).
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/services/dfn3_fft.dart';

/// Direct O(N^2) DFT (forward, unnormalized) — the reference.
void _directDft(Float32List re, Float32List im) {
  final int n = re.length;
  final Float32List outRe = Float32List(n);
  final Float32List outIm = Float32List(n);
  for (int k = 0; k < n; k++) {
    double sr = 0.0, si = 0.0;
    for (int m = 0; m < n; m++) {
      final double a = -2.0 * math.pi * k * m / n;
      final double wr = math.cos(a), wi = math.sin(a);
      sr += re[m] * wr - im[m] * wi;
      si += re[m] * wi + im[m] * wr;
    }
    outRe[k] = sr;
    outIm[k] = si;
  }
  re.setRange(0, n, outRe);
  im.setRange(0, n, outIm);
}

void main() {
  test('fft960 matches a direct DFT on a pseudo-random signal', () {
    final math.Random rng = math.Random(12345);
    final Float32List re = Float32List(960);
    final Float32List im = Float32List(960);
    for (int i = 0; i < 960; i++) {
      re[i] = rng.nextDouble() * 2 - 1;
      im[i] = rng.nextDouble() * 2 - 1;
    }
    final Float32List refRe = Float32List.fromList(re);
    final Float32List refIm = Float32List.fromList(im);
    _directDft(refRe, refIm);
    Dfn3Fft.fft960(re, im);
    double maxErr = 0.0;
    for (int k = 0; k < 960; k++) {
      maxErr = math.max(maxErr, (re[k] - refRe[k]).abs());
      maxErr = math.max(maxErr, (im[k] - refIm[k]).abs());
    }
    // Float32 rounding only (the signal is O(1), the spectrum O(30)).
    expect(maxErr, lessThan(1e-3));
  });

  test('fft960 matches a direct DFT on an impulse', () {
    final Float32List re = Float32List(960);
    final Float32List im = Float32List(960);
    re[0] = 1.0;
    final Float32List refRe = Float32List.fromList(re);
    final Float32List refIm = Float32List.fromList(im);
    _directDft(refRe, refIm);
    Dfn3Fft.fft960(re, im);
    for (int k = 0; k < 960; k++) {
      expect(re[k], closeTo(1.0, 1e-5));
      expect(im[k], closeTo(0.0, 1e-5));
    }
  });

  test('rfft960 -> irfft960 round-trips a real frame', () {
    final math.Random rng = math.Random(999);
    final Float32List frame = Float32List(960);
    for (int i = 0; i < 960; i++) {
      frame[i] = rng.nextDouble() * 2 - 1;
    }
    final (Float32List, Float32List) spec = Dfn3Fft.rfft960(frame);
    expect(spec.$1.length, 481);
    expect(spec.$2.length, 481);
    final Float32List back = Dfn3Fft.irfft960(spec.$1, spec.$2);
    // irfft960 is UNNORMALIZED (realfft convention): the round-trip
    // gain is N, so divide by 960 before comparing.
    double maxErr = 0.0;
    for (int i = 0; i < 960; i++) {
      maxErr = math.max(maxErr, (back[i] / 960.0 - frame[i]).abs());
    }
    expect(maxErr, lessThan(1e-4));
  });
}
