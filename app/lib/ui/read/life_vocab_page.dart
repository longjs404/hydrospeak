import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import '../speak/pron_page.dart' show loadContentJson;
import '../speak/roleplay_page.dart';
import 'vocab_list_page.dart' show UsePractice;

/// 场景图标（life_vocab.json 里的名字 → 图标）。
const _icons = <String, IconData>{
  'home': Icons.home_outlined,
  'account_balance': Icons.account_balance_outlined,
  'medical_services': Icons.medical_services_outlined,
  'local_pharmacy': Icons.local_pharmacy_outlined,
  'smartphone': Icons.smartphone,
  'train': Icons.train_outlined,
  'pedal_bike': Icons.pedal_bike,
  'badge': Icons.badge_outlined,
  'shopping_cart': Icons.shopping_cart_outlined,
  'restaurant': Icons.restaurant,
  'local_cafe': Icons.local_cafe_outlined,
  'work': Icons.work_outline,
  'computer': Icons.computer,
  'receipt_long': Icons.receipt_long_outlined,
  'event': Icons.event_outlined,
  'chat': Icons.chat_bubble_outline,
  'celebration': Icons.celebration_outlined,
  'build': Icons.build_outlined,
  'local_shipping': Icons.local_shipping_outlined,
  'content_cut': Icons.content_cut,
  'fitness_center': Icons.fitness_center,
  'flight': Icons.flight,
  'emergency': Icons.emergency_outlined,
  'recycling': Icons.recycling,
};

/// 生活词汇：按场景（租房、银行、看病、报销……）编的对话和常用词，每个词配两三句在这个场景里会说的话。
class LifeSceneList extends StatefulWidget {
  const LifeSceneList({super.key});

  @override
  State<LifeSceneList> createState() => _LifeSceneListState();
}

class _LifeSceneListState extends State<LifeSceneList> {
  List<Map<String, dynamic>>? scenes;

  @override
  void initState() {
    super.initState();
    loadContentJson('life_vocab').then((c) {
      if (mounted) setState(() => scenes = [for (final s in asList(c['scenes'])) asMap(s)]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final list = scenes;
    if (list == null) return const Center(child: CircularProgressIndicator());
    final inDeck = app.study.cardBacks();
    final total = list.fold<int>(0, (n, s) => n + asList(s['words']).length);
    return ListView(padding: const EdgeInsets.fromLTRB(12, 0, 12, 24), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Text('${list.length} 个出国工作生活的场景，$total 个常用词。每个场景先听对话，再学词，最后可以和 AI 演一遍。',
            style: Theme.of(context).textTheme.bodySmall),
      ),
      for (final s in list)
        Card(
          child: ListTile(
            leading: Icon(_icons[asStr(s['icon'])] ?? Icons.place_outlined),
            title: Text(asStr(s['title'])),
            subtitle: Text(() {
              final words = asList(s['words']).map((w) => asStr(asMap(w)['w']).toLowerCase()).toList();
              final have = words.where(inDeck.contains).length;
              return '${asStr(s['en'])} · ${words.length} 个词${have > 0 ? ' · 已加入复习 $have' : ''}';
            }()),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LifeScenePage(scene: s))),
          ),
        ),
    ]);
  }
}

/// 一个生活场景：对话（可以一句句听、整段连播），场景里的词和例句，AI 再编一段，和 AI 演一遍。
class LifeScenePage extends StatefulWidget {
  const LifeScenePage({super.key, required this.scene});

  final Map<String, dynamic> scene;

  @override
  State<LifeScenePage> createState() => _LifeScenePageState();
}

class _LifeScenePageState extends State<LifeScenePage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  bool showZh = true;
  bool playing = false;
  int? current;
  bool generating = false;
  List<Map<String, dynamic>> extra = [];
  String extraTitle = '';

  Map<String, dynamic> get scene => widget.scene;
  List<Map<String, dynamic>> get lines => [for (final d in asList(scene['dialogue'])) asMap(d)];
  List<Map<String, dynamic>> get words => [for (final w in asList(scene['words'])) asMap(w)];

  @override
  String get practiceKind => 'vocab';

  @override
  String get practiceRef => 'life:${asStr(scene['id'])}';

  @override
  void dispose() {
    playing = false;
    super.dispose();
  }

  /// 整段连播：“你”用一种声音，对方用另一种。
  Future<void> _playAll(List<Map<String, dynamic>> ls) async {
    if (playing) {
      setState(() => playing = false);
      await app.player.stop();
      return;
    }
    setState(() => playing = true);
    for (var i = 0; i < ls.length && playing && mounted; i++) {
      setState(() => current = i);
      await app.speak(asStr(ls[i]['en']), male: asStr(ls[i]['who']) != 'You');
    }
    if (mounted) {
      setState(() {
        playing = false;
        current = null;
      });
    }
    practiceItems++;
  }

  void _addWord(Map<String, dynamic> w) {
    final ex = [for (final e in asList(w['ex'])) asStr(asMap(e)['en'])];
    final word = asStr(w['w']);
    app.study.addCard(
      kind: word.contains(' ') ? 'phrase' : 'word',
      front: asStr(w['zh']),
      back: word,
      note: [asStr(scene['title']), ...ex].join('\n'),
      source: {'from': 'life', 'scene': asStr(scene['id'])},
    );
    practiceItems++;
    setState(() {});
  }

  void _addAll() {
    final have = app.study.cardBacks();
    var n = 0;
    for (final w in words) {
      if (!have.contains(asStr(w['w']).toLowerCase())) {
        _addWord(w);
        n++;
      }
    }
    showMessage(context, n == 0 ? '这个场景的词都已经在复习里了' : '已加入复习 $n 个词');
  }

  Future<void> _generate() async {
    if (generating) return;
    setState(() => generating = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(Prompts.lifeDialogue(
              scene: '${asStr(scene['en'])} (${asStr(scene['title'])})',
              words: [for (final w in words) asStr(w['w'])],
              place: app.settings.targetPlace,
            )));
    if (!mounted) return;
    setState(() {
      generating = false;
      if (r != null) {
        extra = [for (final l in asList(r['lines'])) asMap(l)];
        extraTitle = asStr(r['title']);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final inDeck = app.study.cardBacks();
    final roleplayId = asStr(scene['roleplay']);
    final scenario = roleplayId.isEmpty ? null : app.content.scenarios.where((s) => s.id == roleplayId).firstOrNull;
    return Scaffold(
      appBar: AppBar(title: Text(asStr(scene['title'])), actions: [
        IconButton(
          tooltip: showZh ? '隐藏中文' : '显示中文',
          icon: Icon(showZh ? Icons.translate : Icons.g_translate_outlined),
          onPressed: () => setState(() => showZh = !showZh),
        ),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Row(children: [
          Expanded(child: SectionTitle('对话 · ${asStr(scene['en'])}')),
          TextButton.icon(
            onPressed: () => _playAll(lines),
            icon: Icon(playing ? Icons.stop : Icons.play_arrow),
            label: Text(playing ? '停止' : '连播'),
          ),
        ]),
        for (final (i, l) in lines.indexed) _line(context, l, highlight: playing && current == i && extra.isEmpty),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (scenario != null)
            FilledButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RoleplayPage(scenario: scenario))),
              icon: const Icon(Icons.record_voice_over_outlined),
              label: const Text('和 AI 演一遍'),
            ),
          OutlinedButton.icon(
            onPressed: generating ? null : _generate,
            icon: generating ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome),
            label: Text(extra.isEmpty ? 'AI 再编一段' : '再换一段'),
          ),
        ]),
        if (extra.isNotEmpty) ...[
          Row(children: [
            Expanded(child: SectionTitle(extraTitle.isEmpty ? 'AI 编的对话' : 'AI 编的对话：$extraTitle')),
            TextButton.icon(
              onPressed: () => _playAll(extra),
              icon: Icon(playing ? Icons.stop : Icons.play_arrow),
              label: Text(playing ? '停止' : '连播'),
            ),
          ]),
          for (final (i, l) in extra.indexed) _line(context, l, highlight: playing && current == i),
        ],
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: SectionTitle('词汇（${words.length}）')),
          TextButton.icon(onPressed: _addAll, icon: const Icon(Icons.playlist_add), label: const Text('全部加入复习')),
        ]),
        for (final w in words) _word(context, w, inDeck.contains(asStr(w['w']).toLowerCase())),
      ]),
    );
  }

  Widget _line(BuildContext context, Map<String, dynamic> l, {bool highlight = false}) {
    final theme = Theme.of(context);
    final me = asStr(l['who']) == 'You';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 2, 6),
      decoration: BoxDecoration(
        color: highlight
            ? theme.colorScheme.primaryContainer
            : (me ? theme.colorScheme.secondaryContainer.withValues(alpha: 0.5) : theme.colorScheme.surfaceContainerHighest),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 58,
          child: Text(me ? '你' : asStr(l['who']),
              style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
        ),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(asStr(l['en']), style: theme.textTheme.bodyLarge),
            if (showZh && asStr(l['zh']).isNotEmpty) Text(asStr(l['zh']), style: theme.textTheme.bodySmall),
          ]),
        ),
        SpeakButton(asStr(l['en']), male: !me),
      ]),
    );
  }

  Widget _word(BuildContext context, Map<String, dynamic> w, bool inDeck) {
    final theme = Theme.of(context);
    final word = asStr(w['w']);
    final ipa = app.dictionary?.lookup(word)?.ipa ?? '';
    final ex = [for (final e in asList(w['ex'])) asMap(e)];
    return Card(
      child: ExpansionTile(
        title: Text.rich(TextSpan(children: [
          TextSpan(text: word, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (ipa.isNotEmpty && !word.contains(' '))
            TextSpan(text: '  /$ipa/', style: TextStyle(color: theme.colorScheme.outline, fontSize: 13)),
        ])),
        subtitle: Text(asStr(w['zh'])),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          SpeakButton(word),
          IconButton(
            tooltip: inDeck ? '已在复习里' : '加入复习',
            onPressed: inDeck ? null : () => _addWord(w),
            icon: Icon(inDeck ? Icons.check_circle : Icons.add_circle_outline),
          ),
        ]),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 8, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final e in ex)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SelectableText(asStr(e['en'])),
                    if (showZh) Text(asStr(e['zh']), style: theme.textTheme.bodySmall),
                  ]),
                ),
              ),
              SpeakButton(asStr(e['en'])),
            ]),
          const SizedBox(height: 6),
          UsePractice(word: word, meaning: asStr(w['zh']), example: ex.isEmpty ? '' : asStr(ex.first['en'])),
        ],
      ),
    );
  }
}
