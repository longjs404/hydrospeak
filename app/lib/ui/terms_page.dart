import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/util.dart';
import '../services/prompts.dart';
import 'common.dart';
import 'speak/practice_page.dart';

/// 个人术语库：从 EndNote 全库统计你真正高频遇到的术语和搭配，补全中文、音标、重音后加入复习。
class TermsPage extends StatefulWidget {
  const TermsPage({super.key});

  @override
  State<TermsPage> createState() => _TermsPageState();
}

class _TermsPageState extends State<TermsPage> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final terms = app.study.terms(query: query);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('术语'),
          bottom: const TabBar(tabs: [Tab(text: '我的术语库'), Tab(text: '从文献中发现')]),
          actions: [
            if (terms.isNotEmpty)
              IconButton(
                tooltip: '跟读全部术语',
                icon: const Icon(Icons.record_voice_over),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PracticePage(
                          title: '术语发音',
                          kind: 'drill',
                          items: [
                            for (final t in terms)
                              PracticeItem(text: asStr(t['term']), ipa: asStr(t['ipa']), stress: asStr(t['stress']), zh: asStr(t['zh'])),
                          ],
                        ))),
              ),
          ],
        ),
        body: TabBarView(children: [
          ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
            TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索术语或中文'),
              onChanged: (v) => setState(() => query = v),
            ),
            const SizedBox(height: 8),
            if (terms.isEmpty)
              const EmptyHint(icon: Icons.translate, text: '术语库还是空的。\n精读时查词可以加入，也可以到“从文献中发现”里批量添加。'),
            for (final t in terms)
              Card(
                child: ListTile(
                  title: Text(asStr(t['term'])),
                  subtitle: Text([asStr(t['zh']), asStr(t['stress']), asStr(t['ipa'])].where((s) => s.isNotEmpty).join('  ·  ')),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    SpeakButton(asStr(t['term'])),
                    IconButton(
                      icon: Icon(t['starred'] == 1 ? Icons.star : Icons.star_border),
                      onPressed: () => app.study.starTerm(asStr(t['term']), t['starred'] != 1),
                    ),
                  ]),
                  onTap: () => _detail(context, t),
                ),
              ),
          ]),
          const _DiscoverTab(),
        ]),
      ),
    );
  }

  void _detail(BuildContext context, Map<String, Object?> t) {
    final examples = asList(jsonDecode(asStr(t['examples'], '[]'))).map(asMap).toList();
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), children: [
          Row(children: [
            Expanded(child: Text(asStr(t['term']), style: Theme.of(ctx).textTheme.headlineSmall)),
            SpeakButton(asStr(t['term'])),
            SpeakButton(asStr(t['term']), rate: 0.7, icon: Icons.slow_motion_video),
          ]),
          Text([asStr(t['ipa']), asStr(t['stress'])].where((s) => s.isNotEmpty).join('   ')),
          const SizedBox(height: 8),
          Text(asStr(t['zh']), style: Theme.of(ctx).textTheme.titleMedium),
          if (asStr(t['note']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(asStr(t['note']))),
          if (examples.isNotEmpty) const SectionTitle('原文例句'),
          for (final e in examples)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(asStr(e['text'])),
              subtitle: Text(asStr(e['title'])),
              trailing: SpeakButton(asStr(e['text'])),
            ),
        ]),
      ),
    );
  }
}

class _DiscoverTab extends StatefulWidget {
  const _DiscoverTab();

  @override
  State<_DiscoverTab> createState() => _DiscoverTabState();
}

class _DiscoverTabState extends State<_DiscoverTab> with AutomaticKeepAliveClientMixin {
  Map<String, dynamic>? status;
  List<Map<String, dynamic>> candidates = [];
  final Set<String> picked = {};
  String? error;
  bool enriching = false;
  String enrichMsg = '';
  Timer? _poll;
  late final AppState app = appOf(context, listen: false);

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final hub = app.hub();
    if (hub == null) {
      setState(() => error = '还没有设置 Hub');
      return;
    }
    try {
      final r = await hub.terms();
      if (!mounted) return;
      final st = asMap(r['status']);
      final res = asMap(r['result']);
      final mine = {for (final t in app.study.terms()) asStr(t['term']).toLowerCase()};
      setState(() {
        error = null;
        status = st;
        candidates = asList(res['terms']).map(asMap).where((t) => !mine.contains(asStr(t['term']).toLowerCase())).toList();
      });
      if (st['state'] == 'running') {
        _poll?.cancel();
        _poll = Timer(const Duration(seconds: 2), _refresh);
      }
    } on Exception catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      hub.close();
    }
  }

  Future<void> _scan() async {
    final hub = app.hub();
    if (hub == null) return;
    await guarded(context, () => hub.scanTerms());
    hub.close();
    await _refresh();
  }

  Future<void> _enrich() async {
    final chosen = candidates.where((c) => picked.contains(asStr(c['term']))).toList();
    if (chosen.isEmpty) return;
    setState(() {
      enriching = true;
      enrichMsg = '正在补全 0/${chosen.length}';
    });
    var added = 0;
    for (var i = 0; i < chosen.length; i += 15) {
      final batch = chosen.sublist(i, i + 15 > chosen.length ? chosen.length : i + 15);
      final items = [
        for (final c in batch)
          {
            'term': asStr(c['term']),
            'example': asList(c['examples']).isEmpty ? '' : asStr(asMap(asList(c['examples']).first)['text']),
            'hint_zh': asStr(c['zh']),
          },
      ];
      final r = await guarded(context, () => app.llm.chatJson(Prompts.enrichTerms(items), maxTokens: 3000));
      if (r == null) break;
      final byTerm = {for (final e in asList(r['items']).map(asMap)) asStr(e['term']).toLowerCase(): e};
      for (final c in batch) {
        final e = byTerm[asStr(c['term']).toLowerCase()] ?? const {};
        if (e['keep'] == false) continue;
        final zh = asStr(e['zh'], asStr(c['zh']));
        final examples = asList(c['examples']).map(asMap).toList();
        app.study.upsertTerm({
          'term': asStr(c['term']),
          'zh': zh,
          'ipa': asStr(e['ipa']),
          'stress': asStr(e['stress']),
          'note': [asList(e['collocations']).join('; '), asStr(e['note'])].where((s) => s.isNotEmpty).join('｜'),
          'examples': examples,
          'source': 'library',
        });
        app.study.addCard(
          kind: 'term',
          front: zh.isEmpty ? '（文献高频术语）' : zh,
          back: asStr(c['term']),
          note: [asStr(e['ipa']), asStr(e['stress']), if (examples.isNotEmpty) asStr(examples.first['text'])]
              .where((s) => s.isNotEmpty)
              .join('\n'),
          source: {'from': 'library-scan'},
        );
        added++;
      }
      if (mounted) setState(() => enrichMsg = '正在补全 ${i + batch.length}/${chosen.length}');
    }
    if (!mounted) return;
    setState(() {
      enriching = false;
      picked.clear();
    });
    showMessage(context, '已加入 $added 个术语');
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final st = status;
    final running = st?['state'] == 'running';
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      const Text('Hub 会扫描 EndNote 库里所有 PDF 和摘要（以及 Hub 设置里你自己的稿件文件夹），找出你最常遇到的术语和搭配。'),
      const SizedBox(height: 8),
      if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      Row(children: [
        FilledButton.icon(
          onPressed: running || error != null ? null : _scan,
          icon: const Icon(Icons.search),
          label: Text(candidates.isEmpty ? '开始扫描' : '重新扫描'),
        ),
        const SizedBox(width: 12),
        if (st != null)
          Expanded(
            child: Text(running ? '扫描中 ${st['done']}/${st['total']}' : asStr(st['message']),
                style: Theme.of(context).textTheme.bodySmall),
          ),
      ]),
      if (running) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
      if (candidates.isNotEmpty) ...[
        const SizedBox(height: 12),
        Row(children: [
          Text('候选 ${candidates.length} 个（已在术语库里的不再显示）'),
          const Spacer(),
          TextButton(onPressed: () => setState(() => picked.addAll(candidates.take(30).map((c) => asStr(c['term'])))), child: const Text('选前 30 个')),
        ]),
        if (enriching) Padding(padding: const EdgeInsets.all(8), child: Text(enrichMsg)),
        FilledButton(
          onPressed: picked.isEmpty || enriching || !app.llm.available ? null : _enrich,
          child: Text(app.llm.available ? '补全中文、音标、重音并加入（${picked.length}）' : '需要先配置大模型'),
        ),
        const SizedBox(height: 8),
        for (final c in candidates)
          CheckboxListTile(
            value: picked.contains(asStr(c['term'])),
            onChanged: (v) => setState(() => v == true ? picked.add(asStr(c['term'])) : picked.remove(asStr(c['term']))),
            title: Text(asStr(c['term'])),
            subtitle: Text([
              if (asStr(c['zh']).isNotEmpty) asStr(c['zh']),
              '出现 ${c['count']} 次 · ${c['df']} 篇',
              if (asList(c['examples']).isNotEmpty) asStr(asMap(asList(c['examples']).first)['text']),
            ].join('\n'), maxLines: 4, overflow: TextOverflow.ellipsis),
            isThreeLine: true,
          ),
      ],
    ]);
  }
}
