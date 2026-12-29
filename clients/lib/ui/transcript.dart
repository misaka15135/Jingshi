import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import '../core/domain.dart';
import '../core/store.dart' show isJournalAudio, ExportAudio;
import '../device.dart';
import '../studio.dart';
import 'shared.dart';

class Transcript extends StatefulWidget {
  final Studio studio;
  final Meeting meeting;
  const Transcript(this.studio, this.meeting, {super.key});
  @override
  State<Transcript> createState() => _TranscriptState();
}

class _TranscriptState extends State<Transcript> {
  Studio get s => widget.studio;
  Meeting get m => widget.meeting;
  final search = TextEditingController();
  final scroll = ScrollController();
  final exports = GlobalKey();
  int page = 0,
      anchor = -1,
      frozen = -1,
      recentJump = 0,
      position = 0,
      speaking = -1;
  int? clipEnd;
  String find = '';
  bool searching = false,
      playing = false,
      opening = false,
      hidePerformance = false;
  AudioPlayer? audio;
  StreamSubscription<Duration>? _pos;
  StreamSubscription<PlayerState>? _state;
  bool get live => s.running;
  bool get fast => s.input == Input.fastFile && live;
  bool get wide => MediaQuery.sizeOf(context).width >= 890;
  bool? _validAudio;
  bool get audioReady =>
      !live &&
      m.length > 0 &&
      (_validAudio ??= isJournalAudio(s.shelf.audio(m)));
  Map<int, List<Clip>> _rows = {};
  int _lastClipCount = -1;
  @override
  void initState() {
    super.initState();
    recentJump = s.jump;
    if (s.searchAnchor != null) anchor = m.nearest(s.searchAnchor!);
    if (s.requested != null) anchor = indexOf(s.requested!);
    s.addListener(onChange);
  }

  void onChange() {
    if (!mounted || s.opened != m) return;
    if (s.jump != recentJump && s.requested != null) {
      recentJump = s.jump;
      focus(s.requested!);
    }
  }

  @override
  void dispose() {
    s.removeListener(onChange);
    _pos?.cancel();
    _state?.cancel();
    audio?.dispose();
    scroll.dispose();
    search.dispose();
    super.dispose();
  }

  int indexOf(Clip clip) => clip.row >= 0 && clip.row < m.lines.length
      ? clip.row
      : m.nearest(clip.at);
  void top() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) scroll.jumpTo(0);
    });
  }

  void focus(Clip clip) {
    setState(() {
      search.clear();
      find = '';
      searching = false;
      page = 0;
      anchor = indexOf(clip);
      _lastClipCount = -1;
      frozen = -1;
    });
    top();
  }

  void follow() {
    setState(() {
      anchor = -1;
      frozen = -1;
      page = 0;
      find = '';
      searching = false;
      search.clear();
    });
    top();
  }

  Future<void> stop() async {
    if (live &&
        !s.stopping &&
        await confirm(
          context,
          fast ? '结束文件处理？' : '结束聆听？',
          fast ? '只保留已经处理的部分。' : '录音、转写和重点将保存在本机。可以稍后回听或生成总结。',
          '结束并保存',
        )) {
      await s.end();
    }
  }

  Future<void> play({int? from, int? until}) async {
    if (!audioReady || opening) return;
    if (!isJournalAudio(s.shelf.audio(m))) {
      setState(() {
        _validAudio = false;
      });
      s.inform('原声已缺失或格式有变化，仍可查看转写。');
      return;
    }
    if (from == null && playing) {
      await audio?.pause();
      return;
    }
    try {
      if (audio == null) {
        setState(() {
          opening = true;
        });
        final player = audio = AudioPlayer();
        await player.setFilePath(s.shelf.audio(m).path);
        if (!mounted) return;
        _state = player.playerStateStream.listen((state) {
          if (mounted) {
            setState(() {
              playing =
                  state.playing &&
                  state.processingState != ProcessingState.completed;
            });
          }
        });
        _pos = player.positionStream.listen((time) {
          if (!mounted) return;
          final t = time.inMilliseconds;
          if (clipEnd != null && t >= clipEnd!) {
            clipEnd = null;
            unawaited(player.pause());
          }
          final row = m.nearest(t);
          if (t - position >= 125 || position > t || speaking != row) {
            setState(() {
              position = t;
              speaking = row;
            });
          }
        });
      }
      final player = audio!;
      final start = from ?? (position >= m.length - 80 ? 0 : position);
      if (from != null || start == 0) clipEnd = until;
      await player.seek(Duration(milliseconds: start.clamp(0, m.length)));
      unawaited(
        player.play().catchError((Object e) {
          s.inform('回听中断 · ${explain(e)}');
        }),
      );
    } catch (e) {
      await audio?.dispose();
      audio = null;
      s.inform('无法播放原声 · ${explain(e)}');
    } finally {
      if (mounted) {
        setState(() {
          opening = false;
        });
      }
    }
  }

  Future<void> share() async {
    if (live || s.exporting) return;
    try {
      final exists = audioReady,
          withClips = m.clips.any((c) => c.end > c.start);
      final choice = await showDialog<ExportAudio>(
        context: context,
        builder: (ctx) {
          Widget pick(
            ExportAudio kind,
            IconData icon,
            String title,
            String hint,
          ) => SimpleDialogOption(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
            onPressed: () => Navigator.pop(ctx, kind),
            child: Row(
              children: [
                Icon(icon, color: teal, size: 23),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: ink,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(hint, style: noteStyle),
                    ],
                  ),
                ),
              ],
            ),
          );
          return SimpleDialog(
            title: const Text('导出资料'),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(22, 0, 22, 8),
                child: Text(
                  '每份 ZIP 都含转写、课程名、时间线和已有总结。分享前请核对个人信息。',
                  style: noteStyle,
                ),
              ),
              if (exists && withClips)
                pick(
                  ExportAudio.clips,
                  Icons.bookmarks_outlined,
                  '只附重点原声',
                  '仅包含已标记片段的音频',
                ),
              pick(
                ExportAudio.text,
                Icons.description_outlined,
                '只导出文字',
                '保留字幕和重点，移除全部音频',
              ),
              if (exists)
                pick(
                  ExportAudio.full,
                  Icons.graphic_eq,
                  '附上完整录音',
                  withClips ? '包含整场录音和每段重点原声' : '包含这次会话的完整录音',
                ),
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                ),
              ),
            ],
          );
        },
      );
      if (!mounted || choice == null || live) return;
      final file = await s.bundle(m, choice);
      if (!mounted) return;
      if (Platform.isMacOS) {
        final where = await getSaveLocation(
          suggestedName: p.basename(file.path),
          acceptedTypeGroups: const [
            XTypeGroup(
              label: 'ZIP',
              extensions: ['zip'],
              uniformTypeIdentifiers: ['public.zip-archive'],
            ),
          ],
        );
        if (where == null) return;
        await file.copy(where.path);
        s.inform('已导出压缩包');
      } else {
        final box = exports.currentContext?.findRenderObject() as RenderBox?;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: 'application/zip')],
            sharePositionOrigin: box != null
                ? box.localToGlobal(Offset.zero) & box.size
                : null,
          ),
        );
      }
    } catch (e) {
      s.inform('导出失败 · ${explain(e)}');
    }
  }

  Future<void> changeTranscript() async {
    if (s.busy || s.exporting) return;
    final current = m.refined;
    final available = s.shelf.lines(m, refined: !current).existsSync();
    if (!available &&
        !current &&
        !await confirm(
          context,
          '用长片段重新识别？',
          '全程在本机处理，耗时取决于录音时长。请保持应用在前台。精校稿可能仍有误，可随时切回初稿。两版共用录音和原始重点，各自保留手动生成的小结。',
          '开始精校',
        )) {
      return;
    }
    if (!mounted) return;
    final at = anchor >= 0 && anchor < m.lines.length
        ? m.lines[anchor].start
        : null;
    await audio?.pause();
    if (!mounted) return;
    await s.refine();
    if (!mounted || current == m.refined) return;
    setState(() {
      _lastClipCount = -1;
      page = 0;
      anchor = at == null ? -1 : m.nearest(at);
      speaking = -1;
      frozen = -1;
      find = '';
      searching = false;
      search.clear();
    });
    top();
  }

  Widget revisionView() {
    final fraction = s.revisionProgress!;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(s.cancel());
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Panel(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Brand(size: 42),
                      h20,
                      Text(s.stage, style: heading),
                      h8,
                      Text(
                        m.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: noteStyle,
                      ),
                      h20,
                      LinearProgressIndicator(
                        value: fraction == 0 ? null : fraction,
                      ),
                      h8,
                      Text(
                        '${clock((m.length * fraction).round())} / ${clock(m.length)}   ·   ${(fraction * 100).floor()}%',
                        style: tiny,
                      ),
                      h14,
                      const Text('离线处理，请保持应用在前台。取消不影响录音或初稿。', style: noteStyle),
                      h14,
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: s.cancelling ? null : s.cancel,
                          child: const Text('取消精校'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> report() async {
    final r = m.demo;
    if (r == null || live) return;
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
        title: const Text('这台设备的演示结果', style: titleStyle),
        content: SizedBox(
          width: 395,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(r.model, style: tiny),
              h14,
              Text(
                r.headline,
                style: titleStyle.copyWith(color: r.passed ? teal : ink),
              ),
              h14,
              for (final item in r.results)
                Padding(
                  padding: const EdgeInsets.only(bottom: 11),
                  child: Row(
                    children: [
                      Icon(
                        item.onTime
                            ? Icons.check_circle_outline_rounded
                            : Icons.info_outline_rounded,
                        color: item.onTime ? teal : coral,
                        size: 17,
                      ),
                      w8,
                      Expanded(child: Text(item.title, style: noteStyle)),
                      w8,
                      Flexible(
                        child: Text(
                          item.detail,
                          style: tiny.copyWith(
                            color: item.onTime ? teal : coral,
                          ),
                          textAlign: TextAlign.right,
                        ),
                      ),
                    ],
                  ),
                ),
              Text('回顾上周签到 · ${r.past ? "仅标记" : "未按预期标记"}', style: noteStyle),
              if (r.extra > 0)
                Text(
                  '另有 ${r.extra} 次未匹配提醒',
                  style: noteStyle.copyWith(color: coral),
                ),
              const Divider(height: 27),
              const Text(
                '从样例标注到应用内创建提醒计时，扣除暂停。签到和点名的目标为 2 秒内，其他为 5 秒内。实际录课还受音质、系统通知设置和设备负载影响。',
                style: tiny,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: r.asText()));
              if (dialog.mounted) Navigator.pop(dialog);
              s.inform('已复制演示结果，不含你的其他录音');
            },
            child: const Text('复制结果'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (s.revisionProgress != null) return revisionView();
    final urgent = s.cards.isNotEmpty;
    final critical =
        m.issue.isNotEmpty ||
        s.quiet ||
        !s.backgroundOK ||
        live && s.active!.delay > 4800 && !fast;
    final short =
        !hidePerformance &&
        m.demo == null &&
        (live
            ? s.active!.throttled
            : m.reducedContext &&
                  !m.refined &&
                  audioReady &&
                  !s.shelf.lines(m, refined: true).existsSync());
    final narrow = MediaQuery.sizeOf(context).width < 365;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (searching || anchor >= 0) {
          follow();
          return;
        }
        if (live) {
          unawaited(stop());
        } else {
          s.leave();
        }
      },
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, space) {
              final compact = space.maxHeight < 520;
              return Column(
                children: [
                  if (!compact || !searching)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        wide ? 28 : 12,
                        5,
                        wide ? 22 : 10,
                        4,
                      ),
                      child: Row(
                        children: [
                          if (!live)
                            IconButton(
                              tooltip: '返回',
                              onPressed: s.exporting ? null : s.leave,
                              icon: const Icon(Icons.arrow_back_rounded),
                            )
                          else ...[
                            const Brand(size: 29),
                            w8,
                          ],
                          Expanded(
                            child: Text(
                              m.name,
                              style: heading.copyWith(
                                fontSize: narrow ? 16 : 18,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (live && urgent && !wide && space.maxHeight <= 700)
                            Text(clock(m.length), style: tiny),
                          if (live)
                            TextButton(
                              onPressed: s.stopping ? null : stop,
                              style: TextButton.styleFrom(
                                foregroundColor: coral,
                              ),
                              child: Text(
                                s.stopping ? '收尾中' : '结束',
                                key: const Key('end'),
                              ),
                            )
                          else ...[
                            if (m.demo != null)
                              TextButton(
                                onPressed: report,
                                child: const Text('演示报告'),
                              )
                            else if (m.source != Input.fastFile.title &&
                                (audioReady ||
                                    s.shelf
                                        .lines(m, refined: !m.refined)
                                        .existsSync()))
                              TextButton(
                                onPressed: s.exporting
                                    ? null
                                    : changeTranscript,
                                child: Text(
                                  m.refined
                                      ? '看初稿'
                                      : s.shelf
                                            .lines(m, refined: true)
                                            .existsSync()
                                      ? '看精校稿'
                                      : '离线精校',
                                ),
                              ),
                            if (s.exporting)
                              const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            else
                              IconButton(
                                key: exports,
                                tooltip: '导出资料',
                                onPressed: share,
                                icon: const Icon(Icons.ios_share_rounded),
                              ),
                          ],
                        ],
                      ),
                    ),
                  if (!compact &&
                      (!urgent || wide || space.maxHeight > 700) &&
                      !searching)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        wide ? 28 : 16,
                        0,
                        wide ? 28 : 16,
                        10,
                      ),
                      child: live ? liveBar() : playerBar(),
                    ),
                  if (urgent)
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: wide ? 28 : 14),
                      child: searching
                          ? searchAlert(s.cards.first)
                          : alertCard(s.cards.first, compact: compact),
                    ),
                  if (!urgent && !compact && !searching && critical)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Notice(
                        m.issue.isNotEmpty
                            ? m.issue
                            : s.quiet
                            ? '连续 11 秒未收到明显声音，请检查音源或播放权限。'
                            : !s.backgroundOK
                            ? '未获通知权限，切到后台可能看不到提醒。'
                            : '识别落后约 ${s.active!.delay ~/ 1000} 秒，原声仍在保存。',
                        critical: true,
                      ),
                    ),
                  if (!urgent && !compact && !searching && !critical && short)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Notice(
                        live
                            ? '设备繁忙，已缩短回听窗口以优先提醒。原声仍完整保存。'
                            : '录音中曾缩短回听窗口。点「离线精校」可用更长的上下文重新转写。',
                        close: () => setState(() {
                          hidePerformance = true;
                        }),
                      ),
                    ),
                  Expanded(
                    child: wide
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(26, 0, 26, 12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 6,
                                  child: Column(
                                    children: [
                                      tools(),
                                      Expanded(child: timeline()),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 18),
                                Expanded(
                                  flex: 4,
                                  child: Column(
                                    children: [
                                      tabs(true),
                                      Expanded(
                                        child: page == 2
                                            ? digest()
                                            : highlights(),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          )
                        : Column(
                            children: [
                              if (!searching) tabs(false) else tools(),
                              Expanded(
                                child: switch (page) {
                                  1 => highlights(),
                                  2 => digest(),
                                  _ => timeline(),
                                },
                              ),
                            ],
                          ),
                  ),
                  if (live && !searching && !compact) controls(),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget liveBar() {
    final active = s.active!;
    final running = !s.paused && !s.stopping;
    final pct = s.total > 0
        ? (active.processed / s.total).clamp(0.0, 1.0)
        : null;
    return Panel(
      color: ink,
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 12),
      child: Column(
        children: [
          Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        s.paused ? Icons.pause_rounded : Icons.circle,
                        size: 10,
                        color: const Color(0xff8ce7c6),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        s.stopping
                            ? '正在完成转写'
                            : s.paused
                            ? '已暂停'
                            : s.input!.title,
                        style: tiny.copyWith(color: const Color(0xffb2eada)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    clock(fast ? active.processed : m.length),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontFeatures: tabular,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              h8,
              const SizedBox(width: 20),
              Expanded(child: Wave(active.levels, live: running)),
              if (pct != null) ...[
                w8,
                Text(
                  '/ ${clock(s.total)}',
                  style: tiny.copyWith(color: Colors.white70),
                ),
              ],
            ],
          ),
          if (pct != null) ...[
            h8,
            LinearProgressIndicator(
              value: pct,
              color: const Color(0xff97eed0),
              backgroundColor: const Color(0xff3d5767),
              minHeight: 3,
            ),
          ],
        ],
      ),
    );
  }

  Widget playerBar() => Panel(
    color: ink,
    padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
    child: Row(
      children: [
        IconButton(
          tooltip: playing ? '暂停回听' : '播放原声',
          onPressed: audioReady && !opening ? () => play() : null,
          icon: Icon(
            playing
                ? Icons.pause_circle_filled_rounded
                : Icons.play_circle_fill_rounded,
            color: Colors.white,
            size: 32,
          ),
        ),
        Text(clock(position), style: tiny.copyWith(color: Colors.white)),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: position.clamp(0, m.length).toDouble(),
              max: max(1, m.length).toDouble(),
              activeColor: const Color(0xff84dfc1),
              inactiveColor: const Color(0xff5e7282),
              onChanged: audioReady
                  ? (v) => setState(() {
                      position = v.round();
                    })
                  : null,
              onChangeEnd: (v) => play(from: v.round()),
            ),
          ),
        ),
        Text(clock(m.length), style: tiny.copyWith(color: Colors.white70)),
        IconButton(
          tooltip: '在这里标记',
          onPressed: () => addMark(position),
          icon: const Icon(
            Icons.bookmark_add_outlined,
            color: Colors.white,
            size: 21,
          ),
        ),
      ],
    ),
  );
  Widget searchAlert(Clip c) => Semantics(
    liveRegion: true,
    child: Material(
      color: blush,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              key: const Key('search-context'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => s.contextFor(c),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 7,
                  horizontal: 10,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        c.heading,
                        if (c.code.isNotEmpty) c.code,
                        '查看上下文',
                      ].join('  ·  '),
                      style: const TextStyle(
                        color: coral,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      c.quote,
                      style: noteStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '关闭本条提醒',
            onPressed: () => s.dismiss(c),
            icon: const Icon(Icons.close_rounded, color: coral, size: 19),
          ),
        ],
      ),
    ),
  );
  Widget alertCard(Clip c, {required bool compact}) => Semantics(
    liveRegion: true,
    child: Panel(
      color: blush,
      padding: const EdgeInsets.fromLTRB(14, 5, 5, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.notifications_active_outlined,
                color: coral,
                size: 19,
              ),
              w8,
              Expanded(
                child: Text(
                  c.heading,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: coral,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (c.code.isNotEmpty)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: min(240, MediaQuery.sizeOf(context).width * .42),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      c.code,
                      style: const TextStyle(
                        color: coral,
                        fontSize: 21,
                        fontFeatures: tabular,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2,
                      ),
                    ),
                  ),
                ),
              if (s.cards.length > 1)
                Text('  +${s.cards.length - 1}', style: tiny),
              IconButton(
                key: const Key('dismiss'),
                onPressed: () => s.dismiss(c),
                tooltip: '关闭本条提醒',
                icon: const Icon(Icons.close_rounded, color: coral, size: 21),
              ),
            ],
          ),
          if (!compact)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                c.quote,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, color: ink),
              ),
            ),
          Row(
            children: [
              Text(clock(c.at), style: tiny),
              const Spacer(),
              TextButton.icon(
                key: const Key('context'),
                onPressed: () => s.contextFor(c),
                label: const Text('立即查看上下文'),
                icon: const Icon(Icons.subject_rounded, size: 18),
                style: TextButton.styleFrom(foregroundColor: coral),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  void addMark([int? t]) {
    s.mark(t);
    s.inform('已标记 ${clock(t ?? m.length)}，保留前后各 8 秒');
  }

  Widget controls() => Padding(
    padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 8, wide ? 28 : 16, 12),
    child: Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: s.stopping || s.changing ? null : s.toggle,
            icon: Icon(
              s.paused ? Icons.play_arrow : Icons.pause_rounded,
              size: 20,
            ),
            label: Text(s.paused ? '继续' : '暂停'),
          ),
        ),
        if (!fast) ...[
          w8,
          Expanded(
            child: FilledButton.icon(
              key: const Key('mark'),
              onPressed: s.stopping ? null : () => addMark(),
              icon: const Icon(Icons.bookmark_add_outlined, size: 19),
              label: const Text('标记此处', style: TextStyle(fontSize: 15)),
            ),
          ),
        ],
      ],
    ),
  );

  Widget tabs(bool side) => Padding(
    padding: EdgeInsets.only(left: side ? 0 : 12, right: 8),
    child: Row(
      children: [
        if (!side)
          tab(
            0,
            live
                ? '实时原文'
                : m.refined
                ? '精校稿'
                : '转写原文',
          ),
        tab(1, '重点 ${m.clips.length}', selected: side ? page != 2 : null),
        if (!live) tab(2, '总结'),
        const Spacer(),
        if (!side)
          IconButton(
            tooltip: '搜索原文',
            onPressed: () => setState(() {
              searching = true;
              page = 0;
              anchor = -1;
              frozen = -1;
            }),
            icon: const Icon(Icons.search_rounded, size: 21),
          ),
      ],
    ),
  );
  Widget tab(int id, String name, {bool? selected}) {
    final on = selected ?? page == id;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() {
        page = id;
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(width: 2, color: on ? teal : Colors.transparent),
          ),
        ),
        child: Text(
          name,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: on ? teal : muted,
            fontWeight: on ? FontWeight.w700 : FontWeight.w500,
            fontSize: 14,
          ),
        ),
      ),
    );
  }

  Widget tools() => searching
      ? Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  autofocus: true,
                  controller: search,
                  onChanged: (v) {
                    setState(() {
                      find = v.toLowerCase().trim();
                    });
                    top();
                  },
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '查找转写原文',
                  ),
                ),
              ),
              TextButton(onPressed: follow, child: const Text('取消')),
            ],
          ),
        )
      : Row(
          children: [
            Text(
              live
                  ? '实时原文'
                  : m.refined
                  ? '精校稿'
                  : '转写原文',
              style: titleStyle,
            ),
            w8,
            Text('${m.lines.length} 段', style: noteStyle),
            const Spacer(),
            IconButton(
              tooltip: '搜索原文',
              onPressed: () => setState(() {
                searching = true;
                anchor = -1;
                frozen = -1;
              }),
              icon: const Icon(Icons.search_rounded),
            ),
          ],
        );
  Widget timeline() {
    final rows = m.lines;
    if (_lastClipCount != m.clips.length ||
        live &&
            _rows.values.any(
              (a) => a.any((c) => !(_rows[c.row]?.contains(c) ?? false)),
            )) {
      _lastClipCount = m.clips.length;
      _rows = {};
      for (final c in m.clips) {
        _rows.putIfAbsent(c.row, () => []).add(c);
      }
    }
    final matches = find.isEmpty
        ? null
        : [
            for (int i = 0; i < rows.length; i++)
              if (rows[i].text.toLowerCase().contains(find)) i,
          ];
    final begin = anchor < 0 || matches != null ? 0 : max(0, anchor - 2);
    final end = frozen >= 0 ? min(rows.length, frozen) : rows.length;
    final count = matches?.length ?? max(0, end - begin);
    final reverse = live && anchor < 0 && matches == null && !searching;
    final showPreview =
        reverse && frozen < 0 && (s.active?.preview.isNotEmpty ?? false);
    final add = showPreview || begin > 0;
    if (count == 0 && !add) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                matches != null
                    ? Icons.search_off_outlined
                    : Icons.graphic_eq_rounded,
                size: 37,
                color: teal,
              ),
              h8,
              Text(
                matches != null
                    ? '没有找到相关原文'
                    : live
                    ? (s.paused ? '已暂停' : '正在等待语音…')
                    : '这段录音没有转写内容',
                style: noteStyle,
              ),
            ],
          ),
        ),
      );
    }
    final pad = wide ? 0.0 : 14.0;
    return Stack(
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (n) {
              if (reverse &&
                  scroll.hasClients &&
                  scroll.position.pixels > 42 &&
                  frozen < 0 &&
                  n.dragDetails != null) {
                setState(() {
                  frozen = rows.length;
                });
              }
              return false;
            },
            child: ListView.builder(
              controller: scroll,
              reverse: reverse,
              shrinkWrap: reverse && count < 12,
              padding: EdgeInsets.fromLTRB(
                pad,
                10,
                pad,
                anchor >= 0 || frozen >= 0 ? 72 : 14,
              ),
              itemCount: count + (add ? 1 : 0),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemBuilder: (context, i) {
                if (add && i == 0) {
                  if (showPreview) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
                      child: Text(
                        '${s.active!.preview} …',
                        style: const TextStyle(
                          fontSize: 16,
                          color: muted,
                          height: 1.6,
                        ),
                      ),
                    );
                  }
                  return TextButton(
                    onPressed: () => setState(() {
                      anchor = max(0, anchor - 12);
                    }),
                    child: const Text('查看更早原文'),
                  );
                }
                final relative = i - (add ? 1 : 0);
                final index =
                    matches?[relative] ??
                    (reverse ? end - 1 - relative : begin + relative);
                return transcriptLine(rows[index], index);
              },
            ),
          ),
        ),
        if (frozen >= 0 || anchor >= 0)
          Positioned(
            bottom: 10,
            right: 16,
            child: FilledButton.icon(
              onPressed: follow,
              icon: Icon(
                live ? Icons.south_rounded : Icons.vertical_align_top_rounded,
                size: 16,
              ),
              label: Text(
                live ? '回到实时' : '全部原文',
                style: const TextStyle(fontSize: 13),
              ),
              style: FilledButton.styleFrom(
                minimumSize: const Size(92, 38),
                elevation: 3,
              ),
            ),
          ),
      ],
    );
  }

  Widget transcriptLine(Line row, int index) {
    final tags = _rows[index] ?? const <Clip>[];
    final selected = index == anchor || index == speaking;
    final hot = tags.any((c) => !c.quiet);
    final color = selected
        ? mint
        : hot
        ? blush
        : Colors.white;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Material(
        color: color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13),
          side: BorderSide(
            color: selected
                ? teal
                : color == Colors.white
                ? edge
                : Colors.transparent,
            width: .8,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: matchesAction(row, index),
          onLongPress: () async {
            await Clipboard.setData(ClipboardData(text: row.text));
            s.inform('已复制此段原文');
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  children: [
                    Text(
                      clock(row.start),
                      style: tiny.copyWith(
                        color: selected ? teal : muted,
                        height: 1.85,
                      ),
                    ),
                    if (!live)
                      Icon(
                        speaking == index && playing
                            ? Icons.volume_up_rounded
                            : Icons.play_arrow_rounded,
                        size: 16,
                        color: teal,
                      ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (tags.isNotEmpty) ...[
                        Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            for (final t in tags) Tag(t.heading, hot: !t.quiet),
                          ],
                        ),
                        const SizedBox(height: 6),
                      ],
                      highlight(row.text),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  VoidCallback? matchesAction(Line row, int index) {
    if (find.isNotEmpty) {
      return () {
        setState(() {
          anchor = index;
          searching = false;
          find = '';
          search.clear();
        });
        top();
      };
    }
    if (live || !audioReady) return null;
    return () => play(from: max(0, row.start - 260));
  }

  Widget highlight(String text) {
    const style = TextStyle(fontSize: 16, height: 1.58, color: ink);
    final fragments = <InlineSpan>[];
    final ranges = find.isNotEmpty
        ? RegExp(RegExp.escape(find), caseSensitive: false)
        : RegExp(
            r'\b\d{3,12}\b|签到|扫(?:一个|个|一下)?码|考试重点|期末|回答|截止|submit|final exam',
            caseSensitive: false,
          );
    int off = 0;
    for (final m in ranges.allMatches(text)) {
      if (m.start > off) {
        fragments.add(TextSpan(text: text.substring(off, m.start)));
      }
      fragments.add(
        TextSpan(
          text: m[0],
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: find.isNotEmpty ? ink : teal,
            backgroundColor: find.isNotEmpty ? const Color(0xffffe7aa) : null,
          ),
        ),
      );
      off = m.end;
    }
    if (off < text.length) fragments.add(TextSpan(text: text.substring(off)));
    return Text.rich(TextSpan(children: fragments), style: style);
  }

  Widget highlights() {
    final cards = live ? m.clips.reversed.toList() : m.clips;
    if (cards.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(18),
          child: Text('尚无重点标记', style: noteStyle),
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(wide ? 0 : 14, 10, wide ? 0 : 14, 20),
      itemCount: cards.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final clip = cards[index];
        final related = m.plan.deck?.suggest(clip.quote) ?? '';
        return Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Tag(
                      clip.heading,
                      hot: !clip.quiet,
                      icon: labelIcon(clip.label),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${clock(clip.start)} – ${clock(min(clip.end, m.length))}',
                    style: tiny,
                  ),
                ],
              ),
              h8,
              Text(
                clip.quote,
                style: const TextStyle(fontSize: 15, height: 1.55),
              ),
              if (related.isNotEmpty) ...[
                h8,
                Text(related, style: tiny.copyWith(color: teal)),
              ],
              const SizedBox(height: 4),
              Wrap(
                spacing: 5,
                children: [
                  TextButton.icon(
                    onPressed: () => focus(clip),
                    label: const Text('看上下文'),
                    icon: const Icon(Icons.subject, size: 17),
                  ),
                  if (!live &&
                      m.digest.isEmpty &&
                      clip.note.isEmpty &&
                      m.lines.isNotEmpty)
                    TextButton.icon(
                      onPressed: s.exporting
                          ? null
                          : () => s.summarize(clip: clip),
                      label: const Text('生成小结'),
                      icon: const Icon(Icons.notes_rounded, size: 17),
                    ),
                  if (audioReady)
                    TextButton.icon(
                      onPressed: () => play(from: clip.start, until: clip.end),
                      label: const Text('回听片段'),
                      icon: const Icon(Icons.headphones_outlined, size: 17),
                    ),
                ],
              ),
              if (clip.note.isNotEmpty || m.digest.isNotEmpty) ...[
                const Divider(),
                h8,
                const Text('片段摘录', style: tiny),
                h8,
                SelectableText(
                  clip.note.isNotEmpty ? clip.note : m.extract(clip: clip),
                  style: noteStyle,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget digest() {
    if (m.digest.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.notes_rounded, color: teal, size: 40),
              h14,
              const Text('整理本次聆听', style: titleStyle),
              h8,
              const Text(
                '本地提取行动事项、重点和各片段关键原句，附上原声时间。',
                style: noteStyle,
                textAlign: TextAlign.center,
              ),
              h20,
              FilledButton(
                onPressed: m.lines.isEmpty ? null : s.summarize,
                child: const Text('生成总结'),
              ),
            ],
          ),
        ),
      );
    }
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(wide ? 0 : 14, 10, wide ? 0 : 14, 22),
      child: Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Tag('本地原文摘录'),
                const Spacer(),
                IconButton(
                  tooltip: '复制总结',
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: m.digest));
                    s.inform('总结已复制');
                  },
                  icon: const Icon(Icons.content_copy_outlined, size: 19),
                ),
              ],
            ),
            SelectableText(
              m.digest,
              style: const TextStyle(fontSize: 15, height: 1.7),
            ),
          ],
        ),
      ),
    );
  }
}
