import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'vendor/ort.dart';

typedef R = Pointer<OrtStatus>;
typedef Env = Pointer<OrtEnv>;
typedef Opt = Pointer<OrtSessionOptions>;
typedef Info = Pointer<OrtMemoryInfo>;
typedef Ses = Pointer<OrtSession>;
typedef Val = Pointer<OrtValue>;
typedef Shape = Pointer<OrtTensorTypeAndShapeInfo>;
typedef CString = Pointer<Char>;

/// Public ORT C API. Apple packages also bundle Microsoft’s native runtime
/// since their sherpa-onnx binaries only expose the speech API.
/// All native state remains inside one worker. No process-global callbacks.
class SenseRuntime {
  final DynamicLibrary library;
  late final OrtApi _api;
  Env _env = nullptr;
  Ses _session = nullptr;
  Info _cpu = nullptr;
  final int language;
  SenseRuntime(
    String modelPath,
    String lang, {
    int threads = 3,
    String? windowsRuntime,
    int? appleApi,
  }) : language = const {'zh': 3, 'en': 4}[lang] ?? 0,
       library = Platform.isAndroid
           ? DynamicLibrary.open('libonnxruntime.so')
           : Platform.isWindows
           ? DynamicLibrary.open(windowsRuntime ?? 'onnxruntime.dll')
           : Platform.isMacOS
           ? DynamicLibrary.open(
               '${File(Platform.resolvedExecutable).parent.parent.path}/Frameworks/libonnxruntime.1.23.2.dylib',
             )
           : DynamicLibrary.process() {
    final linked = Platform.isIOS && appleApi != null && appleApi > 0;
    if (!linked && !library.providesSymbol('OrtGetApiBase')) {
      throw UnsupportedError('当前平台使用标准转写');
    }
    final base = linked
        ? Pointer<OrtApiBase>.fromAddress(appleApi)
        : OnnxRuntimeBindings(library).OrtGetApiBase();
    final api = base.ref.GetApi.asFunction<Pointer<OrtApi> Function(int)>()(
      ORT_API_VERSION,
    );
    if (api == nullptr) throw UnsupportedError('设备推理库版本不匹配');
    _api = api.ref;
    try {
      using((arena) {
        CString str(String value) =>
            value.toNativeUtf8(allocator: arena).cast<Char>();
        final env = arena<Env>();
        _check(
          _api.CreateEnv.asFunction<R Function(int, CString, Pointer<Env>)>()(
            3,
            str('Jingshi'),
            env,
          ),
        );
        _env = env.value;
        final opt = arena<Opt>();
        _check(
          _api.CreateSessionOptions.asFunction<R Function(Pointer<Opt>)>()(opt),
        );
        try {
          _check(
            _api.SetIntraOpNumThreads.asFunction<R Function(Opt, int)>()(
              opt.value,
              threads,
            ),
          );
          // Do not keep CPU worker threads spinning between microphone packets.
          _check(
            _api.AddSessionConfigEntry.asFunction<
              R Function(Opt, CString, CString)
            >()(opt.value, str('session.intra_op.allow_spinning'), str('0')),
          );
          final session = arena<Ses>();
          final path = Platform.isWindows
              ? modelPath.toNativeUtf16(allocator: arena).cast<Char>()
              : str(modelPath);
          _check(
            _api.CreateSession.asFunction<
              R Function(Env, CString, Opt, Pointer<Ses>)
            >()(_env, path, opt.value, session),
          );
          _session = session.value;
        } finally {
          _api.ReleaseSessionOptions.asFunction<void Function(Opt)>()(
            opt.value,
          );
        }
        final cpu = arena<Info>();
        _check(
          _api.CreateCpuMemoryInfo.asFunction<
            R Function(int, int, Pointer<Info>)
          >()(1, 0, cpu),
        );
        _cpu = cpu.value;
      });
    } catch (_) {
      dispose();
      rethrow;
    }
  }
  void dispose() {
    if (_cpu != nullptr) {
      _api.ReleaseMemoryInfo.asFunction<void Function(Info)>()(_cpu);
    }
    if (_session != nullptr) {
      _api.ReleaseSession.asFunction<void Function(Ses)>()(_session);
    }
    if (_env != nullptr) _api.ReleaseEnv.asFunction<void Function(Env)>()(_env);
    _cpu = nullptr;
    _session = nullptr;
    _env = nullptr;
  }

  void _check(R code) {
    if (code == nullptr) return;
    final message = _api.GetErrorMessage.asFunction<CString Function(R)>()(
      code,
    ).cast<Utf8>().toDartString();
    _api.ReleaseStatus.asFunction<void Function(R)>()(code);
    throw StateError(message);
  }

  // Consume the native logits in-place. No view is retained after releasing
  // the output tensor. SenseVoice reserves four rows before time zero.
  T run<T>(Float32List x, T Function(Float32List logits) read) {
    if (x.isEmpty || x.length % 560 != 0) throw ArgumentError('语音特征维度无效');
    return using((arena) {
      final frames = x.length ~/ 560;
      final names = arena<CString>(5);
      for (final (i, n) in [
        'x',
        'x_length',
        'language',
        'text_norm',
        'logits',
      ].indexed) {
        names[i] = n.toNativeUtf8(allocator: arena).cast();
      }
      final vals = arena<Val>(5);
      for (int i = 0; i < 5; i++) {
        vals[i] = nullptr;
      }
      try {
        void input(
          int index,
          Pointer<Void> data,
          int bytes,
          List<int> shape,
          int type,
        ) {
          final dims = arena<Int64>(shape.length);
          dims.asTypedList(shape.length).setAll(0, shape);
          _check(
            _api.CreateTensorWithDataAsOrtValue.asFunction<
              R Function(
                Info,
                Pointer<Void>,
                int,
                Pointer<Int64>,
                int,
                int,
                Pointer<Val>,
              )
            >()(_cpu, data, bytes, dims, shape.length, type, vals + index),
          );
        }

        final audio = arena<Float>(x.length);
        audio.asTypedList(x.length).setAll(0, x);
        input(0, audio.cast(), x.lengthInBytes, [1, frames, 560], 1);
        for (final (index, value) in [frames, language, 14].indexed) {
          final param = arena<Int32>()..value = value;
          input(index + 1, param.cast(), 4, [1], 6);
        }
        _check(
          _api.Run.asFunction<
            R Function(
              Ses,
              Pointer<OrtRunOptions>,
              Pointer<CString>,
              Pointer<Val>,
              int,
              Pointer<CString>,
              int,
              Pointer<Val>,
            )
          >()(_session, nullptr, names, vals, 4, names + 4, 1, vals + 4),
        );
        final shape = arena<Shape>();
        _check(
          _api.GetTensorTypeAndShape.asFunction<
            R Function(Val, Pointer<Shape>)
          >()(vals[4], shape),
        );
        try {
          final total = arena<Size>();
          _check(
            _api.GetTensorShapeElementCount.asFunction<
              R Function(Shape, Pointer<Size>)
            >()(shape.value, total),
          );
          if (total.value != (frames + 4) * 25055) throw StateError('不兼容的模型输出');
          final ptr = arena<Pointer<Void>>();
          _check(
            _api.GetTensorMutableData.asFunction<
              R Function(Val, Pointer<Pointer<Void>>)
            >()(vals[4], ptr),
          );
          return read(
            (ptr.value.cast<Float>() + 4 * 25055).asTypedList(frames * 25055),
          );
        } finally {
          _api.ReleaseTensorTypeAndShapeInfo.asFunction<void Function(Shape)>()(
            shape.value,
          );
        }
      } finally {
        for (int i = 0; i < 5; i++) {
          if (vals[i] != nullptr) {
            _api.ReleaseValue.asFunction<void Function(Val)>()(vals[i]);
          }
        }
      }
    });
  }
}
