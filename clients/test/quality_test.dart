import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/rules.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/core/streaming.dart';
import 'package:jingshi/studio.dart';

void main() {
  test('姓名只在勾选点名时参与本地语音模型解码，不污染课程词表', () {
    final opts = Plan(names: '林子涵、小明,Hao', title: '语音识别');
    expect(opts.hints, isNot(contains('林子涵')));
    expect(opts.decodingHints, containsAll(['林子涵', '小明', 'CTC']));
    opts.selected.remove('点名回答');
    expect(opts.decodingHints, isNot(contains('林子涵')));
  });
  test('短窗口重复识别同一个英文词时对齐不同分词，保留真实重复和数字', () {
    String run(String prior, List<Word> fresh) {
      final lines = <Line>[];
      final c = Committer((_, _) => false, lines.add, []);
      c.accept(const Cut(0, 1100, 1460, 0, false), [
        const Word(240, 'This'),
        Word(760, prior),
        const Word(1160, ' then'),
      ]);
      c.accept(const Cut(1100, 1750, 1750, 630, true), fresh);
      return lines.map((e) => e.text).join('/');
    }

    expect(
      run(' example', const [
        Word(980, 'Ex'),
        Word(1040, 'amp'),
        Word(1070, 'le'),
        Word(1240, ' shows'),
      ]),
      'This example shows',
    );
    expect(
      run(' very', const [Word(1110, ' very'), Word(1310, ' nice')]),
      'This very very nice',
    );
    expect(run(' 1', const [Word(1110, '1'), Word(1310, '2')]), 'This 112');
  });
  test('口述码跨越多次停顿，保留前导零和证据，拒绝无关数字、重复和过期内容', () {
    final m = Meeting('1800000000000000', DateTime(2026), Plan(), '测试');
    final o = Observer(m);
    expect(o.accept(const Line(10, 750, '现在签到码是')), hasLength(1));
    expect(o.accept(const Line(960, 1220, '零')), isEmpty);
    expect(o.accept(const Line(2010, 2470, '〇')), isEmpty);
    final code = o.accept(const Line(3500, 4200, '七五')).single;
    expect(code.code, '0075');
    expect(code.quote, contains('签到码是 零 〇 七五'));
    expect(m.clips, hasLength(1));
    expect(
      codeContext('7319', 3000, [const Line(0, 2000, '签到码是7319')]).$1,
      isEmpty,
    );
    expect(
      codeContext('1234', 9000, [const Line(0, 2000, '签到码是')]).$1,
      isEmpty,
    );
    expect(codeContext('1234', 2400, [const Line(0, 2000, '学号是')]).$1, isEmpty);
    expect(codeIn('decode 9088'), isEmpty);
    expect(codeIn('签到码是 012345678912 3'), isEmpty);
    final history = Observer(
      Meeting('1800000000000000', DateTime(2026), Plan(), '测试'),
    );
    expect(history.accept(const Line(0, 1000, '上周签到码是')), isEmpty);
    history.accept(const Line(1250, 1380, '零零'));
    expect(history.accept(const Line(2150, 2760, '七五')), isEmpty);
    expect(history.meeting.clips.single.code, '0075');
  });
  test('扫码指令可包含数量、方位及指示词。排除专业术语，尊重只选扫码', () {
    for (final s in [
      '请大家扫一码',
      '扫下屏幕上这个二维码',
      '扫一扫右上角的码',
      'scan that QR code',
      '现在扫码签到',
    ]) {
      final m = Meeting(
        '1800000000000000',
        DateTime(2026),
        Plan(selected: {'扫码'}),
        '测试',
      );
      expect(Observer(m).accept(Line(2000, 3500, s)).single.label, '扫码');
    }
    for (final s in [
      '扫频的结果',
      '扫码率变化',
      '扫一码本',
      '扫一下码元',
      'scan codecs',
      'scan this codebook',
    ]) {
      final m = Meeting('1800000000000000', DateTime(2026), Plan(), '测试');
      expect(Observer(m).accept(Line(2000, 3500, s)), isEmpty, reason: s);
    }
  });
  test('长语句达到提交长度时，不把数字和跨窗词尾截断', () {
    for (final pair in [
      ('7', '3'),
      ('AS', 'R'),
      ('Trans', 'former'),
      ('V', '2'),
    ]) {
      final rows = <Line>[];
      final commit = Committer((_, _) => false, rows.add, const [
        'Transformer',
        'ASR',
      ]);
      final words = [
        for (int n = 0; n < 9; n++) Word(50 + n * 380, '声'),
        Word(3420, pair.$1),
        Word(3580, pair.$2),
      ];
      commit.accept(const Cut(0, 3500, 3800, 0, false), words);
      expect(rows, isEmpty, reason: pair.toString());
      expect(commit.preview, endsWith(pair.$1));
      commit.accept(const Cut(3500, 4400, 4400, 0, true), words);
      expect(rows.single.text, endsWith('${pair.$1}${pair.$2}'));
    }
  });
  test('快速模式只复核孤立短句，同一段音频中已有紧急证据时不改写', () async {
    const ask = Cut(8600, 17200, 17950, 5950, false);
    const hypothesis = [
      Word(8950, '那'),
      Word(9100, '就'),
      Word(9600, '直接'),
      Word(9800, '点'),
      Word(10040, '名'),
      Word(10500, '结果'),
    ];
    const better = [
      Word(8950, '那'),
      Word(9100, '就'),
      Word(9600, '直接'),
      Word(9800, '点'),
      Word(10040, '名'),
      Word(10500, '签到'),
    ];
    final requests = <Cut>[];
    Future<List<Word>> run(Cut c) async {
      requests.add(c);
      return c == ask ? hypothesis : better;
    }

    final result = await decodeImport(ask, run, (_, _) => false);
    expect(result, better);
    expect(requests.length, 2);
    expect(requests.last.base, 7950);
    expect(requests.last.through, 11300);
    requests.clear();
    expect(await decodeImport(ask, run, (_, _) => true), hypothesis);
    expect(requests.length, 1);
    final mismatch = await decodeImport(
      ask,
      (cut) async => cut == ask
          ? hypothesis
          : [const Word(300, '完全不同'), const Word(1000, '的段落')],
      (_, _) => false,
    );
    expect(mismatch, hypothesis);
  });
  test('SRT 以毫秒对齐，重叠处收口，保留前导零和小时进位', () {
    final m = Meeting('1800000000000000', DateTime(2026), Plan(), '测试');
    m.lines.addAll(const [
      Line(3599800, 3600200, 'CTC\n与 ASR'),
      Line(3600000, 3601100, '签到码 0075'),
    ]);
    expect(
      m.subtitles(),
      '1\n00:59:59,800 --> 01:00:00,000\nCTC 与 ASR\n\n2\n01:00:00,000 --> 01:00:01,100\n签到码 0075\n\n',
    );
  });
  group('本地历史', () {
    late Directory dir;
    late Shelf shelf;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('jingshi-daily-');
      shelf = Shelf(dir);
    });
    tearDown(() {
      dir.deleteSync(recursive: true);
    });
    test('原文跨会话搜索返回第一处命中，资料库不装载整堂课', () async {
      final j = shelf.begin(Plan(title: '语音识别'), '导入');
      final m = j.meeting;
      for (int i = 0; i < 3600; i++) {
        final line = Line(
          2000 * i,
          2000 * i + 1600,
          i == 2750 || i == 2780 ? '通过 Transformer 得到特征' : '这一句没有关键术语',
        );
        m.lines.add(line);
        j.add(line);
      }
      j.finish();
      final unopened = shelf.history().single;
      expect(unopened.lines, isEmpty);
      final found = await shelf.lookup([unopened.id], 'TrAnSfOrMeR');
      expect(found[unopened.id]!.start, 5500000);
      expect(unopened.lines, isEmpty);
      final s = Studio(shelf);
      s.review(s.library.single, at: found.values.first.start);
      expect(s.opened!.nearest(s.searchAnchor!), 2750);
      s.leave();
      expect(s.library.single.lines, isEmpty);
      s.review(s.library.single);
      expect(s.opened!.lines.length, 3600);
      expect(s.searchAnchor, isNull);
      s.leave();
      shelf.remove(unopened);
      expect(await shelf.lookup([unopened.id], 'transformer'), isEmpty);
    });
    test('只生成选定的片段小结。重新打开后仍然可以回听和导出', () async {
      final j = shelf.begin(Plan(title: '语音识别'), '演示');
      final m = j.meeting;
      j.append(Uint8List(32000 * 24));
      for (final l in const [
        Line(250, 840, '今天我们讲课程的要求'),
        Line(600, 1900, '作业需要在周五之前提交'),
        Line(19000, 20400, '第二个要求是回顾实验'),
      ]) {
        m.lines.add(l);
        j.add(l);
      }
      m.mark(1000);
      m.mark(19000);
      j.finish();
      final s = Studio(shelf);
      s.review(s.library.single);
      final c = s.opened!.clips.first;
      expect(c.note, isEmpty);
      s.summarize(clip: c);
      expect(c.note, contains('周五'));
      expect(s.opened!.digest, isEmpty);
      s.leave();
      final stored = shelf.history().single;
      expect(stored.clips.first.note, c.note);
      expect(stored.clips.last.note, isEmpty);
      final archive = await shelf.export(stored, dir);
      final bundle = ZipDecoder().decodeBytes(archive.readAsBytesSync());
      expect(bundle.findFile('课堂总结.txt'), isNull);
      expect(
        bundle.files.where((f) => f.name.endsWith('片段总结.txt')),
        hasLength(1),
      );
      expect(utf8.decode(bundle.findFile('课堂字幕.srt')!.content), contains('周五'));
      final clip = bundle.files.where((f) => f.name.endsWith('原声.wav')).first;
      expect(clip.size, 44 + 32000 * 9);
    });
  });
}
