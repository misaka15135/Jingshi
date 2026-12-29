import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'features.dart';
import 'ort_model.dart';
import 'streaming.dart';

/// Contextual CTC decoding with a bounded acoustic cost, identical in intent
/// to the desktop decoder. Context alone cannot insert a critical phrase.
class Acoustic {
  static const columns = 25055;
  final List<String> tokens;
  final FilterBank filter;
  final Map<String, List<int>> _phrases = {};
  final Map<String, List<List<int>>> _latin = {};
  Map<String, List<int>> _supported = {};
  late final SenseRuntime _net;
  Acoustic(
    String dir,
    String lang,
    int threads,
    List<String> hints,
    List<String> labels, {
    String? windowsRuntime,
    int? appleApi,
  }) : tokens = File(p.join(dir, 'tokens.txt'))
           .readAsLinesSync()
           .map((e) => e.substring(0, e.lastIndexOf(' ')).replaceAll('▁', ' '))
           .toList(),
       filter = FilterBank(
         Float32List.sublistView(
           File(p.join(dir, 'features.f32')).readAsBytesSync(),
         ),
       ) {
    if (tokens.length != columns) throw StateError('模型词表不匹配');
    final ids = {for (int i = 0; i < tokens.length; i++) tokens[i]: i};
    final list = <String>{
      if (labels.contains('签到')) ...[
        '点名签到',
        '开始签到',
        '现在签到',
        '进行签到',
        '打开签到',
        '签到码',
      ],
      if (labels.contains('扫码')) ...['扫二维码', '扫码签到'],
      for (final term in hints)
        if (RegExp(r'^[一-鿿]{2,10}$').hasMatch(term)) term,
    }.toList()..sort((a, b) => b.length.compareTo(a.length));
    for (final term in list) {
      if (term.split('').every(ids.containsKey)) {
        _phrases[term] = term.split('').map((c) => ids[c]!).toList();
      }
    }
    for (final term in hints) {
      if (!RegExp(r'^[a-zA-Z]{3,16}$').hasMatch(term)) continue;
      final paths = <List<int>>[];
      final allCaps = term == term.toUpperCase();
      void visit(int at, List<int> prefix) {
        if (at == term.length) {
          paths.add(prefix);
          return;
        }
        if (prefix.length >= 5 || paths.length >= 12) return;
        for (int end = term.length; end > at; end--) {
          var token = term.substring(at, end);
          if (!allCaps) token = token.toLowerCase();
          final id = ids[token];
          if (id != null) visit(end, [...prefix, id]);
        }
      }

      visit(0, []);
      if (allCaps &&
          term.length == 3 &&
          term[1] == term[2] &&
          ids.containsKey(term[0]) &&
          ids.containsKey(term[1])) {
        paths.add([ids[term[0]]!, ids[term[1]]!]);
      }
      if (paths.isNotEmpty) _latin[term] = paths;
    }
    _net = SenseRuntime(
      p.join(dir, 'model.int8.onnx'),
      lang,
      threads: threads,
      windowsRuntime: windowsRuntime,
      appleApi: appleApi,
    );
  }
  void dispose() => _net.dispose();
  List<Word> decode(Int16List samples, int base) {
    if (samples.length < 400) return [];
    return _net.run(filter.compute(samples), (logits) => _read(logits, base));
  }

  static final _han = RegExp(r'^[一-鿿]$');
  static final _latinStart = RegExp(r'^ ?[a-zA-Z]+$');
  static final _piece = RegExp(r'^[a-zA-Z]+$');
  List<Word> _read(Float32List logits, int base) {
    final rows = logits.length ~/ columns;
    final best = Float32List(rows);
    final peaks = <int>[];
    final words = <String>[];
    int last = 0;
    for (int frame = 0; frame < rows; frame++) {
      final offset = frame * columns;
      int id = 0;
      double value = logits[offset];
      for (int x = 1; x < columns; x++) {
        final score = logits[offset + x];
        if (score > value) {
          id = x;
          value = score;
        }
      }
      best[frame] = value;
      if (id != 0 && id != last) {
        peaks.add(frame);
        words.add(tokens[id]);
      }
      last = id;
    }
    double cost(int frame, int id) =>
        best[frame] - logits[frame * columns + id];
    final previous = _supported;
    _supported = {};
    for (int i = 0; i < peaks.length; i++) {
      if (!_han.hasMatch(words[i])) continue;
      final frame = peaks[i];
      for (final entry in _phrases.entries) {
        final word = entry.key, path = entry.value;
        if (i + path.length > peaks.length || cost(frame, path.first) > 3) {
          continue;
        }
        final t = base + frame * 60;
        final confirmed =
            previous[word]?.any((before) => (t - before).abs() < 100) ?? false;
        final threshold = confirmed && word.length >= 4 ? 5.0 : 4.2;
        bool anchor = false, valid = true;
        double loss = 0;
        for (int pos = 0; pos < path.length; pos++) {
          final gap = cost(peaks[i + pos], path[pos]);
          if (!_han.hasMatch(words[i + pos]) || gap > threshold) {
            valid = false;
            break;
          }
          if (gap == 0) anchor = true;
          loss += gap;
        }
        if (!valid ||
            !anchor ||
            loss > (word.length == 2 ? 2.5 : 2.2 * word.length)) {
          continue;
        }
        _supported.putIfAbsent(word, () => []).add(t);
        for (int j = 0; j < word.length; j++) {
          words[i + j] = word[j];
        }
        i += word.length - 1;
        break;
      }
    }
    // Wordpiece paths must be acoustically supported at distinct, ordered
    // time frames. A missing initial letter is never free.
    for (int i = 0; i < peaks.length;) {
      if (!_latinStart.hasMatch(words[i])) {
        i++;
        continue;
      }
      int j = i + 1;
      while (j < peaks.length &&
          _piece.hasMatch(words[j]) &&
          peaks[j] - peaks[j - 1] <= 6) {
        j++;
      }
      final raw = words.sublist(i, j).join().trim();
      final start = peaks[i];
      final stop = min(j < peaks.length ? peaks[j] : rows, peaks[j - 1] + 6);
      String? chosen;
      double score = 3.55;
      for (final entry in _latin.entries) {
        final term = entry.key;
        if (term.toLowerCase() == raw.toLowerCase()) {
          chosen = term;
          break;
        }
        if (raw.toLowerCase() == raw && term.toUpperCase() == term ||
            raw.length > term.length + 2) {
          continue;
        }
        for (final ids in entry.value) {
          if (ids.length < max(2, j - i) || cost(start, ids.first) > 2.8) {
            continue;
          }
          var at = start;
          double sum = cost(start, ids.first);
          for (final id in ids.skip(1)) {
            double nearest = double.infinity;
            int found = at;
            for (int f = at + 1; f < stop; f++) {
              final d = cost(f, id);
              if (d < nearest) {
                nearest = d;
                found = f;
              }
            }
            sum += nearest;
            at = found;
            if (sum >= 10) break;
          }
          if (sum / ids.length < score && sum < 10 && at >= peaks[j - 1]) {
            chosen = term;
            score = sum / ids.length;
          }
        }
      }
      if (chosen != null) {
        words[i] = (words[i].startsWith(' ') ? ' ' : '') + chosen;
        for (int k = i + 1; k < j; k++) {
          words[k] = '';
        }
      }
      i = j;
    }
    return [
      for (int i = 0; i < peaks.length; i++)
        if (words[i].isNotEmpty) Word(base + peaks[i] * 60, words[i]),
    ];
  }
}
