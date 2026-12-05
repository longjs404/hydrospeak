import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/corpus_vocab.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import '../speak/pron_page.dart' show loadContentJson;
import 'text_feedback.dart';

/// 改写练习：把一句英文换成自己的话（意思不变、措辞和结构明显不同）。写论文时引用别人的观点不照抄，
/// 说话时也能换着说法表达同一个意思。句子来自你的句子本、论文原句和学术句型例句。
class ParaphrasePage extends StatefulWidget {
  const ParaphrasePage({super.key, this.sentence});

  /// 指定一句（从别处跳过来时）
  final String? sentence;

  @override
  State<ParaphrasePage> createState() => _ParaphrasePageState();
}

class _ParaphrasePageState extends State<ParaphrasePage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  final rnd = Random();
  List<(String, String)> pool = [];
  String original = '';
  String from = '';
  bool busy = false;
  bool loadingPaper = false;
  Map<String, dynamic>? result;
  int done = 0;

  @override
  String get practiceKind => 'paraphrase';

  @override
  void initState() {
    super.initState();
    if (widget.sentence != null) {
      original = widget.sentence!;
      from = '';
    }
    unawaited(_buildPool());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  bool _ok(String s) => s.length >= 40 && s.length <= 300 && s.split(' ').length >= 8;

  Future<void> _buildPool() async {
    final out = <(String, String)>[
      for (final c in app.study.allCards(kind: 'sentence', limit: 300))
        if (_ok(c.back)) (c.back, '句子本'),
    ];
    try {
      final c = await loadContentJson('phrases');
      for (final f in asList(c['functions'])) {
        for (final p in asList(asMap(f)['patterns'])) {
          final ex = asStr(asMap(p)['ex']);
          if (_ok(ex)) out.add((ex, '学术句型例句'));
        }
      }
    } on Exception {
      // 内容文件读不到不要紧
    }
    if (!mounted) return;
    setState(() => pool = out);
    if (original.isEmpty) _next();
  }

  void _next() {
    if (pool.isEmpty) return;
    final (s, f) = pool[rnd.nextInt(pool.length)];
    setState(() {
      original = s;
      from = f;
      result = null;
      input.clear();
    });
  }

  /// 从论文原句里取一句：随便挑一个高频学术词，取它的一句原句。
  Future<void> _fromPapers() async {
    final hub = app.hub();
    final words = CorpusCache(app.db).vocab().where((v) => v.kind == 'academic').toList();
    if (hub == null || words.isEmpty) {
      showMessage(context, hub == null ? '没连上 Hub' : '先打开一次“高频词汇”，让 Hub 建好检索表');
      return;
    }
    setState(() => loadingPaper = true);
    try {
      final w = words[rnd.nextInt(min(words.length, 300))];
      final r = await hub.corpusSentences(w.w, limit: 10);
      final items = [for (final e in asList(r['items'])) asMap(e)].where((e) => _ok(asStr(e['text']))).toList();
      if (items.isNotEmpty) {
        final e = items[rnd.nextInt(items.length)];
        setState(() {
          original = asStr(e['text']);
          from = '论文：${asStr(e['title'])}';
          result = null;
          input.clear();
        });
      }
    } on Exception catch (e) {
      if (mounted) showMessage(context, '$e');
    }
    if (mounted) setState(() => loadingPaper = false);
  }

  Future<void> _check() async {
    final text = input.text.trim();
    if (text.isEmpty || busy || original.isEmpty) return;
    setState(() => busy = true);
    final r = await guarded(context, () => app.llm.chatJson(Prompts.paraphraseCheck(original: original, attempt: text)));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) result = r;
    });
    if (r != null) {
      practiceItems++;
      done++;
      app.docs.record('paraphrase', {
        'ok': r['same_meaning'] == true && r['different_enough'] == true && r['grammar_ok'] == true,
      });
    }
  }

  Widget _flag(String label, Object? ok) {
    final good = ok == true;
    return Chip(
      visualDensity: VisualDensity.compact,
      avatar: Icon(good ? Icons.check_circle : Icons.cancel, size: 18, color: good ? Colors.green : Colors.redAccent),
      label: Text(label),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = result;
    return Scaffold(
      appBar: AppBar(title: Text(done > 0 ? '改写练习（已练 $done 句）' : '改写练习')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Text('意思不变，换掉措辞和句子结构：换同义词、主动变被动、名词化、调整语序、拆句或合句。', style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        if (original.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 4, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SelectableText(original, style: theme.textTheme.bodyLarge),
                Row(children: [
                  Expanded(child: Text(from, style: theme.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  SpeakButton(original),
                ]),
              ]),
            ),
          ),
        Wrap(spacing: 8, children: [
          TextButton.icon(onPressed: pool.isEmpty ? null : _next, icon: const Icon(Icons.shuffle), label: const Text('换一句')),
          TextButton.icon(
            onPressed: loadingPaper ? null : _fromPapers,
            icon: const Icon(Icons.article_outlined),
            label: const Text('来一句论文原句'),
          ),
        ]),
        TextField(
          controller: input,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '用自己的话重写这句'),
        ),
        const SizedBox(height: 8),
        FilledButton(onPressed: busy ? null : _check, child: Text(busy ? '正在看…' : '检查')),
        if (r != null) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            _flag('意思一致', r['same_meaning']),
            _flag('改得够多', r['different_enough']),
            _flag('语法正确', r['grammar_ok']),
          ]),
          if (asStr(r['comment']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(asStr(r['comment']))),
          if (asStr(r['corrected']).isNotEmpty) ...[
            const SectionTitle('你的改写（改正后）'),
            Card(child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(asStr(r['corrected'])))),
          ],
          if (asList(r['versions']).isNotEmpty) ...[
            const SectionTitle('其他改法'),
            for (final v in asList(r['versions']).map(asMap))
              Card(
                child: ListTile(
                  title: SelectableText(asStr(v['en'])),
                  subtitle: Text(asStr(v['how'])),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    SpeakButton(asStr(v['en'])),
                    IconButton(tooltip: '复制', icon: const Icon(Icons.copy, size: 20), onPressed: () => copyText(context, asStr(v['en']))),
                  ]),
                ),
              ),
          ],
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: pool.isEmpty ? null : _next, icon: const Icon(Icons.arrow_forward), label: const Text('下一句')),
        ],
      ]),
    );
  }
}
