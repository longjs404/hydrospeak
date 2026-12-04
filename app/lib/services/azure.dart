import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/util.dart';
import 'speech.dart';
import 'wav.dart';

/// Azure 语音：朗读（神经语音，美式口音）、识别、发音评测（准确度、流利度、完整度、韵律）。
class AzureSpeech implements TtsProvider, AsrProvider, PronProvider {
  AzureSpeech({
    required this.key,
    required this.region,
    required this.voice,
    required this.voiceMale,
    this.voiceZh = 'zh-CN-XiaoxiaoNeural',
    this.voiceZhMale = 'zh-CN-YunxiNeural',
    http.Client? client,
    this.timeout = const Duration(seconds: 40),
  }) : _http = client ?? http.Client();

  final String key;
  final String region;
  final String voice;
  final String voiceMale;
  final String voiceZh;
  final String voiceZhMale;
  final Duration timeout;
  final http.Client _http;

  @override
  String get id => 'azure';

  @override
  String get label => 'Azure';

  @override
  bool get supportsRate => true;

  static String escapeXml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String ssml(String text, String voice, double rate, {String lang = 'en'}) {
    final pct = ((rate - 1) * 100).round();
    final r = pct == 0 ? '0%' : (pct > 0 ? '+$pct%' : '$pct%');
    return "<speak version='1.0' xml:lang='${lang == 'zh' ? 'zh-CN' : 'en-US'}'><voice name='${escapeXml(voice)}'>"
        "<prosody rate='$r'>${escapeXml(text)}</prosody></voice></speak>";
  }

  @override
  Future<TtsAudio> synthesize(String text, {bool male = false, double rate = 1.0, bool wav = false, String lang = 'en'}) async {
    final v = lang == 'zh' ? (male ? voiceZhMale : voiceZh) : (male ? voiceMale : voice);
    final r = await _http
        .post(Uri.parse('https://$region.tts.speech.microsoft.com/cognitiveservices/v1'),
            headers: {
              'Ocp-Apim-Subscription-Key': key,
              'Content-Type': 'application/ssml+xml',
              'X-Microsoft-OutputFormat': wav ? 'riff-16khz-16bit-mono-pcm' : 'audio-24khz-48kbitrate-mono-mp3',
              'User-Agent': 'HydroSpeak',
            },
            body: utf8.encode(ssml(text, v, rate, lang: lang)))
        .timeout(timeout);
    if (r.statusCode != 200) throw SpeechException(_err(r));
    return TtsAudio(r.bodyBytes, wav ? 'wav' : 'mp3');
  }

  Uri _sttUri() => Uri.parse(
      'https://$region.stt.speech.microsoft.com/speech/recognition/conversation/cognitiveservices/v1'
      '?language=en-US&format=detailed');

  Future<Map<String, dynamic>> _recognize(Pcm pcm, {String? pronHeader}) async {
    final r = await _http
        .post(_sttUri(),
            headers: {
              'Ocp-Apim-Subscription-Key': key,
              'Content-Type': 'audio/wav; codecs=audio/pcm; samplerate=16000',
              'Accept': 'application/json',
              'Pronunciation-Assessment': ?pronHeader,
            },
            body: buildWav(pcm))
        .timeout(timeout);
    if (r.statusCode != 200) throw SpeechException(_err(r));
    final j = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
    final status = asStr(j['RecognitionStatus']);
    if (status == 'NoMatch' || status == 'InitialSilenceTimeout') return {...j, 'DisplayText': ''};
    if (status != 'Success') throw SpeechException('识别失败：$status');
    return j;
  }

  @override
  Future<String> transcribe(Pcm pcm, {String context = ''}) async {
    final parts = <String>[];
    for (final seg in splitPcm(pcm, 55)) {                 // 短音频接口每次最多 60 秒
      final j = await _recognize(seg);
      final best = asList(j['NBest']).map(asMap).firstOrNull;
      final text = asStr(best?['Display'] ?? j['DisplayText']);
      if (text.isNotEmpty) parts.add(text);
    }
    return parts.join(' ');
  }

  static String pronHeaderFor(String reference) => base64Encode(utf8.encode(jsonEncode({
        'ReferenceText': reference,
        'GradingSystem': 'HundredMark',
        'Granularity': 'Phoneme',
        'Dimension': 'Comprehensive',
        'EnableMiscue': 'True',
        'EnableProsodyAssessment': 'True',
        'PhonemeAlphabet': 'IPA',
      })));

  static double? _score(Map<String, dynamic> m, String name) =>
      asDouble(asMap(m['PronunciationAssessment'])[name] ?? m[name]);

  static PronResult parsePron(Map<String, dynamic> j) {
    final best = asList(j['NBest']).map(asMap).firstOrNull ?? const <String, dynamic>{};
    final words = [
      for (final w in asList(best['Words']).map(asMap))
        WordScore(
          asStr(w['Word']),
          _score(w, 'AccuracyScore'),
          switch (asStr(asMap(w['PronunciationAssessment'])['ErrorType'] ?? w['ErrorType'])) {
            'Omission' => 'omission',
            'Insertion' => 'insertion',
            'Mispronunciation' => 'mispronunciation',
            _ => '',
          },
          phonemes: [
            for (final p in asList(w['Phonemes']).map(asMap)) (asStr(p['Phoneme']), _score(p, 'AccuracyScore')),
          ],
        ),
    ];
    return PronResult(
      provider: 'Azure',
      overall: _score(best, 'PronScore'),
      accuracy: _score(best, 'AccuracyScore'),
      fluency: _score(best, 'FluencyScore'),
      completeness: _score(best, 'CompletenessScore'),
      prosody: _score(best, 'ProsodyScore'),
      recognized: asStr(best['Display'] ?? j['DisplayText']),
      words: words,
    );
  }

  @override
  Future<PronResult> assess(Pcm pcm, String reference) async {
    if (pcm.seconds <= 29) {
      return parsePron(await _recognize(pcm, pronHeader: pronHeaderFor(reference)));
    }
    // 超过 30 秒（段落朗读）：按句子分组评测，再按时长加权合并
    throw SpeechException('一次评测最多 30 秒，请分句跟读');
  }

  static String _err(http.Response r) {
    final body = utf8.decode(r.bodyBytes, allowMalformed: true);
    return switch (r.statusCode) {
      401 => 'Azure 密钥或区域不对（401）',
      403 => 'Azure 拒绝访问（403），请检查区域是否与密钥一致',
      429 => 'Azure 调用太频繁或额度用完（429）',
      _ => 'Azure 返回 ${r.statusCode}${body.isEmpty ? '' : '：${body.length > 120 ? body.substring(0, 120) : body}'}',
    };
  }
}

Uint8List concatWav(List<Uint8List> parts) {
  final pcms = parts.map(parseWav).toList();
  if (pcms.isEmpty) return Uint8List(0);
  final rate = pcms.first.sampleRate;
  final all = <int>[];
  for (final p in pcms) {
    all.addAll(resample(p, rate).samples);
  }
  return buildWav(Pcm(Int16List.fromList(all), rate));
}
