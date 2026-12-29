// Deterministic decoder-boundary regression without re-running a language
// model. Generate local word traces via TRACE=... dart tool/check.dart FILES.
// Traces can contain personal text. Keep them outside of assets and source.
import 'dart:convert';
import 'dart:io';
import 'package:jingshi/core/streaming.dart';
import 'package:jingshi/core/rules.dart';
import 'package:jingshi/core/domain.dart';

void main(List<String> args) {
  for (final file in args) {
    final out = File('$file.jsonl')..writeAsStringSync('');
    final records = File(
      file,
    ).readAsLinesSync().map((l) => jsonDecode(l) as List);
    String path = '';
    int t = 0;
    late Meeting m;
    late Observer observer;
    late Committer writer;
    List<dynamic> alerts = [];
    void done() {
      if (path.isEmpty) return;
      m.seal();
      out.writeAsStringSync(
        '${jsonEncode({
          "source": path,
          "length": m.length,
          "alerts": alerts,
          "clips": m.clips.map((a) => [a.label, a.start, a.end, a.at]).toList(),
          "text": m.transcript(),
        })}\n',
        mode: FileMode.append,
      );
    }

    for (final r in records) {
      if (path != r[0]) {
        done();
        path = r[0];
        m = Meeting('bench', DateTime(2026), Plan.fromJson(r[1]), path);
        observer = Observer(m);
        alerts = [];
        writer = Committer(observer.ready, (row) {
          for (final item in observer.accept(row)) {
            alerts.add([item.heading, t, item.quote]);
          }
        }, m.plan.hints);
      }
      t = r[7];
      m.length = r[4];
      writer.accept(Cut(r[2], r[3], r[4], r[5], r[6]), [
        for (final w in r[8]) Word(w[0], w[1]),
      ]);
    }
    done();
  }
}
