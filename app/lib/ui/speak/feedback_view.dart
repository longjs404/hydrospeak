import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/stats.dart';
import '../../core/util.dart';
import '../../services/wav.dart';
import '../common.dart';
import '../listen/playlist_page.dart';

/// 录音 → 识别 → 口语统计。返回 (识别文字, 统计)。
Future<(String, SpeechMetrics)> transcribeSpeech(AppState app, Pcm pcm, {String context = ''}) async {
  final text = await app.speech.transcribe(pcm, context: app.asrContext(context));
  final m = SpeechMetrics.of(text, pcm.seconds);
  return (text, m);
}

/// 口语练习后的反馈：识别文字、语速口头禅、评分、问题（可加入纠错卡）、地道表达（可加入卡片）、更好的说法（可英中英跟听）。
class SpeakFeedbackView extends StatefulWidget {
  const SpeakFeedbackView({
    super.key,
    required this.transcript,
    required this.metrics,
    this.feedback,
    this.betterKey = 'natural',
    this.betterLabel = '更地道的说法',
    this.source = const {},
  });

  final String transcript;
  final SpeechMetrics metrics;
  final Map<String, dynamic>? feedback;
  final String betterKey;
  final String betterLabel;
  final Map<String, dynamic> source;

  @override
  State<SpeakFeedbackView> createState() => _SpeakFeedbackViewState();
}

class _SpeakFeedbackViewState extends State<SpeakFeedbackView> {
  late final AppState app = appOf(context, listen: false);
  final Set<String> added = {};

  void _addIssue(Map<String, dynamic> i) {
    final right = asStr(i['right']);
    app.study.addCard(kind: 'correction', front: '${asStr(i['why'])}（原：${asStr(i['wrong'])}）', back: right, source: {'from': 'speak', ...widget.source});
    app.study.addMistake('speaking', asStr(i['wrong']), right, note: asStr(i['why']));
    setState(() => added.add(right));
  }

  void _addExpr(Map<String, dynamic> e) {
    final en = asStr(e['en']);
    app.study.addCard(kind: 'phrase', front: asStr(e['zh']), back: en, note: asStr(e['note']), source: {'from': 'speak', ...widget.source});
    setState(() => added.add(en));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final f = widget.feedback;
    final scores = asMap(f?['scores']);
    final better = asStr(f?[widget.betterKey]);
    final issues = asList(f?['issues']).map(asMap).where((i) => asStr(i['right']).isNotEmpty).toList();
    final exprs = asList(f?['expressions']).map(asMap).where((e) => asStr(e['en']).isNotEmpty).toList();
    const scoreNames = {'grammar': '语法', 'vocabulary': '用词', 'fluency': '流利', 'content': '内容', 'language': '语言'};
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('你说的（识别结果）'),
      Card(child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(widget.transcript.isEmpty ? '（没有识别出内容）' : widget.transcript))),
      if (widget.metrics.comment.isNotEmpty)
        Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(widget.metrics.comment, style: theme.textTheme.bodySmall)),
      if (f == null && app.llm.available) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
      if (f == null && !app.llm.available) const Text('配置大模型后，这里会给出纠错和更地道的说法。'),
      if (f != null) ...[
        if (scores.isNotEmpty)
          Wrap(spacing: 6, children: [
            for (final e in scores.entries) Chip(visualDensity: VisualDensity.compact, label: Text('${scoreNames[e.key] ?? e.key} ${asInt(e.value)}/5')),
          ]),
        if (asStr(f['comment']).isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(asStr(f['comment']))),
        for (final key in ['covered', 'missed'])
          if (asList(f[key]).isNotEmpty) ...[
            SectionTitle(key == 'covered' ? '讲到的要点' : '漏掉的要点'),
            for (final x in asList(f[key])) Bullet(asStr(x)),
          ],
        if (asStr(f['corrected']).isNotEmpty) ...[
          const SectionTitle('改正语法后'),
          Card(child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(asStr(f['corrected'])))),
        ],
        if (better.isNotEmpty) ...[
          SectionTitle(widget.betterLabel),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SelectableText(better),
                Row(children: [
                  SpeakButton(better),
                  TextButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => PlaylistPage(
                            title: widget.betterLabel, items: [for (final s in splitSentences(better)) PlayItem(s)], practiceKind: 'playlist'))),
                    icon: const Icon(Icons.headphones, size: 18),
                    label: const Text('逐句英中英'),
                  ),
                ]),
              ]),
            ),
          ),
        ],
        if (issues.isNotEmpty) ...[
          const SectionTitle('要改的地方'),
          for (final i in issues)
            Card(
              child: ListTile(
                title: Text.rich(TextSpan(children: [
                  TextSpan(text: asStr(i['wrong']), style: const TextStyle(decoration: TextDecoration.lineThrough)),
                  const TextSpan(text: '  →  '),
                  TextSpan(text: asStr(i['right']), style: const TextStyle(fontWeight: FontWeight.w600)),
                ])),
                subtitle: Text(asStr(i['why'])),
                trailing: IconButton(
                  tooltip: '加入纠错卡',
                  icon: Icon(added.contains(asStr(i['right'])) ? Icons.check : Icons.bookmark_add_outlined),
                  onPressed: added.contains(asStr(i['right'])) ? null : () => _addIssue(i),
                ),
              ),
            ),
        ],
        if (exprs.isNotEmpty) ...[
          const SectionTitle('值得记住的表达'),
          for (final e in exprs)
            Card(
              child: ListTile(
                title: Text(asStr(e['en'])),
                subtitle: Text([asStr(e['zh']), asStr(e['note'])].where((s) => s.isNotEmpty).join(' · ')),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  SpeakButton(asStr(e['en'])),
                  IconButton(
                    tooltip: '加入卡片',
                    icon: Icon(added.contains(asStr(e['en'])) ? Icons.check : Icons.bookmark_add_outlined),
                    onPressed: added.contains(asStr(e['en'])) ? null : () => _addExpr(e),
                  ),
                ]),
              ),
            ),
        ],
      ],
    ]);
  }
}
