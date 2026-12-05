// 应用里看 PDF、做标注：用真实的 PDF 查看器（PDFium）跑一遍高亮、批注、手写、便签、撤销、改颜色、删除。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/pdf_annots.dart';
import 'package:hydrospeak/ui/read/pdf_annotator_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

const rid = 5;

List<PdfAnnot> annotsOf(AppState app) => [
      for (final (id, d, _) in app.docs.all(annotColl))
        if (d['rid'] == rid) PdfAnnot.fromJson(id, d),
    ];

/// 等 PDF 查看器真正把文档读进来（PDFium 在后台跑，要让真实时间走一走）。
Future<PdfAnnotatorPageState> openViewer(WidgetTester tester, AppState app, {Size size = const Size(1080, 2220)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
    value: app,
    child: MaterialApp(
      key: UniqueKey(),
      home: PdfAnnotatorPage(paper: const {'id': rid, 'title': 'Permafrost test paper'}, file: File('test/fixtures/pdf/rot0.pdf')),
    ),
  ));
  for (var i = 0; i < 100 && find.text('1 / 1').evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(find.text('1 / 1'), findsOneWidget, reason: 'PDF 读进来以后工具条显示页码');
  return tester.state<PdfAnnotatorPageState>(find.byType(PdfAnnotatorPage));
}

/// 等到 [ok] 成立（PDFium 在后台算，慢的机器上要多等一会儿），最多约 10 秒。
Future<void> waitUntil(WidgetTester tester, bool Function() ok) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(() async {
    await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/hydrospeak_pdfrx_test');
  });

  testWidgets('选中文字高亮、改颜色、删除；撤销', (tester) async {
    final app = AppState.test(content: loadContent());
    final s = await openViewer(tester, app);

    // 全选后高亮：一行一个矩形，原文和所在句子都记下
    await tester.runAsync(() => s.viewerController.textSelectionDelegate.selectAllText());
    await waitUntil(tester, () => find.byTooltip('下划线').evaluate().isNotEmpty);
    expect(find.byTooltip('下划线'), findsOneWidget, reason: '选中文字后出现标注工具条');
    await tester.runAsync(() => s.annotateSelection('highlight', withColor: annotColors[1]));
    await waitUntil(tester, () => find.byTooltip('下划线').evaluate().isEmpty);
    var list = annotsOf(app);
    expect(list.length, 1);
    expect(list.single.type, 'highlight');
    expect(list.single.color, annotColors[1]);
    expect(list.single.rects.length, 3, reason: '两行加右栏一处');
    expect(list.single.text, contains('baseflow'));
    expect(find.byTooltip('下划线'), findsNothing, reason: '标注后取消选择');

    // 点在高亮上：弹出编辑；换成红色下划线
    final p = s.globalOf(1, list.single.rects.first.center)!;
    await tester.tapAt(p);
    await waitUntil(tester, () => find.text('第 1 页 · 高亮').evaluate().isNotEmpty);
    await settle(tester); // 等底部面板动画走完再点
    expect(find.text('第 1 页 · 高亮'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '下划线'));
    await settle(tester);
    expect(annotsOf(app).single.type, 'underline');
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect(annotsOf(app), isEmpty);

    // 撤销两次：先恢复删掉的，再回到高亮
    s.undo();
    await settle(tester);
    expect(annotsOf(app).single.type, 'underline');
    s.undo();
    await settle(tester);
    expect(annotsOf(app).single.type, 'highlight');
    expect(find.text('1'), findsWidgets, reason: '列表按钮上的数字');
  });

  testWidgets('手写：一笔一笔画，停笔 3 秒存成一条；两指移动不算一笔；撤销', (tester) async {
    final app = AppState.test(content: loadContent());
    final s = await openViewer(tester, app);
    await tester.tap(find.byIcon(Icons.draw_outlined));
    await settle(tester);

    final a = s.globalOf(1, const Offset(0.2, 0.4))!, b = s.globalOf(1, const Offset(0.6, 0.45))!;
    final g = await tester.startGesture(a);
    for (var i = 1; i <= 20; i++) {
      await g.moveTo(Offset.lerp(a, b, i / 20)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pump();
    // 第二笔
    final c = s.globalOf(1, const Offset(0.2, 0.5))!, d = s.globalOf(1, const Offset(0.3, 0.6))!;
    await tester.dragFrom(c, d - c);
    await tester.pump();
    expect(annotsOf(app), isEmpty, reason: '还在写，没存');

    // 两根手指：不画
    final f1 = await tester.startGesture(s.globalOf(1, const Offset(0.4, 0.7))!, pointer: 11);
    final f2 = await tester.startGesture(s.globalOf(1, const Offset(0.6, 0.7))!, pointer: 12);
    await f1.moveBy(const Offset(0, -40));
    await f2.moveBy(const Offset(0, -40));
    await f1.up();
    await f2.up();
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);

    final ink = annotsOf(app).single;
    expect(ink.type, 'ink');
    expect(ink.ink.length, 2, reason: '两笔合成一条');
    final first = ink.ink.first;
    expect(first.first.dx, closeTo(0.2, 0.01));
    expect(first.first.dy, closeTo(0.4, 0.01));
    expect(first.last.dx, closeTo(0.6, 0.01));
    expect(first.last.dy, closeTo(0.45, 0.01));
    expect(ink.color, annotColors.last);

    s.undo();
    await settle(tester);
    expect(annotsOf(app), isEmpty);
  });

  testWidgets('便签：点页面上的位置，写批注；列表里能找到、能删', (tester) async {
    final app = AppState.test(content: loadContent());
    final s = await openViewer(tester, app);
    await tester.tap(find.byIcon(Icons.sticky_note_2_outlined).first);
    await settle(tester);
    await tester.tapAt(s.globalOf(1, const Offset(0.7, 0.2))!);
    await waitUntil(tester, () => find.byType(TextField).evaluate().isNotEmpty);
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Check the winter baseflow numbers');
    await tester.tap(find.text('保存'));
    await settle(tester);
    final note = annotsOf(app).single;
    expect(note.type, 'note');
    expect(note.point!.dx, closeTo(0.7, 0.01));
    expect(note.note, 'Check the winter baseflow numbers');

    await tester.tap(find.byTooltip('本篇标注'));
    await settle(tester);
    expect(find.text('Check the winter baseflow numbers'), findsOneWidget);
    await tester.tap(find.byTooltip('删除'));
    await settle(tester);
    expect(annotsOf(app), isEmpty);
    // 没设置 Hub：提示标注先存在本机
    expect(find.textContaining('还没设置 Hub'), findsOneWidget);
  });

  testWidgets('写了一半就返回：手写照样存下，返回时不报错', (tester) async {
    final app = AppState.test(content: loadContent());
    tester.view.physicalSize = const Size(1080, 2220);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // 下面一层页面也依赖 AppState（像阅读页那样）
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: MaterialApp(
        home: Builder(builder: (context) {
          final n = annotsOf(context.watch<AppState>()).length;
          return Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => PdfAnnotatorPage(paper: const {'id': rid, 'title': 'T'}, file: File('test/fixtures/pdf/rot0.pdf')))),
                child: Text('打开 $n'),
              ),
            ),
          );
        }),
      ),
    ));
    await tester.tap(find.text('打开 0'));
    await tester.pumpAndSettle();
    await waitUntil(tester, () => find.text('1 / 1').evaluate().isNotEmpty);
    final s = tester.state<PdfAnnotatorPageState>(find.byType(PdfAnnotatorPage));
    await tester.tap(find.byIcon(Icons.draw_outlined));
    await settle(tester);
    final a = s.globalOf(1, const Offset(0.2, 0.3))!, b = s.globalOf(1, const Offset(0.5, 0.35))!;
    await tester.dragFrom(a, b - a);
    await tester.pump();
    expect(annotsOf(app), isEmpty, reason: '还没到 3 秒');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(annotsOf(app).single.type, 'ink');
    expect(find.text('打开 1'), findsOneWidget);
    expect(app.settings.local('pdf_page_$rid', 0), 1);
  });
}
