import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/corpus_vocab.dart';
import '../../core/wordbooks.dart';
import '../common.dart';
import '../read/vocab_list_page.dart';

/// 用离线词典补上空着的释义和音标。
BookWord enriched(AppState app, BookWord w) {
  if (w.zh.isNotEmpty && w.ipa.isNotEmpty) return w;
  final r = app.quickLookup(w.w);
  return w.withLookup(zh: r.zh, ipa: r.ipa);
}

List<BookWord> enrichedAll(AppState app, Iterable<BookWord> ws) => [for (final w in ws) enriched(app, w)];

/// 释义里的 \n（词典格式）换成真正的换行。
String fullZh(String zh) => zh.replaceAll(r'\n', '\n').trim();

/// 例句里把这个词标粗、上色。
class HighlightedSentence extends StatelessWidget {
  const HighlightedSentence(this.text, this.word, {super.key, this.style});

  final String text;
  final BookWord word;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final spans = findWordSpans(text, word.w, forms: word.forms);
    final hi = TextStyle(fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.primary);
    final children = <TextSpan>[];
    var last = 0;
    for (final (a, z) in spans) {
      children
        ..add(TextSpan(text: text.substring(last, a)))
        ..add(TextSpan(text: text.substring(a, z), style: hi));
      last = z;
    }
    children.add(TextSpan(text: text.substring(last)));
    return Text.rich(TextSpan(children: children), style: style ?? Theme.of(context).textTheme.bodyLarge);
  }
}

Color statusColor(BuildContext context, WordStatus s) {
  final scheme = Theme.of(context).colorScheme;
  return switch (s) {
    WordStatus.fresh => scheme.outline,
    WordStatus.learning => scheme.primary,
    WordStatus.mastered => Colors.green.shade700,
    WordStatus.known => scheme.tertiary,
  };
}

class StatusTag extends StatelessWidget {
  const StatusTag(this.status, {super.key});

  final WordStatus status;

  @override
  Widget build(BuildContext context) {
    final c = statusColor(context, status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(border: Border.all(color: c), borderRadius: BorderRadius.circular(4)),
      child: Text(wordStatusNames[status]!, style: TextStyle(color: c, fontSize: 12)),
    );
  }
}

/// 一个例句：标出这个词，带中文、出处和朗读。
class ExampleTile extends StatelessWidget {
  const ExampleTile(this.example, this.word, {super.key});

  final BookExample example;
  final BookWord word;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            HighlightedSentence(example.en, word),
            if (example.zh.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(example.zh, style: small)),
            if (example.citation.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 2), child: Text('出处：${example.citation}', style: small)),
          ]),
        ),
        SpeakButton(example.en, tooltip: '朗读例句'),
      ]),
    );
  }
}

/// 词的正面信息：词、音标、读音、词性和释义、搭配、例句、用法提示。学新词和词详情共用。
class WordCardBody extends StatelessWidget {
  const WordCardBody({super.key, required this.word, this.maxExamples = 3, this.showZh = true});

  final BookWord word;
  final int maxExamples;
  final bool showZh;

  @override
  Widget build(BuildContext context) {
    final w = word;
    final t = Theme.of(context).textTheme;
    final outline = Theme.of(context).colorScheme.outline;
    final examples = w.allExamples.take(maxExamples).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
        SelectableText(w.w, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
        SpeakButton(w.w, tooltip: '朗读'),
        SpeakButton(w.w, rate: 0.7, icon: Icons.slow_motion_video, tooltip: '慢速朗读'),
      ]),
      if (w.ipa.isNotEmpty) Text('/${w.ipa}/', style: t.titleMedium?.copyWith(color: outline)),
      if (showZh) ...[
        const SizedBox(height: 8),
        Text([if (w.pos.isNotEmpty) w.pos, fullZh(w.zh)].where((s) => s.isNotEmpty).join('  '), style: t.titleMedium),
      ],
      if (w.col.isNotEmpty) ...[
        const SizedBox(height: 10),
        Text('常用搭配', style: t.labelLarge),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final c in w.col)
            Chip(visualDensity: VisualDensity.compact, label: Text(c), materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
        ]),
      ],
      if (examples.isNotEmpty) ...[
        const SizedBox(height: 10),
        Text(examples.length > 1 ? '例句' : '例句', style: t.labelLarge),
        for (final e in examples) ExampleTile(e, w),
      ],
      if (w.note.isNotEmpty) ...[
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.lightbulb_outline, size: 18, color: outline),
          const SizedBox(width: 6),
          Expanded(child: Text(w.note, style: t.bodyMedium)),
        ]),
      ],
      if (w.count > 0) ...[
        const SizedBox(height: 6),
        Text('在论文里出现 ${w.count} 次', style: t.bodySmall),
      ],
    ]);
  }
}

/// 词详情（底部弹出）：全部信息，加入复习、标认识、在论文里找原句。
Future<void> showBookWordSheet(BuildContext context, WordBook book, BookWord raw) async {
  final app = appOf(context, listen: false);
  final w = enriched(app, raw);
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final st = app.wordbooks.state();
      final status = st.of(w);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                StatusTag(status),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                      [book.title, if (book.units.isNotEmpty && w.unit < book.units.length) book.units[w.unit]].join(' · '),
                      style: Theme.of(ctx).textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis),
                ),
              ]),
              const SizedBox(height: 8),
              WordCardBody(word: w, maxExamples: 6),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (status == WordStatus.fresh || status == WordStatus.known)
                  FilledButton.icon(
                    onPressed: () {
                      app.wordbooks.learn(book, w);
                      setS(() {});
                      showMessage(context, '已加入复习：${w.w}');
                    },
                    icon: const Icon(Icons.add_task),
                    label: const Text('学这个词（加入复习）'),
                  )
                else
                  FilledButton.tonalIcon(onPressed: null, icon: const Icon(Icons.check), label: Text(wordStatusNames[status]!)),
                if (status == WordStatus.known)
                  OutlinedButton(
                    onPressed: () {
                      app.wordbooks.markKnown(book, w, known: false);
                      setS(() {});
                    },
                    child: const Text('取消“认识”'),
                  )
                else if (status == WordStatus.fresh)
                  OutlinedButton(
                    onPressed: () {
                      app.wordbooks.markKnown(book, w);
                      setS(() {});
                    },
                    child: const Text('认识，不用学'),
                  ),
                if (!book.builtin || book.id == defaultBookId)
                  TextButton.icon(
                    onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(
                        builder: (_) => CorpusWordPage(
                            item: VocabItem(w: w.w, kind: w.kind == 'term' ? 'term' : (w.isPhrase ? 'phrase' : 'academic'))))),
                    icon: const Icon(Icons.manage_search),
                    label: const Text('在我的论文里找原句'),
                  ),
              ]),
            ]),
          ),
        ),
      );
    }),
  );
}
