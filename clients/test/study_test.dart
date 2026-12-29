import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/rules.dart';
import 'package:jingshi/core/streaming.dart';

void main() {
  Meeting lesson() => Meeting(
    '1800000000000000',
    DateTime(2026),
    Plan(title: '语音识别', study: true),
    '测试',
  );
  test('CTC 时间只定位已说出的知识点，保留长句背景，不弹窗、不保存逐词副本', () {
    final m = lesson();
    final o = Observer(m);
    final emit = Committer(o.ready, (line) {
      expect(o.accept(line), isEmpty);
    }, m.plan.hints);
    const body = '先看一个问题，比如说从南门到北门';
    emit.accept(const Cut(0, 8200, 8200, 0, true), [
      for (final (i, w) in body.split('').indexed) Word(100 + 400 * i, w),
    ]);
    final c = m.clips.single;
    expect(c.label, '例题与类比');
    expect(c.at, 100 + 400 * body.indexOf('说'));
    expect(c.end, greaterThan(c.at));
    expect(c.quiet, isTrue);
    expect(m.lines.single.alignment, isEmpty);
    expect(
      m.lines.single.toJson().keys,
      unorderedEquals(['text', 'start', 'end']),
    );
  });
  test('跨句举例等待后文。新话题、行政提醒和静默不会混进片段', () {
    final m = lesson();
    final o = Observer(m);
    const s = '好我们举个例子';
    o.accept(
      Line(
        0,
        3400,
        s,
        alignment: [
          for (final (i, w) in s.split('').indexed) (100 + i * 400, w),
        ],
      ),
    );
    expect(m.clips, isEmpty);
    expect(o.accept(const Line(4050, 6800, '这里有两条合法路径')), isEmpty);
    expect(m.clips.single.at, 2100);
    expect(m.clips.single.start, 0);
    expect(o.accept(const Line(8000, 9800, '现在开始签到')), hasLength(1));
    expect(m.clips.first.end, 6800);
    expect(o.accept(const Line(27000, 29500, '刚刚讲过的概念在这里定义为合法路径')), isEmpty);
    expect(m.clips.last.label, '概念解释');
    expect(m.clips.last.start, 27000);
  });
  test('连续列项分别成段，段内举例不会拆断当前项目', () {
    final m = lesson();
    final o = Observer(m);
    int t = 0;
    for (final text in [
      '有三个任务，第一个是识别语音',
      '比如说输入中文的音频',
      '输出中文文本，并且这是第一个',
      '然后第二个就是翻译',
      '比如说输入法语输出英语',
      '接下来第三个任务涉及多语言',
    ]) {
      expect(o.accept(Line(t, t + 2300, text)), isEmpty);
      t += 3000;
    }
    expect(m.clips.map((c) => c.label), ['分项讲解', '分项讲解', '分项讲解']);
    expect(m.clips.map((c) => c.start), [0, 9000, 15000]);
    expect(m.clips.first.quote, contains('中文的音频'));
  });
}
