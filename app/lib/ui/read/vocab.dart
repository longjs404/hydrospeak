import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';

const termColor = Color(0x4D64A8F5);
const wordColor = Color(0x59FFC83D);

/// 一篇论文的生词（Hub 挑出的术语和难词），以及在段落里找到它们的正则。
class VocabSet {
  VocabSet(List<Map<String, dynamic>> items, {Set<String> known = const {}})
      : items = items.where((i) => !known.contains(asStr(i['key']).toLowerCase())).toList() {
    final forms = <String>{};
    for (final it in this.items) {
      for (final f in [asStr(it['text']), asStr(it['key']), ...asList(it['forms']).map((e) => asStr(e))]) {
        final k = f.trim().toLowerCase();
        if (k.length < 2) continue;
        bySurface.putIfAbsent(k, () => it);
        forms.add(k);
      }
    }
    final sorted = forms.toList()..sort((a, b) => b.length.compareTo(a.length));
    pattern = sorted.isEmpty
        ? null
        : RegExp('(?<![A-Za-z])(?:${sorted.map(RegExp.escape).join('|')})(?![A-Za-z])', caseSensitive: false);
  }

  final List<Map<String, dynamic>> items;
  final Map<String, Map<String, dynamic>> bySurface = {};
  RegExp? pattern;

  int get terms => items.where((i) => i['kind'] == 'term').length;

  int get words => items.length - terms;

  /// 段落文字 → (起点, 终点, 生词) 列表。
  List<(int, int, Map<String, dynamic>)> find(String text) => [
        if (pattern != null)
          for (final m in pattern!.allMatches(text))
            if (bySurface[m[0]!.toLowerCase()] != null) (m.start, m.end, bySurface[m[0]!.toLowerCase()]!),
      ];
}

/// 鼠标悬停时显示的小卡片：词、美式音标、中文。
class VocabTip extends StatelessWidget {
  const VocabTip({super.key, required this.item});

  final Map<String, dynamic> item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ipa = asStr(item['ipa']);
    return Material(
      elevation: 6,
      color: theme.colorScheme.inverseSurface,
      borderRadius: BorderRadius.circular(8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.rich(TextSpan(children: [
              TextSpan(text: asStr(item['text'], asStr(item['key'])), style: const TextStyle(fontWeight: FontWeight.w600)),
              if (ipa.isNotEmpty) TextSpan(text: '  /$ipa/'),
            ]), style: TextStyle(color: theme.colorScheme.onInverseSurface, fontSize: 13)),
            const SizedBox(height: 2),
            Text(asStr(item['zh']),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.colorScheme.onInverseSurface, fontSize: 14)),
          ]),
        ),
      ),
    );
  }
}

/// 本篇生词：勾选后写进 EndNote 关联的 PDF 原文件；可以标“已认识”、加入词汇本、按上下文改释义。
class VocabPanel extends StatefulWidget {
  const VocabPanel({super.key, required this.paperId, required this.vocab, required this.source, required this.onChanged});

  final int paperId;
  final VocabSet vocab;
  final Map<String, dynamic> source;

  /// 生词有变化（已认识、释义改了）时通知阅读页刷新高亮。
  final void Function() onChanged;

  @override
  State<VocabPanel> createState() => _VocabPanelState();
}

class _VocabPanelState extends State<VocabPanel> {
  late final AppState app = appOf(context, listen: false);
  late final Set<String> picked = {for (final i in widget.vocab.items) asStr(i['key'])};
  bool busy = false;
  String status = '';
  Map<String, dynamic>? pdfState;

  List<Map<String, dynamic>> get items => widget.vocab.items;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadState());
  }

  Future<void> _loadState() async {
    final hub = app.hub();
    if (hub == null) return;
    try {
      final st = await hub.annotationStatus(widget.paperId);
      if (mounted) setState(() => pdfState = st);
    } on Exception {
      // 没有 PDF 或连不上：不影响列表
    }
  }

  Future<void> _refineWithAi() async {
    final list = items.where((i) => picked.contains(asStr(i['key']))).toList();
    if (list.isEmpty) return;
    setState(() {
      busy = true;
      status = '正在按上下文改释义…';
    });
    var changed = 0;
    try {
      for (var start = 0; start < list.length; start += 40) {
        final batch = list.skip(start).take(40).toList();
        final r = await app.llm.chatJson(
            Prompts.vocabGloss([
              for (final i in batch) {'key': asStr(i['key']), 'text': asStr(i['text']), 'example': asStr(i['example'])},
            ]),
            maxTokens: 2500);
        final byKey = {for (final x in asList(r['items']).map(asMap)) asStr(x['key']): asStr(x['zh'])};
        for (final i in batch) {
          final zh = byKey[asStr(i['key'])] ?? '';
          if (zh.isNotEmpty && zh != i['zh']) {
            i['zh'] = zh;
            changed++;
          }
        }
        if (mounted) setState(() => status = '已改 $changed 个释义…');
      }
      status = '按上下文改好了 $changed 个释义';
      widget.onChanged();
    } on Exception catch (e) {
      status = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> _confirmWrite() async {
    if (app.db.meta('annot_confirmed') == '1') return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('写入 PDF 原文件'),
        content: const Text('生词会作为高亮批注写进 EndNote 关联的那个 PDF 文件，在 EndNote、Acrobat 等阅读器里都能看到，'
            '鼠标停在高亮上显示中文和音标。\n\n'
            '· 只增删 HydroSpeak 自己的批注，你自己的批注不受影响；\n'
            '· 第一次修改前，Hub 会把原文件备份到它的数据目录；\n'
            '· 如果这篇 PDF 正在 EndNote 里打开，请先关掉再写入。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('写入')),
        ],
      ),
    );
    if (ok == true) app.db.setMeta('annot_confirmed', '1');
    return ok == true;
  }

  Future<void> _write() async {
    final hub = app.hub();
    final list = items.where((i) => picked.contains(asStr(i['key']))).toList();
    if (hub == null || list.isEmpty || !await _confirmWrite()) return;
    setState(() {
      busy = true;
      status = '正在写入 PDF…';
    });
    try {
      final r = await hub.annotate(widget.paperId,
          [for (final i in list) {'key': i['key'], 'kind': i['kind'], 'text': i['text'], 'zh': i['zh'], 'ipa': i['ipa']}],
          density: app.settings.annotDensity, style: app.settings.annotStyle);
      final pages = asList(r['pages']);
      status = '已在 ${pages.length} 页写入 ${r['added']} 处标注${asInt(r['removed']) > 0 ? '（替换了上次的 ${r['removed']} 处）' : ''}。'
          '${asStr(r['backup']).isNotEmpty ? '\n原文件备份：${asStr(r['backup'])}' : ''}';
      await _loadState();
    } on Exception catch (e) {
      status = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _remove() async {
    final hub = app.hub();
    if (hub == null) return;
    setState(() => busy = true);
    try {
      final r = await hub.removeAnnotations(widget.paperId);
      status = '已去掉 ${r['removed']} 处 HydroSpeak 标注';
      await _loadState();
    } on Exception catch (e) {
      status = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _known(Map<String, dynamic> it) {
    app.docs.setKnown(asStr(it['key']), true);
    setState(() {
      items.remove(it);
      picked.remove(asStr(it['key']));
    });
    widget.onChanged();
  }

  void _addAll() {
    var n = 0;
    for (final it in items.where((i) => picked.contains(asStr(i['key'])))) {
      final before = app.study.cardCount;
      app.study.addCard(
        kind: it['kind'] == 'term' ? 'term' : 'word',
        front: asStr(it['zh']),
        back: asStr(it['text'], asStr(it['key'])),
        note: [if (asStr(it['ipa']).isNotEmpty) '/${asStr(it['ipa'])}/', asStr(it['example'])].where((s) => s.isNotEmpty).join('\n'),
        source: {'from': 'reading', ...widget.source},
      );
      if (app.study.cardCount > before) n++;
    }
    setState(() => status = n == 0 ? '都已经在词汇本里了' : '已加入词汇本 $n 个（每天按记忆曲线复习）');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final annotated = asInt(pdfState?['count']);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (ctx, sc) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('本篇生词 ${items.length} 个（术语 ${widget.vocab.terms}，难词 ${widget.vocab.words}）', style: theme.textTheme.titleMedium),
            Text(
                pdfState == null
                    ? '勾选的词可以写进 PDF 原文件：鼠标停在高亮上显示中文和音标'
                    : annotated > 0
                        ? 'PDF 里已有 $annotated 处 HydroSpeak 标注${pdfState!['backup'] == true ? '（已备份原文件）' : ''}'
                        : 'PDF 里还没有 HydroSpeak 标注',
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                  onPressed: busy || picked.isEmpty ? null : _write,
                  icon: const Icon(Icons.border_color, size: 18),
                  label: Text('写入 PDF（${picked.length}）')),
              if (app.llm.available)
                OutlinedButton.icon(
                    onPressed: busy ? null : _refineWithAi, icon: const Icon(Icons.auto_awesome, size: 18), label: const Text('按上下文改释义')),
              OutlinedButton.icon(onPressed: busy ? null : _addAll, icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('加入词汇本')),
              if (annotated > 0)
                TextButton.icon(onPressed: busy ? null : _remove, icon: const Icon(Icons.layers_clear, size: 18), label: const Text('撤销 PDF 标注')),
              TextButton(
                  onPressed: () => setState(() => picked.length == items.length ? picked.clear() : picked.addAll(items.map((i) => asStr(i['key'])))),
                  child: Text(picked.length == items.length ? '全不选' : '全选')),
            ]),
            if (busy) const LinearProgressIndicator(),
            if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: SelectableText(status)),
          ]),
        ),
        const Divider(height: 1),
        Expanded(
          child: items.isEmpty
              ? const EmptyHint(icon: Icons.check_circle_outline, text: '这篇没有需要标注的生词（或者都已标为认识）')
              : ListView.builder(
                  controller: sc,
                  itemCount: items.length,
                  itemBuilder: (ctx, i) {
                    final it = items[i];
                    final key = asStr(it['key']);
                    final ipa = asStr(it['ipa']);
                    return CheckboxListTile(
                      dense: true,
                      value: picked.contains(key),
                      onChanged: (v) => setState(() => v == true ? picked.add(key) : picked.remove(key)),
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text.rich(TextSpan(children: [
                        TextSpan(
                            text: asStr(it['text'], key),
                            style: TextStyle(
                                fontWeight: FontWeight.w600, backgroundColor: it['kind'] == 'term' ? termColor : wordColor)),
                        if (ipa.isNotEmpty) TextSpan(text: '  /$ipa/', style: theme.textTheme.bodySmall),
                        TextSpan(text: '  ×${asInt(it['count'])}', style: theme.textTheme.bodySmall),
                      ])),
                      subtitle: Text(asStr(it['zh']), maxLines: 2, overflow: TextOverflow.ellipsis),
                      secondary: Row(mainAxisSize: MainAxisSize.min, children: [
                        SpeakButton(asStr(it['text'], key)),
                        IconButton(tooltip: '已认识（以后不标）', icon: const Icon(Icons.done_all), onPressed: () => _known(it)),
                      ]),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

/// 读取（并缓存）一篇论文的生词。先返回本机缓存，再从 Hub 更新。
Future<List<Map<String, dynamic>>> loadVocab(AppState app, int paperId, {bool refresh = false}) async {
  final s = app.settings;
  final cacheKey = 'vocab:$paperId:${s.vocabLevel}:${s.vocabTerms}:${s.vocabWords}';
  if (!refresh) {
    final hit = app.db.cacheGet(cacheKey);
    if (hit != null) return asList(jsonDecode(hit)).map(asMap).toList();
  }
  final hub = app.hub();
  if (hub == null) return [];
  final r = await hub.vocab(paperId, level: s.vocabLevel, terms: s.vocabTerms, words: s.vocabWords);
  final items = asList(r['items']).map(asMap).toList();
  app.db.cachePut(cacheKey, jsonEncode(items), DateTime.now().millisecondsSinceEpoch);
  return items;
}

/// 包一层：把异步结果交给回调（阅读页用）。
void refreshVocabLater(AppState app, int paperId, void Function(List<Map<String, dynamic>>) done, void Function(Object) fail) {
  unawaited(loadVocab(app, paperId, refresh: true).then(done, onError: fail));
}
