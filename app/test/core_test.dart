import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/db.dart';
import 'package:hydrospeak/core/events.dart';
import 'package:hydrospeak/core/projector.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/core/study.dart';
import 'package:hydrospeak/core/sync.dart';
import 'package:hydrospeak/core/util.dart';
import 'package:hydrospeak/services/hub.dart';

import 'fake_hub.dart';

class Device {
  Device(String id, this.clock, FakeHub hub) {
    db = AppDatabase.memory();
    log = EventLog(db, Projector(db), deviceId: id, clock: clock);
    study = Study(db, log, clock: clock);
    settings = Settings(db, log, MemorySecretStore(), clock: clock);
    settings.setLocal('hub_url', 'hub.test:8790');
    settings.setLocal('hub_token', hub.token);
    sync = SyncService(
        db: db, log: log, settings: settings, platform: 'test', clock: clock,
        client: () => HubClient('hub.test:8790', settings.hubToken, client: hub.client()));
  }

  final ManualClock clock;
  late final AppDatabase db;
  late final EventLog log;
  late final Study study;
  late final Settings settings;
  late final SyncService sync;

  Map<String, Object?> state(String cardId) =>
      Map.of(db.select('SELECT * FROM card_state WHERE card_id = ?', [cardId]).first);
}

void main() {
  testWidgets('等待最后一次编辑，手动完成会取消自动任务', (tester) async {
    final hub = FakeHub();
    final d = Device('pc', ManualClock(DateTime(2026, 12, 4)), hub);
    d.log.onLocalCommit = d.sync.scheduleSoon;
    d.sync.start();
    d.study.addCard(kind: 'term', front: '降水', back: 'precipitation');
    await tester.pump(const Duration(minutes: 29));
    expect(hub.requests, 0);
    d.study.addCard(kind: 'term', front: '径流', back: 'runoff');
    await tester.pump(const Duration(minutes: 29));
    expect(hub.requests, 0);
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(hub.events.length, 2);
    d.settings.syncMinutes = 1;
    d.study.addCard(kind: 'term', front: '雨', back: 'rain');
    await d.sync.syncNow();
    final sent = hub.requests;
    await tester.pump(const Duration(hours: 1));
    expect(hub.requests, sent);
    expect(hub.events.length, 3);
    d.sync.dispose();
  });

  test('未修改无网络请求，手动刷新跳过未改变的加密配置', () async {
    final hub = FakeHub();
    final d = Device('pc', ManualClock(DateTime(2026, 12, 4)), hub);
    addTearDown(d.sync.dispose);
    expect(d.settings.syncMinutes, 30);
    d.sync.start();
    expect(hub.requests, 0);
    expect(await d.sync.syncNow(), isTrue);
    expect(await d.sync.syncNow(), isTrue);
    expect(hub.profileReads, 1);
    hub.profileUpdated++;
    expect(await d.sync.syncNow(), isTrue);
    expect(hub.profileReads, 2);
  });

  test('三台设备离线各自复习，同步后卡片状态完全一致', () async {
    final hub = FakeHub();
    final clock = ManualClock(DateTime(2026, 12, 4, 9));
    final pc = Device('pc-office', clock, hub);
    final laptop = Device('pc-home', clock, hub);
    final phone = Device('phone', clock, hub);

    final id = pc.study.addCard(kind: 'term', front: '蒸散发', back: 'evapotranspiration');
    expect(await pc.sync.syncNow(), isTrue);
    expect(await phone.sync.syncNow(), isTrue);
    expect(await laptop.sync.syncNow(), isTrue);
    expect(phone.study.card(id)!.back, 'evapotranspiration');

    // 手机和笔记本离线时各复习一次，时间不同
    clock.advance(const Duration(hours: 1));
    phone.study.review(id, 3, mode: 'speak', score: 82);
    clock.advance(const Duration(hours: 2));
    laptop.study.review(id, 1);
    clock.advance(const Duration(days: 1));
    pc.study.review(id, 3);

    // 以不同顺序同步
    await laptop.sync.syncNow();
    await pc.sync.syncNow();
    await phone.sync.syncNow();
    await laptop.sync.syncNow();
    await pc.sync.syncNow();

    final a = pc.state(id), b = laptop.state(id), c = phone.state(id);
    expect(a, equals(b));
    expect(b, equals(c));
    expect(a['reps'], 3);

    // 与“按时间顺序在一台设备上复习”的结果相同
    final solo = Device('solo', ManualClock(DateTime(2026, 12, 4, 9)), FakeHub());
    final sid = solo.study.addCard(kind: 'term', front: '蒸散发', back: 'evapotranspiration');
    solo.clock.advance(const Duration(hours: 1));
    solo.study.review(sid, 3);
    solo.clock.advance(const Duration(hours: 2));
    solo.study.review(sid, 1);
    solo.clock.advance(const Duration(days: 1));
    solo.study.review(sid, 3);
    final s = solo.state(sid);
    expect(a['due'], s['due']);
    expect(a['stability'], s['stability']);
  });

  test('重复同步不会产生重复事件，重建投影结果不变', () async {
    final hub = FakeHub();
    final clock = ManualClock(DateTime(2026, 12, 4, 21));
    final pc = Device('pc', clock, hub);
    final phone = Device('phone', clock, hub);
    pc.study.addCard(kind: 'phrase', front: '活动层厚度', back: 'active layer thickness');
    pc.study.logPractice('review', 300, items: 10);
    await pc.sync.syncNow();
    await pc.sync.syncNow();
    await phone.sync.syncNow();
    await phone.sync.syncNow();
    expect(hub.events.length, 2);
    expect(phone.study.cardCount, 1);
    expect(phone.study.today.seconds, 300);
    final before = phone.db.select('SELECT * FROM card_state').map(Map.of).toList();
    phone.log.rebuild();
    expect(phone.db.select('SELECT * FROM card_state').map(Map.of).toList(), before);
  });

  test('同一英文内容不会重复建卡', () {
    final d = Device('pc', ManualClock(DateTime(2026, 12, 4)), FakeHub());
    final a = d.study.addCard(kind: 'sentence', front: 'x', back: 'Runoff increased.');
    final b = d.study.addCard(kind: 'sentence', front: 'y', back: ' runoff increased. ');
    expect(a, b);
    expect(d.study.cardCount, 1);
  });

  test('每日新卡上限与到期卡片', () {
    final clock = ManualClock(DateTime(2026, 12, 4, 8));
    final d = Device('pc', clock, FakeHub());
    for (var i = 0; i < 20; i++) {
      d.study.addCard(kind: 'phrase', front: '$i', back: 'phrase number $i');
    }
    var due = d.study.dueCards(newPerDay: 5);
    expect(due.length, 5);
    for (final c in due) {
      d.study.review(c.id, 4);
    }
    expect(d.study.dueCards(newPerDay: 5), isEmpty);        // 今天的新卡额度用完
    clock.advance(const Duration(days: 1));
    due = d.study.dueCards(newPerDay: 5);
    expect(due.where((c) => c.isNew).length, 5);
  });

  test('连续天数：练够 3 分钟才算一天', () {
    final clock = ManualClock(DateTime(2026, 12, 1, 22));
    final d = Device('pc', clock, FakeHub());
    for (var i = 0; i < 3; i++) {
      d.study.logPractice('review', 200);
      clock.advance(const Duration(days: 1));
    }
    d.study.logPractice('review', 60);                     // 今天只练了 1 分钟
    expect(d.study.streak(), 3);
    d.study.logPractice('speak', 150);
    expect(d.study.streak(), 4);
    expect(d.study.today.byKind, {'review': 60, 'speak': 150});
  });

  test('服务配置加密后经 Hub 传给另一台设备', () async {
    final hub = FakeHub();
    final clock = ManualClock(DateTime(2026, 12, 4, 9));
    final pc = Device('pc', clock, hub);
    final phone = Device('phone', clock, hub);
    final cfg = ProviderConfig()..set('deepseek', 'api_key', 'sk-secret');
    await pc.settings.saveProviders(cfg);
    await pc.sync.syncNow();
    expect(hub.profile, isNotEmpty);
    expect(hub.profile.contains('sk-secret'), isFalse);    // Hub 上只有密文
    await phone.sync.syncNow();
    expect(phone.settings.providers.get('deepseek', 'api_key'), 'sk-secret');
    expect(phone.settings.providers.order('tts').first, 'azure');
  });

  test('同步设置（提醒时间）在设备间同步', () async {
    final hub = FakeHub();
    final clock = ManualClock(DateTime(2026, 12, 4, 9));
    final pc = Device('pc', clock, hub);
    final phone = Device('phone', clock, hub);
    expect(phone.settings.reminderTime, '22:00');
    pc.settings.setSynced('reminder_time', '21:30');
    await pc.sync.syncNow();
    await phone.sync.syncNow();
    expect(phone.settings.reminderTime, '21:30');
  });

  test('Hub 连不上或令牌错误时给出中文提示', () async {
    final hub = FakeHub()..down = true;
    final d = Device('pc', ManualClock(DateTime(2026, 12, 4)), hub);
    expect(await d.sync.syncNow(), isFalse);
    expect(d.sync.state, SyncState.error);
    expect(d.sync.message, contains('Tailscale'));
    hub.down = false;
    d.settings.setLocal('hub_token', 'wrong');
    expect(await d.sync.syncNow(), isFalse);
    expect(d.sync.message, contains('令牌'));
  });

  test('Hub 还是旧版本、没有新接口时提示更新 Hub', () async {
    final c = HubClient('hub.test:8790', 'tok',
        client: MockClient((req) async => req.url.path.contains('/vocab')
            ? http.Response('{"detail":"Not Found"}', 404)
            : http.Response('{"detail":"找不到这篇文献（可能已从 EndNote 删除）"}', 404)));
    await expectLater(c.vocab(7), throwsA(predicate((e) => '$e'.contains('Hub 版本太旧'))));
    await expectLater(c.annotationStatus(7), throwsA(predicate((e) => '$e'.contains('找不到这篇文献'))));
  });

  test('版本号和 pubspec.yaml 一致', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(line.split(':').last.trim().split('+').first, AppState.version);
  });

  test('工具函数', () {
    expect(HubClient.normalize('100.64.1.2'), 'http://100.64.1.2:8790');
    expect(HubClient.normalize('http://pc.tail.ts.net:8790/'), 'http://pc.tail.ts.net:8790');
    expect(splitSentences('Runoff rose by 3.5 mm (Wang et al. 2019). See Fig. 2. It peaks.'),
        ['Runoff rose by 3.5 mm (Wang et al. 2019).', 'See Fig. 2.', 'It peaks.']);
    expect(wordOverlap('Snowmelt runoff peaks in May', 'snowmelt runoff peak in may'), closeTo(0.8, 0.01));
    expect(extractJson('好的：```json\n{"a": 1}\n```'), {'a': 1});
    expect(extractJson('结果 [1, 2] 完'), [1, 2]);
  });
}
