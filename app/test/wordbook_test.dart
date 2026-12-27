// 单词本：内置词表、学新词、标认识、测验，LitDesk 生词表导入（和 Hub 的 Python 实现结果一致），联动文件。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/util.dart';
import 'package:hydrospeak/core/word_quiz.dart';
import 'package:hydrospeak/core/wordbooks.dart';
import 'package:hydrospeak/main.dart';
import 'package:hydrospeak/services/linkhub.dart';
import 'package:hydrospeak/ui/review_page.dart';
import 'package:hydrospeak/ui/today_page.dart';
import 'package:hydrospeak/ui/wordbook/book_page.dart';
import 'package:hydrospeak/ui/wordbook/learn_page.dart';
import 'package:hydrospeak/ui/wordbook/quiz_page.dart';
import 'package:hydrospeak/ui/wordbook/wordbook_home.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

Map<String, dynamic> fixture(String name) =>
    jsonDecode(File('test/fixtures/linkhub_vocab/$name').readAsStringSync()) as Map<String, dynamic>;

/// 单词本相关文档的当前状态：{wordbook: {id: data}, wordbook_word: {id: data}}。
Map<String, dynamic> bookState(AppState app) => {
      for (final coll in [wordbookColl, wordbookWordColl]) coll: {for (final (id, data, _) in app.docs.all(coll)) id: data},
    };

Future<void> phone(WidgetTester tester, AppState app, Widget page) async {
  tester.view.physicalSize = const Size(1080, 2220);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(key: UniqueKey(), home: page)));
  await tester.pumpAndSettle();
}

void main() {
  group('内置单词本', () {
    final c = loadContent();

    test('四本：水文气象核心词汇（默认）在前，每个词都有释义和例句', () {
      final books = c.wordbooks;
      expect(books.map((b) => b.id), ['hydromet-core', 'academic-writing', 'ai-data', 'life-abroad']);
      expect(books.where((b) => b.isDefault).map((b) => b.id), ['hydromet-core']);
      expect(books[0].words.length, greaterThanOrEqualTo(240));
      expect(books[1].words.length, greaterThanOrEqualTo(180));
      expect(books[2].words.length, greaterThanOrEqualTo(80));
      expect(books[3].words.length, greaterThanOrEqualTo(100));
      for (final b in books.take(3)) {
        expect(b.units, isNotEmpty);
        final keys = <String>{};
        for (final w in b.words) {
          expect(keys.add(w.key), isTrue, reason: '${b.id} 里 ${w.w} 重复');
          expect(w.zh, isNotEmpty, reason: w.w);
          expect(w.ex, isNotEmpty, reason: w.w);
          expect(w.exZh, isNotEmpty, reason: w.w);
          expect(w.unit, lessThan(b.units.length), reason: w.w);
          // 例句里一定能找到这个词：例句填空、高亮都靠它（和 tools/build_wordbooks.py 的检查一致）
          expect(findWordSpans(w.ex, w.w), isNotEmpty, reason: '${b.id}：“${w.ex}”里找不到 ${w.w}');
        }
        final withIpa = b.words.where((w) => w.ipa.isNotEmpty).length;
        expect(withIpa / b.words.length, greaterThan(0.9), reason: '${b.id} 大部分词有音标');
      }
      final core = books[0];
      final evap = core.words.firstWhere((w) => w.w == 'evapotranspiration');
      expect(evap.zh, contains('蒸散'));
      expect(evap.ipa, isNotEmpty);
      expect(core.units.first, '降水与大气过程');
      final life = books[3];
      expect(life.units.length, 24);
      expect(life.words.every((w) => w.zh.isNotEmpty), isTrue);
    });

    test('词形和例句：变形、不规则动词、词组中间插词、论文里的写法', () {
      expect(wordForms('drive'), containsAll(['drives', 'driven', 'drove', 'driving']));
      expect(wordForms('study'), containsAll(['studies', 'studied']));
      expect(wordForms('plan'), containsAll(['planned', 'planning']));
      String hit(String s, String w, {List<String> forms = const []}) =>
          findWordSpans(s, w, forms: forms).map((x) => s.substring(x.$1, x.$2)).join('+');
      expect(hit('Runoff was driven by snowmelt.', 'drive'), 'driven');
      expect(hit('We attribute the increase in baseflow to permafrost thaw.', 'attribute to'), 'attribute+to');
      expect(hit('Snow-water equivalent peaked in March.', 'snow water equivalent'), 'Snow-water equivalent', reason: '连字符和空格都认');
      expect(hit('Taliks expanded beneath lakes.', 'talik', forms: ['taliks']), 'Taliks');
      expect(hit('The model was well calibrated.', 'calibrate'), 'calibrated');
      expect(hit('The catchments respond quickly.', 'catchment'), 'catchments');
      expect(hit('No such word here.', 'runoff'), isEmpty);
      expect(clozeOf('Runoff was driven by snowmelt.', 'drive'), 'Runoff was ______ by snowmelt.');
      expect(clozeOf('We attribute the increase to thaw.', 'attribute to'), 'We _________ the increase ____ thaw.');
    });

    test('拼写判对：不分大小写，连字符当空格，接受论文里的写法', () {
      final w = BookWord(w: 'in situ', forms: const ['in-situ']);
      expect(spellingMatches('In situ', w), isTrue);
      expect(spellingMatches('in-situ', w), isTrue);
      expect(spellingMatches(' insitu ', w), isFalse);
      expect(spellingMatches('', w), isFalse);
      expect(spellingMatches('Taliks', BookWord(w: 'talik', forms: const ['taliks'])), isTrue);
      expect(shortZh(r'n. 蒸散发；蒸散\nv. 其他'), '蒸散发');
      expect(shortZh('adj. 季节性的'), '季节性的');
    });
  });

  group('学习进度', () {
    late AppState app;
    setUp(() => app = AppState.test(content: loadContent()));

    test('默认学水文气象核心词汇；学新词建复习卡片，标认识的不再出现；每日计数', () {
      final wb = app.wordbooks;
      expect(wb.current!.id, 'hydromet-core');
      expect(wb.dailyNew, 10);
      final book = wb.current!;
      final first = wb.nextNew(book, 3);
      expect(first.length, 3);
      final id = wb.learn(book, first[0]);
      wb.markKnown(book, first[1]);
      final card = app.study.card(id)!;
      expect(card.back, first[0].w);
      expect(card.kind, 'term');
      expect(card.front, contains(shortZh(first[0].zh)));
      expect(card.note, contains('/${first[0].ipa}/'));
      expect(card.note, contains(first[0].ex));
      expect(card.source['from'], 'wordbook');
      expect(card.source['book'], 'hydromet-core');
      final st = wb.state();
      expect(st.of(first[0]), WordStatus.learning);
      expect(st.of(first[1]), WordStatus.known);
      expect(st.of(first[2]), WordStatus.fresh);
      expect(app.docs.isKnown(first[1].w), isTrue, reason: 'Hub 标生词时跳过');
      expect(wb.nextNew(book, 2).map((w) => w.key), isNot(contains(first[0].key)));
      expect(wb.nextNew(book, 2).first.key, first[2].key);
      expect(wb.learnedToday(), 2);
      expect(wb.leftToday(), 8);
      final pr = wb.progress(book);
      expect(pr.count(WordStatus.learning), 1);
      expect(pr.count(WordStatus.known), 1);
      expect(pr.done, 2);

      // 同一个词在另一本里：进度共用，不重复建卡
      final dup = wb.learn(wb.book('academic-writing')!, BookWord(w: first[0].w.toUpperCase()));
      expect(dup, id);
      // 科研写作那本建的是“词汇”卡
      final aw = wb.book('academic-writing')!;
      final cid = wb.learn(aw, aw.words.first);
      expect(app.study.card(cid)!.kind, aw.words.first.isPhrase ? 'phrase' : 'word');

      wb.setDailyNew(20);
      wb.setCurrent('ai-data');
      expect(wb.current!.id, 'ai-data');
      expect(wb.dailyNew, 20);
      wb.markKnown(book, first[1], known: false);
      expect(wb.state().of(first[1]), WordStatus.fresh);
    });

    test('测验答错：已在复习里的词记一次“忘了”，没学过的不动；答对不影响复习', () {
      final wb = app.wordbooks;
      final book = wb.current!;
      final w = book.words[5];
      expect(wb.missed(w), isFalse);
      final id = wb.learn(book, w);
      expect(wb.missed(w), isTrue);
      final reviews = app.db.select('SELECT rating FROM reviews WHERE card_id = ?', [id]);
      expect(reviews.map((r) => r['rating']), [1]);
      wb.recordQuiz(book.id, 10, 8, ['enToZh']);
      expect(app.docs.records(quizRecord).single['right'], 8);
      expect(const CardInfo('x', 2, 30, 5, 0).mastered, isTrue);
      expect(const CardInfo('x', 2, 10, 5, 0).mastered, isFalse);
      expect(const CardInfo('x', 1, 30, 5, 0).mastered, isFalse);
    });

    test('用论文高频词生成单词本，删除后学过的卡片保留，正在学的换回默认', () {
      final wb = app.wordbooks;
      final id = wb.createBook(title: '我的论文高频词', source: 'corpus', words: [
        BookWord(w: 'runoff', zh: '径流', count: 30),
        BookWord(w: 'active layer', zh: '活动层', kind: 'term', count: 12),
      ]);
      final b = wb.book(id)!;
      expect(b.title, '我的论文高频词');
      expect(b.source, 'corpus');
      expect(b.sourceLabel, '我的论文高频词');
      expect(b.words.map((w) => w.w), ['runoff', 'active layer']);
      wb.setCurrent(id);
      final cid = wb.learn(b, b.words[1]);
      expect(app.study.card(cid)!.kind, 'term');
      wb.deleteBook(id);
      expect(wb.book(id), isNull);
      expect(wb.current!.id, 'hydromet-core');
      expect(app.study.card(cid), isNotNull);
      expect(app.db.select("SELECT count(*) AS n FROM docs WHERE coll = 'wordbook_word' AND deleted = 0").first['n'], 0);
    });
  });

  group('LitDesk 生词表', () {
    test('导入结果和 Hub（hub/hydrospeak_hub/linkhub.py）一致：按 list_id 更新同一本，已有的词合并释义和例句', () {
      final app = AppState.test(content: loadContent());
      final expected = fixture('expected.json');
      final id = app.wordbooks.importVocab(fixture('item1.json'));
      expect(id, 'litdesk:paper-12');
      expect(bookState(app), expected['after_item1']);
      final events = app.log.unpushedCount;
      app.wordbooks.importVocab(fixture('item1.json'));
      expect(app.log.unpushedCount, events, reason: '同一条再导入一次，没有变化就不写');
      app.wordbooks.importVocab(fixture('item2.json'));
      expect(bookState(app), expected['after_item2']);
      expect(app.wordbooks.importVocab(fixture('item3_nolistid.json')), startsWith('litdesk:list-'));
      expect(bookState(app), expected['after_item3']);

      final b = app.wordbooks.book('litdesk:paper-12')!;
      expect(b.title, 'Yang 2021 冻土退化与冬季基流');
      expect(b.sourceLabel, '来自 LitDesk');
      expect(b.refs.length, 2);
      expect(b.words.map((w) => w.key), ['talik', 'attribute to', 'recession', 'suprapermafrost water'], reason: '按第一次出现的顺序');
      final talik = b.words.first;
      expect(talik.allExamples.length, 3);
      expect(talik.allExamples.first.citation, 'Walvoord 2016 · 第 2 页');
      expect(findWordSpans(talik.ex, talik.w, forms: talik.forms), isNotEmpty);
      // 学 LitDesk 的词：建“术语”卡，出处带文献
      final cid = app.wordbooks.learn(b, talik);
      expect(app.study.card(cid)!.kind, 'term');
      expect(asMap(app.study.card(cid)!.source['paper'])['first_author'], 'Walvoord');
    });

    test('测验题：每种题型都能出，选择题有 4 个不同选项、答案对得上', () {
      final c = loadContent();
      final book = c.wordbooks.first;
      final rng = Random(7);
      for (final m in QuizMode.values) {
        final qs = buildQuiz(book.words, book.words, mode: m, count: 12, random: rng);
        expect(qs.length, 12, reason: m.name);
        for (final q in qs) {
          if (m != QuizMode.mixed) expect(q.mode, m);
          if (q.isChoice) {
            expect(q.options.length, 4);
            expect(q.options.toSet().length, 4);
            expect(q.check(q.answer), isTrue);
            expect(q.check((q.answer + 1) % 4), isFalse);
          } else {
            expect(q.check(q.word.w.toUpperCase()), isTrue);
            expect(q.check('${q.word.w}x'), isFalse);
          }
          if (q.mode == QuizMode.cloze) expect(q.prompt, contains('____'));
          if (q.mode == QuizMode.zhToEn) expect(q.options[q.answer], q.word.w);
        }
      }
      expect(buildQuiz(book.words.take(2).toList(), book.words.take(2).toList(), mode: QuizMode.enToZh), isEmpty,
          reason: '不够 4 个词出不了选择题');
      expect(buildQuiz(book.words.take(2).toList(), book.words.take(2).toList(), mode: QuizMode.mixed).length, 2,
          reason: '混合时换成拼写题');
    });
  });

  group('联动文件', () {
    late Directory tmp;
    late AppState app;
    late String hubDir;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('hs_wb');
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

    test('收件箱里的 vocab 建成单词本，空表移到 failed；words.json 写认识和在学的词；活动记一条 words', () {
      final hub = app.linkhub;
      final inbox = hubFile('inbox/hydrospeak/001.json')..parent.createSync(recursive: true);
      inbox.writeAsStringSync(jsonEncode(fixture('item1.json')));
      hubFile('inbox/hydrospeak/002.json').writeAsStringSync(jsonEncode({
        ...fixture('item2.json'),
        'extra': {'list_id': 'empty', 'items': <Object>[]},
      }));
      hub.tick();
      expect(app.wordbooks.book('litdesk:paper-12'), isNotNull);
      expect(hub.lastVocab, ('litdesk:paper-12', 'Yang 2021 冻土退化与冬季基流', 6));
      expect(hubFile('inbox/hydrospeak/done/001.json').existsSync(), isTrue);
      expect(hubFile('inbox/hydrospeak/failed/002.error.txt').readAsStringSync(), '生词表是空的');

      final b = app.wordbooks.book('litdesk:paper-12')!;
      app.wordbooks.learn(b, b.words.first);
      app.wordbooks.markKnown(b, b.words[2]);
      app.study.addCard(kind: 'sentence', front: '', back: 'A sentence that is not a word.');
      expect(hub.writeWords(), isTrue);
      final words = readJson('hydrospeak/words.json');
      expect(words['format'], 'hydrospeak-words');
      expect(words['known'], ['recession']);
      expect(words['learning'], ['talik']);
      expect(hub.writeWords(), isFalse, reason: '没变化不重写');

      final now = DateTime.now();
      hub.writeActivity(now: now);
      final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
      final today = dayKey(now);
      final items = {
        for (final x in asList(asMap(readJson('activity/hydrospeak/$month.json')['days'])[today])) asStr(asMap(x)['id']): asMap(x),
      };
      expect(items['words-$today']!['kind'], 'words');
      expect(items['words-$today']!['count'], 2);
      expect(items['words-$today']!['title'], '单词本学新词 1 个，标认识 1 个');
      expect(items['words-$today']!['detail'], 'Yang 2021 冻土退化与冬季基流');
      expect(items['sentence-$today']!['count'], 1, reason: '单词本建的卡片不算句子本');
    });

    test('链接 hydrospeak://wordbook 和发给 ReviewMe 的本周计划', () {
      expect(LinkHubService.parseLink('hydrospeak://wordbook'), const LinkTarget('wordbook'));
      expect(LinkHubService.parseLink('hydrospeak://wordbook?list=paper-12&from=litdesk'),
          const LinkTarget('wordbook', book: 'litdesk:paper-12'));
      expect(LinkHubService.parseLink('hydrospeak://wordbook?list=compare-3'), const LinkTarget('wordbook', book: 'litdesk:compare-3'));
      expect(LinkHubService.parseLink('hydrospeak://wordbook?book=hydromet-core'), const LinkTarget('wordbook', book: 'hydromet-core'));

      final now = DateTime(2026, 12, 9, 10); // 周三
      final id = app.linkhub.sendWeeklyWordPlan(app.wordbooks.current!, now: now);
      final f = Directory(p.join(hubDir, 'inbox', 'reviewme')).listSync().whereType<File>().single;
      final item = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      expect(item['id'], id);
      expect(item['format'], 'linkhub-item');
      expect(item['from'], 'hydrospeak');
      expect(item['to'], 'reviewme');
      expect(item['kind'], 'task');
      expect(item['title'], '本周单词本学 50 个新词（水文气象核心词汇）');
      expect(asMap(item['extra']), {'due': '2026-12-13', 'period': 'week', 'goal': '专业英语'});
      expect(item['link'], 'hydrospeak://wordbook?book=hydromet-core');
    });
  });

  group('界面（手机宽度）', () {
    testWidgets('单词本首页：正在学的那本、每日新词、全部单词本', (tester) async {
      final app = AppState.test(content: loadContent());
      app.wordbooks.importVocab(fixture('item1.json'));
      await phone(tester, app, const WordBookHomePage());
      expect(find.text('正在学：水文气象核心词汇'), findsOneWidget);
      expect(find.text('今天学了 0 / 10 个新词'), findsOneWidget);
      await tester.tap(find.text('15 个'));
      await tester.pumpAndSettle();
      expect(app.wordbooks.dailyNew, 15);
      await tester.scrollUntilVisible(find.text('Yang 2021 冻土退化与冬季基流'), 200);
      expect(find.text('Yang 2021 冻土退化与冬季基流'), findsOneWidget);
      await tester.tap(find.text('Yang 2021 冻土退化与冬季基流'));
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsOneWidget);
      expect(find.textContaining('talik  /ˈtɑːlɪk/'), findsOneWidget);
      await tester.tap(find.textContaining('talik  /ˈtɑːlɪk/'));
      await tester.pumpAndSettle();
      expect(find.text('学这个词（加入复习）'), findsOneWidget);
      expect(find.textContaining('Open taliks connect'), findsOneWidget);
      await tester.tap(find.text('学这个词（加入复习）'));
      await tester.pumpAndSettle();
      expect(app.wordbooks.state().of(app.wordbooks.book('litdesk:paper-12')!.words.first), WordStatus.learning);
    });

    testWidgets('学新词：一个个看，认识的跳过，学完当场小测，最后汇总', (tester) async {
      final app = AppState.test(content: loadContent());
      await phone(tester, app, const LearnSessionPage(bookId: 'hydromet-core', count: 3));
      final words = app.wordbooks.book('hydromet-core')!.words;
      expect(find.text('学新词 1 / 3'), findsOneWidget);
      expect(find.text(words[0].w), findsOneWidget);
      await tester.tap(find.text('学这个词'));
      await tester.pumpAndSettle();
      expect(find.text(words[1].w), findsOneWidget);
      await tester.tap(find.text('认识，跳过'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('学这个词'));
      await tester.pumpAndSettle();
      expect(find.textContaining('小测'), findsWidgets);
      // 两道小测：选择题点正确答案，拼写题输入正确拼写
      for (var k = 0; k < 2; k++) {
        final view = tester.widget<QuestionView>(find.byType(QuestionView));
        final q = view.question;
        if (q.isChoice) {
          await tester.tap(find.text(q.options[q.answer]));
        } else {
          await tester.enterText(find.byType(TextField), q.word.w);
          await tester.tap(find.text('提交'));
        }
        await tester.pumpAndSettle();
        expect(find.text('答对了'), findsOneWidget);
        await tester.tap(find.text('下一题'));
        await tester.pumpAndSettle();
      }
      expect(find.text('学了 2 个新词，1 个标为认识'), findsOneWidget);
      expect(find.text('当场小测对了 2 / 2 题。'), findsOneWidget);
      expect(app.wordbooks.learnedToday(), 3);
      expect(app.study.cardCount, 2);
    });

    testWidgets('测验：答错的词记一次“忘了”，汇总里能把没学过的错词加入复习', (tester) async {
      final app = AppState.test(content: loadContent());
      final book = app.wordbooks.book('hydromet-core')!;
      final pool = book.words.take(4).toList();
      app.wordbooks.learn(book, pool[0]);
      await phone(tester, app, QuizPage(bookId: book.id, mode: QuizMode.enToZh, words: pool));
      var wrong = 0;
      for (var k = 0; k < 4; k++) {
        final q = tester.widget<QuestionView>(find.byType(QuestionView)).question;
        final miss = q.word.key == pool[0].key || q.word.key == pool[1].key;
        await tester.tap(find.text(q.options[miss ? (q.answer + 1) % 4 : q.answer]));
        await tester.pumpAndSettle();
        if (miss) {
          wrong++;
          expect(find.text('答错了'), findsOneWidget);
        }
        await tester.tap(find.text('下一题'));
        await tester.pumpAndSettle();
      }
      expect(wrong, 2);
      expect(find.text('答对 2 / 4'), findsOneWidget);
      final rid = app.study.allCards().single.id;
      expect(app.db.select('SELECT rating FROM reviews WHERE card_id = ?', [rid]).map((r) => r['rating']), [1]);
      expect(find.text('加入复习'), findsOneWidget, reason: '没学过的错词可以直接加入复习');
      await tester.tap(find.text('加入复习'));
      await tester.pumpAndSettle();
      expect(app.study.cardCount, 2);
      expect(find.text('错词再测一遍'), findsOneWidget);
      expect(app.docs.records(quizRecord).single['n'], 4);
    });

    testWidgets('测验设置页和单词表筛选不溢出', (tester) async {
      final app = AppState.test(content: loadContent());
      await phone(tester, app, const QuizPage());
      expect(find.text('看英文选中文'), findsOneWidget);
      await tester.tap(find.text('开始'));
      await tester.pumpAndSettle();
      expect(find.byType(QuestionView), findsOneWidget, reason: '学过的词不到 4 个时从整本出题');
      await phone(tester, app, const BookPage(bookId: 'academic-writing'));
      await tester.tap(find.text('未学 184').first, warnIfMissed: false);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'robust');
      await tester.pumpAndSettle();
      expect(find.textContaining('robust  /roʊˈbʌst/'), findsOneWidget);
      expect(find.textContaining('robustness  /'), findsOneWidget);
    });

    testWidgets('今日页和复习页有单词本入口；点 hydrospeak://wordbook 打开那本', (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final app = AppState.test(content: loadContent());
      // The Today card only displays imports from the past three days.
      app.wordbooks.importVocab({
        ...fixture('item1.json'),
        'created': DateTime.now().toUtc().toIso8601String(),
      });
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const HydroSpeakApp()));
      await tester.pumpAndSettle();
      expect(find.byType(TodayPage), findsOneWidget);
      await tester.scrollUntilVisible(find.text('单词本：今天还可以学 10 个新词'), 200);
      expect(find.textContaining('新收到生词表《Yang 2021 冻土退化与冬季基流》'), findsOneWidget);
      app.linkhub.handleLink('hydrospeak://wordbook?list=paper-12&from=litdesk');
      await tester.pumpAndSettle();
      expect(find.byType(BookPage), findsOneWidget);
      expect(find.textContaining('recession'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(WordBookHomePage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('复习').last);
      await tester.pumpAndSettle();
      expect(find.byType(ReviewPage), findsOneWidget);
      expect(find.text('单词本：水文气象核心词汇'), findsOneWidget);
    });
  });
}
