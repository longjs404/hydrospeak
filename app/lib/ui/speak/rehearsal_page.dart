import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import '../../services/storage.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../app_state.dart';
import '../../core/content.dart';
import '../../core/stats.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../../services/wav.dart';
import '../common.dart';
import 'feedback_view.dart';
import 'roleplay_page.dart';

/// 一份幻灯片（存在同步文档 deck 里）。
class Deck {
  Deck(this.id, this.data);

  final String id;
  final Map<String, dynamic> data;

  String get title => asStr(data['title'], '汇报');

  int get minutes => asInt(data['minutes'], 12);

  List<Map<String, dynamic>> get pages => asList(data['pages']).map(asMap).toList();

  bool get hasImages => data['images'] == true;

  int get plannedSeconds => pages.fold(0, (a, p) => a + asInt(p['seconds']));

  static Deck? load(AppState app, String id) {
    final d = app.docs.get('deck', id);
    return d == null ? null : Deck(id, d);
  }

  void save(AppState app) => app.docs.put('deck', id, data);
}

/// 幻灯片缩略图：先找本机缓存，没有再从 Hub 取。
class SlideImage extends StatefulWidget {
  const SlideImage({super.key, required this.deck, required this.n, this.height});

  final Deck deck;
  final int n;
  final double? height;

  @override
  State<SlideImage> createState() => _SlideImageState();
}

class _SlideImageState extends State<SlideImage> {
  Future<File?>? _file;

  static Future<File?> fetch(AppState app, Deck deck, int n) async {
    if (!deck.hasImages) return null;
    final dir = Directory('${(await studyDirectory()).path}/decks/${deck.id}');
    final f = File('${dir.path}/p$n.jpg');
    if (f.existsSync() && f.lengthSync() > 100) return f;
    final hub = app.hub();
    if (hub == null) return null;
    final bytes = await hub.deckImage(deck.id, n);
    await dir.create(recursive: true);
    await f.writeAsBytes(bytes, flush: true);
    return f;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _file ??= fetch(appOf(context, listen: false), widget.deck, widget.n).catchError((_) => null);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<File?>(
        future: _file,
        builder: (ctx, snap) {
          final f = snap.data;
          final placeholder = Container(
            height: widget.height ?? 120,
            alignment: Alignment.center,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Text(snap.connectionState == ConnectionState.waiting ? '…' : '第 ${widget.n} 页'),
          );
          if (f == null) return placeholder;
          return Image.file(f, height: widget.height, fit: BoxFit.contain, errorBuilder: (_, _, _) => placeholder);
        },
      );
}

/// 汇报排练：导入幻灯片，逐页讲、完整彩排、模拟提问。
class RehearsalPage extends StatefulWidget {
  const RehearsalPage({super.key});

  @override
  State<RehearsalPage> createState() => _RehearsalPageState();
}

class _RehearsalPageState extends State<RehearsalPage> {
  bool busy = false;

  Future<void> _importPdf(AppState app) async {
    final hub = app.hub();
    if (hub == null) {
      showMessage(context, '导入 PDF 需要连上 Hub（由 Hub 抽文字、生成缩略图）；也可以用“粘贴讲稿”');
      return;
    }
    final pick = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final file = pick.firstOrNull;
    if (file == null) return;
    final Uint8List bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() => busy = true);
    final title = file.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    final meta = await guarded(context, () => hub.uploadDeck(bytes, title));
    if (mounted) setState(() => busy = false);
    if (meta == null || !mounted) return;
    final deck = Deck(asStr(meta['id']), {
      'title': asStr(meta['title'], title),
      'minutes': 12,
      'images': true,
      'pages': [for (final p in asList(meta['pages']).map(asMap)) {'n': p['n'], 'text': p['text'], 'script': '', 'seconds': 0}],
      'created': DateTime.now().millisecondsSinceEpoch,
    })
      ..save(app);
    if (mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => DeckPage(deckId: deck.id)));
  }

  Future<void> _paste(AppState app) async {
    final title = TextEditingController();
    final body = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴讲稿'),
        content: SizedBox(
          width: 560,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: title, decoration: const InputDecoration(labelText: '标题')),
            const SizedBox(height: 8),
            TextField(
              controller: body,
              minLines: 8,
              maxLines: 14,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '每页之间空一行：可以是幻灯片上的文字，也可以是你准备说的话'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('创建')),
        ],
      ),
    );
    if (ok != true) return;
    final parts = body.text.split(RegExp(r'\n\s*\n')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return;
    final deck = Deck('t${const Uuid().v4().replaceAll('-', '').substring(0, 11)}', {
      'title': title.text.trim().isEmpty ? '我的汇报' : title.text.trim(),
      'minutes': 12,
      'images': false,
      'pages': [for (var i = 0; i < parts.length; i++) {'n': i + 1, 'text': parts[i], 'script': '', 'seconds': 0}],
      'created': DateTime.now().millisecondsSinceEpoch,
    })
      ..save(app);
    if (mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => DeckPage(deckId: deck.id)));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final decks = app.docs.all('deck');
    return Scaffold(
      appBar: AppBar(title: const Text('汇报排练')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('把组会、学术会议或面试报告的幻灯片导进来：AI 帮你写讲稿，逐页练、完整彩排（计时、语速、口头禅），最后模拟听众提问。'),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                    onPressed: busy ? null : () => _importPdf(app),
                    icon: const Icon(Icons.upload_file),
                    label: Text(busy ? '正在处理…' : '导入 PDF')),
                OutlinedButton.icon(onPressed: busy ? null : () => _paste(app), icon: const Icon(Icons.notes), label: const Text('粘贴讲稿')),
              ]),
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('PowerPoint 先“导出为 PDF”。PDF 交给 Hub 处理，三台设备都能看到这份幻灯片。', style: TextStyle(fontSize: 12)),
              ),
            ]),
          ),
        ),
        if (busy) const LinearProgressIndicator(),
        for (final (id, d, _) in decks)
          Card(
            child: ListTile(
              leading: const Icon(Icons.slideshow),
              title: Text(asStr(d['title'])),
              subtitle: Text('${asList(d['pages']).length} 页 · 目标 ${asInt(d['minutes'], 12)} 分钟'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DeckPage(deckId: id))),
            ),
          ),
      ]),
    );
  }
}

/// 一份幻灯片：讲稿、逐页练习、完整彩排、模拟提问。
class DeckPage extends StatefulWidget {
  const DeckPage({super.key, required this.deckId});

  final String deckId;

  @override
  State<DeckPage> createState() => _DeckPageState();
}

class _DeckPageState extends State<DeckPage> {
  bool writing = false;

  Future<void> _writeScripts(AppState app, Deck deck) async {
    setState(() => writing = true);
    final r = await guarded(
        context,
        () => app.llm.chatJson(
            Prompts.slideScripts(title: deck.title, slides: [for (final p in deck.pages) asStr(p['text'])], minutes: deck.minutes),
            maxTokens: 6000));
    if (!mounted) return;
    setState(() => writing = false);
    final out = asList(r?['slides']).map(asMap).toList();
    if (out.isEmpty) return;
    final pages = deck.pages;
    for (var i = 0; i < pages.length && i < out.length; i++) {
      pages[i] = {...pages[i], 'script': asStr(out[i]['script']), 'seconds': asInt(out[i]['seconds']), 'terms': out[i]['terms']};
    }
    Deck(deck.id, {...deck.data, 'pages': pages}).save(app);
    if (mounted) showMessage(context, '讲稿写好了：点每一页可以修改');
  }

  Future<void> _setMinutes(AppState app, Deck deck) async {
    final c = TextEditingController(text: '${deck.minutes}');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('目标时长（分钟）'),
        content: TextField(controller: c, keyboardType: TextInputType.number),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(c.text)), child: const Text('确定'))],
      ),
    );
    if (v != null && v > 0) Deck(deck.id, {...deck.data, 'minutes': v}).save(app);
  }

  void _qa(AppState app, Deck deck) {
    final content = [for (final p in deck.pages) asStr(p['script']).isNotEmpty ? asStr(p['script']) : asStr(p['text'])].join('\n---\n');
    final excerpt = content.length > 6000 ? content.substring(0, 6000) : content;
    final sc = Scenario({
      'id': 'deck_qa',
      'group': 'talk',
      'title': '听众提问：${deck.title}',
      'desc': '你刚讲完“${deck.title}”，听众和评委轮流提问',
      'role': 'A sharp but fair audience member (or hiring-committee member) right after the learner gave a research talk titled '
          '"${deck.title}". Ask ONE question at a time about the talk below (clarification, data, methods, limitations, implications, '
          'future work). Follow up when an answer is vague. Talk content:\n$excerpt',
      'user_role': 'The speaker who just gave the talk.',
      'goal': 'Practise answering audience questions clearly and confidently.',
      'opening': 'Thank you for the interesting talk. I have a question about your methods.',
      'voice': 'male',
      'tips': <Map<String, dynamic>>[],
    });
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoleplayPage(scenario: sc)));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final deck = Deck.load(app, widget.deckId);
    if (deck == null) return Scaffold(appBar: AppBar(), body: const EmptyHint(icon: Icons.slideshow, text: '这份幻灯片已删除'));
    final theme = Theme.of(context);
    final runs = app.docs.records('rehearsal').where((r) => r['deck'] == deck.id).toList();
    return Scaffold(
      appBar: AppBar(title: Text(deck.title), actions: [
        IconButton(
          tooltip: '删除',
          icon: const Icon(Icons.delete_outline),
          onPressed: () {
            app.docs.delete('deck', deck.id);
            Navigator.pop(context);
          },
        ),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text('${deck.pages.length} 页 · 目标 ${deck.minutes} 分钟'
                      '${deck.plannedSeconds > 0 ? ' · 讲稿约 ${(deck.plannedSeconds / 60).toStringAsFixed(1)} 分钟' : ''}'),
                ),
                TextButton(onPressed: () => _setMinutes(app, deck), child: const Text('改时长')),
              ]),
              if (runs.isNotEmpty)
                Text('最近一次彩排：${(asInt(runs.first['total']) / 60).toStringAsFixed(1)} 分钟，${asInt(runs.first['wpm'])} 词/分',
                    style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (app.llm.available)
                  FilledButton.tonalIcon(
                      onPressed: writing ? null : () => _writeScripts(app, deck),
                      icon: const Icon(Icons.auto_awesome, size: 18),
                      label: Text(writing ? '正在写讲稿…' : 'AI 写讲稿')),
                FilledButton.icon(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FullRunPage(deckId: deck.id))),
                    icon: const Icon(Icons.timer),
                    label: const Text('完整彩排')),
                OutlinedButton.icon(onPressed: app.llm.available ? () => _qa(app, deck) : null, icon: const Icon(Icons.question_answer), label: const Text('模拟提问')),
              ]),
            ]),
          ),
        ),
        for (final p in deck.pages)
          Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SlidePracticePage(deckId: deck.id, n: asInt(p['n'])))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (deck.hasImages) SizedBox(width: 150, child: SlideImage(deck: deck, n: asInt(p['n']), height: 90)),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('第 ${p['n']} 页${asInt(p['seconds']) > 0 ? ' · 约 ${p['seconds']} 秒' : ''}', style: theme.textTheme.labelMedium),
                      Text(asStr(p['script']).isNotEmpty ? asStr(p['script']) : asStr(p['text']), maxLines: 3, overflow: TextOverflow.ellipsis),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// 逐页练习：看图（可隐藏讲稿）讲这一页，录音后看计时、语速和建议。
class SlidePracticePage extends StatefulWidget {
  const SlidePracticePage({super.key, required this.deckId, required this.n});

  final String deckId;
  final int n;

  @override
  State<SlidePracticePage> createState() => _SlidePracticePageState();
}

class _SlidePracticePageState extends State<SlidePracticePage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late int n = widget.n;
  bool showScript = true;
  String transcript = '';
  SpeechMetrics? metrics;
  Map<String, dynamic>? feedback;
  late final TextEditingController script = TextEditingController();

  @override
  String get practiceKind => 'rehearsal';

  Deck get deck => Deck.load(app, widget.deckId)!;

  Map<String, dynamic> get page => deck.pages.firstWhere((p) => asInt(p['n']) == n, orElse: () => const {});

  @override
  void initState() {
    super.initState();
    script.text = asStr(page['script']);
  }

  void _go(int to) => setState(() {
        n = to;
        script.text = asStr(page['script']);
        transcript = '';
        metrics = null;
        feedback = null;
      });

  void _saveScript() {
    final d = deck;
    final pages = d.pages.map((p) => asInt(p['n']) == n ? {...p, 'script': script.text.trim()} : p).toList();
    Deck(d.id, {...d.data, 'pages': pages}).save(app);
  }

  Future<void> _recorded(Pcm pcm) async {
    final (t, m) = await transcribeSpeech(app, pcm, context: '${page['text']}\n${script.text}');
    final target = asInt(page['seconds']) > 0 ? asInt(page['seconds']) : (deck.minutes * 60 / deck.pages.length).round();
    setState(() {
      transcript = t;
      metrics = m;
      feedback = null;
    });
    app.docs.record('speech', {'src': 'rehearsal', ...m.toJson()});
    if (!app.llm.available || t.trim().isEmpty) return;
    final f = await guarded(
        context,
        () => app.llm.chatJson(
            Prompts.slideFeedback(slide: asStr(page['text']), script: script.text, spoken: t, seconds: pcm.seconds.round(), target: target),
            maxTokens: 2000));
    if (mounted && f != null) setState(() => feedback = f);
  }

  @override
  void dispose() {
    script.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = deck;
    final total = d.pages.length;
    final target = asInt(page['seconds']) > 0 ? asInt(page['seconds']) : (d.minutes * 60 / total).round();
    return Scaffold(
      appBar: AppBar(title: Text('第 $n / $total 页'), actions: [
        IconButton(onPressed: n > 1 ? () => _go(n - 1) : null, icon: const Icon(Icons.chevron_left)),
        IconButton(onPressed: n < total ? () => _go(n + 1) : null, icon: const Icon(Icons.chevron_right)),
      ]),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        if (d.hasImages)
          InteractiveViewer(child: SlideImage(key: ValueKey('img$n'), deck: d, n: n, height: 280))
        else
          Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(asStr(page['text'])))),
        Row(children: [
          Text('建议 $target 秒'),
          const Spacer(),
          TextButton(onPressed: () => setState(() => showScript = !showScript), child: Text(showScript ? '隐藏讲稿' : '显示讲稿')),
          SpeakButton(script.text),
        ]),
        if (showScript)
          TextField(
            controller: script,
            minLines: 3,
            maxLines: 10,
            decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '这一页要说的话（可以自己写，也可以在上一页用 AI 写讲稿）'),
            onEditingComplete: _saveScript,
            onTapOutside: (_) => _saveScript(),
          ),
        const SizedBox(height: 12),
        Center(child: RecordButton(onDone: _recorded, maxSeconds: target * 2 + 30, label: '讲这一页')),
        if (metrics != null) ...[
          Text('用时 ${metrics!.seconds.round()} 秒（建议 $target 秒）', textAlign: TextAlign.center),
          SpeakFeedbackView(transcript: transcript, metrics: metrics!, feedback: feedback, betterKey: 'better', betterLabel: '可以这样讲', source: {'from': 'rehearsal', 'deck': d.id, 'page': n}),
        ],
      ]),
    );
  }
}

/// 完整彩排：一直录音，讲完一页点“下一页”；结束后逐页计时、识别、统计语速和口头禅。
class FullRunPage extends StatefulWidget {
  const FullRunPage({super.key, required this.deckId});

  final String deckId;

  @override
  State<FullRunPage> createState() => _FullRunPageState();
}

class _FullRunPageState extends State<FullRunPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late final Deck deck = Deck.load(app, widget.deckId)!;
  int index = 0;
  bool running = false;
  bool processing = false;
  final List<double> marks = [];
  DateTime? startedAt;
  Timer? tick;
  List<(int, double, SpeechMetrics)> result = [];
  String error = '';

  @override
  String get practiceKind => 'rehearsal';

  double get elapsed => startedAt == null ? 0 : DateTime.now().difference(startedAt!).inMilliseconds / 1000;

  Future<void> _start() async {
    await app.player.stop();
    if (!mounted) return;
    final ok = await guarded(context, () async {
      await app.recorder.start();
      return true;
    });
    if (ok != true) return;
    setState(() {
      running = true;
      index = 0;
      marks.clear();
      result = [];
      startedAt = DateTime.now();
    });
    tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  void _next() {
    if (index + 1 >= deck.pages.length) {
      _finish();
      return;
    }
    setState(() {
      marks.add(elapsed);
      index++;
    });
  }

  Future<void> _finish() async {
    tick?.cancel();
    final end = elapsed;
    final pcm = await app.recorder.stop();
    setState(() {
      running = false;
      processing = true;
    });
    if (pcm == null) {
      setState(() => processing = false);
      return;
    }
    final bounds = [0.0, ...marks, end];
    final out = <(int, double, SpeechMetrics)>[];
    try {
      for (var i = 0; i + 1 < bounds.length; i++) {
        final a = (bounds[i] * pcm.sampleRate).round().clamp(0, pcm.samples.length);
        final b = (bounds[i + 1] * pcm.sampleRate).round().clamp(a, pcm.samples.length);
        final seg = Pcm(pcm.samples.sublist(a, b), pcm.sampleRate);
        final secs = bounds[i + 1] - bounds[i];
        final text = seg.seconds < 1 ? '' : await app.speech.transcribe(seg, context: app.asrContext(asStr(deck.pages[i]['text'])));
        out.add((asInt(deck.pages[i]['n']), secs, SpeechMetrics.of(text, secs)));
        if (mounted) setState(() => result = List.of(out));
      }
    } on Exception catch (e) {
      error = '$e';
    }
    final words = out.fold<int>(0, (a, r) => a + r.$3.words);
    final fillers = <String, int>{};
    for (final r in out) {
      r.$3.fillers.forEach((k, v) => fillers[k] = (fillers[k] ?? 0) + v);
    }
    final all = SpeechMetrics(words, end, fillers);
    app.docs.record('rehearsal', {
      'deck': deck.id,
      'total': end.round(),
      'wpm': all.wpm.round(),
      'fillers': all.fillerCount,
      'pages': [for (final r in out) {'n': r.$1, 's': r.$2.round(), 'wpm': r.$3.wpm.round()}],
    });
    app.docs.record('speech', {'src': 'rehearsal_full', ...all.toJson()});
    if (mounted) setState(() => processing = false);
  }

  @override
  void dispose() {
    tick?.cancel();
    if (running) unawaited(app.recorder.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = deck.pages.length;
    final targetSec = deck.minutes * 60;
    final page = deck.pages[index.clamp(0, total - 1)];
    final pageStart = marks.isEmpty ? 0.0 : marks.last;
    if (!running && (result.isNotEmpty || processing)) {
      final sum = result.fold<double>(0, (a, r) => a + r.$2);
      final words = result.fold<int>(0, (a, r) => a + r.$3.words);
      final fillerCount = result.fold<int>(0, (a, r) => a + r.$3.fillerCount);
      return Scaffold(
        appBar: AppBar(title: const Text('彩排结果')),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          if (processing) const LinearProgressIndicator(),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('总时长 ${(sum / 60).toStringAsFixed(1)} 分钟（目标 ${deck.minutes} 分钟）', style: theme.textTheme.titleMedium),
                Text(sum > targetSec * 1.1
                    ? '超时 ${((sum - targetSec) / 60).toStringAsFixed(1)} 分钟：删掉次要内容，比加快语速更有效。'
                    : sum < targetSec * 0.8
                        ? '比目标短不少：可以多解释一下图里的关键结果。'
                        : '时长合适。'),
                if (sum > 0) Text('平均语速 ${(words / sum * 60).round()} 词/分 · 口头禅 $fillerCount 次'),
                if (error.isNotEmpty) Text(error, style: TextStyle(color: theme.colorScheme.error)),
              ]),
            ),
          ),
          DataTable(
            columnSpacing: 18,
            columns: const [
              DataColumn(label: Text('页')),
              DataColumn(label: Text('用时'), numeric: true),
              DataColumn(label: Text('计划'), numeric: true),
              DataColumn(label: Text('语速'), numeric: true),
              DataColumn(label: Text('口头禅'), numeric: true),
            ],
            rows: [
              for (final (n, s, m) in result)
                DataRow(cells: [
                  DataCell(Text('$n')),
                  DataCell(Text('${s.round()}s')),
                  DataCell(Text('${asInt(deck.pages.firstWhere((p) => asInt(p['n']) == n)['seconds'])}s')),
                  DataCell(Text('${m.wpm.round()}')),
                  DataCell(Text('${m.fillerCount}')),
                ]),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => setState(() => result = []), child: const Text('再来一遍')),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(running ? '第 ${index + 1} / $total 页' : '完整彩排')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Expanded(
            child: deck.hasImages
                ? SlideImage(key: ValueKey('run$index'), deck: deck, n: asInt(page['n']))
                : Card(child: Padding(padding: const EdgeInsets.all(16), child: SingleChildScrollView(child: Text(asStr(page['text']))))),
          ),
          const SizedBox(height: 12),
          if (running)
            Text('本页 ${(elapsed - pageStart).round()} 秒 · 总计 ${(elapsed / 60).floor()}:${(elapsed % 60).round().toString().padLeft(2, '0')}'
                ' / ${deck.minutes}:00',
                style: theme.textTheme.titleMedium?.copyWith(color: elapsed > targetSec ? theme.colorScheme.error : null)),
          const SizedBox(height: 8),
          if (!running)
            FilledButton.icon(onPressed: _start, icon: const Icon(Icons.mic), label: const Text('开始彩排（会一直录音）'))
          else
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              FilledButton.icon(
                  onPressed: _next,
                  icon: Icon(index + 1 >= total ? Icons.stop : Icons.skip_next),
                  label: Text(index + 1 >= total ? '讲完了' : '下一页')),
              const SizedBox(width: 12),
              OutlinedButton(onPressed: _finish, child: const Text('结束')),
            ]),
        ]),
      ),
    );
  }
}
