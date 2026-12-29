import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'domain.dart';
import 'recognizer.dart';
import 'rules.dart';
import 'store.dart';
import 'streaming.dart';

/// Audio writes always take precedence. Only the model's consumer awaits
/// decoding. Each cut references a single monotonically growing local WAV.
class Session {
  final WindowSettings schedule;
  final Journal journal;
  final Decoder model;
  final void Function() changed;
  final void Function(Clip) alert;
  final void Function(String) onFailure;
  final bool quick;
  Meeting get meeting => journal.meeting;
  late final observer = Observer(meeting);
  late final slicer = quick
      ? Slicer(_enqueue, hop: 8600, margin: 750, window: 12000)
      : Slicer(
          _enqueue,
          hop: schedule.hop,
          margin: schedule.margin,
          window: schedule.window,
        );
  late final committer = Committer(
    observer.ready,
    _publish,
    meeting.plan.hints,
  );
  late final _pacer = Pacer(minContext: schedule.minContext);
  final _queue = Queue<Cut>();
  final List<double> levels = List.filled(44, 0.0, growable: true);
  final _finished = Completer<void>();
  bool _busy = false, _ending = false;
  int processed = 0, _lastCheckpoint = 0, _refresh = 0;
  int get delay => max(0, meeting.length - processed);
  bool get ending => _ending;
  int get pending => _queue.length + (_busy ? 1 : 0);
  String failure = '';
  int _shortPasses = 0;
  bool get throttled => _shortPasses >= 3;
  String get preview => committer.preview;
  Session(
    this.journal,
    this.model,
    this.changed,
    this.alert,
    this.onFailure, {
    this.quick = false,
    this.schedule = const WindowSettings(),
  });

  void feed(Uint8List chunk) {
    if (_ending || failure.isNotEmpty || chunk.isEmpty) return;
    try {
      journal.append(chunk);
      final level = slicer.feed(chunk);
      if (!_busy && _queue.isEmpty) processed = max(processed, slicer.through);
      if (meeting.length - _lastCheckpoint > 6500) {
        journal.checkpoint();
        _lastCheckpoint = meeting.length;
      }
      _high = max(_high, level);
      if (meeting.length - _refresh >= 80) {
        _refresh = meeting.length;
        levels
          ..removeAt(0)
          ..add(_high);
        _high = 0;
        changed();
      }
    } catch (e) {
      _fail(e);
    }
  }

  double _high = 0;
  void _fail(Object e) {
    if (failure.isNotEmpty) return;
    failure = '保存或转写中断 · $e';
    _queue.clear();
    scheduleMicrotask(() => onFailure(failure));
  }

  void _enqueue(Cut c) {
    if (failure.isNotEmpty) return;
    _queue.add(c);
    if (!_busy) unawaited(_consume());
  }

  Future<void> _consume() async {
    _busy = true;
    try {
      while (_queue.isNotEmpty) {
        final raw = _queue.removeFirst();
        final cut = quick
            ? raw
            : _pacer.choose(
                raw,
                meeting.length,
                committer.pending,
                next: _queue.firstOrNull,
              );
        if (cut.end > raw.end) _queue.removeFirst();
        if (!quick) {
          // A single short pause is normal. Notify the listener only after
          // sustained pressure is actually shortening the acoustic history.
          if (cut.base - raw.base > 850 && cut.through - cut.base < 3900) {
            _shortPasses = min(7, _shortPasses + 1);
            if (throttled) meeting.reducedContext = true;
          } else {
            _shortPasses = max(0, _shortPasses - 1);
          }
        }
        final sw = Stopwatch()..start();
        final words = quick
            ? await decodeImport(cut, model.decode, observer.ready)
            : await model.decode(cut);
        _pacer.measured(sw.elapsedMilliseconds, span: cut.through - cut.base);
        committer.accept(cut, words);
        processed = _queue.isEmpty ? max(cut.end, slicer.through) : cut.end;
        changed();
      }
    } catch (e) {
      _fail(e);
    } finally {
      _busy = false;
      if (_ending && !_finished.isCompleted) _finished.complete();
    }
  }

  void _publish(Line line) {
    final before = meeting.clips.length;
    final hits = observer.accept(line);
    journal.add(line);
    if (hits.isNotEmpty || before != meeting.clips.length) journal.checkpoint();
    for (final h in hits) {
      alert(h);
    }
  }

  void mark() {
    meeting.mark(meeting.length);
    try {
      journal.checkpoint();
    } catch (e) {
      _fail(e);
    }
    changed();
  }

  void flush() {
    if (_ending) return;
    try {
      slicer.flush();
      journal.checkpoint();
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> finish([String issue = '']) async {
    if (_ending) return;
    flush();
    _ending = true;
    if (!_busy) _finished.complete();
    await _finished.future;
    try {
      if (failure.isEmpty) processed = meeting.length;
      for (final c in meeting.clips.where((e) => e.label == '手动标记')) {
        c.row = meeting.nearest(c.at);
        if (c.row >= 0) c.quote = meeting.lines[c.row].text;
      }
      if (meeting.demo != null) {
        meeting.demo!.complete =
            meeting.length >= 32000 && failure.isEmpty && issue.isEmpty;
        meeting.demo!.past = meeting.clips.any(
          (c) => c.label == '签到' && c.quiet && c.at < 3750,
        );
      }
      journal.finish(failure.isEmpty ? issue : failure);
    } finally {
      await model.close();
    }
  }
}

/// Pausing the file source suspends both the simulated clock and disk reads.
class PlaybackSource {
  final File file;
  final int offset;
  final bool realtime;
  int length = 0;
  final timer = Stopwatch();
  int get elapsed => timer.elapsedMilliseconds;
  bool _stop = false;
  Completer<void>? _resume;
  PlaybackSource(this.file, {this.offset = 0, this.realtime = false}) {
    length = max(0, file.lengthSync() - offset) ~/ bytesPerMs;
  }
  void pause() {
    _resume ??= Completer();
  }

  void resume() {
    _resume?.complete();
    _resume = null;
  }

  void stop() {
    _stop = true;
    resume();
  }

  Future<void> run(Session session) async {
    final f = await file.open();
    try {
      await f.setPosition(offset);
      timer.start();
      int due = 0;
      while (!_stop && !session.ending && session.failure.isEmpty) {
        if (_resume != null) {
          timer.stop();
          await _resume!.future;
          timer.start();
          if (_stop) break;
        }
        // Keep file processing bounded even on memory-constrained devices.
        if (!realtime && session.pending >= 4) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          continue;
        }
        final chunk = await f.read((realtime ? 80 : 600) * bytesPerMs);
        if (chunk.isEmpty) break;
        if (_stop) break;
        session.feed(chunk);
        if (realtime) {
          due += chunk.length ~/ bytesPerMs;
          final wait = due - timer.elapsedMilliseconds;
          if (wait > 0) {
            await Future<void>.delayed(Duration(milliseconds: wait));
          }
        }
      }
    } finally {
      await f.close();
    }
  }
}
