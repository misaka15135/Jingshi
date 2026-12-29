import 'dart:math';
import 'package:lpinyin/lpinyin.dart';
import 'domain.dart';
import 'study.dart';

RegExp _re(String p) => RegExp(p, caseSensitive: false);
final _past = _re(
  r'上[周次节堂回]|之前|前一次|昨天|上学期|last (?:week|class|time)|yesterday|forgot to',
);
final _now = _re(r'现在|这次|今天|马上|赶快|赶紧|抓紧|请大家|还有.{1,8}关闭|today|\bnow\b');
final _sign = _re(
  r'签[到道倒]|考勤|sign[ -]?in\b|check[ -]?in\b|take attendance|sign (?:your|the) attendance',
);
final _scan = _re(
  r'扫(?:描|一扫|一下|下)?(?:屏幕(?:上|里)?|投影(?:上)?|[左右]上角|[左右]下角|这里|上面|下面)?(?:的)?(?:这|那)?(?:[一1]?[个张]?)(?:二维码|码(?!率|字|本|元|长|流|表|点|值|制))|\bscan (?:the |this |that |a )?(?:qr\b|code\b)',
);
final _exam = _re(
  r'(?:期末|考试|测验).{0,18}(?:要会|会考|重点|再出|考|范围|复习|出题)|考点|必考|要考|一定要会|划重点|(?:on|in|for) the (?:final|exam|test)|exam (?:focus|topic)|will be tested',
);
final _due = _re(
  r'截止|(?:之前|前)(?:交|提交|上传|发)|(?:交|提交|上传|发).{0,22}(?:点前|之前|截止)|\b(?:due|deadline)\b|(?:submit|upload).{0,40}\bby\b',
);
final _dueEvidence = _re(
  r'作业|实验|答辩|交(?:上来|给|到)|提交|上交|缴费|上载|上传|报名|报告|截止(?:日|时间|到|在|是|为)|今天|明天|周[一二三四五六日天]|星期|[0-9一二三四五六七八九十]+(?:点|日|号)|\b(?:deadline|assignment|submission|report|homework|submit|upload|due (?:at|by|on|tomorrow|today|this|next|monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b',
);
final _action = _re(
  r'负责|任务分配|安排你|请.{0,12}(?:完成|准备)|action item|in charge|assigned to',
);
final _answer = _re(r'回答|说一下|发言|你来讲|起来讲|answer|respond|speak');
final _switch = _re(
  r'下一(?:道|个)?[题章节页例]|换[一另]?(?:道|个)?[题例]|另一个例|接下来(?:我们)?(?:讲|看)|下课|休息一下|next (?:question|topic|chapter)|another example',
);
final _digits = _re(
  r'(?:签[到道][码马玛]|验证码|口令|(?<![a-z0-9])code(?![a-z]))(?:[是士为:：\s]|is)*([0-9零〇一二三四五六七八九幺两](?:\s*[0-9零〇一二三四五六七八九幺两]){2,11})(?!\s*[0-9零〇一二三四五六七八九幺两])',
);
final _spoken = _re(r'[^a-z0-9一-鿿]');
const _nums = '零〇一二三四五六七八九幺两';
const _values = '0012345678912';
String _compact(String s) => s.toLowerCase().replaceAll(_spoken, '');
String codeIn(String text) {
  final match = _digits.firstMatch(text);
  if (match == null) return '';
  return match[1]!.replaceAll(RegExp(r'\s'), '').split('').map((c) {
    final i = _nums.indexOf(c);
    return i < 0 ? c : _values[i];
  }).join();
}

final _digitRow = _re(r'^\s*[0-9零〇一二三四五六七八九幺两\s]+[。.!？?]?\s*$');
final _tailCode = _re(
  r'(?:签[到道][码马玛]|验证码|口令|(?<![a-z0-9])code(?![a-z]))(?:[是士为:：\s]|is)*([0-9零〇一二三四五六七八九幺两\s]*)[。.!？?]*$',
);
String _numbers(String s) =>
    s.replaceAll(RegExp(r'[\s。.!？?]'), '').split('').map((c) {
      final i = _nums.indexOf(c);
      return i < 0 ? c : _values[i];
    }).join();

/// A sequence of digits may contain real pauses. Walk back only through
/// short digit-only rows and require a spoken code label at the beginning.
(String, String) codeContext(String current, int at, List<Line> earlier) {
  if (!_digitRow.hasMatch(current)) return (codeIn(current), current);
  String part = _numbers(current);
  int next = at;
  if (part.isEmpty) return ('', current);
  final pieces = [current];
  for (final row in earlier.reversed.take(6)) {
    final gap = next - row.end;
    if (gap < -320 || gap > 2500 || at - row.end > 12000) break;
    final text = row.text.trim();
    final code = _tailCode.firstMatch(text);
    if (code == null && !_digitRow.hasMatch(text)) break;
    final prefix = _numbers(code == null ? text : code[1]!);
    if (prefix.length >= 4 &&
        (prefix == part || part.length >= 4 || gap > 1200)) {
      break;
    }
    part = prefix + part;
    pieces.insert(0, text);
    if (part.length > 12) break;
    if (code != null) {
      if (part.length >= 3) return (part, pieces.join(' '));
      break;
    }
    next = row.start;
  }
  return ('', current);
}

class Hit {
  final String label;
  final bool quiet, uncertain, split;
  final String code, evidence;
  const Hit(
    this.label, {
    this.quiet = false,
    this.uncertain = false,
    this.split = false,
    this.code = '',
    this.evidence = '',
  });
}

/// Only detections made on new words can open another alert. Context can
/// complete a cue, never re-trigger a cue fully heard in the previous row.
class Observer {
  Observer(this.meeting);
  final Meeting meeting;
  final Map<String, Clip> _open = {};
  final _teaching = StudyTracker();
  final Map<String, int> _mentions = {};
  late final _names = items(
    meeting.plan.names,
  ).map(_compact).where((e) => e.isNotEmpty).toList();
  late final _keywords = {
    for (final k in items(meeting.plan.custom).take(40))
      k: _re(
        (RegExp(r'^[a-z0-9]', caseSensitive: false).hasMatch(k)
                ? r'(?<![a-z0-9])'
                : '') +
            k.split(RegExp(r'\s+')).map(RegExp.escape).join(r'[\s-]+') +
            (RegExp(r'[a-z0-9]$', caseSensitive: false).hasMatch(k)
                ? r'(?![a-z0-9])'
                : ''),
      ),
  };
  bool _similarName(String all, String name) {
    if (name.length < 2 ||
        name.length > 6 ||
        !RegExp(r'^[一-鿿]+$').hasMatch(name)) {
      return false;
    }
    final needle = PinyinHelper.getPinyinE(name, separator: ' ');
    return PinyinHelper.getPinyinE(all, separator: ' ').contains(needle);
  }

  List<Hit> classify(String current, int start) {
    final p = meeting.plan;
    final earlier = meeting.lines;
    final last = earlier.isNotEmpty ? earlier.last : null;
    final prev = last != null && start - last.end < 2800
        ? last.text.replaceFirst(RegExp(r'[。！.，,、\s]+$'), '')
        : '';
    final joined = joinSpeech([prev, current]);
    final boundary = joined.length - current.length;
    bool has(RegExp re) =>
        re.hasMatch(current) ||
        re
            .allMatches(joined)
            .any((m) => m.start < boundary && m.end > boundary);
    final hits = <Hit>[];
    void emit(
      String label, {
      bool uncertain = false,
      bool quiet = false,
      String code = '',
      bool split = false,
      String evidence = '',
    }) {
      if (p.selected.contains(label)) {
        hits.add(
          Hit(
            label,
            uncertain: uncertain,
            quiet: quiet,
            code: code,
            split: split,
            evidence: evidence,
          ),
        );
      }
    }

    final (code, codeQuote) = codeContext(current, start, earlier);
    final history =
        (_past.hasMatch(codeQuote) ||
            (_past.hasMatch(prev) &&
                !_sign.hasMatch(prev) &&
                !_scan.hasMatch(prev))) &&
        !_now.hasMatch(codeQuote);
    final scan = has(_scan);
    final sign = has(_sign);
    if (sign && (!scan || p.selected.contains('签到')) ||
        code.isNotEmpty &&
            (_sign.hasMatch(codeQuote) ||
                _sign.hasMatch(prev) ||
                _open.containsKey('签到') ||
                _open.containsKey('扫码'))) {
      final scanCode =
          code.isNotEmpty &&
          _open.containsKey('扫码') &&
          !_open.containsKey('签到') &&
          p.selected.contains('扫码');
      emit(
        scanCode ? '扫码' : '签到',
        quiet: history,
        code: code,
        evidence: code.isEmpty ? '' : codeQuote,
        uncertain: !_now.hasMatch(joined) && code.isEmpty,
        split:
            !_sign.hasMatch(current) ||
            code.isNotEmpty && codeIn(current).isEmpty,
      );
    } else if (scan) {
      emit('扫码', quiet: history, split: !_scan.hasMatch(current));
    }
    if (has(_answer)) {
      final compact = _compact(joined);
      final direct = _names.any(compact.contains);
      final approx = !direct && _names.any((n) => _similarName(compact, n));
      if (direct ||
          approx ||
          (_names.isEmpty &&
              _re(
                r'请.{1,10}(?:回答|说一下|发言)|(?:can|could).{1,30}(?:answer|respond)',
              ).hasMatch(joined))) {
        emit(
          '点名回答',
          uncertain: !direct,
          split: prev.isNotEmpty && !_names.any(_compact(current).contains),
        );
      }
    }
    if (has(_exam)) {
      emit(
        '考试重点',
        uncertain: !_re(r'必考|会考|考点|考试重点|will be tested').hasMatch(current),
        split: !_exam.hasMatch(current),
      );
    }
    if (has(_due) && _dueEvidence.hasMatch(joined)) {
      emit('提交期限', split: !_due.hasMatch(current));
    }
    if (has(_action)) emit('任务安排', split: !_action.hasMatch(current));
    for (final entry in _keywords.entries) {
      if (has(entry.value) && !hits.any((h) => h.label == entry.key)) {
        hits.add(Hit(entry.key, split: !entry.value.hasMatch(current)));
      }
    }
    return hits;
  }

  bool ready(String text, int start) {
    final hits = classify(text, start);
    return hits.any(
      (h) =>
          !h.quiet &&
          (alwaysImmediate.contains(h.label) || !labels.contains(h.label)) &&
          (h.code.isNotEmpty ||
              !_open.containsKey(h.label) ||
              start - (_mentions[h.label] ?? 0) > 30000),
    );
  }

  List<Clip> accept(Line line) {
    final hits = classify(line.text, line.start);
    final lines = meeting.lines;
    final row = lines.length;
    final alerts = <Clip>[];
    for (final key in _open.keys.toList()) {
      final c = _open[key]!;
      final gap = line.start - (_mentions[key] ?? c.at);
      if (_switch.hasMatch(line.text) ||
          gap > (key == '考试重点' ? 55000 : 30000)) {
        _open.remove(key);
        c.end = max(c.at, min(c.end, line.start));
      } else if (key == '考试重点') {
        c.end = line.end;
      }
    }
    for (final h in hits) {
      final key = h.label;
      final prev = h.split && lines.isNotEmpty ? lines.last : null;
      final quote = h.evidence.isNotEmpty
          ? h.evidence
          : joinSpeech([if (prev != null) prev.text, line.text]);
      final code = h.code;
      final evidence = code.isNotEmpty && !quote.contains(code)
          ? '$code · $quote'
          : quote;
      final existing = _open[key];
      if (existing != null && existing.quiet == h.quiet) {
        _mentions[key] = line.end;
        existing.end = line.end + 3000;
        if (code.isNotEmpty && existing.code != code) {
          existing
            ..quote = evidence
            ..row = row
            ..code = code
            ..uncertain = false;
          if (!h.quiet) alerts.add(existing);
        }
        continue;
      }
      int first = prev?.start ?? line.start;
      if (key == '考试重点' || key == '点名回答') {
        final back = key == '考试重点' ? 42000 : 10000;
        for (final before in lines.reversed) {
          if (line.start - before.start > back ||
              _switch.hasMatch(before.text)) {
            break;
          }
          first = before.start;
          if (_re(r'例题|举个例|这道题|example').hasMatch(before.text)) break;
        }
      }
      final c = Clip(
        id: meeting.clips.length + 1,
        label: key,
        start: max(0, first - 1100),
        end: line.end + 3000,
        at: line.end,
        row: row,
        quote: evidence,
        code: code,
        quiet: h.quiet,
        uncertain: h.uncertain,
      );
      _open[key] = c;
      _mentions[key] = line.end;
      meeting.clips.add(c);
      if (!c.quiet) alerts.add(c);
    }
    if (meeting.plan.study) {
      if (hits.isNotEmpty || _switch.hasMatch(line.text)) {
        _teaching.reset();
      } else {
        _teaching.feed(meeting, line);
      }
    }
    lines.add(
      line.alignment.isEmpty ? line : Line(line.start, line.end, line.text),
    );
    return alerts;
  }
}
