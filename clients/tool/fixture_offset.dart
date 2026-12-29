// For the developer's isolated Android virtual device. Only measurements are
// returned. No audio is sent off the device by this test.
import 'dart:typed_data';
import 'dart:math';

/// Locate the built-in demonstration in a 16 kHz mono loopback recording.
/// Find a broad lock on the energy envelope, then refine each cue separately.
/// A low coefficient indicates a dropout or a bad lock, not a valid latency.
List<List<num>> offsets(Int16List x, Int16List y, List<int> cues) {
  if (x.length < y.length || y.length < 32000) {
    throw ArgumentError('short input');
  }
  List<double> envelope(Int16List data) {
    final result = <double>[];
    for (int p = 0; p + 128 <= data.length; p += 128) {
      double power = 0;
      for (int i = p; i < p + 128; i++) {
        power += data[i] * data[i];
      }
      result.add(sqrt(power));
    }
    return result;
  }

  final a = envelope(x), b = envelope(y);
  double best = -1;
  int start = 0;
  for (int p = 0; p <= a.length - b.length; p++) {
    double dot = 0, power = 0;
    for (int i = 0; i < b.length; i++) {
      dot += a[p + i] * b[i];
      power += a[p + i] * a[p + i];
    }
    if (power < 1) continue;
    final r = dot / sqrt(power);
    if (r > best) {
      best = r;
      start = p * 128;
    }
  }
  if (best <= 0) throw StateError('no audio detected');
  final out = <List<num>>[];
  for (final ms in cues) {
    final cue = 16 * ms;
    final from = max(0, cue - 10000), to = min(y.length, cue + 7600);
    double peak = -1;
    int delta = 0;
    double target = 0;
    for (int i = from; i < to; i += 8) {
      target += y[i] * y[i];
    }
    for (
      int p = max(-from, start - 2400);
      p <= min(x.length - to, start + 2400);
      p++
    ) {
      double dot = 0, power = 0;
      for (int i = from; i < to; i += 8) {
        dot += x[p + i] * y[i];
        power += x[p + i] * x[p + i];
      }
      if (power <= 0 || target <= 0) continue;
      final r = dot / sqrt(power * target);
      if (r > peak) {
        peak = r;
        delta = p;
      }
    }
    out.add([ms, ms + delta / 16, peak]);
  }
  return out;
}
