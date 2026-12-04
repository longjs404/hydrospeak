import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xml/xml.dart';

import '../core/util.dart';
import 'speech.dart';
import 'wav.dart';

/// 讯飞开放平台 WebSocket 接口的鉴权地址（HMAC-SHA256，签名 host、date、request-line）。
Uri xfyunAuthUrl(String host, String path, String apiKey, String apiSecret, {DateTime? now}) {
  final date = HttpDate.format((now ?? DateTime.now()).toUtc());
  final origin = 'host: $host\ndate: $date\nGET $path HTTP/1.1';
  final signature = base64Encode(Hmac(sha256, utf8.encode(apiSecret)).convert(utf8.encode(origin)).bytes);
  final auth = 'api_key="$apiKey", algorithm="hmac-sha256", headers="host date request-line", signature="$signature"';
  return Uri(
    scheme: 'wss',
    host: host,
    path: path,
    queryParameters: {'authorization': base64Encode(utf8.encode(auth)), 'date': date, 'host': host},
  );
}

/// 讯飞返回的英文听写结果是一个个词，这里按英文习惯加空格。
String joinEnglishTokens(Iterable<String> tokens) {
  final b = StringBuffer();
  for (final raw in tokens) {
    final w = raw.trim();
    if (w.isEmpty) continue;
    final punct = RegExp(r'''^[.,!?;:%)\]'"]+$''').hasMatch(w) || w.startsWith("'");
    if (b.isNotEmpty && !punct) b.write(' ');
    b.write(w);
  }
  return b.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 解析语音评测（英文 read_sentence）返回的 XML。英文分数是 5 分制，统一换算成百分制。
PronResult parseIseXml(String xmlText) {
  final doc = XmlDocument.parse(xmlText);
  XmlElement? pick(String name) => doc.findAllElements(name).firstOrNull;
  final top = pick('read_chapter') ?? pick('sentence') ?? pick('read_sentence');
  if (top == null) throw SpeechException('讯飞评测结果无法解析');
  final rejected = doc.findAllElements('read_chapter').any((e) => e.getAttribute('is_rejected') == 'true');
  final except = top.getAttribute('except_info') ?? '0';
  if (except == '28673') throw SpeechException('没有听到声音或音量太小，请靠近麦克风再读一遍');
  if (rejected) throw SpeechException('讯飞判定这段录音与原句差别太大，请照着句子再读一遍');
  double? attr(String n) => double.tryParse(top.getAttribute(n) ?? '');
  final scores = {
    'total': attr('total_score'),
    'accuracy': attr('accuracy_score'),
    'fluency': attr('fluency_score'),
    'integrity': attr('integrity_score'),
    'standard': attr('standard_score'),
  };
  final words = <WordScore>[];
  for (final w in doc.findAllElements('word')) {
    final content = (w.getAttribute('content') ?? '').trim();
    if (content.isEmpty || content == 'sil' || content == 'fil') continue;
    final dp = w.getAttribute('dp_message') ?? '0';
    words.add(WordScore(
      content,
      double.tryParse(w.getAttribute('total_score') ?? ''),
      switch (dp) {
        '16' => 'omission',
        '32' => 'insertion',
        '64' || '128' => 'mispronunciation',
        _ => '',
      },
    ));
  }
  final all = [...scores.values.whereType<double>(), ...words.map((w) => w.score).whereType<double>()];
  final fivePoint = all.isNotEmpty && all.every((v) => v <= 5.0001);
  double? norm(double? v) => v == null ? null : (fivePoint ? v * 20 : v);
  return PronResult(
    provider: '讯飞',
    overall: norm(scores['total']),
    accuracy: norm(scores['accuracy']),
    fluency: norm(scores['fluency']),
    completeness: norm(scores['integrity']),
    words: [for (final w in words) WordScore(w.word, norm(w.score), w.error)],
  );
}

class XfyunSpeech implements TtsProvider, AsrProvider, PronProvider {
  XfyunSpeech({
    required this.appId,
    required this.apiKey,
    required this.apiSecret,
    required this.voice,
    required this.voiceMale,
    this.voiceZh = 'xiaoyan',
    this.voiceZhMale = 'aisjiuxu',
    required this.connect,
    this.timeout = const Duration(seconds: 40),
  });

  final String appId;
  final String apiKey;
  final String apiSecret;
  final String voice;
  final String voiceMale;
  final String voiceZh;
  final String voiceZhMale;
  final WebSocketChannel Function(Uri) connect;
  final Duration timeout;

  @override
  String get id => 'xfyun';

  @override
  String get label => '讯飞';

  @override
  bool get supportsRate => true;

  /// 一次 WebSocket 会话：发送若干帧，收集返回直到 [isDone]。
  Future<List<Map<String, dynamic>>> _session(
      Uri uri, Future<void> Function(WebSocketSink sink) send, bool Function(Map<String, dynamic> m) isDone) async {
    final ch = connect(uri);
    await ch.ready.timeout(timeout, onTimeout: () => throw SpeechException('连接讯飞超时'));
    final msgs = <Map<String, dynamic>>[];
    final done = Completer<void>();
    final sub = ch.stream.listen((raw) {
      final m = asMap(jsonDecode(raw is String ? raw : utf8.decode(raw as List<int>)));
      final code = asInt(m['code']);
      if (code != 0) {
        if (!done.isCompleted) {
          done.completeError(SpeechException(switch (code) {
            11200 => '讯飞：这个发音人或功能没有开通（11200），请在讯飞控制台添加',
            10313 || 10106 => '讯飞：参数或 APPID 不对（$code）',
            _ => '讯飞返回错误 $code：${asStr(m['message'])}',
          }));
        }
        return;
      }
      msgs.add(m);
      if (isDone(m) && !done.isCompleted) done.complete();
    }, onError: (Object e) {
      if (!done.isCompleted) done.completeError(SpeechException('讯飞连接出错：$e'));
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    });
    try {
      await send(ch.sink);
      await done.future.timeout(timeout, onTimeout: () => throw SpeechException('讯飞响应超时'));
    } finally {
      await sub.cancel();
      await ch.sink.close();
    }
    return msgs;
  }

  @override
  Future<TtsAudio> synthesize(String text, {bool male = false, double rate = 1.0, bool wav = false, String lang = 'en'}) async {
    final uri = xfyunAuthUrl('tts-api.xfyun.cn', '/v2/tts', apiKey, apiSecret);
    final msgs = await _session(uri, (sink) async {
      sink.add(jsonEncode({
        'common': {'app_id': appId},
        'business': {
          'aue': 'raw',
          'auf': 'audio/L16;rate=16000',
          'vcn': lang == 'zh' ? (male ? voiceZhMale : voiceZh) : (male ? voiceMale : voice),
          'speed': (50 * rate).clamp(0, 100).round(),
          'volume': 50,
          'pitch': 50,
          'tte': 'UTF8',
        },
        'data': {'status': 2, 'text': base64Encode(utf8.encode(text))},
      }));
    }, (m) => asInt(asMap(m['data'])['status']) == 2);
    final pcm = BytesBuilder();
    for (final m in msgs) {
      final a = asStr(asMap(m['data'])['audio']);
      if (a.isNotEmpty) pcm.add(base64Decode(a));
    }
    final bytes = pcm.toBytes();
    if (bytes.isEmpty) throw SpeechException('讯飞没有返回音频');
    return TtsAudio(buildWav(Pcm(Int16List.sublistView(Uint8List.fromList(bytes), 0, bytes.length - bytes.length % 2), 16000)), 'wav');
  }

  @override
  Future<String> transcribe(Pcm pcm, {String context = ''}) async {
    final parts = <String>[];
    for (final seg in splitPcm(pcm, 55)) {                 // 听写一次最长 60 秒
      parts.add(await _iat(seg));
    }
    return parts.where((t) => t.isNotEmpty).join(' ');
  }

  Future<String> _iat(Pcm pcm) async {
    final uri = xfyunAuthUrl('iat-api.xfyun.cn', '/v2/iat', apiKey, apiSecret);
    final data = pcm.bytes;
    const frame = 1280 * 4;
    final msgs = await _session(uri, (sink) async {
      var first = true;
      for (var i = 0; i < data.length; i += frame) {
        final chunk = data.sublist(i, i + frame > data.length ? data.length : i + frame);
        sink.add(jsonEncode({
          if (first) 'common': {'app_id': appId},
          if (first)
            'business': {'language': 'en_us', 'domain': 'iat', 'accent': 'mandarin', 'vad_eos': 5000},
          'data': {
            'status': first ? 0 : 1,
            'format': 'audio/L16;rate=16000',
            'encoding': 'raw',
            'audio': base64Encode(chunk),
          },
        }));
        first = false;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      sink.add(jsonEncode({
        if (first) 'common': {'app_id': appId},
        if (first) 'business': {'language': 'en_us', 'domain': 'iat', 'accent': 'mandarin'},
        'data': {'status': 2, 'format': 'audio/L16;rate=16000', 'encoding': 'raw', 'audio': ''},
      }));
    }, (m) => asInt(asMap(m['data'])['status']) == 2);
    final tokens = <String>[];
    for (final m in msgs) {
      final result = asMap(asMap(m['data'])['result']);
      for (final ws in asList(result['ws'])) {
        final cw = asList(asMap(ws)['cw']);
        if (cw.isNotEmpty) tokens.add(asStr(asMap(cw.first)['w']));
      }
    }
    return joinEnglishTokens(tokens);
  }

  @override
  Future<PronResult> assess(Pcm pcm, String reference) async {
    final uri = xfyunAuthUrl('ise-api.xfyun.cn', '/v2/open-ise', apiKey, apiSecret);
    final data = pcm.bytes;
    const frame = 6400;
    final msgs = await _session(uri, (sink) async {
      sink.add(jsonEncode({
        'common': {'app_id': appId},
        'business': {
          'sub': 'ise',
          'ent': 'en_vip',
          'category': 'read_sentence',
          'cmd': 'ssb',
          'aue': 'raw',
          'auf': 'audio/L16;rate=16000',
          'tte': 'utf-8',
          'rstcd': 'utf8',
          'ttp_skip': true,
          'text': '﻿[content]\n$reference',
        },
        'data': {'status': 0},
      }));
      final chunks = <Uint8List>[
        for (var i = 0; i < data.length; i += frame) data.sublist(i, i + frame > data.length ? data.length : i + frame),
      ];
      for (var k = 0; k < chunks.length; k++) {
        final last = k == chunks.length - 1;
        sink.add(jsonEncode({
          'business': {'cmd': 'auw', 'aus': k == 0 ? 1 : (last ? 4 : 2)},
          'data': {'status': last ? 2 : 1, 'data': base64Encode(chunks[k])},
        }));
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      if (chunks.length == 1) {
        sink.add(jsonEncode({
          'business': {'cmd': 'auw', 'aus': 4},
          'data': {'status': 2, 'data': ''},
        }));
      }
    }, (m) => asInt(asMap(m['data'])['status']) == 2);
    final last = msgs.lastWhere((m) => asStr(asMap(m['data'])['data']).isNotEmpty, orElse: () => const {});
    final b64 = asStr(asMap(last['data'])['data']);
    if (b64.isEmpty) throw SpeechException('讯飞没有返回评测结果');
    return parseIseXml(utf8.decode(base64Decode(b64)));
  }
}
