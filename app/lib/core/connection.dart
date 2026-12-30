import 'dart:convert';
import 'dart:io';

import 'util.dart';

/// 阿里云 OSS 中转设置（每台设备在本机安全存储里各存一份，不经 Hub 同步）。
class RelayConfig {
  const RelayConfig({
    required this.endpoint,
    required this.region,
    required this.bucket,
    required this.accessKeyId,
    required this.accessKeySecret,
    this.prefix = 'hydrospeak/',
  });

  final String endpoint;
  final String region;
  final String bucket;
  final String accessKeyId;
  final String accessKeySecret;
  final String prefix;

  bool get valid =>
      endpoint.isNotEmpty && region.isNotEmpty && bucket.isNotEmpty && accessKeyId.isNotEmpty && accessKeySecret.isNotEmpty;

  /// “oss-cn-beijing.aliyuncs.com” → “cn-beijing”。
  static String regionFromEndpoint(String endpoint) {
    final host = endpoint.replaceFirst(RegExp(r'^https?://'), '').split('/').first;
    final m = RegExp(r'^oss-([a-z0-9-]+?)(-internal)?\.aliyuncs\.com$').firstMatch(host);
    return m?.group(1) ?? '';
  }

  Map<String, dynamic> toJson() => {
        'endpoint': endpoint,
        'region': region,
        'bucket': bucket,
        'access_key_id': accessKeyId,
        'access_key_secret': accessKeySecret,
        'prefix': prefix,
      };

  static RelayConfig? fromJson(Object? raw) {
    final m = raw is String && raw.isNotEmpty ? asMap(jsonDecode(raw)) : asMap(raw);
    if (m.isEmpty) return null;
    final endpoint = asStr(m['endpoint']).trim();
    final c = RelayConfig(
      endpoint: endpoint,
      region: asStr(m['region']).trim().isNotEmpty ? asStr(m['region']).trim() : regionFromEndpoint(endpoint),
      bucket: asStr(m['bucket']).trim(),
      accessKeyId: asStr(m['access_key_id']).trim(),
      accessKeySecret: asStr(m['access_key_secret']).trim(),
      prefix: asStr(m['prefix'], 'hydrospeak/'),
    );
    return c.valid ? c : null;
  }

  @override
  bool operator ==(Object other) => other is RelayConfig && jsonEncode(toJson()) == jsonEncode(other.toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// 连接信息：Hub 的若干地址、令牌，以及可选的 OSS 中转。
class ConnectionInfo {
  const ConnectionInfo({required this.urls, required this.token, this.relay, this.policy = const {}});

  final List<String> urls;
  final String token;
  final RelayConfig? relay;
  final Map<String, dynamic> policy;
}

/// 连接码（Hub 窗口上“复制连接码”或二维码）：`HS1.` 加 base64url(zlib(JSON))，与 hub/hydrospeak_hub/connect.py 一致。
class ConnectionCode {
  static const prefix = 'HS1.';

  static bool looksLike(String text) => text.trim().startsWith(prefix);

  static ConnectionInfo parse(String text) {
    final code = text.replaceAll(RegExp(r'\s'), '');
    if (!code.startsWith(prefix)) throw const FormatException('这不是 HydroSpeak 连接码（应以 HS1. 开头）');
    var body = code.substring(prefix.length);
    body += '=' * ((4 - body.length % 4) % 4);
    final Map<String, dynamic> m;
    try {
      m = asMap(jsonDecode(utf8.decode(ZLibCodec().decode(base64Url.decode(body)))));
    } catch (_) {
      throw const FormatException('连接码不完整，请重新复制或扫码');
    }
    final urls = asList(m['u']).map((e) => asStr(e)).where((e) => e.isNotEmpty).toList();
    final token = asStr(m['t']);
    if (token.isEmpty || (urls.isEmpty && m['o'] == null)) throw const FormatException('连接码里缺少地址或令牌');
    final o = asMap(m['o']);
    final relay = o.isEmpty
        ? null
        : RelayConfig.fromJson({
            'endpoint': o['e'],
            'region': o['r'],
            'bucket': o['b'],
            'access_key_id': o['k'],
            'access_key_secret': o['s'],
            'prefix': o['p'] ?? 'hydrospeak/',
          });
    final policy = asMap(m['a']);
    if (policy['managed'] == true && (policy['target'] != 'hydrospeak' || relay?.prefix != 'hydrospeak/')) {
      throw const FormatException('请使用 LinkHub 的 HydroSpeak 配对码');
    }
    return ConnectionInfo(urls: urls, token: token, relay: relay, policy: policy);
  }

  static String encode(ConnectionInfo info) {
    final m = <String, dynamic>{
      'v': 1,
      'u': info.urls,
      't': info.token,
      if (info.relay != null)
        'o': {
          'e': info.relay!.endpoint,
          'r': info.relay!.region,
          'b': info.relay!.bucket,
          'k': info.relay!.accessKeyId,
          's': info.relay!.accessKeySecret,
          'p': info.relay!.prefix,
        },
    };
    final z = ZLibCodec(level: 9).encode(utf8.encode(jsonEncode(m)));
    return prefix + base64Url.encode(z).replaceAll('=', '');
  }
}

/// 把用户填的“地址”文本（每行一个，或用逗号、空格分隔）拆成列表。
List<String> splitAddresses(String text) => text
    .split(RegExp(r'[\s,，;；]+'))
    .map((e) => e.trim())
    .where((e) => e.isNotEmpty)
    .toList();
