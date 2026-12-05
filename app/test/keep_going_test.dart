import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/services/audio.dart';
import 'package:hydrospeak/services/home_widget_sync.dart';
import 'package:hydrospeak/services/wav.dart';
import 'package:hydrospeak/ui/speak/capsule_page.dart';
import 'package:hydrospeak/ui/speak/interview_bank_page.dart';
import 'package:hydrospeak/ui/speak/mistakes_page.dart';
import 'package:hydrospeak/ui/speak/transcript_import_page.dart';
import 'package:hydrospeak/ui/today_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

/// 录 30 秒的假录音机。
class LongRecorder extends VoiceRecorder {
  @override
  Future<void> start() async {
    recording = true;
    notifyListeners();
  }

  @override
  Future<Pcm?> stop() async {
    recording = false;
    notifyListeners();
    return Pcm(Int16List.fromList([for (var i = 0; i < 16000 * 30; i++) (5000 * sin(i / 9)).round()]), 16000);
  }

  @override
  Future<void> cancel() async {
    recording = false;
    notifyListeners();
  }
}

http.Response _json(Object o) => http.Response.bytes(utf8.encode(jsonEncode(o)), 200, headers: {'content-type': 'application/json; charset=utf-8'});

http.Client fakeLlm(List<String> seen) => MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final prompt = (body['messages'] as List).map((m) => (m as Map)['content']).join('\n');
      seen.add(prompt);
      Map<String, dynamic> out = {};
      if (prompt.contains('IELTS speaking scale')) {
        out = {'fluency': 5.5, 'vocabulary': 6, 'grammar': 5, 'comment': '结构清楚；时态还要注意。', 'corrected': 'Hi, I am a PhD student working on permafrost hydrology.'};
      } else if (prompt.contains('recorded the same task twice')) {
        out = {
          'better': ['用上了 differentiable model 这样的术语', '开头更直接'],
          'same': ['还是常说 so'],
          'focus': '练习用一句话说清研究的意义。',
        };
      } else if (prompt.contains('reviewing a real conversation')) {
        out = {
          'summary': '整体能沟通，但回答偏短。',
          'corrections': [
            {'wrong': 'I am agree with you', 'better': 'I agree with you', 'why': 'agree 是动词，不用 am', 'category': 'grammar'},
          ],
          'expressions': [
            {'en': 'Let me play devil\'s advocate for a second.', 'zh': '我来唱个反调。', 'note': '提出反方观点时用'},
            {'en': 'That\'s a fair point.', 'zh': '有道理。', 'note': ''},
          ],
          'questions': [
            {'q': 'Why do you want to move to Europe?', 'zh': '为什么想来欧洲？', 'better': 'I want to work with groups that lead in mountain hydrology, and [your reason].'},
          ],
          'next': '多练完整地回答“为什么”类问题。',
        };
      }
      return _json({
        'choices': [
          {'message': {'role': 'assistant', 'content': jsonEncode(out)}}
        ]
      });
    });

Future<void> phone(WidgetTester tester, AppState app, Widget page) async {
  tester.view.physicalSize = const Size(1080, 2220);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(key: UniqueKey(), home: page)));
  await tester.pumpAndSettle();
}

Future<void> tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  group('桌面小组件', () {
    test('连续天数、今天分钟、待复习、每日一词', () {
      final app = AppState.test(content: loadContent());
      final day = DateTime(2026, 12, 5, 9);
      var w = widgetInfo(app, now: day);
      expect(w.date, '2026-12-05');
      expect(w.streak, '今天还没练');
      expect(w.today, '今天 0/15 分钟 · 待复习 0 张');
      expect(w.word, isNotEmpty, reason: '没有自己的词时从术语表里选');
      expect(w.wordZh, isNotEmpty);
      expect(widgetInfo(app, now: day.add(const Duration(hours: 5))).word, w.word, reason: '同一天同一个词');
      expect(widgetInfo(app, now: day.add(const Duration(days: 1))).word, isNot(w.word), reason: '每天换一个');

      app.study.addCard(kind: 'word', front: '反照率', back: 'albedo', source: const {});
      app.study.logPractice('review', 600);
      w = widgetInfo(app);
      expect(w.word, 'albedo', reason: '有自己的词时用自己的');
      expect(w.wordZh, '反照率');
      expect(w.streak, '连续 1 天', reason: '今天练够 3 分钟就算一天');
      expect(w.today, startsWith('今天 10/15 分钟 · 待复习 1 张'));
      expect(w.toMap().keys, ['hs_date', 'hs_streak', 'hs_today', 'hs_word', 'hs_word_zh']);
    });
  });

  group('进步时间胶囊', () {
    test('什么时候该录', () {
      final app = AppState.test(content: loadContent());
      expect(capsuleDue(app), isTrue);
      expect(capsulePrompt(app), defaultCapsulePrompt);
      final now = DateTime.now();
      app.docs.put('capsule', 'a', {'ts': now.subtract(const Duration(days: 10)).millisecondsSinceEpoch, 'prompt': 'My own prompt'});
      expect(capsuleDue(app), isFalse);
      expect(capsuleDue(app, now: now.add(const Duration(days: 20))), isTrue);
      expect(capsulePrompt(app), 'My own prompt', reason: '第一次之后题目固定');
    });

    testWidgets('录一段、估分、和第一次对比', (tester) async {
      final seen = <String>[];
      final app = AppState.test(
        content: loadContent(),
        recorder: LongRecorder(),
        llmClient: fakeLlm(seen),
        speechClient: () => MockClient((req) async => _json({
              'choices': [
                {'message': {'content': 'Hi, um, I am a PhD student working on permafrost hydrology and differentiable models.'}}
              ]
            })),
      );
      await app.settings.saveProviders(ProviderConfig()
        ..set('deepseek', 'api_key', 'sk')
        ..set('dashscope', 'api_key', 'sk-ds'));
      final old = DateTime.now().subtract(const Duration(days: 120));
      app.docs.put('capsule', 'first', {
        'ts': old.millisecondsSinceEpoch,
        'prompt': defaultCapsulePrompt,
        'transcript': 'Hello, I am, um, a student. I study the water.',
        'wpm': 70.0,
        'filler_rate': 8.0,
        'scores': {'fluency': 4.5, 'vocabulary': 4.5, 'grammar': 4.5},
      });
      await phone(tester, app, const CapsulePage());
      expect(find.textContaining('距上次已经'), findsOneWidget);
      expect(find.text('点击开始录（一分钟左右）'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.mic_rounded));
      await tester.pump();
      expect(find.textContaining('再点一下结束'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.stop_rounded));
      await tester.pumpAndSettle();
      final list = capsuleEntries(app);
      expect(list, hasLength(2));
      final e = list.last;
      expect(e.transcript, contains('permafrost hydrology'));
      expect(e.wpm, closeTo(28, 0.5), reason: '30 秒说了 14 个词');
      expect(e.fillerRate, greaterThan(0));
      expect(e.pron, isNull, reason: '没有 Azure 或讯飞时不记发音分');
      expect(e.score('vocabulary'), 6);
      expect(seen.where((p) => p.contains('IELTS speaking scale')), hasLength(1));

      await tester.ensureVisible(find.text('AI 对比两次录音'));
      await tester.pumpAndSettle();
      expect(find.textContaining('词汇 4.5 → 6.0'), findsOneWidget);
      await tapVisible(tester, find.text('AI 对比两次录音'));
      expect(find.text('用上了 differentiable model 这样的术语'), findsOneWidget);
      expect(find.textContaining('下个月重点'), findsOneWidget);
      expect(capsuleDue(app), isFalse);
    });

    testWidgets('今日页提醒录时间胶囊', (tester) async {
      final app = AppState.test(content: loadContent());
      await phone(tester, app, const TodayPage());
      await tester.scrollUntilVisible(find.text('进步时间胶囊'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('作为以后对比的起点'), findsOneWidget);
    });
  });

  group('导入真实对话', () {
    test('字幕和会议记录转成文字', () {
      const srt = '1\n00:00:01,000 --> 00:00:03,500\nInterviewer: Why Europe?\n\n2\n00:00:04,000 --> 00:00:06,000\nMe: I am agree with you.\n\n3\n00:00:06,000 --> 00:00:07,000\nMe: I am agree with you.\n';
      expect(transcriptText('talk.srt', srt), 'Interviewer: Why Europe?\nMe: I am agree with you.');
      const vtt = 'WEBVTT\n\n00:01.000 --> 00:03.000\n<v Prof. Smith>So tell me about your work.</v>\n\n00:03.500 --> 00:05.000\n<v Junshui>Sure, I work on runoff.</v>\n';
      expect(transcriptText('meeting.vtt', vtt), 'Prof. Smith: So tell me about your work.\nJunshui: Sure, I work on runoff.');
      final json = jsonEncode({
        'segments': [
          {'speaker': 'A', 'text': 'Hello there.', 'start': 0.0},
          {'speaker': 'B', 'text': 'Hi!', 'start': 1.2},
        ]
      });
      expect(transcriptText('x.json', json), 'A: Hello there.\nB: Hi!');
      expect(transcriptText('notes.txt', 'line one\n\nline two'), 'line one\nline two');
      final long = 'x' * 50000;
      final m = transcriptMaterial(long, max: 1000);
      expect(m.length, lessThan(1010));
      expect(m, contains('[...]'));
    });

    testWidgets('复盘后，错误进档案、说法进卡片、问题进面试答案库', (tester) async {
      final seen = <String>[];
      final app = AppState.test(content: loadContent(), llmClient: fakeLlm(seen));
      await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk'));
      await phone(tester, app, const TranscriptImportPage());
      await tester.enterText(find.byType(TextField).first, 'Prof: Why do you want to move to Europe?\nMe: I am agree with you, Europe is good.');
      await tester.enterText(find.byType(TextField).last, 'Me');
      await tapVisible(tester, find.text('开始复盘'));
      expect(seen.single, contains('the speaker labelled or named "Me"'));
      expect(find.text('整体能沟通，但回答偏短。'), findsOneWidget);
      await tester.scrollUntilVisible(find.text("That's a fair point."), 200, scrollable: find.byType(Scrollable).first);
      await tapVisible(tester, find.text("That's a fair point."));
      await tester.scrollUntilVisible(find.text('保存勾选的 3 项'), 200, scrollable: find.byType(Scrollable).first);
      await tapVisible(tester, find.text('保存勾选的 3 项'));
      expect(openMistakes(app).single.correct, 'I agree with you');
      expect(app.study.allCards(kinds: const ['phrase']).single.back, "Let me play devil's advocate for a second.");
      final qid = app.docs.ids('interview_q').single;
      expect(app.docs.get('answer', qid)?['answer'], contains('mountain hydrology'));

      await phone(tester, app, const InterviewBankPage());
      expect(find.text('我在真实对话里被问到的'), findsOneWidget);
      await tester.tap(find.text('Why do you want to move to Europe?'));
      await tester.pumpAndSettle();
      expect(find.textContaining('你在真实对话里被问到过这个问题'), findsOneWidget);
    });
  });
}
