import 'dart:math';
import 'dart:typed_data';

/// Fixed SenseVoice front end, matching the training layout. 25 ms Hamming,
/// 10 ms step, no dither. Use the exact mean and scale stored in model metadata.
class FilterBank {
  final Float32List stats;
  final Float64List _real = Float64List(512), _imag = Float64List(512);
  final Float64List _power = Float64List(256);
  final List<double> _tap = List.generate(
    400,
    (i) => 0.54 - .46 * cos(2 * pi * i / 399),
  );
  final List<double> _c = List.generate(256, (i) => cos(-2 * pi * i / 512));
  final List<double> _s = List.generate(256, (i) => sin(-2 * pi * i / 512));
  final List<int> _order = List.generate(512, (index) {
    int rev = 0;
    for (int n = 0; n < 9; n++) {
      rev = rev * 2 + (index & 1);
      index >>= 1;
    }
    return rev;
  });
  final List<int> _start = [];
  final List<Float64List> _weights = [];
  FilterBank(this.stats) {
    if (stats.length != 1120) throw StateError('特征参数不完整');
    double mel(double hz) => 1127 * log(1 + hz / 700);
    final low = mel(20), step = (mel(8000) - low) / 81;
    for (int band = 0; band < 80; band++) {
      final center = low + (band + 1) * step;
      final weights = <double>[];
      for (int bin = 0; bin < 256; bin++) {
        final coeff = 1.0 - (mel(bin * 31.25) - center).abs() / step;
        if (coeff <= 0) continue;
        if (weights.isEmpty) _start.add(bin);
        weights.add(coeff);
      }
      _weights.add(Float64List.fromList(weights));
    }
  }
  void _fft() {
    final x = _real, y = _imag, c = _c, s = _s;
    for (int half = 1; half < 512; half *= 2) {
      final stride = 256 ~/ half;
      for (int block = 0; block < 512; block += half * 2) {
        for (int k = 0; k < half; k++) {
          final a = block + k, b = a + half, w = k * stride;
          final xr = c[w] * x[b] - s[w] * y[b];
          final yi = s[w] * x[b] + c[w] * y[b];
          x[b] = x[a] - xr;
          y[b] = y[a] - yi;
          x[a] += xr;
          y[a] += yi;
        }
      }
    }
    for (int n = 0; n < 256; n++) {
      _power[n] = x[n] * x[n] + y[n] * y[n];
    }
  }

  /// A bounded attenuation for recordings with a persistently high noise
  /// floor. Quiet audio and short alert windows keep the trained front end.
  /// Only the features are adjusted. Recording samples remain untouched.
  static void attenuate(Float32List mel, int n, Int16List samples) {
    if (samples.length < 64000 || n < 390) return;
    int energy = 0;
    for (final value in samples) {
      energy += value * value;
    }
    if (energy < 6500 * 6500 * samples.length) return;
    final work = Float32List(n);
    final pos = (n - 1) * .15;
    final low = pos.floor(), high = pos.ceil();
    for (int b = 0; b < 80; b++) {
      for (int j = 0; j < n; j++) {
        work[j] = mel[80 * j + b];
      }
      work.sort();
      final floor = work[low] + (work[high] - work[low]) * (pos - low);
      final amount = ((floor - 9) * .4).clamp(0.0, 5.0);
      if (amount <= 0) continue;
      for (int j = 0; j < n; j++) {
        mel[80 * j + b] -= amount;
      }
    }
  }

  Float32List compute(Int16List samples) {
    if (samples.length < 400) return Float32List(0);
    final n = 1 + (samples.length - 400) ~/ 160;
    final mel = Float32List(n * 80);
    for (int j = 0; j < n; j++) {
      final start = j * 160;
      int total = 0;
      for (int i = 0; i < 400; i++) {
        total += samples[start + i];
      }
      final mean = total / 400;
      double prev = samples[start] - mean;
      _real.fillRange(0, 512, 0);
      _imag.fillRange(0, 512, 0);
      for (int i = 0; i < 400; i++) {
        final current = samples[start + i] - mean;
        _real[_order[i]] = (current - .97 * prev) * _tap[i];
        prev = current;
      }
      _fft();
      for (int band = 0; band < 80; band++) {
        final w = _weights[band], offset = _start[band];
        double energy = 0;
        for (int i = 0; i < w.length; i++) {
          energy += _power[offset + i] * w[i];
        }
        mel[j * 80 + band] = log(max(energy, 1.1920928955078125e-7));
      }
    }
    attenuate(mel, n, samples);
    final result = Float32List(((n + 5) ~/ 6) * 560);
    int at = 0;
    for (int j = 0; j < n; j += 6) {
      int col = 0;
      for (int step = -3; step <= 3; step++) {
        final offset = (j + step).clamp(0, n - 1) * 80;
        for (int i = 0; i < 80; i++, col++) {
          result[at++] = (mel[offset + i] + stats[col]) * stats[560 + col];
        }
      }
    }
    return result;
  }
}
