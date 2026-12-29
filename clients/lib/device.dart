import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'core/domain.dart';

enum Input { microphone, system, fastFile, simulate, demo }

extension SourceInfo on Input {
  String get title => switch (this) {
    Input.microphone => '麦克风',
    Input.system => '系统声音',
    Input.fastFile => '快速整理',
    Input.simulate => '模拟参会',
    Input.demo => '课堂演示',
  };
  bool get live => this == Input.microphone || this == Input.system;
  bool get file => this == Input.fastFile || this == Input.simulate;
}

class Device {
  static const channel = MethodChannel('app.jingshi/device');
  static const events = EventChannel('app.jingshi/pcm');
  StreamSubscription<dynamic>? _audio;
  StreamSubscription<RecordState>? _status;
  AudioRecorder? _recorder;
  bool _native = false, _changing = false;
  Future<void> activeWindow(bool active) async {
    if (Platform.isMacOS) await channel.invokeMethod('working', active);
  }

  Future<bool> hasSystem() async {
    if (!Platform.isAndroid && !Platform.isMacOS) return false;
    return (await channel.invokeMethod<bool>('features')) == true;
  }

  Future<int?> space() async {
    try {
      return await channel.invokeMethod<int>('available');
    } catch (_) {
      return null;
    }
  }

  Future<int?> ortBase() async {
    if (!Platform.isIOS) return null;
    try {
      return await channel.invokeMethod<int>('ortBase');
    } catch (_) {
      return null;
    }
  }

  Future<String> modelPath() async {
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      final path = await channel.invokeMethod<String>('modelDirectory');
      if (path != null &&
          File(p.join(path, 'model.int8.onnx')).lengthSync() == 239233841 &&
          File(p.join(path, 'tokens.txt')).lengthSync() == 315894) {
        return path;
      }
      throw StateError('缺少完整的本地识别模型，请重新安装应用');
    }
    return p.absolute('assets/asr');
  }

  Future<File> example() async {
    final path = p.join(
      (await getTemporaryDirectory()).path,
      'classroom-demo.wav',
    );
    final bytes = await rootBundle.load('assets/sample/demo.wav');
    return File(path).writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      flush: true,
    );
  }

  Future<File> convert(String path) async {
    final converted = await channel.invokeMethod<String>('convert', {
      'source': path,
    });
    if (converted == null) throw StateError('无法打开此音轨');
    return File(converted);
  }

  Future<void> cancelConvert() => channel.invokeMethod('cancelConvert');
  Future<bool> permit(Input source) async {
    if (source == Input.system && !Platform.isAndroid) return true;
    _recorder ??= AudioRecorder();
    return _recorder!.hasPermission();
  }

  Future<void> start(
    Input source,
    void Function(Uint8List) feed,
    void Function(String) interrupted,
    void Function() paused,
  ) async {
    _native = Platform.isAndroid || source == Input.system;
    _changing = false;
    void failed(Object e) {
      if (!_changing) interrupted('音频源中断 · $e');
    }

    if (_native) {
      _audio = events.receiveBroadcastStream().listen((message) {
        if (message is Uint8List) {
          feed(message);
        } else if (message is String && !_changing) {
          interrupted(message == 'stop' ? '' : message);
        }
      }, onError: failed);
      await channel.invokeMethod('start', {'system': source == Input.system});
    } else {
      final r = _recorder!;
      _status = r.onStateChanged().listen((state) {
        if (_changing) return;
        if (state == RecordState.pause) paused();
      }, onError: failed);
      final stream = await r.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          streamBufferSize: 3200,
          iosConfig: IosRecordConfig(
            allowHapticsAndSystemSoundsDuringRecording: true,
            categoryOptions: [
              IosAudioCategoryOption.mixWithOthers,
              IosAudioCategoryOption.defaultToSpeaker,
              IosAudioCategoryOption.allowBluetooth,
            ],
          ),
        ),
      );
      _audio = stream.listen(
        feed,
        onError: failed,
        onDone: () {
          if (!_changing) interrupted('设备结束了麦克风录音，已保存现有内容。');
        },
      );
    }
  }

  Future<void> setPaused(bool value) async {
    _changing = true;
    try {
      if (_native) {
        await channel.invokeMethod(value ? 'pause' : 'resume');
      } else if (value) {
        await _recorder!.pause();
      } else {
        await _recorder!.resume();
      }
    } finally {
      _changing = false;
    }
  }

  Future<void> stop() async {
    _changing = true;
    try {
      if (_native) {
        await channel.invokeMethod('stop');
      } else if (_audio != null) {
        await _recorder?.stop();
      }
    } finally {
      await _audio?.cancel();
      _audio = null;
      await _status?.cancel();
      _status = null;
      await _recorder?.dispose();
      _recorder = null;
      _native = false;
    }
  }
}

class Alerts {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  Future<String?> init(void Function(String) open) async {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) {
      return null;
    }
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    _ready =
        await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('ic_status'),
            iOS: darwin,
            macOS: darwin,
          ),
          onDidReceiveNotificationResponse: (r) {
            if (r.payload != null) open(r.payload!);
          },
        ) ??
        false;
    final details = await _plugin.getNotificationAppLaunchDetails();
    return details?.didNotificationLaunchApp == true
        ? details?.notificationResponse?.payload
        : null;
  }

  Future<bool> enable() async {
    if (!_ready) return false;
    if (Platform.isAndroid) {
      final a = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await a?.requestNotificationsPermission();
      return await a?.areNotificationsEnabled() ?? false;
    }
    if (Platform.isIOS) {
      return await _plugin
              .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin
              >()
              ?.requestPermissions(alert: true, sound: true, badge: false) ??
          false;
    }
    return await _plugin
            .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, sound: true, badge: false) ??
        false;
  }

  int _id(Meeting m, Clip c) =>
      (int.parse(m.id) % 100000 * 10000 + c.id) % 2000000000 + 50000;
  Future<void> show(Meeting m, Clip c, {required bool hidden}) async {
    if (!_ready) return;
    const apple = DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
      presentBanner: true,
    );
    await _plugin.show(
      id: _id(m, c),
      title: '精拾 · ${c.heading}',
      body: hidden ? '轻触查看上下文' : c.quote,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'jingshi_urgent',
          '课堂提醒',
          channelDescription: '签到、点名与自定义提醒',
          icon: 'ic_status',
          importance: Importance.max,
          priority: Priority.high,
          visibility: NotificationVisibility.private,
          enableVibration: true,
          category: AndroidNotificationCategory.reminder,
        ),
        iOS: apple,
        macOS: apple,
      ),
      payload: '${m.id}/${c.id}',
    );
  }

  Future<void> dismiss(Meeting m, Clip c) async {
    if (_ready) await _plugin.cancel(id: _id(m, c));
  }
}
