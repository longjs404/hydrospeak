import 'dart:convert';

import 'db.dart';
import 'events.dart';
import 'util.dart';

/// 同步的通用文档和记录（见 [Ev.docPut]、[Ev.record]）。
class Docs {
  Docs(this.db, this.log);

  final AppDatabase db;
  final EventLog log;

  void put(String coll, String id, Map<String, dynamic> data) =>
      log.append(Ev.docPut, {'coll': coll, 'id': id, 'data': data});

  void delete(String coll, String id) => log.append(Ev.docPut, {'coll': coll, 'id': id, 'deleted': true});

  /// 一次写多份文档（一个事务）：[(coll, id, data)]。
  void putMany(List<(String, String, Map<String, dynamic>)> items) => log.appendMany([
        for (final (coll, id, data) in items) (Ev.docPut, {'coll': coll, 'id': id, 'data': data}),
      ]);

  /// 一次删多份文档：[(coll, id)]。
  void deleteMany(List<(String, String)> items) => log.appendMany([
        for (final (coll, id) in items) (Ev.docPut, {'coll': coll, 'id': id, 'deleted': true}),
      ]);

  Map<String, dynamic>? get(String coll, String id) {
    final r = db.select('SELECT data FROM docs WHERE coll = ? AND id = ? AND deleted = 0', [coll, id]);
    return r.isEmpty ? null : asMap(jsonDecode(r.first['data'] as String));
  }

  /// 某一类的全部文档，最近修改的在前：[(id, data, ts)]。
  List<(String, Map<String, dynamic>, int)> all(String coll) => [
        for (final r in db.select('SELECT id, data, ts FROM docs WHERE coll = ? AND deleted = 0 ORDER BY ts DESC', [coll]))
          (r['id'] as String, asMap(jsonDecode(r['data'] as String)), r['ts'] as int),
      ];

  Set<String> ids(String coll) =>
      {for (final r in db.select('SELECT id FROM docs WHERE coll = ? AND deleted = 0', [coll])) r['id'] as String};

  void record(String coll, Map<String, dynamic> data) => log.append(Ev.record, {...data, 'coll': coll});

  /// 某一类记录：最新的在前，可限定起始时间（毫秒）。每条带 _ts、_day。
  List<Map<String, dynamic>> records(String coll, {int sinceMs = 0, int limit = 5000}) => [
        for (final r in db.select(
            'SELECT ts, day, data FROM records WHERE coll = ? AND ts >= ? ORDER BY ts DESC LIMIT ?', [coll, sinceMs, limit]))
          {...asMap(jsonDecode(r['data'] as String)), '_ts': r['ts'], '_day': r['day']},
      ];

  // ---------- 已认识的词（Hub 标注生词时会跳过） ----------
  static const known = 'known';

  void setKnown(String word, bool value) => put(known, word.trim().toLowerCase(), {'known': value});

  bool isKnown(String word) => get(known, word.trim().toLowerCase())?['known'] == true;

  Set<String> knownWords() => {
        for (final (id, data, _) in all(known))
          if (data['known'] == true) id,
      };
}
