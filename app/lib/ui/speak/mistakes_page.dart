import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';

/// 错误类型的中文名（对话反馈、写作找错用的类别）。
const mistakeCategoryNames = <String, String>{
  'grammar': '语法',
  'tense': '时态',
  'article': '冠词',
  'preposition': '介词',
  'plural': '单复数',
  'word_choice': '用词',
  'collocation': '搭配',
  'politeness': '语气和礼貌',
  'fluency': '流利度',
  'speaking': '口语表达',
  'other': '其他',
};

String mistakeCategory(String raw) => mistakeCategoryNames.containsKey(raw) ? raw : 'other';

/// 一条错误记录。
class MistakeRow {
  MistakeRow(this.id, this.ts, this.category, this.wrong, this.correct, this.note);

  factory MistakeRow.of(Map<String, Object?> r) => MistakeRow(asStr(r['event_id']), asInt(r['ts']), mistakeCategory(asStr(r['category'])),
      asStr(r['wrong']), asStr(r['correct']), asStr(r['note']));

  final String id;
  final int ts;
  final String category;
  final String wrong;
  final String correct;
  final String note;
}

/// 还没标“已掌握”的错误，新的在前。
List<MistakeRow> openMistakes(AppState app, {int limit = 500}) {
  final ok = app.docs.ids('mistake_ok');
  return [
    for (final r in app.study.mistakes(limit: limit))
      if (!ok.contains(asStr(r['event_id'])) && asStr(r['wrong']).trim().isNotEmpty) MistakeRow.of(r),
  ];
}

/// 按类别统计：[(类别, 条数, 最近 30 天条数)]，多的在前。
List<(String, int, int)> mistakeStats(List<MistakeRow> rows, {DateTime? now}) {
  final since = (now ?? DateTime.now()).subtract(const Duration(days: 30)).millisecondsSinceEpoch;
  final all = <String, int>{};
  final recent = <String, int>{};
  for (final r in rows) {
    all[r.category] = (all[r.category] ?? 0) + 1;
    if (r.ts >= since) recent[r.category] = (recent[r.category] ?? 0) + 1;
  }
  final out = [for (final e in all.entries) (e.key, e.value, recent[e.key] ?? 0)];
  out.sort((a, b) => b.$3 != a.$3 ? b.$3.compareTo(a.$3) : b.$2.compareTo(a.$2));
  return out;
}

/// 错误档案：对话、日记、复述、写作里记下的错，按类型统计，针对练到说对。
class MistakesPage extends StatelessWidget {
  const MistakesPage({super.key});

  void _drill(BuildContext context, String category, List<MistakeRow> rows) {
    final pick = rows.where((r) => category == 'all' || r.category == category).take(12).toList();
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => MistakeDrillPage(
              category: category,
              examples: [for (final r in pick) {'wrong': r.wrong, 'correct': r.correct}],
            )));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final rows = openMistakes(app);
    final stats = mistakeStats(rows);
    return Scaffold(
      appBar: AppBar(title: const Text('错误档案')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  rows.isEmpty
                      ? '还没有错误记录。对话结束后的纠错、口语日记和复述里的建议，点收藏后会记到这里；也可以先贴一段自己写的英文找错。'
                      : '还有 ${rows.length} 条没掌握。按类型针对练习，说对了才算过。',
                  style: theme.textTheme.bodyLarge),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (stats.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () => _drill(context, stats.first.$1, rows),
                    icon: const Icon(Icons.fitness_center),
                    label: Text('练最常错的：${mistakeCategoryNames[stats.first.$1]}'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WritingCheckPage())),
                  icon: const Icon(Icons.spellcheck),
                  label: const Text('贴一段英文找错'),
                ),
              ]),
            ]),
          ),
        ),
        if (stats.isNotEmpty) const SectionTitle('按类型'),
        for (final (cat, n, recent) in stats)
          Card(
            child: ListTile(
              title: Text(mistakeCategoryNames[cat]!),
              subtitle: Text('$n 条${recent > 0 ? '，最近 30 天 $recent 条' : ''}'),
              trailing: FilledButton.tonal(onPressed: () => _drill(context, cat, rows), child: const Text('练习')),
            ),
          ),
        if (rows.isNotEmpty) const SectionTitle('最近的错误（练熟了点勾，不再出现）'),
        for (final r in rows.take(60))
          Card(
            child: ListTile(
              title: Text.rich(TextSpan(children: [
                TextSpan(text: r.wrong, style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey)),
                const TextSpan(text: '\n'),
                TextSpan(text: r.correct, style: const TextStyle(fontWeight: FontWeight.w600)),
              ])),
              subtitle: Text([mistakeCategoryNames[r.category]!, if (r.note.isNotEmpty) r.note].join(' · ')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                SpeakButton(r.correct),
                IconButton(
                  tooltip: '已掌握',
                  icon: const Icon(Icons.check_circle_outline),
                  onPressed: () => app.docs.put('mistake_ok', r.id, {'ok': true}),
                ),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// 专项练习：按真实犯过的错出题，说（或打字）回答，AI 批改；答错的题放到最后再来一次。
class MistakeDrillPage extends StatefulWidget {
  const MistakeDrillPage({super.key, required this.category, required this.examples});

  /// 类别（或 'all'）
  final String category;
  final List<Map<String, String>> examples;

  @override
  State<MistakeDrillPage> createState() => _MistakeDrillPageState();
}

class _MistakeDrillPageState extends State<MistakeDrillPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  final List<Map<String, dynamic>> queue = [];
  final Set<Map<String, dynamic>> retried = {};
  Map<String, dynamic>? cur;
  Map<String, dynamic>? graded;
  bool loading = true;
  bool checking = false;
  bool finished = false;
  int total = 0;
  int firstTry = 0;
  String? error;

  @override
  String get practiceKind => 'mistakes';

  String get label => widget.category == 'all' ? '综合' : (mistakeCategoryNames[widget.category] ?? '其他');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final r = await app.llm.chatJson(Prompts.mistakeDrill(category: '$label (${widget.category})', examples: widget.examples), maxTokens: 2500);
      final items = [
        for (final i in asList(r['items']).map(asMap))
          if (asStr(i['prompt']).isNotEmpty && asStr(i['answer']).isNotEmpty) i,
      ];
      if (items.isEmpty) throw Exception('大模型没有出题，请重试');
      if (!mounted) return;
      setState(() {
        queue
          ..clear()
          ..addAll(items);
        total = items.length;
        cur = queue.removeAt(0);
        loading = false;
      });
    } on Exception catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = '$e';
        });
      }
    }
  }

  Future<void> _check(String attempt) async {
    final item = cur;
    if (item == null || attempt.trim().isEmpty || checking) return;
    setState(() => checking = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(Prompts.gradeDrill(
            type: asStr(item['type']), prompt: asStr(item['prompt']), reference: asStr(item['answer']), attempt: attempt.trim())));
    if (!mounted) return;
    setState(() => checking = false);
    if (r == null) return;
    final ok = r['correct'] == true;
    practiceItems++;
    app.docs.record('drill_item', {'cat': widget.category, 'ok': ok});
    setState(() {
      graded = {...r, 'attempt': attempt.trim()};
      if (ok && !retried.contains(item)) firstTry++;
      if (!ok && !retried.contains(item)) {
        retried.add(item);
        queue.add(item); // 答错的放到最后再来一次
      }
    });
  }

  Future<void> _fromVoice(Pcm pcm) async {
    final text = await app.speech.transcribe(pcm, context: app.asrContext(asStr(cur?['answer'])));
    if (!mounted) return;
    if (text.isEmpty) {
      showMessage(context, '没有识别出内容，请再说一次');
      return;
    }
    input.text = text;
    await _check(text);
  }

  void _next() {
    if (queue.isEmpty) {
      app.docs.record('drill', {'cat': widget.category, 'n': total, 'ok': firstTry});
      flushPractice();
      setState(() {
        finished = true;
        cur = null;
      });
      return;
    }
    setState(() {
      cur = queue.removeAt(0);
      graded = null;
      input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('专项练习：$label')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        if (loading) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('正在按你犯过的错出题…'))),
        if (loading) const LinearProgressIndicator(),
        if (error != null) ...[
          Text(error!),
          const SizedBox(height: 8),
          FilledButton(onPressed: _load, child: const Text('重试')),
        ],
        if (finished) _summary(theme),
        if (cur != null) ..._item(cur!, theme),
      ]),
    );
  }

  List<Widget> _item(Map<String, dynamic> item, ThemeData theme) {
    final fix = asStr(item['type']) == 'fix';
    final g = graded;
    final ok = g?['correct'] == true;
    final again = retried.contains(item) && g == null;
    return [
      Row(children: [
        Chip(label: Text(fix ? '改错' : '用英文说'), visualDensity: VisualDensity.compact),
        const SizedBox(width: 8),
        Text('还剩 ${queue.length + 1} 题${again ? ' · 再来一次' : ''}', style: theme.textTheme.labelLarge),
      ]),
      const SizedBox(height: 8),
      Text(asStr(item['prompt']), style: theme.textTheme.titleLarge),
      if (fix) Padding(padding: const EdgeInsets.only(top: 4), child: Text('这句有一处错误，说出（或写出）正确的句子', style: theme.textTheme.bodySmall)),
      const SizedBox(height: 16),
      if (g == null) ...[
        Center(child: RecordButton(onDone: _fromVoice, maxSeconds: 30, label: checking ? '正在批改…' : '点击说出你的答案')),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: input,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(hintText: '或者打字回答'),
              onSubmitted: _check,
            ),
          ),
          IconButton(icon: const Icon(Icons.send), onPressed: checking ? null : () => _check(input.text)),
        ]),
      ] else
        Card(
          color: ok ? theme.colorScheme.secondaryContainer : theme.colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(ok ? Icons.check_circle : Icons.cancel),
                const SizedBox(width: 8),
                Text(ok ? '对了' : '还不对，等会儿再来一次', style: theme.textTheme.titleMedium),
              ]),
              const SizedBox(height: 6),
              Text('你说的：${asStr(g['attempt'])}'),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(child: Text(asStr(g['better']), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                SpeakButton(asStr(g['better'])),
              ]),
              if (asStr(g['why']).isNotEmpty) Text(asStr(g['why'])),
              if (asStr(item['point']).isNotEmpty) Text('要点：${asStr(item['point'])}', style: theme.textTheme.bodySmall),
            ]),
          ),
        ),
      if (g != null) ...[
        const SizedBox(height: 12),
        FilledButton(onPressed: _next, child: Text(queue.isEmpty ? '完成' : '下一题')),
      ],
    ];
  }

  Widget _summary(ThemeData theme) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('一次答对 $firstTry / $total', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 6),
            Text(firstTry == total ? '这类错已经不太会犯了，去错误档案里把练熟的打勾。' : '答错的题都已经重做过一遍。过几天再练一组，巩固一下。'),
            const SizedBox(height: 12),
            Row(children: [
              OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('返回')),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => Navigator.of(context).pushReplacement(
                    MaterialPageRoute(builder: (_) => MistakeDrillPage(category: widget.category, examples: widget.examples))),
                child: const Text('再来一组'),
              ),
            ]),
          ]),
        ),
      );
}

/// 写作找错：贴一段自己写的英文，改错并讲原因，选中的错误记进档案。
class WritingCheckPage extends StatefulWidget {
  const WritingCheckPage({super.key});

  @override
  State<WritingCheckPage> createState() => _WritingCheckPageState();
}

class _WritingCheckPageState extends State<WritingCheckPage> {
  late final AppState app = appOf(context, listen: false);
  final text = TextEditingController();
  Map<String, dynamic>? result;
  final Set<int> selected = {};
  bool busy = false;
  bool saved = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get corrections => asList(result?['corrections']).map(asMap).toList();

  Future<void> _check() async {
    if (text.text.trim().isEmpty) return;
    setState(() => busy = true);
    final r = await guarded(context, () => app.llm.chatJson(Prompts.writingCheck(text.text.trim()), maxTokens: 4000));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) {
        result = r;
        saved = false;
        selected
          ..clear()
          ..addAll(List.generate(asList(r['corrections']).length, (i) => i));
      }
    });
  }

  void _save() {
    final cs = corrections;
    for (final i in selected) {
      final c = cs[i];
      app.study.addMistake(mistakeCategory(asStr(c['category'])), asStr(c['wrong']), asStr(c['better']), note: asStr(c['why']));
      app.study.addCard(
          kind: 'correction', front: '改正：${asStr(c['wrong'])}', back: asStr(c['better']), note: asStr(c['why']), source: const {'from': 'writing'});
    }
    setState(() => saved = true);
    showMessage(context, '已记进错误档案，并加入复习卡片');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = corrections;
    final revised = asStr(result?['revised']);
    return Scaffold(
      appBar: AppBar(title: const Text('写作找错')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        TextField(
          controller: text,
          minLines: 6,
          maxLines: 14,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '把自己写的英文贴在这里：邮件、论文段落、给导师的消息……'),
        ),
        const SizedBox(height: 8),
        Row(children: [
          FilledButton.icon(onPressed: busy ? null : _check, icon: const Icon(Icons.spellcheck), label: const Text('检查')),
          if (busy) const Padding(padding: EdgeInsets.only(left: 12), child: Text('正在检查…')),
        ]),
        if (result != null) ...[
          const SizedBox(height: 12),
          Text(asStr(result!['summary']), style: theme.textTheme.bodyLarge),
          if (cs.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('没有发现明显的错误。')),
          if (cs.isNotEmpty) SectionTitle('发现 ${cs.length} 处（勾选的记进错误档案）'),
          for (var i = 0; i < cs.length; i++)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: selected.contains(i),
              onChanged: saved ? null : (v) => setState(() => v == true ? selected.add(i) : selected.remove(i)),
              title: Text.rich(TextSpan(children: [
                TextSpan(text: asStr(cs[i]['wrong']), style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey)),
                const TextSpan(text: '  →  '),
                TextSpan(text: asStr(cs[i]['better']), style: const TextStyle(fontWeight: FontWeight.w600)),
              ])),
              subtitle: Text('${mistakeCategoryNames[mistakeCategory(asStr(cs[i]['category']))]} · ${asStr(cs[i]['why'])}'),
            ),
          if (cs.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(
                onPressed: saved || selected.isEmpty ? null : _save,
                child: Text(saved ? '已记进错误档案' : '记进错误档案（${selected.length} 条）'),
              ),
            ),
          if (revised.isNotEmpty) ...[
            SectionTitle('改好的全文',
                trailing: TextButton.icon(
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('复制'),
                  onPressed: () async {
                    app.clip.ignore(revised);
                    await Clipboard.setData(ClipboardData(text: revised));
                    if (context.mounted) showMessage(context, '已复制');
                  },
                )),
            Card(child: Padding(padding: const EdgeInsets.all(14), child: SelectableText(revised))),
          ],
        ],
      ]),
    );
  }
}
