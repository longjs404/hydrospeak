import 'dart:convert';

import 'package:fsrs/fsrs.dart' as fsrs;

import 'db.dart';
import 'events.dart';
import 'util.dart';

/// 把事件投影成可查询的表。必须在事务里调用 apply。
class Projector {
  Projector(this.db, {fsrs.Scheduler? scheduler}) : scheduler = scheduler ?? defaultScheduler();

  final AppDatabase db;
  final fsrs.Scheduler scheduler;

  /// 关闭随机扰动：三台设备按同样的复习记录重放，必须得到完全相同的结果。
  static fsrs.Scheduler defaultScheduler() => fsrs.Scheduler(
        desiredRetention: 0.9,
        learningSteps: const [Duration(minutes: 1), Duration(minutes: 10)],
        relearningSteps: const [Duration(minutes: 10)],
        maximumInterval: 3650,
        enableFuzzing: false,
      );

  void apply(List<AppEvent> events) {
    final dirty = <String>{};
    for (final e in events) {
      _apply(e, dirty);
    }
    for (final id in dirty) {
      recomputeCard(id);
    }
  }

  void rebuild() {
    for (final t in ['cards', 'reviews', 'card_state', 'practice', 'terms', 'papers', 'sessions', 'mistakes', 'settings_synced',
      'docs', 'records']) {
      db.exec('DELETE FROM $t');
    }
    final rows = db.select('SELECT id, device_id, seq, ts, type, data FROM events ORDER BY ts, id');
    apply([
      for (final r in rows)
        AppEvent(
            id: r['id'] as String,
            deviceId: r['device_id'] as String,
            seq: r['seq'] as int,
            ts: r['ts'] as int,
            type: r['type'] as String,
            data: asMap(jsonDecode(r['data'] as String))),
    ]);
  }

  void _apply(AppEvent e, Set<String> dirty) {
    final d = e.data;
    switch (e.type) {
      case Ev.cardAdd:
        final id = asStr(d['card_id']);
        if (id.isEmpty) return;
        db.exec(
            'INSERT OR IGNORE INTO cards(id, kind, front, back, note, source, tags, created_ts, updated_ts) '
            'VALUES(?,?,?,?,?,?,?,?,?)',
            [
              id,
              asStr(d['kind'], 'sentence'),
              asStr(d['front']),
              asStr(d['back']),
              asStr(d['note']),
              jsonEncode(asMap(d['source'])),
              asStr(d['tags']),
              e.ts,
              e.ts,
            ]);
        dirty.add(id);
      case Ev.cardEdit:
        final id = asStr(d['card_id']);
        final row = db.select('SELECT updated_ts FROM cards WHERE id = ?', [id]);
        if (row.isEmpty || (row.first['updated_ts'] as int) > e.ts) return;
        for (final f in ['front', 'back', 'note', 'tags']) {
          if (d.containsKey(f)) db.exec('UPDATE cards SET $f = ? WHERE id = ?', [asStr(d[f]), id]);
        }
        db.exec('UPDATE cards SET updated_ts = ? WHERE id = ?', [e.ts, id]);
      case Ev.cardDelete:
        db.exec('UPDATE cards SET deleted = 1 WHERE id = ?', [asStr(d['card_id'])]);
      case Ev.cardReview:
        final id = asStr(d['card_id']);
        final rating = asInt(d['rating']).clamp(1, 4);
        db.exec('INSERT OR IGNORE INTO reviews(event_id, card_id, ts, rating, mode, score) VALUES(?,?,?,?,?,?)',
            [e.id, id, e.ts, rating, asStr(d['mode']), asDouble(d['score'])]);
        dirty.add(id);
      case Ev.practice:
        db.exec('INSERT OR IGNORE INTO practice(event_id, ts, day, kind, seconds, items, ref) VALUES(?,?,?,?,?,?,?)', [
          e.id,
          e.ts,
          asStr(d['day'], dayKey(DateTime.fromMillisecondsSinceEpoch(e.ts))),
          asStr(d['kind'], 'other'),
          asInt(d['seconds']),
          asInt(d['items']),
          asStr(d['ref']),
        ]);
      case Ev.paperProgress:
        final key = asStr(d['paper_key']);
        if (key.isEmpty) return;
        db.exec(
            'INSERT INTO papers(paper_key, hub_id, title, para_index, total, last_ts) VALUES(?,?,?,?,?,?) '
            'ON CONFLICT(paper_key) DO UPDATE SET hub_id = excluded.hub_id, title = excluded.title, '
            'para_index = excluded.para_index, total = excluded.total, last_ts = excluded.last_ts '
            'WHERE excluded.last_ts >= papers.last_ts',
            [key, d['hub_id'], asStr(d['title']), asInt(d['para_index']), asInt(d['total']), e.ts]);
      case Ev.paperRetell:
        final key = asStr(d['paper_key']);
        db.exec(
            'INSERT INTO papers(paper_key, hub_id, title, last_ts, retell_score) VALUES(?,?,?,?,?) '
            'ON CONFLICT(paper_key) DO UPDATE SET retell_score = excluded.retell_score, '
            'last_ts = max(papers.last_ts, excluded.last_ts)',
            [key, d['hub_id'], asStr(d['title']), e.ts, asDouble(d['score'])]);
      case Ev.termUpsert:
        final term = asStr(d['term']).trim();
        if (term.isEmpty) return;
        final row = db.select('SELECT updated_ts FROM terms WHERE term = ?', [term]);
        if (row.isEmpty) {
          db.exec(
              'INSERT INTO terms(term, zh, ipa, stress, note, examples, source, updated_ts) VALUES(?,?,?,?,?,?,?,?)', [
            term,
            asStr(d['zh']),
            asStr(d['ipa']),
            asStr(d['stress']),
            asStr(d['note']),
            jsonEncode(asList(d['examples'])),
            asStr(d['source']),
            e.ts,
          ]);
        } else if ((row.first['updated_ts'] as int) <= e.ts) {
          for (final f in ['zh', 'ipa', 'stress', 'note', 'source']) {
            if (d.containsKey(f)) db.exec('UPDATE terms SET $f = ? WHERE term = ?', [asStr(d[f]), term]);
          }
          if (d.containsKey('examples')) {
            db.exec('UPDATE terms SET examples = ? WHERE term = ?', [jsonEncode(asList(d['examples'])), term]);
          }
          db.exec('UPDATE terms SET updated_ts = ? WHERE term = ?', [e.ts, term]);
        }
      case Ev.termStar:
        db.exec('UPDATE terms SET starred = ? WHERE term = ?', [d['starred'] == true ? 1 : 0, asStr(d['term'])]);
      case Ev.roleplayFinish:
        db.exec('INSERT OR IGNORE INTO sessions(event_id, ts, scenario, title, turns, summary, data) VALUES(?,?,?,?,?,?,?)',
            [e.id, e.ts, asStr(d['scenario']), asStr(d['title']), asInt(d['turns']), asStr(d['summary']), jsonEncode(d)]);
      case Ev.mistakeAdd:
        db.exec('INSERT OR IGNORE INTO mistakes(event_id, ts, category, wrong, correct, note) VALUES(?,?,?,?,?,?)',
            [e.id, e.ts, asStr(d['category']), asStr(d['wrong']), asStr(d['correct']), asStr(d['note'])]);
      case Ev.settingSet:
        db.exec(
            'INSERT INTO settings_synced(k, v, ts) VALUES(?,?,?) ON CONFLICT(k) DO UPDATE SET v = excluded.v, '
            'ts = excluded.ts WHERE excluded.ts >= settings_synced.ts',
            [asStr(d['key']), jsonEncode(d['value']), e.ts]);
      case Ev.docPut:
        final coll = asStr(d['coll']), id = asStr(d['id']);
        if (coll.isEmpty || id.isEmpty) return;
        final deleted = d['deleted'] == true;
        db.exec(
            'INSERT INTO docs(coll, id, data, ts, eid, deleted) VALUES(?,?,?,?,?,?) ON CONFLICT(coll, id) DO UPDATE SET '
            'data = excluded.data, ts = excluded.ts, eid = excluded.eid, deleted = excluded.deleted '
            'WHERE excluded.ts > docs.ts OR (excluded.ts = docs.ts AND excluded.eid > docs.eid)',
            [coll, id, deleted ? '{}' : jsonEncode(d['data'] ?? const {}), e.ts, e.id, deleted ? 1 : 0]);
      case Ev.record:
        final coll = asStr(d['coll']);
        if (coll.isEmpty) return;
        db.exec('INSERT OR IGNORE INTO records(event_id, coll, ts, day, data) VALUES(?,?,?,?,?)',
            [e.id, coll, e.ts, dayKey(DateTime.fromMillisecondsSinceEpoch(e.ts)), jsonEncode(d)]);
      default:
        break; // 新版本才认识的事件：保留在 events 表里，旧版本忽略
    }
  }

  /// 按这张卡的全部复习记录（按时间顺序）重放 FSRS，得到当前状态。
  void recomputeCard(String cardId) {
    final card = db.select('SELECT created_ts FROM cards WHERE id = ?', [cardId]);
    if (card.isEmpty) return;
    final created = card.first['created_ts'] as int;
    var c = fsrs.Card(cardId: 1, due: DateTime.fromMillisecondsSinceEpoch(created, isUtc: true));
    var reps = 0;
    var lapses = 0;
    final reviews = db.select('SELECT ts, rating FROM reviews WHERE card_id = ? ORDER BY ts, event_id', [cardId]);
    for (final r in reviews) {
      final wasReview = c.state == fsrs.State.review;
      final rating = r['rating'] as int;
      c = scheduler
          .reviewCard(c, fsrs.Rating.fromValue(rating),
              reviewDateTime: DateTime.fromMillisecondsSinceEpoch(r['ts'] as int, isUtc: true))
          .card;
      reps++;
      if (wasReview && rating == 1) lapses++;
    }
    db.exec(
        'INSERT INTO card_state(card_id, due, state, step, stability, difficulty, last_review, reps, lapses) '
        'VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(card_id) DO UPDATE SET due = excluded.due, state = excluded.state, '
        'step = excluded.step, stability = excluded.stability, difficulty = excluded.difficulty, '
        'last_review = excluded.last_review, reps = excluded.reps, lapses = excluded.lapses',
        [
          cardId,
          c.due.millisecondsSinceEpoch,
          c.state.value,
          c.step,
          c.stability,
          c.difficulty,
          c.lastReview?.millisecondsSinceEpoch,
          reps,
          lapses,
        ]);
  }
}
