import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/storage.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/stats.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';

const defaultCapsulePrompt = 'Introduce yourself and your research in about one minute, as you would at the start of a postdoc interview.';

/// 时间胶囊里的一次录音。
class CapsuleEntry {
  CapsuleEntry(this.id, this.data);

  final String id;
  final Map<String, dynamic> data;

  int get ts => asInt(data['ts']);

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(ts);

  String get transcript => asStr(data['transcript']);

  double get wpm => asDouble(data['wpm']) ?? 0;

  double get fillerRate => asDouble(data['filler_rate']) ?? 0;

  double? get pron => data['pron'] == null ? null : asDouble(data['pron']);

  Map<String, dynamic> get scores => asMap(data['scores']);

  double? score(String k) => scores[k] == null ? null : asDouble(scores[k]);

  String get stats => '${wpm.round()} words/min, ${fillerRate.toStringAsFixed(1)} fillers per 100 words'
      '${pron == null ? '' : ', pronunciation ${pron!.round()}/100'}';
}

/// 全部录音，旧的在前。
List<CapsuleEntry> capsuleEntries(AppState app) =>
    [for (final (id, d, _) in app.docs.all('capsule')) CapsuleEntry(id, d)]..sort((a, b) => a.ts.compareTo(b.ts));

/// 该录这个月的了吗：从没录过，或者上次是 28 天以前。
bool capsuleDue(AppState app, {DateTime? now}) {
  final list = capsuleEntries(app);
  if (list.isEmpty) return true;
  return (now ?? DateTime.now()).difference(list.last.time).inDays >= 28;
}

/// 题目：第一次录之前可以改，之后固定，方便前后对比。
String capsulePrompt(AppState app) {
  final list = capsuleEntries(app);
  if (list.isNotEmpty) return asStr(list.first.data['prompt'], defaultCapsulePrompt);
  return asStr(app.docs.get('profile', 'capsule')?['prompt'], defaultCapsulePrompt);
}

Future<Directory> capsuleDir() async {
  final d = Directory('${(await studyDirectory()).path}/capsules');
  await d.create(recursive: true);
  return d;
}

/// 进步时间胶囊：每个月录一次同样的一分钟自我介绍，看语速、口头禅、发音和三项估分怎么变化，AI 对比第一次和最近一次。
class CapsulePage extends StatefulWidget {
  const CapsulePage({super.key});

  @override
  State<CapsulePage> createState() => _CapsulePageState();
}

class _CapsulePageState extends State<CapsulePage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  String status = '';
  bool comparing = false;
  AudioPlayer? _player;
  String? playingId;

  @override
  String get practiceKind => 'capsule';

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  Future<void> _record(Pcm pcm) async {
    if (pcm.seconds < 15) {
      showMessage(context, '太短了：这段要说一分钟左右');
      return;
    }
    final prompt = capsulePrompt(app);
    setState(() => status = '正在识别…');
    try {
      final text = await app.speech.transcribe(pcm, context: app.asrContext(prompt));
      if (text.trim().isEmpty) throw Exception('没有识别出内容，请再录一次');
      final m = SpeechMetrics.of(text, pcm.seconds);
      double? pron;
      if (mounted) setState(() => status = '正在评发音…');
      try {
        final r = await app.assess(pcm, text, source: 'capsule');
        if (r.provider == 'Azure' || r.provider == '讯飞') pron = r.overall ?? r.accuracy;
      } on Exception {
        // 没有发音评测服务或者录音太长时跳过
      }
      Map<String, dynamic> review = {};
      if (app.llm.available) {
        if (mounted) setState(() => status = '正在估分…');
        try {
          review = await app.llm.chatJson(
              Prompts.capsuleReview(prompt: prompt, transcript: text, seconds: pcm.seconds.round(), wpm: m.wpm, fillerRate: m.fillerRate),
              maxTokens: 2000);
        } on Exception {
          // 估分失败不影响保存
        }
      }
      final id = '${dayKey(DateTime.now())}-${DateTime.now().millisecondsSinceEpoch % 100000}';
      unawaited(_saveAudio(id, pcm));
      app.docs.put('capsule', id, {
        'ts': DateTime.now().millisecondsSinceEpoch,
        'prompt': prompt,
        'device': app.log.deviceId,
        'seconds': pcm.seconds.round(),
        'transcript': text,
        'wpm': double.parse(m.wpm.toStringAsFixed(1)),
        'filler_rate': double.parse(m.fillerRate.toStringAsFixed(2)),
        'pron': ?pron,
        'scores': {
          for (final k in const ['fluency', 'vocabulary', 'grammar'])
            if (review[k] is num) k: review[k],
        },
        'comment': asStr(review['comment']),
        'corrected': asStr(review['corrected']),
      });
      practiceItems++;
      if (mounted) showMessage(context, '已存进时间胶囊');
    } on Exception catch (e) {
      if (mounted) showMessage(context, '$e');
    } finally {
      if (mounted) setState(() => status = '');
    }
  }

  /// 录音只存在这台设备上（文字和分数会同步）。
  Future<void> _saveAudio(String id, Pcm pcm) async {
    try {
      await File('${(await capsuleDir()).path}/$id.wav').writeAsBytes(buildWav(pcm));
    } on Exception {
      // 存不了音频时只保留文字和分数
    }
  }

  Future<void> _compare(CapsuleEntry first, CapsuleEntry last) async {
    setState(() => comparing = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(Prompts.capsuleCompare(
            prompt: capsulePrompt(app), earlier: first.transcript, later: last.transcript, earlierStats: first.stats, laterStats: last.stats)));
    if (!mounted) return;
    setState(() => comparing = false);
    if (r != null) app.docs.put('capsule', last.id, {...last.data, 'compare': r, 'compare_with': first.id});
  }

  Future<void> _play(CapsuleEntry e) async {
    if (playingId == e.id) {
      await _player?.stop();
      setState(() => playingId = null);
      return;
    }
    final f = File('${(await capsuleDir()).path}/${e.id}.wav');
    if (!f.existsSync()) {
      if (mounted) showMessage(context, '这段录音在另一台设备上');
      return;
    }
    final p = _player ??= AudioPlayer();
    p.onPlayerComplete.first.then((_) {
      if (mounted) setState(() => playingId = null);
    });
    await p.play(DeviceFileSource(f.path));
    if (mounted) setState(() => playingId = e.id);
  }

  Future<void> _editPrompt() async {
    final ctrl = TextEditingController(text: capsulePrompt(app));
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('题目'),
        content: SizedBox(width: 480, child: TextField(controller: ctrl, maxLines: 4)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('确定')),
        ],
      ),
    );
    if (r != null && r.isNotEmpty) app.docs.put('profile', 'capsule', {'prompt': r});
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final list = capsuleEntries(app);
    final due = capsuleDue(app);
    final prompt = capsulePrompt(app);
    return Scaffold(
      appBar: AppBar(title: const Text('进步时间胶囊')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('每个月录一次同样的题目，说一分钟左右。几个月后放在一起听，就知道自己进步了多少。'),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: Text(prompt, style: theme.textTheme.titleMedium)),
                SpeakButton(prompt),
                if (list.isEmpty) IconButton(tooltip: '换个题目', icon: const Icon(Icons.edit_outlined), onPressed: _editPrompt),
              ]),
              if (list.isNotEmpty) Text('题目从第一次起固定，方便前后对比。', style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              Text(
                  list.isEmpty
                      ? '先录第一段，作为起点。'
                      : due
                          ? '距上次已经 ${DateTime.now().difference(list.last.time).inDays} 天，该录这个月的了。'
                          : '这个月已经录过了（${list.last.time.month} 月 ${list.last.time.day} 日），下个月再来。也可以现在再录一段。',
                  style: theme.textTheme.bodyLarge),
              const SizedBox(height: 12),
              Center(child: RecordButton(onDone: _record, maxSeconds: 70, label: status.isEmpty ? '点击开始录（一分钟左右）' : status)),
            ]),
          ),
        ),
        if (list.length >= 2) _compareCard(list.first, list.last, theme),
        if (list.isNotEmpty) const SectionTitle('历次录音'),
        for (final e in list.reversed) _entryCard(e, theme, list.first),
      ]),
    );
  }

  Widget _delta(String label, double? a, double? b, {bool lowerBetter = false, int digits = 0}) {
    if (a == null || b == null) return const SizedBox.shrink();
    final d = b - a;
    final good = lowerBetter ? d < 0 : d > 0;
    final arrow = d.abs() < 1e-9 ? '→' : (d > 0 ? '↑' : '↓');
    return Chip(
      visualDensity: VisualDensity.compact,
      avatar: Text(arrow, style: TextStyle(color: d.abs() < 1e-9 ? null : (good ? Colors.green.shade700 : Colors.red.shade700))),
      label: Text('$label ${a.toStringAsFixed(digits)} → ${b.toStringAsFixed(digits)}'),
    );
  }

  Widget _compareCard(CapsuleEntry first, CapsuleEntry last, ThemeData theme) {
    final c = asMap(last.data['compare']);
    final fresh = asStr(last.data['compare_with']) == first.id && c.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('第一次（${first.time.year}.${first.time.month}）和最近一次（${last.time.year}.${last.time.month}）', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            _delta('语速', first.wpm, last.wpm),
            _delta('口头禅/百词', first.fillerRate, last.fillerRate, lowerBetter: true, digits: 1),
            _delta('发音', first.pron, last.pron),
            _delta('流利', first.score('fluency'), last.score('fluency'), digits: 1),
            _delta('词汇', first.score('vocabulary'), last.score('vocabulary'), digits: 1),
            _delta('语法', first.score('grammar'), last.score('grammar'), digits: 1),
          ]),
          if (fresh) ...[
            const SizedBox(height: 8),
            for (final s in asList(c['better'])) Bullet(asStr(s), color: Colors.green),
            for (final s in asList(c['same'])) Bullet(asStr(s), color: Colors.orange),
            if (asStr(c['focus']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text('下个月重点：${asStr(c['focus'])}')),
          ] else if (app.llm.available)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: FilledButton.tonal(
                  onPressed: comparing ? null : () => _compare(first, last), child: Text(comparing ? '正在对比…' : 'AI 对比两次录音')),
            ),
        ]),
      ),
    );
  }

  Widget _entryCard(CapsuleEntry e, ThemeData theme, CapsuleEntry first) {
    final scores = [
      for (final (k, label) in const [('fluency', '流利'), ('vocabulary', '词汇'), ('grammar', '语法')])
        if (e.score(k) != null) '$label ${e.score(k)!.toStringAsFixed(1)}',
    ];
    return Card(
      child: ExpansionTile(
        leading: IconButton(
          tooltip: playingId == e.id ? '停止' : '播放',
          icon: Icon(playingId == e.id ? Icons.stop : Icons.play_arrow),
          onPressed: () => _play(e),
        ),
        title: Text('${e.time.year} 年 ${e.time.month} 月 ${e.time.day} 日${e.id == first.id ? '（起点）' : ''}'),
        subtitle: Text([
          '${e.wpm.round()} 词/分',
          '口头禅 ${e.fillerRate.toStringAsFixed(1)}/百词',
          if (e.pron != null) '发音 ${e.pron!.round()}',
          ...scores,
        ].join(' · ')),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (asStr(e.data['comment']).isNotEmpty) Text(asStr(e.data['comment'])),
          const SizedBox(height: 6),
          Text('识别文字', style: theme.textTheme.labelMedium),
          SelectableText(e.transcript),
          if (asStr(e.data['corrected']).isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('改正后', style: theme.textTheme.labelMedium),
            SelectableText(asStr(e.data['corrected'])),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              icon: const Icon(Icons.delete_outline),
              label: const Text('删除'),
              onPressed: () async {
                if (await confirmDialog(context, '删除这次录音？', '文字和分数会从所有设备上删除。')) {
                  app.docs.delete('capsule', e.id);
                  try {
                    await File('${(await capsuleDir()).path}/${e.id}.wav').delete();
                  } on FileSystemException {
                    // 音频不在这台设备上
                  }
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
