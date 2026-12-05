import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';
import '../listen/podcast_page.dart' show paperMaterial;
import 'pron_page.dart' show loadContentJson;

/// 句型的功能分类（和 phrases.json 一致；从论文里挑的句型只用前八类）。
const patternFunctions = <String, String>{
  'context': '引出背景',
  'gap': '指出研究空白',
  'aim': '说明研究目的',
  'method': '描述方法和数据',
  'result': '描述结果和趋势',
  'compare': '比较和对照',
  'cause': '解释原因',
  'limit': '局限与展望',
  'talk': '做报告时',
  'qa': '回答提问',
};

/// 一个句型：模板、例句、中文意思、功能。
class Pattern {
  Pattern(this.template, this.example, this.zh, this.function, {this.paper = ''});

  final String template;
  final String example;
  final String zh;
  final String function;
  final String paper;

  String get id => shortHash(template.trim().toLowerCase());
}

/// 学术句型库：内置句型按功能分类；精读时从论文里收集的句型也放在这里。挑一个句型说一句自己的研究，AI 点评。
class PhrasebankPage extends StatefulWidget {
  const PhrasebankPage({super.key});

  @override
  State<PhrasebankPage> createState() => _PhrasebankPageState();
}

class _PhrasebankPageState extends State<PhrasebankPage> {
  Map<String, dynamic>? content;

  @override
  void initState() {
    super.initState();
    loadContentJson('phrases').then((c) {
      if (mounted) setState(() => content = c);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final mine = [
      for (final (_, d, _) in app.docs.all('pattern'))
        Pattern(asStr(d['template']), asStr(d['example']), asStr(d['zh']), asStr(d['function']), paper: asStr(d['paper'])),
    ];
    final functions = asList(content?['functions']).map(asMap).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('学术句型')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('按功能整理的常用句型。点话筒用它说一句你自己的研究，AI 帮你改。精读时从论文菜单选“本篇句型”，收集的句型也会放在这里。'),
        ),
        if (mine.isNotEmpty)
          Card(
            child: ExpansionTile(
              leading: const Icon(Icons.collections_bookmark_outlined),
              title: const Text('我从论文里收集的'),
              subtitle: Text('${mine.length} 个句型'),
              initiallyExpanded: true,
              children: [for (final p in mine) _PatternTile(p, onDelete: () => app.docs.delete('pattern', p.id))],
            ),
          ),
        if (content == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
        for (final f in functions)
          Card(
            child: ExpansionTile(
              title: Text(asStr(f['title'])),
              subtitle: Text(asStr(f['en']), style: theme.textTheme.bodySmall),
              children: [
                for (final p in asList(f['patterns']).map(asMap))
                  _PatternTile(Pattern(asStr(p['t']), asStr(p['ex']), asStr(p['zh']), asStr(f['id']))),
              ],
            ),
          ),
      ]),
    );
  }
}

class _PatternTile extends StatelessWidget {
  const _PatternTile(this.p, {this.onDelete});

  final Pattern p;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(p.template, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([p.example, p.zh, if (p.paper.isNotEmpty) '出自：${p.paper}'].join('\n')),
        isThreeLine: true,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          SpeakButton(p.example),
          IconButton(
            tooltip: '用它说一句',
            icon: const Icon(Icons.mic_none),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PatternPracticePage(pattern: p))),
          ),
          if (onDelete != null) IconButton(tooltip: '移出句型库', icon: const Icon(Icons.delete_outline), onPressed: onDelete),
        ]),
      );
}

/// 用一个句型说一句自己的研究：说或打字，AI 判断用得对不对、改自然；可以加入句子本。
class PatternPracticePage extends StatefulWidget {
  const PatternPracticePage({super.key, required this.pattern});

  final Pattern pattern;

  @override
  State<PatternPracticePage> createState() => _PatternPracticePageState();
}

class _PatternPracticePageState extends State<PatternPracticePage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  Map<String, dynamic>? result;
  bool busy = false;
  bool saved = false;

  @override
  String get practiceKind => 'patterns';

  Pattern get p => widget.pattern;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _check(String attempt) async {
    if (attempt.trim().isEmpty || busy) return;
    setState(() => busy = true);
    final r = await guarded(context, () => app.llm.chatJson(Prompts.patternUse(template: p.template, example: p.example, attempt: attempt.trim())));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) {
        result = {...r, 'attempt': attempt.trim()};
        saved = false;
      }
    });
    if (r != null) {
      practiceItems++;
      app.docs.record('pattern_use', {'t': p.template, 'ok': r['ok'] == true});
    }
  }

  Future<void> _fromVoice(Pcm pcm) async {
    final text = await app.speech.transcribe(pcm, context: app.asrContext(p.example));
    if (!mounted) return;
    if (text.isEmpty) {
      showMessage(context, '没有识别出内容，请再说一次');
      return;
    }
    input.text = text;
    await _check(text);
  }

  void _save() {
    final r = result!;
    app.study.addCard(
        kind: 'sentence',
        front: asStr(r['zh']).isEmpty ? '用句型：${p.template}' : asStr(r['zh']),
        back: asStr(r['better']),
        note: '句型：${p.template}',
        source: {'from': 'pattern', 'template': p.template});
    setState(() => saved = true);
    showMessage(context, '已加入句子本');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = result;
    final ok = r?['ok'] == true;
    return Scaffold(
      appBar: AppBar(title: Text(patternFunctions[p.function] ?? '学术句型')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Text(p.template, style: theme.textTheme.titleLarge),
        Text(p.zh),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            title: Text(p.example),
            subtitle: const Text('例句'),
            trailing: SpeakButton(p.example),
          ),
        ),
        const SizedBox(height: 8),
        const Text('用这个句型说一句关于你自己研究的话：你的数据、方法、发现，或者组里的工作。'),
        const SizedBox(height: 12),
        Center(child: RecordButton(onDone: _fromVoice, maxSeconds: 40, label: busy ? '正在点评…' : '点击开始说')),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: input,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(hintText: '或者打字'),
              onSubmitted: _check,
            ),
          ),
          IconButton(icon: const Icon(Icons.send), onPressed: busy ? null : () => _check(input.text)),
        ]),
        if (r != null)
          Card(
            color: ok ? theme.colorScheme.secondaryContainer : theme.colorScheme.tertiaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(ok ? Icons.check_circle : Icons.edit_note),
                  const SizedBox(width: 8),
                  Text(ok ? '用对了' : '改一改更好', style: theme.textTheme.titleMedium),
                ]),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(child: Text(asStr(r['better']), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                  SpeakButton(asStr(r['better'])),
                ]),
                if (asStr(r['zh']).isNotEmpty) Text(asStr(r['zh'])),
                if (asStr(r['why']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(asStr(r['why']))),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  FilledButton.tonal(onPressed: saved ? null : _save, child: Text(saved ? '已加入句子本' : '加入句子本')),
                  TextButton(
                      onPressed: () => setState(() {
                            result = null;
                            input.clear();
                          }),
                      child: const Text('再说一句')),
                ]),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// 本篇句型：从正在读的论文里挑值得学的句子，概括成句型，可以收进句型库、马上练。
class PaperPatternsPage extends StatefulWidget {
  const PaperPatternsPage({super.key, required this.paperKey, required this.title, required this.paras});

  final String paperKey;
  final String title;
  final List<String> paras;

  @override
  State<PaperPatternsPage> createState() => _PaperPatternsPageState();
}

class _PaperPatternsPageState extends State<PaperPatternsPage> {
  late final AppState app = appOf(context, listen: false);
  bool busy = false;

  List<Pattern> get patterns => [
        for (final p in asList(app.docs.get('paper_patterns', widget.paperKey)?['patterns']).map(asMap))
          if (asStr(p['template']).isNotEmpty)
            Pattern(asStr(p['template']), asStr(p['sentence']), asStr(p['zh']), patternFunctions.containsKey(asStr(p['function'])) ? asStr(p['function']) : 'result',
                paper: widget.title),
      ];

  Future<void> _extract() async {
    setState(() => busy = true);
    final r = await guarded(
        context, () => app.llm.chatJson(Prompts.paperPatterns(title: widget.title, content: paperMaterial(widget.paras, max: 20000)), maxTokens: 3000));
    if (!mounted) return;
    setState(() => busy = false);
    if (r == null) return;
    app.docs.put('paper_patterns', widget.paperKey, {'title': widget.title, 'patterns': asList(r['patterns'])});
  }

  void _keep(Pattern p) => app.docs.put('pattern', p.id, {
        'template': p.template,
        'example': p.example,
        'zh': p.zh,
        'function': p.function,
        'paper': widget.title,
      });

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final list = patterns;
    final kept = app.docs.ids('pattern');
    return Scaffold(
      appBar: AppBar(title: const Text('本篇句型')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (list.isEmpty)
          FilledButton.icon(
            onPressed: busy || !app.llm.available ? null : _extract,
            icon: const Icon(Icons.auto_awesome),
            label: Text(busy ? '正在挑句型…' : '从这篇论文挑句型'),
          ),
        if (!app.llm.available) const Text('需要大模型：请在 设置 › 服务 里填写 API Key。'),
        if (list.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                for (final p in list) {
                  _keep(p);
                }
                showMessage(context, '已全部收进句型库');
              },
              icon: const Icon(Icons.library_add),
              label: const Text('全部收进句型库'),
            ),
          ),
        for (final p in list)
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 6, 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(patternFunctions[p.function]!, style: Theme.of(context).textTheme.labelMedium),
                Text(p.template, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                Text(p.zh),
                const SizedBox(height: 4),
                Text(p.example, style: const TextStyle(fontStyle: FontStyle.italic)),
                Row(children: [
                  SpeakButton(p.example),
                  TextButton(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PatternPracticePage(pattern: p))),
                    child: const Text('用它说一句'),
                  ),
                  const Spacer(),
                  kept.contains(p.id)
                      ? const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.check, color: Colors.green))
                      : IconButton(tooltip: '收进句型库', icon: const Icon(Icons.library_add_outlined), onPressed: () => _keep(p)),
                ]),
              ]),
            ),
          ),
      ]),
    );
  }
}
