// Optional regression on an isolated, silent Android emulator. Private
// recordings stay outside Flutter assets and every distributable package.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jingshi/main.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/studio.dart';
import 'package:jingshi/device.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('JINGSHI_AVD_QA');
  testWidgets('emulator-only microphone foreground service', (tester) async {
    final cache = await (await getTemporaryDirectory()).createTemp(
      'test-voice-',
    );
    final s = Studio(Shelf(cache));
    await s.alerts.init(s.onNotification);
    await tester.pumpWidget(JingshiApp(studio: s));
    await tester.pumpAndSettle();
    await s.begin(Plan(title: '设备测试', language: 'zh'), Input.microphone);
    expect(s.running, isTrue, reason: s.message);
    await tester.pump(const Duration(seconds: 2));
    final start = s.opened!.length;
    await s.toggle();
    expect(s.paused, isTrue);
    final pause = s.opened!.length;
    await tester.pump(const Duration(milliseconds: 950));
    expect(s.opened!.length, pause);
    await s.toggle();
    await tester.pump(const Duration(seconds: 2));
    await s.end();
    // ignore: avoid_print
    print(
      'QA_SERVICE start=$start pause=$pause final=${s.opened!.length} issue=${s.opened!.issue} notify=${s.notifications}',
    );
    expect(s.opened!.length, greaterThan(pause));
    expect(s.opened!.issue, isEmpty);
    await cache.delete(recursive: true);
  }, skip: !enabled);
  testWidgets(
    'isolated recording corpus with real time scheduling',
    (tester) async {
      final cache = await (await getTemporaryDirectory()).createTemp(
        'test-lesson-',
      );
      final s = Studio(Shelf(cache));
      final path =
          '${(await getApplicationSupportDirectory()).path}/testCorpus';
      await tester.pumpWidget(JingshiApp(studio: s));
      await tester.pumpAndSettle();
      final failures = <String>[];
      for (final (name, label, at) in [
        ('speech', '扫码', 13950),
        ('politics', '签到', 12260),
        ('mix1', '签到', 10550),
        for (int i = 2; i <= 6; i++) ('mix$i', '', 0),
      ]) {
        final file = File('$path/$name.wav');
        expect(
          file.existsSync(),
          isTrue,
          reason: 'QA fixtures missing at $path',
        );
        final plan = Plan(
          title: name == 'politics' ? '习近平新时代中国特色社会主义思想概论' : '语音识别',
          language: 'zh',
          study: true,
          selected: labels.toSet(),
        );
        int? first, clock;
        final watch = Stopwatch();
        final codes = <String>{};
        void sample() {
          if (s.cards.isNotEmpty && s.running) {
            first ??= s.opened!.length;
            clock ??= watch.elapsedMilliseconds;
            codes.add(s.cards.first.label);
          }
        }

        s.addListener(sample);
        await s.begin(plan, Input.simulate, media: file.path);
        expect(s.running, isTrue, reason: s.message);
        watch.start();
        final enhanced = s.active!.model.enhanced;
        while (s.running && watch.elapsed.inSeconds < 160) {
          await tester.pump(const Duration(milliseconds: 180));
          if (s.cards.isNotEmpty) s.dismiss(s.cards.first);
        }
        s.removeListener(sample);
        final m = s.opened!;
        final delay = clock == null ? null : clock! - at;
        // ignore: avoid_print
        print(
          'QA_COURSE $name detected=$codes audio=$first wall=$clock delta=$delay enhanced=$enhanced rows=${m.lines.length} clips=${m.clips.length} duration=${m.length} elapsed=${watch.elapsedMilliseconds} issue=${m.issue}',
        );
        if (s.running ||
            m.issue.isNotEmpty ||
            m.lines.isEmpty ||
            !enhanced ||
            (label.isEmpty ? codes.isNotEmpty : !codes.contains(label))) {
          failures.add(name);
        }
        if (s.running) await s.end();
        s.leave();
        s.erase(m);
        await tester.pumpAndSettle();
      }
      await cache.delete(recursive: true);
      expect(failures, isEmpty);
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 24)),
  );
}
