import 'dart:math';
import 'domain.dart';

/// Knowledge markers are driven by what was said. Slide references are
/// resolved separately when reading a marker and cannot start one.
class StudyTracker {
  final recent = <(int, Line)>[];
  Clip? active;
  int number = 0;
  static final _kinds = <String, RegExp>{
    '概念对比': RegExp(
      r'区别在|不同之处|相比之下|不(?:再)?是.{1,55}而是|前者.{1,45}后者|difference between|whereas|in contrast',
      caseSensitive: false,
    ),
    '推导步骤': RegExp(
      r'代入|化简|推导|由此可得|(?:先|首先).{2,40}(?:然后|再|接着)|先求|substitut|derive|therefore',
      caseSensitive: false,
    ),
    '概念解释': RegExp(
      r'本质上|定义为|指的是|称之为|叫做|(?:目的|目标)[^不非是]{0,4}是|意味着|is defined as|refers to|the goal is',
      caseSensitive: false,
    ),
    '例题与类比': RegExp(
      r'举个?例|举一个例|比如说|例如|打个比方|for example|for instance',
      caseSensitive: false,
    ),
    '原理与结论': RegExp(
      r'之所以|原因在于|因此|所以.{1,12}(?:得到|需要|我们|必须)|也就是说|可以看出|这就解释|because|as a result|which means',
      caseSensitive: false,
    ),
    '老师强调': RegExp(
      r'要注意|注意一下|容易(?:错|混)|不要混淆|非常重要|核心是|关键在|keep in mind|pay attention',
      caseSensitive: false,
    ),
  };
  static final _break = RegExp(
    r'下课|休息一下|课间休息|听得见吗|签到码|打开学习通|扫个码|take a break|class dismissed',
    caseSensitive: false,
  );
  static final _ordered = RegExp(r'第([一二三四五六七八九])(?:个|种|步|点|项|类)');
  static final _begins = RegExp(r'任务|方法|步骤|分为|分成|包括|有.{0,4}个问题');
  static final _filler = RegExp(r'[^a-zA-Z0-9一-鿿]');
  static String _plain(String text) =>
      text.replaceAll(_filler, '').toLowerCase();

  void reset() {
    active = null;
    recent.clear();
    number = 0;
  }

  String _excerpt(int count) =>
      joinSpeech(recent.take(count).map((r) => r.$2.text.trim()));
  // Require an exact prefix match after punctuation and capitalization
  // normalization. A changed/missing prefix falls back to the original row.
  int? _tokenTime(int end) {
    for (int j = 0; j < recent.length; j++) {
      final last = _excerpt(j + 1).length;
      if (end > last) continue;
      final line = recent[j].$2;
      final text = line.text.trim();
      final local = end - last + text.length;
      if (local < 1) return null;
      final prefix = _plain(text.substring(0, local));
      String seen = '';
      for (final (at, token) in line.alignment) {
        seen += _plain(token);
        if (seen == prefix && at >= line.start && at <= line.end) return at;
        if (seen.length > prefix.length) break;
      }
      break;
    }
    return null;
  }

  void feed(Meeting m, Line row) {
    final index = m.lines.length;
    if (_break.hasMatch(row.text)) {
      reset();
      return;
    }
    if (recent.isNotEmpty && row.start - recent.last.$2.end > 5000) reset();
    if (active != null && row.end - active!.start > 42000) {
      active = null;
      recent.clear();
    }
    recent.add((index, row));
    recent.removeWhere((r) => index - r.$1 >= 6 || row.end - r.$2.end > 12000);
    if (recent.length == 1) number = 0;
    final text = _excerpt(recent.length);
    final boundary = text.length - row.text.trim().length;
    String? kind;
    RegExpMatch? cue;
    bool item = false;
    final ordinal = _ordered.firstMatch(row.text.trim());
    if (ordinal != null) {
      final n = '零一二三四五六七八九'.indexOf(ordinal[1]!);
      if (n == 1 && _begins.hasMatch(text) && !row.text.contains('这是第一') ||
          number != 0 && n == number + 1) {
        kind = '分项讲解';
        item = true;
        number = n;
      }
    }
    if (!item) {
      outer:
      for (final entry in _kinds.entries) {
        for (final found in entry.value.allMatches(text)) {
          if (entry.key == '例题与类比') {
            final tail = _plain(text.substring(found.end)).length;
            final previous = _plain(
              text.substring(found.end, max(found.end, boundary)),
            ).length;
            if (tail < 5 || previous >= 5) continue;
          } else if (found.end <= boundary) {
            continue;
          }
          kind = entry.key;
          cue = found;
          break outer;
        }
      }
    }
    final old = active;
    if (old != null) {
      if (old.label == '分项讲解' && (kind == '例题与类比' || kind == '概念解释')) {
        kind = null;
      }
      final distinct = kind != null && kind != old.label;
      final transition = const {'概念对比', '老师强调', '例题与类比'}.contains(kind);
      if (item || distinct && (transition || row.start - old.start >= 15000)) {
        active = null;
      } else {
        old.end = row.end;
        if (old.quote.length < 105) {
          old.quote = _preview(joinSpeech([old.quote, row.text]));
        }
        return;
      }
    }
    if (kind == null || (!item && _plain(text).length < 8)) return;
    int start = recent.length - 1;
    if (!item && cue != null) {
      if (cue.start < boundary) {
        for (int i = 0; i < recent.length; i++) {
          if (_excerpt(i + 1).length > cue.start) {
            start = i;
            break;
          }
        }
      } else if (start > 0 && recent[start - 1].$2.text.length <= 8) {
        start--;
      }
    }
    if (old != null) start = recent.length - 1;
    final first = recent[start].$2;
    final pos = item ? boundary + ordinal!.end : cue!.end;
    final at = (_tokenTime(pos) ?? row.end).clamp(first.start, row.end);
    final quote = joinSpeech(recent.skip(start).map((r) => r.$2.text));
    final c = Clip(
      id: m.clips.length + 1,
      label: kind,
      start: first.start,
      end: row.end,
      at: at,
      row: index,
      quote: _preview(quote),
      quiet: true,
    );
    active = c;
    m.clips.add(c);
  }

  String _preview(String text) => text.runes.length > 106
      ? '${String.fromCharCodes(text.runes.take(105))}…'
      : text;
}
