// 听说读写：今日计划、场景写作、帮我写、帮我改、读后写摘要、改写、限时阅读、即兴应答、影子跟读。
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/services/audio.dart';
import 'package:hydrospeak/services/wav.dart';
import 'package:hydrospeak/ui/read/timed_reading_page.dart';
import 'package:hydrospeak/ui/skill_plan.dart';
import 'package:hydrospeak/ui/speak/impromptu_page.dart';
import 'package:hydrospeak/ui/speak/shadowing_page.dart';
import 'package:hydrospeak/ui/today_page.dart';
import 'package:hydrospeak/ui/write/paraphrase_page.dart';
import 'package:hydrospeak/ui/write/summary_page.dart';
import 'package:hydrospeak/ui/write/writing_studio_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

http.Response _json(Object o) =>
    http.Response.bytes(utf8.encode(jsonEncode(o)), 200, headers: {'content-type': 'application/json; charset=utf-8'});

http.Response _llm(Object o) => _json({
      'choices': [
        {'message': {'role': 'assistant', 'content': jsonEncode(o)}}
      ]
    });

const issue = {'wrong': 'I want ask', 'right': 'I would like to ask', 'why': '更礼貌；want 后面要 to', 'category': 'politeness'};

http.Client fakeLlm(List<String> seen) => MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final prompt = (body['messages'] as List).map((m) => (m as Map)['content']).join('\n');
      seen.add(prompt);
      if (prompt.contains('Writing task (Chinese)')) {
        return _llm({
          'scores': {'content': 4, 'tone': 3, 'language': 3},
          'comment': '要点都写到了，语气可以更委婉。',
          'covered': ['说明目的', '给出时间'],
          'missed': ['没提会提前发结果摘要'],
          'issues': [issue],
          'corrected': 'Hi Anna, I would like to ask ...',
          'model': 'Hi Anna,\n\nCould we meet next week to discuss my preliminary results? ...',
          'expressions': [
            {'en': 'Would you have time to ...?', 'zh': '您是否有时间……', 'note': '委婉请求'}
          ],
        });
      }
      if (prompt.contains('What the learner wants to say')) {
        return _llm({
          'subject': 'Away for a conference next Tuesday',
          'text': 'Hi Lei,\n\nI will be at a conference next Tuesday, so I will miss the group meeting.',
          'alt': 'Hi Lei, I\'ll miss Tuesday\'s meeting (conference).',
          'expressions': [
            {'en': 'I will miss the group meeting', 'zh': '我会缺席组会', 'note': ''}
          ],
          'note': '请假邮件要说明原因和替代安排。',
        });
      }
      if (prompt.contains('Check this English text written by the learner')) {
        return _llm({
          'corrections': [
            {'wrong': 'discuss about', 'better': 'discuss', 'why': 'discuss 是及物动词', 'category': 'preposition'}
          ],
          'revised': 'We will discuss the results.',
          'summary': '整体清楚。',
        });
      }
      if (prompt.contains("The learner's summary in their own words")) {
        return _llm({
          'scores': {'content': 3, 'language': 4, 'paraphrase': 2},
          'comment': '主要发现写到了，但照抄了原文的短语。',
          'covered': ['研究区和方法'],
          'missed': ['没写结论的意义'],
          'copied': ['increases winter baseflow in cold-region catchments'],
          'issues': [],
          'corrected': 'The study shows that permafrost thaw increases winter baseflow.',
          'model': 'Using 40 years of records, the authors find that ...',
          'expressions': [],
        });
      }
      if (prompt.contains("The learner's paraphrase")) {
        return _llm({
          'same_meaning': true,
          'different_enough': false,
          'grammar_ok': true,
          'comment': '意思对，但只换了一个词。',
          'corrected': 'Snowmelt is key to downstream water supply.',
          'versions': [
            {'en': 'Downstream water supply depends heavily on snowmelt.', 'how': '调整语序'}
          ],
        });
      }
      if (prompt.contains('multiple-choice questions')) {
        return _llm({
          'questions': [
            {'q': 'What is the main finding?', 'options': ['A', 'B', 'C', 'D'], 'answer': 1, 'why': '第一句'},
            {'q': 'How many stations?', 'options': ['10', '20', '30', '40'], 'answer': 3, 'why': '第二句'},
            {'q': 'What can be inferred?', 'options': ['W', 'X', 'Y', 'Z'], 'answer': 0, 'why': '最后一句'},
          ],
        });
      }
      if (prompt.contains('answered this question in')) {
        return _llm({
          'scores': {'content': 3, 'language': 3, 'fluency': 4},
          'comment': '直接回答了，缺一个例子。',
          'covered': ['直接回答'],
          'missed': ['例子'],
          'issues': [],
          'corrected': 'My research is about permafrost.',
          'natural': 'In short, I study how thawing permafrost changes river flow.',
          'expressions': [],
        });
      }
      return _llm({});
    });

/// 录 3 秒的假录音机。
class ShortRecorder extends VoiceRecorder {
  int starts = 0;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<void> start() async {
    starts++;
    recording = true;
    notifyListeners();
  }

  @override
  Future<Pcm?> stop() async {
    recording = false;
    notifyListeners();
    return Pcm(Int16List.fromList([for (var i = 0; i < 16000 * 3; i++) (5000 * sin(i / 9)).round()]), 16000);
  }

  @override
  Future<void> cancel() async {
    recording = false;
    notifyListeners();
  }
}

Future<AppState> appWithLlm(List<String> seen, {VoiceRecorder? recorder, http.Client Function()? speech}) async {
  final app = AppState.test(content: loadContent(), llmClient: fakeLlm(seen), recorder: recorder, speechClient: speech);
  await app.settings.saveProviders(ProviderConfig()
    ..set('deepseek', 'api_key', 'sk')
    ..set('dashscope', 'api_key', 'sk-ds'));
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

/// 页面主列表（ListView 是第一个可滚动的，输入框里的滚动在它里面）。
Finder mainList() => find.byType(Scrollable).first;

/// 滚到能看见再点（列表是懒加载的，看不见的还没建出来）。
Future<void> tapText(WidgetTester tester, String text) => tapFinder(tester, find.text(text));

Future<void> tapFinder(WidgetTester tester, Finder f) async {
  if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200, scrollable: mainList());
  await tester.ensureVisible(f.first);
  await tester.pumpAndSettle();
  await tester.tap(f.first);
  await tester.pumpAndSettle();
}

Future<void> seeText(WidgetTester tester, String text) async {
  final f = find.text(text);
  if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200, scrollable: mainList());
  expect(f, findsOneWidget);
}

void main() {
  group('今日计划', () {
    test('练习归到听说读写', () {
      expect(skillOf('listen'), 'listen');
      expect(skillOf('dictation'), 'listen');
      expect(skillOf('roleplay'), 'speak');
      expect(skillOf('shadow'), 'speak');
      expect(skillOf('impromptu'), 'speak');
      expect(skillOf('timed_read'), 'read');
      expect(skillOf('vocab'), 'read');
      expect(skillOf('writing'), 'write');
      expect(skillOf('paraphrase'), 'write');
      expect(skillSeconds({'summary': 120, 'writing': 60, 'listen': 30}), {'listen': 30, 'speak': 0, 'read': 0, 'write': 180});
    });

    testWidgets('四项各一个练习，每天轮换，可以换；练够了打勾', (tester) async {
      final app = AppState.test(content: loadContent());
      final now = DateTime.now();
      final first = activityFor(app, 'write', now).title;
      expect(activityFor(app, 'write', now.add(const Duration(days: 1))).title, isNot(first));
      await phone(tester, app, const TodayPage());
      expect(find.text('听说读写各练 5 分钟 · 已完成 0 / 4'), findsOneWidget);
      expect(find.text(first), findsOneWidget);
      app.study.logPractice('writing', 6 * 60);
      await tester.pumpAndSettle();
      expect(find.text('听说读写各练 5 分钟 · 已完成 1 / 4'), findsOneWidget);
      await tester.tap(find.byTooltip('换一个').at(3));
      await tester.pumpAndSettle();
      expect(activityFor(app, 'write', now).title, isNot(first));
      expect(find.text(activityFor(app, 'write', now).title), findsOneWidget);
    });
  });

  group('写', () {
    testWidgets('场景写作：写、批改、记进错误档案、范文；任务列表打勾', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(tester, app, const WritingStudioPage());
      expect(find.text('约导师讨论初步结果'), findsOneWidget);
      await tapText(tester, '约导师讨论初步结果');
      await tester.enterText(find.byType(TextField), 'Hi Anna, I want ask if we can meet next week.');
      await tapText(tester, '提交批改');
      expect(seen.last, contains('给出两三个可选时间'));
      expect(find.text('内容 4/5'), findsOneWidget);
      expect(find.text('没提会提前发结果摘要'), findsOneWidget);
      await tapText(tester, '全部记进错误档案');
      final mistakes = app.db.select('SELECT category, wrong, correct FROM mistakes');
      expect(mistakes.single['correct'], 'I would like to ask');
      expect(mistakes.single['category'], 'politeness');
      expect(app.study.allCards(limit: 10).single.kind, 'correction');
      await seeText(tester, '范文');
      expect(find.textContaining('Could we meet next week'), findsOneWidget);
      expect(app.docs.get('writing', 'ask_meeting')?['text'], contains('I want ask'));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('帮我写、帮我改', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(tester, app, const WritingStudioPage(tab: 1));
      await tester.enterText(find.byType(TextField), '跟导师说我下周二去开会，组会请假');
      await tapText(tester, '写');
      expect(seen.last, contains('Recipient: 导师'));
      expect(find.text('Away for a conference next Tuesday'), findsOneWidget);
      await tapFinder(tester, find.byTooltip('加入卡片'));
      expect(app.study.allCards(limit: 10).single.back, 'I will miss the group meeting');

      await tester.tap(find.text('帮我改'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'We will discuss about the results.');
      await tapText(tester, '找错、改正');
      await seeText(tester, 'We will discuss the results.');
      await tapText(tester, '全部记进错误档案');
      expect(app.db.select('SELECT correct FROM mistakes').single['correct'], 'discuss');
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('读后写摘要：藏起原文写，指出照抄的地方', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(
          tester,
          app,
          const SummaryPage(
              title: 'Permafrost and baseflow',
              text: 'Permafrost degradation increases winter baseflow in cold-region catchments. We analysed 40 years of records.',
              ref: 'enl:1'));
      await tapText(tester, '读完了，藏起来开始写');
      expect(find.textContaining('原文已经藏起来了'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'The study shows permafrost thaw increases winter baseflow in cold-region catchments.');
      await tapText(tester, '提交批改');
      await seeText(tester, '自己的话 2/5');
      await seeText(tester, '照抄原文的地方（换成自己的话）');
      expect(app.docs.get('summary', 'enl:1')?['scores'], {'content': 3, 'language': 4, 'paraphrase': 2});
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('改写练习：三项判断和其他改法', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(tester, app, const ParaphrasePage(sentence: 'Snowmelt plays a key role in the water supply of downstream regions.'));
      expect(find.text('Snowmelt plays a key role in the water supply of downstream regions.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Snowmelt plays an important role in downstream water supply.');
      await tapText(tester, '检查');
      expect(seen.last, contains('Original sentence: "Snowmelt plays a key role'));
      await seeText(tester, '改得够多');
      expect(find.byIcon(Icons.cancel), findsOneWidget, reason: '改得不够多');
      await seeText(tester, 'Downstream water supply depends heavily on snowmelt.');
      expect(app.docs.records('paraphrase').single['ok'], isFalse);
    });
  });

  group('读', () {
    testWidgets('限时阅读：计时、速度、三道题', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      await phone(tester, app, const TimedReadingPage());
      final text = List.filled(12, 'Permafrost thaw increases winter baseflow in many cold catchments.').join(' ');
      await tester.enterText(find.byType(TextField), text);
      await tapText(tester, '用这段来练');
      await seeText(tester, '读完了（108 个词）');
      await tester.pump(const Duration(seconds: 30));
      await tapText(tester, '读完了（108 个词）');
      await seeText(tester, '1. What is the main finding?');
      await tapText(tester, 'B');
      await tapText(tester, '40');
      await tapText(tester, 'X');
      await tapText(tester, '交卷');
      await seeText(tester, '答对 2 / 3');
      final r = app.docs.records('reading').single;
      expect(r['correct'], 2);
      expect(r['words'], 108);
      expect(asIntOr(r['wpm']), greaterThan(0));
    });
  });

  group('说', () {
    testWidgets('即兴应答：准备、回答（安静模式打字）、反馈', (tester) async {
      final seen = <String>[];
      final app = await appWithLlm(seen);
      app.settings.setLocal('quiet_mode', true);
      await phone(tester, app, const ImpromptuPage());
      await tapText(tester, '准备 15 秒');
      expect(find.textContaining('准备中'), findsOneWidget);
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'My research is about permafrost.');
      await tapText(tester, '提交');
      expect(seen.last, contains('answered this question'));
      await seeText(tester, '参考回答');
      await seeText(tester, 'In short, I study how thawing permafrost changes river flow.');
    });

    testWidgets('影子跟读：跟一句打分；自动跟读走完全部', (tester) async {
      final seen = <String>[];
      final rec = ShortRecorder();
      final lines = [
        const ShadowLine('Could we book a meeting room for Thursday?', zh: '能订周四的会议室吗？'),
        const ShadowLine('The data are on the shared drive.'),
      ];
      var said = 0;
      final app = await appWithLlm(seen,
          recorder: rec,
          speech: () => MockClient((req) async => _json({
                'choices': [
                  {'message': {'content': said++ == 0 ? 'Could we book a meeting room for Thursday?' : 'The data are on the shared drive.'}}
                ]
              })));
      final spoken = <String>[];
      await phone(tester, app, ShadowingPage(lines: lines, title: '测试', speakFn: (t, m, r) async => spoken.add(t)));
      expect(find.text('第 1 / 2 句'), findsOneWidget);
      await tester.tap(find.text('显示文字'));
      await tester.pumpAndSettle();
      expect(find.text('（文字已隐藏，只听）'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('下一句'));
      await tester.tap(find.byTooltip('下一句'));
      await tester.pump(const Duration(milliseconds: 240));
      expect(spoken, [lines[1].en]);
      spoken.clear();
      await tester.tap(find.byTooltip('上一句'));
      await tester.pumpAndSettle();
      app.settings.setLocal('auto_next_voice', false);
      await tester.tap(find.byTooltip('下一句'));
      await tester.pump(const Duration(milliseconds: 240));
      expect(spoken, isEmpty);
      await tester.tap(find.byTooltip('上一句'));
      await tester.pumpAndSettle();
      app.settings.setLocal('auto_next_voice', true);
      await tester.ensureVisible(find.text('自动跟读'));
      // 自动跟读：放（TTS 在测试里没有声音）→ 录 → 打分 → 下一句
      await tester.tap(find.text('自动跟读'));
      for (var k = 0; k < 40 && rec.starts < 2; k++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(seconds: 25));
      await tester.pumpAndSettle();
      expect(rec.starts, 2);
      expect(find.text('第 2 / 2 句'), findsOneWidget);
      expect(find.textContaining('已跟 2 句'), findsOneWidget);
      expect(app.docs.records('pron').length, 2);
      expect(spoken, [lines[0].en, lines[1].en]);
      expect(shadowWindow('one two three four five six seven eight nine ten', 1.0).inMilliseconds, 5400);
      expect(shadowWindow('hi', 1.0).inMilliseconds, 2500);
    });
  });
}

int asIntOr(Object? v) => v is int ? v : (v is num ? v.toInt() : 0);
