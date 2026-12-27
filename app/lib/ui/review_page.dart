import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/study.dart';
import '../services/speech.dart';
import '../services/wav.dart';
import 'common.dart';
import 'notebook_page.dart';
import 'terms_page.dart';
import 'speak/practice_page.dart';
import 'today_page.dart';
import 'read/vocab_list_page.dart';
import 'wordbook/wordbook_home.dart';

const kindNames = {'sentence': '原文句子', 'phrase': '搭配与常用句', 'term': '术语', 'word': '词汇', 'correction': '纠错'};

/// “复习”标签页：概况、开始复习、卡片列表。
class ReviewPage extends StatefulWidget {
  const ReviewPage({super.key});

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  String query = '';
  String? kind;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final due = app.study.dueCards(newPerDay: app.settings.newPerDay);
    final cards = app.study.allCards(kind: kind, query: query, limit: 300);
    return Scaffold(
      appBar: AppBar(title: const Text('复习'), actions: [
        IconButton(tooltip: '新建卡片', icon: const Icon(Icons.add), onPressed: () => editCardDialog(context)),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('今天待复习 ${due.length} 张', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text('共 ${app.study.cardCount} 张卡片；每天最多引入 ${app.settings.newPerDay} 张新卡',
                      style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              FilledButton.icon(
                onPressed: due.isEmpty
                    ? null
                    : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReviewSessionPage())),
                icon: const Icon(Icons.play_arrow),
                label: const Text('开始'),
              ),
            ]),
          ),
        ),
        if (app.wordbooks.current != null) WordBookSummaryCard(book: app.wordbooks.current!),
        const SizedBox(height: 4),
        NotebookLinks(
          onTerms: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TermsPage())),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.local_library_outlined),
            title: const Text('高频词汇'),
            subtitle: const Text('你的论文里最常用的学术词、术语和搭配，每个词配论文原句；还有生活场景词汇'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VocabListPage())),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索卡片（中文或英文）'),
          onChanged: (v) => setState(() => query = v),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 6, children: [
          ChoiceChip(label: const Text('全部'), selected: kind == null, onSelected: (_) => setState(() => kind = null)),
          for (final e in kindNames.entries)
            ChoiceChip(label: Text(e.value), selected: kind == e.key, onSelected: (_) => setState(() => kind = e.key)),
        ]),
        const SizedBox(height: 8),
        if (cards.isEmpty)
          const EmptyHint(
              icon: Icons.style_outlined,
              text: '还没有卡片。\n精读时收藏句子和术语、对话结束后保存纠错，都会自动生成卡片。'),
        for (final c in cards)
          Card(
            child: ListTile(
              title: Text(c.back, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${kindNames[c.kind] ?? c.kind} · ${c.front}', maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: c.isNew ? const Chip(visualDensity: VisualDensity.compact, label: Text('新')) : null,
              onTap: () => editCardDialog(context, card: c),
            ),
          ),
      ]),
    );
  }
}

Future<void> editCardDialog(BuildContext context, {StudyCard? card}) async {
  final app = appOf(context, listen: false);
  final front = TextEditingController(text: card?.front ?? '');
  final back = TextEditingController(text: card?.back ?? '');
  final note = TextEditingController(text: card?.note ?? '');
  var kind = card?.kind ?? 'phrase';
  final ok = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text(card == null ? '新建卡片' : '编辑卡片'),
        content: SizedBox(
          width: 480,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (card == null)
              DropdownButtonFormField<String>(
                initialValue: kind,
                decoration: const InputDecoration(labelText: '类型'),
                items: [for (final e in kindNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => setS(() => kind = v ?? kind),
              ),
            const SizedBox(height: 10),
            TextField(controller: front, decoration: const InputDecoration(labelText: '提示（中文意思或情境）'), maxLines: 2),
            const SizedBox(height: 10),
            TextField(controller: back, decoration: const InputDecoration(labelText: '英文（要说出来的内容）'), maxLines: 3),
            const SizedBox(height: 10),
            TextField(controller: note, decoration: const InputDecoration(labelText: '备注（可选）'), maxLines: 2),
          ]),
        ),
        actions: [
          if (card != null) TextButton(onPressed: () => Navigator.pop(ctx, 'delete'), child: const Text('删除')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('保存')),
        ],
      ),
    ),
  );
  if (ok == 'delete' && card != null) {
    app.study.deleteCard(card.id);
  } else if (ok == 'save' && back.text.trim().isNotEmpty) {
    if (card == null) {
      app.study.addCard(kind: kind, front: front.text, back: back.text, note: note.text, source: {'from': 'manual'});
    } else {
      app.study.editCard(card.id, {'front': front.text, 'back': back.text, 'note': note.text});
    }
  }
}

/// 复习一轮：看中文提示把英文说出来（或想好后看答案），再自评。
class ReviewSessionPage extends StatefulWidget {
  const ReviewSessionPage({super.key, this.limit, this.thenDrills = false});

  final int? limit;
  final bool thenDrills;

  @override
  State<ReviewSessionPage> createState() => _ReviewSessionPageState();
}

class _ReviewSessionPageState extends State<ReviewSessionPage> with PracticeTimer {
  late List<StudyCard> queue;
  int pos = 0;
  bool revealed = false;
  PronResult? pron;
  bool assessing = false;
  final Stopwatch cardWatch = Stopwatch()..start();

  @override
  String get practiceKind => 'review';

  @override
  void initState() {
    super.initState();
    final app = appOf(context, listen: false);
    queue = app.study.dueCards(newPerDay: app.settings.newPerDay);
    if (widget.limit != null && queue.length > widget.limit!) queue = queue.sublist(0, widget.limit);
  }

  StudyCard? get card => pos < queue.length ? queue[pos] : null;

  Future<void> _assess(Pcm pcm) async {
    final app = appOf(context, listen: false);
    setState(() => assessing = true);
    try {
      final r = await app.assess(pcm, card!.back, source: 'review');
      if (mounted) setState(() => pron = r);
    } finally {
      if (mounted) {
        setState(() {
          assessing = false;
          revealed = true;
        });
      }
    }
  }

  void _rate(int rating) {
    final app = appOf(context, listen: false);
    final c = card!;
    app.study.review(c.id, rating,
        mode: pron == null ? 'see' : 'speak', score: pron?.overall, seconds: cardWatch.elapsed.inSeconds);
    practiceItems++;
    // 忘了的卡片在这一轮末尾再出现一次
    if (rating == 1 && queue.where((q) => q.id == c.id).length < 2) queue.add(c);
    setState(() {
      pos++;
      revealed = false;
      pron = null;
      cardWatch
        ..reset()
        ..start();
    });
    speakNext(card?.back ?? '');
    if (card == null && widget.thenDrills && mounted) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(
          builder: (_) => PracticePage(title: '迷你练习：发音', items: miniDrills(app), kind: 'drill')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = card;
    final speakMode = !app.settings.quietMode && app.speech.canAssess;
    return Scaffold(
      appBar: AppBar(title: Text(c == null ? '复习完成' : '复习 ${pos + 1} / ${queue.length}')),
      body: c == null
          ? EmptyHint(
              icon: Icons.check_circle_outline,
              text: '这一轮复习完了，共 ${queue.length} 张。',
              action: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('返回')),
            )
          : ListView(padding: const EdgeInsets.all(16), children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Chip(visualDensity: VisualDensity.compact, label: Text(kindNames[c.kind] ?? c.kind)),
                      const Spacer(),
                      if (c.isNew) const Chip(visualDensity: VisualDensity.compact, label: Text('新卡')),
                    ]),
                    const SizedBox(height: 12),
                    Text(c.front.isEmpty ? '（没有提示：试着回忆这句英文）' : c.front,
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    Text(speakMode ? '用英文说出来，再看答案' : '先在心里说一遍，再看答案',
                        style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
              ),
              const SizedBox(height: 12),
              if (speakMode && !revealed)
                Center(
                  child: assessing
                      ? const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())
                      : RecordButton(label: '点击开始说', maxSeconds: 25, onDone: _assess),
                ),
              if (!revealed)
                Center(
                  child: TextButton(
                    onPressed: () => setState(() => revealed = true),
                    child: Text(speakMode ? '不说了，直接看答案' : '看答案'),
                  ),
                ),
              if (revealed) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: SelectableText(c.back, style: Theme.of(context).textTheme.titleLarge)),
                        SpeakButton(c.back),
                        SpeakButton(c.back, rate: 0.75, icon: Icons.slow_motion_video),
                      ]),
                      if (c.note.isNotEmpty)
                        Padding(padding: const EdgeInsets.only(top: 8), child: Text(c.note)),
                      if (pron != null) ...[const Divider(height: 24), PronView(pron!)],
                    ]),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  for (final (r, label) in const [(1, '忘了'), (2, '难'), (3, '记得'), (4, '简单')])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: pron?.suggestedRating == r
                            ? FilledButton(onPressed: () => _rate(r), child: Text(label))
                            : OutlinedButton(onPressed: () => _rate(r), child: Text(label)),
                      ),
                    ),
                ]),
                if (pron != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('按评分建议选了“${const ['', '忘了', '难', '记得', '简单'][pron!.suggestedRating]}”，也可以自己改',
                        textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
                  ),
              ],
            ]),
    );
  }
}
