import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/word_quiz.dart';
import '../../core/wordbooks.dart';
import '../common.dart';
import 'word_widgets.dart';

/// 一道题：题面、选项或输入框、答完后的对错和正确答案。答完调用 [onAnswered]，点“下一题”调用 [onNext]。
class QuestionView extends StatefulWidget {
  const QuestionView({super.key, required this.question, required this.onAnswered, required this.onNext, this.note});

  final QuizQuestion question;
  final void Function(bool correct) onAnswered;
  final VoidCallback onNext;

  /// 答错后显示的补充说明（例如“已提前安排复习”）。
  final String? Function(bool correct)? note;

  @override
  State<QuestionView> createState() => _QuestionViewState();
}

class _QuestionViewState extends State<QuestionView> {
  final input = TextEditingController();
  final focus = FocusNode();
  int? chosen;
  bool? correct;
  String? extra;

  QuizQuestion get q => widget.question;

  @override
  void initState() {
    super.initState();
    if (q.mode == QuizMode.listen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(guarded(context, () => appOf(context, listen: false).speak(q.word.w)));
      });
    }
  }

  @override
  void dispose() {
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  void _answer(Object reply) {
    if (correct != null) return;
    final ok = q.check(reply);
    setState(() {
      if (reply is int) chosen = reply;
      correct = ok;
    });
    widget.onAnswered(ok);
    setState(() => extra = widget.note?.call(ok));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final w = q.word;
    final answered = correct != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(quizModeNames[q.mode]!, style: t.labelLarge?.copyWith(color: scheme.outline)),
      const SizedBox(height: 8),
      switch (q.mode) {
        QuizMode.enToZh => Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(q.prompt, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            SpeakButton(q.prompt),
          ]),
        QuizMode.listen => Row(children: [
            IconButton.filledTonal(
              iconSize: 36,
              tooltip: '再听一遍',
              onPressed: () => guarded(context, () => appOf(context, listen: false).speak(w.w)),
              icon: const Icon(Icons.volume_up),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: '慢速',
              onPressed: () => guarded(context, () => appOf(context, listen: false).speak(w.w, rate: 0.7)),
              icon: const Icon(Icons.slow_motion_video),
            ),
          ]),
        QuizMode.cloze => Text(q.prompt, style: t.titleMedium),
        _ => Text(q.prompt, style: t.titleLarge),
      },
      if (q.hint.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(q.hint, style: t.bodyMedium)),
      const SizedBox(height: 16),
      if (q.isChoice)
        for (var i = 0; i < q.options.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                backgroundColor: !answered
                    ? null
                    : i == q.answer
                        ? Colors.green.withValues(alpha: 0.15)
                        : (i == chosen ? scheme.errorContainer : null),
              ),
              onPressed: answered ? null : () => _answer(i),
              child: Text(q.options[i], style: t.bodyLarge),
            ),
          )
      else
        Row(children: [
          Expanded(
            child: TextField(
              controller: input,
              focusNode: focus,
              autofocus: true,
              enabled: !answered,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(hintText: '拼出英文'),
              onSubmitted: (v) => answered ? widget.onNext() : _answer(v),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: answered ? null : () => _answer(input.text), child: const Text('提交')),
        ]),
      if (answered) ...[
        const SizedBox(height: 12),
        Card(
          color: correct! ? Colors.green.withValues(alpha: 0.10) : scheme.errorContainer.withValues(alpha: 0.6),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(correct! ? '答对了' : (q.isChoice ? '答错了' : '正确拼写'), style: t.titleSmall),
              const SizedBox(height: 4),
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, children: [
                Text(w.w, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                if (w.ipa.isNotEmpty) Text('/${w.ipa}/', style: t.bodyMedium?.copyWith(color: scheme.outline)),
                SpeakButton(w.w),
              ]),
              if (w.zh.isNotEmpty) Text(shortZh(w.zh, maxLen: 60), style: t.bodyMedium),
              if (!correct! && !q.isChoice && input.text.trim().isNotEmpty)
                Text('你写的：${input.text.trim()}', style: t.bodySmall),
              if (extra != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(extra!, style: t.bodySmall)),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        FilledButton(onPressed: widget.onNext, child: const Text('下一题')),
      ],
    ]);
  }
}

/// 单词本测验：看英选中、看中选英、拼写、听音拼写、例句填空，或者混合。答错的词已在复习里时记一次“忘了”，让它早点回来。
class QuizPage extends StatefulWidget {
  const QuizPage({super.key, this.bookId = '', this.mode = QuizMode.mixed, this.words, this.count = 10});

  /// 空时用正在学的那本。
  final String bookId;
  final QuizMode mode;

  /// 指定要考的词（单元测验、错词重测）；为空时按设置从书里选。
  final List<BookWord>? words;
  final int count;

  @override
  State<QuizPage> createState() => _QuizPageState();
}

class _QuizPageState extends State<QuizPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final WordBook? book = widget.bookId.isEmpty ? app.wordbooks.current : app.wordbooks.book(widget.bookId);
  late QuizMode mode = widget.mode;
  late int count = widget.count;
  bool learnedOnly = true;

  List<QuizQuestion>? questions;
  int qi = 0, right = 0;
  final wrong = <BookWord>[];
  final _rng = Random();
  WordState? _st;

  @override
  String get practiceKind => 'vocab';

  @override
  void initState() {
    super.initState();
    if (widget.words != null) WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  List<BookWord> _pool(WordBook b, WordState st) {
    if (widget.words != null) return widget.words!;
    if (!learnedOnly) return b.words;
    return b.words.where((w) => const {WordStatus.learning, WordStatus.mastered}.contains(st.of(w))).toList();
  }

  void _start() {
    final b = book;
    if (b == null) return;
    final st = app.wordbooks.state();
    var pool = _pool(b, st);
    if (pool.length < 4 && widget.words == null) {
      pool = b.words;
      if (learnedOnly) showMessage(context, '学过的词还不到 4 个，这次从整本里出题');
    }
    final others = enrichedAll(app, b.words.length >= 4 ? b.words : [...b.words, ...pool]);
    final byKey = {for (final w in others) w.key: w};
    final qs = buildQuiz([for (final w in pool) byKey[w.key] ?? enriched(app, w)], others,
        mode: mode, count: widget.words != null ? pool.length : count, random: _rng);
    if (qs.isEmpty) {
      showMessage(context, '这本里没有能出这种题的词（例句填空要有例句，选择题至少要 4 个词）');
      return;
    }
    setState(() {
      _st = st;
      questions = qs;
      qi = 0;
      right = 0;
      wrong.clear();
    });
  }

  String? _onAnswered(bool ok) {
    final q = questions![qi];
    practiceItems++;
    if (ok) {
      right++;
      return null;
    }
    if (!wrong.any((w) => w.key == q.word.key)) wrong.add(q.word);
    return app.wordbooks.missed(q.word, _st) ? '这个词在复习里，已记一次“忘了”，会很快再出现' : null;
  }

  void _next() {
    final qs = questions!;
    if (qi + 1 < qs.length) {
      setState(() => qi++);
      return;
    }
    app.wordbooks.recordQuiz(book!.id, qs.length, right, {for (final q in qs) q.mode.name}.toList());
    setState(() => qi = qs.length);
  }

  @override
  Widget build(BuildContext context) {
    final b = book;
    if (b == null) {
      return Scaffold(appBar: AppBar(title: const Text('测验')), body: const EmptyHint(icon: Icons.search_off, text: '找不到这本单词本'));
    }
    final qs = questions;
    return Scaffold(
      appBar: AppBar(title: Text(qs == null ? '测验：${b.title}' : '测验 ${min(qi + 1, qs.length)} / ${qs.length}')),
      body: SafeArea(
        child: qs == null
            ? (widget.words != null ? const Center(child: CircularProgressIndicator()) : _setup(context, b))
            : qi >= qs.length
                ? _summary(context, b, qs)
                : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
                    LinearProgressIndicator(value: qi / qs.length),
                    const SizedBox(height: 16),
                    QuestionView(
                      key: ValueKey(qi),
                      question: qs[qi],
                      onAnswered: (_) {},
                      note: _onAnswered,
                      onNext: _next,
                    ),
                  ]),
      ),
    );
  }

  Widget _setup(BuildContext context, WordBook b) {
    final st = app.wordbooks.state();
    final learned = _pool(b, st).length;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      const SectionTitle('题型'),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final m in QuizMode.values)
          ChoiceChip(label: Text(quizModeNames[m]!), selected: mode == m, onSelected: (_) => setState(() => mode = m)),
      ]),
      const SectionTitle('题数'),
      Wrap(spacing: 6, children: [
        for (final n in const [10, 20, 30])
          ChoiceChip(label: Text('$n 题'), selected: count == n, onSelected: (_) => setState(() => count = n)),
      ]),
      const SectionTitle('出题范围'),
      Wrap(spacing: 6, children: [
        ChoiceChip(
            label: Text('学过的词 ${learnedOnly ? learned : _poolCount(b, st)}'),
            selected: learnedOnly,
            onSelected: (_) => setState(() => learnedOnly = true)),
        ChoiceChip(label: Text('整本 ${b.words.length}'), selected: !learnedOnly, onSelected: (_) => setState(() => learnedOnly = false)),
      ]),
      const SizedBox(height: 8),
      Text('答错的词如果已经在复习里，会记一次“忘了”，按遗忘曲线提前回来；答对不影响复习安排。听音拼写会朗读单词，请打开声音。',
          style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 16),
      FilledButton.icon(onPressed: _start, icon: const Icon(Icons.play_arrow), label: const Text('开始')),
    ]);
  }

  int _poolCount(WordBook b, WordState st) =>
      b.words.where((w) => const {WordStatus.learning, WordStatus.mastered}.contains(st.of(w))).length;

  Widget _summary(BuildContext context, WordBook b, List<QuizQuestion> qs) {
    final t = Theme.of(context).textTheme;
    final st = app.wordbooks.state();
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      Text('答对 $right / ${qs.length}', style: t.headlineSmall),
      const SizedBox(height: 4),
      Text(wrong.isEmpty ? '全对，漂亮。' : '下面这些词再看一眼。', style: t.bodyMedium),
      const SizedBox(height: 8),
      for (final w in wrong)
        Card(
          child: ListTile(
            title: Text(w.w, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(shortZh(w.zh, maxLen: 50)),
            trailing: st.of(w) == WordStatus.fresh || st.of(w) == WordStatus.known
                ? TextButton(
                    onPressed: () {
                      app.wordbooks.learn(b, w);
                      setState(() {});
                    },
                    child: const Text('加入复习'))
                : StatusTag(st.of(w)),
            onTap: () => showBookWordSheet(context, b, w),
          ),
        ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (wrong.isNotEmpty)
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
                builder: (_) => QuizPage(bookId: b.id, mode: mode, words: List.of(wrong)))),
            icon: const Icon(Icons.replay),
            label: const Text('错词再测一遍'),
          ),
        OutlinedButton(
            onPressed: widget.words == null ? _start : () => Navigator.of(context).pop(), child: Text(widget.words == null ? '再来一组' : '完成')),
        if (widget.words == null) TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('完成')),
      ]),
    ]);
  }
}
