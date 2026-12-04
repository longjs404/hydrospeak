import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/settings.dart';
import '../core/util.dart';
import 'azure.dart';
import 'dashscope.dart';
import 'file_asr.dart';
import 'llm.dart';
import 'wav.dart';
import 'xfyun.dart';

class SpeechException implements Exception {
  SpeechException(this.message);

  final String message;

  @override
  String toString() => message;
}

class TtsAudio {
  TtsAudio(this.bytes, this.ext);

  final Uint8List bytes;
  final String ext; // mp3 / wav
}

abstract class TtsProvider {
  String get id;

  String get label;

  /// [rate]：1.0 为正常语速；不支持调语速的服务返回正常语速音频，由播放器调速。
  /// [wav]：要求返回 WAV（测试识别和评测时用）；本来就返回 WAV 的服务忽略此参数。
  /// [lang]：en 美式英语（默认）、zh 普通话（英中英朗读时读中文）。
  Future<TtsAudio> synthesize(String text, {bool male = false, double rate = 1.0, bool wav = false, String lang = 'en'});

  bool get supportsRate => false;
}

abstract class AsrProvider {
  String get id;

  String get label;

  /// 识别英文；[context] 可以放术语表，帮助识别 evapotranspiration 之类的词。
  Future<String> transcribe(Pcm pcm, {String context = ''});
}

class WordScore {
  WordScore(this.word, this.score, this.error, {this.phonemes = const []});

  final String word;
  final double? score;

  /// '' / omission / insertion / mispronunciation
  final String error;

  /// 音素得分（Azure 按国际音标给出）：[(音素, 得分)]。
  final List<(String, double?)> phonemes;

  Map<String, dynamic> toJson() => {
        'w': word,
        's': score,
        'e': error,
        if (phonemes.isNotEmpty) 'p': [for (final (ph, s) in phonemes) [ph, s]],
      };
}

class PronResult {
  PronResult({
    required this.provider,
    this.overall,
    this.accuracy,
    this.fluency,
    this.completeness,
    this.prosody,
    this.recognized = '',
    this.words = const [],
  });

  final String provider;
  final double? overall;
  final double? accuracy;
  final double? fluency;
  final double? completeness;
  final double? prosody;
  final String recognized;
  final List<WordScore> words;

  /// 按得分建议复习评级：1 忘了 2 难 3 记得 4 简单
  int get suggestedRating {
    final c = completeness ?? 100;
    final o = overall ?? accuracy ?? 0;
    if (c < 50 || o < 40) return 1;
    if (o < 65) return 2;
    if (o < 88) return 3;
    return 4;
  }

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'overall': overall,
        'accuracy': accuracy,
        'fluency': fluency,
        'completeness': completeness,
        'prosody': prosody,
        'recognized': recognized,
      };
}

abstract class PronProvider {
  String get id;

  String get label;

  Future<PronResult> assess(Pcm pcm, String reference);
}

/// 没有发音评测服务时的兜底：用语音识别结果和原句比对，算“说全了多少”。
class AsrBasedPron implements PronProvider {
  AsrBasedPron(this.asr);

  final Future<String> Function(Pcm pcm) asr;

  @override
  String get id => 'asr';

  @override
  String get label => '识别比对';

  @override
  Future<PronResult> assess(Pcm pcm, String reference) async {
    final said = await asr(pcm);
    final ratio = wordOverlap(reference, said) * 100;
    final saidWords = RegExp(r"[a-z0-9']+").allMatches(said.toLowerCase()).map((m) => m[0]!).toSet();
    final words = [
      for (final m in RegExp(r"[A-Za-z0-9']+").allMatches(reference))
        WordScore(m[0]!, null, saidWords.contains(m[0]!.toLowerCase()) ? '' : 'omission'),
    ];
    return PronResult(provider: label, overall: ratio, completeness: ratio, recognized: said, words: words);
  }
}

/// 每种能力按设置顺序选服务，失败自动换下一家。
class SpeechRouter {
  SpeechRouter(this._cfg, {http.Client Function()? httpClient, WebSocketChannel Function(Uri)? ws, this.cacheDir})
      : _http = httpClient ?? http.Client.new,
        _ws = ws ?? WebSocketChannel.connect;

  final ProviderConfig Function() _cfg;
  final http.Client Function() _http;
  final WebSocketChannel Function(Uri) _ws;
  final Directory? cacheDir;
  final Map<String, String> lastProvider = {};

  AzureSpeech? _azure(ProviderConfig c) => c.has('azure')
      ? AzureSpeech(
          key: c.get('azure', 'key'),
          region: c.get('azure', 'region'),
          voice: c.get('azure', 'voice'),
          voiceMale: c.get('azure', 'voice_male'),
          voiceZh: c.get('azure', 'voice_zh'),
          voiceZhMale: c.get('azure', 'voice_zh_male'),
          client: _http())
      : null;

  DashScopeSpeech? _dash(ProviderConfig c) => c.has('dashscope')
      ? DashScopeSpeech(
          apiKey: c.get('dashscope', 'api_key'),
          baseUrl: c.get('dashscope', 'base_url'),
          asrModel: c.get('dashscope', 'asr_model'),
          ttsModel: c.get('dashscope', 'tts_model'),
          voice: c.get('dashscope', 'tts_voice'),
          voiceMale: c.get('dashscope', 'tts_voice_male'),
          voiceZh: c.get('dashscope', 'tts_voice_zh'),
          voiceZhMale: c.get('dashscope', 'tts_voice_zh_male'),
          client: _http())
      : null;

  XfyunSpeech? _xf(ProviderConfig c) => c.has('xfyun')
      ? XfyunSpeech(
          appId: c.get('xfyun', 'app_id'),
          apiKey: c.get('xfyun', 'api_key'),
          apiSecret: c.get('xfyun', 'api_secret'),
          voice: c.get('xfyun', 'tts_voice'),
          voiceMale: c.get('xfyun', 'tts_voice_male'),
          voiceZh: c.get('xfyun', 'tts_voice_zh'),
          voiceZhMale: c.get('xfyun', 'tts_voice_zh_male'),
          connect: _ws)
      : null;

  List<TtsProvider> ttsProviders() {
    final c = _cfg();
    return [
      for (final id in c.order('tts'))
        ?switch (id) {
          'azure' => _azure(c),
          'dashscope' => _dash(c),
          'xfyun' => _xf(c),
          _ => null,
        },
    ];
  }

  List<AsrProvider> asrProviders() {
    final c = _cfg();
    return [
      for (final id in c.order('asr'))
        ?switch (id) {
          'azure' => _azure(c),
          'dashscope' => _dash(c),
          'xfyun' => _xf(c),
          _ => null,
        },
    ];
  }

  List<PronProvider> pronProviders() {
    final c = _cfg();
    return [
      for (final id in c.order('pron'))
        ?switch (id) {
          'azure' => _azure(c),
          'xfyun' => _xf(c),
          'asr' => asrProviders().isEmpty ? null : AsrBasedPron((p) => transcribe(p)),
          _ => null,
        },
    ];
  }

  bool get systemTtsAllowed => _cfg().order('tts').contains('system');

  /// 合成成 PCM（导出音频时用，统一成 [sampleRate]）：依次试各家云端服务；都不行返回 null。
  Future<Pcm?> ttsPcm(String text, {bool male = false, String lang = 'en', int sampleRate = 24000}) async {
    for (final p in ttsProviders()) {
      try {
        final a = await p.synthesize(text, male: male, wav: true, lang: lang);
        if (a.ext != 'wav') continue;
        return resample(parseWav(a.bytes), sampleRate);
      } on Exception {
        continue;
      }
    }
    return null;
  }

  /// 录音文件识别（带时间戳，精听用）：需要阿里云百炼的 API Key。
  FileTranscriber? fileTranscriber() {
    final c = _cfg();
    return c.has('dashscope') ? FileTranscriber(apiKey: c.get('dashscope', 'api_key'), baseUrl: c.get('dashscope', 'base_url'), client: _http()) : null;
  }

  bool get canTranscribe => asrProviders().isNotEmpty;

  bool get canAssess => pronProviders().isNotEmpty;

  /// 合成语音并缓存到文件；所有云端服务都失败时返回 null，由调用方改用系统朗读。
  Future<File?> ttsFile(String text, {bool male = false, double rate = 1.0, String lang = 'en'}) async {
    final t = text.trim();
    if (t.isEmpty) return null;
    final errors = <String>[];
    for (final p in ttsProviders()) {
      final r = p.supportsRate ? rate : 1.0;
      final key = shortHash('${p.id}|${male ? 'm' : 'f'}|$r|${lang == 'en' ? '' : '$lang|'}$t');
      final dir = cacheDir;
      if (dir != null) {
        for (final ext in ['mp3', 'wav']) {
          final f = File('${dir.path}/tts_$key.$ext');
          if (f.existsSync() && f.lengthSync() > 100) {
            lastProvider['tts'] = p.label;
            return f;
          }
        }
      }
      try {
        final audio = await p.synthesize(t, male: male, rate: r, lang: lang);
        lastProvider['tts'] = p.label;
        final base = dir ?? Directory.systemTemp;
        if (!base.existsSync()) base.createSync(recursive: true);
        final f = File('${base.path}/tts_$key.${audio.ext}');
        await f.writeAsBytes(audio.bytes, flush: true);
        return f;
      } on Exception catch (e) {
        errors.add('${p.label}：$e');
      }
    }
    if (errors.isNotEmpty) lastProvider['tts_error'] = errors.join('\n');
    return null;
  }

  Future<String> transcribe(Pcm pcm, {String context = ''}) async {
    final providers = asrProviders();
    if (providers.isEmpty) {
      throw SpeechException('还没有可用的语音识别服务：请在 设置 › 服务 里填写通义千问、Azure 或讯飞的密钥。');
    }
    if (voicedSeconds(pcm) < 0.3) throw SpeechException('没有听到声音：请靠近麦克风再说一次。');
    final errors = <String>[];
    for (final p in providers) {
      try {
        final text = (await p.transcribe(pcm, context: context)).trim();
        lastProvider['asr'] = p.label;
        return text;
      } on Exception catch (e) {
        errors.add('${p.label}：$e');
      }
    }
    throw SpeechException('语音识别都没有成功：\n${errors.join('\n')}');
  }

  Future<PronResult> assess(Pcm pcm, String reference) async {
    final providers = pronProviders();
    if (providers.isEmpty) {
      throw SpeechException('还没有可用的发音评测服务：请在 设置 › 服务 里填写 Azure 或讯飞的密钥。');
    }
    if (voicedSeconds(pcm) < 0.3) throw SpeechException('没有听到声音：请靠近麦克风再说一次。');
    final errors = <String>[];
    for (final p in providers) {
      try {
        final r = await p.assess(pcm, reference);
        lastProvider['pron'] = p.label;
        return r;
      } on Exception catch (e) {
        errors.add('${p.label}：$e');
      }
    }
    throw SpeechException('发音评测都没有成功：\n${errors.join('\n')}');
  }

  /// 设置页“测试”按钮：逐项测试某一家服务。
  Future<String> testProvider(String id, String capability, {LlmRouter? llm}) async {
    final c = _cfg();
    if (!c.has(id)) return '未填写完整';
    final probe = 'Glacier meltwater sustains streamflow in spring.';
    try {
      switch (capability) {
        case 'tts':
          final p = ttsProviders().where((x) => x.id == id).firstOrNull;
          if (p == null) return '未启用';
          final a = await p.synthesize(probe);
          return '成功：收到 ${(a.bytes.length / 1024).toStringAsFixed(0)} KB 音频';
        case 'asr':
        case 'pron':
          final p = ttsProviders().firstOrNull;
          if (p == null) return '需要先配置一个朗读服务来生成测试音频';
          final audio = await p.synthesize(probe, wav: true);
          if (audio.ext != 'wav') return '测试音频不是 WAV，请把 Azure 或通义朗读排在前面再测';
          final pcm = normalizeWav(audio.bytes);
          if (capability == 'asr') {
            final a = asrProviders().where((x) => x.id == id).firstOrNull;
            if (a == null) return '未启用';
            return '成功：识别为“${await a.transcribe(pcm)}”';
          }
          final pr = pronProviders().where((x) => x.id == id).firstOrNull;
          if (pr == null) return '未启用';
          final r = await pr.assess(pcm, probe);
          return '成功：总分 ${r.overall?.toStringAsFixed(0) ?? '-'}';
      }
    } on Exception catch (e) {
      return '失败：$e';
    }
    return '未知能力';
  }
}
