import 'package:sqlite3/sqlite3.dart';

/// 本地数据库。events 是唯一的“真相”；其余表都是由事件推导出来的投影，可随时重建。
class AppDatabase {
  AppDatabase._(this.raw, {required this.inMemory}) {
    _migrate();
  }

  factory AppDatabase.open(String path) => AppDatabase._(sqlite3.open(path), inMemory: false);

  factory AppDatabase.memory() => AppDatabase._(sqlite3.openInMemory(), inMemory: true);

  final Database raw;
  final bool inMemory;

  static const schemaVersion = 1;

  static const _schema = '''
CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS events(
  id TEXT PRIMARY KEY, device_id TEXT NOT NULL, seq INTEGER NOT NULL, ts INTEGER NOT NULL,
  type TEXT NOT NULL, data TEXT NOT NULL, pushed INTEGER NOT NULL DEFAULT 0, hub_seq INTEGER
);
CREATE INDEX IF NOT EXISTS ix_events_unpushed ON events(pushed, device_id, seq);
CREATE INDEX IF NOT EXISTS ix_events_ts ON events(ts, id);
CREATE TABLE IF NOT EXISTS cards(
  id TEXT PRIMARY KEY, kind TEXT NOT NULL, front TEXT NOT NULL, back TEXT NOT NULL, note TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT '{}', tags TEXT NOT NULL DEFAULT '', created_ts INTEGER NOT NULL,
  updated_ts INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS reviews(
  event_id TEXT PRIMARY KEY, card_id TEXT NOT NULL, ts INTEGER NOT NULL, rating INTEGER NOT NULL,
  mode TEXT NOT NULL DEFAULT '', score REAL
);
CREATE INDEX IF NOT EXISTS ix_reviews_card ON reviews(card_id, ts);
CREATE TABLE IF NOT EXISTS card_state(
  card_id TEXT PRIMARY KEY, due INTEGER NOT NULL, state INTEGER NOT NULL, step INTEGER, stability REAL,
  difficulty REAL, last_review INTEGER, reps INTEGER NOT NULL DEFAULT 0, lapses INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_card_state_due ON card_state(due);
CREATE TABLE IF NOT EXISTS practice(
  event_id TEXT PRIMARY KEY, ts INTEGER NOT NULL, day TEXT NOT NULL, kind TEXT NOT NULL,
  seconds INTEGER NOT NULL, items INTEGER NOT NULL DEFAULT 0, ref TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS ix_practice_day ON practice(day);
CREATE TABLE IF NOT EXISTS terms(
  term TEXT PRIMARY KEY, zh TEXT NOT NULL DEFAULT '', ipa TEXT NOT NULL DEFAULT '', stress TEXT NOT NULL DEFAULT '',
  note TEXT NOT NULL DEFAULT '', examples TEXT NOT NULL DEFAULT '[]', source TEXT NOT NULL DEFAULT '',
  starred INTEGER NOT NULL DEFAULT 0, updated_ts INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS papers(
  paper_key TEXT PRIMARY KEY, hub_id INTEGER, title TEXT NOT NULL DEFAULT '', para_index INTEGER NOT NULL DEFAULT 0,
  total INTEGER NOT NULL DEFAULT 0, last_ts INTEGER NOT NULL, retell_score REAL
);
CREATE TABLE IF NOT EXISTS sessions(
  event_id TEXT PRIMARY KEY, ts INTEGER NOT NULL, scenario TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
  turns INTEGER NOT NULL DEFAULT 0, summary TEXT NOT NULL DEFAULT '', data TEXT NOT NULL DEFAULT '{}'
);
CREATE TABLE IF NOT EXISTS mistakes(
  event_id TEXT PRIMARY KEY, ts INTEGER NOT NULL, category TEXT NOT NULL DEFAULT '', wrong TEXT NOT NULL DEFAULT '',
  correct TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS settings_synced(k TEXT PRIMARY KEY, v TEXT NOT NULL, ts INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS cache(k TEXT PRIMARY KEY, v TEXT NOT NULL, ts INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS docs(
  coll TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, ts INTEGER NOT NULL, eid TEXT NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(coll, id)
);
CREATE TABLE IF NOT EXISTS records(
  event_id TEXT PRIMARY KEY, coll TEXT NOT NULL, ts INTEGER NOT NULL, day TEXT NOT NULL, data TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_records ON records(coll, ts);
''';

  void _migrate() {
    if (!inMemory) {
      raw.execute('PRAGMA journal_mode=WAL');
    }
    raw.execute('PRAGMA foreign_keys=OFF');
    raw.execute(_schema);
    raw.userVersion = schemaVersion;
  }

  ResultSet select(String sql, [List<Object?> params = const []]) => raw.select(sql, params);

  void exec(String sql, [List<Object?> params = const []]) => raw.execute(sql, params);

  int get changes => raw.updatedRows;

  T tx<T>(T Function() body) {
    raw.execute('BEGIN');
    try {
      final r = body();
      raw.execute('COMMIT');
      return r;
    } catch (_) {
      raw.execute('ROLLBACK');
      rethrow;
    }
  }

  String? meta(String k) {
    final r = raw.select('SELECT v FROM meta WHERE k = ?', [k]);
    return r.isEmpty ? null : r.first['v'] as String;
  }

  void setMeta(String k, String v) =>
      raw.execute('INSERT INTO meta(k, v) VALUES(?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v', [k, v]);

  String? cacheGet(String k) {
    final r = raw.select('SELECT v FROM cache WHERE k = ?', [k]);
    return r.isEmpty ? null : r.first['v'] as String;
  }

  void cachePut(String k, String v, int ts) => raw.execute(
      'INSERT INTO cache(k, v, ts) VALUES(?, ?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v, ts = excluded.ts',
      [k, v, ts]);

  void close() => raw.close();
}
