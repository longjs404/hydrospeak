import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import '../speak/practice_page.dart';

/// 划词释义：先查内置术语表（领域含义），再请大模型结合上下文解释。
Future<void> showWordSheet(BuildContext context, String word, String sentence, {Map<String, dynamic> source = const {}}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WordSheet(word: word, sentence: sentence, source: source),
    );

class _WordSheet extends StatefulWidget {
  const _WordSheet({required this.word, required this.sentence, required this.source});

  final String word;
  final String sentence;
  final Map<String, dynamic> source;

  @override
  State<_WordSheet> createState() => _WordSheetState();
}

class _WordSheetState extends State<_WordSheet> {
  Map<String, dynamic>? ai;
  bool loading = false;
  bool saved = false;
  late final AppState app = appOf(context, listen: false);

  @override
  void initState() {
    super.initState();
    if (app.llm.available) WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
  }

  Future<void> _ask() async {
    setState(() => loading = true);
    final g = app.content.glossary.lookup(widget.word);
    final r = await guarded(context,
        () => app.llm.chatJson(Prompts.define(widget.word, widget.sentence, glossaryHint: g == null ? '' : '${g.en} = ${g.zh}')));
    if (mounted) {
      setState(() {
        ai = r;
        loading = false;
      });
    }
  }

  void _save() {
    final g = app.content.glossary.lookup(widget.word);
    final term = asStr(ai?['term'], widget.word).trim();
    final zh = asStr(ai?['zh'], g?.zh ?? '');
    app.study.upsertTerm({
      'term': term,
      'zh': zh,
      'ipa': asStr(ai?['ipa']),
      'stress': asStr(ai?['stress']),
      'note': [asStr(ai?['meaning']), asStr(ai?['note']), g?.note ?? ''].where((s) => s.isNotEmpty).join('；'),
      'examples': [
        {'text': widget.sentence, ...widget.source},
      ],
      'source': 'reading',
    });
    app.study.addCard(
      kind: 'term',
      front: '$zh${asStr(ai?['pos']).isEmpty ? '' : '（${asStr(ai?['pos'])}）'}',
      back: term,
      note: [asStr(ai?['ipa']), asStr(ai?['stress']), widget.sentence].where((s) => s.isNotEmpty).join('\n'),
      source: {'from': 'reading', ...widget.source},
    );
    setState(() => saved = true);
  }

  @override
  Widget build(BuildContext context) {
    final g = app.content.glossary.lookup(widget.word);
    final mine = app.study.term(widget.word);
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(asStr(ai?['term'], widget.word), style: theme.textTheme.headlineSmall)),
              SpeakButton(asStr(ai?['term'], widget.word)),
              SpeakButton(asStr(ai?['term'], widget.word), rate: 0.7, icon: Icons.slow_motion_video),
            ]),
            if (ai != null && (asStr(ai!['ipa']).isNotEmpty || asStr(ai!['stress']).isNotEmpty))
              Text('${asStr(ai!['ipa'])}   ${asStr(ai!['stress'])}', style: theme.textTheme.titleMedium),
            if (g != null)
              Card(
                color: theme.colorScheme.secondaryContainer,
                child: ListTile(
                  leading: const Icon(Icons.water_drop_outlined),
                  title: Text('术语表：${g.zh}'),
                  subtitle: g.note.isEmpty ? null : Text(g.note),
                ),
              ),
            if (mine != null) Text('已在我的术语库里：${mine['zh']}', style: theme.textTheme.bodySmall),
            if (loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
            if (ai != null) ...[
              const SizedBox(height: 8),
              Text('${asStr(ai!['pos'])}  ${asStr(ai!['zh'])}', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(asStr(ai!['meaning'])),
              for (final c in asList(ai!['collocations'])) Bullet(asStr(c)),
              if (asStr(ai!['note']).isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text(asStr(ai!['note']), style: theme.textTheme.bodySmall)),
            ],
            if (!app.llm.available && g == null) const Text('术语表里没有这个词；配置大模型后可以看到结合上下文的释义。'),
            const SizedBox(height: 12),
            Row(children: [
              if (!loading && ai == null && app.llm.available) TextButton(onPressed: _ask, child: const Text('AI 释义')),
              const Spacer(),
              FilledButton.icon(
                onPressed: saved || (ai == null && g == null) ? null : _save,
                icon: Icon(saved ? Icons.check : Icons.bookmark_add_outlined),
                label: Text(saved ? '已加入术语库和卡片' : '加入术语库'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// 长难句：翻译、主干、成分、更简单的说法；可收藏、跟读。
Future<void> showSentenceSheet(BuildContext context, String sentence, {Map<String, dynamic> source = const {}}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SentenceSheet(sentence: sentence, source: source),
    );

class _SentenceSheet extends StatefulWidget {
  const _SentenceSheet({required this.sentence, required this.source});

  final String sentence;
  final Map<String, dynamic> source;

  @override
  State<_SentenceSheet> createState() => _SentenceSheetState();
}

class _SentenceSheetState extends State<_SentenceSheet> {
  Map<String, dynamic>? r;
  bool loading = false;
  bool saved = false;
  late final AppState app = appOf(context, listen: false);

  Future<void> _explain() async {
    setState(() => loading = true);
    final res = await guarded(context, () => app.llm.chatJson(Prompts.explainSentence(widget.sentence), maxTokens: 2200));
    if (mounted) {
      setState(() {
        r = res;
        loading = false;
      });
    }
  }

  Future<void> _save() async {
    var zh = asStr(r?['zh']);
    if (zh.isEmpty && app.llm.available) {
      zh = await guarded(context, () => app.llm.chat(Prompts.translate(widget.sentence), maxTokens: 400)) ?? '';
    }
    app.study.addCard(
      kind: 'sentence',
      front: zh,
      back: widget.sentence,
      note: asStr(widget.source['title']),
      source: {'from': 'reading', ...widget.source},
    );
    if (mounted) setState(() => saved = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final terms = app.content.glossary.findIn(widget.sentence);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(widget.sentence, style: theme.textTheme.titleMedium),
            Row(children: [
              SpeakButton(widget.sentence),
              SpeakButton(widget.sentence, rate: 0.75, icon: Icons.slow_motion_video),
              const Spacer(),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PracticePage(
                        title: '跟读', items: [PracticeItem(text: widget.sentence, zh: asStr(r?['zh']))], kind: 'shadow'))),
                icon: const Icon(Icons.mic),
                label: const Text('跟读'),
              ),
            ]),
            if (terms.isNotEmpty)
              Wrap(spacing: 6, runSpacing: 4, children: [
                for (final t in {for (final t in terms) t.en: t}.values)
                  Chip(visualDensity: VisualDensity.compact, label: Text('${t.en} = ${t.zh}')),
              ]),
            if (r == null && !loading)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FilledButton.tonal(onPressed: app.llm.available ? _explain : null, child: const Text('拆解这句话')),
              ),
            if (loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
            if (r != null) ...[
              const SectionTitle('翻译'),
              Text(asStr(r!['zh'])),
              const SectionTitle('主干'),
              Text(asStr(r!['core'])),
              const SectionTitle('成分'),
              for (final p in asList(r!['parts']).map(asMap))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: '${asStr(p['role'])}  ', style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
                    TextSpan(text: asStr(p['text'])),
                    TextSpan(text: '  ${asStr(p['zh'])}', style: theme.textTheme.bodySmall),
                  ])),
                ),
              const SectionTitle('简单说法（汇报时可以这样讲）'),
              Row(children: [Expanded(child: Text(asStr(r!['simpler']))), SpeakButton(asStr(r!['simpler']))]),
              for (final p in asList(r!['points'])) Bullet(asStr(p)),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: saved ? null : _save,
                icon: Icon(saved ? Icons.check : Icons.bookmark_add_outlined),
                label: Text(saved ? '已加入卡片' : '收藏整句'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
