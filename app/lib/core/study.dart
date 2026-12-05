import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'db.dart';
import 'events.dart';
import 'util.dart';

/// 卡片类型：sentence 原文整句；phrase 搭配与“预制句”；term 术语；correction 纠错（错句 → 正确说法）。
class StudyCard {
  StudyCard({
    required this.id,
    required this.kind,
    required this.front,
    required this.back,
    required this.note,
    required this.source,
    required this.due,
    required this.state,
    required this.reps,
    required this.lapses,
  });

  final String id;
  final String kind;
  final String front;
  final String back;
  final String note;
  final Map<String, dynamic> source;
  final int due;
  final int state;
  final int reps;
  final int lapses;

  bool get isNew => reps == 0;

  static StudyCard fromRow(Map<String, Object?> r) => StudyCard(
        id: r['id'] as String,
        kind: r['kind'] as String,
        front: r['front'] as String,
        back: r['back'] as String,
        note: r['note'] as String,
        source: asMap(jsonDecode(r['source'] as String)),
        due: (r['due'] as int?) ?? (r['created_ts'] as int),
        state: (r['state'] as int?) ?? 1,
        reps: (r['reps'] as int?) ?? 0,
        lapses: (r['lapses'] as int?) ?? 0,
      );
}

class DayStat {
  DayStat(this.day, this.seconds, this.byKind);

  final String day;
  final int seconds;
  final Map<String, int> byKind;
}

/// 学习相关的查询和写入（写入都通过事件）。
class Study {
  Study(this.db, this.log, {this.clock = const Clock()});

  final AppDatabase db;
  final EventLog log;
  final Clock clock;
  static const _uuid = Uuid();

  static const _cardSelect =
      'SELECT c.*, s.due, s.state, s.reps, s.lapses FROM cards c LEFT JOIN card_state s ON s.card_id = c.id';

  /// 新建卡片；同一英文内容已经存在时不重复创建，返回已有卡片的 id。
  String addCard({
    required String kind,
    required String front,
    required String back,
    String note = '',
    Map<String, dynamic> source = const {},
    String tags = '',
  }) {
    final norm = back.trim();
    final dup = db.select('SELECT id FROM cards WHERE deleted = 0 AND lower(back) = lower(?) LIMIT 1', [norm]);
    if (dup.isNotEmpty) return dup.first['id'] as String;
    final id = _uuid.v4();
    log.append(Ev.cardAdd, {
      'card_id': id,
      'kind': kind,
      'front': front.trim(),
      'back': norm,
      'note': note,
      'source': source,
      'tags': tags,
    });
    return id;
  }

  /// 已经在复习里的英文内容（小写）：列表里标出“已加入”。
  Set<String> cardBacks() => {
        for (final r in db.select('SELECT lower(back) AS b FROM cards WHERE deleted = 0')) r['b'] as String,
      };

  void editCard(String id, Map<String, String> fields) => log.append(Ev.cardEdit, {'card_id': id, ...fields});

  void deleteCard(String id) => log.append(Ev.cardDelete, {'card_id': id});

  void review(String cardId, int rating, {String mode = 'see', double? score, int seconds = 0}) {
    log.append(Ev.cardReview, {'card_id': cardId, 'rating': rating, 'mode': mode, 'score': ?score, 'seconds': seconds});
  }

  /// 今天要复习的卡片：先到期的旧卡，再按每日上限补充新卡。
  List<StudyCard> dueCards({int newPerDay = 15, int limit = 200}) {
    final now = clock.nowMs();
    final startOfDay = DateTime(clock.now().year, clock.now().month, clock.now().day).millisecondsSinceEpoch;
    final old = db.select('$_cardSelect WHERE c.deleted = 0 AND s.reps > 0 AND s.due <= ? ORDER BY s.due LIMIT ?',
        [now, limit]);
    final introducedToday = db.select(
        'SELECT count(*) AS n FROM (SELECT card_id, min(ts) AS first FROM reviews GROUP BY card_id) WHERE first >= ?',
        [startOfDay]).first['n'] as int;
    final room = (newPerDay - introducedToday).clamp(0, newPerDay);
    final fresh = room == 0
        ? const <Map<String, Object?>>[]
        : db.select('$_cardSelect WHERE c.deleted = 0 AND coalesce(s.reps, 0) = 0 ORDER BY c.created_ts LIMIT ?', [room]);
    return [...old.map(StudyCard.fromRow), ...fresh.map(StudyCard.fromRow)];
  }

  StudyCard? card(String id) {
    final r = db.select('$_cardSelect WHERE c.id = ?', [id]);
    return r.isEmpty ? null : StudyCard.fromRow(r.first);
  }

  List<StudyCard> allCards({String? kind, List<String>? kinds, String query = '', int limit = 500, String order = 'new'}) {
    final where = <String>['c.deleted = 0'];
    final params = <Object?>[];
    if (kind != null) {
      where.add('c.kind = ?');
      params.add(kind);
    }
    if (kinds != null && kinds.isNotEmpty) {
      where.add('c.kind IN (${List.filled(kinds.length, '?').join(',')})');
      params.addAll(kinds);
    }
    if (query.trim().isNotEmpty) {
      where.add('(c.front LIKE ? OR c.back LIKE ?)');
      params.addAll(['%${query.trim()}%', '%${query.trim()}%']);
    }
    params.add(limit);
    return db
        .select(
            '$_cardSelect WHERE ${where.join(' AND ')} ORDER BY ${switch (order) {
              'due' => 'coalesce(s.due, 0)',
              'az' => 'lower(c.back)',
              'hard' => 'coalesce(s.lapses, 0) DESC, c.created_ts DESC',
              _ => 'c.created_ts DESC',
            }} LIMIT ?',
            params)
        .map(StudyCard.fromRow)
        .toList();
  }

  int get cardCount => db.select('SELECT count(*) AS n FROM cards WHERE deleted = 0').first['n'] as int;

  /// 记一段练习时长。kind: review / speak / read / listen / roleplay / shadow / drill / interview / retell
  void logPractice(String kind, int seconds, {int items = 0, String ref = ''}) {
    if (seconds <= 0 && items <= 0) return;
    log.append(Ev.practice, {
      'kind': kind,
      'seconds': seconds,
      'items': items,
      'ref': ref,
      'day': dayKey(clock.now()),
    });
  }

  DayStat day(String day) {
    final rows = db.select('SELECT kind, sum(seconds) AS s FROM practice WHERE day = ? GROUP BY kind', [day]);
    final by = {for (final r in rows) r['kind'] as String: (r['s'] as int?) ?? 0};
    return DayStat(day, by.values.fold(0, (a, b) => a + b), by);
  }

  DayStat get today => day(dayKey(clock.now()));

  /// 连续学习天数：当天练够 [minSeconds] 才算；今天还没练够时从昨天往前数。
  int streak({int minSeconds = 180}) {
    final rows = db.select('SELECT day, sum(seconds) AS s FROM practice GROUP BY day HAVING s >= ?', [minSeconds]);
    final days = {for (final r in rows) r['day'] as String};
    var d = DateTime(clock.now().year, clock.now().month, clock.now().day);
    if (!days.contains(dayKey(d))) d = d.subtract(const Duration(days: 1));
    var n = 0;
    while (days.contains(dayKey(d))) {
      n++;
      d = d.subtract(const Duration(days: 1));
    }
    return n;
  }

  /// 最近 [n] 天每天的练习秒数（含今天），用于热力图。
  List<DayStat> recentDays(int n) {
    final today = DateTime(clock.now().year, clock.now().month, clock.now().day);
    return [for (var i = n - 1; i >= 0; i--) day(dayKey(today.subtract(Duration(days: i))))];
  }

  bool doneToday(int targetMinutes) => today.seconds >= targetMinutes * 60;

  // ---------- 论文进度 ----------
  void saveReadingProgress(String paperKey, int hubId, String title, int paraIndex, int total) =>
      log.append(Ev.paperProgress,
          {'paper_key': paperKey, 'hub_id': hubId, 'title': title, 'para_index': paraIndex, 'total': total});

  Map<String, Map<String, Object?>> readingProgress() => {
        for (final r in db.select('SELECT * FROM papers')) r['paper_key'] as String: Map<String, Object?>.from(r),
      };

  // ---------- 术语 ----------
  void upsertTerm(Map<String, dynamic> t) => log.append(Ev.termUpsert, t);

  void starTerm(String term, bool starred) => log.append(Ev.termStar, {'term': term, 'starred': starred});

  List<Map<String, Object?>> terms({String query = '', bool starredOnly = false}) {
    final where = <String>[];
    final params = <Object?>[];
    if (query.trim().isNotEmpty) {
      where.add('(term LIKE ? OR zh LIKE ?)');
      params.addAll(['%${query.trim()}%', '%${query.trim()}%']);
    }
    if (starredOnly) where.add('starred = 1');
    final sql = 'SELECT * FROM terms${where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}'} ORDER BY starred DESC, term';
    return db.select(sql, params).map((r) => Map<String, Object?>.from(r)).toList();
  }

  Map<String, Object?>? term(String term) {
    final r = db.select('SELECT * FROM terms WHERE lower(term) = lower(?)', [term]);
    return r.isEmpty ? null : Map<String, Object?>.from(r.first);
  }

  // ---------- 角色扮演与错误档案 ----------
  void finishRoleplay(Map<String, dynamic> data) => log.append(Ev.roleplayFinish, data);

  void addMistake(String category, String wrong, String correct, {String note = ''}) => log.append(
      Ev.mistakeAdd, {'category': category, 'wrong': wrong, 'correct': correct, 'note': note});

  List<Map<String, Object?>> sessions({int limit = 50}) => db
      .select('SELECT * FROM sessions ORDER BY ts DESC LIMIT ?', [limit])
      .map((r) => Map<String, Object?>.from(r))
      .toList();

  List<Map<String, Object?>> mistakes({int limit = 200}) => db
      .select('SELECT * FROM mistakes ORDER BY ts DESC LIMIT ?', [limit])
      .map((r) => Map<String, Object?>.from(r))
      .toList();
}
