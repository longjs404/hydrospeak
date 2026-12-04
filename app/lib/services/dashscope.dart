import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/util.dart';
import 'azure.dart' show concatWav;
import 'speech.dart';
import 'wav.dart';

/// 阿里云百炼：千问语音识别（qwen3-asr-flash，单次最长 5 分钟）与千问语音合成（qwen3-tts-flash）。
class DashScopeSpeech implements TtsProvider, AsrProvider {
  DashScopeSpeech({
    required this.apiKey,
    required String baseUrl,
    required this.asrModel,
    required this.ttsModel,
    required this.voice,
    required this.voiceMale,
    this.voiceZh = 'Cherry',
    this.voiceZhMale = 'Ethan',
    http.Client? client,
    this.timeout = const Duration(seconds: 60),
  })  : base = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _http = client ?? http.Client();

  final String apiKey;
  final String base;
  final String asrModel;
  final String ttsModel;
  final String voice;
  final String voiceMale;
  final String voiceZh;
  final String voiceZhMale;
  final Duration timeout;
  final http.Client _http;

  @override
  String get id => 'dashscope';

  @override
  String get label => '通义千问';

  @override
  bool get supportsRate => false;

  Map<String, String> get _headers => {'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json'};

  /// 单次最多 600 字符：长文按句子拆开分别合成后拼接。
  static List<String> chunkText(String text, {int max = 550}) {
    final out = <String>[];
    var buf = '';
    for (final s in splitSentences(text)) {
      if (buf.isNotEmpty && buf.length + s.length + 1 > max) {
        out.add(buf);
        buf = '';
      }
      if (s.length > max) {
        for (var i = 0; i < s.length; i += max) {
          out.add(s.substring(i, i + max > s.length ? s.length : i + max));
        }
      } else {
        buf = buf.isEmpty ? s : '$buf $s';
      }
    }
    if (buf.isNotEmpty) out.add(buf);
    return out;
  }

  @override
  Future<TtsAudio> synthesize(String text, {bool male = false, double rate = 1.0, bool wav = false, String lang = 'en'}) async {
    final v = lang == 'zh' ? (male ? voiceZhMale : voiceZh) : (male ? voiceMale : voice);
    final parts = <Uint8List>[];
    for (final chunk in chunkText(text)) {
      final r = await _http
          .post(Uri.parse('$base/api/v1/services/aigc/multimodal-generation/generation'),
              headers: _headers,
              body: jsonEncode({
                'model': ttsModel,
                'input': {'text': chunk, 'voice': v, 'language_type': lang == 'zh' ? 'Chinese' : 'English'},
              }))
          .timeout(timeout);
      if (r.statusCode != 200) throw SpeechException(_err(r));
      final audio = asMap(asMap(asMap(jsonDecode(utf8.decode(r.bodyBytes)))['output'])['audio']);
      final data = asStr(audio['data']);
      if (data.isNotEmpty) {
        parts.add(base64Decode(data));
      } else {
        final url = asStr(audio['url']);
        if (url.isEmpty) throw SpeechException('通义千问没有返回音频');
        final a = await _http.get(Uri.parse(url)).timeout(timeout);
        if (a.statusCode != 200) throw SpeechException('下载合成音频失败（${a.statusCode}）');
        parts.add(a.bodyBytes);
      }
    }
    return TtsAudio(parts.length == 1 ? parts.first : concatWav(parts), 'wav');
  }

  Future<String> _asrOnce(Pcm pcm, String context, {required bool withContext}) async {
    final r = await _http
        .post(Uri.parse('$base/compatible-mode/v1/chat/completions'),
            headers: _headers,
            body: jsonEncode({
              'model': asrModel,
              'messages': [
                if (withContext && context.isNotEmpty) {'role': 'system', 'content': context},
                {
                  'role': 'user',
                  'content': [
                    {
                      'type': 'input_audio',
                      'input_audio': {'data': 'data:audio/wav;base64,${base64Encode(buildWav(pcm))}'},
                    },
                  ],
                },
              ],
              'stream': false,
              'asr_options': {'language': 'en', 'enable_itn': false},
            }))
        .timeout(timeout);
    if (r.statusCode == 400 && withContext && context.isNotEmpty) {
      return _asrOnce(pcm, context, withContext: false);       // 个别版本不接受上下文：去掉再试
    }
    if (r.statusCode != 200) throw SpeechException(_err(r));
    final choices = asList(asMap(jsonDecode(utf8.decode(r.bodyBytes)))['choices']);
    if (choices.isEmpty) return '';
    return asStr(asMap(asMap(choices.first)['message'])['content']).trim();
  }

  @override
  Future<String> transcribe(Pcm pcm, {String context = ''}) async {
    final parts = <String>[];
    for (final seg in splitPcm(pcm, 170)) {                 // Base64 后不能超过 10 MB：每段 3 分钟以内
      final t = await _asrOnce(seg, context, withContext: true);
      if (t.isNotEmpty) parts.add(t);
    }
    return parts.join(' ');
  }

  static String _err(http.Response r) {
    var msg = '';
    try {
      final m = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
      msg = asStr(m['message'] ?? asMap(m['error'])['message']);
    } catch (_) {}
    return switch (r.statusCode) {
      401 => '通义千问 API Key 不对（401）',
      429 => '通义千问调用太频繁或额度用完（429）',
      _ => '通义千问返回 ${r.statusCode}${msg.isEmpty ? '' : '：$msg'}',
    };
  }
}
