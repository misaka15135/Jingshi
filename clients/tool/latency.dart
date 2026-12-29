// Private test runner built only as an Android application with the .bench
// application id suffix. It does not use the user's library or the microphone.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:jingshi/core/demo_report.dart';
import 'fixture_offset.dart';
import 'package:material_ui/material_ui.dart' hide Clip;
import 'package:path_provider/path_provider.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/core/streaming.dart';
import 'package:jingshi/core/recognizer.dart';
import 'package:jingshi/device.dart';
import 'package:jingshi/main.dart';
import 'package:jingshi/studio.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final location = await getExternalStorageDirectory();
  if (location == null ||
      !location.path.contains('app.jingshi.jingshi.bench')) {
    throw StateError('测试应用专用');
  }
  final sandbox = await (await getTemporaryDirectory()).createTemp(
    'benchmark-',
  );
  final s = Studio(Shelf(sandbox));
  runApp(JingshiApp(studio: s));
  final config = File('${location.path}/run.json');
  final report = File('${location.path}/metrics.jsonl');
  report.writeAsStringSync('');
  void log(Object values) => report.writeAsStringSync(
    '${jsonEncode(values)}\n',
    mode: FileMode.append,
    flush: true,
  );
  if (!config.existsSync()) {
    log({'ready': true});
    return;
  }
  try {
    final opts = jsonDecode(config.readAsStringSync());
    if (opts['input'] == 'offset') {
      final data = await rootBundle.load('assets/sample/demo.wav');
      final ref = data.buffer.asInt16List(
        data.offsetInBytes + 44,
        (data.lengthInBytes - 44) ~/ 2,
      );
      final f = File('${location.path}/demo-loopback-test.wav');
      final Uint8List wav = await f.readAsBytes();
      final measured = wav.buffer.asInt16List(
        wav.offsetInBytes + 44,
        (wav.length - 44) ~/ 2,
      );
      final cues = DemoReport(
        'android',
        true,
      ).results.map((e) => e.cue).toList();
      log({'locations': offsets(measured, ref, cues)});
      return;
    }
    if (opts['input'] == 'cost') {
      await costTrial(s, log, location);
      return;
    }
    if (opts['input'] == 'system') {
      await systemTrial(
        s,
        log,
        opts['duration'] ?? 58,
        opts['fixtureAudio'] == true
            ? File('${location.path}/demo-loopback-test.wav')
            : null,
      );
      return;
    }
    if (opts['input'] == 'demo') {
      await s.begin(Studio.demoPlan(), Input.demo);
      if (!s.running) throw StateError(s.message);
      while (s.running) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      log({
        'done': true,
        'report': s.opened!.demo?.toJson(),
        'issue': s.opened!.issue,
      });
      return;
    }
    final quick = opts['input'] == 'quick';
    final names = (opts['names'] as List).cast<String>();
    for (final List<dynamic> schedule
        in opts['schedules'] ??
            [
              [1100, 360, 6600],
            ]) {
      final profile = WindowSettings(
        hop: schedule[0],
        margin: schedule[1],
        window: schedule[2],
        minContext: schedule.length > 3 ? schedule[3] : 2600,
        threads: schedule.length > 4 ? schedule[4] : null,
      );
      for (final name in names) {
        final file = File('${location.path}/$name.wav');
        final plan = Plan(
          title: name == 'politics' ? '习近平新时代中国特色社会主义思想概论' : '语音识别',
          language: opts['language'] ?? 'zh',
          study: true,
          names: '张昊，Hao',
          selected: labels.toSet(),
        );
        final steps = <Object>[];
        final times = <Object>[];
        final watch = Stopwatch();
        int lastProcessed = -1;
        void sample() {
          final a = s.active;
          if (a == null) return;
          if (a.processed > lastProcessed) {
            steps.add([a.processed, watch.elapsedMilliseconds, a.pending]);
            lastProcessed = a.processed;
          }
          if (s.cards.isNotEmpty) {
            final c = s.cards.first;
            times.add([
              c.label,
              c.code,
              a.meeting.length,
              watch.elapsedMilliseconds,
            ]);
            s.cards.clear();
          }
        }

        s.addListener(sample);
        await s.begin(
          plan,
          quick ? Input.fastFile : Input.simulate,
          media: file.path,
          schedule: profile,
        );
        if (s.active == null) throw StateError('${s.message} ${file.path}');
        final enhanced = s.active!.model.enhanced;
        watch.start();
        while (s.running) {
          if (watch.elapsed.inSeconds > 140) throw TimeoutException(name);
          await Future<void>.delayed(const Duration(milliseconds: 140));
        }
        s.removeListener(sample);
        final m = s.opened!;
        log({
          'name': name,
          'schedule': schedule,
          'events': times,
          'steps': steps,
          'enhanced': enhanced,
          'elapsed': watch.elapsedMilliseconds,
          'duration': m.length,
          'rows': m.lines.length,
          'highlights': m.clips.length,
          'issue': m.issue,
          'input': s.input!.name,
          'source': '$name.wav',
          'alerts': times,
          'clips': [
            for (final c in m.clips) [c.heading, c.at, c.start, c.end, c.quiet],
          ],
          if (opts['saveLocalText'] == true) 'text': m.transcript(),
        });
        if (opts['review'] == true && !quick) {
          final original = m.transcript();
          await s.refine();
          if (!m.refined && m.transcript() != original) {
            throw StateError('未生成精校稿且初稿损坏');
          }
          if (!m.refined) {
            log({
              'input': 'retained',
              'source': '$name.wav',
              'kept': true,
              'alerts': [],
              'text': m.transcript(),
            });
            s.leave();
            s.erase(m);
            continue;
          }
          log({
            'source': '$name.wav',
            'input': 'refined',
            'alerts': [],
            if (opts['saveLocalText'] == true) 'text': m.transcript(),
          });
          await s.refine();
          if (m.refined || m.transcript() != original) {
            throw StateError('初稿未恢复');
          }
        }
        s.leave();
        s.erase(m);
      }
    }
    log({'done': true});
  } catch (e) {
    log({'error': e.toString()});
  } finally {
    await sandbox.delete(recursive: true);
  }
}

/// A separate, isolated emulator fixture plays only the public demo WAV.
/// Android's own projection confirmation is required for each run.
Future<void> systemTrial(
  Studio s,
  void Function(Object) log,
  int seconds,
  File? fixture,
) async {
  await s.alerts.init(s.onNotification);
  if (!await s.device.hasSystem()) throw StateError('系统声音不可用');
  s.system = true;
  final seen = <String>{};
  double peak = 0;
  int signal = 0, last = -1;
  final timer = Stopwatch();
  void sample() {
    final a = s.active;
    if (a == null) return;
    final t = a.meeting.length;
    if (t != last) {
      final level = a.levels.last;
      if (level > peak) peak = level;
      if (level > .09) signal++;
      last = t;
    }
    for (final c in s.cards) {
      if (seen.add('${c.id}/${c.code}')) {
        log({
          'alert': c.heading,
          'code': c.code,
          'clock': timer.elapsedMilliseconds,
          'at': t,
        });
      }
    }
  }

  s.addListener(sample);
  log({'request': true});
  await s.begin(Studio.demoPlan(), Input.system);
  if (!s.running) throw StateError(s.message.isEmpty ? '授权取消或启动失败' : s.message);
  timer.start();
  log({
    'started': true,
    'notification': s.notifications,
    'enhanced': s.active!.model.enhanced,
  });
  while (s.running && timer.elapsed.inSeconds < seconds) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  if (s.running) await s.end();
  s.removeListener(sample);
  final m = s.opened!;
  if (fixture != null) await s.shelf.audio(m).copy(fixture.path);
  log({
    'done': true,
    'duration': m.length,
    'issue': m.issue,
    'peak': peak,
    'signal': signal,
    'rows': m.lines.length,
    'labels': [
      for (final c in m.clips) [c.label, c.code, c.quiet],
    ],
    'cards': s.cards.length,
  });
  s.leave();
  s.erase(m);
}

Future<void> costTrial(
  Studio s,
  void Function(Object) log,
  Directory location,
) async {
  final file = File('${location.path}/speech.wav');
  final model = await s.device.modelPath();
  for (final n in [3, 1, 2, 4]) {
    final decoder = Decoder();
    final plan = Plan(title: '语音识别');
    final watch = Stopwatch()..start();
    try {
      await decoder.start(
        model,
        'zh',
        file.path,
        hints: plan.hints,
        labels: plan.selected.toList(),
        threads: n,
      );
      final findings = <String, List<int>>{};
      final init = watch.elapsedMilliseconds;
      for (final k in [2600, 1500, 2800, 4100, 6600, 6600, 4100, 2800, 1500]) {
        final start = watch.elapsedMilliseconds;
        await decoder.decode(Cut(13000, 14100, 14500, 14500 - k, false));
        findings
            .putIfAbsent('$k', () => [])
            .add(watch.elapsedMilliseconds - start);
      }
      log({'threads': n, 'init': init, 'elapsed': findings});
    } finally {
      await decoder.close();
    }
  }
  log({'done': true});
}
