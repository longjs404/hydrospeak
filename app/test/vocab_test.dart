import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/dictionary.dart';
import 'package:hydrospeak/ui/read/reader_page.dart';
import 'package:hydrospeak/ui/read/vocab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'fake_hub.dart';
import 'ui_test.dart' show loadContent;

/// Hub（Python）对同一批词的查询结果，App 的离线词典必须给出一样的答案。
const pythonLookups = r'''{"basins": ["basin", "n. 盆，盆地", "ˈbeɪsənz", 6174, 62], "exacerbating": ["exacerbate", "vt. 使恶化，使增剧，激怒，使加剧", "ɪgˈzæsɚˌbeɪt", 7171, 192], "Albeit": ["albeit", "conj. 尽管，虽然", "ɔlˈbiɪt", 6086, 128], "ﬁeld": ["field", "n. 领域，田地，场地，战场；vt. 使...晒在场上，使上场；a. 田间的，野生的，野…", "fild", 439, 67], "studies": ["study", "n. 学习，研究，学科，论文；vt. 学习，读书，研究，考虑；vi. 学习，思索", "ˈstʌdiz", 240, 67], "criteria": ["criterion", "pl. 标准", "kraɪˈtɪriə", 1799, 218], "data": ["data", "pl. 资料，数据", "ˈdeɪtə", 559, 86], "lower": ["low", "a. 低的，下级的，下层的；vi. 降低，跌落，减弱；vt. 放下，降下，减弱，贬低", "ˈloʊɚ", 360, 151], "glaciers": ["glacier", "n. 冰川", "ˈgleɪʃɚz", 7875, 96], "permafrost": ["permafrost", "n. 永久冻结带", "ˈpɝməfrɔst", 21966, 0], "attenuated": ["attenuate", "a. 纤细的，稀薄的，稀释的；vt. 使减弱，使纤细；vi. 变稀薄，变纤细，减少", "əˈtɛnjuˌeɪtɪd", 19661, 128], "hampers": ["hamper", "n. 食篮，阻碍物，食盒；vt. 阻碍，使困累，妨碍，牵制", "ˈhæmpɚ", 9044, 248], "evapotranspiration": ["evapotranspiration", "n. 土壤水分蒸发蒸腾损失总量", "ɪˌvæpoʊˌtrænspɪˈreɪʃən", 39086, 0], "qwzxv": null, "ubiquitous": ["ubiquitous", "a. 无所不在的，到处存在的，普遍存在的", "juˈbɪkwɪtəs", 8148, 128], "runoff": ["runoff", "n. 径流(量)，决赛，决定性竞选", "ˈrʌˌnɔf", 7580, 32], "snowmelt": ["snowmelt", "n. 融雪水", "ˈsnəjmɛlt", 26414, 0], "thermokarst": ["thermokarst", "热岩溶", "", 99999, 0], "heterogeneity": ["heterogeneity", "n. 异种，异质，不同成分", "ˌhɛtɚədʒɪˈniəti", 16620, 0], "posited": ["posit", "vt. 假设，安置，布置", "ˈpɑzətɪd", 9378, 128]}''';

OfflineDictionary loadDict() => OfflineDictionary.fromGzipSync(File('assets/content/dict_en_zh.tsv.gz').readAsBytesSync());

const para1 = 'Warming may exacerbate the heterogeneity of evapotranspiration over the Tibetan Plateau, '
    'albeit slowly. Heterogeneity remains ubiquitous.';

final vocabItems = [
  {'key': 'exacerbate', 'kind': 'word', 'text': 'exacerbate', 'zh': 'v. 加剧', 'ipa': 'ɪgˈzæsɚˌbeɪt', 'forms': ['exacerbate'], 'count': 1},
  {'key': 'heterogeneity', 'kind': 'term', 'text': 'heterogeneity', 'zh': '异质性', 'ipa': 'ˌhɛtɚədʒɪˈniəti', 'forms': ['heterogeneity', 'Heterogeneity'], 'count': 2},
  {'key': 'tibetan plateau', 'kind': 'term', 'text': 'Tibetan Plateau', 'zh': '青藏高原', 'ipa': '', 'forms': ['Tibetan Plateau'], 'count': 1},
  {'key': 'albeit', 'kind': 'word', 'text': 'albeit', 'zh': 'conj. 尽管', 'ipa': 'ɔlˈbiɪt', 'forms': ['albeit'], 'count': 1},
];

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  test('离线词典与 Hub 的查询结果一致', () {
    final d = loadDict();
    expect(d.length, greaterThan(50000));
    final expected = (jsonDecode(pythonLookups) as Map).cast<String, dynamic>();
    expected.forEach((word, want) {
      final e = d.lookup(word);
      if (want == null) {
        expect(e, isNull, reason: word);
        return;
      }
      final w = (want as List);
      expect([e?.lemma, e?.zh, e?.ipa, e?.rank, e?.tags], w, reason: word);
    });
    expect(d.lookup('exacerbate')!.tagText, contains('GRE'));
  });

  test('生词正则：多词术语、大小写、整词匹配、已认识的词不标', () {
    final v = VocabSet(vocabItems.map((e) => Map<String, dynamic>.from(e)).toList(), known: {'albeit'});
    expect(v.items.length, 3);
    expect(v.terms, 2);
    final found = v.find(para1).map((m) => para1.substring(m.$1, m.$2)).toList();
    expect(found, ['exacerbate', 'heterogeneity', 'Tibetan Plateau', 'Heterogeneity']);
    // 不会把单词的一部分当成生词
    expect(v.find('exacerbated heterogeneityX'), isEmpty);
  });

  test('“已认识”经 Hub 同步到另一台设备', () async {
    final hub = FakeHub();
    AppState device(String id) {
      final a = AppState.test(content: loadContent(), deviceId: id, httpFactory: hub.client);
      a.settings.setLocal('hub_url', 'hub.test:8790');
      a.settings.setLocal('hub_token', hub.token);
      return a;
    }

    final pc = device('win-pc-0001'), phone = device('and-phone-01');
    pc.docs.setKnown('Albeit', true);
    expect(pc.docs.isKnown('albeit'), isTrue);
    expect(await pc.sync.syncNow(), isTrue);
    expect(await phone.sync.syncNow(), isTrue);
    expect(phone.docs.knownWords(), {'albeit'});
    phone.docs.setKnown('albeit', false);
    await phone.sync.syncNow();
    await pc.sync.syncNow();
    expect(pc.docs.knownWords(), isEmpty);
  });

  testWidgets('精读：生词高亮、悬停显示中文、点开详解、写入 PDF', (tester) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final posted = <Map<String, dynamic>>[];
    http.Client client() => MockClient((req) async {
          final p = req.url.path;
          if (p == '/api/health') return _json({'ok': true, 'name': 'hydrospeak-hub'});
          if (p == '/api/papers/7') return _json({'id': 7, 'title': 'Test paper', 'abstract': 'Abs', 'notes': []});
          if (p == '/api/papers/7/text') {
            return _json({'status': 'ok', 'paras': [
              {'i': 0, 'page': 1, 'kind': 'h', 'text': 'Introduction'},
              {'i': 1, 'page': 1, 'kind': 'p', 'text': para1},
            ]});
          }
          if (p == '/api/papers/7/vocab') return _json({'items': vocabItems, 'level': 2});
          if (p == '/api/papers/7/annotations' && req.method == 'POST') {
            posted.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _json({'added': 5, 'removed': 0, 'pages': [1], 'file': 'paper.pdf', 'backup': r'D:\hub_data\pdf_backup\7\paper.pdf'});
          }
          if (p == '/api/papers/7/annotations') return _json({'count': 0, 'others': 0, 'backup': false});
          return _json({'detail': 'not found $p'}, 404);
        });
    final app = AppState.test(content: loadContent(), httpFactory: client, dictionary: loadDict());
    app.settings.setLocal('hub_url', 'hub.test:8790');
    app.settings.setLocal('hub_token', 'tok');
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: const MaterialApp(home: ReaderPage(paper: {'id': 7, 'title': 'Test paper', 'doi': '10.1/x'})),
    ));
    await tester.pumpAndSettle();
    // 生词按钮上显示数量，段落里有高亮
    expect(find.text('4'), findsOneWidget);
    final rich = tester.widgetList<SelectableText>(find.byType(SelectableText)).firstWhere((w) => w.textSpan != null);
    final spans = <TextSpan>[];
    rich.textSpan!.visitChildren((s) {
      if (s is TextSpan && s.style?.backgroundColor != null) spans.add(s);
      return true;
    });
    expect(spans.map((s) => s.text), ['exacerbate', 'heterogeneity', 'Tibetan Plateau', 'albeit', 'Heterogeneity']);
    // 悬停：显示中文和音标
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    spans.first.onEnter!(const PointerEnterEvent(position: Offset(200, 200)));
    await tester.pump();
    expect(find.text('v. 加剧'), findsOneWidget);
    expect(find.textContaining('/ɪgˈzæsɚˌbeɪt/'), findsWidgets);
    spans.first.onExit!(const PointerExitEvent(position: Offset(200, 200)));
    await tester.pump();
    expect(find.text('v. 加剧'), findsNothing);
    // 点一下：详解面板，标“已认识”后高亮消失
    (spans.first.recognizer as TapGestureRecognizer).onTap!();
    await tester.pumpAndSettle();
    expect(find.text('已认识'), findsOneWidget);
    await tester.tap(find.text('已认识'));
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(app.docs.isKnown('exacerbate'), isTrue);
    expect(find.text('3'), findsOneWidget);
    // 生词面板：写入 PDF（第一次会先确认）
    await tester.tap(find.byIcon(Icons.spellcheck));
    await tester.pumpAndSettle();
    expect(find.textContaining('本篇生词 3 个'), findsOneWidget);
    await tester.tap(find.textContaining('写入 PDF（3）'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '写入'));
    await tester.pumpAndSettle();
    expect(posted.single['items'], hasLength(3));
    expect(posted.single['density'], 'page');
    expect(find.textContaining('已在 1 页写入 5 处标注'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
    app.sync.dispose();
  });
}
