import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/util.dart';

class HubException implements Exception {
  HubException(this.message, {this.status, this.network = false});

  final String message;
  final int? status;

  /// 网络不通（换一条线路可能就好了），区别于令牌错误、文献不存在等 Hub 明确给出的错误。
  final bool network;

  @override
  String toString() => message;
}

/// Hub 的原始回复。
class HubReply {
  HubReply(this.status, this.bytes, {this.contentType = ''});

  final int status;
  final List<int> bytes;
  final String contentType;
}

/// 一条通往 Hub 的线路：直连某个地址（Tailscale、局域网、本机），或 OSS 中转。
abstract class HubRoute {
  String get label;

  bool get isRelay;

  Future<HubReply> send(String method, String path,
      {Map<String, String>? query, List<int>? body, String? contentType, required Duration timeout});

  /// 快速判断这条线路通不通（中转线路不探测，总是返回 true）。
  Future<bool> probe(Duration timeout);

  void close();
}

/// 直连：经 Tailscale、局域网或本机地址访问 Hub。
class DirectRoute implements HubRoute {
  DirectRoute(String url, this.token, {http.Client? client})
      : base = normalize(url),
        _http = client ?? http.Client();

  final String base;
  final String token;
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

  @override
  String get label {
    final h = Uri.tryParse(base)?.host ?? base;
    return '直连 $h';
  }

  @override
  bool get isRelay => false;

  Uri uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$base$path').replace(queryParameters: query == null || query.isEmpty ? null : query);

  @override
  Future<HubReply> send(String method, String path,
      {Map<String, String>? query, List<int>? body, String? contentType, required Duration timeout}) async {
    try {
      final req = http.Request(method, uri(path, query))..headers['Authorization'] = 'Bearer $token';
      if (body != null) {
        req.bodyBytes = body;
        req.headers['Content-Type'] = contentType ?? 'application/json';
      }
      final streamed = await _http.send(req).timeout(timeout);
      final r = await http.Response.fromStream(streamed).timeout(timeout);
      return HubReply(r.statusCode, r.bodyBytes, contentType: r.headers['content-type'] ?? '');
    } on TimeoutException {
      throw HubException('连接 Hub 超时（$base）。', network: true);
    } on SocketException {
      throw HubException('连不上 Hub（$base）。', network: true);
    } on http.ClientException catch (e) {
      throw HubException('连不上 Hub（$base）：${e.message}。', network: true);
    }
  }

  @override
  Future<bool> probe(Duration timeout) async {
    try {
      final r = await _http.get(uri('/api/health')).timeout(timeout);
      return r.statusCode == 200 && utf8.decode(r.bodyBytes, allowMalformed: true).contains('hydrospeak-hub');
    } catch (_) {
      return false;
    }
  }

  @override
  void close() => _http.close();
}

/// 在多条线路里自动挑：同时探测所有直连地址，几秒内谁先通就用谁；都不通再走 OSS 中转。
/// 选中的线路沿用一段时间，出网络错误时立即重新挑选。
class HubRouter {
  HubRouter(this.routes,
      {this.probeTimeout = const Duration(seconds: 3), this.keep = const Duration(minutes: 10), this.clock = const Clock()});

  final List<HubRoute> routes;
  final Duration probeTimeout;
  final Duration keep;
  final Clock clock;
  HubRoute? _active;
  int _activeAt = 0;

  String get activeLabel => _active?.label ?? '';

  bool get hasRelay => routes.any((r) => r.isRelay);

  Future<HubRoute> pick({bool force = false}) async {
    if (routes.isEmpty) throw HubException('还没有设置 Hub 地址和令牌');
    if (!force && _active != null && clock.nowMs() - _activeAt < keep.inMilliseconds) return _active!;
    if (routes.length == 1) return _activate(routes.first);
    final direct = routes.where((r) => !r.isRelay).toList();
    if (direct.isNotEmpty) {
      final winner = await _firstReachable(direct);
      if (winner != null) return _activate(winner);
    }
    for (final r in routes) {
      if (r.isRelay) return _activate(r);
    }
    throw HubException('所有地址都连不上 Hub。请确认口袋盘电脑开着、Hub 在运行，并且这台设备连上了 Tailscale 或同一局域网；'
        '也可以在设置里配置 OSS 中转。', network: true);
  }

  HubRoute _activate(HubRoute r) {
    _active = r;
    _activeAt = clock.nowMs();
    return r;
  }

  Future<HubRoute?> _firstReachable(List<HubRoute> list) {
    final done = Completer<HubRoute?>();
    var left = list.length;
    for (final r in list) {
      r.probe(probeTimeout).then((ok) {
        left--;
        if (ok && !done.isCompleted) done.complete(r);
        if (left == 0 && !done.isCompleted) done.complete(null);
      });
    }
    return done.future;
  }

  void fail(HubRoute r) {
    if (identical(_active, r)) _active = null;
  }

  void close() {
    for (final r in routes) {
      r.close();
    }
  }
}

/// 访问口袋盘电脑上的 HydroSpeak Hub。线路（直连或 OSS 中转）由 [HubRouter] 决定，调用方不用关心。
class HubClient {
  /// 只有一个直连地址（测试和旧代码用）。
  HubClient(String baseUrl, String token, {http.Client? client, Duration timeout = const Duration(seconds: 20)})
      : this.routed(HubRouter([DirectRoute(baseUrl, token, client: client)]), token, timeout: timeout, owns: true);

  HubClient.routed(this.router, this.token, {this.timeout = const Duration(seconds: 20), this._owns = false});

  final HubRouter router;
  final String token;
  final Duration timeout;
  final bool _owns;

  static String normalize(String url) => DirectRoute.normalize(url);

  String get routeLabel => router.activeLabel;

  Future<HubReply> raw(String method, String path,
      {Map<String, String>? query, List<int>? body, String? contentType, Duration? wait}) async {
    final w = wait ?? timeout;
    var route = await router.pick();
    // 中转要等 Hub 轮询，留出更长的时间
    Duration limit(HubRoute r) => r.isRelay ? w + const Duration(seconds: 40) : w;
    try {
      return await route.send(method, path, query: query, body: body, contentType: contentType, timeout: limit(route));
    } on HubException catch (e) {
      if (!e.network) rethrow;
      router.fail(route);
      if (router.routes.length == 1) throw _friendly(e);
      final next = await router.pick(force: true);
      if (identical(next, route)) throw _friendly(e);
      route = next;
      try {
        return await route.send(method, path, query: query, body: body, contentType: contentType, timeout: limit(route));
      } on HubException catch (e2) {
        if (e2.network) router.fail(route);
        throw e2.network ? _friendly(e2) : e2;
      }
    }
  }

  HubException _friendly(HubException e) => HubException(
      '${e.message}请确认口袋盘电脑开着、Hub 在运行，并且这台设备连上了 Tailscale 或同一局域网'
      '${router.hasRelay ? '（OSS 中转也没有回应：Hub 可能没开中转）' : '；没有 Tailscale 时可以在设置里配置 OSS 中转'}。',
      status: e.status,
      network: true);

  Future<Map<String, dynamic>> _send(String method, String path,
      {Map<String, String>? query, Object? body, Duration? wait}) async {
    final r = await raw(method, path,
        query: query, body: body == null ? null : utf8.encode(jsonEncode(body)), contentType: 'application/json', wait: wait);
    _check(r);
    Object? data;
    try {
      data = jsonDecode(utf8.decode(r.bytes, allowMalformed: true));
    } catch (_) {
      data = null;
    }
    if (data is! Map) throw HubException('Hub 的回复无法解析');
    return asMap(data);
  }

  void _check(HubReply r) {
    if (r.status == 401) {
      throw HubException('Hub 令牌不正确，请在设置里重新填写（在 Hub 窗口上可以复制令牌或连接码）。', status: 401);
    }
    if (r.status >= 400) {
      var detail = '';
      try {
        final data = jsonDecode(utf8.decode(r.bytes, allowMalformed: true));
        if (data is Map) detail = asStr(data['detail']);
      } catch (_) {}
      if (r.status == 404 && detail == 'Not Found') {
        // 路由不存在：Hub 还是旧版本
        throw HubException('Hub 版本太旧，没有这项功能：请在口袋盘电脑上换成最新的 HydroSpeakHub（仓库 Releases → latest）', status: 404);
      }
      throw HubException(detail.isNotEmpty ? detail : 'Hub 返回错误 ${r.status}', status: r.status);
    }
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

  /// 下载 PDF 原文（含已写入的生词标注）到本机文件。
  /// [clean] 为 true 时下载去掉应用标注的副本（应用里自己画这些标注）。返回文件，版本写在 [target].version 旁边的文件里由调用方管。
  Future<File> downloadPdf(int id, File target, {bool clean = false}) async {
    final r = await raw('GET', '/api/papers/$id/pdf', query: {if (clean) 'clean': '1'}, wait: const Duration(seconds: 180));
    _check(r);
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.part');
    await tmp.writeAsBytes(r.bytes, flush: true);
    await tmp.rename(target.path);
    return target;
  }

  /// PDF 的版本（文件大小和修改时间）：没变就不用重新下载。
  Future<String> pdfVersion(int id, {bool clean = true}) async =>
      asStr((await _send('GET', '/api/papers/$id/pdf/version', query: {if (clean) 'clean': '1'}))['v']);

  /// 应用标注写进这篇 PDF 的进度：{pending: 还没写进去的条数, error: 写不进去的原因}。
  Future<Map<String, dynamic>> paperAnnotStatus(int id) => _send('GET', '/api/papers/$id/annots');

  // ---------- 全库检索表：高频词汇、论文原句 ----------

  /// 检索表进度：{state, done, total, eta, n_docs, n_sents, n_words, updated_at}。
  Future<Map<String, dynamic>> corpusStatus() => _send('GET', '/api/corpus/status');

  /// 更新检索表（只处理新增和改动的文献）；[full] 从头重建。
  Future<Map<String, dynamic>> corpusBuild({bool full = false}) =>
      _send('POST', '/api/corpus/build', query: {if (full) 'full': '1'});

  /// 整个高频词表（几千条，应用里筛选、排序）。
  Future<Map<String, dynamic>> corpusVocab({int limit = 50000}) =>
      _send('GET', '/api/corpus/vocab', query: {'limit': '$limit'}, wait: const Duration(seconds: 90));

  /// 一个词或搭配在论文里的原句（好的在前，同一篇不扎堆），带命中位置。
  Future<Map<String, dynamic>> corpusSentences(String q, {int offset = 0, int limit = 30}) =>
      _send('GET', '/api/corpus/sentences', query: {'q': q, 'offset': '$offset', 'limit': '$limit'}, wait: const Duration(seconds: 60));

  /// 让 Hub 马上把同步过去的标注写进 PDF。
  Future<Map<String, dynamic>> applyAnnots() => _send('POST', '/api/annots/apply', wait: const Duration(seconds: 120));

  /// 这篇论文值得标注的术语和难词（Hub 按词典、术语库和“已认识”名单挑选）。
  Future<Map<String, dynamic>> vocab(int id, {int level = 0, bool terms = true, bool words = true}) =>
      _send('GET', '/api/papers/$id/vocab',
          query: {if (level > 0) 'level': '$level', 'terms': terms ? '1' : '0', 'words': words ? '1' : '0'},
          wait: const Duration(seconds: 90));

  /// 把生词标注写进 EndNote 关联的 PDF 原文件（先去掉 HydroSpeak 以前加的标注）。
  Future<Map<String, dynamic>> annotate(int id, List<Map<String, dynamic>> items,
          {String density = 'page', String style = 'highlight'}) =>
      _send('POST', '/api/papers/$id/annotations',
          body: {'items': items, 'density': density, 'style': style}, wait: const Duration(seconds: 120));

  Future<Map<String, dynamic>> removeAnnotations(int id) =>
      _send('DELETE', '/api/papers/$id/annotations', wait: const Duration(seconds: 120));

  Future<Map<String, dynamic>> annotationStatus(int id) => _send('GET', '/api/papers/$id/annotations');

  Future<Map<String, dynamic>> scanTerms({int maxPapers = 0}) =>
      _send('POST', '/api/terms/scan', query: {if (maxPapers > 0) 'max_papers': '$maxPapers'});

  Future<Map<String, dynamic>> terms() => _send('GET', '/api/terms', wait: const Duration(seconds: 40));

  /// 上传幻灯片 PDF：Hub 抽出每页文字并渲染缩略图。
  Future<Map<String, dynamic>> uploadDeck(List<int> pdf, String title) async {
    final r = await raw('POST', '/api/decks',
        query: {'title': title}, body: pdf, contentType: 'application/pdf', wait: const Duration(seconds: 180));
    _check(r);
    return asMap(jsonDecode(utf8.decode(r.bytes)));
  }

  /// 幻灯片第 [n] 页的缩略图（JPEG）。
  Future<List<int>> deckImage(String id, int n) async {
    final r = await raw('GET', '/api/decks/$id/pages/$n.jpg', wait: const Duration(seconds: 60));
    _check(r);
    return r.bytes;
  }

  /// 通用的 JSON 请求（新功能的接口用）。
  Future<Map<String, dynamic>> call(String method, String path,
          {Map<String, String>? query, Object? body, Duration? wait}) =>
      _send(method, path, query: query, body: body, wait: wait);

  void close() {
    if (_owns) router.close();
  }
}
