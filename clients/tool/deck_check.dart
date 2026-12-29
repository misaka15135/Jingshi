import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:jingshi/core/course.dart';

void main(List<String> args) async {
  for (final name in args) {
    final d = await Deck.load(name, p.basename(name));
    stdout.writeln(
      '${p.basename(name)} ${d.pages.length} slides. terms: ${d.terms.take(12).join(", ")}',
    );
  }
}
