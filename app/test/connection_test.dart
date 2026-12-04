import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/core/connection.dart';
import 'package:hydrospeak/core/db.dart';
import 'package:hydrospeak/core/events.dart';
import 'package:hydrospeak/core/projector.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/services/hub.dart';
import 'package:hydrospeak/services/hub_connection.dart';

/// 由 Hub（Python，hydrospeak_hub/connect.py）生成的连接码，含 4 个地址和 OSS 中转设置。
const pythonCode =
    'HS1.eNptjNFqwjAUQP_lPrdpEl3VvMlQEGQv-jA29tDGrNakSWhu3Zz477swhyASLiHnnJszHEGJDAZQ77BHjKooYtDWYNQMq9YJORozTMwbVNPJjEP2nwnOmeCCRtKM7u2MaDllgkl-r-SEcTrij39kgKBgKF_c8tN-ld2PdY0c6rfuddssPO0FUGcw1ISUcu3z2rSH1jescu1p8DoxHTrKeipulkBNwAXfHFK-P-36kKKpLHFLfL2dr55w8V110ZnrNa-fd6QT6SvZGN0bfPQQkspI5e3nAi6XX6VDZrM';

/// 一条假的线路：可以设置通不通，记录收到的请求。
class FakeRoute implements HubRoute {
  FakeRoute(this.label, {this.up = true, this.isRelay = false});

  @override
  final String label;
  @override
  final bool isRelay;
  bool up;
  int sent = 0;

  @override
  Future<HubReply> send(String method, String path,
      {Map<String, String>? query, List<int>? body, String? contentType, required Duration timeout}) async {
    if (!up) throw HubException('连不上 $label。', network: true);
    sent++;
    return HubReply(200, utf8.encode(jsonEncode({'route': label, 'path': path})));
  }

  @override
  Future<bool> probe(Duration timeout) async => up;

  @override
  void close() {}
}

void main() {
  test('能解析 Hub 生成的连接码，且 Dart 编码后能还原', () {
    final info = ConnectionCode.parse('  ${pythonCode.substring(0, 30)}\n${pythonCode.substring(30)} ');
    expect(info.urls, [
      'http://pocketpc.tail1234.ts.net:8790',
      'http://100.101.102.103:8790',
      'http://192.168.1.20:8790',
      'http://127.0.0.1:8790',
    ]);
    expect(info.token, 'u6NlFfkw6mzklg2ubZmXTgEn');
    final r = info.relay!;
    expect([r.endpoint, r.region, r.bucket, r.accessKeyId, r.prefix],
        ['oss-cn-beijing.aliyuncs.com', 'cn-beijing', 'longjs-hydrospeak', 'LTAI5tExampleExampleAbCd', 'hydrospeak/']);
    final again = ConnectionCode.parse(ConnectionCode.encode(info));
    expect(again.urls, info.urls);
    expect(again.relay, info.relay);
    expect(() => ConnectionCode.parse('hello'), throwsFormatException);
    expect(() => ConnectionCode.parse('HS1.abc'), throwsFormatException);
    expect(RelayConfig.regionFromEndpoint('https://oss-cn-hangzhou.aliyuncs.com'), 'cn-hangzhou');
    expect(splitAddresses('100.1.2.3:8790\n pc.ts.net, 192.168.1.2；'), ['100.1.2.3:8790', 'pc.ts.net', '192.168.1.2']);
  });

  test('多条线路：用能通的直连；直连都断了就走中转；请求中途断线会换线重试', () async {
    final a = FakeRoute('直连 A', up: false);
    final b = FakeRoute('直连 B');
    final relay = FakeRoute('OSS 中转', isRelay: true);
    final router = HubRouter([a, b, relay], probeTimeout: const Duration(milliseconds: 50));
    final hub = HubClient.routed(router, 'tok');
    expect((await hub.info())['route'], '直连 B');
    expect(hub.routeLabel, '直连 B');

    b.up = false;                    // 用着的线路断了：这次请求自动换到中转
    expect((await hub.info())['route'], 'OSS 中转');
    expect(hub.routeLabel, 'OSS 中转');

    a.up = true;                     // 重新挑选时优先直连
    expect((await router.pick(force: true)).label, '直连 A');

    relay.up = false;
    a.up = false;
    await expectLater(hub.info(), throwsA(isA<HubException>().having((e) => e.network, 'network', true)));
  });

  test('设置里的地址、令牌和中转变了就重建线路', () async {
    final db = AppDatabase.memory();
    final log = EventLog(db, Projector(db), deviceId: 'd1');
    final settings = Settings(db, log, MemorySecretStore());
    var built = 0;
    final conn = HubConnection(settings,
        relayFactory: (c, t) {
          built++;
          return FakeRoute('OSS 中转', isRelay: true);
        },
        httpFactory: () => MockClient((req) async => http.Response('{"ok":true,"name":"hydrospeak-hub"}', 200)));
    expect(conn.client(), isNull);
    await settings.applyConnection(ConnectionCode.parse(pythonCode));
    expect(settings.hubUrls.length, 4);
    expect(settings.relay?.bucket, 'longjs-hydrospeak');
    final c1 = conn.client()!;
    expect(c1.router.routes.length, 5);
    expect(identical(conn.client()!.router, c1.router), isTrue);
    expect(built, 1);
    settings.setLocal('hub_url', '100.1.2.3');
    expect(conn.client()!.router.routes.length, 2);
    // 只有中转、没有直连地址时也算设置好了
    settings.setLocal('hub_url', '');
    expect(conn.client()!.router.routes.single.isRelay, isTrue);
    // 重新载入：中转设置存在安全存储里
    final settings2 = Settings(db, log, settings.secrets);
    await settings2.load();
    expect(settings2.relay, settings.relay);
  });
}
