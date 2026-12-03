import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/content.dart';
import '../../core/util.dart';
import '../../services/llm.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';

class _Msg {
  _Msg(this.ai, this.text);

  final bool ai;
  final String text;
  String? zh;
}

/// 情景对话：按一下说话（或打字），AI 扮演对方；卡壳时求助；结束后统一纠错。
class RoleplayPage extends StatefulWidget {
  const RoleplayPage({super.key, required this.scenario});

  final Scenario scenario;

  @override
  State<RoleplayPage> createState() => _RoleplayPageState();
}

class _RoleplayPageState extends State<RoleplayPage> with PracticeTimer {
  final List<_Msg> msgs = [];
  final TextEditingController input = TextEditingController();
  final ScrollController scroll = ScrollController();
  String extra = '';
  bool thinking = false;
  bool typing = false;
  String? hint;
  Map<String, dynamic>? feedback;
  bool ending = false;
  final Set<int> savedCorrections = {};
  bool savedPhrases = false;

  Scenario get sc => widget.scenario;

  @override
  String get practiceKind => sc.isInterview ? 'interview' : 'roleplay';

  @override
  String get practiceRef => sc.id;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _begin());
  }

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  String get _system => Prompts.roleplaySystem(role: sc.role, userRole: sc.userRole, goal: sc.goal, extra: extra);

  List<ChatMsg> _history() => [
        ChatMsg.system(_system),
        if (msgs.isEmpty || !msgs.first.ai) const ChatMsg.user('(The conversation starts now. Say your first line.)'),
        for (final m in msgs) m.ai ? ChatMsg.assistant(m.text) : ChatMsg.user(m.text),
      ];

  void _scrollDown() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) {
          scroll.animateTo(scroll.position.maxScrollExtent + 200,
              duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
        }
      });

  Future<void> _begin() async {
    if (sc.allowExtra && extra.isEmpty) await _editExtra(first: true);
    if (!mounted) return;
    if (sc.opening.isNotEmpty) {
      setState(() => msgs.add(_Msg(true, sc.opening)));
      _say(sc.opening);
    } else {
      await _reply();
    }
  }

  Future<void> _say(String text) async {
    final app = appOf(context, listen: false);
    if (app.settings.quietMode) return;
    await guarded(context, () => app.speak(text, male: sc.male));
  }

  Future<void> _reply() async {
    final app = appOf(context, listen: false);
    setState(() => thinking = true);
    final r = await guarded(context, () => app.llm.chat(_history(), temperature: 0.7, maxTokens: 220));
    if (!mounted) return;
    setState(() => thinking = false);
    if (r == null) return;
    final text = r.replaceAll(RegExp(r'^\s*\(?[A-Z][a-z]+\)?:\s*'), '').trim();   // 去掉“Professor: ”之类的前缀
    setState(() => msgs.add(_Msg(true, text)));
    _scrollDown();
    await _say(text);
  }

  Future<void> _userSaid(String text) async {
    if (text.trim().isEmpty) return;
    setState(() {
      msgs.add(_Msg(false, text.trim()));
      hint = null;
    });
    practiceItems++;
    _scrollDown();
    await _reply();
  }

  Future<void> _fromVoice(Pcm pcm) async {
    final app = appOf(context, listen: false);
    final lastAi = msgs.lastWhere((m) => m.ai, orElse: () => _Msg(true, '')).text;
    final text = await app.speech.transcribe(pcm, context: app.asrContext('Previous line: $lastAi'));
    if (text.isEmpty) {
      if (mounted) showMessage(context, '没有识别出内容，请再说一次');
      return;
    }
    await _userSaid(text);
  }

  Future<void> _editExtra({bool first = false}) async {
    final ctrl = TextEditingController(text: extra);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(sc.isInterview ? '补充职位信息（可选）' : '补充背景（可选）'),
        content: SizedBox(
          width: 520,
          child: TextField(
            controller: ctrl,
            maxLines: 8,
            decoration: InputDecoration(
              hintText: sc.isInterview
                  ? '粘贴招聘广告、课题组方向或 PI 的研究简介，问题会更贴近这个职位'
                  : '粘贴你的报告摘要或要讲的内容，提问会更有针对性',
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(first ? '跳过' : '取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('确定')),
        ],
      ),
    );
    if (r != null) setState(() => extra = r);
  }

  Future<void> _stuck() async {
    final app = appOf(context, listen: false);
    final ctrl = TextEditingController();
    final want = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('卡壳了？'),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            maxLines: 3,
            decoration: const InputDecoration(hintText: '用中文写下你想说的意思，比如：我们的模型在冬季低估了径流'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('给我英文说法')),
        ],
      ),
    );
    if (want == null || want.isEmpty || !mounted) return;
    final lastAi = msgs.lastWhere((m) => m.ai, orElse: () => _Msg(true, '')).text;
    final r = await guarded(context, () => app.llm.chatJson(Prompts.stuckHelp(want, context: lastAi)));
    if (r == null || !mounted) return;
    final options = asList(r['options']).map(asMap).toList();
    if (options.isEmpty) return;
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
        const Padding(padding: EdgeInsets.all(8), child: Text('选一句，先听一遍，再自己说出来')),
        for (final o in options)
          Card(
            child: ListTile(
              title: Text(asStr(o['en'])),
              subtitle: Text(asStr(o['note'])),
              trailing: SpeakButton(asStr(o['en'])),
              onTap: () => Navigator.pop(ctx, asStr(o['en'])),
            ),
          ),
      ]),
    );
    if (pick != null && mounted) {
      setState(() => hint = pick);
      app.study.addCard(kind: 'phrase', front: want, back: pick, source: {'from': 'stuck', 'scenario': sc.id});
    }
  }

  Future<void> _translate(_Msg m) async {
    final app = appOf(context, listen: false);
    final r = await guarded(context, () => app.llm.chat(Prompts.translate(m.text), maxTokens: 300));
    if (r != null && mounted) setState(() => m.zh = r);
  }

  Future<void> _end() async {
    final app = appOf(context, listen: false);
    final turns = [for (final m in msgs) {'speaker': m.ai ? 'partner' : 'learner', 'text': m.text}];
    if (msgs.where((m) => !m.ai).isEmpty) {
      Navigator.pop(context);
      return;
    }
    setState(() => ending = true);
    final r = await guarded(context,
        () => app.llm.chatJson(Prompts.roleplayFeedback(scenario: '${sc.title}: ${sc.goal}', turns: turns), maxTokens: 2500));
    if (!mounted) return;
    setState(() {
      ending = false;
      feedback = r ?? {'summary': '没有拿到反馈，可以稍后重试。'};
    });
    app.study.finishRoleplay({
      'scenario': sc.id,
      'title': sc.title,
      'turns': msgs.where((m) => !m.ai).length,
      'summary': asStr(feedback!['summary']),
      'score': asInt(feedback!['score'], -1),
      'corrections': asList(feedback!['corrections']).length,
    });
    flushPractice();
  }

  void _saveCorrection(int k, Map<String, dynamic> c) {
    final app = appOf(context, listen: false);
    app.study.addCard(
        kind: 'correction',
        front: '改正：${asStr(c['wrong'])}',
        back: asStr(c['better']),
        note: asStr(c['why']),
        source: {'from': 'roleplay', 'scenario': sc.id});
    app.study.addMistake(asStr(c['category']), asStr(c['wrong']), asStr(c['better']), note: asStr(c['why']));
    setState(() => savedCorrections.add(k));
  }

  void _savePhrases(List<Map<String, dynamic>> phrases) {
    final app = appOf(context, listen: false);
    for (final p in phrases) {
      app.study.addCard(kind: 'phrase', front: asStr(p['zh']), back: asStr(p['en']), source: {'from': 'roleplay', 'scenario': sc.id});
    }
    setState(() => savedPhrases = true);
    showMessage(context, '已加入 ${phrases.length} 张卡片');
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final quiet = app.settings.quietMode;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(sc.title),
        actions: [
          if (sc.allowExtra) IconButton(tooltip: '补充背景', icon: const Icon(Icons.description_outlined), onPressed: _editExtra),
          if (feedback == null)
            TextButton(onPressed: ending ? null : _end, child: Text(ending ? '正在生成反馈…' : '结束并看反馈')),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: ListView(controller: scroll, padding: const EdgeInsets.all(12), children: [
            if (sc.tips.isNotEmpty)
              Card(
                color: theme.colorScheme.surfaceContainerHighest,
                child: ExpansionTile(
                  title: const Text('可能用得上的说法'),
                  subtitle: Text(sc.goal),
                  children: [
                    for (final t in sc.tips)
                      ListTile(
                        dense: true,
                        title: Text(asStr(t['en'])),
                        subtitle: Text(asStr(t['zh'])),
                        trailing: SpeakButton(asStr(t['en'])),
                      ),
                  ],
                ),
              ),
            for (final m in msgs) _bubble(m, theme),
            if (thinking)
              const Padding(
                  padding: EdgeInsets.all(12),
                  child: Row(children: [SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)), Text('  对方在想…')])),
            if (feedback != null) _feedbackView(feedback!, theme),
          ]),
        ),
        if (feedback == null) _inputBar(quiet, theme),
      ]),
    );
  }

  Widget _bubble(_Msg m, ThemeData theme) {
    final bg = m.ai ? theme.colorScheme.surfaceContainerHighest : theme.colorScheme.primaryContainer;
    return Align(
      alignment: m.ai ? Alignment.centerLeft : Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Card(
          color: bg,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SelectableText(m.text, style: const TextStyle(fontSize: 16)),
              if (m.zh != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(m.zh!, style: theme.textTheme.bodySmall)),
              Row(mainAxisSize: MainAxisSize.min, children: [
                SpeakButton(m.text, male: m.ai && sc.male),
                if (m.ai) SpeakButton(m.text, male: sc.male, rate: 0.75, icon: Icons.slow_motion_video),
                if (m.ai && m.zh == null) TextButton(onPressed: () => _translate(m), child: const Text('看中文')),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _inputBar(bool quiet, ThemeData theme) {
    final showText = quiet || typing;
    return SafeArea(
      top: false,
      child: Material(
        elevation: 4,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (hint != null)
              Card(
                color: theme.colorScheme.tertiaryContainer,
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.lightbulb_outline),
                  title: Text(hint!),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    SpeakButton(hint!),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => hint = null)),
                  ]),
                ),
              ),
            if (showText)
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: input,
                    minLines: 1,
                    maxLines: 3,
                    decoration: const InputDecoration(hintText: '用英文回复'),
                    onSubmitted: (_) {
                      final t = input.text;
                      input.clear();
                      _userSaid(t);
                    },
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.send),
                  onPressed: thinking
                      ? null
                      : () {
                          final t = input.text;
                          input.clear();
                          _userSaid(t);
                        },
                ),
                if (!quiet) IconButton(icon: const Icon(Icons.mic), onPressed: () => setState(() => typing = false)),
              ])
            else
              Row(children: [
                TextButton.icon(onPressed: _stuck, icon: const Icon(Icons.help_outline), label: const Text('卡壳求助')),
                const Spacer(),
                RecordButton(label: thinking ? '等对方说完' : '点击说话', maxSeconds: 90, big: false, onDone: _fromVoice),
                const Spacer(),
                IconButton(tooltip: '打字', icon: const Icon(Icons.keyboard), onPressed: () => setState(() => typing = true)),
              ]),
          ]),
        ),
      ),
    );
  }

  Widget _feedbackView(Map<String, dynamic> f, ThemeData theme) {
    final corrections = asList(f['corrections']).map(asMap).toList();
    final phrases = asList(f['phrases']).map(asMap).toList();
    final score = asInt(f['score'], -1);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text('反馈', style: theme.textTheme.titleLarge),
            const Spacer(),
            if (score >= 0) Text('$score 分', style: theme.textTheme.titleLarge?.copyWith(color: scoreColor(context, score.toDouble()))),
          ]),
          const SizedBox(height: 8),
          Text(asStr(f['summary'])),
          for (final s in asList(f['strengths'])) Bullet(asStr(s), color: Colors.green),
          if (corrections.isNotEmpty) const SectionTitle('可以说得更好'),
          for (var k = 0; k < corrections.length; k++)
            Card(
              child: ListTile(
                title: Text.rich(TextSpan(children: [
                  TextSpan(
                      text: asStr(corrections[k]['wrong']),
                      style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey)),
                  const TextSpan(text: '\n'),
                  TextSpan(text: asStr(corrections[k]['better']), style: const TextStyle(fontWeight: FontWeight.w600)),
                ])),
                subtitle: Text(asStr(corrections[k]['why'])),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  SpeakButton(asStr(corrections[k]['better'])),
                  savedCorrections.contains(k)
                      ? const Icon(Icons.check, color: Colors.green)
                      : IconButton(
                          tooltip: '加入复习卡片和错误档案',
                          icon: const Icon(Icons.bookmark_add_outlined),
                          onPressed: () => _saveCorrection(k, corrections[k])),
                ]),
              ),
            ),
          if (phrases.isNotEmpty) ...[
            SectionTitle('这个场景常用的说法',
                trailing: TextButton(onPressed: savedPhrases ? null : () => _savePhrases(phrases), child: Text(savedPhrases ? '已加入' : '全部加入卡片'))),
            for (final p in phrases)
              ListTile(dense: true, title: Text(asStr(p['en'])), subtitle: Text(asStr(p['zh'])), trailing: SpeakButton(asStr(p['en']))),
          ],
          if (asStr(f['next']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('下次：${asStr(f['next'])}')),
          const SizedBox(height: 12),
          Row(children: [
            OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('完成')),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => RoleplayPage(scenario: sc))),
              child: const Text('再练一次'),
            ),
          ]),
        ]),
      ),
    );
  }
}
