import 'dart:io';
import 'dart:typed_data';
import 'package:jingshi/core/features.dart';

void main(List<String> args) {
  final audio = File(args[0]).openSync()..setPositionSync(44 + 7000 * 32);
  final pcm = Int16List.view(audio.readSync(5000 * 32).buffer);
  audio.closeSync();
  final stats = Float32List.view(
    File('assets/asr/features.f32').readAsBytesSync().buffer,
  );
  final filter = FilterBank(stats);
  for (int i = 0; i < 3; i++) {
    final sw = Stopwatch()..start();
    final feat = filter.compute(pcm);
    stdout.writeln('${sw.elapsedMilliseconds} ms ${feat.length} features');
    if (i == 2 && args.length > 1) {
      File(args[1]).writeAsBytesSync(feat.buffer.asUint8List());
    }
  }
}
