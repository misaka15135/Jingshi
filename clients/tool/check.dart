import 'dart:io';
import 'dart:typed_data';
import 'dart:ffi';
import 'package:sherpa_onnx/sherpa_onnx.dart' as onnx;
import 'dart:convert';
import 'dart:math';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/course.dart';
import 'package:path/path.dart' as paths;
import 'package:jingshi/core/rules.dart';
import 'package:jingshi/core/streaming.dart';
import 'package:jingshi/core/recognizer.dart';

Future<void> main(List<String> args) async {
  if (Platform.isWindows) {
    final base = onnx.resolveSherpaOnnxPathSync();
    if (base != null) DynamicLibrary.open('$base/onnxruntime.dll');
  }
  for (final path in args.isEmpty ? ['assets/sample/demo.wav'] : args) {
    final head = File(path).openSync();
    final header = ByteData.sublistView(head.readSync(44));
    head.closeSync();
    if (header.getUint16(22, Endian.little) != 1 ||
        header.getUint32(24, Endian.little) != 16000 ||
        header.getUint16(34, Endian.little) != 16 ||
        header.getUint32(36, Endian.little) != 0x61746164) {
      throw ArgumentError('请先转换为标准 16 kHz 单声道 PCM16 WAV 文件');
    }
    final deckPath = Platform.environment['PPTX'];
    final deck = deckPath != null
        ? await Deck.load(deckPath, paths.basename(deckPath))
        : null;
    final s = Meeting(
      'bench',
      DateTime.now(),
      Plan(
        title: path.endsWith('politics.wav') ? '习近平新时代中国特色社会主义思想概论' : '语音识别',
        language: Platform.environment['LANGUAGE_ID'] ?? '',
        names: '张昊，Hao',
        study: true,
        deck: deck,
        selected: labels.toSet(),
      ),
      path,
    );
    final observer = Observer(s);
    final clock = Stopwatch()..start();
    final model = Decoder();
    await model.start(
      'assets/asr',
      s.plan.language,
      path,
      hints: s.plan.hints,
      labels: s.plan.selected.toList(),
    );
    final init = clock.elapsedMilliseconds;
    final cuts = <Cut>[];
    final file = File(path).openSync()..setPositionSync(44);
    final slicer = Slicer(
      cuts.add,
      window: int.parse(Platform.environment['WINDOW'] ?? '6600'),
      hop: int.parse(Platform.environment['HOP'] ?? '1100'),
      margin: int.parse(Platform.environment['MARGIN'] ?? '360'),
    );
    int size = 0;
    while (true) {
      final b = file.readSync(6214);
      if (b.isEmpty) break;
      size += b.length;
      slicer.feed(b);
    }
    slicer.flush();
    file.closeSync();
    s.length = size ~/ 32;
    final stats = <int>[];
    int t = 0;
    final alerts = [];
    final writer = Committer(observer.ready, (line) {
      for (final a in observer.accept(line)) {
        alerts.add([a.heading, t, a.quote]);
      }
    }, s.plan.hints);
    int busyUntil = 0;
    final pace = Pacer();
    int merged = 0;
    for (int i = 0; i < cuts.length; i++) {
      final raw = cuts[i];
      final c = Platform.environment['FIXED'] == '1'
          ? raw
          : pace.choose(
              raw,
              max(raw.through, busyUntil),
              writer.pending,
              next: i + 1 < cuts.length ? cuts[i + 1] : null,
            );
      if (c.end != raw.end) {
        i++;
        merged++;
      }
      final start = clock.elapsedMilliseconds;
      final words = Platform.environment['IMPORT'] == '1'
          ? await decodeImport(c, model.decode, observer.ready)
          : await model.decode(c);
      final dt = clock.elapsedMilliseconds - start;
      busyUntil = max(c.through, busyUntil) + dt;
      pace.measured(dt, span: c.through - c.base);
      stats.add(dt);
      t = busyUntil;
      if (Platform.environment['WORDS'] == 'true') {
        stderr.writeln(
          '${c.base} ${c.end} ${words.map((w) => "${w.at}${w.text}").join(" ")}',
        );
      }
      if (Platform.environment.containsKey('TRACE')) {
        File(Platform.environment['TRACE']!).writeAsStringSync(
          '${jsonEncode([
            paths.basename(path),
            s.plan.toJson(),
            c.start,
            c.end,
            c.through,
            c.base,
            c.finalPart,
            t,
            [
              for (final w in words) [w.at, w.text],
            ],
          ])}\n',
          mode: FileMode.append,
        );
      }
      writer.accept(c, words);
    }
    s.seal();
    stats.sort();
    stdout.writeln(
      jsonEncode({
        'source': path,
        'enhanced': model.enhanced,
        'length': s.length,
        'init': init,
        'decode_ms': clock.elapsedMilliseconds - init,
        'p95': stats.isEmpty ? 0 : stats[(stats.length * .95).floor()],
        'merged': merged,
        'alerts': alerts,
        'clips': s.clips.map((a) => [a.label, a.start, a.end]).toList(),
        'text': s.transcript(),
      }),
    );
    await model.close();
  }
}
