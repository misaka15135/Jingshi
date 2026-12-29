import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart';

/// A local vocabulary and a compact slide index. Never keep the file path,
/// embedded media, full text or a copy of the presentation in a session.
class Deck {
  final String name;
  final List<String> terms;
  final List<(int, String, List<String>)> pages;
  Deck(this.name, this.terms, this.pages);
  Map<String, dynamic> toJson() => {
    'name': name,
    'terms': terms,
    'pages': [
      for (final row in pages) [row.$1, row.$2, row.$3],
    ],
  };
  factory Deck.parse(Map<String, dynamic> j) =>
      Deck(j['name'], (j['terms'] as List).cast<String>(), [
        for (final row in j['pages'])
          (row[0] as int, row[1] as String, (row[2] as List).cast<String>()),
      ]);

  String suggest(String evidence) {
    final text = evidence.toLowerCase().replaceAll(RegExp(r'[\s-]+'), '');
    int best = 4;
    String label = '';
    for (final (n, title, words) in pages) {
      int score = 0;
      for (final word in words) {
        final key = word.toLowerCase().replaceAll('-', '');
        if (text.contains(key)) {
          score +=
              min(6, key.length) +
              (title.toLowerCase().contains(word.toLowerCase()) ? 2 : 0);
        }
      }
      if (score > best) {
        best = score;
        label = '可能相关 · 第 $n 页  $title';
      } else if (score == best) {
        label = '';
      }
    }
    return label;
  }

  static Future<Deck> load(String file, String original) =>
      Isolate.run(() => _load(file, original));

  static Deck _load(String file, String original) {
    final stem = path.basenameWithoutExtension(original);
    final pages = <(int, String, List<String>)>[];
    final weights = <String, int>{};
    final forms = <String, String>{};
    void add(String word, int value) {
      final key = word.toLowerCase();
      if (word.length < 2 ||
          word.length > 22 ||
          _ignored.contains(key) ||
          RegExp(r'^ch\d+$').hasMatch(key)) {
        return;
      }
      weights[key] = (weights[key] ?? 0) + value;
      forms.putIfAbsent(key, () => word);
      if (word.toUpperCase() == word) forms[key] = word;
    }

    for (final word in _words(stem)) {
      add(word, 22);
    }
    int total = 0;
    final stream = InputFileStream(file);
    try {
      final archive = ZipDecoder().decodeStream(stream);
      final files = {
        for (final f in archive.files)
          if (f.isFile && !f.isSymbolicLink) f.name: f,
      };
      XmlDocument? document(String name) {
        final part = files[name];
        if (part == null || part.size < 1) return null;
        total += part.size;
        if (part.size > 4 * 1024 * 1024 || total > 32 * 1024 * 1024) {
          throw const FormatException('课件文字过多，建议分章节导入');
        }
        final content = utf8.decode(part.content, allowMalformed: true);
        if (content.contains('<!DOCTYPE')) {
          throw const FormatException('课件包含不支持的文档声明');
        }
        return XmlDocument.parse(content);
      }

      final presentation = document('ppt/presentation.xml');
      final relationships = document('ppt/_rels/presentation.xml.rels');
      final slides = <(int, String)>[];
      if (presentation != null && relationships != null) {
        // Individual slide parts keep their original filenames after a
        // reorder. The only authoritative order is presentation/sldIdLst.
        final targetByID = <String, String>{};
        for (final rel in relationships.rootElement.childElements) {
          final id = rel.getAttribute('Id');
          final target = rel.getAttribute('Target');
          if (id == null ||
              target == null ||
              rel.getAttribute('TargetMode') == 'External' ||
              !(rel.getAttribute('Type') ?? '').endsWith('/slide')) {
            continue;
          }
          final item = path.posix.normalize(
            target.startsWith('/') ? target.substring(1) : 'ppt/$target',
          );
          if (item.startsWith('ppt/slides/') && item.endsWith('.xml')) {
            targetByID[id] = item;
          }
        }
        final list = presentation.rootElement.childElements
            .where((n) => n.name.local == 'sldIdLst')
            .firstOrNull;
        if (list != null) {
          for (final (i, node)
              in list.childElements
                  .where((n) => n.name.local == 'sldId')
                  .indexed) {
            final key = node.attributes
                .where((a) => a.name.local == 'id' && a.name.prefix != null)
                .firstOrNull
                ?.value;
            final part = targetByID[key];
            if (part != null) slides.add((i + 1, part));
          }
        }
      } else {
        for (final file in files.keys) {
          final m = RegExp(r'^ppt/slides/slide(\d+)\.xml$').firstMatch(file);
          if (m != null) slides.add((int.parse(m[1]!), file));
        }
        slides.sort((a, b) => a.$1.compareTo(b.$1));
      }
      if (slides.isEmpty) throw const FormatException('没有找到可读取的幻灯片');
      for (final (num, filename) in slides.take(350)) {
        final doc = document(filename);
        if (doc == null) continue;
        final runs = <String>[];
        for (final element in doc.descendantElements.where(
          (e) => e.name.local == 'p',
        )) {
          // A single term may span multiple styled runs, e.g. Hu + BERT.
          final sentence = element.descendantElements
              .where((e) => e.name.local == 't')
              .map((e) => e.innerText)
              .join()
              .trim();
          if (sentence.isNotEmpty) runs.add(sentence);
        }
        if (runs.isEmpty) {
          runs.addAll(
            doc.descendantElements
                .where((e) => e.name.local == 't')
                .map((e) => e.innerText.trim())
                .where((s) => s.isNotEmpty),
          );
        }
        if (runs.isEmpty) continue;
        final title = runs.first;
        final words = <String>{};
        for (final (i, run) in runs.indexed) {
          for (final word in _words(run)) {
            if (_ignored.contains(word.toLowerCase())) continue;
            final technical =
                word.toUpperCase() == word && word.toLowerCase() != word ||
                _related.containsKey(word.toLowerCase());
            add(word, (i == 0 ? 7 : 1) + (technical ? 6 : 0));
            if (word.length >= 2 && (technical || i == 0 || word.length >= 4)) {
              words.add(word);
            }
          }
        }
        final short = title.length > 42
            ? '${String.fromCharCodes(title.runes.take(40))}…'
            : title;
        pages.add((num, short, words.take(18).toList()));
      }
    } finally {
      stream.closeSync();
    }
    final top = weights.keys.toList()
      ..sort((a, b) => weights[b]!.compareTo(weights[a]!));
    final lexicon = <String>{...topicHints(stem)};
    for (final key in top.take(14)) {
      if (weights[key]! < 4) continue;
      lexicon.add(forms[key]!);
      lexicon.addAll(_related[key] ?? []);
    }
    for (final key in top.take(50)) {
      if (weights[key]! >= 3) lexicon.add(forms[key]!);
    }
    return Deck(original, lexicon.take(48).toList(), pages);
  }
}

const _related = <String, List<String>>{
  'ssl': ['自监督', '对比学习', 'wav2vec', 'HuBERT', 'BERT'],
  'ctc': ['对齐', 'blank', 'beam search', '空白符'],
  'attention': [
    '注意力',
    'encoder',
    'decoder',
    'embedding',
    'Transformer',
    '编码器',
    '解码器',
  ],
  'lstm': ['长短期记忆网络'],
  'embedding': ['词嵌入', '向量'],
  'transformer': ['注意力机制', '编码器', '解码器', 'embedding'],
  'cnn': ['卷积神经网络', '卷积层'],
  'rnn': ['循环神经网络'],
  'hmm': ['隐马尔可夫模型'],
  'mfcc': ['梅尔频率倒谱系数'],
  'quantization': ['量化'],
  '需求分析': ['用例图', '功能需求', '非功能需求'],
  '图像分割': ['像素', '语义分割', '实例分割'],
};
final _ignored =
    '的 第 本章 本节 案例 示例 课程 主要内容 本章小结 课程内容 最新 目录 谢谢 谢谢大家 问题 练习 作业 the and are with into based can how what which their for then this that have you from using make introduction chapter ch lecture example work our such but without where there any only more vs all well pptx model models by its analysis design one two three why another each more which when again through only from task view into other language part true false you back time learning then further can under using use that what also before after can look new given data better recognition pattern'
        .split(' ')
        .toSet();
Iterable<String> _words(String text) sync* {
  for (final m in RegExp(r'[a-zA-Z][a-zA-Z0-9-]*|[一-鿿]{2,}').allMatches(text)) {
    final raw = m[0]!;
    if (RegExp('^[一-鿿]').hasMatch(raw)) {
      if (raw.length <= 9) yield raw;
      for (final term in _related.keys) {
        if (term != raw && raw.contains(term)) yield term;
      }
    } else {
      final split = raw.replaceAllMapped(
        RegExp(r'([a-z])([A-Z])'),
        (m) => '${m[1]} ${m[2]}',
      );
      for (final word in split.split(' ')) {
        if (word.length >= 3 ||
            word.toUpperCase() == word && word.length == 2) {
          yield word;
        }
      }
      if (split != raw && raw.length <= 18) yield raw;
    }
  }
}

List<String> topicHints(String title) {
  final result = <String>{};
  for (final w in _words(title)) {
    final key = w.toLowerCase();
    if (_related.containsKey(key)) result.addAll([w, ..._related[key]!]);
    if (RegExp(r'^[A-Z0-9]{2,10}$').hasMatch(w)) result.add(w);
  }
  return result.toList();
}
