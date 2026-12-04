import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/util.dart';
import 'speech.dart';

/// 一句带时间戳的识别结果（毫秒）。
class TimedSentence {
  TimedSentence(this.start, this.end, this.text);

  final int start;
  final int end;
  final String text;

  Map<String, dynamic> toJson() => {'s': start, 'e': end, 't': text};

  static TimedSentence fromJson(Map<String, dynamic> m) => TimedSentence(asInt(m['s']), asInt(m['e']), asStr(m['t']));
}

/// 阿里云百炼（DashScope）录音文件识别：音频、视频文件 → 带时间戳的句子。
/// 文件先上传到百炼的免费临时存储（48 小时，不需要自己的 OSS），再提交 paraformer-v2 异步任务。
class FileTranscriber {
  FileTranscriber({required this.apiKey, String baseUrl = 'https://dashscope.aliyuncs.com', http.Client? client, this.pollEvery = const Duration(seconds: 3)})
      : base = _origin(baseUrl),
        _http = client ?? http.Client();

  final String apiKey;
  final String base;
  final Duration pollEvery;
  final http.Client _http;
  static const model = 'paraformer-v2';

  Map<String, String> get _auth => {'Authorization': 'Bearer $apiKey'};

  /// 只取协议和域名（设置里可能填的是兼容模式地址 …/compatible-mode/v1），空的用北京地域。
  static String _origin(String url) {
    final u = Uri.tryParse(url.trim());
    return u == null || !u.hasScheme || u.host.isEmpty ? 'https://dashscope.aliyuncs.com' : u.origin;
  }

  Map<String, dynamic> _json(http.Response r, String what) {
    Map<String, dynamic> m = {};
    try {
      m = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
    } catch (_) {}
    if (r.statusCode >= 400) {
      final msg = asStr(m['message'], utf8.decode(r.bodyBytes, allowMalformed: true));
      throw SpeechException('$what失败（${r.statusCode}）：${msg.length > 160 ? msg.substring(0, 160) : msg}');
    }
    return m;
  }

  /// 上传到百炼临时存储，返回 oss:// 地址。
  Future<String> upload(File file) async {
    final p = asMap(_json(
        await _http.get(Uri.parse('$base/api/v1/uploads').replace(queryParameters: {'action': 'getPolicy', 'model': model}), headers: _auth),
        '获取上传凭证')['data']);
    final maxMb = asInt(p['max_file_size_mb']);
    final size = await file.length();
    if (maxMb > 0 && size > maxMb * 1024 * 1024) {
      throw SpeechException('文件有 ${(size / 1048576).toStringAsFixed(0)} MB，超过百炼临时存储对这个模型的上限 $maxMb MB：请截取一段，或先转成 mp3 再导入');
    }
    final name = file.uri.pathSegments.last.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final key = '${asStr(p['upload_dir'])}/$name';
    final req = http.MultipartRequest('POST', Uri.parse(asStr(p['upload_host'])))
      ..fields['OSSAccessKeyId'] = asStr(p['oss_access_key_id'])
      ..fields['Signature'] = asStr(p['signature'])
      ..fields['policy'] = asStr(p['policy'])
      ..fields['x-oss-object-acl'] = asStr(p['x_oss_object_acl'])
      ..fields['x-oss-forbid-overwrite'] = asStr(p['x_oss_forbid_overwrite'])
      ..fields['key'] = key
      ..fields['success_action_status'] = '200'
      ..files.add(await http.MultipartFile.fromPath('file', file.path, filename: name));
    final r = await http.Response.fromStream(await _http.send(req));
    if (r.statusCode != 200) throw SpeechException('上传音频失败（${r.statusCode}）');
    return 'oss://$key';
  }

  /// 整个流程：上传 → 提交任务 → 等待 → 下载结果。[progress] 报告当前阶段（中文）。
  Future<List<TimedSentence>> transcribe(File file, {String language = 'en', void Function(String)? progress, Duration timeout = const Duration(minutes: 30)}) async {
    progress?.call('正在上传…');
    final url = await upload(file);
    progress?.call('已提交，排队识别…');
    final sub = _json(
        await _http.post(Uri.parse('$base/api/v1/services/audio/asr/transcription'),
            headers: {
              ..._auth,
              'Content-Type': 'application/json',
              'X-DashScope-Async': 'enable',
              'X-DashScope-OssResourceResolve': 'enable',
            },
            body: jsonEncode({
              'model': model,
              'input': {
                'file_urls': [url]
              },
              'parameters': {
                'language_hints': [language]
              },
            })),
        '提交识别任务');
    final taskId = asStr(asMap(sub['output'])['task_id']);
    if (taskId.isEmpty) throw SpeechException('提交识别任务失败：没有返回任务号');
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(pollEvery);
      final q = asMap(_json(await _queryTask(taskId), '查询识别任务')['output']);
      final status = asStr(q['task_status']);
      if (status == 'PENDING' || status == 'RUNNING') {
        progress?.call(status == 'PENDING' ? '排队中…' : '识别中…');
        continue;
      }
      final res = asList(q['results']).map(asMap).firstOrNull ?? const {};
      if (status != 'SUCCEEDED' || asStr(res['subtask_status']) == 'FAILED') {
        throw SpeechException('识别失败：${asStr(res['message'], asStr(q['message'], status))}');
      }
      progress?.call('下载识别结果…');
      final t = await _http.get(Uri.parse(asStr(res['transcription_url'])));
      return parseResult(asMap(jsonDecode(utf8.decode(t.bodyBytes))));
    }
    throw SpeechException('识别超时');
  }

  bool _queryByPost = false;

  /// 查询异步任务：文档里有 GET 也有 POST 两种写法，GET 不被接受（405）时改用 POST。
  Future<http.Response> _queryTask(String taskId) async {
    final url = Uri.parse('$base/api/v1/tasks/$taskId');
    if (!_queryByPost) {
      final r = await _http.get(url, headers: _auth);
      if (r.statusCode != 405) return r;
      _queryByPost = true;
    }
    return _http.post(url, headers: _auth);
  }

  /// 识别结果 JSON → 句子列表。
  static List<TimedSentence> parseResult(Map<String, dynamic> j) => [
        for (final tr in asList(j['transcripts']).map(asMap))
          for (final s in asList(tr['sentences']).map(asMap))
            if (asStr(s['text']).trim().isNotEmpty) TimedSentence(asInt(s['begin_time']), asInt(s['end_time']), asStr(s['text']).trim()),
      ];

  void close() => _http.close();
}

/// 听写批改：按词对齐，标出听对、听错（漏掉）的词。返回 [(参考词, 是否听对)] 和正确率。
(List<(String, bool)>, double) gradeDictation(String reference, String typed) {
  List<String> words(String s) => RegExp(r"[A-Za-z0-9']+").allMatches(s).map((m) => m[0]!).toList();
  final ref = words(reference);
  final got = words(typed).map((w) => w.toLowerCase()).toList();
  final n = ref.length, m = got.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      dp[i][j] = ref[i].toLowerCase() == got[j] ? dp[i + 1][j + 1] + 1 : (dp[i + 1][j] > dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1]);
    }
  }
  final out = <(String, bool)>[];
  var i = 0, j = 0;
  while (i < n) {
    if (j < m && ref[i].toLowerCase() == got[j]) {
      out.add((ref[i], true));
      i++;
      j++;
    } else if (j < m && dp[i][j + 1] >= dp[i + 1][j]) {
      j++;
    } else {
      out.add((ref[i], false));
      i++;
    }
  }
  final ok = out.where((w) => w.$2).length;
  return (out, n == 0 ? 0 : ok / n);
}
