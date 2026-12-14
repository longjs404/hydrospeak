import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/word_quiz.dart';
import '../../core/wordbooks.dart';
import '../common.dart';
import 'quiz_page.dart';
import 'word_widgets.dart';
import 'wordbook_home.dart';

/// 一本单词本：进度、按状态和单元筛选、搜索、逐词查看。
class BookPage extends StatefulWidget {
  const BookPage({super.key, required this.bookId});

  final String bookId;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  WordStatus? filter;
  int unit = -1;
  String query = '';

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final wb = app.wordbooks;
    final book = wb.book(widget.bookId);
    if (book == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('单词本')),
        body: const EmptyHint(icon: Icons.search_off, text: '这本单词本已经删除了（可能是在另一台设备上删的）'),
      );
    }
    final st = wb.state();
    final pr = wb.progress(book, st);
    final q = query.trim().toLowerCase();
    final shown = [
      for (final w in book.words)
        if ((unit < 0 || w.unit == unit) &&
            (filter == null || st.of(w) == filter) &&
            (q.isEmpty || w.key.contains(q) || w.zh.contains(q)))
          w,
    ];
    final current = wb.currentId == book.id || (wb.currentId.isEmpty && book.isDefault);
    final small = Theme.of(context).textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: Text(book.title, overflow: TextOverflow.ellipsis), actions: [
        PopupMenuButton<String>(
          onSelected: (v) async {
            switch (v) {
              case 'current':
                wb.setCurrent(book.id);
                showMessage(context, '今天起学《${book.title}》');
              case 'quiz':
                await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => QuizPage(bookId: book.id)));
              case 'litdesk':
                await openExternal(context, book.link);
              case 'delete':
                if (await confirmDialog(context, '删除这本单词本？', '学过的词还留在复习里，认识的词也保留。LitDesk 再发同一个生词表会重新建这本。')) {
                  wb.deleteBook(book.id);
                  if (context.mounted) Navigator.of(context).pop();
                }
            }
          },
          itemBuilder: (_) => [
            if (!current) const PopupMenuItem(value: 'current', child: Text('设为正在学')),
            const PopupMenuItem(value: 'quiz', child: Text('测验')),
            if (book.link.isNotEmpty && Platform.isWindows) const PopupMenuItem(value: 'litdesk', child: Text('在 LitDesk 里打开')),
            if (!book.builtin) const PopupMenuItem(value: 'delete', child: Text('删除这本')),
          ],
        ),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (book.desc.isNotEmpty) Text(book.desc, style: small, maxLines: 3, overflow: TextOverflow.ellipsis),
            if (book.refs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '来自：${book.refs.take(3).map((r) => BookExample('', paper: r).citation).where((s) => s.isNotEmpty).join('；')}'
                  '${book.refs.length > 3 ? ' 等 ${book.refs.length} 篇' : ''}',
                  style: small,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: pr.ratio, minHeight: 6),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: Wrap(spacing: 6, runSpacing: 4, children: [
                  ChoiceChip(
                      label: Text('全部 ${pr.total}'),
                      selected: filter == null,
                      onSelected: (_) => setState(() => filter = null)),
                  for (final s in WordStatus.values)
                    ChoiceChip(
                      label: Text('${wordStatusNames[s]} ${pr.count(s)}'),
                      selected: filter == s,
                      onSelected: (_) => setState(() => filter = filter == s ? null : s),
                    ),
                ]),
              ),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '查词'),
                  onChanged: (v) => setState(() => query = v),
                ),
              ),
              if (book.units.isNotEmpty) ...[
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: unit,
                  underline: const SizedBox.shrink(),
                  items: [
                    const DropdownMenuItem(value: -1, child: Text('全部单元')),
                    for (var i = 0; i < book.units.length; i++)
                      DropdownMenuItem(value: i, child: Text(book.units[i], overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setState(() => unit = v ?? -1),
                ),
              ],
            ]),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 4, children: [
              FilledButton.icon(
                onPressed: pr.fresh == 0 ? null : () => startLearning(context, book),
                icon: const Icon(Icons.school_outlined),
                label: const Text('学新词'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => QuizPage(bookId: book.id, words: unit >= 0 ? book.unitWords(unit) : null))),
                icon: const Icon(Icons.quiz_outlined),
                label: Text(unit >= 0 ? '测这个单元' : '测验'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => QuizPage(bookId: book.id, mode: QuizMode.listen))),
                icon: const Icon(Icons.hearing),
                label: const Text('听写'),
              ),
            ]),
          ]),
        ),
        const Divider(height: 16),
        Expanded(
          child: shown.isEmpty
              ? const EmptyHint(icon: Icons.filter_alt_off, text: '没有符合条件的词')
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: shown.length,
                  itemBuilder: (ctx, i) {
                    final w = enriched(app, shown[i]);
                    final s = st.of(w);
                    return ListTile(
                      dense: true,
                      title: Text.rich(TextSpan(children: [
                        TextSpan(text: w.w, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                        if (w.ipa.isNotEmpty)
                          TextSpan(
                              text: '  /${w.ipa}/', style: TextStyle(color: Theme.of(ctx).colorScheme.outline, fontSize: 13)),
                      ])),
                      subtitle: Text(
                        [if (w.pos.isNotEmpty) w.pos, shortZh(w.zh, maxLen: 40)].where((x) => x.isNotEmpty).join(' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: s == WordStatus.fresh ? null : StatusTag(s),
                      onTap: () => showBookWordSheet(context, book, w),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
