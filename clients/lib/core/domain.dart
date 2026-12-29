import 'dart:math';
import 'course.dart';
import 'demo_report.dart';

const labels = ['签到', '扫码', '点名回答', '考试重点', '提交期限', '任务安排'];
const alwaysImmediate = {'签到', '扫码', '点名回答'};
const presets = <String, List<String>>{
  '语音识别': [
    'ASR',
    'CTC',
    'Transformer',
    '声学模型',
    '语言模型',
    '卷积神经网络',
    'MFCC',
    'CNN',
    'RNN',
    'Whisper',
    'HuBERT',
    'Embedding',
    '语音识别',
    '解码器',
    '注意力',
  ],
  '计算机视觉': [
    'CNN',
    'ResNet',
    '视觉模型',
    '目标检测',
    'YOLO',
    '图像分割',
    '特征提取',
    '像素',
    'Transformer',
  ],
  '系统分析与设计': ['UML', '需求分析', '用例图', '类图', '时序图', '数据流图', '状态图', '领域模型'],
  '习近平新时代中国特色社会主义思想概论': ['中国式现代化', '共同富裕', '一国两制', '高质量发展'],
};

typedef Json = Map<String, dynamic>;
String clock(int ms) {
  final t = Duration(milliseconds: max(0, ms));
  String pair(int n) => n.toString().padLeft(2, '0');
  return '${t.inHours > 0 ? '${pair(t.inHours)}:' : ''}${pair(t.inMinutes % 60)}:${pair(t.inSeconds % 60)}';
}

String dateLabel(DateTime date) =>
    '${date.month} 月 ${date.day} 日  ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
List<String> items(String text) => text
    .split(RegExp(r'[,，、;；\n/]+'))
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toSet()
    .toList();
String joinSpeech(Iterable<String> parts) {
  final b = StringBuffer();
  bool spaced = false;
  for (final part in parts) {
    if (part.isEmpty) continue;
    if (spaced && RegExp(r'^[a-zA-Z]').hasMatch(part)) b.write(' ');
    b.write(part);
    spaced = RegExp(r'[a-zA-Z.!?]$').hasMatch(part);
  }
  return b.toString();
}

class Plan {
  String title, language, names, terms, custom;
  Set<String> selected;
  bool study;
  Deck? deck;
  Plan({
    this.title = '',
    this.language = '',
    this.names = '',
    this.terms = '',
    this.custom = '',
    this.study = false,
    this.deck,
    Set<String>? selected,
  }) : selected = selected ?? labels.take(4).toSet();
  // Only explicitly requested names can bias the local speech decoder.
  // They are excluded from the displayed course vocabulary and shared plan.
  List<String> get decodingHints => {
    if (selected.contains('点名回答'))
      ...items(
        names,
      ).where((word) => RegExp(r'^[一-鿿]{2,5}$').hasMatch(word)).take(6),
    ...hints,
  }.toList();
  List<String> get hints => {
    ...items(terms),
    ...?deck?.terms,
    ...topicHints(title),
    for (final e in presets.entries)
      if (title.contains(e.key)) ...e.value,
  }.take(80).toList();
  Json toJson() => {
    'title': title,
    'language': language,
    'names': names,
    'terms': terms,
    'custom': custom,
    if (deck != null) 'deck': deck!.toJson(),
    'study': study,
    'selected': selected.toList(),
  };
  factory Plan.fromJson(Json j) => Plan(
    title: j['title'] ?? '',
    language: j['language'] ?? '',
    names: j['names'] ?? '',
    terms: j['terms'] ?? '',
    custom: j['custom'] ?? '',
    study: j['study'] == true,
    deck: j['deck'] != null ? Deck.parse(j['deck']) : null,
    selected: (j['selected'] as List?)?.cast<String>().toSet(),
  );
}

class Line {
  final int start, end;
  final String text;

  /// Short-lived CTC timing hints for a clause. Never serialized.
  final List<(int, String)> alignment;
  const Line(this.start, this.end, this.text, {this.alignment = const []});
  Json toJson() => {'start': start, 'end': end, 'text': text};
  factory Line.fromJson(Json j) => Line(j['start'], j['end'], j['text']);
}

class Clip {
  final int id;
  final String label;
  int start, end, at, row;
  String quote, code, note;
  String otherNote = '';
  int? anchorMs;
  bool quiet, uncertain;
  Clip({
    required this.id,
    required this.label,
    required this.start,
    required this.end,
    required this.at,
    required this.row,
    required this.quote,
    this.code = '',
    this.note = '',
    this.quiet = false,
    this.uncertain = false,
  });
  String get heading => uncertain ? '疑似$label' : label;
  Json toJson({bool local = true}) => {
    'id': id,
    'label': label,
    'start': start,
    'end': end,
    'at': at,
    'row': row,
    'quote': quote,
    if (local && otherNote.isNotEmpty) 'otherNote': otherNote,
    if (anchorMs != null) 'anchorMs': anchorMs,
    'code': code,
    if (note.isNotEmpty) 'note': note,
    'quiet': quiet,
    'uncertain': uncertain,
  };
  factory Clip.fromJson(Json j) =>
      Clip(
          id: j['id'],
          label: j['label'],
          start: j['start'],
          end: j['end'],
          at: j['at'],
          row: j['row'],
          quote: j['quote'],
          code: j['code'] ?? '',
          note: j['note'] ?? '',
          quiet: j['quiet'] == true,
          uncertain: j['uncertain'] == true,
        )
        ..otherNote = j['otherNote'] ?? ''
        ..anchorMs = j['anchorMs'];
}

class Meeting {
  final String id, source;
  final DateTime created;
  final Plan plan;
  final List<Line> lines = [];
  final List<Clip> clips = [];
  int length = 0;
  bool ended = false;
  String issue = '', digest = '', otherDigest = '';
  bool refined = false, reducedContext = false;
  DemoReport? demo;
  Meeting(this.id, this.created, this.plan, this.source);
  String get name => plan.title.trim().isEmpty ? '未命名录音' : plan.title;
  Json header({bool local = true}) => {
    'version': 2,
    'refined': refined,
    if (reducedContext) 'reducedContext': true,
    if (local && otherDigest.isNotEmpty) 'otherDigest': otherDigest,
    if (demo != null) 'demo': demo!.toJson(),
    'id': id,
    'source': source,
    'created': created.toIso8601String(),
    'plan': local
        ? plan.toJson()
        : {'title': plan.title, 'language': plan.language},
    'length': length,
    'ended': ended,
    if (local) 'issue': issue,
    'digest': digest,
    'clips': clips.map((c) => c.toJson(local: local)).toList(),
    'count': lines.length,
  };
  factory Meeting.read(Json j) {
    final s = Meeting(
      j['id'],
      DateTime.parse(j['created']),
      Plan.fromJson(j['plan']),
      j['source'],
    );
    s.length = j['length'] ?? 0;
    s.issue = j['issue'] ?? '';
    s.ended = j['ended'] == true;
    s.digest = j['digest'] ?? '';
    s.otherDigest = j['otherDigest'] ?? '';
    s.refined = j['refined'] == true;
    s.reducedContext = j['reducedContext'] == true;
    if (j['demo'] is Json) {
      try {
        s.demo = DemoReport.read(j['demo']);
      } catch (_) {
        s.demo = null;
      }
    }
    for (final item in (j['clips'] as List? ?? [])) {
      s.clips.add(Clip.fromJson(item));
    }
    return s;
  }
  String transcript([Clip? clip]) => lines
      .where((r) => clip == null || r.end > clip.start && r.start < clip.end)
      .map((r) => '[${clock(r.start)}] ${r.text}')
      .join('\n');

  /// Keep millisecond alignment for a player loading a sidecar SRT.
  String subtitles() {
    String stamp(int t) {
      final v = Duration(milliseconds: t);
      String two(int n) => n.toString().padLeft(2, '0');
      return '${two(v.inHours)}:${two(v.inMinutes % 60)}:${two(v.inSeconds % 60)},${(t % 1000).toString().padLeft(3, '0')}';
    }

    final cues = <Line>[];
    for (final row in lines) {
      final clean = row.text.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
      if (clean.isEmpty) continue;
      final end = max(row.start + 1, row.end);
      if (cues.isNotEmpty && row.start <= cues.last.start) {
        final previous = cues.removeLast();
        cues.add(
          Line(
            previous.start,
            max(previous.end, end),
            '${previous.text} $clean',
          ),
        );
      } else {
        if (cues.isNotEmpty && cues.last.end > row.start) {
          final previous = cues.removeLast();
          cues.add(Line(previous.start, row.start, previous.text));
        }
        cues.add(Line(row.start, end, clean));
      }
    }
    return [
      for (final (i, row) in cues.indexed)
        '${i + 1}\n${stamp(row.start)} --> ${stamp(row.end)}\n${row.text}\n\n',
    ].join();
  }

  int nearest(int ms) {
    if (lines.isEmpty) return -1;
    int left = 0, right = lines.length;
    while (left < right) {
      int mid = (left + right) ~/ 2;
      if (lines[mid].start <= ms) {
        left = mid + 1;
      } else {
        right = mid;
      }
    }
    return max(0, left - 1);
  }

  Clip mark(int ms) {
    final at = ms.clamp(0, length).toInt();
    final i = nearest(at);
    final clip = Clip(
      id: clips.length + 1,
      label: '手动标记',
      start: max(0, at - 8000),
      end: at + 8000,
      at: at,
      row: i,
      quote: i < 0 ? '回听此处' : lines[i].text,
      quiet: true,
    );
    clips.add(clip);
    if (ended) clip.end = min(length, clip.end);
    digest = '';
    otherDigest = '';
    return clip;
  }

  void switchVersion(List<Line> replacement) {
    if (!ended || replacement.isEmpty) throw StateError('没有可用的另一版转写');
    for (final c in clips) {
      if (c.row >= 0 && c.row < lines.length && c.label != '手动标记') {
        final original = lines[c.row];
        c.anchorMs ??= (original.start + original.end) ~/ 2;
      } else {
        c.anchorMs ??= c.at;
      }
      final old = c.note;
      c.note = c.otherNote;
      c.otherNote = old;
    }
    final old = digest;
    digest = otherDigest;
    otherDigest = old;
    lines
      ..clear()
      ..addAll(replacement);
    refined = !refined;
    for (final c in clips) {
      c.row = nearest(c.anchorMs!);
    }
  }

  void seal() {
    ended = true;
    for (final c in clips) {
      c.end = min(c.end, length);
    }
  }

  // Extractive notes only. Do not invent a deadline or an exam topic.
  String extract({Clip? clip}) {
    final from = clip?.start ?? 0;
    final until = clip?.end ?? length;
    final evidence = {for (final c in clips) c.row};
    final candidates = <(int, double)>[];
    final cue = RegExp(
      r'定义|因为|所以|区别|关键|特别|重要|本质|比如|原因|结论|注意|记住|提交|截止|means|because|important|therefore|submit|deadline',
      caseSensitive: false,
    );
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.end <= from || line.start >= until || line.text.length < 5) {
        continue;
      }
      final score =
          min(line.text.length, 50) * .04 +
          (cue.hasMatch(line.text) ? 2.0 : 0.0) +
          (evidence.contains(i) ? 1.5 : 0.0);
      candidates.add((i, score));
    }
    final picks = <int>{};
    final sections = clip == null ? min(9, max(3, length ~/ 180000)) : 2;
    candidates.sort((a, b) => b.$2.compareTo(a.$2));
    final occupied = <int>{};
    for (final entry in candidates) {
      final index = entry.$1;
      final bucket =
          ((lines[index].start - from) * sections ~/ max(1, until - from))
              .clamp(0, sections - 1)
              .toInt();
      if (occupied.add(bucket)) picks.add(index);
    }
    if (picks.isEmpty && clip != null) return clip.quote;
    final excerpts = (picks.toList()..sort())
        .map((i) {
          final line = lines[i];
          final next = i + 1 < lines.length ? lines[i + 1] : null;
          final expand =
              next != null &&
              next.start < until &&
              next.start - line.end < 1800 &&
              line.text.length < 26 &&
              !picks.contains(i + 1);
          return '[${clock(line.start)}] ${joinSpeech([line.text, if (expand) next.text])}';
        })
        .join('\n');
    if (clip != null) return excerpts;
    String entry(Clip c) => '[${clock(c.at)}] ${c.heading}  ${c.quote}';
    final actions = clips
        .where(
          (c) =>
              !c.quiet &&
              {...alwaysImmediate, '任务安排', '提交期限'}.contains(c.label),
        )
        .map(entry);
    return '行动事项\n${actions.isEmpty ? "未提取到明确事项" : actions.join("\n")}\n\n关注重点\n${clips.isEmpty ? "没有标记" : clips.map(entry).join("\n")}\n\n课堂摘录\n${excerpts.isEmpty ? "暂无足够原文" : excerpts}';
  }
}
