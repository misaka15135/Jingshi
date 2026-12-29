import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/main.dart';
import 'package:jingshi/studio.dart';
import 'package:jingshi/device.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'device offline sample, native media, persistence, replay and export',
    (tester) async {
      final sandbox = await (await getTemporaryDirectory()).createTemp(
        'jingshi-integration-',
      );
      final s = Studio(Shelf(sandbox));
      final seen = <String>{};
      final timeline = <String>[];
      s.addListener(() {
        if (s.cards.isNotEmpty) {
          final c = s.cards.first;
          if (seen.add('${c.label}-${c.code}')) {
            timeline.add('${c.heading} ${c.code} at ${s.opened!.length} ms');
          }
        }
      });
      final ok = await s.alerts.init(s.onNotification);
      expect(ok, isNull);
      s.system = await s.device.hasSystem();
      await tester.pumpWidget(JingshiApp(studio: s));
      await tester.pumpAndSettle();
      expect(find.text('开始聆听'), findsOneWidget);
      await tester.tap(find.text('试用 32 秒'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('播放演示'));
      Future<void> waitFor(
        bool Function() condition,
        String step, [
        int maxSeconds = 240,
      ]) async {
        final start = DateTime.now();
        while (!condition()) {
          await tester.pump(const Duration(milliseconds: 250));
          if (DateTime.now().difference(start).inSeconds > maxSeconds) {
            fail(
              '$step timeout. ${s.stage} ${s.message} ${s.opened?.issue} ${s.opened?.transcript()}',
            );
          }
        }
      }

      await waitFor(() => s.running || s.library.isNotEmpty, 'open');
      final enhanced = s.active?.model.enhanced;
      await waitFor(() => s.cards.isNotEmpty || !s.running, 'alarm');
      if (s.cards.isNotEmpty) {
        await tester.pump();
        await tester.tap(find.text('立即查看上下文'));
        await tester.pump();
        expect(s.cards, isNotEmpty);
      }
      await waitFor(() => !s.running, 'finish');
      await tester.pump();
      final m = s.library.single;
      // ignore: avoid_print
      print(
        'JINGSHI_DEVICE enhanced=$enhanced timing=$timeline text=${m.transcript()}',
      );
      expect(m.issue, isEmpty);
      expect(m.length, inInclusiveRange(32000, 32400));
      expect(m.clips.any((c) => c.code == '7319'), isTrue);
      expect(m.clips.any((c) => c.label == '点名回答'), isTrue);
      expect(m.clips.any((c) => c.label == '考试重点'), isTrue);
      expect(m.digest, isEmpty);
      expect(m.demo?.complete, isTrue);
      expect(m.demo!.detected, greaterThanOrEqualTo(4));
      await tester.tap(find.text('演示报告'));
      await tester.pumpAndSettle();
      expect(find.text('这台设备的演示结果'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      s.summarize();
      expect(m.digest, contains('7319'));
      final files = await s.shelf.export(m, sandbox);
      expect(files.lengthSync(), greaterThan(10000));
      final player = AudioPlayer();
      final recorded = await player.setFilePath(s.shelf.audio(m).path);
      expect(recorded!.inSeconds, 32);
      await player.seek(const Duration(seconds: 9));
      await player.dispose();
      final reopened = s.shelf.history().single;
      s.shelf.hydrate(reopened);
      expect(reopened.transcript(), m.transcript());
      s.leave();
      await tester.pumpAndSettle();
      await s.begin(
        Studio.demoPlan(),
        Input.fastFile,
        media: s.shelf.audio(m).path,
      );
      await waitFor(() => !s.busy, 'quick');
      expect(s.library.length, 2, reason: s.message);
      final q = s.library.first;
      // ignore: avoid_print
      print('JINGSHI_IMPORTED length=${q.length} text=${q.transcript()}');
      expect(q.issue, isEmpty);
      expect((q.length - m.length).abs(), lessThan(100));
      expect(q.lines, isNotEmpty);
      expect(s.cards, isEmpty);
      s.leave();
      s.erase(q);
      s.erase(m);
      expect(s.shelf.history(), isEmpty);
      await sandbox.delete(recursive: true);
    },
    timeout: const Timeout(Duration(minutes: 14)),
  );
}
