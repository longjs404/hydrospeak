import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';

/// 限时阅读：计时读一篇摘要（或贴的一段文字），读完算阅读速度，再做三道理解题（主旨、细节、推断）。
/// 记下每次的速度和正确率，看阅读能力的变化。
class TimedReadingPage extends StatefulWidget {
  const TimedReadingPage({super.key});

  @override
  State<TimedReadingPage> createState() => _TimedReadingPageState();
}

enum _Phase { choose, reading, questions, done }

class _TimedReadingPageState extends State<TimedReadingPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final paste = TextEditingController();
  final watch = Stopwatch();
  Timer? ticker;
  _Phase phase = _Phase.choose;
  String title = '';
  String text = '';
  bool loading = false;
  String? error;
  List<Map<String, dynamic>> papers = [];
  List<Map<String, dynamic>> questions = [];
  final Map<int, int> answers = {};
  double wpm = 0;
  bool asking = false;

  @override
  String get practiceKind => 'timed_read';

  @override
  void dispose() {
    ticker?.cancel();
    paste.dispose();
    super.dispose();
  }

  int get words => RegExp(r"[A-Za-z][A-Za-z'-]*").allMatches(text).length;

  Future<void> _pickPaper() async {
    final hub = app.hub();
    if (hub == null) {
      setState(() => error = '没连上 Hub：可以贴一段英文来练。');
      return;
    }
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (papers.isEmpty) papers = (await hub.papers()).where((p) => p['has_abstract'] == true).toList();
      if (papers.isEmpty) throw Exception('文献库里没有带摘要的文献。');
      final p = papers[Random().nextInt(papers.length)];
      final d = await hub.paper(asInt(p['id']));
      final abs = asStr(d['abstract']).trim();
      if (abs.isEmpty) throw Exception('这篇没有摘要，再试一次。');
      setState(() {
        title = asStr(d['title']);
        text = abs;
      });
      _start();
    } on Exception catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  void _usePaste() {
    final t = paste.text.trim();
    if (t.split(RegExp(r'\s+')).length < 40) {
      showMessage(context, '至少贴四十个词以上的一段');
      return;
    }
    title = '自己贴的文字';
    text = t;
    _start();
  }

  void _start() {
    setState(() {
      phase = _Phase.reading;
      questions = [];
      answers.clear();
    });
    watch
      ..reset()
      ..start();
    ticker?.cancel();
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _finished() async {
    watch.stop();
    ticker?.cancel();
    final minutes = max(0.05, watch.elapsedMilliseconds / 60000);
    wpm = words / minutes;
    setState(() => phase = _Phase.questions);
    if (!app.llm.available) {
      _record(null, 0);
      setState(() => phase = _Phase.done);
      return;
    }
    setState(() => asking = true);
    final r = await guarded(context, () => app.llm.chatJson(Prompts.readingQuestions(text: text)));
    if (!mounted) return;
    setState(() {
      asking = false;
      questions = [
        for (final q in asList(r?['questions']).map(asMap))
          if (asList(q['options']).length == 4) q,
      ];
      if (questions.isEmpty) phase = _Phase.done;
    });
    if (questions.isEmpty) _record(null, 0);
  }

  void _submit() {
    var correct = 0;
    for (final (i, q) in questions.indexed) {
      if (answers[i] == asInt(q['answer'])) correct++;
    }
    _record(correct, questions.length);
    setState(() => phase = _Phase.done);
  }

  void _record(int? correct, int n) {
    practiceItems++;
    app.docs.record('reading', {
      'wpm': wpm.round(),
      'words': words,
      'seconds': (watch.elapsedMilliseconds / 1000).round(),
      'correct': ?correct,
      'n': n,
      'title': title.length > 120 ? title.substring(0, 120) : title,
    });
  }

  int get correct => [for (final (i, q) in questions.indexed) if (answers[i] == asInt(q['answer'])) 1].length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final history = app.docs.records('reading', limit: 8);
    return Scaffold(
      appBar: AppBar(title: const Text('限时阅读')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        if (phase == _Phase.choose) ...[
          Text('读的时候别回头、别查词，读完马上做题。英文母语研究者读论文摘要一般每分钟 200～250 词。', style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: loading ? null : _pickPaper,
            icon: loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.timer_outlined),
            label: const Text('从我的文献库随机来一篇摘要'),
          ),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(color: theme.colorScheme.error))),
          const SizedBox(height: 12),
          TextField(
            controller: paste,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '或者贴一段英文（四十个词以上）'),
          ),
          const SizedBox(height: 6),
          OutlinedButton(onPressed: _usePaste, child: const Text('用这段来练')),
          if (history.isNotEmpty) ...[
            const SectionTitle('最近几次'),
            for (final h in history)
              ListTile(
                dense: true,
                title: Text('${asInt(h['wpm'])} 词/分钟${h['n'] != null && asInt(h['n']) > 0 ? ' · 答对 ${asInt(h['correct'])}/${asInt(h['n'])}' : ''}'),
                subtitle: Text('${asStr(h['_day'])} · ${asStr(h['title'])}', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
          ],
        ],
        if (phase == _Phase.reading) ...[
          Row(children: [
            Expanded(child: Text(title, style: theme.textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis)),
            Text('${watch.elapsed.inMinutes}:${(watch.elapsed.inSeconds % 60).toString().padLeft(2, '0')}', style: theme.textTheme.titleMedium),
          ]),
          const SizedBox(height: 8),
          Card(child: Padding(padding: const EdgeInsets.all(14), child: Text(text, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)))),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: _finished, icon: const Icon(Icons.flag_outlined), label: Text('读完了（$words 个词）')),
        ],
        if (phase == _Phase.questions || phase == _Phase.done) ...[
          Card(
            child: ListTile(
              leading: const Icon(Icons.speed),
              title: Text('${wpm.round()} 词/分钟'),
              subtitle: Text('$words 个词，用了 ${(watch.elapsedMilliseconds / 1000).round()} 秒'),
            ),
          ),
          if (asking) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          for (final (i, q) in questions.indexed) _question(context, i, q),
          if (phase == _Phase.questions && questions.isNotEmpty)
            FilledButton(onPressed: answers.length < questions.length ? null : _submit, child: const Text('交卷')),
          if (phase == _Phase.done) ...[
            if (questions.isNotEmpty) Text('答对 $correct / ${questions.length}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              FilledButton(onPressed: () => setState(() => phase = _Phase.choose), child: const Text('再来一篇')),
              OutlinedButton(onPressed: () => setState(() => phase = _Phase.reading), child: const Text('回看原文')),
            ]),
          ],
        ],
      ]),
    );
  }

  Widget _question(BuildContext context, int i, Map<String, dynamic> q) {
    final theme = Theme.of(context);
    final opts = asList(q['options']).map(asStr).toList();
    final right = asInt(q['answer']);
    final done = phase == _Phase.done;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${i + 1}. ${asStr(q['q'])}', style: const TextStyle(fontWeight: FontWeight.w600)),
          RadioGroup<int>(
            groupValue: answers[i],
            onChanged: (v) {
              if (!done && v != null) setState(() => answers[i] = v);
            },
            child: Column(children: [
              for (final (k, o) in opts.indexed)
                RadioListTile<int>(
                  dense: true,
                  enabled: !done,
                  contentPadding: EdgeInsets.zero,
                  value: k,
                  title: Text(o,
                      style: done && k == right
                          ? const TextStyle(color: Colors.green, fontWeight: FontWeight.w600)
                          : (done && answers[i] == k ? TextStyle(color: theme.colorScheme.error) : null)),
                ),
            ]),
          ),
          if (done && asStr(q['why']).isNotEmpty) Text(asStr(q['why']), style: theme.textTheme.bodySmall),
        ]),
      ),
    );
  }
}
