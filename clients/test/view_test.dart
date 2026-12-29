import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip;
import 'package:flutter_test/flutter_test.dart';
import 'package:jingshi/core/domain.dart';
import 'package:jingshi/core/demo_report.dart';
import 'package:jingshi/core/rules.dart';
import 'package:jingshi/core/store.dart';
import 'package:jingshi/core/session.dart';
import 'package:jingshi/core/recognizer.dart';
import 'package:jingshi/device.dart';
import 'package:jingshi/studio.dart';
import 'package:jingshi/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final font = Platform.environment['JINGSHI_TEST_FONT'];
  final out = Platform.environment['JINGSHI_SHOTS'];
  setUpAll(() async {
    if (font != null) {
      final loader = FontLoader('TestSans');
      for (final file in ['Regular', 'SemiBold']) {
        loader.addFont(
          File(
            '$font/NotoSansSC-$file.ttf',
          ).readAsBytes().then(ByteData.sublistView),
        );
      }
      await loader.load();
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
  });
  for (final size in const [
    Size(390, 844),
    Size(320, 670),
    Size(1080, 740),
    Size(667, 340),
  ]) {
    testWidgets('setup, review, alerts, history, settings at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('jingshi-ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final s = Studio(Shelf(dir))..system = true;
      final boundary = GlobalKey();
      Future<void> shot(String name) async {
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (out == null) return;
        await tester.runAsync(() async {
          final obj =
              boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          final image = await obj.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$out/$name-${size.width.toInt()}.png',
          ).writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }

      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: JingshiApp(
            studio: s,
            family: font != null ? 'TestSans' : null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await shot('setup');
      expect(find.text('开始聆听'), findsOneWidget);
      await tester.tap(find.text('试用 32 秒'));
      await tester.pumpAndSettle();
      expect(find.text('播放演示'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      final journal = s.shelf.begin(Plan(title: '语音识别', study: true), '麦克风');
      final m = journal.meeting;
      final observer = Observer(m);
      observer.accept(const Line(24000, 26600, '所以这个概率取决于之前的上下文'));
      observer.accept(const Line(27000, 29000, '这里说的是语言模型'));
      observer.accept(const Line(31200, 34000, '我们后面再回来讲这个例子'));
      observer.accept(const Line(34800, 37800, '同学们现在打开学习通签到'));
      final a = observer.accept(const Line(38000, 40100, '签到码是7319'));
      m.length = 41830;
      s.input = Input.microphone;
      s.notifications = true;
      final session = Session(journal, Decoder(), () {}, (_) {}, (_) {});
      session.processed = 40700;
      s.active = session;
      for (int i = 0; i < session.levels.length; i++) {
        session.levels[i] = (i * 7 % 17) / 18;
      }
      s.opened = m;
      s.cards.addAll(a);
      s.inform('');
      await shot('alert');
      await tester.tap(find.byTooltip('搜索原文'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-context')), findsOneWidget);
      await tester.tap(find.byKey(const Key('search-context')));
      await tester.pumpAndSettle();
      expect(s.cards, hasLength(1));
      await tester.tap(find.byKey(const Key('context')));
      await tester.pumpAndSettle();
      expect(s.cards.length, 1);
      await tester.tap(find.byKey(const Key('dismiss')));
      await shot('live');
      expect(s.cards, isEmpty);
      journal.finish();
      s.active = null;
      s.library.add(m);
      s.inform('');
      await shot('review');
      await tester.tap(find.byTooltip('导出资料'));
      await tester.pumpAndSettle();
      expect(find.text('只导出文字'), findsOneWidget);
      await shot('export');
      await tester.ensureVisible(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('总结'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('生成总结'));
      await tester.tap(find.text('生成总结'));
      await tester.pumpAndSettle();
      expect(m.digest, isNotEmpty);
      m.demo = DemoReport('android', true)
        ..complete = true
        ..past = true
        ..record('签到', '', 7050)
        ..record('签到', '7319', 12540)
        ..record('点名回答', '', 15910)
        ..record('考试重点', '', 21600)
        ..record('提交期限', '', 30900);
      s.inform('');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('演示报告'));
      await tester.tap(find.text('演示报告'));
      await shot('report');
      expect(find.text('5 项提醒均按时触发'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      s.leave();
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史').last);
      await shot('history');
      await tester.tap(find.text('设置').last);
      await shot('settings');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
