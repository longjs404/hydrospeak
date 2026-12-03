import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:async/async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/services/azure.dart';
import 'package:hydrospeak/services/dashscope.dart';
import 'package:hydrospeak/services/llm.dart';
import 'package:hydrospeak/services/speech.dart';
import 'package:hydrospeak/services/wav.dart';
import 'package:hydrospeak/services/xfyun.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

http.Response jsonResp(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status,
    headers: {'content-type': 'application/json; charset=utf-8'});

/// 正弦波测试音频（有声音，能通过“没听到声音”的检查）
Pcm tone({double seconds = 1.5, int rate = 16000}) {
  final n = (seconds * rate).round();
  final s = Int16List(n);
  for (var i = 0; i < n; i++) {
    s[i] = (8000 * sin(2 * pi * 440 * i / rate)).round();
  }
  return Pcm(s, rate);
}

/// 假的 WebSocket：客户端发一帧，服务端按 [onMessage] 回复。
class FakeWs with StreamChannelMixin implements WebSocketChannel {
  FakeWs(this.onMessage) {
    _client.stream.listen((m) {
      sent.add(jsonDecode(m as String) as Map<String, dynamic>);
      for (final r in onMessage(sent.last, sent.length)) {
        _server.add(jsonEncode(r));
      }
    }, onDone: _server.close);
  }

  final List<Map<String, dynamic>> Function(Map<String, dynamic> msg, int n) onMessage;
  final List<Map<String, dynamic>> sent = [];
  final StreamController<Object?> _server = StreamController();
  final StreamController<Object?> _client = StreamController();

  @override
  Future<void> get ready => Future.value();

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Stream get stream => _server.stream;

  @override
  WebSocketSink get sink => _FakeSink(_client);
}

class _FakeSink extends DelegatingStreamSink<Object?> implements WebSocketSink {
  _FakeSink(StreamController<Object?> c) : super(c.sink);

  @override
  Future close([int? closeCode, String? closeReason]) => super.close();
}

void main() {
  group('WAV', () {
    test('往返与重采样', () {
      final p = tone(seconds: 0.5, rate: 44100);
      final wav = buildWav(p);
      final back = parseWav(wav);
      expect(back.sampleRate, 44100);
      expect(back.samples.length, p.samples.length);
      final n = normalizeWav(wav);
      expect(n.sampleRate, 16000);
      expect(n.seconds, closeTo(0.5, 0.01));
      expect(voicedSeconds(n), greaterThan(0.4));
      expect(voicedSeconds(Pcm(Int16List(16000), 16000)), 0);
    });

    test('立体声 → 单声道', () {
      final frames = 1600;
      final data = ByteData(frames * 4);
      for (var i = 0; i < frames; i++) {
        data.setInt16(i * 4, 1000, Endian.little);
        data.setInt16(i * 4 + 2, 3000, Endian.little);
      }
      final header = buildWav(Pcm(Int16List(0), 16000));
      final h = ByteData.sublistView(Uint8List.fromList(header));
      h.setUint16(22, 2, Endian.little);
      h.setUint32(28, 16000 * 4, Endian.little);
      h.setUint16(32, 4, Endian.little);
      h.setUint32(40, frames * 4, Endian.little);
      final wav = Uint8List.fromList([...h.buffer.asUint8List(), ...data.buffer.asUint8List()]);
      final p = parseWav(wav);
      expect(p.samples.length, frames);
      expect(p.samples.first, closeTo(2000, 2));
    });

    test('按时长切段', () {
      final parts = splitPcm(tone(seconds: 130), 55);
      expect(parts.length, 3);
      expect(parts.every((p) => p.seconds <= 55.01), isTrue);
      expect(parts.fold<double>(0, (a, p) => a + p.seconds), closeTo(130, 0.01));
    });
  });

  group('大模型', () {
    test('DeepSeek 关闭思考模式；某家失败时自动换下一家', () async {
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        final b = jsonDecode(req.body) as Map<String, dynamic>;
        bodies.add(b);
        if (req.url.host == 'api.deepseek.com') return jsonResp({'error': {'message': 'Insufficient Balance'}}, 402);
        return jsonResp({
          'choices': [
            {'message': {'role': 'assistant', 'content': '{"ok": true}'}},
          ],
        });
      });
      final cfg = ProviderConfig()
        ..set('deepseek', 'api_key', 'sk-ds')
        ..set('dashscope', 'api_key', 'sk-qw');
      final router = LlmRouter(() => buildLlmProviders(cfg, client: client));
      final r = await router.chatJson([const ChatMsg.user('json please')]);
      expect(r, {'ok': true});
      expect(router.lastProvider, '通义千问');
      expect(bodies.first['thinking'], {'type': 'disabled'});
      expect(bodies.first['model'], 'deepseek-flash');
      expect(bodies.last['enable_thinking'], false);
      expect(bodies.last['response_format'], {'type': 'json_object'});
    });

    test('没有配置时给出中文提示', () async {
      final router = LlmRouter(() => buildLlmProviders(ProviderConfig()));
      expect(() => router.chat([const ChatMsg.user('hi')]), throwsA(isA<AiException>().having((e) => e.message, 'msg', contains('API Key'))));
    });
  });

  group('Azure', () {
    test('朗读请求与发音评测解析', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        if (req.url.host.contains('tts')) return http.Response.bytes([1, 2, 3, 4], 200);
        final pa = jsonDecode(utf8.decode(base64Decode(req.headers['Pronunciation-Assessment']!))) as Map;
        expect(pa['ReferenceText'], 'Good morning.');
        expect(pa['EnableProsodyAssessment'], 'True');
        return jsonResp({
          'RecognitionStatus': 'Success',
          'DisplayText': 'Good morning.',
          'NBest': [
            {
              'Display': 'Good morning.',
              'AccuracyScore': 90.0,
              'FluencyScore': 80.0,
              'CompletenessScore': 100.0,
              'PronScore': 86.5,
              'ProsodyScore': 75.0,
              'Words': [
                {'Word': 'good', 'AccuracyScore': 95.0, 'ErrorType': 'None'},
                {'Word': 'morning', 'AccuracyScore': 52.0, 'ErrorType': 'Mispronunciation'},
              ],
            },
          ],
        });
      });
      final az = AzureSpeech(key: 'k', region: 'eastasia', voice: 'en-US-AvaNeural', voiceMale: 'en-US-AndrewNeural', client: client);
      final audio = await az.synthesize('Rock & <roll>', rate: 0.8, male: true);
      expect(audio.ext, 'mp3');
      expect(seen.url.toString(), 'https://eastasia.tts.speech.microsoft.com/cognitiveservices/v1');
      expect(seen.headers['Ocp-Apim-Subscription-Key'], 'k');
      expect(seen.body, contains("en-US-AndrewNeural"));
      expect(seen.body, contains("rate='-20%'"));
      expect(seen.body, contains('Rock &amp; &lt;roll&gt;'));
      final r = await az.assess(tone(), 'Good morning.');
      expect(seen.url.queryParameters['language'], 'en-US');
      expect(seen.headers['Content-Type'], startsWith('audio/wav'));
      expect(r.overall, 86.5);
      expect(r.prosody, 75.0);
      expect(r.words.last.error, 'mispronunciation');
      expect(r.suggestedRating, 3);
    });

    test('SDK 风格（嵌套 PronunciationAssessment）也能解析', () {
      final r = AzureSpeech.parsePron({
        'NBest': [
          {
            'Display': 'x',
            'PronunciationAssessment': {'AccuracyScore': 70, 'FluencyScore': 60, 'CompletenessScore': 90, 'PronScore': 68},
            'Words': [
              {'Word': 'x', 'PronunciationAssessment': {'AccuracyScore': 70, 'ErrorType': 'Omission'}},
            ],
          },
        ],
      });
      expect(r.overall, 68);
      expect(r.words.single.error, 'omission');
      expect(r.suggestedRating, 3);                          // 65～88 分建议“记得”
    });
  });

  group('通义千问', () {
    test('合成：返回音频链接时下载；识别：Base64 音频与语言参数，上下文被拒时去掉重试', () async {
      final asrBodies = <Map<String, dynamic>>[];
      final wavBytes = buildWav(tone(seconds: 0.3));
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/multimodal-generation/generation')) {
          final b = jsonDecode(req.body) as Map;
          expect(b['model'], 'qwen3-tts-flash');
          expect(b['input']['voice'], 'Jennifer');
          expect(b['input']['language_type'], 'English');
          return jsonResp({
            'output': {'audio': {'url': 'https://oss.example.com/a.wav', 'data': ''}},
          });
        }
        if (req.url.host == 'oss.example.com') return http.Response.bytes(wavBytes, 200);
        if (req.url.path.endsWith('/compatible-mode/v1/chat/completions')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          asrBodies.add(b);
          if ((b['messages'] as List).length > 1) return jsonResp({'message': 'system not allowed'}, 400);
          return jsonResp({
            'choices': [
              {'message': {'content': 'Permafrost thaw increases baseflow.'}},
            ],
          });
        }
        return http.Response('not found', 404);
      });
      final ds = DashScopeSpeech(
          apiKey: 'sk', baseUrl: 'https://dashscope.aliyuncs.com/', asrModel: 'qwen3-asr-flash', ttsModel: 'qwen3-tts-flash',
          voice: 'Jennifer', voiceMale: 'Ryan', client: client);
      final a = await ds.synthesize('Hello there.');
      expect(a.ext, 'wav');
      expect(a.bytes, wavBytes);
      final text = await ds.transcribe(tone(), context: 'terms: permafrost');
      expect(text, 'Permafrost thaw increases baseflow.');
      expect(asrBodies.length, 2);
      expect(asrBodies.first['asr_options'], {'language': 'en', 'enable_itn': false});
      final audio = ((asrBodies.last['messages'] as List).single['content'] as List).single['input_audio']['data'] as String;
      expect(audio, startsWith('data:audio/wav;base64,UklGR'));
    });

    test('长文按句子拆分（单次 600 字符以内）', () {
      final long = List.filled(40, 'Glacier meltwater sustains streamflow in spring.').join(' ');
      final parts = DashScopeSpeech.chunkText(long);
      expect(parts.length, greaterThan(3));
      expect(parts.every((p) => p.length <= 550), isTrue);
      expect(parts.join(' '), long);
    });
  });

  group('讯飞', () {
    test('鉴权地址', () {
      final u = xfyunAuthUrl('iat-api.xfyun.cn', '/v2/iat', 'key123', 'secret456', now: DateTime.utc(2026, 12, 4, 8));
      expect(u.scheme, 'wss');
      expect(u.queryParameters['host'], 'iat-api.xfyun.cn');
      expect(u.queryParameters['date'], 'Fri, 04 Dec 2026 08:00:00 GMT');
      final auth = utf8.decode(base64Decode(u.queryParameters['authorization']!));
      expect(auth, startsWith('api_key="key123", algorithm="hmac-sha256", headers="host date request-line", signature="'));
    });

    test('英文听写结果拼接', () {
      expect(joinEnglishTokens(['Permafrost', 'thaw', 'increases', 'baseflow', '.', 'It', "'s", 'clear', '!']),
          "Permafrost thaw increases baseflow. It's clear!");
    });

    test('评测 XML（5 分制换算成百分制）', () {
      const xml = '''<?xml version="1.0" ?><xml_result><read_sentence lan="en" type="study" version="7,0,0,1024">
<rec_paper><read_chapter accuracy_score="4.2" beg_pos="0" content="Glacier melt" end_pos="120" except_info="0"
fluency_score="3.9" integrity_score="5.0" is_rejected="false" standard_score="4.0" total_score="4.1" word_count="2">
<sentence content="Glacier melt" total_score="4.1" index="0"><word content="sil" dp_message="0"/>
<word beg_pos="10" content="glacier" dp_message="0" total_score="4.5"/>
<word beg_pos="60" content="melt" dp_message="16" total_score="0"/></sentence></read_chapter></rec_paper></read_sentence></xml_result>''';
      final r = parseIseXml(xml);
      expect(r.overall, closeTo(82, 0.01));
      expect(r.fluency, closeTo(78, 0.01));
      expect(r.completeness, closeTo(100, 0.01));
      expect(r.words.map((w) => w.word), ['glacier', 'melt']);
      expect(r.words.last.error, 'omission');
      expect(() => parseIseXml(xml.replaceFirst('is_rejected="false"', 'is_rejected="true"')), throwsA(isA<SpeechException>()));
    });

    test('听写会话：分帧发送、收集结果', () async {
      FakeWs? ws;
      final xf = XfyunSpeech(
        appId: 'app',
        apiKey: 'k',
        apiSecret: 's',
        voice: 'xiaoyan',
        voiceMale: 'xiaoyan',
        connect: (uri) {
          expect(uri.host, 'iat-api.xfyun.cn');
          return ws = FakeWs((m, n) {
            final status = m['data']['status'] as int;
            if (status == 0) {
              return [
                {'code': 0, 'data': {'status': 1, 'result': {'ws': [{'cw': [{'w': 'Snowmelt'}]}, {'cw': [{'w': 'runoff'}]}]}}},
              ];
            }
            if (status == 2) {
              return [
                {'code': 0, 'data': {'status': 2, 'result': {'ws': [{'cw': [{'w': 'peaks'}]}, {'cw': [{'w': '.'}]}]}}},
              ];
            }
            return const [];
          });
        },
      );
      final text = await xf.transcribe(tone(seconds: 0.5));
      expect(text, 'Snowmelt runoff peaks.');
      expect(ws!.sent.first['business']['language'], 'en_us');
      expect(ws!.sent.first['common'], {'app_id': 'app'});
      expect(ws!.sent.last['data']['status'], 2);
      expect(ws!.sent.length, greaterThan(2));
    });

    test('错误码转成中文提示', () async {
      final xf = XfyunSpeech(
        appId: 'app',
        apiKey: 'k',
        apiSecret: 's',
        voice: 'x4_enus_test',
        voiceMale: 'x4_enus_test',
        connect: (_) => FakeWs((m, n) => [
              {'code': 11200, 'message': 'licc failed'},
            ]),
      );
      expect(() => xf.synthesize('hello'), throwsA(isA<SpeechException>().having((e) => e.message, 'm', contains('没有开通'))));
    });
  });

  group('语音路由', () {
    test('没有发音评测服务时用识别比对兜底', () async {
      final r = await AsrBasedPron((_) async => 'snowmelt runoff peak in may').assess(tone(), 'Snowmelt runoff peaks in May');
      expect(r.completeness, closeTo(80, 0.1));
      expect(r.words.where((w) => w.error == 'omission').map((w) => w.word), ['peaks']);
    });
  });
}
