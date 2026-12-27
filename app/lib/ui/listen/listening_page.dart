import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/storage.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/file_asr.dart';
import '../../services/prompts.dart';
import '../../services/speech.dart';
import '../../services/wav.dart';
import '../common.dart';
import 'dictation_pages.dart';
import 'playlist_page.dart';
import 'podcast_page.dart';

const mediaExtensions = ['mp3', 'm4a', 'wav', 'aac', 'flac', 'mp4', 'm4v', 'mov'];

Future<Directory> listeningDir() async {
  final d = Directory('${(await studyDirectory()).path}/listening');
  await d.create(recursive: true);
  return d;
}

/// 精听训练：导入会议报告、讲座的录音或视频，自动转写成带时间戳的句子，逐句听、听写、跟读。
class ListeningPage extends StatefulWidget {
  const ListeningPage({super.key});

  @override
  State<ListeningPage> createState() => _ListeningPageState();
}

class _ListeningPageState extends State<ListeningPage> {
  String status = '';
  bool busy = false;

  Future<void> _import(AppState app) async {
    final asr = app.speech.fileTranscriber();
    if (asr == null) {
      showMessage(context, '精听需要阿里云百炼（通义）的 API Key 来转写音频：请在 设置 › 服务 里填写');
      return;
    }
    final pick = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: mediaExtensions);
    final f = pick.firstOrNull;
    final path = f?.path;
    if (f == null || path == null) return;
    if (await File(path).length() > 1024 * 1024 * 1024) {
      if (mounted) showMessage(context, '文件超过 1 GB，请先截取需要的片段或只导出音频');
      return;
    }
    final id = const Uuid().v4().substring(0, 12);
    final ext = (f.extension ?? 'mp3').toLowerCase();
    setState(() {
      busy = true;
      status = '正在复制文件…';
    });
    try {
      final local = File('${(await listeningDir()).path}/$id.$ext');
      await File(path).copy(local.path);
      final sentences = await asr.transcribe(local, progress: (s) {
        if (mounted) setState(() => status = s);
      });
      if (sentences.isEmpty) throw SpeechException('没有识别出英文内容');
      app.docs.put('listen', id, {
        'title': f.name.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), ''),
        'ext': ext,
        'device': app.log.deviceId,
        'sentences': [for (final s in sentences) s.toJson()],
        'zh': <String>[],
        'created': DateTime.now().millisecondsSinceEpoch,
      });
      if (mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => ListeningPracticePage(id: id)));
    } on Exception catch (e) {
      if (mounted) showMessage(context, '$e');
    } finally {
      asr.close();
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
    final app = context.watch<AppState>();
    final items = app.docs.all('listen');
    final podcasts = app.docs.all('podcast');
    return Scaffold(
      appBar: AppBar(title: const Text('听力')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        const SectionTitle('论文播客'),
        if (podcasts.isEmpty)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('在精读页打开一篇论文，从右上角菜单选“论文播客”，就会生成两位主持人讲这篇论文的英文对谈。'),
          ),
        for (final (id, d, _) in podcasts)
          Card(
            child: ListTile(
              leading: const Icon(Icons.podcasts),
              title: Text(asStr(d['title'], '论文播客'), maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('${asList(d['lines']).length} 段对话 · 约 ${asInt(d['minutes'], 5)} 分钟'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PodcastPage(paperKey: id, title: asStr(d['title'])))),
            ),
          ),
        const SectionTitle('听写'),
        Card(
          child: ListTile(
            leading: const Icon(Icons.pin_outlined),
            title: const Text('数字听力'),
            subtitle: const Text('年份、百分比、温度、单位、科学计数法：报告里最容易听漏的数字'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NumbersDrillPage())),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.edit_note),
            title: const Text('句子听写'),
            subtitle: const Text('从句子本和论文播客里抽句子；精读页菜单里还能听写当前这篇论文'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SentenceDictationPage())),
          ),
        ),
        const SectionTitle('精听训练'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('导入会议报告、讲座、播客的录音或视频（mp3、m4a、mp4 等）。自动转写成一句一句，可以逐句听、慢速听、听写、跟读。'),
              const SizedBox(height: 8),
              FilledButton.icon(onPressed: busy ? null : () => _import(app), icon: const Icon(Icons.library_music), label: const Text('导入音频或视频')),
              if (busy) ...[const SizedBox(height: 8), const LinearProgressIndicator(), Text(status)],
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('转写用阿里云百炼的录音文件识别：文件先传到百炼的临时存储（48 小时后自动删除），不需要自己的 OSS。', style: TextStyle(fontSize: 12)),
              ),
            ]),
          ),
        ),
        for (final (id, d, _) in items)
          Card(
            child: ListTile(
              leading: const Icon(Icons.hearing),
              title: Text(asStr(d['title'])),
              subtitle: Text('${asList(d['sentences']).length} 句${d['device'] == app.log.deviceId ? '' : ' · 音频在另一台设备上（这里用合成朗读代替）'}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ListeningPracticePage(id: id))),
            ),
          ),
      ]),
    );
  }
}

/// 逐句精听：播放这一句（可慢速、循环），听写后批改，跟读后评分。
class ListeningPracticePage extends StatefulWidget {
  const ListeningPracticePage({super.key, required this.id});

  final String id;

  @override
  State<ListeningPracticePage> createState() => _ListeningPracticePageState();
}

class _ListeningPracticePageState extends State<ListeningPracticePage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final Map<String, dynamic> data = app.docs.get('listen', widget.id) ?? const {};
  late final List<TimedSentence> sentences = asList(data['sentences']).map((e) => TimedSentence.fromJson(asMap(e))).toList();
  late final List<String> zh = [...asList(data['zh']).map((e) => asStr(e))];
  AudioPlayer? _player;
  StreamSubscription<Duration>? _pos;
  File? file;
  int index = 0;
  bool showText = false;
  bool showZh = false;
  bool loop = false;
  double rate = 1.0;
  bool playing = false;
  final dictation = TextEditingController();
  (List<(String, bool)>, double)? graded;
  PronResult? pron;

  @override
  String get practiceKind => 'listen';

  TimedSentence get cur => sentences[index];

  @override
  void initState() {
    super.initState();
    _openFile();
  }

  /// 打开导入时保存的音频；不在这台设备上（或打不开）就用合成朗读代替。
  Future<void> _openFile() async {
    AudioPlayer? p;
    try {
      final f = File('${(await listeningDir()).path}/${widget.id}.${asStr(data['ext'], 'mp3')}');
      if (!f.existsSync()) return;
      p = AudioPlayer();
      await p.setReleaseMode(ReleaseMode.stop);
      await p.setSource(DeviceFileSource(f.path));
      if (!mounted) {
        await p.dispose();
        return;
      }
      _pos = p.onPositionChanged.listen(_onPosition);
      setState(() {
        _player = p;
        file = f;
      });
    } on Exception {
      await p?.dispose();
    }
  }

  void _onPosition(Duration d) {
    if (!playing || d.inMilliseconds < cur.end) return;
    _player?.pause();
    if (loop) {
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (mounted && loop && playing) _playSentence();
      });
    } else {
      setState(() => playing = false);
    }
  }

  Future<void> _playSentence() async {
    final p = _player;
    if (p == null) {
      // 音频不在这台设备上：用朗读代替
      setState(() => playing = true);
      await app.speak(cur.text, rate: rate);
      if (mounted) setState(() => playing = false);
      return;
    }
    await p.setPlaybackRate(rate);
    await p.seek(Duration(milliseconds: cur.start));
    await p.resume();
    if (mounted) setState(() => playing = true);
  }

  Future<void> _stop() async {
    await _player?.pause();
    await app.player.stop();
    if (mounted) setState(() => playing = false);
  }

  Future<void> _go(int i) async {
    await _stop();
    setState(() {
      index = i.clamp(0, sentences.length - 1);
      dictation.clear();
      graded = null;
      pron = null;
    });
  }

  Future<void> _translate() async {
    if (zh.length > index && zh[index].isNotEmpty) {
      setState(() => showZh = !showZh);
      return;
    }
    if (!app.llm.available) return;
    final start = index;
    final batch = [for (var i = start; i < sentences.length && i < start + 20; i++) sentences[i].text];
    final r = await guarded(context, () => app.llm.chatJson(Prompts.translateBatch(batch), maxTokens: 4000));
    final out = asList(r?['items']).map((e) => asStr(e)).toList();
    while (zh.length < start + out.length) {
      zh.add('');
    }
    for (var k = 0; k < out.length; k++) {
      zh[start + k] = out[k];
    }
    app.docs.put('listen', widget.id, {...data, 'zh': zh});
    if (mounted) setState(() => showZh = true);
  }

  Future<void> _delete() async {
    final ok = await confirmDialog(context, '删除“${asStr(data['title'])}”？', '转写文本会从所有设备上删除，这台设备上的音频文件也一并删除。');
    if (!ok || !mounted) return;
    await _stop();
    app.docs.delete('listen', widget.id);
    try {
      await file?.delete();
    } on FileSystemException {
      // 文件已经不在了
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _shadowed(Pcm pcm) async {
    final r = await app.assess(pcm, cur.text, source: 'listen');
    practiceItems++;
    if (mounted) setState(() => pron = r);
  }

  @override
  void dispose() {
    _pos?.cancel();
    _player?.dispose();
    dictation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (sentences.isEmpty) return Scaffold(appBar: AppBar(), body: const EmptyHint(icon: Icons.hearing, text: '没有内容'));
    return Scaffold(
      appBar: AppBar(title: Text(asStr(data['title'])), actions: [
        IconButton(tooltip: '删除这份材料', icon: const Icon(Icons.delete_outline), onPressed: _delete),
        IconButton(
          tooltip: '英中英连续朗读',
          icon: const Icon(Icons.headphones),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => PlaylistPage(
                  title: asStr(data['title']),
                  items: [for (var i = 0; i < sentences.length; i++) PlayItem(sentences[i].text, zh: i < zh.length ? zh[i] : '')],
                  start: index,
                  practiceKind: 'listen'))),
        ),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        if (file == null)
          const Card(child: ListTile(leading: Icon(Icons.info_outline), title: Text('原音频在导入它的那台设备上，这里用合成朗读代替'))),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text('第 ${index + 1} / ${sentences.length} 句', style: theme.textTheme.labelLarge),
                const Spacer(),
                Text('${(cur.start / 1000).toStringAsFixed(1)}s'),
              ]),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconButton(tooltip: '上一句', onPressed: index > 0 ? () => _go(index - 1) : null, icon: const Icon(Icons.skip_previous)),
                const SizedBox(width: 8),
                IconButton.filled(iconSize: 32, onPressed: playing ? _stop : _playSentence, icon: Icon(playing ? Icons.pause : Icons.play_arrow)),
                const SizedBox(width: 8),
                IconButton(
                    tooltip: '下一句', onPressed: index + 1 < sentences.length ? () => _go(index + 1) : null, icon: const Icon(Icons.skip_next)),
              ]),
              Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                FilterChip(label: const Text('循环'), selected: loop, onSelected: (v) => setState(() => loop = v)),
                DropdownButton<double>(
                  value: rate,
                  items: const [
                    DropdownMenuItem(value: 0.6, child: Text('0.6×')),
                    DropdownMenuItem(value: 0.75, child: Text('0.75×')),
                    DropdownMenuItem(value: 1.0, child: Text('1×')),
                  ],
                  onChanged: (v) => setState(() => rate = v ?? 1),
                ),
                TextButton(onPressed: () => setState(() => showText = !showText), child: Text(showText ? '隐藏原文' : '看原文')),
                TextButton(onPressed: _translate, child: Text(showZh ? '隐藏中文' : '看中文')),
              ]),
              if (showText) SelectableText(cur.text, style: theme.textTheme.titleMedium),
              if (showZh && index < zh.length && zh[index].isNotEmpty) Text(zh[index]),
            ]),
          ),
        ),
        const SectionTitle('听写'),
        TextField(
          controller: dictation,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '听到什么就写什么，写完点“批改”'),
        ),
        Row(children: [
          TextButton(
              onPressed: () {
                final g = gradeDictation(cur.text, dictation.text);
                app.docs.record('dictation', {'id': widget.id, 'i': index, 'score': (g.$2 * 100).round()});
                practiceItems++;
                setState(() {
                  graded = g;
                  showText = true;
                });
              },
              child: const Text('批改')),
          if (graded != null) Text('听对 ${(graded!.$2 * 100).round()}%'),
        ]),
        if (graded != null)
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
        const SectionTitle('跟读'),
        Center(child: RecordButton(onDone: _shadowed, maxSeconds: ((cur.end - cur.start) / 1000 * 2 + 5).round(), label: '跟着说这一句')),
        if (pron != null) PronView(pron!),
      ]),
    );
  }
}
