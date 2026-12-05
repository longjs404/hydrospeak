import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import 'text_feedback.dart';

/// 读后写摘要：读一篇论文的摘要（或贴一段文字），藏起原文，用自己的话写 3～5 句；
/// AI 对照原文看要点、准确性、有没有照抄，给出改正版和参考摘要。
class SummaryPage extends StatefulWidget {
  const SummaryPage({super.key, this.title, this.text, this.ref});

  final String? title;
  final String? text;

  /// 文献标识（保存历史用）
  final String? ref;

  @override
  State<SummaryPage> createState() => _SummaryPageState();
}

class _SummaryPageState extends State<SummaryPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final input = TextEditingController();
  final paste = TextEditingController();
  String title = '';
  String source = '';
  String ref = '';
  bool hidden = false;
  bool loading = false;
  bool busy = false;
  String? error;
  Map<String, dynamic>? feedback;
  List<Map<String, dynamic>> papers = [];

  @override
  String get practiceKind => 'summary';

  @override
  String get practiceRef => ref;

  @override
  void initState() {
    super.initState();
    if (widget.text != null && widget.text!.trim().isNotEmpty) {
      title = widget.title ?? '';
      source = widget.text!.trim();
      ref = widget.ref ?? '';
    } else {
      unawaited(_pick());
    }
  }

  @override
  void dispose() {
    input.dispose();
    paste.dispose();
    super.dispose();
  }

  /// 从文献库里挑一篇有摘要的：没写过摘要的优先，随机挑。
  Future<void> _pick() async {
    final hub = app.hub();
    if (hub == null) {
      setState(() => error = '没连上 Hub：可以在下面贴一段英文来练。');
      return;
    }
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (papers.isEmpty) papers = (await hub.papers()).where((p) => p['has_abstract'] == true).toList();
      if (papers.isEmpty) throw Exception('文献库里没有带摘要的文献。');
      final done = {for (final (id, _, _) in app.docs.all('summary')) id};
      final fresh = papers.where((p) => !done.contains('enl:${p['id']}')).toList();
      final pool = fresh.isEmpty ? papers : fresh.take(40).toList();
      final p = pool[Random().nextInt(pool.length)];
      final d = await hub.paper(asInt(p['id']));
      setState(() {
        title = asStr(d['title']);
        source = asStr(d['abstract']).trim();
        ref = 'enl:${p['id']}';
        hidden = false;
        feedback = null;
        input.clear();
      });
    } on Exception catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  void _usePaste() {
    final t = paste.text.trim();
    if (t.length < 80) {
      showMessage(context, '至少贴一段完整的文字（一百多个字母以上）');
      return;
    }
    setState(() {
      title = '自己贴的文字';
      source = t;
      ref = 'paste:${t.hashCode}';
      hidden = false;
      feedback = null;
      input.clear();
      error = null;
    });
  }

  Future<void> _submit() async {
    final text = input.text.trim();
    if (text.isEmpty || busy) return;
    if (!app.llm.available) {
      showMessage(context, '先在设置里配置大模型，才能批改');
      return;
    }
    setState(() => busy = true);
    final r = await guarded(context, () => app.llm.chatJson(Prompts.summaryFeedback(title: title, source: source, summary: text), maxTokens: 3000));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) feedback = r;
    });
    if (r != null) {
      practiceItems++;
      app.docs.put('summary', ref.isEmpty ? '${DateTime.now().millisecondsSinceEpoch}' : ref,
          {'title': title, 'text': text, 'scores': asMap(r['scores']), 'ts': DateTime.now().millisecondsSinceEpoch});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final words = RegExp(r"[A-Za-z][A-Za-z'-]*").allMatches(input.text).length;
    return Scaffold(
      appBar: AppBar(title: const Text('读后写摘要'), actions: [
        if (widget.text == null) IconButton(tooltip: '换一篇', onPressed: loading ? null : _pick, icon: const Icon(Icons.shuffle)),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        if (loading) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
        if (error != null) Text(error!, style: TextStyle(color: theme.colorScheme.error)),
        if (source.isEmpty && !loading) ...[
          const SizedBox(height: 8),
          TextField(
            controller: paste,
            minLines: 4,
            maxLines: 10,
            decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '贴一段英文：论文摘要、新闻、报告都行'),
          ),
          const SizedBox(height: 6),
          OutlinedButton(onPressed: _usePaste, child: const Text('用这段来练')),
        ],
        if (source.isNotEmpty) ...[
          Text(title, style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: hidden
                  ? Row(children: [
                      const Expanded(child: Text('原文已经藏起来了：凭记忆用自己的话写。')),
                      TextButton(onPressed: () => setState(() => hidden = false), child: const Text('偷看一下')),
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SelectableText(source),
                      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                        SpeakButton(source),
                        TextButton(onPressed: () => setState(() => hidden = true), child: const Text('读完了，藏起来开始写')),
                      ]),
                    ]),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: input,
            minLines: 5,
            maxLines: 14,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: 'This study ... The authors found that ... This suggests ...',
              helperText: '$words 个词。写 3～5 句：研究了什么、怎么做的、发现了什么、意味着什么。',
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: busy ? null : _submit,
            icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.fact_check_outlined),
            label: const Text('提交批改'),
          ),
          if (feedback != null) ...[
            const SizedBox(height: 8),
            TextFeedbackView(feedback: feedback!, modelLabel: '参考摘要', source: {'summary': ref}),
          ],
        ],
      ]),
    );
  }
}
