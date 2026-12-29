import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'core/domain.dart';
import 'core/demo_report.dart';
import 'core/recognizer.dart';
import 'core/session.dart';
import 'core/revision.dart';
import 'core/store.dart';
import 'core/streaming.dart';
import 'device.dart';

String explain(Object e) {
  if (e is PlatformException) return e.message ?? e.code;
  if (e is FileSystemException) {
    return '本机文件读写失败，请检查空间和权限。${e.osError?.message ?? ''}';
  }
  if (e is StateError) return e.message;
  return e.toString();
}

class Studio extends ChangeNotifier {
  final Shelf shelf;
  final Device device;
  final Alerts alerts;
  late final Preferences prefs;
  late final List<Meeting> library;
  bool system = false,
      notifications = false,
      paused = false,
      changing = false,
      stopping = false;
  bool cancelling = false, converting = false, quiet = false, exporting = false;
  double? revisionProgress;
  String stage = '', warning = '', message = '';
  Meeting? opened;
  Session? active;
  Input? input;
  AudioPlayer? _speaker;
  PlaybackSource? source;
  File? _temporary;
  Timer? _guard;
  int _lastSound = 0;
  final List<Clip> cards = [];
  int? searchAnchor;
  Clip? requested;
  int jump = 0;
  int get total => source?.length ?? 0;
  bool get preparing => stage.isNotEmpty;
  bool get running => active != null;
  bool get backgroundOK => !running || input?.live != true || notifications;
  bool get busy => running || preparing || stopping;
  Studio(this.shelf, {Device? hardware, Alerts? notificationCenter})
    : device = hardware ?? Device(),
      alerts = notificationCenter ?? Alerts() {
    prefs = shelf.settings();
    library = shelf.history(keepDays: prefs.keepDays);
    warning = shelf.warnings.join('\n');
  }
  static Future<Studio> boot() async {
    final dir = await getApplicationSupportDirectory();
    final shelf = Shelf(Directory(p.join(dir.path, 'Jingshi')));
    final s = Studio(shelf);
    try {
      s.system = await s.device.hasSystem();
    } catch (_) {}
    try {
      final pending = await s.alerts.init(s.onNotification);
      if (pending != null) s.onNotification(pending);
    } catch (_) {
      s.warning = '系统通知初始化失败，应用内仍可查看提醒。';
    }
    await s._cleanup();
    return s;
  }

  Future<void> _cleanup() async {
    try {
      final cache = await getTemporaryDirectory();
      final archive = Directory(p.join(cache.path, 'jingshi-export'));
      if (await archive.exists()) await archive.delete(recursive: true);
      await for (final file in cache.list(followLinks: false)) {
        if (file is File &&
            RegExp(
              r'^media-[0-9A-Fa-f-]+\.pcm$',
            ).hasMatch(p.basename(file.path))) {
          await file.delete();
        }
      }
    } catch (_) {}
  }

  void onNotification(String key) {
    final parts = key.split('/');
    if (parts.length != 2) return;
    final m = opened?.id == parts[0]
        ? opened
        : library.where((e) => e.id == parts[0]).firstOrNull;
    if (m == null || exporting || preparing || busy && m != opened) return;
    final clip = m.clips.where((c) => c.id.toString() == parts[1]).firstOrNull;
    if (clip == null) return;
    if (m != opened) review(m);
    if (opened == m) contextFor(clip);
  }

  void review(Meeting m, {int? at}) {
    if (busy) return;
    try {
      shelf.hydrate(m);
    } catch (e) {
      inform('读取转写失败 · ${explain(e)}');
      return;
    }
    opened = m;
    searchAnchor = at;
    requested = null;
    cards.clear();
    notifyListeners();
  }

  void leave() {
    if (busy || exporting) return;
    final prior = opened;
    if (prior != null &&
        prior.ended &&
        prior.issue.isEmpty &&
        shelf.lines(prior).existsSync()) {
      prior.lines.clear();
    }
    opened = null;
    searchAnchor = null;
    cards.clear();
    requested = null;
    notifyListeners();
  }

  void contextFor(Clip clip) {
    requested = clip;
    jump++;
    notifyListeners();
  }

  void dismiss(Clip clip) {
    cards.remove(clip);
    final m = opened;
    if (m != null) unawaited(alerts.dismiss(m, clip).catchError((_) {}));
    notifyListeners();
  }

  void _alert(Clip clip) {
    if (input == Input.fastFile) return;
    opened?.demo?.record(clip.label, clip.code, source?.elapsed ?? 0);
    cards.remove(clip);
    cards.insert(0, clip);
    if (notifications) {
      unawaited(
        alerts.show(opened!, clip, hidden: prefs.privateAlerts).catchError((_) {
          notifications = false;
          notifyListeners();
        }),
      );
    }
    notifyListeners();
  }

  void inform(String text) {
    message = text;
    notifyListeners();
  }

  void persist() {
    try {
      shelf.savePreferences(prefs);
    } catch (e) {
      message = explain(e);
    }
    notifyListeners();
  }

  void erase(Meeting m) {
    if (m == opened) return;
    try {
      shelf.remove(m);
      library.remove(m);
      for (final c in m.clips.where((c) => !c.quiet)) {
        unawaited(alerts.dismiss(m, c).catchError((_) {}));
      }
    } catch (e) {
      message = explain(e);
    }
    notifyListeners();
  }

  Future<void> cancel() async {
    if (!preparing) return;
    cancelling = true;
    stage = '正在取消';
    notifyListeners();
    if (converting) {
      try {
        await device.cancelConvert();
      } catch (_) {}
    }
  }

  void _stage(String value) {
    if (cancelling) throw StateError('已取消');
    stage = value;
    notifyListeners();
  }

  static Plan demoPlan() => Plan(
    title: '双语课堂演示',
    names: '张昊，Hao',
    selected: labels.toSet(),
    terms: '学习通，语音识别，解码',
    study: true,
  );
  Future<void> begin(
    Plan chosen,
    Input kind, {
    String? media,
    WindowSettings schedule = const WindowSettings(),
  }) async {
    if (busy || opened != null) return;
    input = kind;
    changing = stopping = paused = cancelling = quiet = notifications = false;
    _lastSound = 0;
    final plan = kind == Input.demo ? demoPlan() : chosen;
    cards.clear();
    requested = null;
    searchAnchor = null;
    _stage('正在检查本地空间');
    Journal? journal;
    Decoder? model;
    var captureStarted = false;
    String? interruptedBeforeReady;
    try {
      final room = await device.space();
      if (room != null && room < 48 * 1024 * 1024) {
        throw StateError('可用空间不足 48 MB，请先清理存储空间。');
      }
      if (kind.live) {
        _stage('正在检查录音权限');
        if (!await device.permit(kind)) {
          throw StateError('需要录音权限。请在系统设置中允许精拾使用麦克风。');
        }
        _stage('正在准备重要提醒');
        try {
          notifications = await alerts.enable();
        } catch (_) {}
      }
      _stage('正在准备离线识别模型');
      final modelDir = await device.modelPath();
      if (kind.file) {
        if (media == null) throw StateError('未选择音视频文件');
        _stage('正在读取音轨');
        converting = true;
        try {
          _temporary = await device.convert(media);
        } finally {
          converting = false;
        }
        final bytes = await _temporary!.length();
        if (bytes < bytesPerMs * 200) throw StateError('没有找到可识别的音频，请选择较长的文件。');
        if (bytes >= 0xfffffff0 - wavOffset) throw StateError('文件过长，请拆分后再导入。');
        final free = await device.space();
        if (free != null && free < bytes + 48 * 1024 * 1024) {
          final needed = (bytes + 48 * 1024 * 1024 - free + 1048575) ~/ 1048576;
          throw StateError('导入后还需腾出约 $needed MB 存储空间。');
        }
        source = PlaybackSource(_temporary!, realtime: kind == Input.simulate);
        if (kind == Input.simulate) await _listenTo(media);
      } else if (kind == Input.demo) {
        _temporary = await device.example();
        source = PlaybackSource(_temporary!, offset: wavOffset, realtime: true);
        await _listenTo(_temporary!.path);
      }
      _stage('正在启动本地转写');
      journal = shelf.begin(plan, kind.title);
      final meeting = journal.meeting;
      model = Decoder();
      await model.start(
        modelDir,
        plan.language,
        shelf.audio(meeting).path,
        hints: plan.decodingHints,
        labels: plan.selected.toList(),
        appleApi: await device.ortBase(),
        threads: schedule.threads,
      );
      if (kind == Input.demo) {
        meeting.demo = DemoReport(Platform.operatingSystem, model.enhanced);
      }
      _stage(kind == Input.system ? '请确认系统声音授权' : '正在启动');
      void interrupted(String reason) {
        if (active != null) {
          unawaited(end(reason));
        } else {
          interruptedBeforeReady = reason.isEmpty ? '录音已结束' : reason;
        }
      }

      final session = Session(
        journal,
        model,
        _changed,
        _alert,
        interrupted,
        quick: kind == Input.fastFile,
        schedule: schedule,
      );
      if (kind.live) {
        await device.start(
          kind,
          (Uint8List data) {
            if (!paused && !stopping) session.feed(data);
          },
          interrupted,
          () {
            paused = true;
            session.flush();
            inform('音频被系统暂停，返回后可手动继续。');
          },
        );
        captureStarted = true;
      }
      if (cancelling) throw StateError('已取消');
      await device.activeWindow(true);
      if (cancelling) throw StateError('已取消');
      if (interruptedBeforeReady != null) {
        throw StateError(interruptedBeforeReady!);
      }
      opened = meeting;
      active = session;
      if (kind != Input.demo) {
        prefs.remember(plan);
        persist();
      }
      stage = '';
      _guard = Timer.periodic(const Duration(seconds: 20), (_) async {
        final space = await device.space();
        if (active == session && space != null && space < 24 * 1024 * 1024) {
          await end('存储空间即将用尽，已提前停止。');
        }
      });
      notifyListeners();
      if (source != null) unawaited(_play(session));
    } catch (e) {
      final wasCancelled = cancelling;
      try {
        if (captureStarted || kind.live) await device.stop();
      } catch (_) {}
      try {
        await model?.close();
      } catch (_) {}
      if (journal != null) {
        try {
          journal.finish(explain(e));
          if (journal.bytes == 0) {
            shelf.remove(journal.meeting);
          } else {
            library.insert(0, journal.meeting);
          }
        } catch (_) {}
      }
      await _clearMedia();
      stage = '';
      if (!wasCancelled) message = explain(e);
      notifyListeners();
    }
  }

  Future<void> _listenTo(String original) async {
    try {
      final player = _speaker = AudioPlayer();
      await player.setFilePath(original);
    } catch (_) {
      await _speaker?.dispose();
      _speaker = null;
    }
  }

  Future<void> _play(Session session) async {
    try {
      if (_speaker != null) unawaited(_speaker!.play().catchError((_) {}));
      await source!.run(session);
      if (active == session && !stopping) await end();
    } catch (e) {
      if (active == session && !stopping) await end(explain(e));
    }
  }

  void _changed() {
    final s = active;
    if (s == null) return;
    if (s.levels.last > .095) _lastSound = s.meeting.length;
    quiet = s.meeting.length - _lastSound >= 11000;
    notifyListeners();
  }

  Future<void> _clearMedia() async {
    try {
      await device.activeWindow(false);
    } catch (_) {}
    source?.stop();
    source = null;
    try {
      await _speaker?.dispose();
    } catch (_) {}
    _speaker = null;
    if (_temporary != null) {
      try {
        await _temporary!.delete();
      } catch (_) {}
      _temporary = null;
    }
  }

  Future<void> toggle() async {
    final s = active;
    if (s == null || stopping || changing) return;
    changing = true;
    notifyListeners();
    final value = !paused;
    try {
      if (source != null) {
        if (value) {
          source!.pause();
          await _speaker?.pause();
        } else {
          source!.resume();
          if (_speaker != null) unawaited(_speaker!.play().catchError((_) {}));
        }
      } else {
        await device.setPaused(value);
      }
      paused = value;
      if (paused) s.flush();
    } catch (e) {
      message = explain(e);
    } finally {
      changing = false;
      notifyListeners();
    }
  }

  Future<void> end([String issue = '']) async {
    final s = active;
    if (s == null || stopping) return;
    stopping = true;
    notifyListeners();
    _guard?.cancel();
    source?.stop();
    try {
      if (input?.live == true) await device.stop();
    } catch (e) {
      issue = explain(e);
    }
    try {
      await _speaker?.pause();
    } catch (_) {}
    try {
      await s.finish(issue);
    } catch (e) {
      s.meeting.seal();
      s.meeting.issue = '保存时遇到问题，建议立即导出检查。${explain(e)}';
    } finally {
      await _clearMedia();
      library.insert(0, s.meeting);
      active = null;
      stopping = changing = paused = quiet = false;
      notifyListeners();
    }
  }

  void mark([int? at]) {
    if (active != null) {
      active!.mark();
    } else if (opened != null) {
      final m = opened!;
      m.mark(min(at ?? m.length, m.length));
      try {
        shelf.save(m);
      } catch (e) {
        message = explain(e);
      }
    }
    notifyListeners();
  }

  Future<void> refine() async {
    final m = opened;
    if (m == null || !m.ended || busy || exporting || m.demo != null) return;
    final cached = shelf.lines(m, refined: !m.refined);
    if (cached.existsSync()) {
      try {
        shelf.switchVersion(m);
        message = m.refined ? '正在查看精校稿' : '正在查看实时初稿';
      } catch (e) {
        message = '无法切换转写 · ${explain(e)}';
      }
      notifyListeners();
      return;
    }
    if (m.refined) {
      inform('初稿文件已缺失，保留当前精校稿。');
      return;
    }
    cancelling = false;
    revisionProgress = 0;
    _stage('正在准备离线精校');
    final model = Decoder();
    try {
      final audio = shelf.audio(m);
      await device.activeWindow(true);
      final dir = await device.modelPath();
      if (cancelling) return;
      await model.start(
        dir,
        m.plan.language,
        audio.path,
        hints: m.plan.decodingHints,
        labels: m.plan.selected.toList(),
        appleApi: await device.ortBase(),
      );
      if (cancelling) return;
      _stage('正在精校转写');
      final result = await reviewRecording(
        original: m,
        audio: audio,
        decode: model.decode,
        cancelled: () => cancelling,
        progress: (fraction) {
          if ((fraction - revisionProgress!).abs() >= .006 || fraction == 1) {
            revisionProgress = fraction;
            notifyListeners();
          }
        },
      );
      if (cancelling) return;
      shelf.switchVersion(m, newVersion: result);
      message = '精校稿已保存，原始提醒和初稿均保留。';
    } catch (e) {
      if (!cancelling) message = '精校未完成，保留原稿。${explain(e)}';
    } finally {
      await model.close();
      try {
        await device.activeWindow(false);
      } catch (_) {}
      stage = '';
      if (cancelling) message = '已取消精校，保留原稿。';
      revisionProgress = null;
      cancelling = false;
      notifyListeners();
    }
  }

  void summarize({Clip? clip}) {
    if (opened == null || busy || exporting) return;
    final m = opened!;
    if (clip != null && !m.clips.contains(clip)) return;
    if (clip != null) {
      clip.note = m.extract(clip: clip);
      message =
          '${clip.heading} · 小结已生成\n${String.fromCharCodes(clip.note.runes.take(66))}';
    } else {
      m.digest = m.extract();
      for (final marker in m.clips) {
        marker.note = m.extract(clip: marker);
      }
      message = '已生成课堂总结和 ${m.clips.length} 个片段的小结';
    }
    try {
      shelf.save(m);
    } catch (e) {
      message = explain(e);
    }
    notifyListeners();
  }

  Future<File> bundle(Meeting meeting, ExportAudio scope) async {
    exporting = true;
    notifyListeners();
    try {
      final cache = await getTemporaryDirectory();
      return await shelf.export(
        meeting,
        Directory(p.join(cache.path, 'jingshi-export')),
        scope: scope,
      );
    } finally {
      exporting = false;
      notifyListeners();
    }
  }
}
