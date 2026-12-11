"""和 LitDesk 联动（协议见仓库 docs/LINKAGE.md）：Hub 读联动目录 inbox/hydrospeak 里 LitDesk 发来的生词表（kind=vocab），
写成同步事件，电脑版 HydroSpeak 没开时手机也能收到。别的条目（sentence 等）留给电脑版处理。

生词表 → 单词本文档的映射和应用端 app/lib/core/wordbooks.dart 的 vocabDocs 完全一致：单词本和词的 id 只由
from、list_id、key 决定，电脑版和 Hub 谁先看到谁导入，结果相同。两边共用测试数据 app/test/fixtures/linkhub_vocab。

另外在电脑版没开时替它写 hydrospeak/words.json（认识的词、在学的词），LitDesk 挑生词时跳过认识的；
联动目录里还没有 apps/hydrospeak.json 时登记一份（只接收 vocab），电脑版启动后会改写成完整的。
"""
from __future__ import annotations

import hashlib
import json
import logging
import os
import re
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

from . import __version__
from .syncstore import SyncStore

log = logging.getLogger(__name__)

APP = "hydrospeak"
WORDBOOK = "wordbook"
WORDBOOK_WORD = "wordbook_word"
DEVICE_ID = "hub-linkhub"
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)


def default_dir() -> Path:
    home = os.environ.get("USERPROFILE") or os.environ.get("HOME") or str(Path.home())
    return Path(home) / "Documents" / "LinkHub"


# ---------- 与 Dart 一致的取值规则（util.dart 的 asStr、asInt、asMap、asList） ----------

def as_str(v, fallback: str = "") -> str:
    if v is None:
        return fallback
    if isinstance(v, bool):
        return "true" if v else "false"
    return v if isinstance(v, str) else str(v)


def as_int(v, fallback: int = 0) -> int:
    if isinstance(v, bool):
        return fallback
    if isinstance(v, int):
        return v
    if isinstance(v, float):
        return int(v)
    s = as_str(v).strip()
    if re.fullmatch(r"[+-]?[0-9]+", s):          # 和 Dart 的 int.tryParse 一样：不认下划线和全角数字
        return int(s)
    m = re.fullmatch(r"([+-]?)0[xX]([0-9a-fA-F]+)", s)
    if m:
        return int(m.group(2), 16) * (-1 if m.group(1) == "-" else 1)
    return fallback


def as_map(v) -> dict:
    return {str(k): x for k, x in v.items()} if isinstance(v, dict) else {}


def as_list(v) -> list:
    return v if isinstance(v, list) else []


def _is_num(v) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def word_key(w: str) -> str:
    """比较用的词形：小写、空白合并成一个空格、连字符两边不留空。"""
    s = re.sub(r"\s+", " ", w.strip().lower())
    return re.sub(r"\s*-\s*", "-", s)


def short_hash(s: str) -> str:
    return hashlib.sha1(s.encode("utf-8")).hexdigest()[:16]


def clean_doi(doi: str) -> str:
    return re.sub(r"^(https?://(dx\.)?doi\.org/|doi:\s*)", "", doi.strip().lower()).strip()


def paper_key(r: dict) -> str:
    """文献去重用的键：DOI，没有就用 EndNote 记录号，再没有就用规整后的标题。"""
    doi = clean_doi(as_str(r.get("doi")))
    if doi:
        return f"doi:{doi}"
    enl = as_int(r.get("enl_id"))
    if enl > 0:
        return f"enl:{enl}"
    return "title:" + re.sub(r"[^a-z0-9一-鿿]+", "", as_str(r.get("title")).lower())


def iso_millis(s: str) -> int:
    """带时区的 ISO 时间 → 毫秒（不带时区的按本机时间）；解析不了时为 0。"""
    try:
        dt = datetime.fromisoformat(s.strip())
    except ValueError:
        return 0
    if dt.tzinfo is None:
        dt = dt.astimezone()
    return (dt - EPOCH) // timedelta(milliseconds=1)


def vocab_docs(item: dict, existing) -> list:
    """生词表条目 → 要写的同步文档 [(coll, id, data)]；existing(coll, id) 取已有文档（没有或已删除时为 None）。"""
    extra = as_map(item.get("extra"))
    frm = as_str(item.get("from")).strip() or "linkhub"
    list_name = as_str(extra.get("list")).strip()
    title = as_str(item.get("title")).strip()
    list_id = as_str(extra.get("list_id")).strip()
    if not list_id:
        name = list_name or title
        list_id = f"list-{short_hash(name)[:12]}" if name else f"item-{as_str(item.get('id'))}"
    book_id = f"{frm}:{list_id}"
    created = as_str(item.get("created"))
    refs = [as_map(r) for r in as_list(item.get("refs"))]

    def ref_at(i) -> dict:
        return refs[int(i)] if _is_num(i) and 0 <= i < len(refs) else {}

    old_book = existing(WORDBOOK, book_id)
    merged_refs: list = []
    seen_refs: set = set()
    for r in [as_map(x) for x in as_list((old_book or {}).get("refs"))] + refs:
        if r and len(merged_refs) < 100:
            k = paper_key(r)
            if k not in seen_refs:
                seen_refs.add(k)
                merged_refs.append(r)
    ob = old_book or {}
    book = {
        "title": list_name or title or as_str(ob.get("title") if old_book is not None else None, list_id),
        "source": frm,
        "list_id": list_id,
        "level": as_int(extra.get("level")) if as_int(extra.get("level")) > 0 else as_int(ob.get("level")),
        "link": as_str(item.get("link")) or as_str(ob.get("link")),
        "desc": as_str(item.get("text")).strip() or as_str(ob.get("desc")),
        "refs": merged_refs,
        "created": as_str(ob.get("created")) or created,
        "updated": created,
    }
    out = [(WORDBOOK, book_id, book)]
    base = iso_millis(created) * 1000
    items = [as_map(x) for x in as_list(extra.get("items"))]
    done: set = set()
    for i, it in enumerate(items[:1000]):
        key = word_key(as_str(it.get("key")) or as_str(it.get("text")))
        if not key or "|" in key or key in done:
            continue
        done.add(key)
        wid = f"{book_id}|{key}"
        ex = as_str(it.get("example")).strip()
        examples = [
            {"text": as_str(e.get("text")).strip(), "page": as_int(e.get("page")), "paper": ref_at(e.get("ref"))}
            for e in (as_map(x) for x in as_list(it.get("examples")))
            if as_str(e.get("text")).strip() and as_str(e.get("text")).strip() != ex
        ]
        forms = list(dict.fromkeys(f for f in (as_str(x).strip() for x in as_list(it.get("forms"))) if f))[:8]
        word = {
            "w": (as_str(it.get("text")) if as_str(it.get("text")).strip() else as_str(it.get("key"))).strip(),
            "key": key,
            "kind": as_str(it.get("kind")) or "word",
            "zh": as_str(it.get("zh")).strip(),
            "ipa": as_str(it.get("ipa")).strip(),
            "ex": ex,
            "page": as_int(it.get("page")),
            "paper": ref_at(it.get("ref")),
            "forms": forms,
            "count": as_int(it.get("count")),
            "rank": as_int(it.get("rank")),
            "note": as_str(it.get("note")).strip(),
            "examples": examples,
            "o": base + i,
        }
        old = existing(WORDBOOK_WORD, wid)
        more = list(examples)
        if old is not None:
            for f in ("w", "kind", "zh", "ipa", "note"):
                if not as_str(word[f]):
                    word[f] = as_str(old.get(f))
            old_ex = as_str(old.get("ex"))
            if not ex:
                word["ex"] = old_ex
                word["page"] = as_int(old.get("page"))
                word["paper"] = as_map(old.get("paper"))
            elif old_ex and old_ex != ex:
                more.append({"text": old_ex, "page": as_int(old.get("page")), "paper": as_map(old.get("paper"))})
            for e in (as_map(x) for x in as_list(old.get("examples"))):
                more.append({"text": as_str(e.get("text")), "page": as_int(e.get("page")), "paper": as_map(e.get("paper"))})
            word["forms"] = list(dict.fromkeys([as_str(x) for x in as_list(old.get("forms"))] + word["forms"]))[:8]
            if as_int(word["count"]) == 0:
                word["count"] = as_int(old.get("count"))
            if as_int(word["rank"]) == 0:
                word["rank"] = as_int(old.get("rank"))
            if _is_num(old.get("o")):
                word["o"] = as_int(old.get("o"))
        seen_ex = {as_str(word["ex"])}
        kept = []
        for e in more:
            t = as_str(e.get("text"))
            if t and t not in seen_ex:
                seen_ex.add(t)
                kept.append(e)
        word["examples"] = kept[:5]
        out.append((WORDBOOK_WORD, wid, word))
    return out


def _iso_local(t: float | None = None) -> str:
    return datetime.fromtimestamp(t if t is not None else time.time()).astimezone().isoformat(timespec="seconds")


class LinkHubImporter:
    """每 60 秒看一眼联动目录：导入 inbox/hydrospeak 里的 vocab，需要时写 words.json、登记 apps/hydrospeak.json。"""

    def __init__(self, store: SyncStore, cfg: dict | None = None):
        cfg = cfg or {}
        self.store = store
        self.enabled = bool(cfg.get("enabled", True))
        d = str(cfg.get("dir") or "").strip()
        self.dir = Path(d) if d else default_dir()
        self.lock = threading.Lock()
        self._timer: threading.Timer | None = None
        self._last_words = ""
        self.imported = 0
        self.last_error = ""
        self.last_run = 0

    # ---------- 写同步事件 ----------
    def _next_seq(self) -> int:
        with self.store._connect() as con:
            row = con.execute("select coalesce(max(seq), -1) from events where device_id = ?", (DEVICE_ID,)).fetchone()
        return int(row[0]) + 1

    def put_docs(self, docs: list) -> int:
        """把 [(coll, id, data)] 写成 doc.put 事件（和已有内容一样的不写），返回写了几条。"""
        if not docs:
            return 0
        current: dict = {}
        for coll in {c for c, _, _ in docs}:
            current[coll] = self.store.docs(coll)
        changed = [(c, i, d) for c, i, d in docs if (current[c].get(i) or (None, None))[1] != d]
        if not changed:
            return 0
        seq = self._next_seq()
        now = int(time.time() * 1000)
        events = [{"id": str(uuid.uuid4()), "device_id": DEVICE_ID, "seq": seq + k, "ts": now, "type": "doc.put",
                   "data": {"coll": c, "id": i, "data": d}} for k, (c, i, d) in enumerate(changed)]
        self.store.push(DEVICE_ID, events, "Hub 联动", "hub")
        return len(events)

    def import_vocab(self, item: dict) -> str:
        docs_cache: dict = {}

        def existing(coll: str, did: str):
            if coll not in docs_cache:
                docs_cache[coll] = self.store.docs(coll)
            v = docs_cache[coll].get(did)
            return v[1] if v else None

        out = vocab_docs(item, existing)
        self.put_docs(out)
        return out[0][1]

    # ---------- 收件箱 ----------
    def _move(self, f: Path, error: str | None) -> None:
        dest = f.parent / ("failed" if error else "done")
        try:
            dest.mkdir(parents=True, exist_ok=True)
            target = dest / f.name
            if target.exists():
                target.unlink()
            f.replace(target)
            if error:
                target.with_suffix(".error.txt").write_text(error, encoding="utf-8")
        except OSError:
            try:
                f.unlink()
            except OSError:
                pass

    def import_inbox(self) -> int:
        """导入 vocab 条目，返回导入了几条；别的 kind 不动（留给电脑版）。"""
        inbox = self.dir / "inbox" / APP
        if not inbox.is_dir():
            return 0
        n = 0
        for f in sorted(p for p in inbox.iterdir() if p.is_file() and p.suffix == ".json"):
            try:
                raw = f.read_text(encoding="utf-8-sig")
            except OSError:
                continue                               # 电脑版可能正在移走
            try:
                m = json.loads(raw)
            except ValueError:
                continue                               # 坏文件由电脑版移到 failed
            if not isinstance(m, dict) or m.get("format") != "linkhub-item" or m.get("version") != 1 or m.get("kind") != "vocab":
                continue
            if not f.exists():
                continue
            error = None
            if not as_list(as_map(m.get("extra")).get("items")):
                error = "生词表是空的"
            else:
                try:
                    self.import_vocab(m)
                    n += 1
                except Exception as e:  # noqa: BLE001 — 一条出错不影响别的
                    error = f"{e}"
            self._move(f, error)
        self.imported += n
        return n

    # ---------- words.json ----------
    def word_status(self) -> dict:
        known = sorted(k for k, (_, d) in self.store.docs("known").items() if isinstance(d, dict) and d.get("known"))
        cards: dict = {}
        for t, d, _ in self.store.events_of(("card.add", "card.edit", "card.delete")):
            cid = as_str(d.get("card_id"))
            if not cid:
                continue
            if t == "card.add":
                cards.setdefault(cid, {"kind": as_str(d.get("kind")) or "sentence", "back": as_str(d.get("back")), "deleted": False})
            elif t == "card.edit" and cid in cards and "back" in d:
                cards[cid]["back"] = as_str(d.get("back"))
            elif t == "card.delete" and cid in cards:
                cards[cid]["deleted"] = True
        learning = sorted({word_key(c["back"]) for c in cards.values()
                           if not c["deleted"] and c["kind"] in ("word", "term", "phrase") and c["back"].strip()})
        return {"known": known, "learning": learning}

    def _write_json(self, rel: str, data: dict) -> None:
        f = self.dir.joinpath(*rel.split("/"))
        f.parent.mkdir(parents=True, exist_ok=True)
        tmp = f.with_name(f.name + ".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(tmp, f)

    def write_words(self) -> bool:
        st = self.word_status()
        body = json.dumps([st["known"], st["learning"]], ensure_ascii=False)
        rel = f"{APP}/words.json"
        if body == self._last_words and self.dir.joinpath(*rel.split("/")).exists():
            return False
        self._write_json(rel, {"format": "hydrospeak-words", "version": 1, "updated": _iso_local(), **st})
        self._last_words = body
        return True

    def register(self) -> bool:
        """联动目录里没有 apps/hydrospeak.json 时登记一份（电脑版没装或没开过），只接收 vocab。"""
        f = self.dir / "apps" / f"{APP}.json"
        if f.exists():
            return False
        self._write_json(f"apps/{APP}.json", {"format": "linkhub-app", "version": 1, "app": APP, "name": "HydroSpeak",
                                              "app_version": __version__, "scheme": "hydrospeak", "updated": _iso_local(),
                                              "accepts": ["vocab"], "via": "hub"})
        return True

    # ---------- 定时 ----------
    def run_once(self) -> dict:
        if not self.enabled or not self.dir.is_dir():
            return {"enabled": self.enabled, "dir": str(self.dir), "imported": 0}
        with self.lock:
            try:
                self.register()
                n = self.import_inbox()
                self.write_words()
                self.last_error = ""
            except Exception as e:  # noqa: BLE001
                log.warning("联动目录处理出错：%s", e)
                self.last_error = str(e)
                n = 0
            self.last_run = int(time.time() * 1000)
        return {"enabled": True, "dir": str(self.dir), "imported": n}

    def status(self) -> dict:
        return {"enabled": self.enabled, "dir": str(self.dir), "exists": self.dir.is_dir(), "imported": self.imported,
                "last_run": self.last_run, "error": self.last_error}

    def _periodic(self) -> None:
        self.run_once()
        self.schedule(60.0)

    def schedule(self, delay: float = 60.0) -> None:
        if not self.enabled:
            return
        if self._timer:
            self._timer.cancel()
        self._timer = threading.Timer(delay, self._periodic)
        self._timer.daemon = True
        self._timer.start()
