import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/util.dart';
import 'package:hydrospeak/main.dart';
import 'package:hydrospeak/services/linkhub.dart';
import 'package:hydrospeak/ui/read/reader_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

/// 联动 LitDesk、ResearchNote、ReviewMe（docs/LINKAGE.md）。
void main() {
  late Directory tmp;
  late AppState app;
  late String hubDir;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hs_link');
    app = AppState.test(content: loadContent());
    hubDir = p.join(tmp.path, 'LinkHub');
    app.settings.setLocal('linkage_enabled', true);
    app.settings.setLocal('linkage_dir', hubDir);
  });
  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  File hubFile(String rel) => File(p.joinAll([hubDir, ...rel.split('/')]));
  Map<String, dynamic> readJson(String rel) => jsonDecode(hubFile(rel).readAsStringSync()) as Map<String, dynamic>;
  void writeItem(String name, Map<String, dynamic> item) {
    final f = hubFile('inbox/hydrospeak/$name');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(jsonEncode(item));
  }

  Map<String, dynamic> sentenceItem(String text, {Map<String, dynamic> extra = const {}}) => {
        'format': 'linkhub-item',
        'version': 1,
        'id': shortHash(text).substring(0, 12),
        'from': 'litdesk',
        'to': 'hydrospeak',
        'created': '2026-12-11T10:00:00+08:00',
        'kind': 'sentence',
        'title': 'Permafrost degradation and winter baseflow',
        'text': text,
        'refs': [
          {'doi': '10.1000/pf', 'enl_id': 12, 'title': 'Permafrost degradation and winter baseflow', 'first_author': 'Yang', 'year': 2021},
        ],
        'link': 'litdesk://paper?enl=12',
        'extra': {'section': 'Results', ...extra},
      };

  test('登记：apps/hydrospeak.json 写明接收 sentence、vocab 和链接 scheme', () {
    app.linkhub.tick();
    final reg = readJson('apps/hydrospeak.json');
    expect(reg['format'], 'linkhub-app');
    expect(reg['app_version'], AppState.version);
    expect(reg['scheme'], 'hydrospeak');
    expect(reg['accepts'], ['sentence', 'vocab']);
    expect(app.linkhub.apps().keys, contains('hydrospeak'));
  });

  test('收件箱：LitDesk 的原句进句子本，出处写进备注，没中文的用大模型补；同一句不重复；坏文件移到 failed', () async {
    final hub = app.linkhub;
    final asked = <String>[];
    hub.translate = (en) async {
      asked.add(en);
      return '冻土退化使冬季基流增加。';
    };
    const s1 = 'Permafrost degradation has increased winter baseflow across the basin.';
    writeItem('001.json', sentenceItem(s1, extra: {'note': '因果句式'}));
    writeItem('002.json', sentenceItem('Snow cover declined by 5% per decade.', extra: {'translation': '积雪每十年减少 5%。'}));
    writeItem('003.json', sentenceItem(s1));
    writeItem('004.json', {...sentenceItem('x'), 'kind': 'note'});
    writeItem('005.json', {'format': 'something-else'});
    hubFile('inbox/hydrospeak/006.json').writeAsStringSync('{not json');

    expect(hub.importInbox(), 3);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final cards = app.study.allCards(kinds: const ['sentence']);
    expect(cards.length, 2, reason: '同一句只加一次');
    final c1 = cards.firstWhere((c) => c.back == s1);
    expect(c1.front, '冻土退化使冬季基流增加。');
    expect(c1.note, 'Yang 2021 · Results · 因果句式');
    expect(c1.source['from'], 'litdesk');
    expect(asMap(c1.source['paper'])['doi'], '10.1000/pf');
    expect(c1.source['link'], 'litdesk://paper?enl=12');
    final c2 = cards.firstWhere((c) => c.back.startsWith('Snow cover'));
    expect(c2.front, '积雪每十年减少 5%。');
    expect(asked, [s1], reason: '自带中文的不再翻译');

    expect(hubFile('inbox/hydrospeak/001.json').existsSync(), isFalse);
    expect(hubFile('inbox/hydrospeak/done/001.json').existsSync(), isTrue);
    for (final bad in ['004', '005', '006']) {
      expect(hubFile('inbox/hydrospeak/failed/$bad.json').existsSync(), isTrue, reason: bad);
      expect(hubFile('inbox/hydrospeak/failed/$bad.error.txt').existsSync(), isTrue, reason: bad);
    }
    expect(hubFile('inbox/hydrospeak/failed/004.error.txt').readAsStringSync(), contains('不接收 note'));
    expect(hub.importInbox(), 0);
  });

  test('活动记录：每天每类练习一条、句子本新增和复习各一条，重写按 id 合并，没变化不重写', () {
    final hub = app.linkhub;
    app.study.logPractice('speak', 600, items: 3);
    app.study.logPractice('speak', 300);
    app.study.logPractice('read', 1200, items: 5);
    final id = app.study.addCard(kind: 'sentence', front: '中文', back: 'An English sentence about runoff.');
    app.study.addCard(kind: 'word', front: '径流', back: 'runoff');
    app.study.review(id, 3);
    final now = DateTime.now();
    expect(hub.writeActivity(now: now), greaterThanOrEqualTo(1));
    final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final doc = readJson('activity/hydrospeak/$month.json');
    expect(doc['format'], 'linkhub-activity');
    expect(doc['app'], 'hydrospeak');
    final today = dayKey(now);
    final items = {for (final x in asList(asMap(doc['days'])[today])) asStr(asMap(x)['id']): asMap(x)};
    expect(items['practice-$today-speak']!['minutes'], 15);
    expect(items['practice-$today-speak']!['detail'], '口语');
    expect(items['practice-$today-speak']!['count'], 3);
    expect(items['practice-$today-read']!['minutes'], 20);
    expect(items['sentence-$today']!['count'], 1, reason: '单词卡不算句子本');
    expect(items['sentence-$today']!['link'], 'hydrospeak://sentences');
    expect(items['review-$today']!['count'], 1);
    expect(asStr(items['review-$today']!['time']), startsWith(today));
    expect(hub.writeActivity(now: now), 0, reason: '没变化不重写');
    app.study.logPractice('listen', 120);
    expect(hub.writeActivity(now: now), 1);
  });

  test('链接：解析 hydrospeak://，按记录号、DOI、标题找 EndNote 文献；LitDesk 登记后给出 LitDesk 链接', () {
    expect(LinkHubService.parseLink('hydrospeak://sentences'), const LinkTarget('sentences'));
    expect(LinkHubService.parseLink('hydrospeak://paper?enl=12'), const LinkTarget('paper', enlId: 12));
    expect(LinkHubService.parseLink('hydrospeak://paper?doi=https%3A%2F%2Fdoi.org%2F10.1000%2FPF'),
        const LinkTarget('paper', doi: '10.1000/pf'));
    expect(LinkHubService.parseLink('hydrospeak://paper'), isNull);
    expect(LinkHubService.parseLink('litdesk://paper?enl=12'), isNull);
    expect(LinkHubService.parseLink('hydrospeak://unknown'), isNull);

    final papers = [
      {'id': 7, 'doi': '', 'title': 'Glacier mass balance in the Himalaya'},
      {'id': 12, 'doi': '10.1000/PF', 'title': 'Permafrost degradation and winter baseflow'},
    ];
    expect(LinkHubService.pickPaper(papers, const LinkTarget('paper', enlId: 12))!['id'], 12);
    expect(LinkHubService.pickPaper(papers, const LinkTarget('paper', enlId: 99, doi: '10.1000/pf'))!['id'], 12);
    expect(LinkHubService.pickPaper(papers, const LinkTarget('paper', title: 'Glacier mass balance in the Himalaya.'))!['id'], 7);
    expect(LinkHubService.pickPaper(papers, const LinkTarget('paper', enlId: 99)), isNull);

    final hub = app.linkhub;
    final paper = {'id': 12, 'doi': '10.1000/PF', 'title': 'x'};
    hub.tick();
    expect(hub.litDeskLink(paper), isNull, reason: 'LitDesk 还没登记');
    hubFile('apps/litdesk.json').writeAsStringSync(jsonEncode({'format': 'linkhub-app', 'version': 1, 'app': 'litdesk', 'app_version': '2.0.0'}));
    hub.tick();
    expect(hub.litDeskLink(paper), 'litdesk://paper?enl=12&doi=10.1000%2Fpf');
  });

  test('被链接启动：外壳还没监听时收到的链接先存着，外壳启动后取走', () async {
    final hub = app.linkhub;
    hub.handleLink('hydrospeak://sentences');
    hub.handleLink('not a link');
    expect(hub.takePending(), const LinkTarget('sentences'));
    expect(hub.takePending(), isNull);
  });

  testWidgets('点 hydrospeak://sentences 打开句子本；没设 Hub 时 paper 链接切到精读并提示', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final a = AppState.test(content: loadContent());
    a.study.addCard(kind: 'sentence', front: '冻土退化', back: 'Permafrost degradation is accelerating.');
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: a, child: const HydroSpeakApp()));
    await tester.pumpAndSettle();
    a.linkhub.handleLink('hydrospeak://sentences');
    await tester.pumpAndSettle();
    expect(find.text('句子本'), findsWidgets);
    expect(find.text('Permafrost degradation is accelerating.'), findsOneWidget);
    a.linkhub.handleLink('hydrospeak://paper?enl=12');
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有设置 Hub'), findsWidgets);
    expect(find.text('精读论文'), findsOneWidget);
  });

  testWidgets('点 hydrospeak://paper?doi=… 在 Hub 的 EndNote 文献里找到这篇并打开精读', (tester) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    http.Response json(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status,
        headers: {'content-type': 'application/json; charset=utf-8'});
    http.Client client() => MockClient((req) async {
          final path = req.url.path;
          if (path == '/api/health') return json({'ok': true, 'name': 'hydrospeak-hub'});
          if (path == '/api/papers') {
            return json({
              'papers': [
                {'id': 7, 'title': 'Glacier mass balance in the Himalaya', 'doi': '', 'has_pdf': true},
                {'id': 12, 'title': 'Permafrost degradation and winter baseflow', 'doi': '10.1000/PF', 'has_pdf': true},
                {'id': 13, 'title': 'A paper without PDF', 'doi': '10.1000/nopdf', 'has_pdf': false},
              ],
            });
          }
          if (path == '/api/papers/12') return json({'id': 12, 'title': 'Permafrost degradation and winter baseflow', 'abstract': '', 'notes': []});
          if (path == '/api/papers/12/text') {
            return json({'status': 'ok', 'paras': [
              {'i': 0, 'page': 1, 'kind': 'p', 'text': 'Permafrost degradation has increased winter baseflow.'},
            ]});
          }
          if (path == '/api/papers/12/vocab') return json({'items': [], 'level': 2});
          if (path == '/api/papers/12/annotations') return json({'count': 0, 'others': 0, 'backup': false});
          return json({'detail': 'not found $path'}, 404);
        });
    final a = AppState.test(content: loadContent(), httpFactory: client);
    a.settings.setLocal('hub_url', 'hub.test:8790');
    a.settings.setLocal('hub_token', 'tok');
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: a, child: const HydroSpeakApp()));
    await tester.pumpAndSettle();
    a.linkhub.handleLink('hydrospeak://paper?doi=10.1000%2Fpf&enl=999');
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).paper['id'], 12);
    expect(find.textContaining('Permafrost degradation has increased winter baseflow.'), findsWidgets);

    a.linkhub.handleLink('hydrospeak://paper?doi=10.1000%2Fnopdf');
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.text('这篇在 EndNote 里没有 PDF 附件'), findsOneWidget);
    // 卸载页面后释放未到期的延迟任务。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    a.sync.dispose();
  });
}
