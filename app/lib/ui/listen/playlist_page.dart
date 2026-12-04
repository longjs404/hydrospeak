import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../../services/prompts.dart';
import '../common.dart';

/// 播放列表里的一句：英文、中文（可以先空着，播放前再翻译）。
class PlayItem {
  PlayItem(this.en, {this.zh = '', this.title = '', this.male = false});

  final String en;
  String zh;
  final String title;
  final bool male;
}

/// 英中英朗读：每句先读英文，再读中文，最后再读一遍英文；也可以只读英文。
/// 用于词汇本、句子本、论文全文、面试答案、论文播客的逐句精听。
class PlaylistPage extends StatefulWidget {
  const PlaylistPage({super.key, required this.title, required this.items, this.start = 0, this.practiceKind = 'playlist'});

  final String title;
  final List<PlayItem> items;
  final int start;
  final String practiceKind;

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  late int index = widget.start.clamp(0, widget.items.isEmpty ? 0 : widget.items.length - 1);
  late String mode = app.settings.local('ece_mode', 'ece');
  late int repeat = app.settings.local('ece_repeat', 1);
  late double gap = app.settings.local('ece_gap', 0.8);
  bool playing = false;
  int _run = 0;
  String phase = '';
  String error = '';
  final scroll = ScrollController();

  @override
  String get practiceKind => widget.practiceKind;

  List<PlayItem> get items => widget.items;

  @override
  void dispose() {
    _run++;
    unawaited(app.player.stop());
    scroll.dispose();
    super.dispose();
  }

  /// 补上缺的中文（一次翻译接下来的十句）。
  Future<void> _ensureZh(int from) async {
    final need = [for (var i = from; i < items.length && i < from + 10; i++) if (items[i].zh.isEmpty) i];
    if (need.isEmpty || !app.llm.available) return;
    final r = await app.llm.chatJson(Prompts.translateBatch([for (final i in need) items[i].en]), maxTokens: 3000);
    final zh = asList(r['items']).map((e) => asStr(e)).toList();
    for (var k = 0; k < need.length && k < zh.length; k++) {
      items[need[k]].zh = zh[k];
    }
  }

  Future<void> _say(String text, String lang, bool male, int run) async {
    if (text.trim().isEmpty || run != _run) return;
    await app.speak(text, lang: lang, male: male);
    if (run != _run) return;
    await Future<void>.delayed(Duration(milliseconds: (gap * 1000).round()));
  }

  Future<void> _play() async {
    final run = ++_run;
    setState(() {
      playing = true;
      error = '';
    });
    try {
      while (run == _run && index < items.length) {
        final it = items[index];
        if (mode == 'ece' && it.zh.isEmpty) {
          setState(() => phase = '翻译中…');
          await _ensureZh(index);
        }
        // 预先合成下一句，减少停顿
        if (index + 1 < items.length) {
          final n = items[index + 1];
          unawaited(app.speech.ttsFile(n.en, male: n.male).then((_) {}, onError: (_) {}));
        }
        for (var r = 0; r < repeat && run == _run; r++) {
          setState(() => phase = 'EN');
          await _say(it.en, 'en', it.male, run);
          if (mode == 'ece' && it.zh.isNotEmpty) {
            setState(() => phase = '中');
            await _say(it.zh, 'zh', it.male, run);
            setState(() => phase = 'EN');
            await _say(it.en, 'en', it.male, run);
          }
        }
        if (run != _run) break;
        if (index + 1 >= items.length) break;
        setState(() => index++);
        _scrollToCurrent();
      }
    } on Exception catch (e) {
      error = '$e';
    } finally {
      if (mounted && run == _run) {
        setState(() {
          playing = false;
          phase = '';
        });
      }
    }
  }

  void _scrollToCurrent() {
    if (!scroll.hasClients) return;
    final target = (index * 72.0 - 120).clamp(0.0, scroll.position.maxScrollExtent);
    scroll.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  Future<void> _stop() async {
    _run++;
    await app.player.stop();
    if (mounted) {
      setState(() {
        playing = false;
        phase = '';
      });
    }
  }

  void _jump(int i) {
    final was = playing;
    unawaited(_stop().then((_) {
      setState(() => index = i.clamp(0, items.length - 1));
      if (was) _play();
    }));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (items.isEmpty) {
      return Scaffold(appBar: AppBar(title: Text(widget.title)), body: const EmptyHint(icon: Icons.queue_music, text: '没有可以朗读的内容'));
    }
    final cur = items[index];
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(children: [
        Card(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text('${index + 1} / ${items.length}', style: theme.textTheme.labelLarge),
                const SizedBox(width: 8),
                if (phase.isNotEmpty) Chip(visualDensity: VisualDensity.compact, label: Text(phase)),
                const Spacer(),
                SegmentedButton<String>(
                  segments: const [ButtonSegment(value: 'en', label: Text('英')), ButtonSegment(value: 'ece', label: Text('英中英'))],
                  selected: {mode},
                  onSelectionChanged: (v) {
                    setState(() => mode = v.first);
                    app.settings.setLocal('ece_mode', mode);
                  },
                ),
              ]),
              const SizedBox(height: 10),
              SelectableText(cur.en, style: theme.textTheme.titleLarge),
              if (cur.zh.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(cur.zh, style: theme.textTheme.bodyLarge)),
              const SizedBox(height: 8),
              Row(children: [
                IconButton(onPressed: index > 0 ? () => _jump(index - 1) : null, icon: const Icon(Icons.skip_previous)),
                IconButton.filled(
                  iconSize: 32,
                  onPressed: playing ? _stop : _play,
                  icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                ),
                IconButton(onPressed: index + 1 < items.length ? () => _jump(index + 1) : null, icon: const Icon(Icons.skip_next)),
                const Spacer(),
                DropdownButton<int>(
                  value: repeat,
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('每句 1 遍')),
                    DropdownMenuItem(value: 2, child: Text('每句 2 遍')),
                    DropdownMenuItem(value: 3, child: Text('每句 3 遍')),
                  ],
                  onChanged: (v) {
                    setState(() => repeat = v ?? 1);
                    app.settings.setLocal('ece_repeat', repeat);
                  },
                ),
                const SizedBox(width: 8),
                DropdownButton<double>(
                  value: gap,
                  items: const [
                    DropdownMenuItem(value: 0.4, child: Text('间隔短')),
                    DropdownMenuItem(value: 0.8, child: Text('间隔中')),
                    DropdownMenuItem(value: 1.6, child: Text('间隔长')),
                  ],
                  onChanged: (v) {
                    setState(() => gap = v ?? 0.8);
                    app.settings.setLocal('ece_gap', gap);
                  },
                ),
              ]),
              if (error.isNotEmpty) Text(error, style: TextStyle(color: theme.colorScheme.error)),
              if (mode == 'ece' && !app.llm.available && items.any((i) => i.zh.isEmpty))
                const Text('有些句子没有中文；配置大模型后会自动翻译。', style: TextStyle(fontSize: 12)),
            ]),
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
            itemCount: items.length,
            itemBuilder: (ctx, i) => ListTile(
              selected: i == index,
              dense: true,
              leading: Text('${i + 1}'),
              title: Text(items[i].en, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: items[i].zh.isEmpty ? null : Text(items[i].zh, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => _jump(i),
            ),
          ),
        ),
      ]),
    );
  }
}
