import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:longjs_linkhub/local_model.dart' as suite;
import 'package:http/http.dart' as http;

import '../core/settings.dart';
import '../core/util.dart';

class AiException implements Exception {
  AiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ChatMsg {
  const ChatMsg(this.role, this.content);

  const ChatMsg.system(this.content) : role = 'system';

  const ChatMsg.user(this.content) : role = 'user';

  const ChatMsg.assistant(this.content) : role = 'assistant';

  final String role;
  final String content;

  Map<String, String> toJson() => {'role': role, 'content': content};
}

abstract class LlmProvider {
  String get id;

  String get label;

  Future<String> chat(List<ChatMsg> messages, {double temperature = 0.3, int maxTokens = 1500, bool json = false});
}

/// OpenAI 兼容的对话接口（DeepSeek、通义、Kimi、智谱等都支持）。
class OpenAiCompatLlm implements LlmProvider {
  OpenAiCompatLlm({
    required this.id,
    required this.label,
    required this.endpoint,
    required this.apiKey,
    required this.model,
    this.extra = const {},
    http.Client? client,
    this.timeout = const Duration(seconds: 75),
  }) : _http = client ?? http.Client();

  @override
  final String id;
  @override
  final String label;
  final String endpoint;
  final String apiKey;
  final String model;
  final Map<String, dynamic> extra;
  final Duration timeout;
  final http.Client _http;

  @override
  Future<String> chat(List<ChatMsg> messages, {double temperature = 0.3, int maxTokens = 1500, bool json = false}) async {
    Future<http.Response> send(bool withJson) => _http
        .post(Uri.parse(endpoint),
            headers: {if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json'},
            body: jsonEncode({
              'model': model,
              'messages': [for (final m in messages) m.toJson()],
              'temperature': temperature,
              'max_tokens': maxTokens,
              'stream': false,
              ...extra,
              if (withJson) 'response_format': {'type': 'json_object'},
            }))
        .timeout(timeout);
    late http.Response r;
    try {
      r = await send(json);
      if (json && r.statusCode == 400) r = await send(false);      // 个别模型不支持 JSON 模式
    } on TimeoutException {
      throw AiException('$label 响应超时');
    } on SocketException catch (e) {
      throw AiException('$label 连不上：${e.message}');
    } on http.ClientException catch (e) {
      throw AiException('$label 连不上：${e.message}');
    }
    final text = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (r.statusCode != 200) {
      final detail = _errorDetail(text);
      throw AiException('$label 返回 ${r.statusCode}${detail.isEmpty ? '' : '：$detail'}');
    }
    final data = asMap(jsonDecode(text));
    final choices = asList(data['choices']);
    if (choices.isEmpty) throw AiException('$label 没有返回内容');
    final content = asStr(asMap(asMap(choices.first)['message'])['content']).trim();
    if (content.isEmpty) throw AiException('$label 返回了空内容');
    return content;
  }

  static String _errorDetail(String body) {
    try {
      final m = asMap(jsonDecode(body));
      final err = m['error'];
      if (err is Map) return asStr(err['message']);
      return asStr(m['message'] ?? m['detail'] ?? err);
    } catch (_) {
      return body.length > 160 ? body.substring(0, 160) : body;
    }
  }
}

List<LlmProvider> buildLlmProviders(ProviderConfig cfg, {http.Client? client}) {
  final out = <LlmProvider>[];
  for (final id in cfg.order('llm')) {
    if (!cfg.has(id)) continue;
    switch (id) {
      case 'deepseek':
        out.add(OpenAiCompatLlm(
          id: id,
          label: 'DeepSeek',
          endpoint: '${_trim(cfg.get('deepseek', 'base_url'))}/chat/completions',
          apiKey: cfg.get('deepseek', 'api_key'),
          model: cfg.get('deepseek', 'model'),
          extra: const {
            'thinking': {'type': 'disabled'},           // 对话练习要快：关闭思考模式
          },
          client: client,
        ));
      case 'dashscope':
        out.add(OpenAiCompatLlm(
          id: id,
          label: '通义千问',
          endpoint: '${_trim(cfg.get('dashscope', 'base_url'))}/compatible-mode/v1/chat/completions',
          apiKey: cfg.get('dashscope', 'api_key'),
          model: cfg.get('dashscope', 'chat_model'),
          extra: const {'enable_thinking': false},
          client: client,
        ));
      case 'custom':
        final base = _trim(cfg.get('custom', 'base_url'));
        out.add(OpenAiCompatLlm(
          id: id,
          label: cfg.get('custom', 'label').isEmpty ? '自定义接口' : cfg.get('custom', 'label'),
          endpoint: base.endsWith('/chat/completions') ? base : '$base/chat/completions',
          apiKey: cfg.get('custom', 'api_key'),
          model: cfg.get('custom', 'model'),
          client: client,
        ));
    }
  }
  if (out.isEmpty && suite.localEnabled) {
    out.add(OpenAiCompatLlm(
      id: 'linkhub', label: suite.localLabel, endpoint: '${suite.localBase}/chat/completions',
      apiKey: '', model: suite.localModel, client: client ?? suite.localClient(), timeout: const Duration(seconds: 150),
    ));
  }
  return out;
}

String _trim(String u) => u.trim().replaceAll(RegExp(r'/+$'), '');

/// 按设置里的顺序依次尝试，前一家失败自动换下一家。
class LlmRouter {
  LlmRouter(this._providers);

  final List<LlmProvider> Function() _providers;
  String lastProvider = '';

  bool get available => _providers().isNotEmpty;

  Future<String> chat(List<ChatMsg> messages, {double temperature = 0.3, int maxTokens = 1500}) async {
    final errors = <String>[];
    final providers = _providers();
    if (providers.isEmpty) throw AiException('还没有配置大模型：请在 设置 › 服务 里填写 DeepSeek 或通义千问的 API Key。');
    for (final p in providers) {
      try {
        final r = await p.chat(messages, temperature: temperature, maxTokens: maxTokens);
        lastProvider = p.label;
        return r;
      } on AiException catch (e) {
        errors.add(e.message);
      }
    }
    throw AiException('大模型调用都没有成功：\n${errors.join('\n')}');
  }

  /// 要求返回 JSON；解析失败也换下一家。
  Future<Map<String, dynamic>> chatJson(List<ChatMsg> messages, {double temperature = 0.2, int maxTokens = 2000}) async {
    final errors = <String>[];
    final providers = _providers();
    if (providers.isEmpty) throw AiException('还没有配置大模型：请在 设置 › 服务 里填写 DeepSeek 或通义千问的 API Key。');
    for (final p in providers) {
      try {
        final r = await p.chat(messages, temperature: temperature, maxTokens: maxTokens, json: true);
        final j = extractJson(r);
        if (j is Map) {
          lastProvider = p.label;
          return asMap(j);
        }
        if (j is List) {
          lastProvider = p.label;
          return {'items': j};
        }
        errors.add('${p.label} 的回复不是 JSON');
      } on AiException catch (e) {
        errors.add(e.message);
      }
    }
    throw AiException('大模型调用都没有成功：\n${errors.join('\n')}');
  }
}
