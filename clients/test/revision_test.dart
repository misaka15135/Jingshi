import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/demo_report.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/revision.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/core/streaming.dart';
import 'package:jingshi/studio.dart';

void main() {
  test('演示只按观测计数，早报、错码、过时、重复和提前结束均能识别', () {
    final r = DemoReport('test', true)
      ..past = true
      ..complete = true
      ..record('签到', '', 6300)
      ..record('签到', '7319', 12000)
      ..record('点名回答', '', 15400)
      ..record('考试重点', '', 23870)
      ..record('提交期限', '', 30800);
    expect(r.passed, isTrue);
    expect(r.timely, 5);
    expect(r.detected, 5);
    expect(r.results.first.delay, 593);
    expect(
      DemoReport.read(jsonDecode(jsonEncode(r.toJson()))).asText(),
      r.asText(),
    );
    r.record('签到', '7319', 14000);
    expect(r.extra, 1);
    expect(r.passed, isFalse);
    final failed = DemoReport('test', false)
      ..record('签到', '', 1100)
      ..record('点名回答', '', 21000)
      ..record('签到', '1234', 12200);
    expect(failed.passed, isFalse);
    expect(failed.timely, 0);
    expect(failed.detected, 2);
    expect(failed.extra, 1);
    expect(failed.results[1].delivered, isNull);
    expect(failed.headline, contains('提前'));
  });
  test(' 高负载缩短重听窗口，旧半句与新词在相同时间点拼接', () {
    final speed = Pacer(minContext: 1900)..measured(1340, span: 2600);
    const prior = [
      Word(520, '签到'),
      Word(900, '码'),
      Word(1300, '是'),
      Word(1720, '0'),
      Word(2010, '1'),
    ];
    final cut = speed.choose(
      const Cut(2200, 3300, 3700, 0, false),
      3980,
      prior,
    );
    expect(cut.base, greaterThan(1000));
    expect(cut.base, lessThan(2200));
    final lines = <Line>[];
    final writer = Committer((_, _) => false, lines.add, []);
    writer.accept(const Cut(0, 2200, 2420, 0, false), prior);
    expect(lines, isEmpty);
    writer.accept(Cut(cut.start, cut.end, cut.through, cut.base, true), const [
      Word(1740, '0'),
      Word(2020, '1'),
      Word(2240, '1'),
      Word(2460, '7'),
      Word(2630, '9'),
    ]);
    expect(lines.single.text, '签到码是01179');
    expect(lines.single.start, 440);
    final fast = Pacer()..measured(320, span: 6600);
    expect(
      fast.choose(const Cut(8800, 9900, 10300, 3700, false), 10360, []).base,
      3700,
    );
  });
  group('离线精校', () {
    late Directory tmp;
    late Shelf shelf;
    late Meeting m;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('jingshi-review-');
      shelf = Shelf(tmp);
      final j = shelf.begin(Plan(title: '计算机视觉'), '模拟参会');
      m = j.meeting;
      j.append(
        Uint8List.sublistView(
          Int16List(16 * 13000)..fillRange(0, 16 * 13000, 991),
        ),
      );
      for (final l in const [
        Line(100, 2000, '初稿内容'),
        Line(8100, 9900, '现在签到'),
      ]) {
        m.lines.add(l);
        j.add(l);
      }
      final c = m.mark(9000);
      c.note = '初稿小结';
      m.digest = '初稿的总结';
      j.finish();
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });
    test('二次识别只读原声，精校稿可来回切换，原始证据和两版小结分开', () async {
      final raw = shelf.audio(m).readAsBytesSync();
      final draft = shelf.lines(m).readAsStringSync();
      int calls = 0;
      final out = await reviewRecording(
        original: m,
        audio: shelf.audio(m),
        cancelled: () => false,
        progress: (_) {},
        decode: (c) async {
          calls++;
          return c.start == 0
              ? const [Word(230, '精校稿'), Word(1300, '中间内容'), Word(5080, '下一句')]
              : const [Word(8970, '现在'), Word(9290, '签到')];
        },
      );
      expect(calls, greaterThanOrEqualTo(2));
      expect(m.refined, isFalse);
      expect(m.lines.first.text, '初稿内容');
      shelf.switchVersion(m, newVersion: out);
      expect(m.refined, isTrue);
      expect(m.lines.first.text, '精校稿');
      expect(m.digest, isEmpty);
      expect(m.clips.single.note, isEmpty);
      expect(m.clips.single.quote, '现在签到');
      expect(m.clips.single.row, m.nearest(9000));
      m.digest = '精校总结';
      m.clips.single.note = '精校小结';
      shelf.save(m);
      final app = Studio(shelf);
      app.review(app.library.single);
      final stored = app.opened!;
      expect(stored.refined, isTrue);
      expect(stored.lines.first.text, '精校稿');
      expect(stored.clips.single.note, '精校小结');
      expect(stored.clips.single.otherNote, '初稿小结');
      expect(stored.clips.single.anchorMs, 9000);
      final found = await shelf.lookup([m.id], '精校稿', refined: {m.id});
      expect(found.containsKey(m.id), isTrue);
      expect(jsonEncode(m.header(local: false)), isNot(contains('初稿小结')));
      await app.refine();
      expect(stored.refined, isFalse);
      expect(stored.digest, '初稿的总结');
      expect(stored.clips.single.note, '初稿小结');
      expect(stored.lines.first.text, '初稿内容');
      await app.refine();
      expect(stored.refined, isTrue);
      expect(stored.clips.single.note, '精校小结');
      expect(shelf.lines(m, refined: false).readAsStringSync(), draft);
      expect(shelf.audio(m).readAsBytesSync(), orderedEquals(raw));
      shelf.lines(m, refined: true).deleteSync();
      final restored = shelf.history().single;
      shelf.hydrate(restored);
      expect(restored.refined, isFalse);
      expect(restored.lines.first.text, '初稿内容');
      expect(restored.digest, '初稿的总结');
    });
    test('取消、无语音和模型故障均保留原稿', () async {
      bool stop = false;
      final before = shelf.metadata(m).readAsStringSync();
      final result = await reviewRecording(
        original: m,
        audio: shelf.audio(m),
        cancelled: () => stop,
        progress: (_) {},
        decode: (c) async {
          stop = true;
          return const [Word(100, '未完成')];
        },
      );
      expect(result, isEmpty);
      await expectLater(
        reviewRecording(
          original: m,
          audio: shelf.audio(m),
          cancelled: () => false,
          progress: (_) {},
          decode: (c) async => [],
        ),
        throwsStateError,
      );
      await expectLater(
        reviewRecording(
          original: m,
          audio: shelf.audio(m),
          cancelled: () => false,
          progress: (_) {},
          decode: (c) async => throw StateError('拒绝'),
        ),
        throwsStateError,
      );
      expect(shelf.metadata(m).readAsStringSync(), before);
      expect(shelf.lines(m, refined: true).existsSync(), isFalse);
    });
  });
}
