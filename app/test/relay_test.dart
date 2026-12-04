import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/core/connection.dart';
import 'package:hydrospeak/services/hub.dart';
import 'package:hydrospeak/services/oss.dart';
import 'package:hydrospeak/services/relay.dart';

/// Hub（Python）用固定随机数加密的回复，见 hub/tests/test_relay.py::test_vector_for_dart。
const pythonVector = 'SFNFMQABAgMEBQYHCAkKCxZl1MORkXB1jmKLQgQiJGJrsylk2DmMmatT+ADIyYpR0G4rs87CxXP7nuN8n7BYTyyfErspgpHs9HBRq5tE6F/zNK3T6+vpAhLqLeM=';

/// 官方 SDK（alibabacloud-oss-v2）对同样四个请求算出的签名，见 hub/tests/oss_sdk_signatures.json。
const sdkSignatures = [
  'OSS4-HMAC-SHA256 Credential=LTAI5tTestKeyId/20261204/cn-beijing/oss/aliyun_v4_request,Signature=a507bc239cd6e4606a3bb932922b28673e5a875b068ec90f0d7987fcf6cfc3b6',
  'OSS4-HMAC-SHA256 Credential=LTAI5tTestKeyId/20261204/cn-beijing/oss/aliyun_v4_request,Signature=151e802d940e975b03adebc393bc6a770b2caf61f1ebe700a2797318c76bf926',
  'OSS4-HMAC-SHA256 Credential=LTAI5tTestKeyId/20261204/cn-beijing/oss/aliyun_v4_request,Signature=b321940d37b5728d0cbeeb79f4a339960c63763d3dab2e0529d92363aced4ddc',
  'OSS4-HMAC-SHA256 Credential=LTAI5tTestKeyId/20261204/cn-beijing/oss/aliyun_v4_request,Signature=903214a403a185b242370db1c139f1a6d82f2a74519c25b9f32eba353c6d823d',
];

const cfg = RelayConfig(
    endpoint: 'oss-cn-beijing.aliyuncs.com', region: 'cn-beijing', bucket: 'bucket1', accessKeyId: 'AK', accessKeySecret: 'SK');

/// 内存里的 OSS + 一个模拟的 Hub：收到 rq/ 请求就解密、处理，把加密的回复放到 rs/。
class FakeRelay {
  FakeRelay(this.token, {this.respond = true});

  final String token;
  bool respond;
  final Map<String, List<int>> objects = {};
  final List<Map<String, dynamic>> seen = [];

  http.Client client() => MockClient((req) async {
        final auth = req.headers['Authorization'] ?? '';
        expect(auth, startsWith('OSS4-HMAC-SHA256 Credential=AK/'));
        expect(req.headers['x-oss-content-sha256'], 'UNSIGNED-PAYLOAD');
        expect(req.url.host, 'bucket1.oss-cn-beijing.aliyuncs.com');
        final key = Uri.decodeComponent(req.url.path.substring(1));
        if (req.method == 'PUT') {
          objects[key] = req.bodyBytes;
          if (respond && key.contains('/rq/')) unawaited(_answer(key));
          return http.Response('', 200);
        }
        if (req.method == 'DELETE') {
          objects.remove(key);
          return http.Response('', 204);
        }
        if (key.isEmpty) {
          final prefix = req.url.queryParameters['prefix'] ?? '';
          final keys = objects.keys.where((k) => k.startsWith(prefix)).map((k) => '<Contents><Key>$k</Key></Contents>').join();
          return http.Response('<ListBucketResult xmlns="http://doc.oss-cn-hangzhou.aliyuncs.com">$keys</ListBucketResult>', 200);
        }
        final v = objects[key];
        return v == null ? http.Response('<Error><Code>NoSuchKey</Code></Error>', 404) : http.Response.bytes(v, 200);
      });

  Future<void> _answer(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final rel = key.substring('hydrospeak/'.length);
    final (head, body) = RelayEnvelope.unpack(await RelayCrypto.open(token, objects.remove(key)!, rel));
    seen.add({...head, 'body': utf8.decode(body)});
    final out = utf8.encode(jsonEncode({'path': head['p'], 'query': head['q'], 'echo': body.isEmpty ? null : jsonDecode(utf8.decode(body))}));
    final resRel = 'rs/${rel.substring(3)}';
    objects['hydrospeak/$resRel'] = await RelayCrypto.seal(token, RelayEnvelope.pack({'s': 200, 'ct': 'application/json'}, out), resRel);
  }
}

void main() {
  test('OSS V4 签名：与阿里云文档示例、官方 SDK 一致', () {
    final creq = OssSigner.canonicalRequest('PUT', 'examplebucket', 'exampleobject', {}, {
      'Content-Disposition': 'attachment',
      'Content-Length': '3',
      'Content-MD5': 'ICy5YqxZB1uWSwcVLSNLcA==',
      'Content-Type': 'text/plain',
      'x-oss-date': '20250411T064124Z',
      'x-oss-content-sha256': 'UNSIGNED-PAYLOAD',
    }, [
      'content-disposition',
      'content-length'
    ]);
    expect(sha256.convert(utf8.encode(creq)).toString(), 'c46d96390bdbc2d739ac9363293ae9d710b14e48081fcb22cd8ad54b63136eca');
    final s = OssSigner(accessKeyId: 'LTAI5tTestKeyId', secret: 'TestSecretValue123', region: 'cn-beijing');
    final when = DateTime.utc(2026, 12, 4, 8, 30, 5);
    final got = [
      s.sign('PUT', 'my-bucket', 'hydrospeak/rq/1764837005000-abc', {}, {'Content-Type': 'application/octet-stream'}, when: when),
      s.sign('GET', 'my-bucket', 'hydrospeak/rs/x y+z~1', {}, {}, when: when),
      s.sign('DELETE', 'my-bucket', 'hydrospeak/hb', {}, {}, when: when),
      s.sign('GET', 'my-bucket', '', {'list-type': '2', 'max-keys': '50', 'prefix': 'hydrospeak/rq/'}, {}, when: when),
    ].map((h) => h['Authorization']).toList();
    expect(got, sdkSignatures);
    expect(ossUriEncode('a b/c~d+é', keepSlash: true), 'a%20b/c~d%2B%C3%A9');
  });

  test('能解开 Hub（Python）加密的回复；自己加密的也能解开', () async {
    final (head, body) =
        RelayEnvelope.unpack(await RelayCrypto.open('tok-123', base64Decode(pythonVector), 'rs/1764837005000-abc'));
    expect(head, {'s': 200, 'ct': 'application/json'});
    expect(utf8.decode(body), '{"ok":true}');
    final again = await RelayCrypto.seal('tok-123', RelayEnvelope.pack(head, body), 'rs/1764837005000-abc', nonce: List.generate(12, (i) => i));
    expect(base64Encode(again), pythonVector);
    await expectLater(RelayCrypto.open('other', again, 'rs/1764837005000-abc'), throwsFormatException);
    await expectLater(RelayCrypto.open('tok-123', again, 'rs/other'), throwsFormatException);
  });

  test('经 OSS 中转访问 Hub：带查询参数和正文的请求、超时、权限错误', () async {
    final fake = FakeRelay('tok');
    final route = RelayRoute(cfg, 'tok', client: fake.client(), pollMin: const Duration(milliseconds: 20));
    final hub = HubClient.routed(HubRouter([route]), 'tok');
    final info = await hub.call('GET', '/api/sync/pull', query: {'after': '5', 'exclude': 'me'});
    expect(info['path'], '/api/sync/pull');
    expect(info['query'], {'after': '5', 'exclude': 'me'});
    final pushed = await hub.call('POST', '/api/sync/push', body: {'events': [1, 2]});
    expect(pushed['echo'], {'events': [1, 2]});
    expect(fake.seen.last['ct'], 'application/json');
    // 回复取走后删除，请求也不留在存储桶里
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(fake.objects.keys.where((k) => !k.endsWith('/hb')), isEmpty);
    expect(hub.routeLabel, 'OSS 中转');

    fake.respond = false;
    final slow = RelayRoute(cfg, 'tok', client: fake.client(), pollMin: const Duration(milliseconds: 20));
    await expectLater(
        slow.send('GET', '/api/info', timeout: const Duration(milliseconds: 300)),
        throwsA(isA<HubException>().having((e) => e.network, 'network', true).having((e) => e.message, 'message', contains('没有回应'))));
    expect(fake.objects.keys.where((k) => k.contains('/rq/')), isEmpty, reason: '超时后撤回请求');

    final denied = RelayRoute(cfg, 'tok',
        client: MockClient((req) async => http.Response('<Error><Code>AccessDenied</Code><Message>x</Message></Error>', 403)));
    await expectLater(denied.send('GET', '/api/info', timeout: const Duration(seconds: 2)),
        throwsA(isA<HubException>().having((e) => e.message, 'message', contains('没有权限'))));
  });

  test('手机时间不准：按 OSS 返回的服务器时间校正后重试', () async {
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      if (calls == 1) {
        return http.Response(
            '<Error><Code>RequestTimeTooSkewed</Code><Message>skewed</Message><ServerTime>2030-01-01T00:00:00.000Z</ServerTime></Error>', 403);
      }
      expect(req.headers['x-oss-date'], anyOf(startsWith('2030'), startsWith('20291231T2359')));
      return http.Response('', 200);
    });
    final oss = OssClient(endpoint: cfg.endpoint, region: cfg.region, bucket: cfg.bucket, accessKeyId: 'AK', secret: 'SK', client: client);
    await oss.put('k', [1]);
    expect(calls, 2);
    expect(oss.clockOffsetMs, greaterThan(0));
  });

  test('中转自检：读写列举删除，并报告 Hub 心跳', () async {
    final fake = FakeRelay('tok', respond: false);
    final route = RelayRoute(cfg, 'tok', client: fake.client());
    expect(await route.selfTest(), contains('还没有收到 Hub 的心跳'));
    fake.objects['hydrospeak/hb'] = await RelayCrypto.seal('tok', utf8.encode(jsonEncode({'ts': DateTime.now().millisecondsSinceEpoch})), 'hb');
    expect(await route.selfTest(), contains('Hub 在线'));
  });
}
