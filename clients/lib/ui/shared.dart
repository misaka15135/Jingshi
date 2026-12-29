import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../core/domain.dart';

const ink = Color(0xff142f41);
const muted = Color(0xff536779);
const paper = Color(0xfff5f7f8);
const teal = Color(0xff006e60);
const mint = Color(0xffdef4ec);
const coral = Color(0xffb93f2a);
const blush = Color(0xffffeee9);
const edge = Color(0xffdce4e8);
const tabular = [FontFeature.tabularFigures()];
const heading = TextStyle(
  color: ink,
  fontSize: 21,
  fontWeight: FontWeight.w700,
  letterSpacing: -.4,
);
const titleStyle = TextStyle(
  color: ink,
  fontSize: 16,
  fontWeight: FontWeight.w600,
);
const noteStyle = TextStyle(color: muted, fontSize: 13, height: 1.48);
const tiny = TextStyle(color: muted, fontSize: 12, fontFeatures: tabular);
const h8 = SizedBox(height: 8);
const w8 = SizedBox(width: 8);
const h14 = SizedBox(height: 14);
const h20 = SizedBox(height: 20);
const h28 = SizedBox(height: 28);

ThemeData sheetTheme({String? family}) {
  final base = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: teal,
      primary: teal,
      surface: Colors.white,
      onSurface: ink,
      error: coral,
      outline: edge,
      onSurfaceVariant: muted,
    ),
    fontFamily: family,
    scaffoldBackgroundColor: paper,
    useMaterial3: true,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
  return base.copyWith(
    appBarTheme: const AppBarTheme(
      backgroundColor: paper,
      surfaceTintColor: Colors.transparent,
      foregroundColor: ink,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: heading,
    ),
    dividerTheme: const DividerThemeData(color: edge, space: 1, thickness: 1),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      hintStyle: const TextStyle(color: Color(0xff788a98), fontSize: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: edge),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: edge),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: const BorderSide(color: teal, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(50, 50),
        textStyle: TextStyle(
          fontFamily: family,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: const BorderSide(color: edge),
        minimumSize: const Size(48, 46),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: ink,
      shape: shape,
      contentTextStyle: TextStyle(
        fontFamily: family,
        fontSize: 14,
        color: Colors.white,
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: teal),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      height: 66,
      indicatorColor: mint,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontWeight: s.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w400,
          fontSize: 12,
          color: s.contains(WidgetState.selected) ? teal : muted,
        ),
      ),
    ),
  );
}

class Brand extends StatelessWidget {
  final double size;
  final bool light;
  const Brand({super.key, this.size = 34, this.light = false});
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: light ? Colors.transparent : teal,
      borderRadius: BorderRadius.circular(size * .30),
    ),
    alignment: Alignment.center,
    child: CustomPaint(size: Size.square(size), painter: _Stamp()),
  );
}

class _Stamp extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 100;
    canvas.scale(k, k);
    final pen = Paint()
      ..color = Colors.white
      ..strokeWidth = 6.5
      ..strokeCap = StrokeCap.round;
    for (final (x, h) in [
      (20.0, 12.0),
      (32.0, 30.0),
      (44.0, 55.0),
      (56.0, 31.0),
      (68.0, 14.0),
      (80.0, 26.0),
    ]) {
      canvas.drawLine(Offset(x, 53 - h / 2), Offset(x, 53 + h / 2), pen);
    }
    final path = Path()
      ..moveTo(62, 19)
      ..lineTo(76, 19)
      ..lineTo(76, 37)
      ..lineTo(69, 32)
      ..lineTo(62, 37)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xffa1eed4));
  }

  @override
  bool shouldRepaint(_Stamp oldDelegate) => false;
}

class Section extends StatelessWidget {
  final String title;
  final Widget? end;
  final String? hint;
  const Section(this.title, {this.end, this.hint, super.key});
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text(title, style: titleStyle),
      if (hint != null) ...[
        w8,
        Expanded(child: Text(hint!, style: tiny)),
      ] else
        const Spacer(),
      ?end,
    ],
  );
}

class Panel extends StatelessWidget {
  final Widget child;
  final Color color;
  final EdgeInsetsGeometry padding;
  final double radius;
  const Panel({
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color = Colors.white,
    this.radius = 18,
    super.key,
  });
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: color == Colors.white
          ? Border.all(color: edge, width: .75)
          : null,
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );
}

class Tag extends StatelessWidget {
  final String value;
  final bool hot;
  final IconData? icon;
  const Tag(this.value, {this.hot = false, this.icon, super.key});
  @override
  Widget build(BuildContext context) {
    final c = hot ? coral : teal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: hot ? blush : mint,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: c),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c,
                fontSize: 12,
                height: 1.1,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class Notice extends StatelessWidget {
  final String message;
  final bool critical;
  final VoidCallback? close;
  const Notice(this.message, {this.critical = false, this.close, super.key});
  @override
  Widget build(BuildContext context) => Panel(
    color: critical ? blush : mint,
    radius: 12,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    child: Row(
      children: [
        Icon(
          critical ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
          size: 19,
          color: critical ? coral : teal,
        ),
        w8,
        Expanded(
          child: Text(
            message,
            style: TextStyle(
              fontSize: 13,
              color: critical ? coral : teal,
              height: 1.45,
            ),
          ),
        ),
        if (close != null)
          IconButton(
            tooltip: '关闭',
            onPressed: close,
            icon: const Icon(Icons.close, size: 18),
          ),
      ],
    ),
  );
}

class Wave extends StatelessWidget {
  final List<double> data;
  final double height;
  final bool live;
  const Wave(this.data, {this.height = 38, this.live = true, super.key});
  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: CustomPaint(painter: _Wave(List.of(data), live)),
  );
}

class _Wave extends CustomPainter {
  final List<double> data;
  final bool live;
  _Wave(this.data, this.live);
  @override
  void paint(Canvas c, Size size) {
    final count = math.min((size.width / 5).floor(), data.length);
    if (count == 0) return;
    final step = size.width / count;
    final pen = Paint()
      ..strokeWidth = math.min(3.4, step * .59)
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < count; i++) {
      final x = (i + .5) * step;
      final level = math.min(1.0, data[data.length - count + i]);
      final h = math.max(1.0, level * (size.height / 2 - 2));
      pen.color = live
          ? Color.lerp(
              const Color(0xff408a88),
              const Color(0xffa6f8d3),
              i / count,
            )!
          : const Color(0xff7999a7);
      c.drawLine(
        Offset(x, size.height / 2 - h),
        Offset(x, size.height / 2 + h),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_Wave old) => true;
}

IconData labelIcon(String name) => switch (name) {
  '签到' => Icons.how_to_reg_rounded,
  '扫码' => Icons.qr_code_scanner_rounded,
  '点名回答' => Icons.record_voice_over_outlined,
  '考试重点' => Icons.school_outlined,
  '提交期限' => Icons.alarm_rounded,
  '任务安排' => Icons.assignment_outlined,
  '手动标记' => Icons.bookmark_rounded,
  _ => Icons.bookmarks_outlined,
};
Future<bool> confirm(
  BuildContext context,
  String title,
  String text,
  String action, {
  bool destructive = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title, style: heading),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(backgroundColor: coral)
                : null,
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
String durationLabel(Meeting m) =>
    '${dateLabel(m.created)}  ·  ${clock(m.length)}';
