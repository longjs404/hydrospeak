import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/util.dart';
import 'common.dart';
import 'listen/playlist_page.dart';
import 'read/clip_lookup.dart';
import 'read/lookup_sheets.dart';
import 'review_page.dart';

/// 词汇本、句子本：按类别列出卡片，可以搜索、排序，整本做英中英朗读。
class NotebookPage extends StatefulWidget {
  const NotebookPage({super.key, required this.title, required this.kinds, required this.emptyHint});

  /// 词汇本。
  const NotebookPage.words({super.key})
      : title = '重点词汇本',
        kinds = const ['word', 'term'],
        emptyHint = '还没有词汇。精读时点高亮的生词“加入词汇本”，或在生词面板里一键加入。';

  /// 句子本。
  const NotebookPage.sentences({super.key})
      : title = '句子本',
        kinds = const ['sentence', 'phrase', 'correction'],
        emptyHint = '还没有句子。精读时收藏长难句、对话后保存纠错和地道说法，都会进来。';

  final String title;
  final List<String> kinds;
  final String emptyHint;

  @override
  State<NotebookPage> createState() => _NotebookPageState();
}

class _NotebookPageState extends State<NotebookPage> {
  String query = '';
  String order = 'new';
  String? kind;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cards = app.study.allCards(kinds: kind == null ? widget.kinds : [kind!], query: query, order: order, limit: 2000);
    final mastered = cards.where((c) => c.reps >= 3 && c.lapses == 0).length;
    final recent = widget.kinds.contains('word') && query.isEmpty ? recentLookups(app, limit: 24) : const <(String, String, int)>[];
    final theme = Theme.of(context);
    List<PlayItem> playlist() => [
          for (final c in cards)
            PlayItem(c.back, zh: c.front.replaceAll(RegExp(r'（[^）]*）$'), ''), title: kindNames[c.kind] ?? c.kind),
        ];
    return Scaffold(
      appBar: AppBar(title: Text(widget.title), actions: [
        IconButton(
          tooltip: '英中英朗读整本',
          icon: const Icon(Icons.headphones),
          onPressed: cards.isEmpty
              ? null
              : () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => PlaylistPage(title: widget.title, items: playlist(), practiceKind: 'notebook'))),
        ),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Text('共 ${cards.length} 条，已掌握 $mastered 条（复习 3 次以上从未忘记）', style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索（中文或英文）'),
          onChanged: (v) => setState(() => query = v),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          ChoiceChip(label: const Text('全部'), selected: kind == null, onSelected: (_) => setState(() => kind = null)),
          for (final k in widget.kinds)
            ChoiceChip(label: Text(kindNames[k] ?? k), selected: kind == k, onSelected: (_) => setState(() => kind = k)),
          const SizedBox(width: 8),
          DropdownButton<String>(
            value: order,
            items: const [
              DropdownMenuItem(value: 'new', child: Text('最近加入')),
              DropdownMenuItem(value: 'hard', child: Text('最常忘的')),
              DropdownMenuItem(value: 'due', child: Text('快到期的')),
              DropdownMenuItem(value: 'az', child: Text('按字母')),
            ],
            onChanged: (v) => setState(() => order = v ?? 'new'),
          ),
        ]),
        const SizedBox(height: 8),
        if (recent.isNotEmpty) ...[
          Text('最近复制查过的词（点一下看释义、加入词汇本）', style: theme.textTheme.bodySmall),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (w, zh, n) in recent)
              ActionChip(
                label: Text(n > 1 ? '$w ×$n' : w),
                tooltip: zh.isEmpty ? null : zh,
                onPressed: () => showWordSheet(context, w, '', source: const {'from': 'clipboard'}),
              ),
          ]),
          const SizedBox(height: 8),
        ],
        if (cards.isEmpty) EmptyHint(icon: Icons.menu_book_outlined, text: widget.emptyHint),
        for (var i = 0; i < cards.length; i++)
          Card(
            child: ListTile(
              title: Text(cards[i].back, maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  [cards[i].front, if (cards[i].note.isNotEmpty) cards[i].note.split('\n').first].join('\n'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis),
              isThreeLine: cards[i].note.isNotEmpty,
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (cards[i].lapses > 0)
                  Tooltip(message: '忘过 ${cards[i].lapses} 次', child: Text('×${cards[i].lapses}', style: theme.textTheme.labelSmall)),
                SpeakButton(cards[i].back),
              ]),
              onTap: () => editCardDialog(context, card: cards[i]),
              onLongPress: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => PlaylistPage(title: widget.title, items: playlist(), start: i, practiceKind: 'notebook'))),
            ),
          ),
        if (cards.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('长按某一条：从这一条开始英中英朗读。', style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
          ),
      ]),
    );
  }
}

/// 在任意页面打开词汇本、句子本、术语库的入口卡片。
class NotebookLinks extends StatelessWidget {
  const NotebookLinks({super.key, required this.onTerms});

  final VoidCallback onTerms;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    int count(List<String> kinds) => app.study.allCards(kinds: kinds, limit: 100000).length;
    Widget tile(IconData icon, String title, String sub, VoidCallback onTap) => Expanded(
          child: Card(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(icon),
                  const SizedBox(height: 6),
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(sub, style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
            ),
          ),
        );
    return Row(children: [
      tile(Icons.abc, '词汇本', '${count(['word', 'term'])} 个', () {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotebookPage.words()));
      }),
      tile(Icons.short_text, '句子本', '${count(['sentence', 'phrase', 'correction'])} 句', () {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotebookPage.sentences()));
      }),
      tile(Icons.translate, '术语库', '${asInt(app.study.terms().length)} 个', onTerms),
    ]);
  }
}
