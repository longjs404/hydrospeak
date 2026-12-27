import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/content.dart';
import '../../core/study.dart';
import '../../services/speech.dart';
import '../../services/wav.dart';
import '../common.dart';

/// 跟读条目：[text] 是评测用的参考文本，[display] 是屏幕上显示的写法（数字类条目两者不同）。
class PracticeItem {
  PracticeItem({required this.text, String? display, this.ipa = '', this.stress = '', this.zh = '', this.tip = '', this.extra = ''})
      : display = display ?? text;

  factory PracticeItem.fromDrill(DrillItem d) => PracticeItem(
        text: d.text,
        display: d.display,
        ipa: d.ipa.isNotEmpty ? d.ipa : (d.us.isNotEmpty ? '美 ${d.us}   英 ${d.uk}' : ''),
        stress: d.stress,
        zh: d.zh,
        tip: [d.focus, d.tip].where((s) => s.isNotEmpty).join(' · '),
      );

  factory PracticeItem.fromCard(StudyCard c) => PracticeItem(text: c.back, zh: c.front, tip: c.note);

  final String text;
  final String display;
  final String ipa;
  final String stress;
  final String zh;
  final String tip;
  final String extra;
}

/// 跟读与发音练习：听标准朗读（可慢速）→ 录音 → 逐词评分 → 下一个。
class PracticePage extends StatefulWidget {
  const PracticePage({super.key, required this.title, required this.items, this.kind = 'shadow', this.start = 0});

  final String title;
  final List<PracticeItem> items;
  final String kind;
  final int start;

  @override
  State<PracticePage> createState() => _PracticePageState();
}

class _PracticePageState extends State<PracticePage> with PracticeTimer {
  late int i = widget.start;
  PronResult? result;
  final Map<int, double> best = {};

  @override
  String get practiceKind => widget.kind;

  PracticeItem get item => widget.items[i];

  Future<void> _assess(Pcm pcm) async {
    final app = appOf(context, listen: false);
    final r = await app.assess(pcm, item.text, source: widget.kind);
    practiceItems++;
    if (!mounted) return;
    setState(() {
      result = r;
      if (r.overall != null && r.overall! > (best[i] ?? -1)) best[i] = r.overall!;
    });
  }

  void _go(int to) {
    setState(() {
      i = to.clamp(0, widget.items.length - 1);
      result = null;
    });
    speakNext(item.text);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (widget.items.isEmpty) {
      return Scaffold(appBar: AppBar(title: Text(widget.title)), body: const EmptyHint(icon: Icons.inbox, text: '没有可练的内容'));
    }
    final it = item;
    final quiet = app.settings.quietMode;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('${widget.title}（${i + 1}/${widget.items.length}）')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SelectableText(it.display, style: theme.textTheme.headlineSmall),
              if (it.display != it.text)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text('读作：${it.text}', style: theme.textTheme.titleMedium)),
              if (it.stress.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text('重音：${it.stress}', style: theme.textTheme.titleMedium)),
              if (it.ipa.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(it.ipa)),
              if (it.zh.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(it.zh)),
              if (it.tip.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text(it.tip, style: theme.textTheme.bodySmall)),
              const SizedBox(height: 8),
              Row(children: [
                SpeakButton(it.text),
                SpeakButton(it.text, rate: 0.7, icon: Icons.slow_motion_video),
                if (best[i] != null) Text('  本次最好 ${best[i]!.toStringAsFixed(0)} 分', style: theme.textTheme.bodySmall),
              ]),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        if (quiet)
          const Card(child: ListTile(leading: Icon(Icons.volume_off), title: Text('安静模式：只听不录。关掉安静模式就能跟读评分。')))
        else if (!app.speech.canAssess)
          const Card(child: ListTile(leading: Icon(Icons.key), title: Text('配置 Azure、讯飞或任一语音识别服务后，可以跟读评分')))
        else
          Center(child: RecordButton(label: '听完后点击跟读', maxSeconds: 28, onDone: _assess)),
        if (result != null) Card(child: Padding(padding: const EdgeInsets.all(16), child: PronView(result!))),
        const SizedBox(height: 12),
        Row(children: [
          OutlinedButton.icon(onPressed: i == 0 ? null : () => _go(i - 1), icon: const Icon(Icons.chevron_left), label: const Text('上一个')),
          const Spacer(),
          if (it.kindIsSentence)
            TextButton(
              onPressed: () {
                app.study.addCard(kind: 'phrase', front: it.zh, back: it.text, note: it.tip, source: {'from': widget.kind});
                showMessage(context, '已加入复习卡片');
              },
              child: const Text('加入卡片'),
            ),
          FilledButton.icon(
            onPressed: i >= widget.items.length - 1 ? () => Navigator.pop(context) : () => _go(i + 1),
            icon: const Icon(Icons.chevron_right),
            label: Text(i >= widget.items.length - 1 ? '完成' : '下一个'),
          ),
        ]),
      ]),
    );
  }
}

extension on PracticeItem {
  bool get kindIsSentence => text.split(' ').length >= 4;
}

/// 发音专项：分区列表。
class DrillSectionPage extends StatelessWidget {
  const DrillSectionPage(this.section, {super.key});

  final DrillSection section;

  @override
  Widget build(BuildContext context) {
    final items = section.items.map(PracticeItem.fromDrill).toList();
    return Scaffold(
      appBar: AppBar(title: Text(section.title)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(section.desc),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => PracticePage(title: section.title, items: items, kind: 'drill'))),
          icon: const Icon(Icons.play_arrow),
          label: const Text('从头开始练'),
        ),
        const SizedBox(height: 8),
        for (var k = 0; k < items.length; k++)
          Card(
            child: ListTile(
              title: Text(items[k].display),
              subtitle: Text([items[k].stress, items[k].ipa, items[k].zh].where((s) => s.isNotEmpty).join('  ·  ')),
              trailing: SpeakButton(items[k].text),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => PracticePage(title: section.title, items: items, kind: 'drill', start: k))),
            ),
          ),
      ]),
    );
  }
}
