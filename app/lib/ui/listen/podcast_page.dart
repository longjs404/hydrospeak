import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/llm.dart';
import '../../services/prompts.dart';
import '../../services/speech.dart';
import '../../services/wav.dart';
import '../common.dart';
import 'playlist_page.dart';

/// 喂给大模型的论文材料：太长时保留开头（引言、方法）和结尾（讨论、结论），中间省略。
String paperMaterial(List<String> paras, {int max = 28000}) {
  final all = paras.map((p) => p.trim()).where((p) => p.isNotEmpty).join('\n\n');
  if (all.length <= max) return all;
  final head = (max * 0.65).round();
  return '${all.substring(0, head)}\n\n[...]\n\n${all.substring(all.length - (max - head))}';
}

/// 播客脚本的一行：A 是 Amy（女声，讲解），B 是 Ben（男声，提问）。
class PodcastLine {
  PodcastLine(this.speaker, this.en, this.zh);

  final String speaker;
  final String en;
  final String zh;

  bool get male => speaker == 'B';

  String get name => male ? 'Ben' : 'Amy';
}

List<PodcastLine> podcastLines(Map<String, dynamic>? doc) => [
      for (final l in asList(doc?['lines']).map(asMap))
        if (asStr(l['en']).trim().isNotEmpty)
          PodcastLine(asStr(l['speaker']).trim().toUpperCase() == 'B' ? 'B' : 'A', asStr(l['en']).trim(), asStr(l['zh']).trim()),
    ];

/// 把脚本合成成一个 WAV。[ece] 为 true 时每句按 英、中、英 朗读。
Future<Uint8List> renderPodcast(
  Future<Pcm?> Function(String text, bool male, String lang) tts,
  List<PodcastLine> lines, {
  bool ece = false,
  int sampleRate = 24000,
  void Function(int done, int total)? progress,
}) async {
  final out = BytesBuilder(copy: false);
  void pause(double seconds) => out.add(Uint8List((seconds * sampleRate).round() * 2));
  var done = 0;
  for (final l in lines) {
    final parts = ece && l.zh.isNotEmpty ? [(l.en, 'en'), (l.zh, 'zh'), (l.en, 'en')] : [(l.en, 'en')];
    for (final (text, lang) in parts) {
      final p = await tts(text, l.male, lang);
      if (p == null) throw SpeechException('导出音频需要云端朗读服务（Azure、阿里云百炼或讯飞），请在 设置 › 服务 里配置');
      final s = p.sampleRate == sampleRate ? p : resample(p, sampleRate);
      out.add(s.samples.buffer.asUint8List(s.samples.offsetInBytes, s.samples.lengthInBytes));
      pause(ece ? 0.6 : 0.35);
    }
    progress?.call(++done, lines.length);
  }
  final bytes = out.takeBytes();
  return buildWav(Pcm(Int16List.sublistView(bytes), sampleRate));
}

/// 论文播客：大模型把论文写成两位主持人的对谈，双声朗读。可以逐句英中英精听，也可以导出成音频文件路上听。
/// 从阅读页进入时带着论文正文（可以生成）；从听力列表进入时只播放已经生成的。
class PodcastPage extends StatefulWidget {
  const PodcastPage({super.key, required this.paperKey, this.title = '', this.paras});

  final String paperKey;
  final String title;
  final List<String>? paras;

  @override
  State<PodcastPage> createState() => _PodcastPageState();
}

class _PodcastPageState extends State<PodcastPage> {
  late final AppState app = appOf(context, listen: false);
  int minutes = 5;
  bool busy = false;
  String status = '';

  Map<String, dynamic>? get doc => app.docs.get('podcast', widget.paperKey);

  Future<void> _generate() async {
    final paras = widget.paras;
    if (paras == null || paras.isEmpty) return;
    setState(() {
      busy = true;
      status = '正在写脚本（一两分钟）…';
    });
    try {
      final r = await app.llm.chatJson(
        Prompts.podcastScript(title: widget.title, content: paperMaterial(paras), minutes: minutes),
        temperature: 0.5,
        maxTokens: 9000,
      );
      final lines = asList(r['lines']).map(asMap).where((l) => asStr(l['en']).trim().isNotEmpty).toList();
      if (lines.length < 4) throw AiException('大模型返回的脚本太短，请重试');
      app.docs.put('podcast', widget.paperKey, {
        'title': widget.title,
        'minutes': minutes,
        'lines': [
          for (final l in lines) {'speaker': asStr(l['speaker']), 'en': asStr(l['en']).trim(), 'zh': asStr(l['zh']).trim()}
        ],
        'terms': [
          for (final t in asList(r['terms']).map(asMap))
            if (asStr(t['en']).isNotEmpty) {'en': asStr(t['en']), 'zh': asStr(t['zh'])}
        ],
        'created': DateTime.now().millisecondsSinceEpoch,
      });
    } on Exception catch (e) {
      if (mounted) showMessage(context, '$e');
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          status = '';
        });
      }
    }
  }

  Future<void> _delete() async {
    if (!await confirmDialog(context, '删除这期播客？', '脚本会从所有设备上删除，之后可以重新生成。')) return;
    app.docs.delete('podcast', widget.paperKey);
    if (mounted && widget.paras == null) Navigator.of(context).pop();
  }

  void _play(List<PodcastLine> lines, int start) {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PlaylistPage(
              title: widget.title.isEmpty ? '论文播客' : widget.title,
              items: [for (final l in lines) PlayItem(l.en, zh: l.zh, title: l.name, male: l.male)],
              start: start,
              practiceKind: 'podcast',
            )));
  }

  Future<void> _export(List<PodcastLine> lines, bool ece) async {
    setState(() {
      busy = true;
      status = '正在合成音频…';
    });
    try {
      final wav = await renderPodcast((t, male, lang) => app.speech.ttsPcm(t, male: male, lang: lang), lines, ece: ece, progress: (d, n) {
        if (mounted) setState(() => status = '正在合成音频 $d / $n');
      });
      final name = '${safeFileName(widget.title.isEmpty ? 'podcast' : widget.title, max: 60)}${ece ? ' (英中英)' : ''}.wav';
      final saved = await FilePicker.saveFile(fileName: name, bytes: wav, mimeType: 'audio/wav', dialogTitle: '保存播客音频');
      if (mounted && saved != null) showMessage(context, '已保存');
    } on Exception catch (e) {
      if (mounted) showMessage(context, '$e');
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          status = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final theme = Theme.of(context);
    final d = doc;
    final lines = podcastLines(d);
    final canMake = (widget.paras?.isNotEmpty ?? false) && app.llm.available;
    final terms = asList(d?['terms']).map(asMap).toList();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title.isEmpty ? '论文播客' : widget.title, maxLines: 1, overflow: TextOverflow.ellipsis), actions: [
        if (d != null) IconButton(tooltip: '删除这期播客', icon: const Icon(Icons.delete_outline), onPressed: busy ? null : _delete),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  lines.isEmpty
                      ? '把这篇论文变成两位主持人的英文对谈：Amy 讲解，Ben 提问。听专家怎么用口语讲问题、方法、发现和局限。'
                      : '${lines.length} 段对话 · 约 ${asInt(d?['minutes'], 5)} 分钟',
                  style: lines.isEmpty ? null : theme.textTheme.titleMedium),
              const SizedBox(height: 10),
              if (lines.isNotEmpty)
                Wrap(spacing: 8, runSpacing: 8, children: [
                  FilledButton.icon(onPressed: busy ? null : () => _play(lines, 0), icon: const Icon(Icons.play_arrow), label: const Text('播放（可英中英）')),
                  OutlinedButton.icon(
                      onPressed: busy ? null : () => _export(lines, false), icon: const Icon(Icons.download), label: const Text('导出音频（英文）')),
                  OutlinedButton.icon(
                      onPressed: busy ? null : () => _export(lines, true), icon: const Icon(Icons.download), label: const Text('导出音频（英中英）')),
                ]),
              if (canMake) ...[
                if (lines.isNotEmpty) const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  const Text('时长'),
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 3, label: Text('3 分钟')),
                      ButtonSegment(value: 5, label: Text('5 分钟')),
                      ButtonSegment(value: 8, label: Text('8 分钟')),
                    ],
                    selected: {minutes},
                    onSelectionChanged: busy ? null : (v) => setState(() => minutes = v.first),
                  ),
                ]),
                const SizedBox(height: 8),
                lines.isEmpty
                    ? FilledButton.icon(onPressed: busy ? null : _generate, icon: const Icon(Icons.podcasts), label: const Text('生成播客'))
                    : TextButton.icon(onPressed: busy ? null : _generate, icon: const Icon(Icons.refresh), label: const Text('重新生成')),
              ],
              if (lines.isEmpty && !canMake)
                Text(app.llm.available ? '请从精读页打开这篇论文再生成。' : '生成播客需要大模型：请在 设置 › 服务 里填写 API Key。'),
              if (busy) ...[const SizedBox(height: 10), const LinearProgressIndicator(), const SizedBox(height: 4), Text(status)],
            ]),
          ),
        ),
        if (terms.isNotEmpty) ...[
          const SectionTitle('本期术语'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final t in terms) Chip(visualDensity: VisualDensity.compact, label: Text('${asStr(t['en'])}  ${asStr(t['zh'])}')),
          ]),
        ],
        if (lines.isNotEmpty) const SectionTitle('脚本（点一句从这里开始播放）'),
        for (var i = 0; i < lines.length; i++)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(
              radius: 16,
              backgroundColor: lines[i].male ? theme.colorScheme.tertiaryContainer : theme.colorScheme.primaryContainer,
              child: Text(lines[i].name[0]),
            ),
            title: Text(lines[i].en),
            subtitle: lines[i].zh.isEmpty ? null : Text(lines[i].zh),
            onTap: busy ? null : () => _play(lines, i),
          ),
      ]),
    );
  }
}
