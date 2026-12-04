import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/stats.dart';
import 'package:hydrospeak/ui/listen/playlist_page.dart';
import 'package:hydrospeak/ui/notebook_page.dart';
import 'package:hydrospeak/ui/progress_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

Map<String, dynamic> pronRecord(List<(String, double, List<(String, double)>)> words) => {
      'o': words.map((w) => w.$2).reduce((a, b) => a + b) / words.length,
      'words': [
        for (final (w, s, ph) in words) {'w': w, 's': s, 'e': s < 60 ? 'mispronunciation' : '', 'p': [for (final (p, ps) in ph) [p, ps]]},
      ],
    };

void main() {
  test('口语统计：语速、口头禅、点评', () {
    final m = SpeechMetrics.of('Um, so I think, you know, the runoff, uh, increased. Basically it is like a sponge.', 12);
    expect(m.words, 16);
    expect(m.fillers['um'], 1);
    expect(m.fillers['uh'], 1);
    expect(m.fillers['you know'], 1);
    expect(m.fillers['basically'], 1);
    expect(m.wpm.round(), 80);
    expect(m.comment, contains('偏慢'));
    expect(SpeechMetrics.of('', 0).wpm, 0);
  });

  test('音标拆分与发音弱点汇总', () {
    expect(ipaPhonemes('ˈθɝməl'), ['θ', 'ɝ', 'm', 'ə', 'l']);
    expect(ipaPhonemes('ˌhaɪdroʊ'), ['h', 'aɪ', 'd', 'r', 'oʊ']);
    final recs = [
      for (var i = 0; i < 6; i++)
        pronRecord([
          ('thermal', 45, [('θ', 30), ('ɝ', 80), ('m', 90), ('ə', 85), ('l', 88)]),
          ('vegetation', 92, [('v', 90), ('ɛ', 95)]),
        ]),
    ];
    final d = PronDiagnosis.from(recs);
    expect(d.weakest(n: 1).single.phoneme, 'θ');
    expect(d.weakest(n: 1).single.words['thermal'], 6);
    expect(d.words.first.$1, 'thermal');
    // 只有单词得分时，按词典音标把错分摊到音素上
    final d2 = PronDiagnosis.from([
      for (var i = 0; i < 5; i++) {'words': [{'w': 'three', 's': 40.0, 'e': 'mispronunciation'}, {'w': 'free', 's': 95.0, 'e': ''}]},
    ], ipaOf: (w) => {'three': 'θri', 'free': 'fri'}[w] ?? '');
    expect(d2.weakest(n: 1, minCount: 3).single.phoneme, 'θ');
  });

  testWidgets('进度页：周报、每日练习图、表格视图、趋势图', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final app = AppState.test(content: loadContent());
    app.study.logPractice('review', 600);
    app.study.logPractice('diary', 300);
    app.study.logPractice('roleplay', 420);
    for (var i = 0; i < 6; i++) {
      app.docs.record('pron', pronRecord([('thermal', 50, [('θ', 30), ('ɝ', 80)])]));
    }
    app.docs.record('speech', {'wpm': 118, 'seconds': 90, 'words': 177});
    app.study.addCard(kind: 'word', front: '使恶化', back: 'exacerbate');
    app.study.addCard(kind: 'sentence', front: '多年冻土正在退化。', back: 'Permafrost is degrading.');
    final s = Stats(app.db, app.docs);
    final w = s.week(s.thisMonday);
    expect(w.minutes, 22);
    expect(w.byGroup['review'], 10);
    expect(w.byGroup['talk'], 7);
    expect(w.pronAvg, 50);
    expect(w.wpmAvg, 118);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const MaterialApp(home: ProgressPage())));
    await tester.pumpAndSettle();
    expect(find.textContaining('本周报告'), findsOneWidget);
    expect(find.text('22 分钟'), findsOneWidget);
    expect(find.byType(BarChart), findsNWidgets(2));
    expect(find.byType(LineChart), findsNWidgets(3));
    expect(find.textContaining('/θ/'), findsOneWidget, reason: '下周建议里指出最弱的音');
    await tester.tap(find.text('看表格'));
    await tester.pumpAndSettle();
    expect(find.byType(DataTable), findsOneWidget);
  });

  testWidgets('词汇本：列出词汇卡，长按从这一条开始英中英朗读', (tester) async {
    tester.view.physicalSize = const Size(500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final app = AppState.test(content: loadContent());
    app.study.addCard(kind: 'word', front: '使恶化', back: 'exacerbate');
    app.study.addCard(kind: 'term', front: '多年冻土', back: 'permafrost');
    app.study.addCard(kind: 'sentence', front: '句子', back: 'A sentence.');
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const MaterialApp(home: NotebookPage.words())));
    await tester.pumpAndSettle();
    expect(find.text('exacerbate'), findsOneWidget);
    expect(find.text('permafrost'), findsOneWidget);
    expect(find.text('A sentence.'), findsNothing);
    await tester.longPress(find.text('permafrost'));
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistPage), findsOneWidget);
    expect(find.text('英中英'), findsOneWidget);
    // 中文已经有了（卡片正面），不需要翻译
    expect(find.text('多年冻土'), findsWidgets);
  });
}
