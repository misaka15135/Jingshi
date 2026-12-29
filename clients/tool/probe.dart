import 'dart:io';
import 'dart:typed_data';
import 'package:sherpa_onnx/sherpa_onnx.dart' as onnx;
import 'package:jingshi/core/acoustic.dart';
import 'package:jingshi/core/domain.dart';

void main(List<String> args) {
  final file = File(args.first).openSync()..setPositionSync(44 + 7000 * 32);
  final samples = Int16List.sublistView(file.readSync(5 * 32000));
  file.closeSync();
  final watch = Stopwatch()..start();
  final net = Acoustic(
    'assets/asr',
    'zh',
    3,
    Plan(title: '语音识别').hints,
    labels,
    windowsRuntime: '${onnx.resolveSherpaOnnxPathSync()}/onnxruntime.dll',
  );
  stdout.writeln('loaded in ${watch.elapsedMilliseconds}ms');
  for (int i = 0; i < 3; i++) {
    watch.reset();
    final output = net.decode(samples, 7000);
    stdout.writeln(
      '${watch.elapsedMilliseconds}ms ${output.map((e) => e.text).join()}',
    );
  }
  net.dispose();
}
