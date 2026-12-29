import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as onnx;
import 'streaming.dart';
import 'acoustic.dart';

/// A single native recognizer on its own isolate. Send offsets into the
/// in-progress recording instead of duplicating voice data across isolates.
class Decoder {
  final ReceivePort _out = ReceivePort();
  final _loaded = Completer<void>();
  final _done = Completer<void>();
  Isolate? _isolate;
  SendPort? _in;
  Completer<List<Word>>? _active;
  bool _closing = false;
  bool enhanced = false;
  Future<void> start(
    String dir,
    String language,
    String recording, {
    List<String> hints = const [],
    List<String> labels = const [],
    int? appleApi,
    int? threads,
  }) async {
    _out.listen((m) {
      if (m is (SendPort, bool)) {
        _in = m.$1;
        enhanced = m.$2;
        if (!_loaded.isCompleted) _loaded.complete();
      } else if (m is List<Word>) {
        _active?.complete(m);
        _active = null;
      } else {
        final problem = StateError(m is String ? m : '离线识别进程已退出');
        if (!_loaded.isCompleted) _loaded.completeError(problem);
        if (_active != null) _active!.completeError(problem);
        _active = null;
        if (!_done.isCompleted) _done.complete();
        _in = null;
        _out.close();
      }
    });
    _isolate = await Isolate.spawn(
      _worker,
      (
        _out.sendPort,
        dir,
        language,
        recording,
        hints,
        labels,
        appleApi,
        threads,
      ),
      onExit: _out.sendPort,
      onError: _out.sendPort,
      debugName: 'Jingshi speech',
    );
    await _loaded.future.timeout(const Duration(seconds: 80));
  }

  Future<List<Word>> decode(Cut cut) {
    if (_in == null || _active != null || _closing) {
      throw StateError('离线识别暂不可用');
    }
    final c = _active = Completer<List<Word>>();
    _in!.send(cut);
    return c.future.timeout(const Duration(seconds: 45));
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    _in?.send(null);
    if (_in != null) {
      await _done.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    }
    _isolate?.kill();
    _out.close();
  }

  static Future<void> _worker(
    (SendPort, String, String, String, List<String>, List<String>, int?, int?)
    args,
  ) async {
    final (
      send,
      dir,
      language,
      recording,
      hints,
      labels,
      appleApi,
      requestedThreads,
    ) = args;
    final input = ReceivePort();
    onnx.OfflineRecognizer? model;
    RandomAccessFile? file;
    Acoustic? acoustic;
    try {
      final threads =
          requestedThreads?.clamp(1, 4) ??
          min(3, max(1, Platform.numberOfProcessors - 1));
      if ((labels.isNotEmpty || hints.isNotEmpty) &&
          File(p.join(dir, 'features.f32')).existsSync()) {
        try {
          final runtime = Platform.isWindows
              ? p.join(onnx.resolveSherpaOnnxPathSync()!, 'onnxruntime.dll')
              : null;
          acoustic = Acoustic(
            dir,
            language,
            threads,
            hints,
            labels,
            windowsRuntime: runtime,
            appleApi: appleApi,
          );
        } catch (_) {
          // Builds that hide the ORT C entry point retain the native model.
        }
      }
      if (acoustic == null) {
        onnx.initBindings();
        final config = onnx.OfflineRecognizerConfig(
          model: onnx.OfflineModelConfig(
            senseVoice: onnx.OfflineSenseVoiceModelConfig(
              model: p.join(dir, 'model.int8.onnx'),
              language: language,
              useInverseTextNormalization: true,
            ),
            tokens: p.join(dir, 'tokens.txt'),
            numThreads: threads,
            debug: false,
          ),
        );
        model = onnx.OfflineRecognizer(config);
      }
      file = File(recording).openSync();
      send.send((input.sendPort, acoustic != null));
      await for (final message in input) {
        if (message == null) break;
        final cut = message as Cut;
        file.setPositionSync(44 + cut.base * bytesPerMs);
        final size = (cut.through - cut.base) * bytesPerMs;
        final data = file.readSync(size);
        if (data.length != size) throw StateError('录音文件未完整写入，已保留现有数据');
        final pcm = Int16List.view(data.buffer, data.offsetInBytes, size ~/ 2);
        final buf = acoustic == null
            ? Float32List(max(pcm.length, 4000))
            : null;
        int peak = 0;
        for (int i = 0; i < pcm.length; i++) {
          peak = max(peak, pcm[i].abs());
          if (buf != null) buf[i] = pcm[i] / 32768.0;
        }
        final words = <Word>[];
        if (peak >= 80 && acoustic != null) {
          words.addAll(acoustic.decode(pcm, cut.base));
        } else if (peak >= 80 && model != null && buf != null) {
          final stream = model.createStream();
          try {
            stream.acceptWaveform(samples: buf, sampleRate: sampleRate);
            model.decode(stream);
            final res = model.getResult(stream);
            for (
              int i = 0;
              i < min(res.tokens.length, res.timestamps.length);
              i++
            ) {
              final token = res.tokens[i];
              if (token.isEmpty || token.startsWith('<|') || token == '<unk>') {
                continue;
              }
              words.add(
                Word(cut.base + (res.timestamps[i] * 1000).round(), token),
              );
            }
            if (words.isEmpty && res.text.trim().isNotEmpty) {
              throw StateError('当前模型没有返回词时间戳，请检查模型版本');
            }
          } finally {
            stream.free();
          }
        }
        send.send(words);
      }
    } catch (e) {
      send.send(e.toString());
    } finally {
      file?.closeSync();
      model?.free();
      acoustic?.dispose();
      input.close();
    }
  }
}
