import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/stats.dart';
import '../../core/util.dart';
import '../common.dart';
import 'practice_page.dart';

final _assetCache = <String, Map<String, dynamic>>{};

/// 读取 assets/content 下的 JSON（缓存）。
/// 读应用自带的内容文件。不用 loadString：超过 50 KB 时它会另开 isolate 解码，大文件反而慢，测试里也等不到。
Future<Map<String, dynamic>> loadContentJson(String name) async {
  final hit = _assetCache[name];
  if (hit != null) return hit;
  final data = await rootBundle.load('assets/content/$name.json');
  return _assetCache[name] = asMap(jsonDecode(utf8.decode(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes))));
}

/// Azure 的音标写法和词典里的统一：ɹ → r、ɡ → g。
String normPhoneme(String p) => p.replaceAll('ɹ', 'r').replaceAll('ɡ', 'g').replaceAll('ː', '');

/// 发音弱点诊断：汇总历次评测里的错音，找出最常错的几个音，给出针对练习。
class PronDiagnosisPage extends StatefulWidget {
  const PronDiagnosisPage({super.key});

  @override
  State<PronDiagnosisPage> createState() => _PronDiagnosisPageState();
}

class _PronDiagnosisPageState extends State<PronDiagnosisPage> {
  Map<String, dynamic>? content;

  @override
  void initState() {
    super.initState();
    loadContentJson('phonemes').then((c) {
      if (mounted) setState(() => content = c);
    });
  }

  Map<String, dynamic>? soundFor(String phoneme) {
    final key = switch (normPhoneme(phoneme)) {
      'ɚ' => 'ɝ',
      'u' => 'ʊ',
      's' => 'ʃ',
      final k => k,
    };
    for (final s in asList(content?['sounds']).map(asMap)) {
      if (s['key'] == key) return s;
    }
    return null;
  }

  void _practice(String title, List<PracticeItem> items) {
    if (items.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PracticePage(title: title, items: items, kind: 'pron')));
  }

  List<PracticeItem> _pairItems(Map<String, dynamic> s) => [
        for (final p in asList(s['pairs']).map(asList))
          PracticeItem(text: '${asStr(p[0])}, ${asStr(p[1])}', display: '${asStr(p[0])}  ·  ${asStr(p[1])}', tip: asStr(s['title'])),
      ];

  List<PracticeItem> _wordItems(AppState app, Map<String, dynamic> s, PhonemeStat? st) {
    final mine = st == null ? <String>[] : (st.words.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).map((e) => e.key).take(6);
    final words = {...mine, ...asList(s['words']).map((e) => asStr(e))};
    return [
      for (final w in words)
        PracticeItem(text: w, ipa: app.dictionary?.lookup(w)?.ipa ?? '', zh: app.dictionary?.lookup(w)?.zh ?? '', tip: mine.contains(w) ? '你常读错的词' : ''),
    ];
  }

  List<PracticeItem> _sentenceItems(Map<String, dynamic> s) =>
      [for (final t in asList(s['sentences'])) PracticeItem(text: asStr(t), tip: asStr(s['title']))];

  Widget _soundCard(AppState app, Map<String, dynamic> s, PhonemeStat? st) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(asStr(s['title']), style: theme.textTheme.titleMedium)),
            if (st != null) Text('平均 ${st.average.round()} 分 · ${st.count} 次', style: theme.textTheme.bodySmall),
          ]),
          const SizedBox(height: 4),
          Text(asStr(s['how'])),
          if (st != null && st.words.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('你常读错：${(st.words.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(6).map((e) => e.key).join('、')}',
                  style: theme.textTheme.bodySmall),
            ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonal(onPressed: () => _practice('${s['title']}：对比词', _pairItems(s)), child: const Text('对比词')),
            FilledButton.tonal(onPressed: () => _practice('${s['title']}：专业词', _wordItems(app, s, st)), child: const Text('专业词')),
            FilledButton.tonal(onPressed: () => _practice('${s['title']}：句子', _sentenceItems(s)), child: const Text('句子')),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final records = app.docs.records('pron', limit: 600);
    final diag = PronDiagnosis.from(records, ipaOf: (w) => app.dictionary?.lookup(w)?.ipa ?? '');
    final weak = diag.weakest(n: 6);
    final c = content;
    return Scaffold(
      appBar: AppBar(title: const Text('发音弱点诊断')),
      body: c == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(records.isEmpty ? '还没有评测记录' : '根据最近 ${diag.records} 次评测', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(records.length < 15
                        ? '评测越多，诊断越准。先做一套 10 句的诊断朗读（约 5 分钟），会覆盖中国学生最常见的问题音。'
                        : '分数按每个音在你的录音里的平均得分算${records.any((r) => asList(r['words']).any((w) => asList(asMap(w)['p']).isNotEmpty)) ? '（Azure 音素评分）' : '（按单词得分和美式音标估算；配置 Azure 语音后会更准）'}。'
                            '${diag.omissionRate > 0.05 ? '\n漏读率 ${(diag.omissionRate * 100).round()}%：多半是词尾辅音没发出来。' : ''}'),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: () => _practice('诊断朗读', [for (final t in asList(c['diagnostic'])) PracticeItem(text: asStr(t))]),
                      icon: const Icon(Icons.mic),
                      label: const Text('诊断朗读（10 句）'),
                    ),
                  ]),
                ),
              ),
              if (weak.isNotEmpty) ...[
                const SectionTitle('你最弱的几个音'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(children: [
                      for (final p in weak)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(children: [
                            SizedBox(width: 48, child: Text('/${normPhoneme(p.phoneme)}/', style: theme.textTheme.titleMedium)),
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(value: p.average / 100, minHeight: 10, color: scoreColor(context, p.average)),
                              ),
                            ),
                            SizedBox(width: 54, child: Text(' ${p.average.round()} 分', textAlign: TextAlign.end)),
                          ]),
                        ),
                    ]),
                  ),
                ),
                for (final p in weak)
                  if (soundFor(p.phoneme) != null) _soundCard(app, soundFor(p.phoneme)!, p),
              ],
              if (diag.words.isNotEmpty) ...[
                const SectionTitle('常读错的词'),
                Card(
                  child: Column(children: [
                    for (final (w, bad, seen) in diag.words.take(12))
                      ListTile(
                        dense: true,
                        title: Text(w),
                        subtitle: Text([app.dictionary?.lookup(w)?.ipa ?? '', '读错 $bad / $seen 次'].where((s) => s.isNotEmpty).join('   ')),
                        trailing: SpeakButton(w),
                      ),
                    ListTile(
                      leading: const Icon(Icons.mic),
                      title: const Text('把这些词练一遍'),
                      onTap: () => _practice('常读错的词', [
                        for (final (w, _, _) in diag.words.take(15)) PracticeItem(text: w, ipa: app.dictionary?.lookup(w)?.ipa ?? ''),
                      ]),
                    ),
                  ]),
                ),
              ],
              const SectionTitle('所有专项'),
              for (final s in asList(c['sounds']).map(asMap)) _soundCard(app, s, null),
            ]),
    );
  }
}
