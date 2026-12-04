import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/services/clip_watcher.dart';
import 'package:hydrospeak/services/file_asr.dart';
import 'package:hydrospeak/services/wav.dart';
import 'package:hydrospeak/ui/listen/listening_page.dart';
import 'package:hydrospeak/ui/listen/podcast_page.dart';
import 'package:hydrospeak/ui/notebook_page.dart';
import 'package:hydrospeak/ui/read/clip_lookup.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'ui_test.dart' show loadContent;
import 'vocab_test.dart' show loadDict;

http.Client podcastLlm(List<String> seen) => MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final prompt = (body['messages'] as List).map((m) => (m as Map)['content']).join('\n');
      seen.add(prompt);
      final content = prompt.contains('podcast episode')
          ? {
              'lines': [
                {'speaker': 'B', 'en': 'So what is this paper about?', 'zh': '这篇论文讲什么？'},
                {'speaker': 'A', 'en': 'It looks at how permafrost thaw changes river runoff.', 'zh': '它研究冻土融化如何改变径流。'},
                {'speaker': 'B', 'en': 'How did they measure that?', 'zh': '他们怎么测的？'},
                {'speaker': 'A', 'en': 'They combined gauges with a differentiable model.', 'zh': '他们把水文站和可微分模型结合起来。'},
              ],
              'terms': [
                {'en': 'permafrost thaw', 'zh': '多年冻土融化'},
              ],
            }
          : <String, dynamic>{};
      return http.Response.bytes(
          utf8.encode(jsonEncode({
            'choices': [
              {'message': {'role': 'assistant', 'content': jsonEncode(content)}},
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

Future<void> show(WidgetTester tester, AppState app, Widget page) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(home: page)));
  await tester.pumpAndSettle();
}

void main() {
  group('复制即查词', () {
    test('哪些剪贴板内容会查', () {
      expect(lookupCandidate('evapotranspiration'), 'evapotranspiration');
      expect(lookupCandidate('  “runoff,”  '), 'runoff');
      expect(lookupCandidate('(snow water equivalent)'), 'snow water equivalent');
      expect(lookupCandidate('evapo-\ntranspiration'), 'evapotranspiration', reason: 'PDF 跨行断开的连字符接上');
      expect(lookupCandidate('rain-on-snow'), 'rain-on-snow');
      expect(lookupCandidate('don’t'), "don't");
      expect(lookupCandidate('The runoff increased by 20% in summer.'), isNull, reason: '整句不查');
      expect(lookupCandidate('one two three four five'), isNull);
      expect(lookupCandidate('HS1.eJxLz8xLzi9KUShKzS1IzEtRSMsvyklRBAA'), isNull);
      expect(lookupCandidate('C:\\Users\\long\\paper.pdf'), isNull);
      expect(lookupCandidate('径流'), isNull);
      expect(lookupCandidate('a'), isNull);
      expect(lookupCandidate('runoff_ratio'), isNull);
    });

    test('用剪贴板序号判断新复制：启动时原有内容不查，同一个词再复制一次会再查', () async {
      var seq = 5;
      var text = 'groundwater';
      final got = <String>[];
      final w = ClipWatcher(read: () async => text, sequence: () => seq)..onWord = got.add;
      await w.poll();
      expect(got, isEmpty, reason: '启动时剪贴板里的内容不查');
      await w.poll();
      expect(got, isEmpty);
      seq = 6;
      text = 'baseflow';
      await w.poll();
      expect(got, ['baseflow']);
      await w.poll();
      expect(got, ['baseflow'], reason: '没有新复制');
      seq = 7;
      await w.poll();
      expect(got, ['baseflow', 'baseflow'], reason: '同一个词又复制了一次');
      seq = 8;
      text = 'This whole sentence is not a word to look up.';
      await w.poll();
      expect(got.length, 2);
      w.ignore('albedo');
      seq = 9;
      text = 'albedo';
      await w.poll();
      expect(got.length, 2, reason: '本程序自己放进剪贴板的不查');
    });

    test('没有序号时按文字变化判断', () async {
      var text = 'start';
      final got = <String>[];
      final w = ClipWatcher(read: () async => text)..onWord = got.add;
      await w.poll();
      text = 'infiltration';
      await w.poll();
      await w.poll();
      expect(got, ['infiltration']);
    });

    test('查词结果：术语表、词典、短语逐词、人名不打扰', () {
      final app = AppState.test(content: loadContent(), dictionary: loadDict());
      final r = clipLookup(app, 'runoff')!;
      expect(r.title, contains('/'));
      expect(r.body, contains('径流'));
      final e = clipLookup(app, 'evaporate')!;
      expect(e.body, isNot(contains('（术语表）')));
      expect(e.zh, isNotEmpty);
      final p = clipLookup(app, 'glacier melt of headwaters')!;
      expect(p.body, contains('glacier：'));
      expect(p.body, isNot(contains('of：')));
      expect(clipLookup(app, 'Immerzeelx'), isNull, reason: '首字母大写又查不到，多半是人名');
      expect(clipLookup(app, 'zzqxbflow')!.body, contains('离线词典里没有'));
      expect(clipLookup(AppState.test(content: loadContent()), 'zzqxbflow'), isNull, reason: '词典还没载入时不乱报“没有”');
    });

    test('最近查过：按时间倒序、计次数，已收藏和已认识的不列', () {
      final app = AppState.test(content: loadContent(), dictionary: loadDict());
      for (final w in ['albedo', 'Baseflow', 'albedo', 'snowpack', 'baseflow', 'recharge']) {
        app.docs.record('lookup', {'w': w, 'zh': 'zh-$w', 'src': 'clip'});
      }
      app.study.addCard(kind: 'word', front: '积雪', back: 'snowpack', note: '', source: const {});
      app.docs.setKnown('recharge', true);
      final r = recentLookups(app);
      expect(r.map((e) => e.$1).toList(), ['baseflow', 'albedo']);
      expect(r.map((e) => e.$3).toList(), [2, 2]);
    });

    testWidgets('词汇本里显示最近查过的词，点开是词卡', (tester) async {
      final app = AppState.test(content: loadContent(), dictionary: loadDict());
      app.docs.record('lookup', {'w': 'albedo', 'zh': 'n. 反照率', 'src': 'clip'});
      app.docs.record('lookup', {'w': 'albedo', 'zh': 'n. 反照率', 'src': 'clip'});
      await show(tester, app, const NotebookPage.words());
      expect(find.text('albedo ×2'), findsOneWidget);
      await tester.tap(find.text('albedo ×2'));
      await tester.pumpAndSettle();
      expect(find.text('加入术语库和复习'), findsOneWidget, reason: 'albedo 在术语表里');
      await tester.tap(find.text('加入术语库和复习'));
      await tester.pumpAndSettle();
      expect(app.study.allCards(kinds: const ['word', 'term']).single.back, 'albedo');
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('albedo ×2'), findsNothing, reason: '收藏以后不再列在“最近查过”里');
    });
  });

  group('精听', () {
    test('录音文件识别：上传到百炼临时存储、提交任务、轮询、取结果', () async {
      final dir = await Directory.systemTemp.createTemp('hs_asr');
      addTearDown(() => dir.delete(recursive: true));
      final audio = File('${dir.path}/AGU talk (2025).mp3')..writeAsBytesSync(List.filled(100, 7));
      final calls = <String>[];
      var polls = 0;
      final client = MockClient((req) async {
        calls.add('${req.method} ${req.url.host}${req.url.path}');
        if (req.url.path == '/api/v1/uploads') {
          expect(req.url.queryParameters, {'action': 'getPolicy', 'model': 'paraformer-v2'});
          expect(req.headers['Authorization'], 'Bearer sk-asr');
          return http.Response(
              jsonEncode({
                'data': {
                  'policy': 'POL',
                  'signature': 'SIG',
                  'upload_dir': 'dashscope-instant/abc/2026-12-04/xyz',
                  'upload_host': 'https://dashscope-file-xx.oss-cn-beijing.aliyuncs.com',
                  'oss_access_key_id': 'AKID',
                  'x_oss_object_acl': 'private',
                  'x_oss_forbid_overwrite': 'true',
                  'max_file_size_mb': 100,
                }
              }),
              200);
        }
        if (req.url.host.startsWith('dashscope-file')) {
          final body = latin1.decode(req.bodyBytes);
          expect(body, contains('name="key"\r\n\r\ndashscope-instant/abc/2026-12-04/xyz/AGU_talk__2025_.mp3'));
          expect(body, contains('name="OSSAccessKeyId"\r\n\r\nAKID'));
          expect(body, contains('name="success_action_status"\r\n\r\n200'));
          expect(body.indexOf('name="file"'), greaterThan(body.indexOf('name="key"')), reason: 'file 必须是最后一个字段');
          return http.Response('', 200);
        }
        if (req.url.path == '/api/v1/services/audio/asr/transcription') {
          expect(req.headers['X-DashScope-Async'], 'enable');
          expect(req.headers['X-DashScope-OssResourceResolve'], 'enable');
          final b = jsonDecode(req.body) as Map;
          expect(b['model'], 'paraformer-v2');
          expect(b['input'], {
            'file_urls': ['oss://dashscope-instant/abc/2026-12-04/xyz/AGU_talk__2025_.mp3']
          });
          expect(b['parameters'], {
            'language_hints': ['en']
          });
          return http.Response(jsonEncode({'output': {'task_id': 't-1', 'task_status': 'PENDING'}}), 200);
        }
        if (req.url.path == '/api/v1/tasks/t-1') {
          if (req.method == 'GET') return http.Response('{"code":"MethodNotAllowed"}', 405);
          polls++;
          return http.Response(
              jsonEncode({
                'output': polls < 2
                    ? {'task_id': 't-1', 'task_status': 'RUNNING'}
                    : {
                        'task_id': 't-1',
                        'task_status': 'SUCCEEDED',
                        'results': [
                          {'file_url': 'oss://x', 'transcription_url': 'https://result.example.com/r.json', 'subtask_status': 'SUCCEEDED'}
                        ],
                      }
              }),
              200);
        }
        if (req.url.host == 'result.example.com') {
          return http.Response.bytes(
              utf8.encode(jsonEncode({
                'transcripts': [
                  {
                    'channel_id': 0,
                    'sentences': [
                      {'begin_time': 100, 'end_time': 3820, 'text': 'Good morning, everyone.'},
                      {'begin_time': 4000, 'end_time': 9000, 'text': 'Today I talk about permafrost.'},
                      {'begin_time': 9000, 'end_time': 9100, 'text': '  '},
                    ]
                  }
                ]
              })),
              200);
        }
        return http.Response('not found', 404);
      });
      final stages = <String>[];
      final asr = FileTranscriber(apiKey: 'sk-asr', client: client, pollEvery: Duration.zero);
      final s = await asr.transcribe(audio, progress: stages.add);
      expect(s.map((e) => (e.start, e.end, e.text)).toList(), [
        (100, 3820, 'Good morning, everyone.'),
        (4000, 9000, 'Today I talk about permafrost.'),
      ]);
      expect(polls, 2);
      expect(calls.where((c) => c.startsWith('GET dashscope.aliyuncs.com/api/v1/tasks')).length, 1, reason: 'GET 被拒后改用 POST，不再试 GET');
      expect(stages.first, '正在上传…');
      expect(calls.first, 'GET dashscope.aliyuncs.com/api/v1/uploads');
    });

    test('服务地址只取域名', () {
      expect(FileTranscriber(apiKey: 'k', baseUrl: '').base, 'https://dashscope.aliyuncs.com');
      expect(FileTranscriber(apiKey: 'k', baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1/').base, 'https://dashscope.aliyuncs.com');
      expect(FileTranscriber(apiKey: 'k', baseUrl: 'https://dashscope-intl.aliyuncs.com').base, 'https://dashscope-intl.aliyuncs.com');
    });

    test('识别失败时给出原因', () async {
      final dir = await Directory.systemTemp.createTemp('hs_asr');
      addTearDown(() => dir.delete(recursive: true));
      final audio = File('${dir.path}/a.mp3')..writeAsBytesSync([1, 2, 3]);
      final asr = FileTranscriber(
          apiKey: 'bad',
          client: MockClient((req) async => http.Response(jsonEncode({'code': 'InvalidApiKey', 'message': 'Invalid API-key provided.'}), 401)));
      expect(() => asr.transcribe(audio), throwsA(predicate((e) => '$e'.contains('Invalid API-key') && '$e'.contains('401'))));
    });

    test('听写批改：按词对齐', () {
      final (words, score) = gradeDictation('The runoff increased by 20 percent.', 'the run off increased 20 percent');
      expect(words.map((w) => '${w.$1}:${w.$2 ? 1 : 0}').join(' '), 'The:1 runoff:0 increased:1 by:0 20:1 percent:1');
      expect(score, closeTo(4 / 6, 1e-9));
      expect(gradeDictation('Hello world', '').$2, 0);
      expect(gradeDictation('', 'x').$2, 0);
    });

    testWidgets('逐句精听：没有原音频时用朗读，听写批改', (tester) async {
      final app = AppState.test(content: loadContent());
      app.docs.put('listen', 'l1', {
        'title': 'AGU talk',
        'ext': 'mp3',
        'device': 'other-device',
        'sentences': [
          {'s': 0, 'e': 3000, 't': 'Good morning, everyone.'},
          {'s': 3000, 'e': 7000, 't': 'Today I talk about permafrost.'},
        ],
        'zh': <String>[],
      });
      await show(tester, app, const ListeningPage());
      expect(find.text('AGU talk'), findsOneWidget);
      expect(find.textContaining('音频在另一台设备上'), findsOneWidget);
      await tester.tap(find.text('AGU talk'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 / 2 句'), findsOneWidget);
      expect(find.text('Good morning, everyone.'), findsNothing, reason: '默认不看原文');
      await tester.enterText(find.byType(TextField), 'good morning every one');
      await tester.tap(find.text('批改'));
      await tester.pumpAndSettle();
      expect(find.text('听对 67%'), findsOneWidget);
      expect(find.text('Good morning, everyone.'), findsOneWidget, reason: '批改后显示原文');
      expect(app.docs.records('dictation').single['score'], 67);
      await tester.tap(find.byIcon(Icons.skip_next));
      await tester.pumpAndSettle();
      expect(find.text('第 2 / 2 句'), findsOneWidget);
      expect(find.textContaining('听对'), findsNothing);
    });
  });

  group('论文播客', () {
    test('论文材料：太长时保留开头和结尾', () {
      final paras = [for (var i = 0; i < 400; i++) 'Paragraph $i ${'x' * 100}'];
      final m = paperMaterial(paras, max: 10000);
      expect(m.length, lessThan(10100));
      expect(m, startsWith('Paragraph 0 '));
      expect(m, contains('[...]'));
      expect(m, endsWith('x' * 100));
      expect(m, contains('Paragraph 399'));
      expect(paperMaterial(['a', ' ', 'b']), 'a\n\nb');
    });

    test('导出音频：双声、英中英、统一采样率', () async {
      final asked = <String>[];
      Future<Pcm?> tts(String text, bool male, String lang) async {
        asked.add('${male ? 'M' : 'F'}-$lang-$text');
        return lang == 'zh' ? Pcm(Int16List(2400), 24000) : Pcm(Int16List(1600), 16000);
      }

      final lines = podcastLines({
        'lines': [
          {'speaker': 'b', 'en': 'Why does it matter?', 'zh': '为什么重要？'},
          {'speaker': 'A', 'en': 'Because water supply depends on it.', 'zh': ''},
          {'speaker': 'A', 'en': ' ', 'zh': 'x'},
        ]
      });
      expect(lines.map((l) => l.name).toList(), ['Ben', 'Amy']);
      final wav = await renderPodcast(tts, lines, ece: true);
      expect(asked, [
        'M-en-Why does it matter?',
        'M-zh-为什么重要？',
        'M-en-Why does it matter?',
        'F-en-Because water supply depends on it.',
      ]);
      final pcm = parseWav(wav);
      expect(pcm.sampleRate, 24000);
      // 英文 0.1 秒（16k → 24k 是 2400 点），中文 0.1 秒，每段后停 0.6 秒
      expect(pcm.samples.length, 4 * 2400 + 4 * 14400);
      final plain = parseWav(await renderPodcast(tts, lines));
      expect(plain.samples.length, 2 * 2400 + 2 * 8400);
      expect(() => renderPodcast((a, b, c) async => null, lines), throwsA(predicate((e) => '$e'.contains('云端朗读'))));
    });

    testWidgets('从阅读页生成播客，听力页里能找到', (tester) async {
      final seen = <String>[];
      final app = AppState.test(content: loadContent(), llmClient: podcastLlm(seen));
      await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk-test'));
      await show(
          tester,
          app,
          const PodcastPage(
              paperKey: 'rec-42', title: 'Permafrost thaw and runoff', paras: ['Abstract. Permafrost is thawing.', 'We find runoff increases.']));
      expect(find.text('生成播客'), findsOneWidget);
      await tester.tap(find.text('8 分钟'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('生成播客'));
      await tester.pumpAndSettle();
      expect(seen.single, contains('8-minute podcast episode'));
      expect(seen.single, contains('We find runoff increases.'));
      expect(find.text('So what is this paper about?'), findsOneWidget);
      expect(find.text('permafrost thaw  多年冻土融化'), findsOneWidget);
      expect(find.text('导出音频（英中英）'), findsOneWidget);
      final saved = app.docs.get('podcast', 'rec-42')!;
      expect(saved['minutes'], 8);
      expect((saved['lines'] as List).length, 4);

      await show(tester, app, const ListeningPage());
      expect(find.text('Permafrost thaw and runoff'), findsOneWidget);
      expect(find.textContaining('4 段对话'), findsOneWidget);
      await tester.tap(find.text('Permafrost thaw and runoff'));
      await tester.pumpAndSettle();
      expect(find.text('生成播客'), findsNothing, reason: '从列表进入没有正文，只能播放');
      expect(find.text('It looks at how permafrost thaw changes river runoff.'), findsOneWidget);
    });
  });
}
