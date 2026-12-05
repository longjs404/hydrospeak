import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../common.dart';
import '../speak/mistakes_page.dart' show mistakeCategory;

const _scoreNames = {'content': '内容', 'tone': '语气', 'language': '语言', 'paraphrase': '自己的话', 'grammar': '语法', 'fluency': '流利'};

/// 复制文字并提示。
Future<void> copyText(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) showMessage(context, '已复制');
}

/// 写作后的反馈：分数、点评、要点覆盖、照抄的地方、要改的地方（可记进错误档案）、改正版、范文（可朗读、复制）、值得学的表达。
class TextFeedbackView extends StatefulWidget {
  const TextFeedbackView({super.key, required this.feedback, this.modelLabel = '参考写法', this.source = const {}});

  final Map<String, dynamic> feedback;
  final String modelLabel;
  final Map<String, dynamic> source;

  @override
  State<TextFeedbackView> createState() => _TextFeedbackViewState();
}

class _TextFeedbackViewState extends State<TextFeedbackView> {
  late final AppState app = appOf(context, listen: false);
  final Set<String> added = {};

  void _addIssue(Map<String, dynamic> i) {
    final right = asStr(i['right']);
    app.study.addMistake(mistakeCategory(asStr(i['category'])), asStr(i['wrong']), right, note: asStr(i['why']));
    app.study.addCard(kind: 'correction', front: '${asStr(i['why'])}（原：${asStr(i['wrong'])}）', back: right, source: {'from': 'write', ...widget.source});
    setState(() => added.add(right));
  }

  void _addAllIssues(List<Map<String, dynamic>> issues) {
    for (final i in issues) {
      if (!added.contains(asStr(i['right']))) _addIssue(i);
    }
    showMessage(context, '已记进错误档案，并生成纠错卡');
  }

  void _addExpr(Map<String, dynamic> e) {
    final en = asStr(e['en']);
    app.study.addCard(kind: 'phrase', front: asStr(e['zh']), back: en, note: asStr(e['note']), source: {'from': 'write', ...widget.source});
    setState(() => added.add(en));
  }

  Widget _textCard(BuildContext context, String text, {bool speak = false}) => Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(text),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (speak) SpeakButton(text),
              IconButton(tooltip: '复制', icon: const Icon(Icons.copy, size: 20), onPressed: () => copyText(context, text)),
            ]),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final f = widget.feedback;
    final theme = Theme.of(context);
    final scores = asMap(f['scores']);
    final issues = asList(f['issues']).map(asMap).where((i) => asStr(i['right']).isNotEmpty).toList();
    final exprs = asList(f['expressions']).map(asMap).where((e) => asStr(e['en']).isNotEmpty).toList();
    final copied = asList(f['copied']).map(asStr).where((s) => s.isNotEmpty).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (scores.isNotEmpty)
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in scores.entries)
            Chip(visualDensity: VisualDensity.compact, label: Text('${_scoreNames[e.key] ?? e.key} ${asInt(e.value)}/5')),
        ]),
      if (asStr(f['comment']).isNotEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(asStr(f['comment']))),
      for (final key in ['covered', 'missed'])
        if (asList(f[key]).isNotEmpty) ...[
          SectionTitle(key == 'covered' ? '写到的要点' : '漏掉或不清楚的要点'),
          for (final x in asList(f[key])) Bullet(asStr(x), color: key == 'missed' ? theme.colorScheme.error : null),
        ],
      if (copied.isNotEmpty) ...[
        const SectionTitle('照抄原文的地方（换成自己的话）'),
        for (final c in copied) Bullet('“$c”', color: theme.colorScheme.error),
      ],
      if (issues.isNotEmpty) ...[
        Row(children: [
          const Expanded(child: SectionTitle('要改的地方')),
          TextButton(onPressed: () => _addAllIssues(issues), child: const Text('全部记进错误档案')),
        ]),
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
                tooltip: '记进错误档案',
                icon: Icon(added.contains(asStr(i['right'])) ? Icons.check : Icons.bookmark_add_outlined),
                onPressed: added.contains(asStr(i['right'])) ? null : () => _addIssue(i),
              ),
            ),
          ),
      ],
      if (asStr(f['corrected']).isNotEmpty) ...[
        const SectionTitle('改正后的版本'),
        _textCard(context, asStr(f['corrected'])),
      ],
      if (asStr(f['model']).isNotEmpty) ...[
        SectionTitle(widget.modelLabel),
        _textCard(context, asStr(f['model']), speak: true),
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
    ]);
  }
}
