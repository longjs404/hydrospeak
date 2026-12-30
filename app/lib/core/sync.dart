import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:longjs_linkhub/change_sync.dart';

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
    required this._client,
    this.clock = const Clock(),
  });

  final AppDatabase db;
  final EventLog log;
  final Settings settings;
  final String platform;
  final Clock clock;
  final HubClient? Function() _client;

  SyncState state = SyncState.idle;
  String message = '';
  int lastOk = 0;
  int lastPulled = 0;
  bool _closed = false;
  late final ChangeSync _queue = ChangeSync(
    read: db.meta,
    write: db.setMeta,
    ready: () => settings.automatic && configured,
    minutes: () => settings.managed?.minutes ?? settings.syncMinutes,
    run: () async { await syncNow(quiet: true); },
  );
  Completer<bool>? _running;

  bool get configured => settings.hubToken.isNotEmpty && (settings.hubUrls.isNotEmpty || settings.relay != null);

  HubClient? client() => configured ? _client() : null;

  void start() {
    if (!_closed) _queue.resume(unsent: log.unpushedCount > 0 || settings.profileDirty);
  }

  void scheduleSoon() => _queue.changed();

  Future<bool> syncNow({bool quiet = false}) async {
    if (_closed) return false;
    if (_running != null) return _running!.future;
    if (settings.managed?.current == false) {
      message = 'LinkHub 账户变更，请重启本应用';
      notifyListeners();
      return false;
    }
    if (!configured) {
      state = SyncState.notConfigured;
      message = '还没有设置 Hub 地址和令牌';
      notifyListeners();
      return false;
    }
    _queue.begin();
    final done = _running = Completer<bool>();
    state = SyncState.running;
    if (!quiet) notifyListeners();
    HubClient? opened;
    try {
      final hub = client()!;
      opened = hub;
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
      int? profileVersion;
      while (true) {
        final res = await hub.pull(cursor, exclude: log.deviceId, deviceName: name, platform: platform);
        profileVersion = res['profile_version'] as int?;
        final events = asList(res['events']).map((e) => AppEvent.fromJson(asMap(e))).toList();
        final hubSeq = {for (final e in asList(res['events'])) asStr(asMap(e)['id']): asInt(asMap(e)['hub_seq'])};
        pulled += log.ingest(events, hubSeqOf: (e) => hubSeq[e.id]);
        cursor = asInt(res['cursor'], cursor);
        db.setMeta('pull_cursor', '$cursor');
        if (res['more'] != true) break;
      }
      // 3. 服务配置
      // Older Hubs omit the marker and continue to use the legacy path.
      if (settings.profileDirty || profileVersion == null ||
          db.meta('profile_seen') != '$profileVersion') {
        await _syncProfile(hub);
      }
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
      _running = null;
      _queue.finish(state == SyncState.ok);
      opened?.close();
      if (!_closed) notifyListeners();
    }
    return done.future;
  }

  Future<void> _syncProfile(HubClient hub) async {
    final token = settings.hubToken;
    final before = settings.profileUpdated;
    final remote = await hub.getProfile();
    if (before != settings.profileUpdated) return;
    var seen = asInt(remote['updated']);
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
    if (before != settings.profileUpdated) return;
    final localUpdated = settings.profileUpdated;
    if (remoteProviders != null && remoteUpdated > localUpdated) {
      await settings.saveProviders(ProviderConfig(remoteProviders), markDirty: false, updated: remoteUpdated);
    } else if (settings.profileDirty || remoteProviders == null && localUpdated > 0) {
      final payload = jsonEncode({'updated': localUpdated, 'providers': settings.providers.raw});
      final saved = await hub.putProfile(await ProfileCrypto.encrypt(token, payload));
      seen = asInt(saved['updated']);
      if (settings.profileUpdated == localUpdated) settings.clearProfileDirty();
    }
    db.setMeta('profile_seen', '$seen');
  }

  @override
  void dispose() {
    _closed = true;
    _queue.dispose();
    super.dispose();
  }
}
