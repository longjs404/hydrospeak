import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/ui/speak/mistakes_page.dart';
import 'package:hydrospeak/ui/speak/phrasebank_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

/// 按提示词内容回答的假大模型。
http.Client fakeLlm(List<String> seen) => MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final prompt = (body['messages'] as List).map((m) => (m as Map)['content']).join('\n');
      seen.add(prompt);
      Map<String, dynamic> out = {};
      if (prompt.contains('NEW practice items')) {
        out = {
          'items': [
            {'type': 'say', 'prompt': '我们的模型低估了冬季径流。', 'answer': 'Our model underestimates winter runoff.', 'point': '第三人称单数'},
            {'type': 'fix', 'prompt': 'The runoff increase every summer.', 'answer': 'The runoff increases every summer.', 'point': '第三人称单数'},
          ]
        };
      } else if (prompt.contains('grading one short drill item')) {
        final attempt = RegExp(r"Learner's answer.*?<<<(.*?)>>>", dotAll: true).firstMatch(prompt)!.group(1)!;
        final ok = attempt.contains('underestimates') || attempt.contains('increases');
        out = {'correct': ok, 'better': ok ? attempt : 'Our model underestimates winter runoff.', 'why': ok ? '主谓一致用对了' : '主语是单数，动词要加 s'};
      } else if (prompt.contains('careful academic English editor')) {
        out = {
          'corrections': [
            {'wrong': 'I am very interesting in', 'better': 'I am very interested in', 'why': '表示感兴趣用 interested', 'category': 'word_choice'},
            {'wrong': 'discuss about', 'better': 'discuss', 'why': 'discuss 后面直接接宾语', 'category': 'preposition'},
            {'wrong': 'a informal chat', 'better': 'an informal chat', 'why': '元音前用 an', 'category': 'article'},
          ],
          'revised': 'Dear Professor Smith, I am very interested in your group and would like to discuss possible projects in an informal chat.',
          'summary': '整体清楚，主要是固定搭配的问题。',
        };
      } else if (prompt.contains('Sentence pattern:')) {
        out = {
          'ok': true,
          'better': 'This increase can be attributed to enhanced snowmelt in spring.',
          'zh': '这一增加可以归因于春季融雪增强。',
          'why': '句型用对了，补上了 in spring 更具体。',
        };
      } else if (prompt.contains('collects reusable sentence patterns')) {
        out = {
          'patterns': [
            {'function': 'result', 'template': 'X accounts for N% of Y', 'sentence': 'Baseflow accounts for 40% of annual runoff.', 'zh': 'X 占 Y 的 N%'},
            {'function': 'cause', 'template': 'X is largely controlled by Y', 'sentence': 'Winter flow is largely controlled by ground ice.', 'zh': 'X 主要受 Y 控制'},
            {'function': 'nonsense', 'template': 'X goes hand in hand with Y', 'sentence': 'Thaw goes hand in hand with drainage.', 'zh': 'X 和 Y 同时发生'},
          ]
        };
      }
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'choices': [
              {'message': {'role': 'assistant', 'content': jsonEncode(out)}}
            ]
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Future<AppState> appWithLlm(List<String> seen) async {
  final app = AppState.test(content: loadContent(), llmClient: fakeLlm(seen));
  await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk'));
  return app;
}

Future<void> phone(WidgetTester tester, AppState app, Widget page) async {
  tester.view.physicalSize = const Size(1080, 2220);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(key: UniqueKey(), home: page)));
  await tester.pumpAndSettle();
}

void main() {
  group('错误档案', () {
    test('按类型统计，最近 30 天多的排前面；标了已掌握的不再出现', () {
      final app = AppState.test(content: loadContent());
      app.study.addMistake('article', 'a informal chat', 'an informal chat');
      app.study.addMistake('tense', 'I have went', 'I went');
      app.study.addMistake('tense', 'He go', 'He goes');
      app.study.addMistake('weird_type', 'x', 'y');
      app.study.addMistake('speaking', 'very very good', 'excellent');
      final rows = openMistakes(app);
      expect(rows, hasLength(5));
      expect(rows.map((r) => r.category).toSet(), {'article', 'tense', 'other', 'speaking'});
      final stats = mistakeStats(rows);
      expect(stats.first, ('tense', 2, 2));
      final old = mistakeStats(rows, now: DateTime.now().add(const Duration(days: 60)));
      expect(old.first.$3, 0, reason: '60 天后就不算最近了');
      app.docs.put('mistake_ok', rows.firstWhere((r) => r.wrong == 'He go').id, {'ok': true});
      expect(openMistakes(app).map((r) => r.wrong), isNot(contains('He go')));
    });

    testWidgets('练最常错的：按真实错误出题，答错的放到最后再来一次', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      app.study.addMistake('tense', 'The model underestimate the flow', 'The model underestimates the flow', note: '单数主语');
      app.study.addMistake('tense', 'It increase', 'It increases');
      app.study.addMistake('article', 'a informal chat', 'an informal chat');
      await phone(tester, app, const MistakesPage());
      expect(find.text('还有 3 条没掌握。按类型针对练习，说对了才算过。'), findsOneWidget);
      expect(find.text('2 条，最近 30 天 2 条'), findsOneWidget);
      await tester.tap(find.text('练最常错的：时态'));
      await tester.pumpAndSettle();
      expect(seen.last, contains('The model underestimate the flow'));
      expect(seen.last, isNot(contains('a informal chat')), reason: '只拿这一类的错误出题');
      expect(find.text('我们的模型低估了冬季径流。'), findsOneWidget);
      expect(find.text('还剩 2 题'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Our model underestimate winter runoff.');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(find.text('还不对，等会儿再来一次'), findsOneWidget);
      await tester.tap(find.text('下一题'));
      await tester.pumpAndSettle();
      expect(find.text('The runoff increase every summer.'), findsOneWidget);
      expect(find.text('改错'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'The runoff increases every summer.');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(find.text('对了'), findsOneWidget);
      await tester.tap(find.text('下一题'));
      await tester.pumpAndSettle();
      expect(find.text('我们的模型低估了冬季径流。'), findsOneWidget, reason: '答错的题又出现了');
      expect(find.textContaining('再来一次'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Our model underestimates winter runoff.');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(find.text('一次答对 1 / 2'), findsOneWidget);
      expect(app.docs.records('drill').single, containsPair('ok', 1));
      expect(app.docs.records('drill_item'), hasLength(3));
    });

    testWidgets('写作找错：勾选的错误记进档案并加入复习卡片', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(tester, app, const WritingCheckPage());
      await tester.enterText(find.byType(TextField), 'Dear Professor Smith, I am very interesting in your group and would like to discuss about possible projects in a informal chat.');
      await tester.tap(find.text('检查'));
      await tester.pumpAndSettle();
      expect(find.text('发现 3 处（勾选的记进错误档案）'), findsOneWidget);
      await tester.ensureVisible(find.byType(Checkbox).at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('记进错误档案（2 条）'), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('记进错误档案（2 条）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('记进错误档案（2 条）'));
      await tester.pumpAndSettle();
      final rows = openMistakes(app);
      expect(rows.map((r) => r.category).toSet(), {'word_choice', 'article'});
      expect(app.study.allCards(kinds: const ['correction']), hasLength(2));
      await tester.scrollUntilVisible(find.text('改好的全文'), 300, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('in an informal chat'), findsOneWidget);
    });
  });

  group('学术句型', () {
    test('内置句型：十类、每类六个、不重复', () {
      final d = jsonDecode(File('assets/content/phrases.json').readAsStringSync()) as Map<String, dynamic>;
      final fs = (d['functions'] as List).cast<Map<String, dynamic>>();
      expect(fs.map((f) => f['id']).toList(), patternFunctions.keys.toList());
      final ts = [for (final f in fs) for (final p in (f['patterns'] as List).cast<Map<String, dynamic>>()) p['t'] as String];
      expect(ts, hasLength(60));
      expect(ts.toSet().length, 60);
      for (final f in fs) {
        for (final p in (f['patterns'] as List).cast<Map<String, dynamic>>()) {
          expect((p['ex'] as String).length, greaterThan(15), reason: p['t'] as String);
          expect(p['zh'], isNotEmpty);
        }
      }
    });

    testWidgets('用句型说一句自己的研究，改好后加入句子本', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(tester, app, const PhrasebankPage());
      await tester.tap(find.text('解释原因'));
      await tester.pumpAndSettle();
      expect(find.text('This can be attributed to X.'), findsOneWidget);
      await tester.tap(find.descendant(of: find.widgetWithText(ListTile, 'This can be attributed to X.'), matching: find.byIcon(Icons.mic_none)));
      await tester.pumpAndSettle();
      expect(find.text('这可以归因于 X。'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'This increase can be attributed to more snowmelt.');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(seen.last, contains('Sentence pattern: "This can be attributed to X."'));
      expect(find.text('用对了'), findsOneWidget);
      await tester.ensureVisible(find.text('加入句子本'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入句子本'));
      await tester.pumpAndSettle();
      final card = app.study.allCards(kinds: const ['sentence']).single;
      expect(card.back, 'This increase can be attributed to enhanced snowmelt in spring.');
      expect(card.front, '这一增加可以归因于春季融雪增强。');
      expect(app.docs.records('pattern_use').single, containsPair('ok', true));
    });

    testWidgets('本篇句型：从论文里挑，收进句型库后在句型库里看到', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(
          tester,
          app,
          const PaperPatternsPage(
              paperKey: 'rec-9', title: 'Ground ice and winter flow', paras: ['Baseflow accounts for 40% of annual runoff.', 'Winter flow is largely controlled by ground ice.']));
      await tester.tap(find.text('从这篇论文挑句型'));
      await tester.pumpAndSettle();
      expect(seen.single, contains('Winter flow is largely controlled by ground ice.'));
      expect(find.text('X accounts for N% of Y'), findsOneWidget);
      expect(find.text('描述结果和趋势'), findsWidgets);
      await tester.tap(find.text('全部收进句型库'));
      await tester.pumpAndSettle();
      expect(app.docs.ids('pattern'), hasLength(3));
      expect(find.byIcon(Icons.check), findsNWidgets(3));

      await phone(tester, app, const PhrasebankPage());
      expect(find.text('我从论文里收集的'), findsOneWidget);
      expect(find.text('X is largely controlled by Y'), findsOneWidget);
      expect(find.textContaining('出自：Ground ice and winter flow'), findsWidgets);
    });
  });
}
