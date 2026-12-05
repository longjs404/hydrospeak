import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/stats.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';
import '../listen/playlist_page.dart';
import 'feedback_view.dart';
import 'practice_page.dart';
import 'pron_page.dart' show loadContentJson;

const _masteryNames = ['未准备', '已起草', '跟读过', '能提示复述', '能脱稿'];

/// 面试答案库：按你的素材起草常见博后面试问题的回答，再分四步练到能脱稿说出来。
class InterviewBankPage extends StatefulWidget {
  const InterviewBankPage({super.key});

  @override
  State<InterviewBankPage> createState() => _InterviewBankPageState();
}

class _InterviewBankPageState extends State<InterviewBankPage> {
  Map<String, dynamic>? content;

  @override
  void initState() {
    super.initState();
    loadContentJson('interview').then((c) {
      if (mounted) setState(() => content = c);
    });
  }

  Future<void> _editText(AppState app, String id, String title, String hint) async {
    final c = TextEditingController(text: asStr(app.docs.get('profile', id)?['text']));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 560,
          child: TextField(controller: c, maxLines: 14, minLines: 8, decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder())),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) app.docs.put('profile', id, {'text': c.text.trim()});
  }

  Future<void> _addPapers(AppState app) async {
    final hub = app.hub();
    if (hub == null) {
      showMessage(context, '先在设置里连上 Hub');
      return;
    }
    final papers = await guarded(context, hub.papers);
    if (papers == null || !mounted) return;
    final picked = await showDialog<List<Map<String, dynamic>>>(context: context, builder: (_) => _PaperPicker(papers: papers));
    if (picked == null || picked.isEmpty) return;
    final buf = StringBuffer(asStr(app.docs.get('profile', 'interview')?['text']));
    for (final p in picked) {
      if (!mounted) return;
      final d = await guarded(context, () => hub.paper(asInt(p['id'])));
      if (d == null) continue;
      buf.write('\n\nMy paper: ${asStr(d['title'])} (${asStr(d['year'])}, ${asStr(d['journal'])})\nAbstract: ${asStr(d['abstract'])}');
    }
    app.docs.put('profile', 'interview', {'text': buf.toString().trim()});
    if (mounted) showMessage(context, '已把 ${picked.length} 篇论文的摘要加进素材');
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final c = content;
    final profile = asStr(app.docs.get('profile', 'interview')?['text']);
    final target = asStr(app.docs.get('profile', 'target')?['text']);
    final mine = [
      for (final (id, d, _) in app.docs.all('interview_q'))
        {'id': id, 'q': asStr(d['q']), 'zh': asStr(d['zh']), 'tip': '你在真实对话里被问到过这个问题。先听一遍改好的答法，再练到脱稿。', 'seconds': 90},
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('面试答案库')),
      body: c == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('我的素材', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(profile.isEmpty
                        ? '先写下你的背景（中文英文都行）：博士方向、代表性成果、方法和工具、合作经历、为什么申请。AI 只用这里写的事实起草答案，不会编造。'
                        : profile,
                        maxLines: 4, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      FilledButton.tonal(
                          onPressed: () => _editText(app, 'interview', '我的素材', '例如：博士研究冻土水文的可微分模型……代表论文……会用 Python、PyTorch……'),
                          child: Text(profile.isEmpty ? '填写素材' : '修改素材')),
                      OutlinedButton(onPressed: () => _addPapers(app), child: const Text('从 EndNote 加论文摘要')),
                      OutlinedButton(
                          onPressed: () => _editText(app, 'target', '目标职位', '粘贴招聘广告或写下目标课题组的方向'),
                          child: Text(target.isEmpty ? '目标职位（可选）' : '修改目标职位')),
                    ]),
                  ]),
                ),
              ),
              if (mine.isNotEmpty) ...[
                const SectionTitle('我在真实对话里被问到的'),
                for (final q in mine)
                  () {
                    final a = app.docs.get('answer', asStr(q['id']));
                    final m = asInt(a?['mastery']);
                    return Card(
                      child: ListTile(
                        title: Text(asStr(q['q'])),
                        subtitle: Text('${asStr(q['zh'])}\n${_masteryNames[m.clamp(0, 4)]}'),
                        isThreeLine: true,
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          for (var i = 1; i <= 4; i++) Icon(i <= m ? Icons.star : Icons.star_border, size: 14, color: theme.colorScheme.primary),
                        ]),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AnswerPage(question: q))),
                      ),
                    );
                  }(),
              ],
              for (final g in asList(c['groups']).map(asMap)) ...[
                SectionTitle(asStr(g['title'])),
                for (final q in asList(c['questions']).map(asMap).where((q) => q['group'] == g['id']))
                  () {
                    final a = app.docs.get('answer', asStr(q['id']));
                    final m = asInt(a?['mastery']);
                    return Card(
                      child: ListTile(
                        title: Text(asStr(q['q'])),
                        subtitle: Text('${asStr(q['zh'])}\n${_masteryNames[m.clamp(0, 4)]}${a == null ? '' : ' · 练了 ${asInt(a['practiced'])} 次'}'),
                        isThreeLine: true,
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          for (var i = 1; i <= 4; i++) Icon(i <= m ? Icons.star : Icons.star_border, size: 14, color: theme.colorScheme.primary),
                        ]),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AnswerPage(question: q))),
                      ),
                    );
                  }(),
              ],
            ]),
    );
  }
}

class _PaperPicker extends StatefulWidget {
  const _PaperPicker({required this.papers});

  final List<Map<String, dynamic>> papers;

  @override
  State<_PaperPicker> createState() => _PaperPickerState();
}

class _PaperPickerState extends State<_PaperPicker> {
  String q = '';
  final Set<int> picked = {};

  @override
  Widget build(BuildContext context) {
    final list = widget.papers
        .where((p) => q.isEmpty || '${p['title']} ${asList(p['authors']).join(' ')}'.toLowerCase().contains(q.toLowerCase()))
        .take(80)
        .toList();
    return AlertDialog(
      title: const Text('选你自己的论文'),
      content: SizedBox(
        width: 600,
        height: 460,
        child: Column(children: [
          TextField(decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '按标题或作者搜索（例如你的姓）'), onChanged: (v) => setState(() => q = v)),
          Expanded(
            child: ListView(children: [
              for (final p in list)
                CheckboxListTile(
                  dense: true,
                  value: picked.contains(asInt(p['id'])),
                  onChanged: (v) => setState(() => v == true ? picked.add(asInt(p['id'])) : picked.remove(asInt(p['id']))),
                  title: Text(asStr(p['title']), maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${asList(p['authors']).join(', ')} · ${asStr(p['year'])}', maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ]),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
            onPressed: () => Navigator.pop(context, widget.papers.where((p) => picked.contains(asInt(p['id']))).toList()),
            child: Text('加入（${picked.length}）')),
      ],
    );
  }
}

/// 一道题：起草、修改答案，四步练习（听 → 跟读 → 提示复述 → 脱稿）。
class AnswerPage extends StatefulWidget {
  const AnswerPage({super.key, required this.question});

  final Map<String, dynamic> question;

  @override
  State<AnswerPage> createState() => _AnswerPageState();
}

class _AnswerPageState extends State<AnswerPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final String qid = asStr(widget.question['id']);
  late Map<String, dynamic> data = Map.of(app.docs.get('answer', qid) ?? const {});
  late final TextEditingController text = TextEditingController(text: asStr(data['answer']));
  bool drafting = false;
  String mode = 'cue';
  String transcript = '';
  SpeechMetrics? metrics;
  Map<String, dynamic>? feedback;

  @override
  String get practiceKind => 'answers';

  int get target => asInt(widget.question['seconds'], 90);

  List<String> get keywords => asList(data['keywords']).map((e) => asStr(e)).toList();

  void _save([Map<String, dynamic> extra = const {}]) {
    data = {...data, 'answer': text.text.trim(), ...extra};
    if (asInt(data['mastery']) < 1 && asStr(data['answer']).isNotEmpty) data['mastery'] = 1;
    app.docs.put('answer', qid, data);
  }

  Future<void> _draft() async {
    final profile = asStr(app.docs.get('profile', 'interview')?['text']);
    if (profile.isEmpty) {
      showMessage(context, '先在答案库首页填写“我的素材”，AI 才知道你的经历');
      return;
    }
    setState(() => drafting = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(
            Prompts.interviewAnswer(
                question: asStr(widget.question['q']),
                tip: asStr(widget.question['tip']),
                profile: profile,
                target: asStr(app.docs.get('profile', 'target')?['text'])),
            maxTokens: 2500));
    if (!mounted) return;
    setState(() => drafting = false);
    if (r == null) return;
    text.text = asStr(r['answer']);
    _save({'short': r['short'], 'keywords': r['keywords'], 'zh': r['zh'], 'notes': r['notes']});
    setState(() {});
  }

  Future<void> _recorded(Pcm pcm) async {
    final (t, m) = await transcribeSpeech(app, pcm, context: text.text);
    setState(() {
      transcript = t;
      metrics = m;
      feedback = null;
    });
    app.docs.record('speech', {'src': 'answers', 'qid': qid, ...m.toJson()});
    if (!app.llm.available || t.trim().isEmpty) return;
    final f = await guarded(
        context,
        () => app.llm.chatJson(
            Prompts.answerFeedback(question: asStr(widget.question['q']), prepared: text.text, spoken: t, seconds: pcm.seconds.round()),
            maxTokens: 2500));
    if (!mounted || f == null) return;
    final s = asMap(f['scores']);
    final avg = s.isEmpty ? 0.0 : s.values.map((v) => asDouble(v) ?? 0).reduce((a, b) => a + b) / s.length;
    final reached = mode == 'free' ? (avg >= 4 ? 4 : (avg >= 3 ? 3 : 2)) : (avg >= 3 ? 3 : 2);
    app.docs.record('answers', {'qid': qid, 'mode': mode, 'scores': s, 'seconds': pcm.seconds.round(), 'wpm': m.wpm.round()});
    _save({
      'mastery': reached > asInt(data['mastery']) ? reached : asInt(data['mastery']),
      'practiced': asInt(data['practiced']) + 1,
      'last_ts': DateTime.now().millisecondsSinceEpoch,
    });
    setState(() => feedback = f);
  }

  void _shadow() {
    final sentences = splitSentences(text.text);
    if (sentences.isEmpty) return;
    Navigator.of(context)
        .push(MaterialPageRoute(
            builder: (_) => PracticePage(title: '跟读答案', items: [for (final s in sentences) PracticeItem(text: s)], kind: 'answers')))
        .then((_) {
      if (asInt(data['mastery']) < 2) _save({'mastery': 2});
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final q = widget.question;
    final words = RegExp(r"[A-Za-z']+").allMatches(text.text).length;
    return Scaffold(
      appBar: AppBar(title: const Text('面试答案')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Text(asStr(q['q']), style: theme.textTheme.titleLarge),
        Text(asStr(q['zh'])),
        Row(children: [SpeakButton(asStr(q['q'])), Text('建议 ${target ~/ 60 > 0 ? '${target ~/ 60} 分 ' : ''}${target % 60 > 0 ? '${target % 60} 秒' : ''}')]),
        Card(color: theme.colorScheme.secondaryContainer, child: Padding(padding: const EdgeInsets.all(12), child: Text(asStr(q['tip'])))),
        const SectionTitle('我的答案'),
        TextField(
          controller: text,
          minLines: 6,
          maxLines: 16,
          decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: '可以自己写，也可以让 AI 按你的素材起草后再改',
              helperText: words == 0 ? null : '$words 词，约 ${(words / 140 * 60).round()} 秒（按每分钟 140 词）'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (app.llm.available)
            FilledButton.tonalIcon(
                onPressed: drafting ? null : _draft,
                icon: const Icon(Icons.auto_awesome, size: 18),
                label: Text(drafting ? '正在起草…' : (text.text.isEmpty ? 'AI 起草' : '重新起草'))),
          OutlinedButton(
              onPressed: () {
                _save();
                showMessage(context, '已保存（三台设备同步）');
              },
              child: const Text('保存')),
        ]),
        if (asStr(data['short']).isNotEmpty) ...[
          const SectionTitle('30 秒版本'),
          Card(child: ListTile(title: Text(asStr(data['short'])), trailing: SpeakButton(asStr(data['short'])))),
        ],
        if (asList(data['notes']).isNotEmpty || asStr(data['notes']).isNotEmpty) ...[
          for (final n in data['notes'] is List ? asList(data['notes']) : [data['notes']]) Bullet(asStr(n)),
        ],
        if (text.text.trim().isNotEmpty) ...[
          const SectionTitle('四步练习'),
          Card(
            child: Column(children: [
              ListTile(
                leading: const CircleAvatar(child: Text('1')),
                title: const Text('听：英中英逐句听'),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PlaylistPage(title: '听答案', items: [for (final s in splitSentences(text.text)) PlayItem(s)], practiceKind: 'answers'))),
              ),
              ListTile(leading: const CircleAvatar(child: Text('2')), title: const Text('跟读：逐句录音评分'), onTap: _shadow),
              ListTile(
                leading: const CircleAvatar(child: Text('3')),
                title: const Text('提示复述：看关键词说'),
                selected: mode == 'cue',
                onTap: () => setState(() => mode = 'cue'),
              ),
              ListTile(
                leading: const CircleAvatar(child: Text('4')),
                title: const Text('脱稿：什么都不看'),
                selected: mode == 'free',
                onTap: () => setState(() => mode = 'free'),
              ),
            ]),
          ),
          if (mode == 'cue' && keywords.isNotEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  for (var i = 0; i < keywords.length; i++) Chip(label: Text('${i + 1}. ${keywords[i]}')),
                ]),
              ),
            ),
          if (mode == 'cue' && keywords.isEmpty) const Text('没有关键词：用 AI 起草时会自动生成；也可以直接脱稿练。', style: TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
          Center(child: RecordButton(onDone: _recorded, maxSeconds: target * 2 + 30, label: mode == 'cue' ? '看着关键词说' : '脱稿说')),
          if (metrics != null)
            SpeakFeedbackView(
              transcript: transcript,
              metrics: metrics!,
              feedback: feedback,
              betterKey: 'better',
              betterLabel: '这样说更好',
              source: {'from': 'answers', 'qid': qid},
            ),
        ],
      ]),
    );
  }
}
