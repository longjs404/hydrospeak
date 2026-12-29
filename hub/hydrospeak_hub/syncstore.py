"""学习事件存储：每台设备只追加自己的事件，Hub 原样保存，再按全局序号分发给其它设备。

事件格式（与应用端一致）：
  {"id": "<uuid>", "device_id": "...", "seq": 本机序号, "ts": 毫秒时间戳, "type": "card.add", "data": {...}}
同一事件 id 重复上传会被忽略，所以客户端可以放心重试。
"""
from __future__ import annotations

import json
import sqlite3
import threading
import time
from pathlib import Path

MAX_EVENT_BYTES = 64 * 1024
MAX_PROFILE_BYTES = 512 * 1024
SCHEMA = """
CREATE TABLE IF NOT EXISTS events(
  hub_seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  device_id TEXT NOT NULL,
  seq INTEGER NOT NULL,
  ts INTEGER NOT NULL,
  type TEXT NOT NULL,
  data TEXT NOT NULL,
  received INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_events_device ON events(device_id, seq);
CREATE TABLE IF NOT EXISTS devices(
  device_id TEXT PRIMARY KEY, name TEXT, platform TEXT, last_seen INTEGER, last_seq INTEGER
);
CREATE TABLE IF NOT EXISTS blobs(k TEXT PRIMARY KEY, v TEXT NOT NULL, updated INTEGER NOT NULL);
"""


class SyncError(ValueError):
    pass


def _now_ms() -> int:
    return int(time.time() * 1000)


class SyncStore:
    def __init__(self, path: Path):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.lock = threading.Lock()
        with self._connect() as con:
            con.executescript(SCHEMA)

    def _connect(self) -> sqlite3.Connection:
        con = sqlite3.connect(self.path, timeout=10)
        con.execute("pragma journal_mode=wal")
        con.execute("pragma synchronous=normal")
        return con

    @staticmethod
    def _validate(ev: dict, device_id: str) -> tuple:
        if not isinstance(ev, dict):
            raise SyncError("事件必须是对象")
        eid, etype = ev.get("id"), ev.get("type")
        if not isinstance(eid, str) or not 8 <= len(eid) <= 64:
            raise SyncError("事件 id 不合法")
        if not isinstance(etype, str) or not 1 <= len(etype) <= 64:
            raise SyncError(f"事件 {eid} 的类型不合法")
        if ev.get("device_id", device_id) != device_id:
            raise SyncError(f"事件 {eid} 不属于设备 {device_id}")
        seq, ts = ev.get("seq"), ev.get("ts")
        if not isinstance(seq, int) or seq < 0 or not isinstance(ts, int) or ts <= 0:
            raise SyncError(f"事件 {eid} 的序号或时间戳不合法")
        data = ev.get("data", {})
        if not isinstance(data, dict):
            raise SyncError(f"事件 {eid} 的 data 必须是对象")
        raw = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        if len(raw.encode("utf-8")) > MAX_EVENT_BYTES:
            raise SyncError(f"事件 {eid} 太大")
        return eid, device_id, seq, ts, etype, raw

    def push(self, device_id: str, events: list, name: str = "", platform: str = "") -> dict:
        if not isinstance(device_id, str) or not 4 <= len(device_id) <= 64:
            raise SyncError("device_id 不合法")
        if not isinstance(events, list) or len(events) > 5000:
            raise SyncError("一次最多上传 5000 条事件")
        rows = [self._validate(ev, device_id) for ev in events]
        now = _now_ms()
        with self.lock, self._connect() as con:
            before = con.total_changes
            con.executemany("insert or ignore into events(id, device_id, seq, ts, type, data, received) "
                            "values(?,?,?,?,?,?,?)", [r + (now,) for r in rows])
            stored = con.total_changes - before
            last_seq = max((r[2] for r in rows), default=None)
            con.execute(
                "insert into devices(device_id, name, platform, last_seen, last_seq) values(?,?,?,?,?) "
                "on conflict(device_id) do update set name=coalesce(nullif(excluded.name,''), devices.name), "
                "platform=coalesce(nullif(excluded.platform,''), devices.platform), last_seen=excluded.last_seen, "
                "last_seq=max(coalesce(devices.last_seq, -1), coalesce(excluded.last_seq, -1))",
                (device_id, name or "", platform or "", now, last_seq))
            top = con.execute("select coalesce(max(hub_seq), 0) from events").fetchone()[0]
        return {"stored": stored, "duplicates": len(rows) - stored, "hub_seq": top}

    def pull(self, after: int = 0, limit: int = 1000, exclude: str = "") -> dict:
        limit = max(1, min(int(limit), 5000))
        with self._connect() as con:
            rows = con.execute("select hub_seq, id, device_id, seq, ts, type, data from events where hub_seq > ? "
                               "order by hub_seq limit ?", (int(after), limit + 1)).fetchall()
        more = len(rows) > limit
        rows = rows[:limit]
        cursor = rows[-1][0] if rows else int(after)
        events = [{"hub_seq": r[0], "id": r[1], "device_id": r[2], "seq": r[3], "ts": r[4], "type": r[5],
                   "data": json.loads(r[6])} for r in rows if r[2] != exclude]
        return {"events": events, "cursor": cursor, "more": more}

    def touch(self, device_id: str, name: str = "", platform: str = "") -> None:
        with self.lock, self._connect() as con:
            con.execute(
                "insert into devices(device_id, name, platform, last_seen) values(?,?,?,?) "
                "on conflict(device_id) do update set name=coalesce(nullif(excluded.name,''), devices.name), "
                "platform=coalesce(nullif(excluded.platform,''), devices.platform), last_seen=excluded.last_seen",
                (device_id, name or "", platform or "", _now_ms()))

    def events_of(self, types: tuple) -> list:
        """某几类事件（按时间先后），供 Hub 自己用，例如“已认识”的词、个人术语库。"""
        q = f"SELECT type, data, ts, id FROM events WHERE type IN ({','.join('?' * len(types))}) ORDER BY ts, id"
        with self._connect() as c:
            rows = c.execute(q, list(types)).fetchall()
        out = []
        for t, d, ts, _ in rows:
            try:
                out.append((t, json.loads(d), ts))
            except ValueError:
                pass
        return out

    def docs(self, coll: str) -> dict:
        """某个文档集合的最新状态（按时间戳、事件 id 后写者胜，和应用端一致）：
        {文档 id: (版本, 数据或 None)}；None 表示已删除。版本是“时间戳:事件 id”。"""
        needle = f'%"coll":"{coll}"%'
        with self._connect() as c:
            rows = c.execute("SELECT data, ts, id FROM events WHERE type = 'doc.put' AND data LIKE ? ORDER BY ts, id",
                             (needle,)).fetchall()
        out: dict = {}
        for d, ts, eid in rows:
            try:
                data = json.loads(d)
            except ValueError:
                continue
            if data.get("coll") != coll or not isinstance(data.get("id"), str):
                continue
            body = None if data.get("deleted") else data.get("data")
            out[data["id"]] = (f"{ts}:{eid}", body if isinstance(body, dict) or body is None else None)
        return out

    def devices(self) -> list:
        with self._connect() as con:
            rows = con.execute("select d.device_id, d.name, d.platform, d.last_seen, "
                               "(select count(*) from events e where e.device_id = d.device_id) "
                               "from devices d order by d.last_seen desc").fetchall()
        return [{"device_id": r[0], "name": r[1], "platform": r[2], "last_seen": r[3], "events": r[4]} for r in rows]

    def stats(self) -> dict:
        with self._connect() as con:
            n, top = con.execute("select count(*), coalesce(max(hub_seq), 0) from events").fetchone()
        return {"events": n, "hub_seq": top}

    def get_blob(self, key: str) -> dict | None:
        with self._connect() as con:
            row = con.execute("select v, updated from blobs where k = ?", (key,)).fetchone()
        return {"data": row[0], "updated": row[1]} if row else None

    def put_blob(self, key: str, value: str) -> dict:
        if not isinstance(value, str) or len(value.encode("utf-8")) > MAX_PROFILE_BYTES:
            raise SyncError("内容为空或太大")
        now = _now_ms()
        with self.lock, self._connect() as con:
            old = con.execute("select updated from blobs where k = ?", (key,)).fetchone()
            if old:
                now = max(now, old[0] + 1)
            con.execute("insert into blobs(k, v, updated) values(?,?,?) on conflict(k) do update set "
                        "v=excluded.v, updated=excluded.updated", (key, value, now))
        return {"updated": now}
