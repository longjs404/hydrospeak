import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import '../speak/practice_page.dart';

/// 划词释义：先给出个人术语库、内置术语表或离线词典的结果（不用等），需要时再请大模型结合上下文解释。
/// [item] 是 Hub 挑出的生词（可选）；[onKnown] 在点“已认识”后回调，用于刷新高亮。
Future<void> showWordSheet(BuildContext context, String word, String sentence,
        {Map<String, dynamic> source = const {}, Map<String, dynamic>? item, void Function(String key)? onKnown}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WordSheet(word: word, sentence: sentence, source: source, item: item, onKnown: onKnown),
    );

class _WordSheet extends StatefulWidget {
  const _WordSheet({required this.word, required this.sentence, required this.source, this.item, this.onKnown});

  final String word;
  final String sentence;
  final Map<String, dynamic> source;
  final Map<String, dynamic>? item;
  final void Function(String key)? onKnown;

  @override
  State<_WordSheet> createState() => _WordSheetState();
}

class _WordSheetState extends State<_WordSheet> {
  Map<String, dynamic>? ai;
  bool loading = false;
  bool saved = false;
  late final AppState app = appOf(context, listen: false);
  late final quick = app.quickLookup(widget.word);
  late final bool isTerm = asStr(widget.item?['kind']) == 'term' || quick.source == '术语表' || quick.source == '我的术语库';

  /// 记“已认识”用的键：Hub 生词的 key，或词典原形。
  String get knownKey => asStr(widget.item?['key'], quick.entry?.lemma ?? widget.word.trim().toLowerCase());

  String get headword => asStr(ai?['term'], asStr(widget.item?['text'], widget.word.trim()));

  @override
  void initState() {
    super.initState();
    if (app.llm.available && quick.zh.isEmpty && asStr(widget.item?['zh']).isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    }
  }

  Future<void> _ask() async {
    setState(() => loading = true);
    final g = app.content.glossary.lookup(widget.word);
    final hint = g != null ? '${g.en} = ${g.zh}' : (quick.zh.isEmpty ? '' : '${widget.word}: ${quick.zh}');
    final r = await guarded(context, () => app.llm.chatJson(Prompts.define(widget.word, widget.sentence, glossaryHint: hint)));
    if (mounted) {
      setState(() {
        ai = r;
        loading = false;
      });
    }
  }

  void _save() {
    final g = app.content.glossary.lookup(widget.word);
    final term = headword;
    final zh = asStr(ai?['zh'], asStr(widget.item?['zh'], quick.zh));
    final ipa = asStr(ai?['ipa'], asStr(widget.item?['ipa'], quick.ipa));
    if (isTerm) {
      app.study.upsertTerm({
        'term': term,
        'zh': zh,
        'ipa': ipa,
        'stress': asStr(ai?['stress']),
        'note': [asStr(ai?['meaning']), asStr(ai?['note']), g?.note ?? ''].where((s) => s.isNotEmpty).join('；'),
        'examples': [
          {'text': widget.sentence, ...widget.source},
        ],
        'source': 'reading',
      });
    }
    app.study.addCard(
      kind: isTerm ? 'term' : 'word',
      front: '$zh${asStr(ai?['pos']).isEmpty ? '' : '（${asStr(ai?['pos'])}）'}',
      back: term,
      note: [if (ipa.isNotEmpty) '/$ipa/', asStr(ai?['stress']), widget.sentence].where((s) => s.isNotEmpty).join('\n'),
      source: {'from': 'reading', ...widget.source},
    );
    setState(() => saved = true);
  }

  void _known() {
    app.docs.setKnown(knownKey, true);
    widget.onKnown?.call(knownKey);
    Navigator.pop(context);
    showMessage(context, '“$knownKey”已标为认识：以后不再高亮，也不会写进 PDF（在 设置 › 生词标注 里可以撤销）');
  }

  @override
  Widget build(BuildContext context) {
    final g = app.content.glossary.lookup(widget.word);
    final theme = Theme.of(context);
    final entry = quick.entry;
    final ipa = asStr(ai?['ipa'], asStr(widget.item?['ipa'], quick.ipa));
    final zh = asStr(widget.item?['zh'], quick.zh);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(headword, style: theme.textTheme.headlineSmall)),
              SpeakButton(headword),
              SpeakButton(headword, rate: 0.7, icon: Icons.slow_motion_video),
            ]),
            if (ipa.isNotEmpty || asStr(ai?['stress']).isNotEmpty)
              Text('/$ipa/   ${asStr(ai?['stress'])}', style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.primary)),
            if (zh.isNotEmpty)
              Card(
                color: theme.colorScheme.secondaryContainer,
                child: ListTile(
                  leading: Icon(isTerm ? Icons.water_drop_outlined : Icons.menu_book_outlined),
                  title: Text(zh),
                  subtitle: Text([
                    quick.source.isEmpty ? 'Hub 词表' : quick.source,
                    if (entry != null && entry.lemma != entry.word) '原形 ${entry.lemma}',
                    if (entry != null && entry.tagText.isNotEmpty) entry.tagText,
                    if (g != null && g.note.isNotEmpty) g.note,
                  ].join(' · ')),
                ),
              ),
            if (loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
            if (ai != null) ...[
              const SizedBox(height: 8),
              Text('结合上下文：${asStr(ai!['pos'])}  ${asStr(ai!['zh'])}', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(asStr(ai!['meaning'])),
              for (final c in asList(ai!['collocations'])) Bullet(asStr(c)),
              if (asStr(ai!['note']).isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text(asStr(ai!['note']), style: theme.textTheme.bodySmall)),
            ],
            if (!app.llm.available && zh.isEmpty) const Text('词典里没有这个词；配置大模型后可以看到结合上下文的释义。'),
            if (widget.sentence.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(widget.sentence, style: theme.textTheme.bodySmall, maxLines: 4, overflow: TextOverflow.ellipsis),
              ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (!loading && ai == null && app.llm.available)
                OutlinedButton.icon(onPressed: _ask, icon: const Icon(Icons.auto_awesome, size: 18), label: const Text('结合上下文解释')),
              OutlinedButton.icon(onPressed: _known, icon: const Icon(Icons.done_all, size: 18), label: const Text('已认识')),
              FilledButton.icon(
                onPressed: saved || (ai == null && zh.isEmpty) ? null : _save,
                icon: Icon(saved ? Icons.check : Icons.bookmark_add_outlined),
                label: Text(saved ? '已加入' : (isTerm ? '加入术语库和复习' : '加入词汇本')),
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
