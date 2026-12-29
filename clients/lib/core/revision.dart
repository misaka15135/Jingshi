import 'dart:collection';
import 'dart:io';
import 'dart:math';

import 'domain.dart';
import 'rules.dart';
import 'store.dart';
import 'streaming.dart';

/// A user-initiated, offline second pass. Reading and decoding use independent
/// handles to the original WAV, so this requires no second recording and
/// cannot disturb the live recognizer or send another notification.
Future<List<Line>> reviewRecording({
  required Meeting original,
  required File audio,
  required Future<List<Word>> Function(Cut) decode,
  required bool Function() cancelled,
  required void Function(double) progress,
}) async {
  if (!original.ended) throw StateError('请先结束录音');
  if (!isJournalAudio(audio)) throw StateError('原声缺失或格式已改变，无法精校');
  final total = (await audio.length()) - wavOffset;
  if (total < bytesPerMs * 200) throw StateError('没有足够的录音可以精校');
  final fresh = Meeting(
    original.id,
    original.created,
    original.plan,
    original.source,
  )..length = total ~/ bytesPerMs;
  final observer = Observer(fresh);
  final write = Committer(observer.ready, (line) {
    observer.accept(line);
  }, original.plan.hints);
  final queue = Queue<Cut>();
  final slicer = Slicer(queue.add, hop: 8600, margin: 750, window: 12000);
  final input = await audio.open();
  int consumed = 0;
  try {
    await input.setPosition(wavOffset);
    while (!cancelled()) {
      if (queue.isEmpty) {
        if (consumed >= total) break;
        final block = await input.read(min(bytesPerMs * 900, total - consumed));
        if (block.isEmpty) throw StateError('录音不完整，请核对原声');
        consumed += block.length;
        slicer.feed(block);
        if (consumed == total) slicer.flush();
      }
      while (queue.isNotEmpty && !cancelled()) {
        final cut = queue.removeFirst();
        final words = await decodeImport(cut, decode, observer.ready);
        if (cancelled()) return const [];
        write.accept(cut, words);
        progress(min(1.0, cut.end / max(1, fresh.length)));
      }
    }
  } finally {
    await input.close();
  }
  if (cancelled()) return const [];
  if (fresh.lines.isEmpty) throw StateError('没有检测到清晰语音，已保留原稿。');
  return fresh.lines;
}
