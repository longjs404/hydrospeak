import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import '../speak/mistakes_page.dart' show mistakeCategory;
import '../speak/pron_page.dart' show loadContentJson;
import 'paraphrase_page.dart';
import 'summary_page.dart';
import 'text_feedback.dart';

const toneNames = {'formal': '正式', 'neutral': '得体', 'friendly': '轻松友好'};
const genreNames = {'email': '邮件', 'message': '消息'};

/// 写作工作室：按场景练写邮件和消息（先自己写，再看批改和范文）；帮我写（说中文，写成地道英文）；帮我改；
/// 读后写摘要、改写练习的入口。
class WritingStudioPage extends StatefulWidget {
  const WritingStudioPage({super.key, this.tab = 0});

  final int tab;

  @override
  State<WritingStudioPage> createState() => _WritingStudioPageState();
}

class _WritingStudioPageState extends State<WritingStudioPage> {
  late int tab = widget.tab;
  Map<String, dynamic>? content;

  @override
  void initState() {
    super.initState();
    loadContentJson('writing_tasks').then((c) {
      if (mounted) setState(() => content = c);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('写作')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, label: Text('练写'), icon: Icon(Icons.edit_note)),
              ButtonSegment(value: 1, label: Text('帮我写'), icon: Icon(Icons.auto_awesome)),
              ButtonSegment(value: 2, label: Text('帮我改'), icon: Icon(Icons.spellcheck)),
            ],
            selected: {tab},
            onSelectionChanged: (s) => setState(() => tab = s.first),
          ),
        ),
        Expanded(
          child: switch (tab) {
            1 => const _WriteForMe(),
            2 => const _Polish(),
            _ => _tasks(context, app),
          },
        ),
      ]),
    );
  }

  Widget _tasks(BuildContext context, AppState app) {
    final c = content;
    if (c == null) return const Center(child: CircularProgressIndicator());
    final cats = asMap(c['cats']);
    final tasks = [for (final t in asList(c['tasks'])) asMap(t)];
    final done = {for (final (id, _, _) in app.docs.all('writing')) id};
    return ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 24), children: [
      Row(children: [
        Expanded(
          child: Card(
            child: ListTile(
              leading: const Icon(Icons.summarize_outlined),
              title: const Text('读后写摘要'),
              subtitle: const Text('读一篇摘要，用自己的话写 3～5 句'),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SummaryPage())),
            ),
          ),
        ),
      ]),
      Card(
        child: ListTile(
          leading: const Icon(Icons.swap_horiz),
          title: const Text('改写练习'),
          subtitle: const Text('把论文里的句子换成自己的话（写论文不照抄）'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ParaphrasePage())),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
        child: Text('场景写作：先自己写，再看批改和范文。共 ${tasks.length} 个，已写过 ${tasks.where((t) => done.contains(asStr(t['id']))).length} 个。',
            style: Theme.of(context).textTheme.bodySmall),
      ),
      for (final cat in cats.entries) ...[
        SectionTitle(asStr(cat.value)),
        for (final t in tasks.where((t) => t['cat'] == cat.key))
          Card(
            child: ListTile(
              title: Text(asStr(t['title'])),
              subtitle: Text('写给${asStr(t['to'])} · ${genreNames[t['genre']] ?? ''} · ${toneNames[t['tone']] ?? ''}'),
              trailing: done.contains(asStr(t['id'])) ? Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary) : const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => WritingTaskPage(task: t))),
            ),
          ),
      ],
    ]);
  }
}

/// 一个写作任务：看情境和要点，自己写；提交后打分、改错、给范文；可以再写一遍。
class WritingTaskPage extends StatefulWidget {
  const WritingTaskPage({super.key, required this.task});

  final Map<String, dynamic> task;

  @override
  State<WritingTaskPage> createState() => _WritingTaskPageState();
}

class _WritingTaskPageState extends State<WritingTaskPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  Map<String, dynamic>? feedback;
  bool busy = false;

  Map<String, dynamic> get t => widget.task;
  String get id => asStr(t['id']);

  @override
  String get practiceKind => 'writing';

  @override
  String get practiceRef => id;

  @override
  void initState() {
    super.initState();
    final last = app.docs.get('writing', id);
    if (last != null) {
      input.text = asStr(last['text']);
      feedback = last['feedback'] == null ? null : asMap(last['feedback']);
    }
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final text = input.text.trim();
    if (text.isEmpty || busy) return;
    if (!app.llm.available) {
      showMessage(context, '先在设置里配置大模型，才能批改');
      return;
    }
    setState(() => busy = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(
            Prompts.writingTask(
              task: '${asStr(t['title'])}：${asStr(t['situation'])}（写给${asStr(t['to'])}，${genreNames[t['genre']] ?? ''}）',
              points: asList(t['points']).map(asStr).join('；'),
              tone: asStr(t['tone']),
              text: text,
            ),
            maxTokens: 3000));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) feedback = r;
    });
    if (r != null) {
      practiceItems++;
      app.docs.put('writing', id, {'text': text, 'feedback': r, 'ts': DateTime.now().millisecondsSinceEpoch});
      app.docs.record('writing', {'task': id, 'scores': asMap(r['scores'])});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final words = RegExp(r"[A-Za-z][A-Za-z'-]*").allMatches(input.text).length;
    return Scaffold(
      appBar: AppBar(title: Text(asStr(t['title']))),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('写给：${asStr(t['to'])} · ${genreNames[t['genre']] ?? ''} · 语气${toneNames[t['tone']] ?? ''}', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              Text(asStr(t['situation'])),
              const SizedBox(height: 6),
              Text('要写到：', style: theme.textTheme.labelLarge),
              for (final p in asList(t['points'])) Bullet(asStr(p)),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: input,
          minLines: 8,
          maxLines: 20,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: t['genre'] == 'email' ? 'Hi ...,\n\n...\n\nBest regards,\n...' : 'Hi ...',
            helperText: '$words 个词。先别查词典，写不出来的地方用最简单的说法。',
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          FilledButton.icon(
            onPressed: busy ? null : _submit,
            icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.fact_check_outlined),
            label: Text(feedback == null ? '提交批改' : '改好了，再批改一次'),
          ),
        ]),
        if (feedback != null) ...[
          const SizedBox(height: 8),
          TextFeedbackView(feedback: feedback!, modelLabel: '范文', source: {'task': id}),
        ],
      ]),
    );
  }
}

/// 帮我写：用中文说要写什么，选对象和语气，写成地道的英文邮件或消息。
class _WriteForMe extends StatefulWidget {
  const _WriteForMe();

  @override
  State<_WriteForMe> createState() => _WriteForMeState();
}

class _WriteForMeState extends State<_WriteForMe> {
  late final AppState app = appOf(context, listen: false);
  final intent = TextEditingController();
  String to = '导师';
  String tone = 'neutral';
  String genre = 'email';
  bool busy = false;
  Map<String, dynamic>? result;
  final Set<String> added = {};

  static const recipients = ['导师', '同事', '合作者', '行政或人事', '房东', '朋友', '陌生的教授', '客服'];

  @override
  void dispose() {
    intent.dispose();
    super.dispose();
  }

  Future<void> _write() async {
    if (intent.text.trim().isEmpty || busy) return;
    setState(() => busy = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(Prompts.writeFor(
            intent: intent.text.trim(), to: to, tone: toneNames[tone] ?? tone, genre: genreNames[genre] ?? genre)));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) result = r;
    });
    if (r != null) app.docs.record('write_for_me', {'to': to, 'genre': genre});
  }

  @override
  Widget build(BuildContext context) {
    final r = result;
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
      TextField(
        controller: intent,
        minLines: 3,
        maxLines: 8,
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          hintText: '用中文说想写什么，例如：跟导师说我下周二去开会，组会请假，PPT 会提前发给他',
        ),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        DropdownButton<String>(
          value: to,
          items: [for (final r in recipients) DropdownMenuItem(value: r, child: Text('写给$r'))],
          onChanged: (v) => setState(() => to = v ?? to),
        ),
        DropdownButton<String>(
          value: tone,
          items: [for (final e in toneNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() => tone = v ?? tone),
        ),
        DropdownButton<String>(
          value: genre,
          items: [for (final e in genreNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() => genre = v ?? genre),
        ),
        FilledButton(onPressed: busy ? null : _write, child: Text(busy ? '正在写…' : '写')),
      ]),
      if (r != null) ...[
        if (asStr(r['subject']).isNotEmpty) ...[
          const SectionTitle('主题'),
          SelectableText(asStr(r['subject']), style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
        const SectionTitle('正文'),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 4, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SelectableText(asStr(r['text'])),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                SpeakButton(asStr(r['text'])),
                IconButton(
                    tooltip: '复制',
                    icon: const Icon(Icons.copy, size: 20),
                    onPressed: () => copyText(context, [if (asStr(r['subject']).isNotEmpty) asStr(r['subject']), asStr(r['text'])].join('\n\n'))),
              ]),
            ]),
          ),
        ),
        if (asStr(r['alt']).isNotEmpty) ...[
          const SectionTitle('更短、更随意的版本'),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 4, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SelectableText(asStr(r['alt'])),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  IconButton(tooltip: '复制', icon: const Icon(Icons.copy, size: 20), onPressed: () => copyText(context, asStr(r['alt']))),
                ]),
              ]),
            ),
          ),
        ],
        if (asStr(r['note']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(asStr(r['note']), style: theme.textTheme.bodySmall)),
        if (asList(r['expressions']).isNotEmpty) ...[
          const SectionTitle('值得记住的表达'),
          for (final e in asList(r['expressions']).map(asMap))
            Card(
              child: ListTile(
                title: Text(asStr(e['en'])),
                subtitle: Text([asStr(e['zh']), asStr(e['note'])].where((s) => s.isNotEmpty).join(' · ')),
                trailing: IconButton(
                  tooltip: '加入卡片',
                  icon: Icon(added.contains(asStr(e['en'])) ? Icons.check : Icons.bookmark_add_outlined),
                  onPressed: added.contains(asStr(e['en']))
                      ? null
                      : () {
                          app.study.addCard(kind: 'phrase', front: asStr(e['zh']), back: asStr(e['en']), note: asStr(e['note']), source: const {'from': 'write_for_me'});
                          setState(() => added.add(asStr(e['en'])));
                        },
                ),
              ),
            ),
        ],
      ],
    ]);
  }
}

/// 帮我改：贴一段自己写的英文（邮件、段落），找错改正；错的地方可以记进错误档案。
class _Polish extends StatefulWidget {
  const _Polish();

  @override
  State<_Polish> createState() => _PolishState();
}

class _PolishState extends State<_Polish> {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  bool busy = false;
  Map<String, dynamic>? result;
  bool recorded = false;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    if (input.text.trim().isEmpty || busy) return;
    setState(() => busy = true);
    final r = await guarded(context, () => app.llm.chatJson(Prompts.writingCheck(input.text.trim()), maxTokens: 3000));
    if (!mounted) return;
    setState(() {
      busy = false;
      recorded = false;
      if (r != null) result = r;
    });
  }

  void _record(List<Map<String, dynamic>> cs) {
    for (final c in cs) {
      app.study.addMistake(mistakeCategory(asStr(c['category'])), asStr(c['wrong']), asStr(c['better']), note: asStr(c['why']));
    }
    setState(() => recorded = true);
    showMessage(context, '已记进错误档案：${cs.length} 条');
  }

  @override
  Widget build(BuildContext context) {
    final r = result;
    final cs = asList(r?['corrections']).map(asMap).where((c) => asStr(c['better']).isNotEmpty).toList();
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
      TextField(
        controller: input,
        minLines: 6,
        maxLines: 16,
        decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '贴一段自己写的英文：邮件、论文段落、消息都行'),
      ),
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: busy ? null : _check,
        icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.spellcheck),
        label: const Text('找错、改正'),
      ),
      if (r != null) ...[
        if (asStr(r['summary']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(asStr(r['summary']))),
        if (cs.isNotEmpty) ...[
          Row(children: [
            Expanded(child: SectionTitle('要改的地方（${cs.length}）')),
            TextButton(onPressed: recorded ? null : () => _record(cs), child: Text(recorded ? '已记进错误档案' : '全部记进错误档案')),
          ]),
          for (final c in cs)
            Card(
              child: ListTile(
                title: Text.rich(TextSpan(children: [
                  TextSpan(text: asStr(c['wrong']), style: const TextStyle(decoration: TextDecoration.lineThrough)),
                  const TextSpan(text: '  →  '),
                  TextSpan(text: asStr(c['better']), style: const TextStyle(fontWeight: FontWeight.w600)),
                ])),
                subtitle: Text(asStr(c['why'])),
              ),
            ),
        ],
        if (asStr(r['revised']).isNotEmpty) ...[
          const SectionTitle('改好的全文'),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 4, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SelectableText(asStr(r['revised'])),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  IconButton(tooltip: '复制', icon: const Icon(Icons.copy, size: 20), onPressed: () => copyText(context, asStr(r['revised']))),
                ]),
              ]),
            ),
          ),
        ],
      ],
    ]);
  }
}
