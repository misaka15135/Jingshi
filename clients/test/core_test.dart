import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/recognizer.dart';
import 'package:jingshi/core/rules.dart';
import 'package:jingshi/core/session.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/core/streaming.dart';

class StubModel extends Decoder {
  final cuts = <Cut>[];
  bool closed = false;
  @override
  Future<List<Word>> decode(Cut cut) async {
    cuts.add(cut);
    if (cut.start == 0) {
      return const [
        Word(100, '现'),
        Word(210, '在'),
        Word(400, '签'),
        Word(600, '到'),
      ];
    }
    return [];
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  Meeting example([Plan? plan]) => Meeting(
    '1796000000000000',
    DateTime(2026, 11, 30),
    plan ??
        Plan(
          title: '语音识别',
          selected: labels.toSet(),
          names: '张昊，Hao',
          study: true,
        ),
    '麦克风',
  );
  group('提醒和片段', () {
    test('回顾只标记，立即行动弹一次，出现验证码后更新同一条', () {
      final s = example(), o = Observer(s);
      expect(o.accept(const Line(0, 1000, '上周你们忘了签到')), isEmpty);
      final now = o.accept(const Line(2300, 4200, '同学们现在签到'));
      expect(now.single.label, '签到');
      expect(o.accept(const Line(4800, 6000, '抓紧时间签到')), isEmpty);
      final code = o.accept(const Line(7000, 9300, '签到码是零幺两三'));
      expect(code.single, same(now.single));
      expect(code.single.code, '0123');
      expect(s.clips.length, 2);
      expect(s.clips.first.quiet, isTrue);
      expect(codeIn('code is 000987'), '000987');
      expect(codeIn('第 2026 章'), isEmpty);
      expect(codeIn('签到码是 12'), isEmpty);
      expect(codeIn('签到码是 12345678912345'), isEmpty);
    });
    test('跨分段的姓名和问题，保留同音不确定性', () {
      final s = example(), o = Observer(s);
      expect(o.accept(const Line(3100, 4400, '请张浩同学')), isEmpty);
      final h = o.accept(const Line(4600, 5500, '回答一下')).single;
      expect(h.label, '点名回答');
      expect(h.quote, '请张浩同学回答一下');
      expect(h.uncertain, isTrue);
      expect(o.accept(const Line(92000, 94300, '请李华回答')), isEmpty);
      expect(
        o
            .accept(
              const Line(101200, 104000, 'Hao could you answer this question'),
            )
            .single
            .label,
        '点名回答',
      );
    });
    test('扫码不把音频码率当作行动，期限需要上下文', () {
      final s = example(), o = Observer(s);
      expect(o.accept(const Line(500, 1300, '我们现在扫一下码率')), isEmpty);
      expect(o.accept(const Line(1500, 2200, '一直到我们的音频的截止')), isEmpty);
      expect(
        o.accept(const Line(3000, 3700, 'We lost it due to the noise')),
        isEmpty,
      );
      expect(o.accept(const Line(4400, 5100, '作业周五截止')).single.label, '提交期限');
      expect(o.accept(const Line(8200, 9300, '顺便再扫一个码哈')).single.label, '扫码');
      expect(o.accept(const Line(12900, 13900, '然后扫个码')), isEmpty);
      expect(o.accept(const Line(57100, 57600, '现在再扫二维码')).single.label, '扫码');
    });
    test('考试重点向前找例子，换题后停止延长', () {
      final s = example(), o = Observer(s);
      o.accept(const Line(500, 1300, '第一节回顾'));
      o.accept(const Line(2000, 3400, '举个例子来看看卷积'));
      o.accept(const Line(4500, 5500, '对这两项进行求和'));
      final key = o.accept(const Line(6100, 7500, '这个是期末考试重点')).single;
      expect(key.start, 900);
      o.accept(const Line(8500, 9600, '一直这样推到底'));
      o.accept(const Line(10800, 11600, '接下来我们讲下一章'));
      o.accept(const Line(13500, 15000, '第一种做法'));
      expect(key.end, inInclusiveRange(9600, 10800));
      expect(s.transcript(key), contains('卷积'));
      expect(s.transcript(key), isNot(contains('第一种')));
    });
    test('用户开关、术语、普通知识点和自定义提示互不干扰', () {
      final s = example(
        Plan(
          title: '语音识别（周三）',
          custom: '实验分组,word error rate,C++',
          selected: {},
          study: true,
        ),
      );
      final o = Observer(s);
      expect(s.plan.hints, contains('CTC'));
      expect(o.accept(const Line(0, 1700, '大家现在签到')), isEmpty);
      expect(o.accept(const Line(4000, 5900, '这个操作的本质上是一次求和')), isEmpty);
      expect(s.clips.single.label, '概念解释');
      expect(o.accept(const Line(8100, 9200, '下面说实验')), isEmpty);
      expect(o.accept(const Line(9300, 10400, '分组的事情')).single.label, '实验分组');
      expect(
        o
            .accept(const Line(15400, 16800, 'this is word error rate'))
            .single
            .label,
        'word error rate',
      );
      expect(
        o.accept(const Line(19000, 20600, '请使用C++编程')).single.label,
        'C++',
      );
    });
    test('用户主动整理才生成，书签不破坏原声边界', () {
      final s = example(), o = Observer(s);
      o.accept(const Line(100, 950, '请各位马上签到'));
      o.accept(const Line(1600, 3050, '作业周五提交，周五截止'));
      s.length = 5800;
      s.seal();
      expect(s.digest, isEmpty);
      s.digest = s.extract();
      expect(s.digest, contains('作业'));
      final c = s.mark(5000);
      expect(c.end, 5800);
      expect(c.start, 0);
      expect(s.digest, isEmpty);
      expect(s.nearest(1900), 1);
      expect(clock(3600000), '01:00:00');
    });
  });

  group('时序与本地保存', () {
    late Directory tmp;
    late Shelf shelf;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('jingshi-test-');
      shelf = Shelf(tmp);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });
    test('不规则音频包与连续输入得到一致的分段', () {
      final pcm = Int16List(16000 * 10 + 81);
      pcm.fillRange(0, 40000, 1100);
      pcm.fillRange(90000, pcm.length, 1300);
      final buffer = Uint8List.sublistView(pcm);
      List<List<int>> parts(int block) {
        final rows = <List<int>>[];
        final detector = Slicer(
          (c) => rows.add([c.start, c.end, c.through, c.base]),
        );
        for (int j = 0; j < buffer.length; j += block) {
          detector.feed(
            Uint8List.sublistView(
              buffer,
              j,
              (j + block).clamp(0, buffer.length),
            ),
          );
        }
        detector.flush();
        return rows;
      }

      final cuts = parts(buffer.length);
      expect(parts(2527), cuts);
      expect(parts(3200), cuts);
      expect(cuts.last[1], 10005);
      expect(cuts.any((e) => e[1] == 2850), isTrue);
    });
    test('负载高时保留未决内容，严禁跨停顿合并', () {
      final speed = Pacer()..measured(1700);
      const a = Cut(4100, 5200, 5600, 0, false),
          b = Cut(5200, 6300, 6700, 100, false);
      final pair = speed.choose(a, 7700, const [Word(2490, '密')], next: b);
      expect(pair.end, b.end);
      expect(pair.base, lessThan(2490));
      const end = Cut(4100, 5200, 5200, 0, true);
      expect(speed.choose(end, 8100, [], next: b).end, 5200);
    });
    test('数字连续出现不提前截断', () {
      final lines = <Line>[];
      final committer = Committer((s, t) => true, lines.add, []);
      const digits = [
        Word(100, '7'),
        Word(240, '3'),
        Word(360, '1'),
        Word(580, '9'),
      ];
      committer.accept(const Cut(0, 300, 600, 0, false), digits);
      expect(lines, isEmpty);
      committer.accept(const Cut(300, 840, 840, 0, true), digits);
      expect(lines.single.text, '7319');
    });
    test('未完成录音启动时恢复 WAV、末尾损坏行可跳过，已删除的不会重建', () {
      final m = example();
      shelf.folder(m.id).createSync();
      shelf.save(m);
      shelf.audio(m).writeAsBytesSync([...waveHeader(0), ...Uint8List(32001)]);
      shelf
          .lines(m)
          .writeAsStringSync('{"start":10,"end":20,"text":"示例"}\n{"star');
      final recovered = shelf.history().single;
      final head = ByteData.sublistView(shelf.audio(m).readAsBytesSync());
      expect(head.getUint32(40, Endian.little), 32000);
      expect(recovered.length, 1000);
      expect(recovered.lines.single.text, '示例');
      expect(recovered.issue, contains('中断'));
      expect(recovered.ended, isTrue);
      shelf.remove(recovered);
      expect(shelf.history(), isEmpty);
      expect(() => shelf.folder('../anywhere'), throwsArgumentError);
    });
    test('清理周期默认关闭，只影响过期且结束的记录', () {
      final old = example()..seal();
      shelf.folder(old.id).createSync();
      shelf.save(old);
      expect(shelf.history(now: DateTime(2027, 6)).length, 1);
      expect(shelf.history(keepDays: 30, now: DateTime(2027, 6)), isEmpty);
      final pref = Preferences()
        ..remember(Plan(title: '计算机视觉', language: 'en'));
      shelf.savePreferences(pref);
      expect(shelf.settings().courses.single.language, 'en');
      expect(shelf.settings().keepDays, 0);
    });
    test('结束等待未完成推理，回听片段与 ZIP 内容一致', () async {
      final journal = shelf.begin(Plan(title: '一次课'), '演示');
      final audio = Int16List(32000)..fillRange(0, 32000, 345);
      final decoder = StubModel();
      final alerts = <Clip>[];
      final session = Session(journal, decoder, () {}, alerts.add, fail);
      session.feed(Uint8List.sublistView(audio));
      session.mark();
      await session.finish();
      final m = shelf.history().single;
      shelf.hydrate(m);
      expect(alerts.single.label, '签到');
      expect(m.lines.single.text, '现在签到');
      expect(decoder.closed, isTrue);
      expect(shelf.audio(m).lengthSync(), 64044);
      expect(m.clips.length, 2);
      final archive = await shelf.export(m, tmp);
      final before = ZipDecoder().decodeBytes(archive.readAsBytesSync());
      expect(before.findFile('课堂总结.txt'), isNull);
      m.digest = m.extract();
      final export = ZipDecoder().decodeBytes(
        (await shelf.export(m, tmp)).readAsBytesSync(),
      );
      expect(export.findFile('课堂总结.txt'), isNotNull);
      expect(export.findFile('完整录音.wav')?.size, 64044);
      expect(export.files.where((f) => f.name.endsWith('/原声.wav')).length, 2);
      expect(export.files.every((f) => !f.name.contains('..')), isTrue);
      final clips = await shelf.export(m, tmp, scope: ExportAudio.clips);
      final selected = ZipDecoder().decodeBytes(clips.readAsBytesSync());
      expect(selected.findFile('完整录音.wav'), isNull);
      expect(selected.files.where((f) => f.name.endsWith('/原声.wav')).length, 2);
      final text = await shelf.export(m, tmp, scope: ExportAudio.text);
      final pages = ZipDecoder().decodeBytes(text.readAsBytesSync());
      expect(pages.findFile('课堂字幕.srt'), isNotNull);
      expect(pages.findFile('课堂总结.txt'), isNotNull);
      expect(pages.files.where((f) => f.name.endsWith('.wav')), isEmpty);
      expect({text.path, clips.path, archive.path}.length, 3);
      expect(shelf.audio(m).lengthSync(), 64044);
    });
  });
}
