import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/util.dart';

class HubException implements Exception {
  HubException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// 访问口袋盘电脑上的 HydroSpeak Hub（经 Tailscale）。
class HubClient {
  HubClient(String baseUrl, this.token, {http.Client? client, this.timeout = const Duration(seconds: 20)})
      : base = normalize(baseUrl),
        _http = client ?? http.Client();

  final String base;
  final String token;
  final Duration timeout;
  final http.Client _http;

  /// “100.64.1.2:8790”“http://pc.tail1234.ts.net:8790/” 都可以。
  static String normalize(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.contains('://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    final parsed = Uri.tryParse(u);
    if (parsed != null && !parsed.hasPort && parsed.scheme == 'http') {
      u = '$u:8790';
    }
    return u;
  }

  Map<String, String> get _headers => {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'};

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$base$path').replace(queryParameters: query == null || query.isEmpty ? null : query);

  Future<Map<String, dynamic>> _send(String method, String path,
      {Map<String, String>? query, Object? body, Duration? wait}) async {
    late http.Response r;
    try {
      final req = http.Request(method, _uri(path, query))..headers.addAll(_headers);
      if (body != null) req.body = jsonEncode(body);
      final streamed = await _http.send(req).timeout(wait ?? timeout);
      r = await http.Response.fromStream(streamed).timeout(wait ?? timeout);
    } on TimeoutException {
      throw HubException('连接 Hub 超时（$base）。请确认口袋盘电脑开着、Hub 在运行，并且这台设备已连上 Tailscale。');
    } on SocketException {
      throw HubException('连不上 Hub（$base）。请确认口袋盘电脑开着、Hub 在运行，并且这台设备已连上 Tailscale。');
    } on http.ClientException catch (e) {
      throw HubException('连不上 Hub（$base）：${e.message}。请确认口袋盘电脑开着、Hub 在运行，并且这台设备已连上 Tailscale。');
    }
    if (r.statusCode == 401) {
      throw HubException('Hub 令牌不正确，请在设置里重新填写（在 Hub 窗口上可以看到并复制令牌）。', status: 401);
    }
    final text = utf8.decode(r.bodyBytes, allowMalformed: true);
    Object? data;
    try {
      data = jsonDecode(text);
    } catch (_) {
      data = null;
    }
    if (r.statusCode >= 400) {
      final detail = data is Map ? asStr(data['detail']) : '';
      throw HubException(detail.isNotEmpty ? detail : 'Hub 返回错误 ${r.statusCode}', status: r.statusCode);
    }
    if (data is! Map) throw HubException('Hub 的回复无法解析');
    return asMap(data);
  }

  Future<Map<String, dynamic>> health() => _send('GET', '/api/health', wait: const Duration(seconds: 8));

  Future<Map<String, dynamic>> info() => _send('GET', '/api/info');

  Future<Map<String, dynamic>> push(String deviceId, List<Map<String, dynamic>> events,
          {String deviceName = '', String platform = ''}) =>
      _send('POST', '/api/sync/push',
          body: {'device_id': deviceId, 'device_name': deviceName, 'platform': platform, 'events': events});

  Future<Map<String, dynamic>> pull(int after,
          {String exclude = '', int limit = 1000, String deviceName = '', String platform = ''}) =>
      _send('GET', '/api/sync/pull', query: {
        'after': '$after',
        'limit': '$limit',
        if (exclude.isNotEmpty) 'exclude': exclude,
        if (deviceName.isNotEmpty) 'device_name': deviceName,
        if (platform.isNotEmpty) 'platform': platform,
      });

  Future<Map<String, dynamic>> getProfile() => _send('GET', '/api/profile');

  Future<Map<String, dynamic>> putProfile(String data) => _send('PUT', '/api/profile', body: {'data': data});

  Future<List<Map<String, dynamic>>> papers() async =>
      asList((await _send('GET', '/api/papers', wait: const Duration(seconds: 40)))['papers']).map(asMap).toList();

  Future<Map<String, dynamic>> paper(int id) => _send('GET', '/api/papers/$id');

  Future<Map<String, dynamic>> paperText(int id) =>
      _send('GET', '/api/papers/$id/text', wait: const Duration(seconds: 90));

  Uri pdfUri(int id) => _uri('/api/papers/$id/pdf', {'token': token});

  Future<Map<String, dynamic>> scanTerms({int maxPapers = 0}) =>
      _send('POST', '/api/terms/scan', query: {if (maxPapers > 0) 'max_papers': '$maxPapers'});

  Future<Map<String, dynamic>> terms() => _send('GET', '/api/terms', wait: const Duration(seconds: 40));

  void close() => _http.close();
}
