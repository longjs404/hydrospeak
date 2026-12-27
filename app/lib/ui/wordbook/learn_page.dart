import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/word_quiz.dart';
import '../../core/wordbooks.dart';
import '../common.dart';
import '../review_page.dart';
import 'quiz_page.dart';
import 'word_widgets.dart';

/// 学新词：一个一个看（读音、释义、搭配、例句），认识的标掉，要学的进复习；看完当场小测一轮，错的再拼一遍。
class LearnSessionPage extends StatefulWidget {
  const LearnSessionPage({super.key, required this.bookId, this.count = 10});

  final String bookId;
  final int count;

  @override
  State<LearnSessionPage> createState() => _LearnSessionPageState();
}

enum _Phase { see, check, done }

class _LearnSessionPageState extends State<LearnSessionPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final WordBook? book = app.wordbooks.book(widget.bookId);
  late final List<BookWord> words =
      book == null ? const [] : enrichedAll(app, app.wordbooks.nextNew(book!, widget.count));
  int i = 0;
  _Phase phase = _Phase.see;
  final learned = <BookWord>[];
  final known = <BookWord>[];

  // 当场小测
  final checks = <QuizQuestion>[];
  int ci = 0, checkRight = 0;
  final retried = <String>{};
  final _rng = Random();

  @override
  String get practiceKind => 'vocab';

  void _learn() {
    final w = words[i];
    app.wordbooks.learn(book!, w);
    learned.add(w);
    _next();
  }

  void _know() {
    final w = words[i];
    app.wordbooks.markKnown(book!, w);
    known.add(w);
    _next();
  }

  void _next() {
    practiceItems++;
    if (i + 1 < words.length) {
      setState(() => i++);
      speakNext(words[i].w);
      return;
    }
    speakNext('');
    _startCheck();
  }

  void _startCheck() {
    if (learned.isEmpty) {
      setState(() => phase = _Phase.done);
      return;
    }
    final others = enrichedAll(app, book!.words);
    final order = [...learned]..shuffle(_rng);
    for (var k = 0; k < order.length; k++) {
      final w = order[k];
      final want = k.isEven ? QuizMode.zhToEn : QuizMode.spell;
      final m = modesFor(w).contains(want) ? want : QuizMode.listen;
      final q = questionFor(m, w, others, _rng) ?? questionFor(QuizMode.listen, w, others, _rng)!;
      checks.add(q);
    }
    setState(() => phase = _Phase.check);
  }

  void _checked(bool ok) {
    practiceItems++;
    final q = checks[ci];
    if (ok) {
      checkRight++;
    } else if (retried.add(q.word.key)) {
      // 错了：最后再拼一遍
      checks.add(questionFor(q.word.zh.isNotEmpty ? QuizMode.spell : QuizMode.listen, q.word, const [], _rng)!);
    }
  }

  void _nextCheck() {
    if (ci + 1 < checks.length) {
      setState(() => ci++);
    } else {
      setState(() => phase = _Phase.done);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = book;
    if (b == null || words.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('学新词')),
        body: EmptyHint(
            icon: Icons.done_all, text: b == null ? '找不到这本单词本' : '《${b.title}》的词都学过了，可以换一本，或者做个测验'),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(switch (phase) {
          _Phase.see => '学新词 ${i + 1} / ${words.length}',
          _Phase.check => '小测 ${min(ci + 1, checks.length)} / ${checks.length}',
          _Phase.done => '学完了',
        }),
      ),
      body: SafeArea(
        child: switch (phase) {
          _Phase.see => _see(context, b),
          _Phase.check => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
              LinearProgressIndicator(value: ci / checks.length),
              const SizedBox(height: 8),
              Text('刚学的词当场测一遍，错的最后再拼一次', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              QuestionView(key: ValueKey('c$ci'), question: checks[ci], onAnswered: _checked, onNext: _nextCheck),
            ]),
          _Phase.done => _done(context, b),
        },
      ),
    );
  }

  Widget _see(BuildContext context, WordBook b) {
    final w = words[i];
    final unit = b.units.isNotEmpty && w.unit < b.units.length ? b.units[w.unit] : '';
    return Column(children: [
      LinearProgressIndicator(value: i / words.length),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
          Text([b.title, if (unit.isNotEmpty) unit].join(' · '), style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          Card(
            child: Padding(padding: const EdgeInsets.all(16), child: WordCardBody(key: ValueKey(w.key), word: w)),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Row(children: [
          Expanded(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: _know,
              child: const Text('认识，跳过'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: _learn,
              child: const Text('学这个词'),
            ),
          ),
        ]),
      ),
    ]);
  }

  Widget _done(BuildContext context, WordBook b) {
    final t = Theme.of(context).textTheme;
    final wb = app.wordbooks;
    final more = wb.progress(b).fresh > 0;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
      Text('学了 ${learned.length} 个新词${known.isEmpty ? '' : '，${known.length} 个标为认识'}', style: t.headlineSmall),
      const SizedBox(height: 8),
      if (checks.isNotEmpty) Text('当场小测对了 $checkRight / ${checks.length} 题。', style: t.bodyLarge),
      const SizedBox(height: 4),
      Text(
        learned.isEmpty
            ? '认识的词以后不会再出现在新词里，LitDesk 挑生词时也会跳过。'
            : '新词已经进了复习，按遗忘曲线安排；今天学了 ${wb.learnedToday()} / ${wb.dailyNew} 个新词。',
        style: t.bodyMedium,
      ),
      if (learned.isNotEmpty) ...[
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final w in learned) ActionChip(label: Text(w.w), onPressed: () => showBookWordSheet(context, b, w)),
        ]),
      ],
      const SizedBox(height: 20),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (learned.isNotEmpty)
          FilledButton.icon(
            onPressed: () => Navigator.of(context)
                .pushReplacement(MaterialPageRoute<void>(builder: (_) => const ReviewSessionPage())),
            icon: const Icon(Icons.style),
            label: const Text('现在复习'),
          ),
        if (more)
          OutlinedButton.icon(
            onPressed: () {
              final left = wb.leftToday();
              final n = wb.nextNew(b, left > 0 ? left : 5).length;
              Navigator.of(context)
                  .pushReplacement(MaterialPageRoute<void>(builder: (_) => LearnSessionPage(bookId: b.id, count: n)));
            },
            icon: const Icon(Icons.add),
            label: const Text('再学一组'),
          ),
        if (learned.length >= 4)
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).pushReplacement(
                MaterialPageRoute<void>(builder: (_) => QuizPage(bookId: b.id, mode: QuizMode.listen, words: List.of(learned)))),
            icon: const Icon(Icons.hearing),
            label: const Text('听写这组'),
          ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('完成')),
      ]),
    ]);
  }
}
