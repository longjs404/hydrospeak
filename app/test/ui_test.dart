import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/content.dart';
import 'package:hydrospeak/main.dart';
import 'package:hydrospeak/ui/review_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

Content loadContent() => Content.fromJson(
      glossary: File('assets/content/glossary.json').readAsStringSync(),
      scenarios: File('assets/content/scenarios.json').readAsStringSync(),
      drills: File('assets/content/drills.json').readAsStringSync(),
      wordbooks: File('assets/content/wordbooks.json').readAsStringSync(),
      lifeVocab: File('assets/content/life_vocab.json').readAsStringSync(),
    );

Future<AppState> pumpApp(WidgetTester tester, {Size size = const Size(420, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final app = AppState.test(content: loadContent());
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const HydroSpeakApp()));
  await tester.pumpAndSettle();
  return app;
}

void main() {
  test('内置内容可以解析', () {
    final c = loadContent();
    expect(c.glossary.length, greaterThan(400));
    expect(c.glossary.lookup('basins')!.zh, '流域');
    expect(c.glossary.lookup('Active Layer')!.zh, '活动层');
    expect(c.glossary.findIn('Permafrost degradation increases winter baseflow in the basin.').map((e) => e.zh),
        containsAll(['冻土退化', '基流', '流域']));
    expect(c.groups.map((g) => g.id), containsAll(['interview', 'talk', 'smalltalk', 'postdoc', 'life']));
    for (final s in c.scenarios) {
      expect(s.title, isNotEmpty);
      expect(s.role, isNotEmpty);
      expect(c.groups.any((g) => g.id == s.group), isTrue, reason: s.id);
    }
    expect(c.drills.firstWhere((d) => d.id == 'numbers').items.first.display, 'R² = 0.85');
  });

  testWidgets('手机尺寸：六个页面都能打开', (tester) async {
    final app = await pumpApp(tester);
    expect(find.textContaining('今天已练'), findsOneWidget);
    for (final label in ['复习', '精读', '口语', '进度', '设置', '今日']) {
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: label);
    }
    expect(app.study.cardCount, 0);
  });

  testWidgets('电脑尺寸：侧边导航', (tester) async {
    await pumpApp(tester, size: const Size(1280, 800));
    expect(find.byType(NavigationRail), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('设置')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Hub 地址'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Azure 语音'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Azure 语音'), findsOneWidget);
  });

  testWidgets('复习一轮：看答案、自评、完成', (tester) async {
    final app = await pumpApp(tester);
    app.study.addCard(kind: 'term', front: '蒸散发', back: 'evapotranspiration', note: '/ɪˌvæpoʊˌtrænspəˈreɪʃən/');
    app.study.addCard(kind: 'phrase', front: '活动层厚度', back: 'active layer thickness');
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('复习')));
    await tester.pumpAndSettle();
    expect(find.text('今天待复习 2 张'), findsOneWidget);
    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();
    expect(find.byType(ReviewSessionPage), findsOneWidget);
    expect(find.text('蒸散发'), findsOneWidget);
    await tester.tap(find.text('看答案'));
    await tester.pumpAndSettle();
    expect(find.text('evapotranspiration'), findsOneWidget);
    await tester.tap(find.text('记得'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('看答案'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简单'));
    await tester.pumpAndSettle();
    expect(find.textContaining('这一轮复习完了'), findsOneWidget);
    expect(app.db.select('SELECT count(*) AS n FROM reviews').first['n'], 2);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('口语页：打开发音专项和跟读页', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('口语')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('博后面试'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('博后面试'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('数字、单位与公式'), 300, scrollable: find.byType(Scrollable).first);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -250));      // 挪出底部导航栏的遮挡
    await tester.pumpAndSettle();
    await tester.tap(find.text('数字、单位与公式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从头开始练'));
    await tester.pumpAndSettle();
    expect(find.text('R² = 0.85'), findsOneWidget);
    expect(find.textContaining('R squared equals'), findsOneWidget);
    await tester.tap(find.text('下一个'));
    await tester.pumpAndSettle();
    expect(find.text('p < 0.05'), findsOneWidget);
  });

  testWidgets('面试对话页：没有配置大模型时也不会崩', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('口语')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('博后视频面试（完整流程）'), 300, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('博后视频面试（完整流程）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('博后视频面试（完整流程）'));
    await tester.pumpAndSettle();
    expect(find.text('补充职位信息（可选）'), findsOneWidget);
    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(find.textContaining('could you briefly introduce yourself'), findsOneWidget);
    expect(find.text('卡壳求助'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.keyboard));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Hi, I am a PhD student working on frozen ground hydrology.');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(find.textContaining('frozen ground hydrology'), findsWidgets);
    expect(find.textContaining('还没有配置大模型'), findsOneWidget);       // 中文提示
    await tester.pump(const Duration(seconds: 10));                         // 等提示条消失
  });
}
