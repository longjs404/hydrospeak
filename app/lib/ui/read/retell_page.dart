import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/events.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';
import '../speak/practice_page.dart';

/// 读完用英语口头复述 1～2 分钟，对照摘要评价内容和语言。
class RetellPage extends StatefulWidget {
  const RetellPage({super.key, required this.paper, required this.paperKey});

  final Map<String, dynamic> paper;
  final String paperKey;

  @override
  State<RetellPage> createState() => _RetellPageState();
}

class _RetellPageState extends State<RetellPage> with PracticeTimer {
  bool showRef = false;
  String transcript = '';
  Map<String, dynamic>? eval;
  String stage = '';
  final Set<int> saved = {};

  @override
  String get practiceKind => 'retell';

  @override
  String get practiceRef => widget.paperKey;

  String get title => asStr(widget.paper['title']);

  String get reference {
    final abs = asStr(widget.paper['abstract']);
    final notes = asList(widget.paper['notes']).map(asMap).where((n) => ['abstract', 'summary', 'highlight', 'conclusion'].contains(n['section']));
    return [if (abs.isNotEmpty) abs, for (final n in notes) '${asStr(n['name'])}：${asStr(n['text'])}'].join('\n\n');
  }

  Future<void> _done(Pcm pcm) async {
    final app = appOf(context, listen: false);
    setState(() => stage = '正在识别…');
    final text = await app.speech.transcribe(pcm, context: app.asrContext('Paper title: $title'));
    if (!mounted) return;
    setState(() {
      transcript = text;
      stage = '正在评价…';
    });
    final r = await app.llm.chatJson(
        Prompts.retellEval(title: title, reference: reference, transcript: text, seconds: pcm.seconds.round()),
        maxTokens: 2500);
    practiceItems++;
    if (!mounted) return;
    setState(() {
      eval = r;
      stage = '';
    });
    app.log.append(Ev.paperRetell, {
      'paper_key': widget.paperKey,
      'hub_id': asInt(widget.paper['id']),
      'title': title,
      'score': asDouble(r['score']),
    });
  }

  void _saveIssue(int k, Map<String, dynamic> it) {
    final app = appOf(context, listen: false);
    app.study.addCard(
        kind: 'correction',
        front: '改正：${asStr(it['wrong'])}',
        back: asStr(it['better']),
        note: asStr(it['why']),
        source: {'from': 'retell', 'paper_key': widget.paperKey});
    app.study.addMistake(asStr(it['category']), asStr(it['wrong']), asStr(it['better']), note: asStr(it['why']));
    setState(() => saved.add(k));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final e = eval;
    return Scaffold(
      appBar: AppBar(title: const Text('口头复述')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(title, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        const Text('用 1～2 分钟讲清楚：研究问题、数据和方法、主要发现、意义。就像在组会上介绍这篇文章。'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('先看一眼摘要和要点'),
          value: showRef,
          onChanged: (v) => setState(() => showRef = v),
        ),
        if (showRef) Card(child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(reference.isEmpty ? '没有摘要和要点笔记' : reference))),
        const SizedBox(height: 12),
        if (app.settings.quietMode)
          const Card(child: ListTile(leading: Icon(Icons.volume_off), title: Text('安静模式下不能录音，关闭后再来复述')))
        else if (stage.isNotEmpty)
          Center(child: Column(children: [const CircularProgressIndicator(), const SizedBox(height: 8), Text(stage)]))
        else
          Center(child: RecordButton(label: eval == null ? '点击开始复述（最长 3 分钟）' : '再复述一次', maxSeconds: 180, onDone: _done)),
        if (transcript.isNotEmpty) ...[
          const SectionTitle('你说的（识别结果）'),
          SelectableText(transcript),
        ],
        if (e != null) ...[
          const SectionTitle('评价'),
          Wrap(spacing: 8, children: [
            for (final (k, n) in const [('score', '总分'), ('content_score', '内容'), ('language_score', '语言')])
              if (asDouble(e[k]) != null)
                Chip(label: Text('$n ${asDouble(e[k])!.toStringAsFixed(0)}', style: TextStyle(color: scoreColor(context, asDouble(e[k]))))),
          ]),
          if (asList(e['covered']).isNotEmpty) const SectionTitle('讲到了'),
          for (final c in asList(e['covered'])) Bullet(asStr(c), color: Colors.green),
          if (asList(e['missed']).isNotEmpty) const SectionTitle('漏掉了'),
          for (final c in asList(e['missed'])) Bullet(asStr(c), color: Colors.orange),
          if (asList(e['issues']).isNotEmpty) const SectionTitle('语言问题'),
          for (var k = 0; k < asList(e['issues']).length; k++)
            Builder(builder: (_) {
              final it = asMap(asList(e['issues'])[k]);
              return Card(
                child: ListTile(
                  title: Text.rich(TextSpan(children: [
                    TextSpan(text: asStr(it['wrong']), style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey)),
                    const TextSpan(text: '\n'),
                    TextSpan(text: asStr(it['better']), style: const TextStyle(fontWeight: FontWeight.w600)),
                  ])),
                  subtitle: Text(asStr(it['why'])),
                  trailing: saved.contains(k)
                      ? const Icon(Icons.check, color: Colors.green)
                      : IconButton(icon: const Icon(Icons.bookmark_add_outlined), onPressed: () => _saveIssue(k, it)),
                ),
              );
            }),
          if (asStr(e['model_answer']).isNotEmpty) ...[
            const SectionTitle('参考说法（可以跟读）'),
            SelectableText(asStr(e['model_answer'])),
            Row(children: [
              SpeakButton(asStr(e['model_answer'])),
              SpeakButton(asStr(e['model_answer']), rate: 0.8, icon: Icons.slow_motion_video),
              const Spacer(),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PracticePage(
                        title: '跟读参考说法',
                        items: [for (final s in splitSentences(asStr(e['model_answer']))) PracticeItem(text: s)],
                        kind: 'shadow'))),
                icon: const Icon(Icons.mic),
                label: const Text('逐句跟读'),
              ),
            ]),
          ],
          if (asStr(e['advice']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text('建议：${asStr(e['advice'])}')),
        ],
      ]),
    );
  }
}
