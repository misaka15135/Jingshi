/// Only the built-in 32-second sample has expected cue positions. These
/// measurements never participate in speech recognition or classification.
class DemoResult {
  final String title;
  final int cue, deadline;
  final int? delivered;
  const DemoResult(this.title, this.cue, this.deadline, this.delivered);
  int? get delay => delivered == null ? null : delivered! - cue;
  bool get onTime => delay != null && delay! >= -250 && delay! <= deadline;
  String get detail {
    if (delivered == null) return '未检测到';
    if (delay! < -250) return '过早提醒';
    return '${(delay! / 1000).toStringAsFixed(2)} 秒 · ${onTime ? "达标" : "较慢"}';
  }
}

class DemoReport {
  final bool enhanced;
  final String platform;
  final List<(String, String, int)> _signals = [];
  bool past = false, complete = false;
  DemoReport(this.platform, this.enhanced);
  void record(String label, String code, int elapsed) {
    _signals.add((label, code, elapsed));
  }

  List<DemoResult> get results {
    int? event(String label, [String code = '']) =>
        _signals.where((e) => e.$1 == label && e.$2 == code).firstOrNull?.$3;
    return [
      DemoResult('现在签到', 5707, 2000, event('签到')),
      DemoResult('签到码 7319', 11120, 2000, event('签到', '7319')),
      DemoResult('点名回答', 14673, 2000, event('点名回答')),
      DemoResult('考试重点', 20148, 5000, event('考试重点')),
      DemoResult('交报告的时间', 29588, 5000, event('提交期限')),
    ];
  }

  int get detected => results.where((r) => r.delivered != null).length;
  int get timely => results.where((r) => r.onTime).length;
  int get extra => _signals.length - detected;
  bool get passed => complete && past && timely == results.length && extra == 0;
  String get headline => !complete
      ? '演示提前结束'
      : passed
      ? '5 项提醒均按时触发'
      : '识别 $detected / 5 项，$timely 项按时';
  String get model => enhanced ? 'SenseVoice · 术语增强' : 'SenseVoice · 基础识别';
  String asText() => [
    '精拾 2.0.1 · 双语演示 · $platform',
    model,
    headline,
    '回顾上周签到 ${past ? "仅标记" : "未按预期标记"}',
    for (final r in results) '${r.title}  ${r.detail}',
    '多余提醒 $extra 次',
    '按内置样例标注到应用内创建提醒的时间计，暂停时段已扣除。',
  ].join('\n');
  Map<String, dynamic> toJson() => {
    'platform': platform,
    'enhanced': enhanced,
    'complete': complete,
    'past': past,
    'signals': [
      for (final (label, code, elapsed) in _signals) [label, code, elapsed],
    ],
  };
  factory DemoReport.read(Map<String, dynamic> json) {
    final r = DemoReport(json['platform'], json['enhanced']);
    r.complete = json['complete'] == true;
    r.past = json['past'] == true;
    for (final row in json['signals'] as List) {
      r.record(row[0], row[1], row[2]);
    }
    return r;
  }
}
