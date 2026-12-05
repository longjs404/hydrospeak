import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../common.dart';
import '../listen/listening_page.dart';
import '../shell.dart';
import 'reader_page.dart';
import 'vocab_list_page.dart';

/// 论文标识：有 DOI 用 DOI，否则用 EndNote 记录号（三台设备共用同一个库，所以一致）。
String paperKeyOf(Map<String, dynamic> p) =>
    asStr(p['doi']).isNotEmpty ? 'doi:${asStr(p['doi'])}' : 'enl:${asInt(p['id'])}';

/// EndNote 文献列表（经 Hub 读取口袋盘电脑上的 DailyRead 库），按 ReadNum 从新到旧。
class PapersPage extends StatefulWidget {
  const PapersPage({super.key});

  @override
  State<PapersPage> createState() => _PapersPageState();
}

class _PapersPageState extends State<PapersPage> {
  List<Map<String, dynamic>>? papers;
  String? error;
  String query = '';
  bool onlyPdf = true;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final app = appOf(context, listen: false);
    final hub = app.hub();
    if (hub == null) {
      setState(() => error = '还没有设置 Hub：在 设置 › Hub 里填写地址和令牌后，就能读到 EndNote 里的论文。');
      return;
    }
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final list = await hub.papers();
      app.db.cachePut('papers', '${list.length}', DateTime.now().millisecondsSinceEpoch);
      if (mounted) setState(() => papers = list);
    } on Exception catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      hub.close();
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final progress = app.study.readingProgress();
    final all = papers ?? const <Map<String, dynamic>>[];
    final q = query.trim().toLowerCase();
    final shown = all.where((p) {
      if (onlyPdf && p['has_pdf'] != true) return false;
      if (q.isEmpty) return true;
      return '${p['title']} ${p['journal']} ${asList(p['authors']).join(' ')} ${p['readnum']} ${p['label']}'
          .toLowerCase()
          .contains(q);
    }).toList();
    final suggestion = shown.where((p) => p['has_pdf'] == true && !progress.containsKey(paperKeyOf(p))).firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('精读论文'), actions: [
        IconButton(
          tooltip: '高频词汇（配论文原句）',
          icon: const Icon(Icons.local_library_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VocabListPage())),
        ),
        IconButton(
          tooltip: '听力：论文播客、精听训练',
          icon: const Icon(Icons.headphones),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ListeningPage())),
        ),
        IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: loading ? null : _load),
      ]),
      body: error != null
          ? EmptyHint(
              icon: Icons.cloud_off,
              text: error!,
              action: Wrap(spacing: 8, children: [
                OutlinedButton(onPressed: _load, child: const Text('重试')),
                FilledButton(onPressed: () => AppShell.goTo(context, 5), child: const Text('去设置')),
              ]),
            )
          : papers == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
                  TextField(
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索标题、期刊、作者、ReadNum、Label'),
                    onChanged: (v) => setState(() => query = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('只看有 PDF 的'),
                    value: onlyPdf,
                    onChanged: (v) => setState(() => onlyPdf = v),
                  ),
                  if (suggestion != null && q.isEmpty) ...[
                    const SectionTitle('今日一篇'),
                    _PaperTile(paper: suggestion, progress: progress[paperKeyOf(suggestion)], highlight: true),
                    const SectionTitle('全部'),
                  ],
                  Text('共 ${shown.length} 篇', style: Theme.of(context).textTheme.bodySmall),
                  for (final p in shown) _PaperTile(paper: p, progress: progress[paperKeyOf(p)]),
                ]),
    );
  }
}

class _PaperTile extends StatelessWidget {
  const _PaperTile({required this.paper, this.progress, this.highlight = false});

  final Map<String, dynamic> paper;
  final Map<String, Object?>? progress;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final num = paper['readnum'];
    final total = (progress?['total'] as int?) ?? 0;
    final at = (progress?['para_index'] as int?) ?? 0;
    final pct = total > 0 ? (at + 1) / total : 0.0;
    final retell = progress?['retell_score'] as double?;
    final authors = asList(paper['authors']);
    return Card(
      color: highlight ? Theme.of(context).colorScheme.primaryContainer : null,
      child: ListTile(
        title: Text(asStr(paper['title']), maxLines: 3, overflow: TextOverflow.ellipsis),
        subtitle: Text([
          if (num != null) '#$num',
          if (authors.isNotEmpty) '${asStr(authors.first).split(',').first}${asInt(paper['n_authors']) > 1 ? ' 等' : ''}',
          if (asStr(paper['journal']).isNotEmpty) asStr(paper['journal']),
          if (paper['year'] != null) '${paper['year']}',
          if (total > 0) '已读 ${(pct * 100).clamp(0, 100).toStringAsFixed(0)}%',
          if (retell != null) '复述 ${retell.toStringAsFixed(0)} 分',
        ].join(' · ')),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (paper['has_md'] == true) const Tooltip(message: '有要点笔记', child: Icon(Icons.notes, size: 18)),
          if (paper['has_pdf'] != true) const Tooltip(message: '没有 PDF', child: Icon(Icons.block, size: 18)),
        ]),
        onTap: paper['has_pdf'] == true
            ? () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReaderPage(paper: paper)))
            : () => showMessage(context, '这篇在 EndNote 里没有 PDF 附件'),
      ),
    );
  }
}
