import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/features.dart';
import 'package:jingshi/core/revision.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/core/streaming.dart';

void main() {
  test('噪声下限校准只在长且高能量的片段上生效，衰减幅度有界', () {
    final speech = Int16List(64000)..fillRange(0, 64000, 8000);
    Float32List levels() => Float32List.fromList([
      for (int j = 0; j < 400; j++)
        for (int i = 0; i < 80; i++)
          i == 0
              ? 10
              : i == 1
              ? 42
              : 3,
    ]);
    final mel = levels();
    FilterBank.attenuate(mel, 400, Int16List(64000));
    expect(mel, orderedEquals(levels()));
    FilterBank.attenuate(mel, 400, Int16List.sublistView(speech, 0, 18000));
    expect(mel, orderedEquals(levels()));
    FilterBank.attenuate(mel, 400, speech);
    expect(mel[0], closeTo(9.6, .0001));
    expect(mel[1], 37);
    expect(mel[2], 3);
    expect(speech.every((s) => s == 8000), isTrue);
  });
  test('短时过载缩短回看，恢复后重新使用长窗口', () {
    const a = Cut(6600, 7700, 8100, 1500, false);
    final pace = Pacer();
    pace.measured(1390, span: 2700);
    final urgent = pace.choose(a, 8100, []);
    expect(urgent.base, greaterThan(5500));
    expect(urgent.base, lessThan(6600));
    expect(urgent.through, a.through);
    for (int i = 0; i < 20; i++) {
      pace.measured(250, span: 4500);
    }
    expect(pace.choose(a, 8120, []).base, a.base);
  });
  group('保护本机原件', () {
    late Directory tmp;
    late Shelf shelf;
    late Meeting m;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('jingshi-safety-');
      shelf = Shelf(tmp);
      final j = shelf.begin(
        Plan(title: '课程 A', names: '不公开的名字', custom: '私有关注', terms: '私有词表'),
        '麦克风',
      );
      m = j.meeting;
      j.append(Uint8List(32000));
      const line = Line(250, 700, '这是原文');
      m.lines.add(line);
      j.add(line);
      j.finish();
    });
    tearDown(() => tmp.deleteSync(recursive: true));
    test('中断后若音频被其他文件替换，保留原件和已写原文，不改写、不导出、不重识别', () async {
      m.ended = false;
      shelf.save(m);
      final other = Uint8List.fromList([
        ...waveHeader(32001),
        ...Uint8List(32001),
      ]);
      other[22] = 2;
      shelf.audio(m).writeAsBytesSync(other);
      final restored = shelf.history().single;
      expect(restored.ended, isTrue);
      expect(restored.issue, contains('格式异常'));
      expect(restored.lines.single.text, '这是原文');
      expect(shelf.audio(m).readAsBytesSync(), orderedEquals(other));
      final zip = ZipDecoder().decodeBytes(
        (await shelf.export(restored, tmp)).readAsBytesSync(),
      );
      expect(zip.findFile('完整录音.wav'), isNull);
      expect(zip.findFile('完整转写.txt'), isNotNull);
      await expectLater(
        reviewRecording(
          original: restored,
          audio: shelf.audio(m),
          decode: (_) => fail('不能重识别外部文件'),
          progress: (_) {},
          cancelled: () => false,
        ),
        throwsStateError,
      );
    });
    test('异常清理周期忽略，档案不丢失', () {
      final later = m.created.add(const Duration(days: 400));
      for (final d in [-1, 1, 8, 15, 100]) {
        expect(shelf.history(keepDays: d, now: later), hasLength(1));
      }
      expect(shelf.history(keepDays: 365, now: later), isEmpty);
    });
    test('分享包移除姓名、词表和另一版小结，保留课程名、原文和字幕', () async {
      m.otherDigest = '未选中的小结';
      final zip = ZipDecoder().decodeBytes(
        (await shelf.export(m, tmp)).readAsBytesSync(),
      );
      final json = utf8.decode(zip.findFile('时间线.json')!.content);
      for (final p in ['不公开的名字', '私有关注', '私有词表', '未选中的小结']) {
        expect(json, isNot(contains(p)));
      }
      expect(json, contains('课程 A'));
      expect(json, contains('这是原文'));
      expect(zip.findFile('课堂字幕.srt'), isNotNull);
      expect(shelf.history().single.plan.names, '不公开的名字');
    });
  });
}
