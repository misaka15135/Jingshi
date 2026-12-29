import 'dart:async';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../core/domain.dart' hide Clip;
import '../core/course.dart';
import '../device.dart';
import '../studio.dart';
import 'shared.dart';

class Home extends StatefulWidget {
  final Studio s;
  const Home(this.s, {super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  Studio get s => widget.s;
  late Plan plan;
  late final title = TextEditingController(),
      names = TextEditingController(),
      terms = TextEditingController(),
      custom = TextEditingController(),
      query = TextEditingController();
  int page = 0;
  Input mode = Input.microphone;
  bool options = false, simulate = false, readingDeck = false;
  bool get importing => mode == Input.fastFile;
  final scroll = ScrollController();
  Timer? searchTimer;
  bool searching = false, workerBusy = false;
  int searchVersion = 0;
  Map<String, Line> matches = {};
  void searchChanged(String value) {
    searchTimer?.cancel();
    final token = ++searchVersion;
    setState(() {
      matches = {};
      searching = value.trim().isNotEmpty;
    });
    if (searching) {
      searchTimer = Timer(
        const Duration(milliseconds: 220),
        () => findText(token),
      );
    }
  }

  Future<void> findText(int token) async {
    if (!mounted || token != searchVersion || workerBusy) return;
    workerBusy = true;
    try {
      final found = await s.shelf.lookup(
        s.library.map((m) => m.id),
        query.text,
        refined: {
          for (final m in s.library)
            if (m.refined) m.id,
        },
      );
      if (mounted && token == searchVersion) {
        setState(() {
          matches = found;
          searching = false;
        });
      }
    } catch (e) {
      if (mounted && token == searchVersion) {
        setState(() {
          searching = false;
        });
        s.inform('原文检索未完成 · ${explain(e)}');
      }
    } finally {
      workerBusy = false;
      if (mounted &&
          searching &&
          token != searchVersion &&
          searchTimer?.isActive != true) {
        unawaited(findText(searchVersion));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    load(s.prefs.plan);
  }

  void load(Plan picked) {
    plan = Plan.fromJson(picked.toJson());
    title.text = plan.title;
    names.text = plan.names;
    terms.text = plan.terms;
    custom.text = plan.custom;
    options = plan.terms.isNotEmpty || plan.deck != null;
  }

  @override
  void dispose() {
    searchTimer?.cancel();
    for (final c in [title, names, terms, custom, query]) {
      c.dispose();
    }
    scroll.dispose();
    super.dispose();
  }

  void change(int i) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      page = i;
    });
  }

  void choose(Plan chosen) => setState(() {
    load(chosen);
    page = 0;
  });
  Future<void> start() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (s.busy) return;
    if (importing) {
      try {
        final selected = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(
              label: '音视频',
              extensions: [
                'wav',
                'mp3',
                'm4a',
                'mp4',
                'mov',
                'aac',
                'flac',
                'webm',
                'mkv',
                'ogg',
              ],
              mimeTypes: ['audio/*', 'video/*'],
              uniformTypeIdentifiers: ['public.audio', 'public.movie'],
            ),
          ],
        );
        if (selected == null || !mounted) return;
        if (plan.title.trim().isEmpty) {
          title.text = plan.title = p.basenameWithoutExtension(selected.name);
        }
        await s.begin(
          plan,
          simulate ? Input.simulate : Input.fastFile,
          media: selected.path,
        );
      } catch (e) {
        s.inform(explain(e));
      }
    } else {
      await s.begin(plan, mode);
    }
  }

  Future<void> attachDeck() async {
    if (readingDeck) return;
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '课件',
            extensions: ['pptx'],
            mimeTypes: [
              'application/vnd.openxmlformats-officedocument.presentationml.presentation',
            ],
            uniformTypeIdentifiers: [
              'org.openxmlformats.presentationml.presentation',
            ],
          ),
        ],
      );
      if (file == null || !mounted) return;
      setState(() {
        readingDeck = true;
      });
      final deck = await Deck.load(file.path, file.name);
      if (!mounted) return;
      setState(() {
        plan.deck = deck;
        if (title.text.trim().isEmpty) {
          title.text = plan.title = p.basenameWithoutExtension(file.name);
        }
      });
      if (deck.pages.isEmpty) s.inform('未读到幻灯片文字，已使用文件名提取术语。');
    } catch (_) {
      s.inform('课件读取失败。请选择未加密的 PPTX 文件。');
    } finally {
      if (mounted) {
        setState(() {
          readingDeck = false;
        });
      }
    }
  }

  void demo() async {
    final ok = await confirm(
      context,
      '试一段双语课堂',
      '将播放 32 秒样例音频，演示签到码、点名和考试提醒。结束后可查看本机提醒用时。不会开启麦克风，样例可从历史删除。',
      '播放演示',
    );
    if (ok && mounted) await s.begin(plan, Input.demo);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final wide = MediaQuery.sizeOf(context).width >= 820;
      final destinations = [
        (Icons.graphic_eq_rounded, '聆听'),
        (Icons.history_rounded, '历史'),
        (Icons.tune_rounded, '设置'),
      ];
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              wide ? 32 : 20,
              12,
              wide ? 32 : 14,
              10,
            ),
            child: Row(
              children: [
                if (!wide && page == 0) ...[
                  const Brand(size: 33),
                  const SizedBox(width: 10),
                ],
                Text(
                  page == 0
                      ? (wide ? '新建聆听' : '精拾')
                      : page == 1
                      ? '录音历史'
                      : '设置',
                  style: heading.copyWith(fontSize: 23),
                ),
                const Spacer(),
                if (page == 0)
                  TextButton.icon(
                    key: const Key('demo'),
                    onPressed: demo,
                    icon: const Icon(
                      Icons.play_circle_outline_rounded,
                      size: 19,
                    ),
                    label: const Text('试用 32 秒'),
                  ),
                if (page == 1)
                  Text('${s.library.length} 条录音', style: noteStyle),
              ],
            ),
          ),
          Expanded(
            child: switch (page) {
              0 => setup(wide),
              1 => history(),
              _ => settings(),
            },
          ),
          if (page == 0) buttons(wide),
        ],
      );
      return Scaffold(
        body: SafeArea(
          bottom: wide,
          child: Row(
            children: [
              if (wide)
                Container(
                  width: 198,
                  color: Colors.white,
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Row(
                        children: [
                          w8,
                          Brand(),
                          SizedBox(width: 12),
                          Text('精拾', style: heading),
                        ],
                      ),
                      h28,
                      for (final (i, item) in destinations.indexed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: i == page ? mint : Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            clipBehavior: Clip.antiAlias,
                            child: ListTile(
                              leading: Icon(
                                item.$1,
                                color: i == page ? teal : muted,
                              ),
                              title: Text(
                                item.$2,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: i == page ? teal : ink,
                                  fontWeight: i == page
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                              onTap: () => change(i),
                            ),
                          ),
                        ),
                      const Spacer(),
                      const Row(
                        children: [
                          w8,
                          Icon(
                            Icons.offline_bolt_outlined,
                            color: teal,
                            size: 19,
                          ),
                          w8,
                          Text('离线模型已内置', style: noteStyle),
                        ],
                      ),
                    ],
                  ),
                ),
              Expanded(child: content),
            ],
          ),
        ),
        bottomNavigationBar: wide
            ? null
            : DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: edge)),
                ),
                child: NavigationBar(
                  selectedIndex: page,
                  onDestinationSelected: change,
                  destinations: [
                    for (final item in destinations)
                      NavigationDestination(
                        icon: Icon(item.$1),
                        label: item.$2,
                      ),
                  ],
                ),
              ),
      );
    },
  );
  Widget buttons(bool wide) => Container(
    color: paper,
    padding: EdgeInsets.fromLTRB(
      wide ? 32 : 20,
      8,
      wide ? 32 : 20,
      wide ? 20 : 12,
    ),
    alignment: Alignment.center,
    height: wide ? 84 : 74,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 920),
      child: Row(
        children: [
          if (wide) ...[
            const Icon(Icons.lock_outline_rounded, size: 17, color: muted),
            w8,
            const Expanded(child: Text('录音与转写仅保存在本机', style: noteStyle)),
            w8,
          ],
          Expanded(
            flex: wide ? 1 : 2,
            child: FilledButton.icon(
              key: const Key('begin'),
              onPressed: readingDeck ? null : start,
              icon: Icon(
                importing
                    ? Icons.folder_open_rounded
                    : Icons.graphic_eq_rounded,
              ),
              label: Text(
                importing ? (simulate ? '选择文件并模拟参会' : '选择音视频并转写') : '开始聆听',
              ),
            ),
          ),
        ],
      ),
    ),
  );
  Widget setup(bool wide) {
    final chapters = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (s.warning.isNotEmpty) ...[
          Notice(
            s.warning,
            critical: true,
            close: () => setState(() {
              s.warning = '';
            }),
          ),
          h14,
        ],
        soundSource(),
        h20,
        Section(
          '课程或会议',
          end: s.prefs.courses.isEmpty
              ? null
              : PopupMenuButton<Plan>(
                  tooltip: '使用已保存的课程',
                  onSelected: choose,
                  itemBuilder: (context) => [
                    for (final p in s.prefs.courses)
                      PopupMenuItem(
                        value: p,
                        child: Text(
                          p.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  child: const Row(
                    children: [
                      Text('常用课程', style: TextStyle(fontSize: 13, color: teal)),
                      Icon(Icons.expand_more, size: 19, color: teal),
                    ],
                  ),
                ),
        ),
        h8,
        TextField(
          controller: title,
          key: const Key('course'),
          onChanged: (v) => setState(() {
            plan.title = v;
          }),
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            hintText: '输入课程名，例如语音识别',
            prefixIcon: const Icon(Icons.menu_book_rounded, size: 20),
            suffixIcon: PopupMenuButton<String>(
              tooltip: '选择课程',
              onSelected: (v) => setState(() {
                title.text = plan.title = v;
              }),
              itemBuilder: (_) => [
                for (final title in presets.keys)
                  PopupMenuItem(value: title, child: Text(title)),
              ],
            ),
          ),
        ),
        h14,
        const Section('主要语言'),
        h8,
        language(),
        h14,
        if (plan.selected.contains('点名回答')) ...[
          TextField(
            controller: names,
            key: const Key('name'),
            onChanged: (v) {
              plan.names = v;
            },
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              hintText: '你的姓名或称呼，可用逗号分隔',
              prefixIcon: Icon(Icons.person_outline_rounded, size: 21),
            ),
          ),
          h8,
          const Text('留空时，疑似请人回答也会提醒。', style: tiny),
        ],
        const SizedBox(height: 5),
        InkWell(
          onTap: () => setState(() {
            options = !options;
          }),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.auto_stories_outlined, size: 18, color: teal),
                w8,
                Expanded(
                  child: Text(
                    plan.hints.isEmpty
                        ? '关联课件与术语'
                        : '课件与术语  ·  ${plan.hints.length} 个词',
                    style: const TextStyle(
                      color: teal,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  options ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                  color: teal,
                ),
              ],
            ),
          ),
        ),
        if (options) ...[
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: readingDeck ? null : attachDeck,
                  icon: const Icon(Icons.attach_file_rounded, size: 17),
                  label: Text(
                    readingDeck ? '正在提取术语…' : plan.deck?.name ?? '关联 PPTX 课件',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (plan.deck != null)
                IconButton(
                  tooltip: '取消关联',
                  onPressed: () => setState(() {
                    plan.deck = null;
                  }),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
            ],
          ),
          h8,
          if (plan.hints.isNotEmpty) ...[
            Text(plan.hints.join('  ·  '), style: noteStyle),
            h8,
          ],
          TextField(
            controller: terms,
            onChanged: (v) => setState(() {
              plan.terms = v;
            }),
            decoration: const InputDecoration(hintText: '例如 CTC、Word2Vec、梅尔频谱'),
            minLines: 1,
            maxLines: 4,
          ),
          h8,
          const Text('支持的设备会用术语筛选语音候选词，并统一英文写法。', style: tiny),
        ],
      ],
    );
    final watch = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Section('重点关注', hint: '可多选'),
        const SizedBox(height: 11),
        LayoutBuilder(
          builder: (context, space) {
            final count = space.maxWidth >= 530 ? 3 : 2;
            final width = (space.maxWidth - 10 * (count - 1)) / count;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final label in labels)
                  SizedBox(width: width, child: interest(label)),
              ],
            );
          },
        ),
        h14,
        Panel(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '提取课堂知识点',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text('标记概念、推导和例题，不弹窗。', style: tiny),
                  ],
                ),
              ),
              Switch(
                value: plan.study,
                onChanged: (v) => setState(() {
                  plan.study = v;
                }),
              ),
            ],
          ),
        ),
        h20,
        const Section('补充提醒', hint: '选填'),
        h8,
        TextField(
          controller: custom,
          key: const Key('custom'),
          onChanged: (v) {
            plan.custom = v;
          },
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(hintText: '说到这些词时提醒我，例如实验分组、答辩时间'),
        ),
        h8,
        const Text('多个词用逗号或换行分开。课程设置会在开始后保留。', style: tiny),
        if (!wide) ...[
          h20,
          const Row(
            children: [
              Icon(Icons.lock_outline_rounded, size: 15, color: muted),
              w8,
              Expanded(child: Text('全程本地处理，请在获得许可后录音。', style: tiny)),
            ],
          ),
        ],
      ],
    );
    return SingleChildScrollView(
      controller: scroll,
      padding: EdgeInsets.fromLTRB(wide ? 32 : 20, 3, wide ? 32 : 20, 18),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: chapters),
                    const SizedBox(width: 30),
                    Expanded(child: watch),
                  ],
                )
              : Column(children: [chapters, h14, watch]),
        ),
      ),
    );
  }

  Widget soundSource() {
    final choices = [
      (Input.microphone, Icons.mic_none_rounded, '麦克风'),
      if (s.system) (Input.system, Icons.speaker_outlined, '系统声音'),
      (Input.fastFile, Icons.folder_open_rounded, '导入文件'),
    ];
    return Panel(
      color: ink,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Text(
                '声音来源',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Spacer(),
              Icon(
                Icons.offline_bolt_outlined,
                color: Color(0xffa4e6cf),
                size: 16,
              ),
              SizedBox(width: 5),
              Text(
                '离线识别',
                style: TextStyle(color: Color(0xffa4e6cf), fontSize: 12),
              ),
            ],
          ),
          h14,
          Row(
            children: [
              for (final (i, item) in choices.indexed) ...[
                if (i != 0) const SizedBox(width: 6),
                Expanded(
                  child: Semantics(
                    selected: mode == item.$1,
                    button: true,
                    child: Material(
                      borderRadius: BorderRadius.circular(11),
                      clipBehavior: Clip.antiAlias,
                      color: mode == item.$1 ? mint : const Color(0xff2a4659),
                      child: InkWell(
                        key: Key(item.$1.name),
                        onTap: () => setState(() {
                          mode = item.$1;
                        }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 12,
                            horizontal: 3,
                          ),
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 5,
                            children: [
                              Icon(
                                item.$2,
                                size: 18,
                                color: mode == item.$1 ? teal : Colors.white,
                              ),
                              Text(
                                item.$3,
                                style: TextStyle(
                                  color: mode == item.$1 ? teal : Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 11),
          if (importing)
            Row(
              children: [
                Expanded(
                  child: Text(
                    simulate ? '按原速播放，遇到重点实时提醒。' : '快速转写并标记重点，结束后可生成总结。',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  '模拟参会',
                  style: TextStyle(color: Colors.white, fontSize: 12),
                ),
                Switch(
                  value: simulate,
                  onChanged: (v) => setState(() {
                    simulate = v;
                  }),
                ),
              ],
            )
          else
            Text(
              mode == Input.microphone
                  ? '适合线下课堂和会议，开始后采集周围的声音。'
                  : '只录播放声。部分应用不允许采集，开始后请检查声波。',
              style: const TextStyle(
                color: Color(0xffc7d6df),
                fontSize: 12,
                height: 1.45,
              ),
            ),
        ],
      ),
    );
  }

  Widget language() => Row(
    children: [
      for (final (i, item) in [
        ('', '中英混合'),
        ('zh', '中文'),
        ('en', '英语'),
      ].indexed) ...[
        if (i > 0) w8,
        Expanded(
          child: Material(
            color: plan.language == item.$1 ? mint : Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(11),
              side: BorderSide(color: plan.language == item.$1 ? teal : edge),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => setState(() {
                plan.language = item.$1;
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: Text(
                    item.$2,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: plan.language == item.$1
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: plan.language == item.$1 ? teal : muted,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ],
  );
  Widget interest(String label) {
    final checked = plan.selected.contains(label);
    return Semantics(
      checked: checked,
      child: Material(
        color: checked ? mint : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: checked ? const Color(0xff98cfc2) : edge),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setState(() {
            checked ? plan.selected.remove(label) : plan.selected.add(label);
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
            child: Row(
              children: [
                Icon(labelIcon(label), color: checked ? teal : muted, size: 19),
                w8,
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: checked ? teal : ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(
                  checked ? Icons.check_circle_rounded : Icons.circle_outlined,
                  size: 17,
                  color: checked ? teal : const Color(0xffb8c4cc),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget history() {
    final term = query.text.trim().toLowerCase();
    final entries = s.library.where((m) {
      return term.isEmpty ||
          m.name.toLowerCase().contains(term) ||
          matches.containsKey(m.id) ||
          m.clips.any(
            (c) =>
                c.label.toLowerCase().contains(term) ||
                c.quote.toLowerCase().contains(term),
          );
    }).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 12),
              child: TextField(
                controller: query,
                onChanged: searchChanged,
                decoration: InputDecoration(
                  hintText: '搜索课程、标签或转写原文',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: term.isNotEmpty
                      ? IconButton(
                          onPressed: () {
                            query.clear();
                            searchChanged('');
                          },
                          tooltip: '清空',
                          icon: const Icon(Icons.close),
                        )
                      : null,
                ),
              ),
            ),
            if (searching) const LinearProgressIndicator(minHeight: 2),
            if (entries.isEmpty)
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.history_rounded, size: 50, color: muted),
                      h14,
                      Text(
                        term.isEmpty
                            ? '还没有录音'
                            : searching
                            ? '正在检索转写…'
                            : '没有找到相关记录',
                        style: titleStyle,
                      ),
                      h8,
                      if (term.isEmpty)
                        TextButton.icon(
                          onPressed: demo,
                          icon: const Icon(Icons.play_circle_outline),
                          label: const Text('先体验一段双语课堂'),
                        ),
                    ],
                  ),
                ),
              )
            else
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 20),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final m = entries[i];
                    final excerpt = matches[m.id];
                    final tags = m.clips.map((c) => c.heading).toSet().take(3);
                    return Material(
                      color: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(17),
                        side: const BorderSide(color: edge),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => s.review(m, at: excerpt?.start),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 8, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      m.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: titleStyle,
                                    ),
                                  ),
                                  PopupMenuButton<String>(
                                    tooltip: '录音选项',
                                    onSelected: (value) async {
                                      if (value == 'reuse') {
                                        choose(m.plan);
                                        return;
                                      }
                                      if (await confirm(
                                        context,
                                        '删除这次录音？',
                                        '录音、转写和所有重点将一起删除，无法恢复。',
                                        '删除',
                                        destructive: true,
                                      )) {
                                        s.erase(m);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                        value: 'reuse',
                                        child: Text('使用相同课程设置'),
                                      ),
                                      PopupMenuItem(
                                        value: 'delete',
                                        child: Text(
                                          '删除录音',
                                          style: TextStyle(color: coral),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              Text(
                                '${durationLabel(m)}  ·  ${m.source}',
                                style: noteStyle,
                              ),
                              if (excerpt != null) ...[
                                h8,
                                Text(
                                  '${clock(excerpt.start)}  ${excerpt.text}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              if (m.issue.isNotEmpty) ...[
                                h8,
                                Text(
                                  m.issue,
                                  style: tiny.copyWith(color: coral),
                                ),
                              ],
                              if (tags.isNotEmpty) ...[
                                h14,
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final tag in tags) Tag(tag),
                                    if (m.clips.length > tags.length)
                                      Text(
                                        '共 ${m.clips.length} 个重点',
                                        style: noteStyle,
                                      ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget settings() => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 4, 20, 26),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Section('隐私与存储'),
            h14,
            Panel(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  SwitchListTile(
                    value: s.prefs.privateAlerts,
                    title: const Text('通知隐藏原文', style: titleStyle),
                    subtitle: const Text(
                      '系统通知只显示标签，打开精拾查看详情。',
                      style: noteStyle,
                    ),
                    onChanged: (v) {
                      s.prefs.privateAlerts = v;
                      s.persist();
                    },
                  ),
                  const Divider(),
                  ListTile(
                    title: const Text('自动清理历史', style: titleStyle),
                    subtitle: const Text('按录制日期，在下次启动时清理。', style: noteStyle),
                    trailing: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        value: s.prefs.keepDays,
                        items: [
                          for (final d in [0, 7, 14, 30, 90, 180, 365])
                            DropdownMenuItem(
                              value: d,
                              child: Text(d == 0 ? '永久保留' : '$d 天'),
                            ),
                        ],
                        onChanged: (value) async {
                          if (value == null || value == s.prefs.keepDays) {
                            return;
                          }
                          if (value > 0 &&
                              !await confirm(
                                context,
                                '启用自动清理？',
                                '下次启动时，超过 $value 天的录音、原文和总结将被永久删除。',
                                '启用',
                              )) {
                            return;
                          }
                          s.prefs.keepDays = value;
                          s.persist();
                        },
                      ),
                    ),
                  ),
                  const Divider(),
                  ListTile(
                    title: const Text('已保存的课程设置', style: titleStyle),
                    subtitle: Text(
                      '${s.prefs.courses.length} 门 · 包含姓名、术语和关注项',
                      style: noteStyle,
                    ),
                    trailing: TextButton(
                      onPressed:
                          s.prefs.courses.isEmpty &&
                              s.prefs.plan.names.isEmpty &&
                              s.prefs.plan.custom.isEmpty
                          ? null
                          : () async {
                              if (await confirm(
                                context,
                                '清除课程设置？',
                                '新建页会恢复默认值，保留已有的录音历史。',
                                '清除',
                                destructive: true,
                              )) {
                                s.prefs.courses.clear();
                                s.prefs.plan = Plan();
                                load(s.prefs.plan);
                                s.persist();
                              }
                            },
                      child: const Text('清除'),
                    ),
                  ),
                ],
              ),
            ),
            h14,
            const Text(
              '录音约占 115 MB / 小时。删除应用可能一同移除本机资料，重要内容请先导出。',
              style: noteStyle,
            ),
            h28,
            const Section('使用说明'),
            h14,
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('提醒与回听', style: titleStyle),
                  h8,
                  Text(
                    Platform.isIOS
                        ? '开始前允许麦克风和通知。录音时可锁屏，系统通话可能暂停录音。导入文件时请保持应用在前台。'
                        : '开始前允许录音和通知。请检查音量条是否跳动，再切换到其他应用。系统通知被关闭时只能在应用内查看提醒。',
                    style: noteStyle,
                  ),
                  h14,
                  const Text(
                    '识别结果可能有误，姓名和数字请结合原声核对。请在获得许可后录音。',
                    style: noteStyle,
                  ),
                  h14,
                  const Divider(),
                  h14,
                  const Text('本地语音模型', style: titleStyle),
                  h8,
                  const Text(
                    'SenseVoiceSmall · FunAudioLLM / Alibaba Group\n由 sherpa-onnx 在设备上运行。',
                    style: noteStyle,
                  ),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () async {
                          final license = await rootBundle.loadString(
                            'assets/asr/NOTICE.txt',
                          );
                          if (mounted) {
                            showDialog<void>(
                              context: context,
                              builder: (c) => AlertDialog(
                                title: const Text('模型许可'),
                                content: SingleChildScrollView(
                                  child: SelectableText(
                                    license,
                                    style: noteStyle,
                                  ),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(c),
                                    child: const Text('关闭'),
                                  ),
                                ],
                              ),
                            );
                          }
                        },
                        child: const Text('模型许可'),
                      ),
                      TextButton(
                        onPressed: () => showLicensePage(
                          context: context,
                          applicationName: '精拾',
                          applicationVersion: '2.0.1',
                        ),
                        child: const Text('开源许可'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            h20,
            const Center(child: Text('精拾   2.0.1 · 本地版', style: tiny)),
          ],
        ),
      ),
    ),
  );
}
