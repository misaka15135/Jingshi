import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'domain.dart';
import 'streaming.dart';

const wavOffset = 44;
Uint8List waveHeader(int bytes) {
  final buf = ByteData(wavOffset);
  void u32(int at, int n) => buf.setUint32(at, n, Endian.little);
  void u16(int at, int n) => buf.setUint16(at, n, Endian.little);
  final out = buf.buffer.asUint8List();
  out.setAll(0, ascii.encode('RIFF'));
  u32(4, 36 + bytes);
  out.setAll(8, ascii.encode('WAVEfmt '));
  u32(16, 16);
  u16(20, 1);
  u16(22, 1);
  u32(24, sampleRate);
  u32(28, sampleRate * 2);
  u16(32, 2);
  u16(34, 16);
  out.setAll(36, ascii.encode('data'));
  u32(40, bytes);
  return out;
}

/// Validate the layout we wrote before touching a possibly interrupted
/// recording. A different or externally replaced WAV stays byte-for-byte
/// intact, even when the two length fields in our own header are stale.
bool isJournalAudio(File file) {
  if (FileSystemEntity.isLinkSync(file.path) || !file.existsSync()) {
    return false;
  }
  final raw = file.openSync();
  try {
    final bytes = raw.lengthSync();
    if (bytes < wavOffset || bytes > 0xffffffff) return false;
    final header = raw.readSync(wavOffset);
    final canonical = waveHeader(0);
    if (header.length != wavOffset) return false;
    for (int i = 0; i < 40; i++) {
      if (i >= 4 && i < 8) continue;
      if (canonical[i] != header[i]) return false;
    }
    return true;
  } finally {
    raw.closeSync();
  }
}

class Preferences {
  static const validRetention = [7, 14, 30, 90, 180, 365];
  Plan plan;
  int keepDays;
  bool privateAlerts;
  List<Plan> courses;
  Preferences({
    Plan? plan,
    this.keepDays = 0,
    this.privateAlerts = false,
    List<Plan>? courses,
  }) : plan = plan ?? Plan(),
       courses = courses ?? [];
  void remember(Plan choice) {
    plan = Plan.fromJson(choice.toJson());
    if (choice.title.trim().isEmpty) return;
    courses.removeWhere((item) => choice.title.trim() == item.title.trim());
    courses.insert(0, Plan.fromJson(choice.toJson()));
    if (courses.length > 24) courses.removeLast();
  }

  Json toJson() => {
    'last': plan.toJson(),
    'keepDays': keepDays,
    'privateAlerts': privateAlerts,
    'courses': courses.map((e) => e.toJson()).toList(),
  };
  factory Preferences.parse(Json j) {
    final keep = j['keepDays'];
    return Preferences(
      plan: Plan.fromJson(j['last'] ?? {}),
      keepDays: validRetention.contains(keep) ? keep : 0,
      privateAlerts: j['privateAlerts'] == true,
      courses: [for (final row in j['courses'] ?? []) Plan.fromJson(row)],
    );
  }
}

void _atomic(File file, Json json) {
  final tmp = File('${file.path}.new');
  if (FileSystemEntity.isLinkSync(tmp.path) ||
      FileSystemEntity.isLinkSync(file.path)) {
    throw const FileSystemException('无法写入链接文件');
  }
  tmp.writeAsStringSync(jsonEncode(json), flush: true);
  tmp.renameSync(file.path);
}

Json _read(File f) {
  if (FileSystemEntity.isLinkSync(f.path)) {
    throw const FileSystemException('无法读取链接文件');
  }
  return jsonDecode(f.readAsStringSync()) as Json;
}

/// Explicit audio scope prevents sharing a full private class by accident.
enum ExportAudio {
  text('文字'),
  clips('重点'),
  full('完整');

  const ExportAudio(this.tag);
  final String tag;
}

class Shelf {
  final Directory root;
  final List<String> warnings = [];
  Shelf(this.root) {
    root.createSync(recursive: true);
  }
  File get _pref => File(p.join(root.path, 'preferences.json'));
  Preferences settings() {
    if (_pref.existsSync()) {
      try {
        return Preferences.parse(_read(_pref));
      } catch (_) {
        warnings.add('上次设置无法读取，已使用默认值。');
      }
    }
    return Preferences();
  }

  void savePreferences(Preferences pref) => _atomic(_pref, pref.toJson());

  static final _id = RegExp(r'^\d{14,19}$');
  Directory folder(String id) {
    if (!_id.hasMatch(id)) throw ArgumentError('无效的录音编号');
    final d = Directory(p.join(root.path, id));
    if (FileSystemEntity.isLinkSync(d.path)) throw ArgumentError('无法打开链接目录');
    return d;
  }

  File audio(Meeting m) => File(p.join(folder(m.id).path, 'recording.wav'));
  File metadata(Meeting m) => File(p.join(folder(m.id).path, 'session.json'));
  File lines(Meeting m, {bool? refined}) => File(
    p.join(
      folder(m.id).path,
      (refined ?? m.refined) ? 'refined.jsonl' : 'lines.jsonl',
    ),
  );
  void save(Meeting m) => _atomic(metadata(m), m.header());
  void remove(Meeting m) {
    final dir = folder(m.id);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }

  Journal begin(Plan plan, String source) {
    final now = DateTime.now();
    final m = Meeting(
      now.microsecondsSinceEpoch.toString(),
      now,
      Plan.fromJson(plan.toJson()),
      source,
    );
    final dir = folder(m.id);
    if (dir.existsSync()) throw FileSystemException('录音编号重复，请稍后重试');
    dir.createSync();
    save(m);
    return Journal._(this, m);
  }

  // Scan persisted text a line at a time on a background isolate. Return
  // one match per recording, not a second RAM copy of the full library.
  Future<Map<String, Line>> lookup(
    Iterable<String> items,
    String query, {
    Set<String> refined = const {},
  }) {
    final needle = query.trim().toLowerCase();
    final paths = <String, String>{};
    if (needle.isNotEmpty) {
      for (final id in items) {
        paths[id] = p.join(
          folder(id).path,
          refined.contains(id) ? 'refined.jsonl' : 'lines.jsonl',
        );
      }
    }
    return _lookupFiles(paths, needle);
  }

  static Future<Map<String, Line>> _lookupFiles(
    Map<String, String> paths,
    String needle,
  ) => Isolate.run(() async {
    final matches = <String, Line>{};
    for (final entry in paths.entries) {
      try {
        final file = File(entry.value);
        if (FileSystemEntity.isLinkSync(file.path) || !await file.exists()) {
          continue;
        }
        final rows = file
            .openRead()
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter());
        await for (final row in rows) {
          try {
            if (!row.toLowerCase().contains(needle) && !row.contains('\\')) {
              continue;
            }
            final line = Line.fromJson(jsonDecode(row));
            if (line.start >= 0 &&
                line.end >= line.start &&
                line.text.toLowerCase().contains(needle)) {
              matches[entry.key] = line;
              break;
            }
          } catch (_) {
            continue;
          }
        }
      } on FileSystemException {
        continue;
      }
    }
    return matches;
  });
  void switchVersion(Meeting m, {List<Line>? newVersion}) {
    if (!m.ended) throw StateError('录音尚未结束');
    final target = lines(m, refined: !m.refined);
    if (FileSystemEntity.isLinkSync(target.path)) {
      throw const FileSystemException('无法使用链接文件');
    }
    final List<Line> incoming;
    if (newVersion != null) {
      if (m.refined || newVersion.isEmpty) throw StateError('无法替换当前录音');
      incoming = newVersion;
      final staging = File('${target.path}.tmp');
      if (FileSystemEntity.isLinkSync(staging.path)) {
        throw const FileSystemException('无法使用链接文件');
      }
      try {
        final text = incoming.map((l) => jsonEncode(l.toJson())).join('\n');
        staging.writeAsStringSync('$text\n', flush: true);
        staging.renameSync(target.path);
      } finally {
        if (staging.existsSync()) staging.deleteSync();
      }
    } else {
      incoming = [];
      for (final raw in target.readAsLinesSync()) {
        if (raw.trim().isEmpty) continue;
        final l = Line.fromJson(jsonDecode(raw));
        if (l.start < 0 || l.end < l.start || l.text.isEmpty) {
          throw const FormatException('另一版转写不完整');
        }
        incoming.add(l);
      }
    }
    final previous = List<Line>.of(m.lines);
    m.switchVersion(incoming);
    try {
      save(m);
    } catch (_) {
      if (previous.isNotEmpty) m.switchVersion(previous);
      rethrow;
    }
  }

  void hydrate(Meeting m) {
    if (!m.ended || m.lines.isNotEmpty) return;
    final file = lines(m);
    if (FileSystemEntity.isLinkSync(file.path)) {
      throw const FileSystemException('无法使用链接文件');
    }
    if (!file.existsSync()) {
      if (m.refined && lines(m, refined: false).existsSync()) {
        switchVersion(m);
        m.issue = '精校稿缺失，已恢复显示初稿。';
      }
      return;
    }
    final raw = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    for (final s in const LineSplitter().convert(raw)) {
      try {
        final line = Line.fromJson(jsonDecode(s));
        if (line.start >= 0 && line.end >= line.start && line.text.isNotEmpty) {
          m.lines.add(line);
        }
      } catch (_) {
        if (m.issue.isEmpty) m.issue = '部分转写未保存完整。';
      }
    }
  }

  /// Called once at app startup, before a new session can begin.
  List<Meeting> history({int keepDays = 0, DateTime? now}) {
    final result = <Meeting>[];
    for (final dir
        in root.listSync(followLinks: false).whereType<Directory>()) {
      final id = p.basename(dir.path);
      if (!_id.hasMatch(id)) continue;
      try {
        final meta = File(p.join(dir.path, 'session.json'));
        if (!meta.existsSync()) continue;
        final m = Meeting.read(_read(meta));
        if (id != m.id) throw const FormatException();
        if (!m.ended) {
          final a = audio(m);
          final canRecover = isJournalAudio(a);
          if (canRecover) {
            final bytes = (a.lengthSync() - wavOffset) ~/ 2 * 2;
            final f = a.openSync(mode: FileMode.append);
            try {
              f.truncateSync(bytes + wavOffset);
              f.setPositionSync(0);
              f.writeFromSync(waveHeader(bytes));
              f.flushSync();
            } finally {
              f.closeSync();
            }
            m.length = bytes ~/ bytesPerMs;
          }
          m.seal();
          m.issue = canRecover
              ? '上次录音意外中断，已恢复可用内容。结尾可能尚未转写。'
              : '上次录音中断，原声格式异常，已保留原文件和可用转写。';
          hydrate(m);
          save(m);
        } else if (Preferences.validRetention.contains(keepDays) &&
            (now ?? DateTime.now()).difference(m.created).inDays >= keepDays) {
          remove(m);
          continue;
        }
        if (!audio(m).existsSync()) {
          m.issue = '原声文件缺失，可查看现有转写。';
        } else if (FileSystemEntity.isLinkSync(audio(m).path)) {
          m.issue = '原声已替换为链接，仅显示转写。';
        }
        result.add(m);
      } catch (_) {
        warnings.add('一条历史记录读取失败，已保留原文件（$id）。');
      }
    }
    result.sort((a, b) => b.created.compareTo(a.created));
    return result;
  }

  Future<File> export(
    Meeting m,
    Directory dest, {
    ExportAudio scope = ExportAudio.full,
  }) async {
    if (!m.ended) throw StateError('请先结束录音');
    hydrate(m);
    final raw = audio(m).path;
    final path = p.join(dest.path, '精拾-${m.id}-${scope.tag}.zip');
    await Isolate.run(() => _exportMeeting(m, raw, path, scope));
    return File(path);
  }
}

class Journal {
  final Shelf shelf;
  final Meeting meeting;
  final RandomAccessFile _pcm;
  late final RandomAccessFile _text;
  int bytes = 0;
  int _lastHeader = 0;
  bool _closed = false;
  Journal._(this.shelf, this.meeting)
    : _pcm = shelf.audio(meeting).openSync(mode: FileMode.write) {
    try {
      _pcm.writeFromSync(waveHeader(0));
      _text = shelf.lines(meeting).openSync(mode: FileMode.write);
    } catch (_) {
      _pcm.closeSync();
      rethrow;
    }
  }
  void append(Uint8List chunk) {
    if (_closed) throw StateError('已经结束');
    if (bytes + chunk.length >= 0xfffffff0 - wavOffset) {
      throw StateError('单段录音已达到 WAV 长度上限');
    }
    _pcm.writeFromSync(chunk);
    bytes += chunk.length;
    meeting.length = bytes ~/ bytesPerMs;
    if (meeting.length - _lastHeader >= 3000) patch();
  }

  void add(Line line) =>
      _text.writeStringSync('${jsonEncode(line.toJson())}\n');
  void patch() {
    _pcm.setPositionSync(0);
    _pcm.writeFromSync(waveHeader(bytes ~/ 2 * 2));
    _pcm.setPositionSync(wavOffset + bytes);
    _lastHeader = meeting.length;
  }

  void checkpoint() {
    if (!_closed) {
      patch();
      _text.flushSync();
      shelf.save(meeting);
    }
  }

  void finish([String issue = '']) {
    if (_closed) return;
    _closed = true;
    try {
      patch();
      _text.flushSync();
      _pcm.flushSync();
    } finally {
      try {
        _pcm.closeSync();
      } finally {
        _text.closeSync();
      }
    }
    meeting.seal();
    meeting.issue = issue;
    shelf.save(meeting);
  }
}

void cutWave(File source, File destination, int startMs, int endMs) {
  final from = source.openSync();
  try {
    final total = max(0, from.lengthSync() - wavOffset);
    final start = (startMs * bytesPerMs).clamp(0, total);
    final end = (endMs * bytesPerMs).clamp(start, total);
    final out = destination.openSync(mode: FileMode.write);
    try {
      out.writeFromSync(waveHeader(end - start));
      from.setPositionSync(wavOffset + start);
      int remaining = end - start;
      while (remaining > 0) {
        final bytes = from.readSync(min(65536, remaining));
        if (bytes.isEmpty) throw StateError('原录音被截断');
        out.writeFromSync(bytes);
        remaining -= bytes.length;
      }
    } finally {
      out.closeSync();
    }
  } finally {
    from.closeSync();
  }
}

Future<void> _exportMeeting(
  Meeting s,
  String source,
  String path,
  ExportAudio scope,
) async {
  final file = File(path);
  file.parent.createSync(recursive: true);
  final scratch = file.parent.createTempSync('audio-export-');
  final encoder = ZipFileEncoder();
  final partial = File('$path.part');
  try {
    encoder.create(partial.path, level: 0);
    try {
      void put(String name, String text) =>
          encoder.addArchiveFile(ArchiveFile.string(name, text));
      final raw = File(source);
      final available = scope != ExportAudio.text && isJournalAudio(raw);
      if (available && scope == ExportAudio.full) {
        encoder.addFileSync(raw, '完整录音.wav', 0);
      }
      put('完整转写.txt', s.transcript());
      if (s.lines.isNotEmpty) put('课堂字幕.srt', s.subtitles());
      put(
        '时间线.json',
        jsonEncode({
          ...s.header(local: false),
          'lines': s.lines.map((l) => l.toJson()).toList(),
        }),
      );
      if (s.digest.isNotEmpty) put('课堂总结.txt', s.digest);
      for (final clip in s.clips) {
        final label = clip.label.replaceAll(RegExp(r'[^一-鿿A-Za-z0-9_-]'), '');
        final stem =
            '重点/${clip.id.toString().padLeft(3, '0')}-${label.substring(0, min(24, label.length))}';
        put('$stem/原文.txt', s.transcript(clip));
        if (clip.note.isNotEmpty || s.digest.isNotEmpty) {
          put(
            '$stem/片段总结.txt',
            clip.note.isNotEmpty ? clip.note : s.extract(clip: clip),
          );
        }
        if (available && clip.end > clip.start) {
          final part = File(p.join(scratch.path, 'clip.wav'));
          cutWave(raw, part, clip.start, clip.end);
          encoder.addFileSync(part, '$stem/原声.wav', 0);
          part.deleteSync();
        }
      }
    } finally {
      await encoder.close();
    }
    partial.renameSync(path);
  } finally {
    if (partial.existsSync()) partial.deleteSync();
    scratch.deleteSync(recursive: true);
  }
}
