import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/stats.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';
import 'feedback_view.dart';
import 'pron_page.dart' show loadContentJson;

/// 即兴应答：随机一个问题（讲研究、工作中、开会时、生活和观点），准备几秒就开口，限时一分半。
/// 练的是“被突然问到时能马上组织一段像样的回答”：先直接回答，再给理由和例子，最后收尾。
class ImpromptuPage extends StatefulWidget {
  const ImpromptuPage({super.key});

  @override
  State<ImpromptuPage> createState() => _ImpromptuPageState();
}

class _ImpromptuPageState extends State<ImpromptuPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final rnd = Random();
  Map<String, dynamic>? content;
  String cat = '';
  Map<String, dynamic>? topic;
  int prep = 15;
  int left = 0;
  Timer? timer;
  bool ready = false;
  String transcript = '';
  SpeechMetrics? metrics;
  Map<String, dynamic>? feedback;
  final typed = TextEditingController();

  @override
  String get practiceKind => 'impromptu';

  @override
  void initState() {
    super.initState();
    loadContentJson('impromptu').then((c) {
      if (!mounted) return;
      setState(() => content = c);
      _next();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    typed.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get topics => [
        for (final t in asList(content?['topics']).map(asMap))
          if (cat.isEmpty || t['cat'] == cat) t,
      ];

  void _next() {
    final list = topics;
    if (list.isEmpty) return;
    timer?.cancel();
    setState(() {
      topic = list[rnd.nextInt(list.length)];
      ready = false;
      left = 0;
      transcript = '';
      metrics = null;
      feedback = null;
      typed.clear();
    });
  }

  void _startPrep() {
    timer?.cancel();
    setState(() {
      left = prep;
      ready = false;
    });
    timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => left--);
      if (left <= 0) {
        t.cancel();
        setState(() => ready = true);
      }
    });
  }

  Future<void> _spoken(Pcm pcm) async {
    final q = asStr(topic?['q']);
    final (text, m) = await transcribeSpeech(app, pcm, context: q);
    if (!mounted) return;
    setState(() {
      transcript = text;
      metrics = m;
      feedback = null;
    });
    app.docs.record('speech', {'src': 'impromptu', ...m.toJson()});
    await _feedback(text, pcm.seconds.round());
  }

  Future<void> _typedAnswer() async {
    final text = typed.text.trim();
    if (text.isEmpty) return;
    setState(() {
      transcript = text;
      metrics = SpeechMetrics.of(text, 0);
      feedback = null;
    });
    await _feedback(text, 0);
  }

  Future<void> _feedback(String text, int seconds) async {
    practiceItems++;
    if (!app.llm.available || text.trim().isEmpty) return;
    final f = await guarded(context,
        () => app.llm.chatJson(Prompts.impromptuFeedback(question: asStr(topic?['q']), transcript: text, seconds: seconds), maxTokens: 2500));
    if (!mounted || f == null) return;
    setState(() => feedback = f);
    app.docs.record('impromptu', {'q': asStr(topic?['q']), 'scores': asMap(f['scores'])});
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final theme = Theme.of(context);
    final cats = asMap(content?['cats']);
    final t = topic;
    return Scaffold(
      appBar: AppBar(title: const Text('即兴应答')),
      body: content == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
              Wrap(spacing: 6, runSpacing: 6, children: [
                ChoiceChip(label: const Text('全部'), selected: cat.isEmpty, onSelected: (_) => setState(() => cat = '')),
                for (final e in cats.entries)
                  ChoiceChip(
                    label: Text(asStr(e.value)),
                    selected: cat == e.key,
                    onSelected: (_) {
                      setState(() => cat = e.key);
                      _next();
                    },
                  ),
              ]),
              const SizedBox(height: 8),
              if (t != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text(asStr(t['q']), style: theme.textTheme.titleMedium)),
                        SpeakButton(asStr(t['q'])),
                      ]),
                      Text(asStr(t['zh']), style: theme.textTheme.bodySmall),
                      const SizedBox(height: 8),
                      Text('回答顺序：直接回答 → 一个理由 → 一个具体例子 → 一句收尾。${asStr(t['hint']).isEmpty ? '' : '提示：${asStr(t['hint'])}'}',
                          style: theme.textTheme.bodySmall),
                      const SizedBox(height: 10),
                      if (left > 0)
                        Row(children: [
                          Text('准备中… $left 秒', style: theme.textTheme.titleMedium),
                          const Spacer(),
                          TextButton(
                            onPressed: () {
                              timer?.cancel();
                              setState(() {
                                left = 0;
                                ready = true;
                              });
                            },
                            child: const Text('准备好了'),
                          ),
                        ])
                      else if (!ready)
                        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                          FilledButton.icon(onPressed: _startPrep, icon: const Icon(Icons.timer_outlined), label: Text('准备 $prep 秒')),
                          DropdownButton<int>(
                            value: prep,
                            items: const [
                              DropdownMenuItem(value: 5, child: Text('5 秒')),
                              DropdownMenuItem(value: 15, child: Text('15 秒')),
                              DropdownMenuItem(value: 30, child: Text('30 秒')),
                            ],
                            onChanged: (v) => setState(() => prep = v ?? prep),
                          ),
                          TextButton(onPressed: _next, child: const Text('换一题')),
                        ])
                      else if (app.settings.quietMode) ...[
                        const Text('安静模式：先打字回答，有机会再开口说。'),
                        TextField(controller: typed, minLines: 3, maxLines: 8, decoration: const InputDecoration(border: OutlineInputBorder())),
                        const SizedBox(height: 6),
                        FilledButton(onPressed: _typedAnswer, child: const Text('提交')),
                      ] else
                        Center(child: RecordButton(onDone: _spoken, maxSeconds: 90, label: '开始回答（最长一分半）')),
                    ]),
                  ),
                ),
              if (metrics != null) ...[
                SpeakFeedbackView(
                  transcript: transcript,
                  metrics: metrics!,
                  feedback: feedback,
                  betterLabel: '参考回答',
                  source: {'from': 'impromptu', 'q': asStr(t?['q'])},
                ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  OutlinedButton(
                      onPressed: () => setState(() {
                            ready = true;
                            metrics = null;
                            feedback = null;
                          }),
                      child: const Text('同一题再答一次')),
                  FilledButton(onPressed: _next, child: const Text('下一题')),
                ]),
              ],
            ]),
    );
  }
}
