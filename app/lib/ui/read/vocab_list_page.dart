import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/corpus_vocab.dart';
import '../../core/util.dart';
import '../../core/wordbooks.dart';
import '../../services/wav.dart';
import '../../services/prompts.dart';
import '../common.dart';
import '../wordbook/book_page.dart';
import 'life_vocab_page.dart';
import 'lookup_sheets.dart';
import 'pdf_annotator_page.dart';

/// 高频词汇表：Hub 读遍你的 EndNote 库，统计你的领域里最常用的学术通用词、专业术语和搭配，
/// 每个词配上论文里的原句（越多越好）；另有按生活场景编的生活词汇和对话。
class VocabListPage extends StatefulWidget {
  const VocabListPage({super.key, this.kind = 'academic'});

  final String kind;

  @override
  State<VocabListPage> createState() => _VocabListPageState();
}

class _VocabListPageState extends State<VocabListPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final cache = CorpusCache(app.db);
  late String kind = widget.kind;
  late String sort = app.settings.local('vocab_sort', 'df');
  late String level = app.settings.local('vocab_level', '');
  late bool hideKnown = app.settings.local('vocab_hide_known', true);
  final search = TextEditingController();
  String query = '';

  List<VocabItem> all = [];

  /// 当前排序和筛选下显示的词（生成单词本用）。
  List<VocabItem> _shown = [];
  Map<String, dynamic>? status;
  String? error;
  bool loading = false;
  Timer? _poll;

  @override
  String get practiceKind => 'vocab';

  @override
  void initState() {
    super.initState();
    all = cache.vocab();
    unawaited(refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> refresh({bool force = false}) async {
    _poll?.cancel();
    final hub = app.hub();
    if (hub == null) {
      setState(() => error = all.isEmpty ? '还没连上 Hub。高频词表由 Hub 读你的 EndNote 库生成，请先在设置里连接 Hub。' : null);
      return;
    }
    setState(() => loading = true);
    try {
      final st = await hub.corpusStatus();
      status = st;
      final at = asInt(st['updated_at']);
      if (at > 0 && (force || at != cache.updatedAt || all.isEmpty)) {
        final r = await hub.corpusVocab();
        all = [for (final e in asList(r['items'])) VocabItem.fromJson(asMap(e))];
        cache.saveVocab(all, at);
      }
      error = null;
      if (asStr(st['state']) == 'running') _poll = Timer(const Duration(seconds: 15), refresh);
    } on Exception catch (e) {
      error = all.isEmpty ? '$e' : null; // 有缓存就先用缓存
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _build({bool full = false}) async {
    final hub = app.hub();
    if (hub == null) return;
    await guarded(context, () => hub.corpusBuild(full: full));
    await refresh();
  }

  void _setFilter(String key, Object value) {
    app.settings.setLocal(key, value);
  }

  Future<void> _filters() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          void set(VoidCallback f) {
            setState(f);
            setS(() {});
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SectionTitle('排序'),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final e in vocabSorts.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: sort == e.key,
                      onSelected: (_) => set(() {
                        sort = e.key;
                        _setFilter('vocab_sort', sort);
                      }),
                    ),
                ]),
                const SectionTitle('难度（按普通英语里的词频）'),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  ChoiceChip(
                      label: const Text('全部'),
                      selected: level.isEmpty,
                      onSelected: (_) => set(() {
                            level = '';
                            _setFilter('vocab_level', level);
                          })),
                  for (final e in vocabLevels.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: level == e.key,
                      onSelected: (_) => set(() {
                        level = e.key;
                        _setFilter('vocab_level', level);
                      }),
                    ),
                ]),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('隐藏已认识的词'),
                  value: hideKnown,
                  onChanged: (v) => set(() {
                    hideKnown = v;
                    _setFilter('vocab_hide_known', v);
                  }),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final counts = <String, int>{};
    for (final x in all) {
      counts[x.kind] = (counts[x.kind] ?? 0) + 1;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('高频词汇'), actions: [
        if (kind != 'life' && all.isNotEmpty)
          IconButton(tooltip: '生成单词本', onPressed: _makeBook, icon: const Icon(Icons.library_add_outlined)),
        if (kind != 'life')
          IconButton(tooltip: '刷新', onPressed: loading ? null : () => refresh(force: true), icon: const Icon(Icons.refresh)),
        if (kind != 'life')
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'update') unawaited(_build());
              if (v == 'full') unawaited(_build(full: true));
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'update', child: Text('检查新文献（增量更新检索表）')),
              PopupMenuItem(value: 'full', child: Text('从头重建检索表（很慢）')),
            ],
          ),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in vocabKinds.entries)
              ChoiceChip(
                label: Text(e.key == 'life' || counts[e.key] == null ? e.value : '${e.value} ${counts[e.key]}'),
                selected: kind == e.key,
                onSelected: (_) => setState(() => kind = e.key),
              ),
          ]),
        ),
        Expanded(child: kind == 'life' ? const LifeSceneList() : _corpus(context)),
      ]),
    );
  }

  Widget _corpus(BuildContext context) {
    final st = status;
    final running = asStr(st?['state']) == 'running';
    if (all.isEmpty) {
      if (error != null) {
        return EmptyHint(
          icon: Icons.cloud_off,
          text: error!,
          action: OutlinedButton(onPressed: () => refresh(force: true), child: const Text('重试')),
        );
      }
      if (st == null) return const Center(child: CircularProgressIndicator());
      if (running) return ListView(children: [_buildingCard(context, st)]);
      if (asStr(st['state']) == 'error') {
        return EmptyHint(
          icon: Icons.error_outline,
          text: '上次建检索表出错了：${asStr(st['message'])}\n（多半是 Hub 还没选好 EndNote 文献库，或者库文件正被占用）',
          action: FilledButton(onPressed: _build, child: const Text('再试一次')),
        );
      }
      return EmptyHint(
        icon: Icons.manage_search,
        text: '还没建检索表。\nHub 会把 EndNote 库里每篇论文读一遍、切成句子、统计词频；第一次比较慢（几千篇要一两个小时），'
            '读到一部分就能先用，之后只处理新文献。',
        action: FilledButton.icon(onPressed: _build, icon: const Icon(Icons.play_arrow), label: const Text('开始建检索表')),
      );
    }
    final hide = hideKnown ? app.docs.knownWords() : <String>{};
    final shown = filterVocab(all, kind: kind, sort: sort, level: level, q: query, hide: hide);
    _shown = shown;
    final inDeck = app.study.cardBacks();
    final ql = query.trim().toLowerCase();
    final exact = shown.any((x) => x.w == ql);
    return Column(children: [
      if (running && st != null) _buildingCard(context, st),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: search,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '查词表，或者在论文里搜任何词、搭配', isDense: true),
              onChanged: (v) => setState(() => query = v),
            ),
          ),
          IconButton(tooltip: '排序和筛选', onPressed: _filters, icon: const Icon(Icons.tune)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            [
              '${shown.length} 个',
              vocabSorts[sort] ?? '',
              if (level.isNotEmpty) vocabLevels[level]!,
              if (hideKnown) '不含已认识',
            ].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: shown.length + (ql.length >= 2 && !exact ? 1 : 0),
          itemBuilder: (ctx, i) {
            if (ql.length >= 2 && !exact) {
              if (i == 0) {
                return ListTile(
                  leading: const Icon(Icons.manage_search),
                  title: Text('在论文里搜“${query.trim()}”的原句'),
                  onTap: () => _open(VocabItem(w: query.trim(), kind: 'search')),
                );
              }
              i--;
            }
            final x = shown[i];
            return ListTile(
              title: Text.rich(TextSpan(children: [
                TextSpan(text: x.w, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (x.ipa.isNotEmpty)
                  TextSpan(text: '  /${x.ipa}/', style: TextStyle(color: Theme.of(ctx).colorScheme.outline, fontSize: 13)),
              ])),
              subtitle: Text(
                [if (x.shortZh.isNotEmpty) x.shortZh, '${x.df} 篇论文 · ${x.freq} 次'].join('\n'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: inDeck.contains(x.w) ? Icon(Icons.check_circle, color: Theme.of(ctx).colorScheme.primary, size: 20) : null,
              onTap: () => _open(x),
            );
          },
        ),
      ),
    ]);
  }

  void _open(VocabItem x) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CorpusWordPage(item: x)));

  /// 按当前的排序和筛选，取前 N 个词生成一本单词本（随同步到每台设备）。
  Future<void> _makeBook() async {
    final shown = _shown;
    if (shown.isEmpty) {
      showMessage(context, '当前筛选下没有词');
      return;
    }
    final name = TextEditingController(
        text: ['我的论文高频词', vocabKinds[kind] ?? kind, if (level.isNotEmpty) vocabLevels[level] ?? level].join(' · '));
    var n = shown.length < 100 ? shown.length : 100;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('生成单词本'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: '名字')),
              const SizedBox(height: 12),
              Wrap(spacing: 6, children: [
                for (final c in {50, 100, 200, shown.length}.where((c) => c <= shown.length))
                  ChoiceChip(
                      label: Text(c == shown.length ? '全部 $c 个' : '前 $c 个'),
                      selected: n == c,
                      onSelected: (_) => setS(() => n = c)),
              ]),
              const SizedBox(height: 8),
              Text('按现在的排序和筛选取词${hideKnown ? '，已认识的词不放进去' : ''}。生成后在单词本里学，学过的词进复习。',
                  style: Theme.of(ctx).textTheme.bodySmall),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('生成')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final title = name.text.trim().isEmpty ? '我的论文高频词' : name.text.trim();
    final id = app.wordbooks.createBook(
      title: title,
      source: 'corpus',
      desc: '从我的 EndNote 库统计的${vocabKinds[kind] ?? ''}，${vocabSorts[sort] ?? ''}',
      words: [
        for (final x in shown.take(n))
          BookWord(w: x.w, zh: x.zh, ipa: x.ipa, kind: x.kind == 'term' ? 'term' : (x.kind == 'phrase' ? 'phrase' : 'word'), count: x.freq),
      ],
    );
    if (!mounted) return;
    final m = ScaffoldMessenger.maybeOf(context);
    m?.hideCurrentSnackBar();
    m?.showSnackBar(SnackBar(
      content: Text('已生成单词本《$title》（$n 个词）'),
      action: SnackBarAction(
          label: '去学', onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BookPage(bookId: id)))),
    ));
  }

  Widget _buildingCard(BuildContext context, Map<String, dynamic> st) {
    final done = asInt(st['done']), total = asInt(st['total']);
    final eta = asInt(st['eta']);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('正在建检索表：已读 $done / $total 篇${eta > 60 ? '，大约还要 ${(eta / 60).ceil()} 分钟' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: total > 0 ? done / total : null),
          const SizedBox(height: 6),
          Text('读到的部分每隔一会儿就会出现在词表里。Hub 在后台读，关掉应用也不影响。', style: Theme.of(context).textTheme.bodySmall),
        ]),
      ),
    );
  }
}

/// 一个词：音标、释义、在你的论文里出现的原句（尽量多、完整的句子），加入复习、标为认识、造句练习。
class CorpusWordPage extends StatefulWidget {
  const CorpusWordPage({super.key, required this.item});

  final VocabItem item;

  @override
  State<CorpusWordPage> createState() => _CorpusWordPageState();
}

class _CorpusWordPageState extends State<CorpusWordPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final cache = CorpusCache(app.db);
  List<Map<String, dynamic>> sents = [];
  int total = 0;
  bool capped = false;
  bool loading = true;
  bool offline = false;
  String? error;

  VocabItem get item => widget.item;

  @override
  String get practiceKind => 'vocab';

  @override
  String get practiceRef => item.w;

  @override
  void initState() {
    super.initState();
    final c = cache.sentences(item.w);
    if (c != null) _apply(c, replace: true);
    unawaited(_load());
  }

  void _apply(Map<String, dynamic> r, {bool replace = false}) {
    final items = [for (final e in asList(r['items'])) asMap(e)];
    sents = replace ? items : [...sents, ...items];
    total = asInt(r['total']);
    capped = r['capped'] == true;
  }

  Future<void> _load({bool more = false}) async {
    final hub = app.hub();
    if (hub == null) {
      setState(() {
        loading = false;
        offline = true;
        if (sents.isEmpty) error = '还没连上 Hub：原句要从 Hub 上的检索表里查。';
      });
      return;
    }
    setState(() => loading = true);
    try {
      final r = await hub.corpusSentences(item.w, offset: more ? sents.length : 0);
      _apply(r, replace: !more);
      if (!more) cache.saveSentences(item.w, r);
      error = null;
      offline = false;
    } on Exception catch (e) {
      offline = true;
      if (sents.isEmpty) error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  String get _ipa {
    if (item.ipa.isNotEmpty) return item.ipa;
    return app.dictionary?.lookup(item.w)?.ipa ?? '';
  }

  String get _zh {
    if (item.zh.isNotEmpty) return item.zh.replaceAll(r'\n', '\n');
    return app.dictionary?.lookup(item.w)?.zh.replaceAll(r'\n', '\n') ?? '';
  }

  void _addCard() {
    final best = sents.isEmpty ? '' : asStr(sents.first['text']);
    final zh = item.shortZh.isNotEmpty ? item.shortZh : _zh.split('\n').first;
    app.study.addCard(
      kind: item.kind == 'term' ? 'term' : (item.w.contains(' ') ? 'phrase' : 'word'),
      front: zh.isEmpty ? '（论文高频词）' : zh,
      back: item.w,
      note: [if (_ipa.isNotEmpty) '/$_ipa/', best].where((s) => s.isNotEmpty).join('\n'),
      source: {'from': 'corpus', if (sents.isNotEmpty) 'title': asStr(sents.first['title'])},
    );
    practiceItems++;
    setState(() {});
    showMessage(context, '已加入复习');
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final theme = Theme.of(context);
    final inDeck = app.study.cardBacks().contains(item.w.toLowerCase());
    final known = app.docs.isKnown(item.w);
    final kindName = vocabKinds[item.kind];
    return Scaffold(
      appBar: AppBar(title: Text(item.w, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Row(children: [
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(text: item.w, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
              if (_ipa.isNotEmpty) TextSpan(text: '   /$_ipa/', style: TextStyle(color: theme.colorScheme.outline)),
            ])),
          ),
          SpeakButton(item.w),
          SpeakButton(item.w, rate: 0.6, icon: Icons.slow_motion_video, tooltip: '慢速'),
        ]),
        if (_zh.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: SelectableText(_zh)),
        if (item.df > 0 || kindName != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text([?kindName, if (item.df > 0) '${item.df} 篇论文里出现 ${item.freq} 次'].join(' · '),
                style: theme.textTheme.bodySmall),
          ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          FilledButton.tonalIcon(
            onPressed: inDeck ? null : _addCard,
            icon: Icon(inDeck ? Icons.check : Icons.add),
            label: Text(inDeck ? '已在复习里' : '加入复习'),
          ),
          OutlinedButton.icon(
            onPressed: () {
              app.docs.setKnown(item.w, !known);
              showMessage(context, known ? '已取消“认识”' : '已标为认识：词表里默认不再显示，生词标注也会跳过它');
            },
            icon: Icon(known ? Icons.undo : Icons.done_all),
            label: Text(known ? '取消认识' : '认识了'),
          ),
        ]),
        const SizedBox(height: 12),
        UsePractice(word: item.w, meaning: item.shortZh, example: sents.isEmpty ? '' : asStr(sents.first['text'])),
        const SizedBox(height: 8),
        SectionTitle(total > 0 ? '论文原句（${capped ? '$total+' : '$total'} 句）' : '论文原句'),
        if (offline && sents.isNotEmpty)
          Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('离线：显示的是上次看过的部分。', style: theme.textTheme.bodySmall)),
        if (error != null && sents.isEmpty) Text(error!, style: TextStyle(color: theme.colorScheme.error)),
        if (!loading && error == null && sents.isEmpty) const Text('你的论文里没找到这个词的完整句子。'),
        for (final s in sents) _SentenceCard(key: ValueKey(s['id']), s: s),
        if (loading) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
        if (!loading && sents.length < total && !offline)
          Center(
            child: TextButton.icon(
              onPressed: () => _load(more: true),
              icon: const Icon(Icons.expand_more),
              label: Text('再看 ${min(30, total - sents.length)} 句（还有 ${total - sents.length} 句）'),
            ),
          ),
      ]),
    );
  }
}

class _SentenceCard extends StatelessWidget {
  const _SentenceCard({super.key, required this.s});

  final Map<String, dynamic> s;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = asStr(s['text']);
    final title = asStr(s['title']);
    final rid = s['rid'];
    final page = asInt(s['page']);
    final year = asStr(s['year']);
    final source = {'title': title, 'hub_id': ?rid, if (page > 0) 'page': page};
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SelectableText.rich(TextSpan(
            style: theme.textTheme.bodyLarge,
            children: [
              for (final (part, hit) in splitBySpans(text, asList(s['spans'])))
                TextSpan(
                  text: part,
                  style: hit ? TextStyle(fontWeight: FontWeight.w700, color: theme.colorScheme.primary) : null,
                ),
            ],
          )),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: Text(
                [title, if (year.isNotEmpty) year, if (page > 0) '第 $page 页'].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
            SpeakButton(text),
            IconButton(
              tooltip: '析句、翻译、收藏',
              icon: const Icon(Icons.account_tree_outlined),
              onPressed: () => showSentenceSheet(context, text, source: source),
            ),
            if (rid != null)
              IconButton(
                tooltip: '打开 PDF 原文',
                icon: const Icon(Icons.picture_as_pdf_outlined),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => PdfAnnotatorPage(paper: {'id': rid, 'title': title}, initialPage: page > 0 ? page : null))),
              ),
          ]),
        ]),
      ),
    );
  }
}

/// 用这个词造句：说或打字，AI 判断用得对不对，给出更自然的说法和两个例句；可以加入句子本。
class UsePractice extends StatefulWidget {
  const UsePractice({super.key, required this.word, required this.meaning, required this.example});

  final String word;
  final String meaning;
  final String example;

  @override
  State<UsePractice> createState() => _UsePracticeState();
}

class _UsePracticeState extends State<UsePractice> {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  bool open = false;
  bool busy = false;
  bool saved = false;
  Map<String, dynamic>? result;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> _check(String attempt) async {
    if (attempt.trim().isEmpty || busy) return;
    setState(() => busy = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(
            Prompts.wordUse(word: widget.word, meaning: widget.meaning, example: widget.example, attempt: attempt.trim())));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) {
        result = r;
        saved = false;
      }
    });
    if (r != null) app.docs.record('word_use', {'w': widget.word, 'ok': r['ok'] == true});
  }

  Future<void> _fromVoice(Pcm pcm) async {
    final text = await app.speech.transcribe(pcm, context: app.asrContext('${widget.word}. ${widget.example}'));
    if (!mounted) return;
    if (text.isEmpty) {
      showMessage(context, '没有识别出内容，请再说一次');
      return;
    }
    input.text = text;
    await _check(text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = result;
    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ListTile(
          leading: const Icon(Icons.edit_note),
          title: Text('用“${widget.word}”造句'),
          subtitle: const Text('说或写一句和你的研究、工作或生活有关的话，AI 帮你改'),
          trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() => open = !open),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: input,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(hintText: 'I think ... ${widget.word} ...', border: const OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                FilledButton(onPressed: busy ? null : () => _check(input.text), child: Text(busy ? '正在看…' : '检查')),
                RecordButton(onDone: _fromVoice, big: false, label: '用说的'),
              ]),
              if (r != null) ...[
                const SizedBox(height: 10),
                Text(r['ok'] == true ? '用得对 ✓' : '再改改：', style: TextStyle(fontWeight: FontWeight.w600, color: theme.colorScheme.primary)),
                const SizedBox(height: 4),
                Row(children: [
                  Expanded(child: SelectableText(asStr(r['better']), style: theme.textTheme.bodyLarge)),
                  SpeakButton(asStr(r['better'])),
                ]),
                if (asStr(r['zh']).isNotEmpty) Text(asStr(r['zh']), style: theme.textTheme.bodySmall),
                if (asStr(r['why']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(asStr(r['why']))),
                for (final m in asList(r['more']).map(asStr).where((s) => s.isNotEmpty))
                  Row(children: [
                    const Text('· '),
                    Expanded(child: SelectableText(m)),
                    SpeakButton(m),
                  ]),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: saved
                        ? null
                        : () {
                            app.study.addCard(
                              kind: 'sentence',
                              front: asStr(r['zh']).isEmpty ? '用 ${widget.word} 造句' : asStr(r['zh']),
                              back: asStr(r['better']),
                              note: asStr(r['why']),
                              source: {'from': 'word_use', 'word': widget.word},
                            );
                            setState(() => saved = true);
                          },
                    icon: Icon(saved ? Icons.check : Icons.bookmark_add_outlined),
                    label: Text(saved ? '已加入句子本' : '加入句子本'),
                  ),
                ),
              ],
            ]),
          ),
      ]),
    );
  }
}
