// 高频词汇表（论文原句）和生活场景词汇。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/corpus_vocab.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/ui/read/life_vocab_page.dart';
import 'package:hydrospeak/ui/read/vocab_list_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

http.Response _json(Object o, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(o)), status, headers: {'content-type': 'application/json; charset=utf-8'});

final vocab = [
  {'w': 'permafrost', 'kind': 'term', 'freq': 812, 'df': 140, 'rank': 21966, 'ipa': 'ˈpɝməfrɔst', 'zh': 'n. 永久冻土', 'tags': 0},
  {'w': 'exacerbate', 'kind': 'academic', 'freq': 96, 'df': 61, 'rank': 7171, 'ipa': 'ɪgˈzæsɚˌbeɪt', 'zh': 'vt. 使恶化，使加剧\\nv. 激怒', 'tags': 192},
  {'w': 'substantial', 'kind': 'academic', 'freq': 300, 'df': 150, 'rank': 2544, 'ipa': 'səbˈstænʃəl', 'zh': 'a. 大量的，可观的', 'tags': 252},
  {'w': 'active layer thickness', 'kind': 'phrase', 'freq': 120, 'df': 33, 'rank': 0, 'ipa': '', 'zh': '活动层厚度', 'tags': 0},
];

List<Map<String, dynamic>> sentencesFor(String q) => q == 'albeit'
    ? [
        {'id': 9, 'text': 'The signal is weak, albeit significant at the 95% level.', 'rid': 3, 'title': 'Paper C', 'year': '2021', 'page': 4, 'spans': [[20, 26]]},
      ]
    : [
        {
          'id': 1,
          'text': 'Rising air temperature may exacerbate permafrost thaw in the basin.',
          'rid': 7,
          'title': 'Paper A',
          'year': '2023',
          'page': 5,
          'spans': [[27, 37]],
        },
        {
          'id': 2,
          'text': 'Drought conditions were exacerbated by early snowmelt across the region.',
          'rid': 8,
          'title': 'Paper B',
          'year': '2020',
          'page': 2,
          'spans': [[24, 35]],
        },
      ];

class FakeCorpusHub {
  Map<String, dynamic> status = {'state': 'done', 'done': 10, 'total': 10, 'n_docs': 10, 'n_sents': 900, 'n_words': 4, 'updated_at': 1000};
  final calls = <String>[];

  http.Client client() => MockClient((req) async {
        final p = req.url.path;
        calls.add('${req.method} $p ${req.url.query}');
        if (p == '/api/health') return _json({'ok': true, 'name': 'hydrospeak-hub'});
        if (p == '/api/corpus/status') return _json(status);
        if (p == '/api/corpus/build') {
          status = {...status, 'state': 'running', 'done': 3, 'total': 10};
          return _json(status);
        }
        if (p == '/api/corpus/vocab') return _json({'total': vocab.length, 'items': vocab, 'counts': {}});
        if (p == '/api/corpus/sentences') {
          final q = req.url.queryParameters['q']!;
          final items = sentencesFor(q);
          return _json({'q': q, 'total': items.length, 'forms': [q], 'items': items});
        }
        return _json({'detail': 'not found $p'}, 404);
      });
}

AppState withHub(FakeCorpusHub hub, {http.Client? llm}) {
  final app = AppState.test(content: loadContent(), httpFactory: hub.client, llmClient: llm);
  app.settings.setLocal('hub_url', 'hub.test:8790');
  app.settings.setLocal('hub_token', 'tok');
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
  group('筛选和排序', () {
    final all = [for (final v in vocab) VocabItem.fromJson(v)];

    test('分类、难度、搜索、隐藏已认识、排序', () {
      expect(filterVocab(all, kind: 'academic').map((x) => x.w), ['substantial', 'exacerbate']);
      expect(filterVocab(all, sort: 'freq').first.w, 'permafrost');
      expect(filterVocab(all, sort: 'alpha').map((x) => x.w).first, 'active layer thickness');
      expect(filterVocab(all, sort: 'rare').first.w, 'active layer thickness', reason: '词典里没有的排最前');
      expect(filterVocab(all, level: 'basic').map((x) => x.w), ['substantial', 'active layer thickness'], reason: '搭配不按难度筛');
      expect(filterVocab(all, level: 'adv').map((x) => x.w), contains('permafrost'));
      expect(filterVocab(all, q: 'perma').single.w, 'permafrost');
      expect(filterVocab(all, q: '冻土').single.w, 'permafrost', reason: '也能按中文找');
      expect(filterVocab(all, hide: {'permafrost'}).any((x) => x.w == 'permafrost'), isFalse);
    });

    test('简短释义、命中位置分段', () {
      expect(all[1].shortZh, 'vt. 使恶化，使加剧；v. 激怒');
      expect(splitBySpans('abc exacerbate def', [[4, 14]]), [('abc ', false), ('exacerbate', true), (' def', false)]);
      expect(splitBySpans('abc', [[5, 9], 'bad']), [('abc', false)]);
    });
  });

  testWidgets('词表：从 Hub 取、按类看；点开看原句，加入复习、标为认识；查不在词表里的词', (tester) async {
    final hub = FakeCorpusHub();
    final app = withHub(hub);
    await phone(tester, app, const VocabListPage());
    expect(find.textContaining('学术通用词 2'), findsOneWidget);
    expect(find.text('exacerbate'), findsNothing, reason: 'RichText');
    expect(find.textContaining('61 篇论文 · 96 次'), findsOneWidget);
    expect(CorpusCache(app.db).vocab().length, 4, reason: '缓存下来，离线也能看');

    await tester.tap(find.textContaining('专业术语'));
    await tester.pumpAndSettle();
    expect(find.textContaining('140 篇论文'), findsOneWidget);
    await tester.tap(find.textContaining('学术通用词'));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('61 篇论文'));
    await tester.pumpAndSettle();
    expect(find.text('论文原句（2 句）'), findsOneWidget);
    expect(find.textContaining('Paper A · 2023 · 第 5 页'), findsOneWidget);
    final rich = tester.widgetList<SelectableText>(find.byType(SelectableText)).where((w) => w.textSpan != null).toList();
    final bold = <String>[];
    for (final r in rich) {
      r.textSpan!.visitChildren((s) {
        if (s is TextSpan && s.style?.fontWeight == FontWeight.w700) bold.add(s.text!);
        return true;
      });
    }
    expect(bold, ['exacerbate', 'exacerbated']);

    await tester.tap(find.text('加入复习'));
    await tester.pumpAndSettle();
    final card = app.study.allCards(limit: 10).single;
    expect([card.back, card.kind], ['exacerbate', 'word']);
    expect(card.note, contains('Rising air temperature'));
    expect(find.text('已在复习里'), findsOneWidget);
    await tester.tap(find.text('认识了'));
    await tester.pumpAndSettle();
    expect(app.docs.isKnown('exacerbate'), isTrue);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('61 篇论文'), findsNothing, reason: '已认识的默认隐藏');

    // 查词表里没有的词：直接去论文里搜原句
    await tester.enterText(find.byType(TextField), 'albeit');
    await tester.pumpAndSettle();
    await tester.tap(find.text('在论文里搜“albeit”的原句'));
    await tester.pumpAndSettle();
    expect(find.text('论文原句（1 句）'), findsOneWidget);
    expect(hub.calls.any((c) => c.contains('/api/corpus/sentences') && c.contains('q=albeit')), isTrue);
    await tester.pump(const Duration(seconds: 10));
    expect(hub.calls.any((c) => c.contains('/api/sync/push')), isFalse);
    await tester.pumpWidget(const SizedBox());
    app.sync.dispose();
  });

  testWidgets('还没建检索表：开始建，显示进度', (tester) async {
    final hub = FakeCorpusHub()..status = {'state': 'idle', 'done': 0, 'total': 0, 'n_docs': 0, 'n_sents': 0, 'updated_at': 0};
    final app = withHub(hub);
    await phone(tester, app, const VocabListPage());
    expect(find.text('开始建检索表'), findsOneWidget);
    await tester.tap(find.text('开始建检索表'));
    await tester.pumpAndSettle();
    expect(hub.calls.any((c) => c.startsWith('POST /api/corpus/build')), isTrue);
    expect(find.textContaining('正在建检索表：已读 3 / 10 篇'), findsOneWidget);
    // 正在建时每 15 秒看一次进度
    hub.status = {...hub.status, 'state': 'done', 'done': 10, 'updated_at': 2000};
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.textContaining('61 篇论文'), findsOneWidget);
  });

  testWidgets('建表出错：说明原因，可以再试', (tester) async {
    final hub = FakeCorpusHub()
      ..status = {'state': 'error', 'message': 'LibraryError: 还没有选择文献库', 'n_docs': 0, 'n_sents': 0, 'updated_at': 0};
    final app = withHub(hub);
    await phone(tester, app, const VocabListPage());
    expect(find.textContaining('还没有选择文献库'), findsOneWidget);
    await tester.tap(find.text('再试一次'));
    await tester.pumpAndSettle();
    expect(hub.calls.where((c) => c.startsWith('POST /api/corpus/build')).length, 1);
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('没连 Hub：说明原因；有缓存时照常显示', (tester) async {
    final app = AppState.test(content: loadContent());
    await phone(tester, app, const VocabListPage());
    expect(find.textContaining('还没连上 Hub'), findsOneWidget);
    CorpusCache(app.db).saveVocab([for (final v in vocab) VocabItem.fromJson(v)], 1000);
    await phone(tester, app, const VocabListPage());
    expect(find.textContaining('61 篇论文'), findsOneWidget);
  });

  group('生活词汇', () {
    test('内容完整：场景、对话、每个词至少两句例句，口语场景存在', () {
      final c = jsonDecode(File('assets/content/life_vocab.json').readAsStringSync()) as Map<String, dynamic>;
      final scenes = (c['scenes'] as List).cast<Map<String, dynamic>>();
      expect(scenes.length, greaterThanOrEqualTo(20));
      final scenarioIds = loadContent().scenarios.map((s) => s.id).toSet();
      var words = 0;
      for (final s in scenes) {
        expect((s['dialogue'] as List).length, greaterThanOrEqualTo(6), reason: s['id'] as String);
        final rp = s['roleplay'] as String;
        if (rp.isNotEmpty) expect(scenarioIds, contains(rp), reason: s['id'] as String);
        for (final w in (s['words'] as List).cast<Map<String, dynamic>>()) {
          words++;
          expect((w['ex'] as List).length, greaterThanOrEqualTo(2), reason: w['w'] as String);
          expect(w['zh'], isNotEmpty);
        }
      }
      expect(words, greaterThanOrEqualTo(200));
    });

    testWidgets('场景：对话、词汇、全部加入复习、AI 再编一段', (tester) async {
      final seen = <String>[];
      final llm = MockClient((req) async {
        seen.add(req.body);
        return _json({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'title': '押金退晚了',
                  'lines': [
                    {'who': 'You', 'en': 'Hi, I moved out a month ago, but I still haven\'t got my deposit back.', 'zh': '……'},
                    {'who': 'Landlord', 'en': 'Sorry, I was checking the flat for damage.', 'zh': '……'},
                  ],
                  'used': ['deposit'],
                }),
              },
            },
          ],
        });
      });
      final app = AppState.test(content: loadContent(), llmClient: llm);
      await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk'));
      await phone(tester, app, const Scaffold(body: LifeSceneList()));
      expect(find.text('租房、看房'), findsOneWidget);
      await tester.tap(find.text('租房、看房'));
      await tester.pumpAndSettle();
      expect(find.text('Hi, you must be here for the viewing. Come on in.'), findsOneWidget);
      final list = find.descendant(of: find.byType(LifeScenePage), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.text('和 AI 演一遍'), 300, scrollable: list);
      expect(find.text('和 AI 演一遍'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('全部加入复习'), 300, scrollable: list);
      await tester.tap(find.text('全部加入复习'));
      await tester.pumpAndSettle();
      expect(app.study.allCards(limit: 100).length, 10);
      expect(app.study.cardBacks(), contains('notice period'));

      await tester.scrollUntilVisible(find.text('deposit', findRichText: true), 300, scrollable: list);
      await tester.tap(find.text('deposit', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.text('When will I get my deposit back?'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('AI 再编一段'), -300, scrollable: list);
      await tester.tap(find.text('AI 再编一段'));
      await tester.pumpAndSettle();
      expect(find.textContaining('押金退晚了'), findsOneWidget);
      expect(seen.single, contains('notice period'));
    });
  });
}
