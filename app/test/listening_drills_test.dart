import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/numbers.dart';
import 'package:hydrospeak/ui/listen/dictation_pages.dart';
import 'package:hydrospeak/ui/listen/listening_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

Future<void> phone(WidgetTester tester, AppState app, Widget page) async {
  tester.view.physicalSize = const Size(1080, 2220);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(key: UniqueKey(), home: page)));
  await tester.pumpAndSettle();
}

/// 测试里没有朗读服务，每次朗读失败会弹提示条：等它消失。
Future<void> waitSnack(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
  await tester.pumpAndSettle();
}

Future<void> tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  group('数字读法', () {
    test('整数、小数、年份、年代', () {
      expect(intWords(0), 'zero');
      expect(intWords(15), 'fifteen');
      expect(intWords(1465), 'one thousand four hundred sixty-five');
      expect(intWords(23800), 'twenty-three thousand eight hundred');
      expect(intWords(1000000), 'one million');
      expect(intWords(2300400), 'two million three hundred thousand four hundred');
      expect(decimalWords('0.05'), 'zero point zero five');
      expect(decimalWords('-2.5'), 'minus two point five');
      expect(decimalWords('12'), 'twelve');
      expect(yearWords(1998), 'nineteen ninety-eight');
      expect(yearWords(1905), 'nineteen oh five');
      expect(yearWords(1900), 'nineteen hundred');
      expect(yearWords(2005), 'two thousand five');
      expect(yearWords(2023), 'twenty twenty-three');
      expect(decadeWords(1990), 'the nineteen nineties');
      expect(decadeWords(1950), 'the nineteen fifties');
      expect(decadeWords(2010), 'the twenty-tens');
      expect(decadeWords(2020), 'the twenty-twenties');
      expect(decadeWords(2000), 'the two thousands');
      expect(withCommas(1465), '1,465');
      expect(withCommas(980000), '980,000');
      expect(superscript(-4), '⁻⁴');
    });

    test('听写答案的各种写法都认', () {
      expect(parseNumbers('3x10^-4').single, closeTo(3e-4, 1e-12));
      expect(parseNumbers('3e-4').single, closeTo(3e-4, 1e-12));
      expect(parseNumbers('3 × 10⁻⁴').single, closeTo(3e-4, 1e-12));
      expect(parseNumbers('1.2*10^6').single, 1.2e6);
      expect(parseNumbers('1980-2020'), [1980, 2020]);
      expect(parseNumbers('1980 – 2020'), [1980, 2020]);
      expect(parseNumbers('−2.5 °C'), [-2.5]);
      expect(parseNumbers('-12'), [-12]);
      expect(parseNumbers('1,465 km²'), [1465]);
      expect(parseNumbers('5,750 m a.s.l.'), [5750], reason: 'm 是米，不是百万');
      expect(parseNumbers('2.3 million'), [2.3e6]);
      expect(parseNumbers('1.4 billion'), [1.4e9]);
      expect(parseNumbers('2/3'), [2, 3]);
      expect(parseNumbers('.05'), [0.05]);
      expect(parseNumbers('r = 0.72'), [0.72]);
      expect(parseNumbers('the 1990s'), [1990]);
      expect(parseNumbers('450 m³/s'), [450]);
      expect(parseNumbers('no numbers'), isEmpty);
      expect(numbersMatch([3.2], '3.20 mm'), isTrue);
      expect(numbersMatch([3.2], '3.12'), isFalse);
      expect(numbersMatch([1980, 2020], '1980 to 2020'), isTrue);
      expect(numbersMatch([1980, 2020], '1980'), isFalse);
      expect(numbersMatch([-2.5], '2.5'), isFalse, reason: '零下必须听出来');
    });

    test('出题：每道题的写法都能被自己的答案认出；难度和句子模式', () {
      final d = NumberDrill(Random(3));
      for (final level in [1, 2, 3]) {
        final allowed = [for (var l = 1; l <= level; l++) ...NumberDrill.kindsByLevel[l]!];
        for (final it in d.session(level: level, n: 60)) {
          expect(allowed, contains(it.kind));
          expect(numbersMatch(it.values, it.display), isTrue, reason: '${it.kind} ${it.display}');
          expect(it.spoken, isNot(matches(RegExp(r'\d'))), reason: '读法里不能有阿拉伯数字：${it.spoken}');
          expect(it.audio, it.spoken);
        }
      }
      final s = NumberDrill(Random(5)).session(level: 3, n: 30, sentences: true);
      for (final it in s) {
        expect(it.sentence, contains(it.spoken));
        expect(it.audio, it.sentence);
      }
      for (final k in NumberDrill.kindsByLevel.values.expand((e) => e)) {
        expect(numberFrames[k], isNotNull, reason: k);
      }
      final a = NumberDrill(Random(9)).session(level: 2).map((e) => e.display).toList();
      final b = NumberDrill(Random(9)).session(level: 2).map((e) => e.display).toList();
      expect(a, b, reason: '同一个随机种子出同样的题');
    });

    test('论文里挑听写句子：长度合适，不要引用和图表', () {
      final s = dictationSentences([
        'Permafrost thaw has changed the timing of river flow in many cold regions. '
            'As shown in Fig. 3, the peak shifted by two weeks. '
            'This agrees with Smith et al. (2020) and other studies of the plateau. '
            'Short one. '
            'We therefore argue that ground ice should be represented explicitly in hydrological models used for projections.',
      ]);
      expect(s, [
        'Permafrost thaw has changed the timing of river flow in many cold regions.',
        'We therefore argue that ground ice should be represented explicitly in hydrological models used for projections.',
      ]);
    });
  });

  testWidgets('数字听力：听写对答案，听错的加入复习', (tester) async {
    final app = AppState.test(content: loadContent());
    final expected = NumberDrill(Random(11)).session(level: 1, n: 10, sentences: true);
    await phone(tester, app, NumbersDrillPage(random: Random(11)));
    await waitSnack(tester);
    expect(find.text('第 1 / 10 题'), findsOneWidget);
    for (var i = 0; i < 10; i++) {
      final it = expected[i];
      await tester.enterText(find.byType(TextField), i.isEven ? it.display : '0.123');
      await tapVisible(tester, find.text('对答案'));
      expect(find.byIcon(i.isEven ? Icons.check_circle : Icons.cancel), findsOneWidget, reason: it.display);
      expect(find.text('读作：${it.spoken}'), findsOneWidget);
      await tapVisible(tester, find.text(i == 9 ? '看结果' : '下一题'));
      await waitSnack(tester);
    }
    expect(find.text('听对 5 / 10'), findsOneWidget);
    await tapVisible(tester, find.text('把听错的加入复习（练怎么说）'));
    final cards = app.study.allCards(kinds: const ['phrase']);
    expect(cards, hasLength(5));
    expect(cards.map((c) => c.front).toSet(), {for (var i = 1; i < 10; i += 2) expected[i].display});
    expect(app.docs.records('numbers').single, containsPair('ok', 5));
  });

  testWidgets('句子听写：按词批改，算平均', (tester) async {
    final app = AppState.test(content: loadContent());
    const sentences = [
      'Permafrost thaw has changed the timing of river flow.',
      'Ground ice should be represented explicitly in models.',
    ];
    await phone(tester, app, SentenceDictationPage(sentences: sentences, title: '本篇句子听写', random: Random(1)));
    await waitSnack(tester);
    expect(find.textContaining('第 1 / 2 句'), findsOneWidget);
    final order = [...sentences]..shuffle(Random(1)); // 和页面里同样的随机顺序
    // 第一句写对，第二句漏掉两个词
    await tester.enterText(find.byType(TextField), order[0].toLowerCase());
    await tapVisible(tester, find.text('批改'));
    expect(find.text('听对 100%'), findsOneWidget);
    expect(find.text(order[0]), findsOneWidget, reason: '批改后显示原句');
    await tapVisible(tester, find.text('下一句'));
    await waitSnack(tester);
    final words = order[1].replaceAll('.', '').split(' ');
    await tester.enterText(find.byType(TextField), [...words.take(2), ...words.skip(4)].join(' '));
    await tapVisible(tester, find.text('批改'));
    final pct = ((words.length - 2) / words.length * 100).round();
    expect(find.text('听对 $pct%'), findsOneWidget);
    await tapVisible(tester, find.text('看结果'));
    expect(find.text('平均听对 ${((1 + (words.length - 2) / words.length) / 2 * 100).round()}%'), findsOneWidget);
    expect(app.docs.records('dictation').map((r) => r['src']).toSet(), {'paper'});
  });

  testWidgets('听力页有数字听力和句子听写', (tester) async {
    final app = AppState.test(content: loadContent());
    await phone(tester, app, const ListeningPage());
    expect(find.text('数字听力'), findsOneWidget);
    expect(find.text('句子听写'), findsOneWidget);
    await tester.tap(find.text('句子听写'));
    await tester.pumpAndSettle();
    expect(find.textContaining('句子本还是空的'), findsOneWidget);
  });
}
