import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/core/vad.dart';
import 'package:hydrospeak/services/audio.dart';
import 'package:hydrospeak/services/prompts.dart';
import 'package:hydrospeak/services/wav.dart';
import 'package:hydrospeak/ui/settings_page.dart';
import 'package:hydrospeak/ui/speak/roleplay_page.dart';
import 'package:hydrospeak/ui/speak/speak_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;

/// 假录音机：音量由测试喂进去，停止时返回 1 秒有声音的录音。
class FakeRecorder extends VoiceRecorder {
  final StreamController<double> levelCtrl = StreamController<double>.broadcast();
  int starts = 0;
  int stops = 0;
  int cancels = 0;

  @override
  Future<void> start() async {
    starts++;
    recording = true;
    notifyListeners();
  }

  @override
  Future<Pcm?> stop() async {
    stops++;
    recording = false;
    notifyListeners();
    return Pcm(Int16List.fromList([for (var i = 0; i < 16000; i++) (6000 * sin(i / 8)).round()]), 16000);
  }

  @override
  Future<void> cancel() async {
    cancels++;
    recording = false;
    notifyListeners();
  }

  @override
  Stream<double> levels({Duration interval = const Duration(milliseconds: 100)}) => levelCtrl.stream;
}

List<double> repeat(double db, int n) => List.filled(n, db);

void main() {
  group('说完了没有', () {
    test('安静房间：开口、说一秒、停顿 1.6 秒后算说完', () {
      final v = SpeechEndDetector();
      final seq = [...repeat(-160, 3), ...repeat(-58, 8), ...repeat(-25, 10), ...repeat(-57, 15)];
      for (final db in seq) {
        expect(v.feed(db), isNull);
      }
      expect(v.started, isTrue);
      expect(v.floor, closeTo(-58, 2), reason: '-160 是还没有数据，不算噪声');
      expect(v.feed(-57), VadEvent.end);
    });

    test('句中短停顿不算说完', () {
      final v = SpeechEndDetector();
      final seq = [...repeat(-55, 5), ...repeat(-22, 8), ...repeat(-55, 10), ...repeat(-24, 8), ...repeat(-55, 10)];
      expect(seq.map((db) => v.feed(db)).whereType<VadEvent>(), isEmpty);
      expect(v.speechMs, 1600);
    });

    test('一下子的响声（咳嗽、敲桌子）不算开口', () {
      final v = SpeechEndDetector(maxWait: const Duration(seconds: 3));
      final seq = <double>[...repeat(-55, 5), -15, ...repeat(-55, 5), -18, ...repeat(-55, 18)];
      final events = seq.map((db) => v.feed(db)).toList();
      expect(v.started, isFalse);
      expect(events.last, VadEvent.timeout);
      expect(events.whereType<VadEvent>().length, 1);
    });

    test('嘈杂环境：门限跟着噪声抬高', () {
      final v = SpeechEndDetector(silence: const Duration(milliseconds: 1200));
      for (final db in repeat(-38, 6)) {
        v.feed(db);
      }
      expect(v.threshold, closeTo(-26, 0.6));
      expect(v.started, isFalse, reason: '噪声本身不算开口');
      final events = [...repeat(-14, 10), ...repeat(-37, 12)].map((db) => v.feed(db)).toList();
      expect(events.last, VadEvent.end);
    });

    test('门限有上下限；说太久强制结束', () {
      final quiet = SpeechEndDetector()..feed(-95);
      expect(quiet.threshold, -48);
      final v = SpeechEndDetector(maxSpeech: const Duration(seconds: 2));
      final events = [...repeat(-55, 3), ...repeat(-20, 25)].map((db) => v.feed(db)).toList();
      expect(events.whereType<VadEvent>().first, VadEvent.tooLong);
    });
  });

  group('新场景和出国目标', () {
    test('场景内容完整、编号不重复', () {
      final c = loadContent();
      final ids = c.scenarios.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
      for (final id in [
        'first_call', 'chair_session', 'big_name', 'clarify', 'reviewer_reply', 'data_sharing', 'reference_letter', //
        'registration_office', 'immigration_office', 'public_transport',
      ]) {
        final s = c.scenarios.firstWhere((s) => s.id == id);
        expect(s.role.length, greaterThan(150), reason: id);
        expect(s.goal, isNotEmpty);
        expect(s.opening, isNotEmpty);
        expect(s.tips.length, greaterThanOrEqualTo(3));
        expect(c.groups.map((g) => g.id), contains(s.group));
      }
    });

    test('对话提示里写明地点', () {
      final p = Prompts.roleplaySystem(role: 'A clerk', userRole: 'A postdoc', goal: 'Register', place: 'Utrecht, Netherlands');
      expect(p, contains('Setting: this takes place in Utrecht, Netherlands'));
      expect(Prompts.roleplaySystem(role: 'A clerk', userRole: 'A postdoc', goal: 'Register'), isNot(contains('Setting:')));
    });

    testWidgets('口语页设置出国目标，生活场景按这个国家对话', (tester) async {
      final prompts = <String>[];
      final app = AppState.test(
          content: loadContent(),
          llmClient: MockClient((req) async {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            prompts.add(((body['messages'] as List).first as Map)['content'] as String);
            return http.Response.bytes(
                utf8.encode(jsonEncode({
                  'choices': [
                    {'message': {'role': 'assistant', 'content': 'Welcome. Is this your first time registering here?'}}
                  ]
                })),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'});
          }));
      await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk'));
      app.settings.setLocal('quiet_mode', true);
      tester.view.physicalSize = const Size(1080, 2220);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const MaterialApp(home: SpeakPage())));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('设置出国目标'), 300, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('设置出国目标'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置出国目标'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('荷兰  Netherlands').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Utrecht');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(app.settings.targetPlace, 'Utrecht, Netherlands');
      expect(find.text('目标：荷兰 · Utrecht'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('生活场景'), 300, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('按荷兰 · Utrecht的情况'), findsOneWidget);

      await tester.tap(find.text('生活场景'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('到市政厅登记住址'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('到市政厅登记住址'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Yes, I just moved here from China.');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(prompts.single, contains('Setting: this takes place in Utrecht, Netherlands'));
      expect(prompts.single, contains('registration office'));
      expect(find.text('Welcome. Is this your first time registering here?'), findsOneWidget);
    });
  });

  testWidgets('免手动对话：对方说完自动听，停顿后自动发送，没开口就暂停', (tester) async {
    final rec = FakeRecorder();
    final llmCalls = <String>[];
    final app = AppState.test(
        content: loadContent(),
        recorder: rec,
        llmClient: MockClient((req) async {
          llmCalls.add(req.body);
          return http.Response.bytes(
              utf8.encode(jsonEncode({
                'choices': [
                  {'message': {'role': 'assistant', 'content': 'Oh nice! So what do you work on exactly?'}}
                ]
              })),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }),
        speechClient: () => MockClient((req) async {
              if (req.url.path.endsWith('/compatible-mode/v1/chat/completions')) {
                expect((jsonDecode(req.body) as Map)['model'], 'qwen3-asr-flash');
                return http.Response(
                    jsonEncode({
                      'choices': [
                        {'message': {'content': 'Sorry, could you say that again a bit more slowly?'}}
                      ]
                    }),
                    200);
              }
              return http.Response('{"message":"no tts in tests"}', 500);
            }));
    await app.settings.saveProviders(ProviderConfig()
      ..set('deepseek', 'api_key', 'sk')
      ..set('dashscope', 'api_key', 'sk-ds')
      ..setOrder('tts', ['dashscope']));
    final sc = app.content.scenarios.firstWhere((s) => s.id == 'clarify');
    tester.view.physicalSize = const Size(1080, 2220);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(home: RoleplayPage(scenario: sc))));
    await tester.pumpAndSettle();
    expect(find.textContaining('up in the air'), findsOneWidget);
    expect(rec.starts, 0, reason: '默认还是按按钮说话');

    Future<void> feed(List<double> dbs) async {
      for (final db in dbs) {
        rec.levelCtrl.add(db);
        await tester.pump(const Duration(milliseconds: 1));
      }
      await tester.pumpAndSettle();
    }

    // 测试里没有朗读服务，每次朗读失败都会弹提示条；等它消失再点底部按钮
    Future<void> waitSnack() async {
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byIcon(Icons.record_voice_over_outlined));
    await tester.pumpAndSettle();
    expect(rec.starts, 1);
    expect(find.text('在听，请开口'), findsOneWidget);
    await feed([...repeat(-160, 2), ...repeat(-56, 5), ...repeat(-24, 4)]);
    expect(find.text('在听…说完停一下会自动发送'), findsOneWidget);
    await feed([...repeat(-22, 8), ...repeat(-56, 16)]);
    expect(rec.stops, 1, reason: '停顿 1.6 秒后自动结束');
    expect(find.text('Sorry, could you say that again a bit more slowly?'), findsOneWidget);
    expect(find.text('Oh nice! So what do you work on exactly?'), findsOneWidget);
    expect(llmCalls, hasLength(1));
    expect(rec.starts, 2, reason: '对方说完（这里朗读失败也算说完）自动开始听');

    await feed(repeat(-56, 101));
    await waitSnack();
    expect(rec.cancels, 1, reason: '10 秒没开口就停');
    expect(find.text('继续听'), findsOneWidget);
    await tester.tap(find.text('继续听'));
    await tester.pumpAndSettle();
    expect(rec.starts, 3);

    await tester.tap(find.text('说完了'));
    await tester.pumpAndSettle();
    expect(rec.stops, 2, reason: '手动点“说完了”也能发送');
    expect(llmCalls, hasLength(2));
    expect(rec.starts, 4);
    await waitSnack();

    await tester.tap(find.byIcon(Icons.record_voice_over));
    await tester.pumpAndSettle();
    expect(rec.cancels, 2, reason: '关掉免手动时停止录音');
    expect(rec.recording, isFalse);
    expect(find.text('点击说话'), findsOneWidget);
  });

  testWidgets('设置页有出国目标和停顿时长', (tester) async {
    final app = AppState.test(content: loadContent());
    tester.view.physicalSize = const Size(1080, 2220);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: const MaterialApp(home: SettingsPage())));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('出国目标'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('没有设置'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('1.6 秒'), 300, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('1.6 秒'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.6 秒'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2.2 秒').last);
    await tester.pumpAndSettle();
    expect(app.settings.handsFreePauseMs, 2200);
  });
}
