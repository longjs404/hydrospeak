import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/ui/speak/diary_page.dart';
import 'package:hydrospeak/ui/speak/interview_bank_page.dart';
import 'package:hydrospeak/ui/speak/pron_page.dart';
import 'package:hydrospeak/ui/speak/rehearsal_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

/// 假的大模型：按提示词内容返回对应的 JSON。
http.Client fakeLlm(List<String> seen) => MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final prompt = (body['messages'] as List).map((m) => (m as Map)['content']).join('\n');
      seen.add(prompt);
      Object content;
      if (prompt.contains('Interview question')) {
        content = {
          'answer': 'I am a PhD student in hydrology. First, I build differentiable models of frozen ground. So, I would love to join your group.',
          'short': 'I build differentiable models of frozen ground.',
          'keywords': ['PhD in hydrology', 'differentiable models', 'join your group'],
          'zh': '我是水文学博士生……',
          'notes': ['把 [your dataset] 换成你的数据名'],
        };
      } else if (prompt.contains('slide')) {
        content = {
          'slides': [
            {'script': 'Good morning, everyone.', 'seconds': 20, 'terms': []},
            {'script': 'Here is our method.', 'seconds': 60, 'terms': ['differentiable model']},
          ],
        };
      } else {
        content = {};
      }
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'choices': [
              {'message': {'role': 'assistant', 'content': jsonEncode(content)}},
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Future<AppState> pump(WidgetTester tester, Widget page, {http.Client? llm}) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final app = AppState.test(content: loadContent(), llmClient: llm);
  if (llm != null) {
    await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk-test'));
  }
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(home: page)));
  await tester.pumpAndSettle();
  return app;
}

void main() {
  testWidgets('发音诊断：按历次评测找出最弱的音，给出对比词练习', (tester) async {
    final app = await pump(tester, const SizedBox());
    for (var i = 0; i < 8; i++) {
      app.docs.record('pron', {
        'o': 60,
        'words': [
          {'w': 'thermal', 's': 40, 'e': 'mispronunciation', 'p': [['θ', 25], ['ɝ', 80], ['m', 90]]},
          {'w': 'river', 's': 85, 'e': '', 'p': [['ɹ', 82], ['ɪ', 90], ['v', 88]]},
        ],
      });
    }
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const MaterialApp(home: PronDiagnosisPage())));
    await tester.pumpAndSettle();
    expect(find.text('你最弱的几个音'), findsOneWidget);
    expect(find.text('/θ/'), findsOneWidget);
    expect(find.text('/r/'), findsOneWidget, reason: 'Azure 的 ɹ 统一写成 r');
    expect(find.textContaining('你常读错：thermal'), findsOneWidget);
    await tester.tap(find.text('对比词').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('think'), findsWidgets);
  });

  testWidgets('口语日记：每日题目、换题、以前的日记', (tester) async {
    final app = await pump(tester, const SizedBox());
    app.docs.put('diary', '1', {
      'date': '2026-12-01',
      'prompt': 'Describe your typical working day.',
      'transcript': 'I usually start at nine.',
      'metrics': {'words': 5, 'seconds': 4, 'wpm': 75, 'fillers': {}},
      'feedback': {'natural': 'I usually get started around nine.', 'comment': '不错'},
    });
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const MaterialApp(home: DiaryPage())));
    await tester.pumpAndSettle();
    expect(find.text('今天的题目'), findsOneWidget);
    final before = (tester.widget<Text>(find.byType(Text).at(2))).data;
    await tester.tap(find.text('换一个'));
    await tester.pumpAndSettle();
    expect((tester.widget<Text>(find.byType(Text).at(2))).data, isNot(before));
    await tester.tap(find.text('Describe your typical working day.'));
    await tester.pumpAndSettle();
    expect(find.text('I usually get started around nine.'), findsOneWidget);
  });

  testWidgets('面试答案库：填素材、AI 起草、关键词提示、同步保存', (tester) async {
    final seen = <String>[];
    final app = await pump(tester, const InterviewBankPage(), llm: fakeLlm(seen));
    expect(find.text('Tell me about yourself.'), findsOneWidget);
    app.docs.put('profile', 'interview', {'text': 'PhD student, differentiable frozen-ground model.'});
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tell me about yourself.'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 起草'));
    await tester.pumpAndSettle();
    expect(seen.single, contains('PhD student, differentiable frozen-ground model.'));
    expect(seen.single, contains('NEVER invent'));
    final saved = app.docs.get('answer', 'about')!;
    expect(saved['answer'], startsWith('I am a PhD student'));
    expect(saved['mastery'], 1);
    expect(find.text('四步练习'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('1. PhD in hydrology'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('1. PhD in hydrology'), findsOneWidget);
    // 返回列表：显示“已起草”
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('已起草'), findsOneWidget);
  });

  testWidgets('汇报排练：粘贴讲稿建幻灯片，AI 写讲稿', (tester) async {
    final seen = <String>[];
    final app = await pump(tester, const RehearsalPage(), llm: fakeLlm(seen));
    await tester.tap(find.text('粘贴讲稿'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Group meeting');
    await tester.enterText(find.byType(TextField).last, 'Title slide\n\nMethods: differentiable model');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(find.text('Group meeting'), findsWidgets);
    expect(find.textContaining('2 页'), findsWidgets);
    await tester.tap(find.text('AI 写讲稿'));
    await tester.pumpAndSettle();
    expect(seen.single, contains('Methods: differentiable model'));
    final deck = app.docs.all('deck').single.$2;
    expect((deck['pages'] as List)[1]['script'], 'Here is our method.');
    expect(find.text('Here is our method.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}
