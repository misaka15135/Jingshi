import 'dart:math';
import 'dart:typed_data';
import 'domain.dart';

const sampleRate = 16000;
const bytesPerMs = 32;
const frameMs = 50;

class WindowSettings {
  final int hop, margin, window, minContext;
  final int? threads;
  const WindowSettings({
    this.hop = 1100,
    this.margin = 360,
    this.window = 6600,
    this.minContext = 2600,
    this.threads,
  });
}

class Cut {
  final int start, end, through, base;
  final bool finalPart;
  const Cut(this.start, this.end, this.through, this.base, this.finalPart);
}

/// Only positions in the locally recorded PCM are queued. A temporarily busy
/// recognizer cannot grow an unbounded queue of duplicate 6-second waveforms.
class Slicer {
  final void Function(Cut) onCut;
  final int hop, margin, window;
  int _base = 0, _committed = 0, _quiet = 0, _read = 0;
  Uint8List _tail = Uint8List(0);
  int get through => _committed;
  Slicer(this.onCut, {this.hop = 1100, this.margin = 360, this.window = 6600});
  void _emit(int end, int through, bool finalPart) {
    if (end <= _committed) return;
    onCut(
      Cut(_committed, end, through, max(_base, through - window), finalPart),
    );
    _committed = end;
  }

  double feed(Uint8List data) {
    if (_tail.isNotEmpty) {
      final combined = Uint8List(_tail.length + data.length)
        ..setAll(0, _tail)
        ..setAll(_tail.length, data);
      data = combined;
    }
    final samples = ByteData.sublistView(data);
    const frame = bytesPerMs * frameMs;
    double high = 0;
    int pos = 0;
    for (; pos + frame <= data.length; pos += frame) {
      double sum = 0;
      for (int i = pos; i < pos + frame; i += 2) {
        final v = samples.getInt16(i, Endian.little);
        sum += v * v;
      }
      final rms = sqrt(sum / (frame / 2));
      high = max(high, rms);
      _quiet = rms < 45 ? _quiet + 1 : 0;
      _read += frameMs;
      if (_quiet == 7) {
        _emit(_read, _read, true);
        _base = _read;
      } else if (_quiet > 7 && _read - _base >= hop) {
        // Keep a short lead in. Silence does not need a model call.
        _committed = _base = _read - frameMs;
      } else if (_read >= _committed + hop + margin) {
        _emit(_committed + hop, _read, false);
      }
    }
    _tail = Uint8List.fromList(data.sublist(pos));
    return sqrt(high / 6000).clamp(0.0, 1.0);
  }

  void flush() {
    _read += _tail.length ~/ bytesPerMs;
    _tail = Uint8List(0);
    _emit(_read, _read, true);
    _quiet = 0;
    _base = _read;
  }
}

class Word {
  final int at;
  final String text;
  const Word(this.at, this.text);
}

String _sentence(Iterable<Word> words) =>
    words.map((w) => w.text).join().replaceAll('▁', ' ').trim();

/// Each rolling decode revises only the outstanding clause. Finalized words
/// stay anchored to the same timestamp even if the next window overlaps them.
class Committer {
  final bool Function(String, int) ready;
  final void Function(Line) publish;
  final Map<String, String> terms;
  Committer(this.ready, this.publish, List<String> hints)
    : terms = {
        for (final word in hints)
          if (RegExp(r'^[a-zA-Z][a-zA-Z0-9-]+$').hasMatch(word))
            word.toLowerCase(): word,
      };
  List<Word> pending = [];
  int boundary = 0;
  Word? last;
  String get preview => _sentence(pending);
  String clean(String text) => text.replaceAllMapped(
    RegExp(r'[A-Za-z][A-Za-z0-9-]+'),
    (m) => terms[m[0]!.toLowerCase()] ?? m[0]!,
  );
  static final _content = RegExp(r'[a-zA-Z0-9一-鿿]');
  // Under sustained CPU pressure an earlier prefix may fall outside the
  // shortened window. Retain it and align in the re-heard overlap. A nearby
  // two-token match takes priority over a repeated single letter or digit.
  static List<Word> _splice(List<Word> old, List<Word> fresh, Cut cut) {
    int before = -1, after = -1, quality = -1000;
    for (int j = 0; j < fresh.length && fresh[j].at <= cut.start + 120; j++) {
      if (!_content.hasMatch(fresh[j].text)) continue;
      for (int i = old.length - 1; i >= 0; i--) {
        final skew = (old[i].at - fresh[j].at).abs();
        if (old[i].at < fresh[j].at - 165) break;
        if (skew > 165 || old[i].text != fresh[j].text) continue;
        final pair = i > 0 && j > 0 && old[i - 1].text == fresh[j - 1].text;
        if (!pair && skew > 90) continue;
        final score = (pair ? 320 : 0) - skew + j;
        if (score > quality) {
          before = i;
          after = j;
          quality = score;
        }
      }
    }
    if (before >= 0) {
      final bridge = fresh[after].at;
      return [
        ...old.take(before).where((w) => w.at < bridge - 18),
        ...fresh.skip(after),
      ];
    }
    // A short window can split an earlier English word into different CTC
    // pieces (" example" vs "Ex", "amp", "le"). Compare the whole word
    // only where the two decodes overlap in the recording. Preserve both
    // genuinely repeated words and all spoken numbers.
    final piece = RegExp(r'^[A-Za-z]+$');
    final next = fresh.first.text;
    if (piece.hasMatch(next)) {
      for (int i = old.length - 1; i >= 0; i--) {
        final skew = fresh.first.at - old[i].at;
        if (skew > 245) break;
        if (skew < -185) continue;
        final prior = old[i].text.trim();
        if (prior.length < 4 || !piece.hasMatch(prior)) continue;
        var joined = '';
        for (int j = 0; j < min(6, fresh.length); j++) {
          final token = fresh[j];
          if (!piece.hasMatch(token.text) || token.at - fresh.first.at > 510) {
            break;
          }
          joined += token.text;
          if (joined.length >= prior.length) {
            if ((skew <= 185 || j >= 1) &&
                joined.toLowerCase() == prior.toLowerCase() &&
                (j + 1 == fresh.length || !piece.hasMatch(fresh[j + 1].text))) {
              return [...old.take(i + 1), ...fresh.skip(j + 1)];
            }
            break;
          }
        }
      }
    }
    final seam = min(cut.start, min(fresh.first.at - 24, cut.base + 170));
    return [...old.where((w) => w.at < seam), ...fresh];
  }

  void accept(Cut cut, List<Word> words) {
    int left = max(cut.base, boundary);
    if (last != null) {
      int nearest = 101;
      for (final w in words) {
        final d = (w.at - last!.at).abs();
        if (w.text == last!.text && d < nearest) {
          left = max(boundary, w.at + 1);
          nearest = d;
        }
      }
    }
    var candidates = words
        .where((w) => w.at >= left && w.at < cut.end)
        .toList();
    if (!candidates.any((w) => _content.hasMatch(w.text))) {
      candidates = pending;
    } else if (pending.isNotEmpty && cut.base > pending.first.at) {
      candidates = _splice(pending, candidates, cut);
    }
    final future = words.where(
      (w) => w.at >= cut.end && _content.hasMatch(w.text),
    );
    pending = [];
    final group = <Word>[];
    void commit() {
      final txt = clean(
        _sentence(
          group,
        ).replaceAll(RegExp(r'^[，,。.!?！？\s]+|[，,。.!?！？\s]+$'), ''),
      );
      final start = max(0, group.first.at - 80);
      if (txt.isNotEmpty) {
        publish(
          Line(
            start,
            max(start, min(cut.end, group.last.at + 240)),
            txt,
            alignment: [for (final word in group) (word.at, word.text)],
          ),
        );
      }
      last = group.last;
      boundary = last!.at + 55;
      group.clear();
    }

    for (final w in candidates) {
      if (group.isNotEmpty && w.at - group.last.at >= 650) commit();
      if (group.isNotEmpty || _content.hasMatch(w.text)) group.add(w);
    }
    if (group.isNotEmpty) {
      final text = _sentence(group);
      final continuing =
          future.isNotEmpty &&
          future.first.at - group.last.at <= 460 &&
          (RegExp(r'\d$').hasMatch(text) &&
                  RegExp(r'^\s*\d').hasMatch(future.first.text) ||
              RegExp(r'[0-9a-zA-Z]$').hasMatch(text) &&
                  RegExp(r'^[a-zA-Z0-9]').hasMatch(future.first.text));
      final age = cut.end - group.first.at;
      final complete =
          cut.finalPart ||
          (cut.through - group.last.at >= 680 && future.isEmpty) ||
          age >= 3400;
      if (cut.finalPart ||
          age >= 4800 ||
          (!continuing && (complete || ready(text, group.first.at)))) {
        commit();
      } else {
        pending = group;
      }
    }
    if (pending.isEmpty) boundary = max(boundary, cut.end - 60);
  }
}

/// Budget look-back from the measured real-time factor of this device.
/// Shortening context never drops a new audio range. The word committer
/// retains undecided words and aligns them inside the remaining overlap.
class Pacer {
  final int minContext;
  Pacer({this.minContext = 2600});
  int _cost = 0;
  int _cool = 0;
  double? _rate;
  void measured(int ms, {int? span}) {
    if (span != null && span >= 1000 && ms > 20) {
      final latest = ms / span;
      final old = _rate ?? latest;
      _rate = old + (latest - old) * (latest > old ? .52 : .17);
    }
    _cost = max(ms, (_cost * .73 + ms * .27).round());
    if (ms > 710) {
      _cool = 7;
    } else if (_cool > 0) {
      _cool--;
    }
  }

  Cut choose(Cut cut, int availableAt, List<Word> pending, {Cut? next}) {
    final late = availableAt - cut.through;
    final pressure =
        late >= 320 || _cool > 0 || _cost > 630 || (_rate ?? 0) > .19;
    if (!pressure) return cut;
    // If several iterative passes are already stale, cover two commits
    // in one inference. Never join unrelated speech or cross a pause.
    if (next != null &&
        !cut.finalPart &&
        next.start == cut.end &&
        next.base <= cut.start &&
        next.through <= availableAt &&
        next.end - cut.start <= 2600 &&
        late >= 700) {
      cut = Cut(cut.start, next.end, next.through, next.base, next.finalPart);
    }
    final rate = _rate;
    if (rate != null && rate > .11) {
      // If even the minimum history would overrun the next microphone
      // packet, protect live alerts. Re-open a longer context as the
      // measured rate recovers. Never cut into the new speech.
      final overloaded = rate * minContext > 950 || late > 600;
      final minimum = overloaded ? min(1900, minContext) : minContext;
      final budget = late > 450 ? 540 : 740;
      final target = ((budget / rate / 50).round() * 50).clamp(minimum, 6600);
      final lead = rate > .30 || late > 500 ? 430 : 710;
      final base = max(cut.base, min(cut.start - lead, cut.through - target));
      return Cut(cut.start, cut.end, cut.through, base, cut.finalPart);
    }
    final first = pending.isEmpty
        ? cut.start
        : min(cut.start, pending.first.at);
    final padding = late > 850 || _cost > 930 ? 420 : 920;
    final earliest = max(cut.base, first - padding);
    final target = late > 600 || _cost > 940 ? 2750 : 4100;
    return Cut(
      cut.start,
      cut.end,
      cut.through,
      max(cut.base, min(earliest, cut.through - target)),
      cut.finalPart,
    );
  }
}

/// File imports can spend one more pass on an isolated short utterance.
/// In a noisy classroom the first decode sometimes includes ten seconds
/// of chatter around a two-second instruction. Re-center on CTC timestamps
/// rather than adding spelling or homophone exceptions to the detector.
Future<List<Word>> decodeImport(
  Cut cut,
  Future<List<Word>> Function(Cut) decode,
  bool Function(String, int) urgent,
) async {
  final baseline = await decode(cut);
  final duration = cut.through - cut.base;
  if (duration < 5800) return baseline;
  final voiced = baseline
      .where((w) => Committer._content.hasMatch(w.text))
      .toList();
  if (voiced.length < 4 || voiced.length > 34) return baseline;
  final start = voiced.first.at, stop = voiced.last.at;
  if (stop < cut.start ||
      start >= cut.end ||
      stop - start < 500 ||
      (stop - start) * 2 > duration) {
    return baseline;
  }
  final left = max(start - 1000, cut.base),
      right = min(stop + 800, cut.through);
  if (duration - (right - left) < 2400) return baseline;
  final original = _sentence(voiced);
  if (urgent(original, start)) return baseline;
  final alternative = await decode(Cut(left, right, right, left, true));
  final fresh = alternative
      .where((w) => Committer._content.hasMatch(w.text))
      .toList();
  if (fresh.isEmpty ||
      (fresh.first.at - start).abs() > 520 ||
      (fresh.last.at - stop).abs() > 620) {
    return baseline;
  }
  final text = _sentence(fresh);
  if (text.length * 2 < original.length ||
      text.length * 2 > original.length * 3 ||
      original.length > 180) {
    return baseline;
  }
  // Require a common subsequence covering at least half of both readings.
  // The second hypothesis must be based on the same words, in the same order.
  final before = original.toLowerCase().codeUnits;
  final after = text.toLowerCase().codeUnits;
  final lcs = List<int>.filled(after.length + 1, 0);
  for (final a in before) {
    int diagonal = 0;
    for (int j = 1; j < lcs.length; j++) {
      final prev = lcs[j];
      lcs[j] = a == after[j - 1] ? diagonal + 1 : max(lcs[j], lcs[j - 1]);
      diagonal = prev;
    }
  }
  if (lcs.last * 2 < max(before.length, after.length)) return baseline;
  return alternative;
}
