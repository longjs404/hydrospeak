import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../core/connection.dart';
import '../core/util.dart';
import 'hub.dart';
import 'oss.dart';

/// 中转数据的加密：AES-256-GCM，密钥由 Hub 令牌派生；附加数据是对象名。与 hub/hydrospeak_hub/relay.py 一致。
abstract final class RelayCrypto {
  static final _keys = <String, SecretKey>{};
  static final _magic = ascii.encode('HSE1');

  static Future<SecretKey> key(String token) async {
    final hit = _keys[token];
    if (hit != null) return hit;
    final k = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 20000, bits: 256)
        .deriveKey(secretKey: SecretKey(utf8.encode(token)), nonce: utf8.encode('hydrospeak-relay-v1'));
    _keys[token] = k;
    return k;
  }

  static Future<List<int>> seal(String token, List<int> plain, String aad, {List<int>? nonce}) async {
    final algo = AesGcm.with256bits();
    final box = await algo.encrypt(plain, secretKey: await key(token), nonce: nonce ?? algo.newNonce(), aad: utf8.encode(aad));
    return [..._magic, ...box.concatenation()];
  }

  static Future<List<int>> open(String token, List<int> blob, String aad) async {
    if (blob.length < 32 || !_startsWith(blob, _magic)) throw const FormatException('不是 HydroSpeak 中转数据');
    final box = SecretBox.fromConcatenation(blob.sublist(4), nonceLength: 12, macLength: 16);
    try {
      return await AesGcm.with256bits().decrypt(box, secretKey: await key(token), aad: utf8.encode(aad));
    } on SecretBoxAuthenticationError {
      throw const FormatException('解密失败：令牌不一致（App 和 Hub 的令牌要相同）');
    }
  }

  static bool _startsWith(List<int> a, List<int> p) {
    for (var i = 0; i < p.length; i++) {
      if (a[i] != p[i]) return false;
    }
    return true;
  }
}

/// 信封：HSR1 + 4 字节头长度 + 头部 JSON + 正文，整体 zlib 压缩。
abstract final class RelayEnvelope {
  static final _magic = ascii.encode('HSR1');

  static List<int> pack(Map<String, dynamic> header, [List<int> body = const []]) {
    final h = utf8.encode(jsonEncode(header));
    final len = ByteData(4)..setUint32(0, h.length);
    return ZLibCodec(level: 6).encode([..._magic, ...len.buffer.asUint8List(), ...h, ...body]);
  }

  static (Map<String, dynamic>, List<int>) unpack(List<int> data) {
    final raw = Uint8List.fromList(ZLibCodec().decode(data));
    if (raw.length < 8 || ascii.decode(raw.sublist(0, 4), allowInvalid: true) != 'HSR1') {
      throw const FormatException('中转信封格式不对');
    }
    final n = ByteData.sublistView(raw, 4, 8).getUint32(0);
    return (asMap(jsonDecode(utf8.decode(raw.sublist(8, 8 + n)))), raw.sublist(8 + n));
  }
}

/// 经阿里云 OSS 中转访问 Hub：请求加密后放进存储桶的 rq/，Hub 处理后把回复放进 rs/。
class RelayRoute implements HubRoute {
  RelayRoute(this.config, this.token, {OssClient? oss, http.Client? client, this.pollMin = const Duration(milliseconds: 500)})
      : oss = oss ??
            OssClient(
              endpoint: config.endpoint,
              region: config.region,
              bucket: config.bucket,
              accessKeyId: config.accessKeyId,
              secret: config.accessKeySecret,
              client: client,
            );

  final RelayConfig config;
  final String token;
  final OssClient oss;
  final Duration pollMin;
  static final _rand = Random.secure();

  String get prefix => config.prefix;

  @override
  String get label => 'OSS 中转';

  @override
  bool get isRelay => true;

  @override
  Future<bool> probe(Duration timeout) async => true;

  static String newId() =>
      '${DateTime.now().millisecondsSinceEpoch}-${List.generate(8, (_) => _rand.nextInt(16).toRadixString(16)).join()}';

  @override
  Future<HubReply> send(String method, String path,
      {Map<String, String>? query, List<int>? body, String? contentType, required Duration timeout}) async {
    final id = newId();
    final reqRel = 'rq/$id', resRel = 'rs/$id';
    try {
      final env = RelayEnvelope.pack({
        'm': method,
        'p': path,
        if (query != null && query.isNotEmpty) 'q': query,
        'ct': ?contentType,
      }, body ?? const []);
      await oss.put('$prefix$reqRel', await RelayCrypto.seal(token, env, reqRel));
      final deadline = DateTime.now().add(timeout);
      var wait = pollMin;
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(wait);
        final data = await oss.get('$prefix$resRel');
        if (data != null) {
          unawaited(oss.delete('$prefix$resRel').catchError((_) {}));
          final (head, bytes) = RelayEnvelope.unpack(await RelayCrypto.open(token, data, resRel));
          return HubReply(asInt(head['s'], 500), bytes, contentType: asStr(head['ct']));
        }
        wait = Duration(milliseconds: min(2000, (wait.inMilliseconds * 1.4).round()));
      }
      try {
        await oss.delete('$prefix$reqRel');           // 撤回请求，免得 Hub 之后白白处理
      } on OssException {
        // 撤回失败无所谓：Hub 会丢弃十分钟前的请求
      }
      throw HubException('经 OSS 中转等了 ${timeout.inSeconds} 秒，Hub 没有回应。请在电脑 Hub 开启中转时段或改用直连。', network: true);
    } on OssException catch (e) {
      throw HubException('OSS 中转：${e.message}。', network: e.network, status: e.status);
    } on FormatException catch (e) {
      throw HubException('OSS 中转：${e.message}');
    }
  }

  /// Hub 最近一次在中转上“报到”的时间（Hub 每分钟写一次心跳）；没有心跳返回 null。
  Future<DateTime?> heartbeat() async {
    final data = await oss.get('${prefix}hb');
    if (data == null) return null;
    final m = asMap(jsonDecode(utf8.decode(await RelayCrypto.open(token, data, 'hb'))));
    return DateTime.fromMillisecondsSinceEpoch(asInt(m['ts']));
  }

  /// 读、写、列举、删除一个测试对象，检查 AccessKey 权限。
  Future<String> selfTest() async {
    final key = '${prefix}test/${newId()}';
    final payload = await RelayCrypto.seal(token, utf8.encode('hello'), 'test');
    await oss.put(key, payload);
    final got = await oss.get(key);
    if (got == null || got.length != payload.length) throw OssException('写入后读不回来');
    final listed = await oss.list(key);
    await oss.delete(key);
    if (!listed.contains(key)) throw OssException('没有列举权限（ListObjects），请在 RAM 权限里加上 oss:ListObjects');
    final beat = await heartbeat().catchError((_) => null);
    if (beat == null) return 'OSS 读写正常，但还没有收到 Hub 的心跳：请在 Hub 窗口里启用 OSS 中转';
    final ago = DateTime.now().difference(beat).inSeconds;
    return ago < 180 ? 'OSS 读写正常，Hub 在线（$ago 秒前报到）' : 'OSS 读写正常，但 Hub ${(ago / 60).round()} 分钟没有报到：口袋盘电脑可能关机了';
  }

  @override
  void close() => oss.close();
}
