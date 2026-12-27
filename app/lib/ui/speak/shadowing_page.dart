import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/speech.dart';
import '../../services/wav.dart';
import '../common.dart';
import 'pron_page.dart' show loadContentJson;

/// 影子跟读的一句。
class ShadowLine {
  const ShadowLine(this.en, {this.zh = '', this.male = false});

  final String en;
  final String zh;
  final bool male;
}

/// 跟读时录多久：按词数估计（慢速时更长），至少 2.5 秒，最多 20 秒。
Duration shadowWindow(String text, double rate) {
  final words = RegExp(r"[A-Za-z][A-Za-z'-]*").allMatches(text).length;
  final secs = (words * 0.42 / rate.clamp(0.5, 1.2) + 1.2).clamp(2.5, 20.0);
  return Duration(milliseconds: (secs * 1000).round());
}

/// 影子跟读：一句一句听，听完马上跟着说，模仿语调和连读，每句给发音分。可以手动一句句来，
/// 也可以“自动跟读”：放一句 → 自动录 → 打分 → 下一句。材料：生活场景对话、学术句型例句、你的句子本。
class ShadowingPage extends StatefulWidget {
  const ShadowingPage({super.key, this.lines, this.title, this.speakFn});

  final List<ShadowLine>? lines;
  final String? title;

  /// 朗读（测试里替换掉）；不给就用应用的朗读服务。
  @visibleForTesting
  final Future<void> Function(String text, bool male, double rate)? speakFn;

  @override
  State<ShadowingPage> createState() => _ShadowingPageState();
}

class _ShadowingPageState extends State<ShadowingPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  String source = 'life';
  Map<String, dynamic>? life;
  Map<String, dynamic>? phrases;
  int scene = 0;
  int fn = 0;
  List<ShadowLine> lines = [];
  int i = 0;
  late double rate = app.settings.local('shadow_rate', 0.85);
  bool showText = true;
  bool auto = false;
  bool busy = false;
  final Map<int, PronResult> results = {};
  String status = '';

  @override
  String get practiceKind => 'shadow';

  @override
  void initState() {
    super.initState();
    if (widget.lines != null) {
      lines = widget.lines!;
      source = 'given';
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    auto = false;
    super.dispose();
  }

  Future<void> _load() async {
    final l = await loadContentJson('life_vocab');
    final p = await loadContentJson('phrases');
    if (!mounted) return;
    setState(() {
      life = l;
      phrases = p;
    });
    if (widget.lines == null) _rebuild();
  }

  void _rebuild() {
    final out = <ShadowLine>[];
    switch (source) {
      case 'life':
        final scenes = asList(life?['scenes']);
        if (scenes.isNotEmpty) {
          for (final d in asList(asMap(scenes[scene.clamp(0, scenes.length - 1)])['dialogue']).map(asMap)) {
            out.add(ShadowLine(asStr(d['en']), zh: asStr(d['zh']), male: asStr(d['who']) != 'You'));
          }
        }
      case 'phrases':
        final fns = asList(phrases?['functions']);
        if (fns.isNotEmpty) {
          for (final p in asList(asMap(fns[fn.clamp(0, fns.length - 1)])['patterns']).map(asMap)) {
            out.add(ShadowLine(asStr(p['ex']), zh: asStr(p['zh'])));
          }
        }
      case 'notebook':
        for (final c in app.study.allCards(limit: 40)) {
          if (['sentence', 'phrase', 'correction'].contains(c.kind) && c.back.split(' ').length >= 4) {
            out.add(ShadowLine(c.back, zh: c.front));
          }
        }
    }
    setState(() {
      lines = out;
      i = 0;
      results.clear();
      status = '';
    });
  }

  ShadowLine? get line => i < lines.length ? lines[i] : null;

  Future<void> _play() async {
    final l = line;
    if (l == null) return;
    final f = widget.speakFn;
    if (f != null) return f(l.en, l.male, rate);
    await app.speak(l.en, male: l.male, rate: rate);
  }

  Future<void> _assess(Pcm pcm, int index) async {
    final l = lines[index];
    setState(() => status = '正在打分…');
    try {
      final r = await app.assess(pcm, l.en, source: 'shadow');
      if (!mounted) return;
      setState(() {
        results[index] = r;
        status = '';
      });
      practiceItems++;
    } on Exception catch (e) {
      if (mounted) setState(() => status = '$e');
    }
  }

  /// 自动跟读：放一句 → 马上录（按句子长短定时长）→ 打分 → 下一句，直到最后一句或点停止。
  Future<void> _auto() async {
    if (auto) {
      setState(() => auto = false);
      if (app.recorder.recording) await app.recorder.cancel();
      return;
    }
    if (!await app.recorder.ensurePermission()) {
      if (mounted) showMessage(context, '没有麦克风权限');
      return;
    }
    setState(() => auto = true);
    while (auto && mounted && i < lines.length) {
      final index = i;
      setState(() => status = '听…');
      try {
        await _play();
      } on Exception catch (e) {
        if (mounted) showMessage(context, '朗读失败，自动跟读停下了：$e');
        break;
      }
      if (!auto || !mounted) break;
      setState(() => status = '跟着说…');
      await app.recorder.start();
      await Future<void>.delayed(shadowWindow(lines[index].en, rate));
      final pcm = await app.recorder.stop();
      if (!auto || !mounted) break;
      if (pcm != null && pcm.seconds > 0.5) await _assess(pcm, index);
      if (!auto || !mounted) break;
      if (i < lines.length - 1) {
        setState(() => i++);
      } else {
        break;
      }
    }
    if (mounted) {
      setState(() {
        auto = false;
        status = '';
      });
    }
  }

  double? get average {
    final xs = results.values.map((r) => r.overall ?? r.accuracy).whereType<double>().toList();
    return xs.isEmpty ? null : xs.reduce((a, b) => a + b) / xs.length;
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final theme = Theme.of(context);
    final l = line;
    final scenes = asList(life?['scenes']).map(asMap).toList();
    final fns = asList(phrases?['functions']).map(asMap).toList();
    final quiet = app.settings.quietMode;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title ?? '影子跟读')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        if (widget.lines == null) ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in const {'life': '生活对话', 'phrases': '学术句型', 'notebook': '我的句子本'}.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: source == e.key,
                onSelected: auto
                    ? null
                    : (_) {
                        source = e.key;
                        _rebuild();
                      },
              ),
          ]),
          if (source == 'life' && scenes.isNotEmpty)
            DropdownButton<int>(
              isExpanded: true,
              value: scene.clamp(0, scenes.length - 1),
              items: [for (final (k, s) in scenes.indexed) DropdownMenuItem(value: k, child: Text('${asStr(s['title'])} · ${asStr(s['en'])}'))],
              onChanged: auto
                  ? null
                  : (v) {
                      scene = v ?? 0;
                      _rebuild();
                    },
            ),
          if (source == 'phrases' && fns.isNotEmpty)
            DropdownButton<int>(
              isExpanded: true,
              value: fn.clamp(0, fns.length - 1),
              items: [for (final (k, f) in fns.indexed) DropdownMenuItem(value: k, child: Text('${asStr(f['title'])} · ${asStr(f['en'])}'))],
              onChanged: auto
                  ? null
                  : (v) {
                      fn = v ?? 0;
                      _rebuild();
                    },
            ),
        ],
        Text('先听一句，马上跟着说：模仿重音、语调和连读，不求每个词都清楚。熟了以后把文字藏起来跟。', style: theme.textTheme.bodySmall),
        Row(children: [
          const Text('语速'),
          Expanded(
            child: Slider(
              value: rate,
              min: 0.6,
              max: 1.0,
              divisions: 4,
              label: rate.toStringAsFixed(2),
              onChanged: (v) => setState(() => rate = v),
              onChangeEnd: (v) => app.settings.setLocal('shadow_rate', v),
            ),
          ),
          FilterChip(label: const Text('显示文字'), selected: showText, onSelected: (v) => setState(() => showText = v)),
        ]),
        if (lines.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('这里还没有句子。')))
        else if (l != null) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('第 ${i + 1} / ${lines.length} 句', style: theme.textTheme.labelMedium),
                const SizedBox(height: 6),
                if (showText) ...[
                  Text(l.en, style: theme.textTheme.titleMedium),
                  if (l.zh.isNotEmpty) Text(l.zh, style: theme.textTheme.bodySmall),
                ] else
                  Text('（文字已隐藏，只听）', style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline)),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  FilledButton.tonalIcon(
                      onPressed: auto ? null : () => guarded(context, _play), icon: const Icon(Icons.volume_up), label: const Text('听')),
                  if (!quiet && !auto) RecordButton(onDone: (pcm) => _assess(pcm, i), big: false, label: '跟读', maxSeconds: 25),
                  if (!quiet)
                    OutlinedButton.icon(
                      onPressed: _auto,
                      icon: Icon(auto ? Icons.stop : Icons.repeat),
                      label: Text(auto ? '停止自动跟读' : '自动跟读'),
                    ),
                ]),
                if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(status)),
                if (results[i] != null) ...[const SizedBox(height: 8), PronView(results[i]!)],
              ]),
            ),
          ),
          Row(children: [
            IconButton(
                tooltip: '上一句', onPressed: auto || i == 0 ? null : () => setState(() => i--), icon: const Icon(Icons.chevron_left)),
            Expanded(
              child: Text(
                average == null ? '' : '平均 ${average!.round()} 分 · 已跟 ${results.length} 句',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ),
            IconButton(
              tooltip: '下一句',
              onPressed: auto || i >= lines.length - 1 ? null : () {
                setState(() => i++);
                speakNext(lines[i].en, male: lines[i].male, rate: rate, play: widget.speakFn == null ? null : _play);
              },
              icon: const Icon(Icons.chevron_right),
            ),
          ]),
        ],
      ]),
    );
  }
}
