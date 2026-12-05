import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/numbers.dart';
import '../../core/util.dart';
import '../../services/file_asr.dart' show gradeDictation;
import '../common.dart';

/// 数字听力：年份、百分比、温度、单位、科学计数法……听一遍写下数字，对答案时给出写法和读法。
class NumbersDrillPage extends StatefulWidget {
  const NumbersDrillPage({super.key, this.random});

  /// 测试时固定随机数
  final Random? random;

  @override
  State<NumbersDrillPage> createState() => _NumbersDrillPageState();
}

class _NumbersDrillPageState extends State<NumbersDrillPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final NumberDrill drill = NumberDrill(widget.random);
  final input = TextEditingController();
  int level = 1;
  bool sentences = true;
  List<NumberItem> items = [];
  int index = 0;
  int ok = 0;
  bool? correct;
  bool finished = false;
  bool savedMissed = false;
  final List<NumberItem> missed = [];

  @override
  String get practiceKind => 'numbers';

  NumberItem get cur => items[index];

  @override
  void initState() {
    super.initState();
    _start(play: false);
    WidgetsBinding.instance.addPostFrameCallback((_) => _play());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void _start({bool play = true}) {
    setState(() {
      items = drill.session(level: level, n: 10, sentences: sentences);
      index = 0;
      ok = 0;
      correct = null;
      finished = false;
      savedMissed = false;
      missed.clear();
      input.clear();
    });
    if (play) _play();
  }

  Future<void> _play({double rate = 1.0}) async {
    if (items.isEmpty || finished) return;
    await guarded(context, () => app.speak(cur.audio, rate: rate));
  }

  void _check() {
    if (input.text.trim().isEmpty || correct != null) return;
    final right = numbersMatch(cur.values, input.text);
    practiceItems++;
    setState(() {
      correct = right;
      if (right) {
        ok++;
      } else {
        missed.add(cur);
      }
    });
  }

  void _next() {
    if (index + 1 >= items.length) {
      app.docs.record('numbers', {'level': level, 'n': items.length, 'ok': ok, 'sentences': sentences});
      flushPractice();
      setState(() => finished = true);
      return;
    }
    setState(() {
      index++;
      correct = null;
      input.clear();
    });
    _play();
  }

  void _saveMissed() {
    for (final m in missed) {
      app.study.addCard(kind: 'phrase', front: m.display, back: m.spoken, note: '数字读法：看写法说出来', source: const {'from': 'numbers'});
    }
    setState(() => savedMissed = true);
    showMessage(context, '已加入复习：复习时看写法，练习说出来');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('数字听力')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 1, label: Text('基础')),
              ButtonSegment(value: 2, label: Text('带单位')),
              ButtonSegment(value: 3, label: Text('科研')),
            ],
            selected: {level},
            onSelectionChanged: (v) {
              level = v.first;
              _start();
            },
          ),
          FilterChip(
            label: const Text('放在句子里'),
            selected: sentences,
            onSelected: (v) {
              sentences = v;
              _start();
            },
          ),
        ]),
        const SizedBox(height: 4),
        Text(
            switch (level) {
              1 => '年份、整数、百分比、年代',
              2 => '小数、温度、速率、海拔、面积、流量',
              _ => '科学计数法、时间段、百万和十亿、相关系数和 p 值、分数',
            },
            style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        if (finished) _summary(theme) else if (items.isNotEmpty) ..._question(theme),
      ]),
    );
  }

  List<Widget> _question(ThemeData theme) => [
        Row(children: [
          Text('第 ${index + 1} / ${items.length} 题', style: theme.textTheme.labelLarge),
          const Spacer(),
          Text('听对 $ok'),
        ]),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton.filled(iconSize: 36, tooltip: '再听一遍', onPressed: _play, icon: const Icon(Icons.play_arrow)),
          const SizedBox(width: 12),
          OutlinedButton.icon(onPressed: () => _play(rate: 0.75), icon: const Icon(Icons.slow_motion_video), label: const Text('慢一点')),
        ]),
        const SizedBox(height: 12),
        TextField(
          controller: input,
          enabled: correct == null,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '写下听到的数字，例如 3.2、−2.5、1980-2020、3e-4'),
          onSubmitted: (_) => _check(),
        ),
        const SizedBox(height: 8),
        if (correct == null)
          FilledButton(onPressed: _check, child: const Text('对答案'))
        else ...[
          Card(
            color: correct! ? theme.colorScheme.secondaryContainer : theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(correct! ? Icons.check_circle : Icons.cancel),
                  const SizedBox(width: 8),
                  Text(cur.display, style: theme.textTheme.headlineSmall),
                ]),
                const SizedBox(height: 4),
                Text('读作：${cur.spoken}'),
                if (cur.sentence.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(cur.sentence, style: theme.textTheme.bodySmall)),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _next, child: Text(index + 1 >= items.length ? '看结果' : '下一题')),
        ],
      ];

  Widget _summary(ThemeData theme) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('听对 $ok / ${items.length}', style: theme.textTheme.headlineSmall),
        if (missed.isNotEmpty) ...[
          const SectionTitle('听错的'),
          for (final m in missed) ListTile(dense: true, title: Text(m.display), subtitle: Text(m.spoken), trailing: SpeakButton(m.spoken)),
          FilledButton.tonal(
              onPressed: savedMissed ? null : _saveMissed, child: Text(savedMissed ? '已加入复习' : '把听错的加入复习（练怎么说）')),
        ],
        const SizedBox(height: 12),
        FilledButton(onPressed: _start, child: const Text('再来一组')),
      ]);
}

/// 句子听写：从句子本、论文播客、正在读的论文里抽句子，朗读后听写，按词批改。
class SentenceDictationPage extends StatefulWidget {
  const SentenceDictationPage({super.key, this.sentences, this.title = '句子听写', this.random});

  /// 指定的句子（从阅读页进入时是这篇论文的句子）；为空时从句子本或播客里选
  final List<String>? sentences;
  final String title;
  final Random? random;

  @override
  State<SentenceDictationPage> createState() => _SentenceDictationPageState();
}

class _SentenceDictationPageState extends State<SentenceDictationPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final Random random = widget.random ?? Random();
  final input = TextEditingController();
  String source = 'notebook';
  List<String> items = [];
  int index = 0;
  (List<(String, bool)>, double)? graded;
  final List<double> scores = [];
  bool finished = false;

  @override
  String get practiceKind => 'dictation';

  bool get fixed => widget.sentences != null;

  @override
  void initState() {
    super.initState();
    _start(play: false);
    WidgetsBinding.instance.addPostFrameCallback((_) => _play());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  bool _fits(String s) {
    final n = s.trim().split(RegExp(r'\s+')).length;
    return n >= 5 && n <= 30;
  }

  List<String> _pool() {
    if (fixed) return widget.sentences!.where(_fits).toList();
    if (source == 'podcast') {
      return [
        for (final (_, d, _) in app.docs.all('podcast'))
          for (final l in asList(d['lines']).map(asMap))
            if (_fits(asStr(l['en']))) asStr(l['en']),
      ];
    }
    return [
      for (final c in app.study.allCards(kinds: const ['sentence', 'phrase'], limit: 2000))
        if (_fits(c.back) && RegExp('[A-Za-z]').hasMatch(c.back)) c.back,
    ];
  }

  void _start({bool play = true}) {
    final pool = _pool()..shuffle(random);
    setState(() {
      items = pool.take(10).toList();
      index = 0;
      graded = null;
      scores.clear();
      finished = false;
      input.clear();
    });
    if (play) _play();
  }

  Future<void> _play({double rate = 1.0}) async {
    if (items.isEmpty || finished) return;
    await guarded(context, () => app.speak(items[index], rate: rate));
  }

  void _grade() {
    if (graded != null || input.text.trim().isEmpty) return;
    final g = gradeDictation(items[index], input.text);
    practiceItems++;
    app.docs.record('dictation', {'src': fixed ? 'paper' : source, 'score': (g.$2 * 100).round()});
    setState(() {
      graded = g;
      scores.add(g.$2);
    });
  }

  void _next() {
    if (index + 1 >= items.length) {
      flushPractice();
      setState(() => finished = true);
      return;
    }
    setState(() {
      index++;
      graded = null;
      input.clear();
    });
    _play();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final avg = scores.isEmpty ? 0 : (scores.reduce((a, b) => a + b) / scores.length * 100).round();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        if (!fixed)
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'notebook', label: Text('句子本')),
              ButtonSegment(value: 'podcast', label: Text('论文播客')),
            ],
            selected: {source},
            onSelectionChanged: (v) {
              source = v.first;
              _start();
            },
          ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          EmptyHint(
              icon: Icons.hearing,
              text: fixed
                  ? '这篇论文里没有找到适合听写的句子'
                  : source == 'podcast'
                      ? '还没有论文播客：在精读页菜单里生成一期'
                      : '句子本还是空的：精读时收藏句子，或者在学术句型里把自己的句子加入句子本')
        else if (finished) ...[
          Text('平均听对 $avg%', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 12),
          FilledButton(onPressed: _start, child: const Text('再来一组')),
        ] else ...[
          Row(children: [
            Text('第 ${index + 1} / ${items.length} 句', style: theme.textTheme.labelLarge),
            const Spacer(),
            if (scores.isNotEmpty) Text('平均 $avg%'),
          ]),
          const SizedBox(height: 12),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.filled(iconSize: 36, tooltip: '再听一遍', onPressed: _play, icon: const Icon(Icons.play_arrow)),
            const SizedBox(width: 12),
            OutlinedButton.icon(onPressed: () => _play(rate: 0.75), icon: const Icon(Icons.slow_motion_video), label: const Text('慢一点')),
          ]),
          const SizedBox(height: 12),
          TextField(
            controller: input,
            enabled: graded == null,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '听到什么写什么，写完点批改'),
          ),
          const SizedBox(height: 8),
          if (graded == null)
            FilledButton(onPressed: _grade, child: const Text('批改'))
          else ...[
            Text('听对 ${(graded!.$2 * 100).round()}%', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Wrap(spacing: 4, runSpacing: 4, children: [
              for (final (w, ok) in graded!.$1)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  decoration: BoxDecoration(
                    color: ok ? theme.colorScheme.secondaryContainer : theme.colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(w),
                ),
            ]),
            const SizedBox(height: 6),
            Row(children: [Expanded(child: SelectableText(items[index])), SpeakButton(items[index])]),
            const SizedBox(height: 8),
            FilledButton(onPressed: _next, child: Text(index + 1 >= items.length ? '看结果' : '下一句')),
          ],
        ],
      ]),
    );
  }
}
