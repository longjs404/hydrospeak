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

/// 口语日记：每天随便说一两分钟，给出改正、地道说法和值得记的表达。
class DiaryPage extends StatefulWidget {
  const DiaryPage({super.key});

  @override
  State<DiaryPage> createState() => _DiaryPageState();
}

class _DiaryPageState extends State<DiaryPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  List<Map<String, dynamic>> prompts = [];
  int pick = 0;
  bool free = false;
  String transcript = '';
  SpeechMetrics? metrics;
  Map<String, dynamic>? feedback;
  String? entryId;

  @override
  String get practiceKind => 'diary';

  @override
  void initState() {
    super.initState();
    loadContentJson('diary').then((c) {
      if (!mounted) return;
      setState(() {
        prompts = asList(c['prompts']).map(asMap).toList();
        final day = DateTime.now().difference(DateTime(2026)).inDays;
        pick = prompts.isEmpty ? 0 : day % prompts.length;
      });
    });
  }

  Map<String, dynamic> get prompt => free || prompts.isEmpty ? {'en': '自由说：今天想说什么都可以', 'zh': ''} : prompts[pick];

  Future<void> _done(Pcm pcm) async {
    final (text, m) = await transcribeSpeech(app, pcm, context: asStr(prompt['en']));
    final id = '${DateTime.now().millisecondsSinceEpoch}';
    setState(() {
      transcript = text;
      metrics = m;
      feedback = null;
      entryId = id;
    });
    app.docs.record('speech', {'src': 'diary', ...m.toJson()});
    _save();
    if (!app.llm.available || text.trim().isEmpty) return;
    final f = await guarded(context,
        () => app.llm.chatJson(Prompts.diaryFeedback(prompt: asStr(prompt['en']), transcript: text, seconds: pcm.seconds.round()), maxTokens: 2500));
    if (!mounted || f == null) return;
    setState(() => feedback = f);
    _save();
  }

  void _save() {
    final id = entryId;
    if (id == null) return;
    app.docs.put('diary', id, {
      'date': dayKey(DateTime.now()),
      'prompt': prompt['en'],
      'transcript': transcript,
      'metrics': metrics?.toJson(),
      'feedback': feedback,
    });
  }

  void _openEntry(Map<String, dynamic> d) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text('口语日记 ${asStr(d['date'])}')),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          Text(asStr(d['prompt']), style: Theme.of(context).textTheme.titleMedium),
          SpeakFeedbackView(
            transcript: asStr(d['transcript']),
            metrics: SpeechMetrics(asInt(asMap(d['metrics'])['words']), asDouble(asMap(d['metrics'])['seconds']) ?? 0,
                asMap(asMap(d['metrics'])['fillers']).map((k, v) => MapEntry(k, asInt(v)))),
            feedback: d['feedback'] == null ? null : asMap(d['feedback']),
            source: const {'from': 'diary'},
          ),
        ]),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final theme = Theme.of(context);
    final history = app.docs.all('diary');
    return Scaffold(
      appBar: AppBar(title: const Text('口语日记')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('今天的题目', style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              Text(asStr(prompt['en']), style: theme.textTheme.titleMedium),
              if (asStr(prompt['zh']).isNotEmpty) Text(asStr(prompt['zh']), style: theme.textTheme.bodySmall),
              Wrap(spacing: 8, children: [
                TextButton(
                    onPressed: prompts.isEmpty ? null : () => setState(() {
                          free = false;
                          pick = (pick + 1) % prompts.length;
                        }),
                    child: const Text('换一个')),
                TextButton(onPressed: () => setState(() => free = true), child: const Text('自由说')),
              ]),
              const SizedBox(height: 8),
              const Text('说 1～3 分钟，不用准备，说错了也没关系。', style: TextStyle(fontSize: 12)),
              const SizedBox(height: 8),
              Center(child: RecordButton(onDone: _done, maxSeconds: 180, label: '点击开始说')),
            ]),
          ),
        ),
        if (metrics != null)
          SpeakFeedbackView(transcript: transcript, metrics: metrics!, feedback: feedback, source: {'from': 'diary', 'entry': entryId}),
        if (history.isNotEmpty) ...[
          const SectionTitle('以前的日记'),
          for (final (_, d, _) in history.take(30))
            Card(
              child: ListTile(
                title: Text(asStr(d['prompt']), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${asStr(d['date'])} · ${asInt(asMap(d['metrics'])['wpm'])} 词/分 · ${asStr(d['transcript'])}',
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openEntry(d),
              ),
            ),
        ],
      ]),
    );
  }
}
