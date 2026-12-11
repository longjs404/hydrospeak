import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/word_quiz.dart';
import '../../core/wordbooks.dart';
import '../common.dart';
import '../read/vocab_list_page.dart';
import 'book_page.dart';
import 'learn_page.dart';
import 'quiz_page.dart';

void _push(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

/// 开始学今天的新词：今天的额度用完了就再学 5 个。没有新词了返回 false。
bool startLearning(BuildContext context, WordBook book) {
  final app = appOf(context, listen: false);
  final left = app.wordbooks.leftToday();
  final words = app.wordbooks.nextNew(book, left > 0 ? left : 5);
  if (words.isEmpty) {
    showMessage(context, '《${book.title}》的词都学过了，换一本吧');
    return false;
  }
  _push(context, LearnSessionPage(bookId: book.id, count: words.length));
  return true;
}

/// 单词本首页：正在学的那本、每日新词目标、全部单词本。
class WordBookHomePage extends StatelessWidget {
  const WordBookHomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final wb = app.wordbooks;
    final st = wb.state();
    final current = wb.current;
    final books = wb.all();
    final builtins = books.where((b) => b.builtin).toList();
    final imported = books.where((b) => !b.builtin).toList();
    final small = Theme.of(context).textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: const Text('单词本'), actions: [
        PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'corpus') _push(context, const VocabListPage());
          },
          itemBuilder: (_) => const [PopupMenuItem(value: 'corpus', child: Text('用我的论文高频词生成单词本'))],
        ),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        if (current != null) WordBookSummaryCard(book: current, state: st, showDetails: true),
        const SectionTitle('每天学几个新词'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final n in const [5, 10, 15, 20, 30])
            ChoiceChip(label: Text('$n 个'), selected: wb.dailyNew == n, onSelected: (_) => wb.setDailyNew(n)),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('学过的词进复习，按遗忘曲线安排；测验里答错的词会提前回来。几台设备的进度一起算。', style: small),
        ),
        if (app.linkhub.hasApp('reviewme') && current != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () {
                  try {
                    app.linkhub.sendWeeklyWordPlan(current);
                    showMessage(context, '已把本周计划发到 ReviewMe 的收件箱');
                  } on Exception catch (e) {
                    showMessage(context, '发送失败：$e');
                  }
                },
                icon: const Icon(Icons.event_note),
                label: const Text('把本周计划发到 ReviewMe'),
              ),
            ),
          ),
        const SectionTitle('内置单词本'),
        for (final b in builtins) BookTile(book: b, state: st, current: current?.id == b.id),
        SectionTitle('从 LitDesk 和我的论文来的', trailing: imported.isEmpty ? null : Text('${imported.length} 本', style: small)),
        if (imported.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                '在 LitDesk 里打开一篇文献或一组对比，点“生成生词表”发给 HydroSpeak，就会在这里多出一本，词都配论文原句。'
                '电脑上的 HydroSpeak 或 Hub 收到后会同步到手机。\n也可以在“高频词汇”里把你论文里最常用的词生成一本。',
                style: small,
              ),
            ),
          ),
        for (final b in imported) BookTile(book: b, state: st, current: current?.id == b.id),
      ]),
    );
  }
}

/// 正在学的单词本：进度、今天的新词、学新词和测验按钮。首页、复习页也用。
class WordBookSummaryCard extends StatelessWidget {
  const WordBookSummaryCard({super.key, required this.book, this.state, this.showDetails = false});

  final WordBook book;
  final WordState? state;
  final bool showDetails;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final wb = app.wordbooks;
    final pr = wb.progress(book, state);
    final today = wb.learnedToday();
    final t = Theme.of(context).textTheme;
    return Card(
      child: InkWell(
        onTap: showDetails ? () => _push(context, BookPage(bookId: book.id)) : () => _push(context, const WordBookHomePage()),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.auto_stories_outlined),
              const SizedBox(width: 8),
              Expanded(
                child: Text(showDetails ? '正在学：${book.title}' : '单词本：${book.title}',
                    style: t.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ]),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: pr.ratio, minHeight: 6),
            const SizedBox(height: 6),
            Text(
              '已学 ${pr.count(WordStatus.learning) + pr.count(WordStatus.mastered)} · 掌握 ${pr.count(WordStatus.mastered)} · '
              '认识 ${pr.count(WordStatus.known)} · 共 ${pr.total} 个',
              style: t.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(today >= wb.dailyNew ? '今天的 ${wb.dailyNew} 个新词学完了' : '今天学了 $today / ${wb.dailyNew} 个新词', style: t.bodyMedium),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: pr.fresh == 0 ? null : () => startLearning(context, book),
                icon: const Icon(Icons.school_outlined),
                label: Text(wb.leftToday() > 0 ? '学新词' : '再学 5 个'),
              ),
              OutlinedButton.icon(
                onPressed: () => _push(context, QuizPage(bookId: book.id)),
                icon: const Icon(Icons.quiz_outlined),
                label: const Text('测验'),
              ),
              if (showDetails)
                OutlinedButton.icon(
                  onPressed: () => _push(context, QuizPage(bookId: book.id, mode: QuizMode.listen)),
                  icon: const Icon(Icons.hearing),
                  label: const Text('听写'),
                ),
              if (showDetails)
                TextButton(onPressed: () => _push(context, BookPage(bookId: book.id)), child: const Text('单词表')),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// 单词本列表里的一本。
class BookTile extends StatelessWidget {
  const BookTile({super.key, required this.book, required this.state, this.current = false});

  final WordBook book;
  final WordState state;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final app = appOf(context, listen: false);
    final pr = app.wordbooks.progress(book, state);
    final fresh = !book.builtin && DateTime.tryParse(book.updated)?.isAfter(DateTime.now().subtract(const Duration(days: 3))) == true;
    return Card(
      child: InkWell(
        onTap: () => _push(context, BookPage(bookId: book.id)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text(book.title,
                        style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis),
                  ),
                  if (fresh) ...[
                    const SizedBox(width: 6),
                    Text('新', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 12)),
                  ],
                ]),
                const SizedBox(height: 2),
                Text(
                  [
                    book.sourceLabel,
                    '${pr.total} 个',
                    if (pr.done > 0) '已学或认识 ${pr.done}',
                  ].join(' · '),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (book.desc.isNotEmpty && book.builtin)
                  Text(book.desc, style: Theme.of(context).textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 6),
                LinearProgressIndicator(value: pr.ratio, minHeight: 4),
              ]),
            ),
            IconButton(
              tooltip: current ? '正在学这本' : '学这本',
              icon: Icon(current ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: current ? Theme.of(context).colorScheme.primary : null),
              onPressed: current ? null : () => app.wordbooks.setCurrent(book.id),
            ),
          ]),
        ),
      ),
    );
  }
}
