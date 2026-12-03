import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../services/hub.dart';
import 'db.dart';
import 'events.dart';
import 'settings.dart';
import 'util.dart';

enum SyncState { idle, running, ok, error, notConfigured }

/// 三端同步：先推送本机新事件，再拉取其它设备的事件，最后同步加密的服务配置。
class SyncService extends ChangeNotifier {
  SyncService({
    required this.db,
    required this.log,
    required this.settings,
    required this.platform,
    HubClient Function(String url, String token)? clientFactory,
    this.clock = const Clock(),
  }) : _factory = clientFactory ?? ((u, t) => HubClient(u, t));

  final AppDatabase db;
  final EventLog log;
  final Settings settings;
  final String platform;
  final Clock clock;
  final HubClient Function(String url, String token) _factory;

  SyncState state = SyncState.idle;
  String message = '';
  int lastOk = 0;
  int lastPulled = 0;
  Timer? _periodic;
  Timer? _soon;
  Completer<bool>? _running;

  bool get configured => settings.hubUrl.isNotEmpty && settings.hubToken.isNotEmpty;

  HubClient? client() => configured ? _factory(settings.hubUrl, settings.hubToken) : null;

  void start({Duration every = const Duration(minutes: 5)}) {
    _periodic?.cancel();
    _periodic = Timer.periodic(every, (_) => syncNow(quiet: true));
  }

  /// 本机有新事件后调用：8 秒内的多次改动合并成一次同步。
  void scheduleSoon() {
    if (!configured) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 8), () => syncNow(quiet: true));
  }

  Future<bool> syncNow({bool quiet = false}) async {
    if (_running != null) return _running!.future;
    if (!configured) {
      state = SyncState.notConfigured;
      message = '还没有设置 Hub 地址和令牌';
      notifyListeners();
      return false;
    }
    final done = _running = Completer<bool>();
    state = SyncState.running;
    if (!quiet) notifyListeners();
    final hub = client()!;
    try {
      final name = settings.deviceName;
      // 1. 推送
      var pushed = 0;
      while (true) {
        final batch = log.unpushed(500);
        if (batch.isEmpty) break;
        await hub.push(log.deviceId, [for (final e in batch) e.toJson()], deviceName: name, platform: platform);
        log.markPushed(batch.map((e) => e.id));
        pushed += batch.length;
      }
      // 2. 拉取
      var cursor = int.tryParse(db.meta('pull_cursor') ?? '') ?? 0;
      var pulled = 0;
      while (true) {
        final res = await hub.pull(cursor, exclude: log.deviceId, deviceName: name, platform: platform);
        final events = asList(res['events']).map((e) => AppEvent.fromJson(asMap(e))).toList();
        final hubSeq = {for (final e in asList(res['events'])) asStr(asMap(e)['id']): asInt(asMap(e)['hub_seq'])};
        pulled += log.ingest(events, hubSeqOf: (e) => hubSeq[e.id]);
        cursor = asInt(res['cursor'], cursor);
        db.setMeta('pull_cursor', '$cursor');
        if (res['more'] != true) break;
      }
      // 3. 服务配置
      await _syncProfile(hub);
      lastPulled = pulled;
      lastOk = clock.nowMs();
      db.setMeta('last_sync_ok', '$lastOk');
      state = SyncState.ok;
      message = pulled + pushed == 0 ? '已是最新' : '上传 $pushed 条，收到 $pulled 条';
      done.complete(true);
    } on HubException catch (e) {
      state = SyncState.error;
      message = e.message;
      done.complete(false);
    } catch (e) {
      state = SyncState.error;
      message = '同步出错：$e';
      done.complete(false);
    } finally {
      hub.close();
      _running = null;
      notifyListeners();
    }
    return done.future;
  }

  Future<void> _syncProfile(HubClient hub) async {
    final token = settings.hubToken;
    final remote = await hub.getProfile();
    final data = asStr(remote['data']);
    var remoteUpdated = 0;
    Map<String, dynamic>? remoteProviders;
    if (data.isNotEmpty) {
      try {
        final m = asMap(jsonDecode(await ProfileCrypto.decrypt(token, data)));
        remoteUpdated = asInt(m['updated']);
        remoteProviders = asMap(m['providers']);
      } catch (_) {
        remoteProviders = null;                // 令牌换过：旧密文解不开，用本机配置覆盖
      }
    }
    final localUpdated = settings.profileUpdated;
    if (remoteProviders != null && remoteUpdated > localUpdated) {
      await settings.saveProviders(ProviderConfig(remoteProviders), markDirty: false, updated: remoteUpdated);
    } else if (settings.profileDirty || remoteProviders == null && localUpdated > 0) {
      final payload = jsonEncode({'updated': localUpdated, 'providers': settings.providers.raw});
      await hub.putProfile(await ProfileCrypto.encrypt(token, payload));
      settings.clearProfileDirty();
    }
  }

  @override
  void dispose() {
    _periodic?.cancel();
    _soon?.cancel();
    super.dispose();
  }
}
