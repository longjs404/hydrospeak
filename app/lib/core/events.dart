import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'db.dart';
import 'projector.dart';
import 'util.dart';

/// 事件类型。每台设备只追加事件，状态全部由事件推导，所以三端同步不会互相覆盖。
abstract final class Ev {
  static const cardAdd = 'card.add';
  static const cardEdit = 'card.edit';
  static const cardDelete = 'card.delete';
  static const cardReview = 'card.review';
  static const practice = 'practice.log';
  static const paperProgress = 'paper.progress';
  static const paperRetell = 'paper.retell';
  static const termUpsert = 'term.upsert';
  static const termStar = 'term.star';
  static const roleplayFinish = 'roleplay.finish';
  static const mistakeAdd = 'mistake.add';
  static const settingSet = 'settings.set';

  /// 通用文档：{coll, id, data} 或 {coll, id, deleted: true}，同一 (coll, id) 以最后写入的为准。
  /// 新功能（已认识的词、面试答案、口语日记、幻灯片、精听材料……）都用它，不必每次加新表。
  static const docPut = 'doc.put';

  /// 通用记录：{coll, ...}，只追加（发音评分、讲解计时等统计用）。
  static const record = 'rec.add';
}

class AppEvent {
  AppEvent({
    required this.id,
    required this.deviceId,
    required this.seq,
    required this.ts,
    required this.type,
    required this.data,
  });

  factory AppEvent.fromJson(Map<String, dynamic> j) => AppEvent(
        id: asStr(j['id']),
        deviceId: asStr(j['device_id']),
        seq: asInt(j['seq']),
        ts: asInt(j['ts']),
        type: asStr(j['type']),
        data: asMap(j['data']),
      );

  final String id;
  final String deviceId;
  final int seq;
  final int ts;
  final String type;
  final Map<String, dynamic> data;

  Map<String, dynamic> toJson() =>
      {'id': id, 'device_id': deviceId, 'seq': seq, 'ts': ts, 'type': type, 'data': data};

  static int compare(AppEvent a, AppEvent b) {
    final c = a.ts.compareTo(b.ts);
    return c != 0 ? c : a.id.compareTo(b.id);
  }
}

class EventLog extends ChangeNotifier {
  EventLog(this.db, this.projector, {required this.deviceId, this.clock = const Clock()});

  final AppDatabase db;
  final Projector projector;
  final String deviceId;
  final Clock clock;
  static const _uuid = Uuid();

  int _nextSeq() {
    final cur = int.tryParse(db.meta('seq') ?? '') ?? -1;
    final next = cur + 1;
    db.setMeta('seq', '$next');
    return next;
  }

  /// Local commits only. Imported events also notify the UI, never the network queue.
  void Function()? onLocalCommit;

  /// 追加一条本机事件并立即更新投影。
  AppEvent append(String type, Map<String, dynamic> data) {
    final ev = db.tx(() {
      final e = AppEvent(
          id: _uuid.v4(), deviceId: deviceId, seq: _nextSeq(), ts: clock.nowMs(), type: type, data: data);
      db.exec('INSERT INTO events(id, device_id, seq, ts, type, data, pushed) VALUES(?,?,?,?,?,?,0)',
          [e.id, e.deviceId, e.seq, e.ts, e.type, jsonEncode(e.data)]);
      projector.apply([e]);
      return e;
    });
    onLocalCommit?.call();
    notifyListeners();
    return ev;
  }

  /// 一次追加多条本机事件（一个事务、只通知一次），导入单词本这类批量写入用。
  List<AppEvent> appendMany(List<(String, Map<String, dynamic>)> items) {
    if (items.isEmpty) return const [];
    final out = db.tx(() {
      final ts = clock.nowMs();
      final evs = [
        for (final (type, data) in items)
          AppEvent(id: _uuid.v4(), deviceId: deviceId, seq: _nextSeq(), ts: ts, type: type, data: data),
      ];
      for (final e in evs) {
        db.exec('INSERT INTO events(id, device_id, seq, ts, type, data, pushed) VALUES(?,?,?,?,?,?,0)',
            [e.id, e.deviceId, e.seq, e.ts, e.type, jsonEncode(e.data)]);
      }
      projector.apply(evs);
      return evs;
    });
    onLocalCommit?.call();
    notifyListeners();
    return out;
  }

  /// 写入从 Hub 拉回来的事件，返回新增条数。重复的事件自动忽略。
  int ingest(List<AppEvent> remote, {int? Function(AppEvent e)? hubSeqOf}) {
    if (remote.isEmpty) return 0;
    final fresh = <AppEvent>[];
    db.tx(() {
      for (final e in remote) {
        db.exec(
            'INSERT OR IGNORE INTO events(id, device_id, seq, ts, type, data, pushed, hub_seq) VALUES(?,?,?,?,?,?,1,?)',
            [e.id, e.deviceId, e.seq, e.ts, e.type, jsonEncode(e.data), hubSeqOf?.call(e)]);
        if (db.changes > 0) fresh.add(e);
      }
      fresh.sort(AppEvent.compare);
      projector.apply(fresh);
    });
    if (fresh.isNotEmpty) notifyListeners();
    return fresh.length;
  }

  List<AppEvent> unpushed([int limit = 500]) {
    final rows = db.select(
        'SELECT id, device_id, seq, ts, type, data FROM events WHERE pushed = 0 AND device_id = ? ORDER BY seq LIMIT ?',
        [deviceId, limit]);
    return [
      for (final r in rows)
        AppEvent(
            id: r['id'] as String,
            deviceId: r['device_id'] as String,
            seq: r['seq'] as int,
            ts: r['ts'] as int,
            type: r['type'] as String,
            data: asMap(jsonDecode(r['data'] as String))),
    ];
  }

  int get unpushedCount =>
      db.select('SELECT count(*) AS n FROM events WHERE pushed = 0 AND device_id = ?', [deviceId]).first['n'] as int;

  void markPushed(Iterable<String> ids) {
    db.tx(() {
      for (final id in ids) {
        db.exec('UPDATE events SET pushed = 1 WHERE id = ?', [id]);
      }
    });
  }

  /// 从全部事件重建投影（升级或排查问题时用）。
  void rebuild() {
    db.tx(projector.rebuild);
    notifyListeners();
  }
}
