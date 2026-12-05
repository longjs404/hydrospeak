import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';
import 'mistakes_page.dart' show mistakeCategory, mistakeCategoryNames;

/// 把会议软件、字幕文件导出的记录变成纯文字：去掉 SRT/VTT 的序号和时间轴，
/// JSON 里取 speaker + text，连续重复的行（自动字幕常见）只留一行。
String transcriptText(String filename, String raw) {
  final name = filename.toLowerCase();
  List<String> lines;
  if (name.endsWith('.json')) {
    lines = [];
    void walk(Object? v) {
      if (v is List) {
        for (final x in v) {
          walk(x);
        }
      } else if (v is Map) {
        final text = v['text'] ?? v['content'] ?? v['transcript'] ?? v['en'];
        if (text is String && text.trim().isNotEmpty) {
          final who = v['speaker'] ?? v['role'] ?? v['name'];
          lines.add(who is String && who.isNotEmpty ? '$who: ${text.trim()}' : text.trim());
        } else {
          v.values.forEach(walk);
        }
      }
    }

    try {
      walk(jsonDecode(raw));
    } on FormatException {
      lines = raw.split('\n');
    }
  } else {
    final time = RegExp(r'^\s*(\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3}\s*-->');
    lines = [
      for (final l in raw.replaceAll('\r', '').split('\n'))
        if (!time.hasMatch(l) && !RegExp(r'^\s*\d+\s*$').hasMatch(l) && l.trim() != 'WEBVTT' && !l.startsWith('NOTE'))
          // VTT 的 <v 说话人>文字</v>
          l.replaceAllMapped(RegExp(r'<v\s+([^>]+)>'), (m) => '${m[1]}: ').replaceAll(RegExp(r'</?[a-z.0-9]+[^>]*>'), '').trim(),
    ];
  }
  final out = <String>[];
  for (final l in lines.map((e) => e.trim()).where((e) => e.isNotEmpty)) {
    if (out.isEmpty || out.last != l) out.add(l);
  }
  return out.join('\n');
}

/// 太长的记录保留开头和结尾。
String transcriptMaterial(String text, {int max = 30000}) {
  if (text.length <= max) return text;
  final head = (max * 0.6).round();
  return '${text.substring(0, head)}\n[...]\n${text.substring(text.length - (max - head))}';
}

/// 导入真实对话：贴上或选择会议、面试、组会的文字记录，AI 复盘你的错、别人值得学的说法和被问到的问题，
/// 勾选的分别进错误档案、复习卡片和面试答案库。
class TranscriptImportPage extends StatefulWidget {
  const TranscriptImportPage({super.key});

  @override
  State<TranscriptImportPage> createState() => _TranscriptImportPageState();
}

class _TranscriptImportPageState extends State<TranscriptImportPage> {
  late final AppState app = appOf(context, listen: false);
  final text = TextEditingController();
  final me = TextEditingController();
  Map<String, dynamic>? result;
  final Set<int> selC = {}, selE = {}, selQ = {};
  bool busy = false;
  bool saved = false;

  @override
  void dispose() {
    text.dispose();
    me.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _list(String k) => asList(result?[k]).map(asMap).toList();

  Future<void> _pick() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['txt', 'md', 'srt', 'vtt', 'json']);
    final f = files.firstOrNull;
    if (f == null) return;
    final raw = utf8.decode(await f.readAsBytes(), allowMalformed: true);
    setState(() => text.text = transcriptText(f.name, raw));
  }

  Future<void> _review() async {
    if (text.text.trim().isEmpty) return;
    setState(() => busy = true);
    final r = await guarded(
        context, () => app.llm.chatJson(Prompts.transcriptReview(transcript: transcriptMaterial(text.text.trim()), me: me.text), maxTokens: 5000));
    if (!mounted) return;
    setState(() {
      busy = false;
      if (r != null) {
        result = r;
        saved = false;
        selC
          ..clear()
          ..addAll(List.generate(asList(r['corrections']).length, (i) => i));
        selE
          ..clear()
          ..addAll(List.generate(asList(r['expressions']).length, (i) => i));
        selQ
          ..clear()
          ..addAll(List.generate(asList(r['questions']).length, (i) => i));
      }
    });
  }

  void _save() {
    final cs = _list('corrections'), es = _list('expressions'), qs = _list('questions');
    for (final i in selC) {
      final c = cs[i];
      app.study.addMistake(mistakeCategory(asStr(c['category'])), asStr(c['wrong']), asStr(c['better']), note: asStr(c['why']));
      app.study.addCard(
          kind: 'correction', front: '改正：${asStr(c['wrong'])}', back: asStr(c['better']), note: asStr(c['why']), source: const {'from': 'transcript'});
    }
    for (final i in selE) {
      final e = es[i];
      app.study.addCard(kind: 'phrase', front: asStr(e['zh']), back: asStr(e['en']), note: asStr(e['note']), source: const {'from': 'transcript'});
    }
    for (final i in selQ) {
      final q = qs[i];
      final id = 'mine-${shortHash(asStr(q['q']).toLowerCase())}';
      app.docs.put('interview_q', id, {'q': asStr(q['q']), 'zh': asStr(q['zh']), 'ts': DateTime.now().millisecondsSinceEpoch});
      if (app.docs.get('answer', id) == null && asStr(q['better']).isNotEmpty) {
        app.docs.put('answer', id, {'answer': asStr(q['better']), 'mastery': 1});
      }
    }
    setState(() => saved = true);
    showMessage(context, '已保存：错误进了错误档案，说法进了复习卡片，问题进了面试答案库');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = _list('corrections'), es = _list('expressions'), qs = _list('questions');
    final n = selC.length + selE.length + selQ.length;
    return Scaffold(
      appBar: AppBar(title: const Text('导入真实对话')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const Text('把真实的面试、组会、和导师谈话的文字记录贴进来（腾讯会议、Zoom 的转写，或者字幕文件），AI 帮你复盘：哪里说错了，别人哪些说法值得学，被问到的问题下次怎么答更好。'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(onPressed: _pick, icon: const Icon(Icons.upload_file), label: const Text('选择文件（txt、srt、vtt、json）')),
        ]),
        const SizedBox(height: 8),
        TextField(
          controller: text,
          minLines: 6,
          maxLines: 12,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '或者直接粘贴文字记录'),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: me,
          decoration: const InputDecoration(labelText: '记录里你是哪位说话人（可选）', hintText: '例如 Speaker 2、Junshui、我'),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: busy || !app.llm.available ? null : _review,
          icon: const Icon(Icons.auto_awesome),
          label: Text(busy ? '正在复盘…' : '开始复盘'),
        ),
        if (!app.llm.available) const Text('需要大模型：请在 设置 › 服务 里填写 API Key。'),
        if (result != null) ...[
          const SizedBox(height: 12),
          Text(asStr(result!['summary']), style: theme.textTheme.bodyLarge),
          if (cs.isNotEmpty) const SectionTitle('可以说得更好（进错误档案）'),
          for (var i = 0; i < cs.length; i++)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: selC.contains(i),
              onChanged: saved ? null : (v) => setState(() => v == true ? selC.add(i) : selC.remove(i)),
              title: Text.rich(TextSpan(children: [
                TextSpan(text: asStr(cs[i]['wrong']), style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey)),
                const TextSpan(text: '\n'),
                TextSpan(text: asStr(cs[i]['better']), style: const TextStyle(fontWeight: FontWeight.w600)),
              ])),
              subtitle: Text('${mistakeCategoryNames[mistakeCategory(asStr(cs[i]['category']))]} · ${asStr(cs[i]['why'])}'),
            ),
          if (es.isNotEmpty) const SectionTitle('别人用得好的说法（进复习卡片）'),
          for (var i = 0; i < es.length; i++)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: selE.contains(i),
              onChanged: saved ? null : (v) => setState(() => v == true ? selE.add(i) : selE.remove(i)),
              title: Text(asStr(es[i]['en'])),
              subtitle: Text([asStr(es[i]['zh']), asStr(es[i]['note'])].where((s) => s.isNotEmpty).join(' · ')),
              secondary: SpeakButton(asStr(es[i]['en'])),
            ),
          if (qs.isNotEmpty) const SectionTitle('被问到的问题（进面试答案库，附上更好的答法）'),
          for (var i = 0; i < qs.length; i++)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: selQ.contains(i),
              onChanged: saved ? null : (v) => setState(() => v == true ? selQ.add(i) : selQ.remove(i)),
              title: Text(asStr(qs[i]['q'])),
              subtitle: Text('${asStr(qs[i]['zh'])}\n${asStr(qs[i]['better'])}'),
              isThreeLine: true,
            ),
          if (asStr(result!['next']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('下次练：${asStr(result!['next'])}')),
          const SizedBox(height: 12),
          FilledButton(onPressed: saved || n == 0 ? null : _save, child: Text(saved ? '已保存' : '保存勾选的 $n 项')),
        ],
      ]),
    );
  }
}
