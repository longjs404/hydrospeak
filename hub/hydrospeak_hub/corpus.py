"""全库检索表：把 EndNote 库里每篇论文切成句子建全文索引，统计词频，给“高频词汇表”和“论文原句”用。

* 句子表 + SQLite FTS5 全文索引（不做词干化：查一个词时按它的各种变形查，查得准）；
* 每篇文献每个词（原形）出现几次，汇总成词表：出现次数、几篇文献用到、在普通英语里有多常见；
* 词分三类：学术通用词（attribute、substantial）、专业术语（permafrost、evapotranspiration）、
  搭配和复合词（active layer thickness、long-term）；太常见的词（water、model）不列；
* 第一次要把每篇 PDF 读一遍，比较慢（几千篇要一两个小时），读到一部分就能先用；之后只处理新增和改动的文献。
"""
from __future__ import annotations

import hashlib
import json
import math
import re
import sqlite3
import threading
import time
from collections import Counter
from contextlib import contextmanager
from pathlib import Path

from .terms import STOP, VERBS, WORD_RE, load_zipf, split_sentences
from .vocab import EXTRA_STOP, dictionary, glossary

SCHEMA_VERSION = "1"
SENT_MIN, SENT_MAX = 40, 420
COMMON_Z = 5.3            # 比这更常见的词不进词表（water、model 之类谁都认识）
AGG_EVERY = 60            # 每读这么多篇更新一次词表：建表期间也能先用
RECHECK_SECONDS = 6 * 3600
TAG_ACADEMIC = 8 | 16 | 32 | 64 | 128     # 词典里的考试标签：六级、考研、托福、雅思、GRE

# 词典里的变形对照不合适的地方：拉丁复数按名词归并；这些词保持原样
IRREGULAR = {
    "analyses": "analysis", "hypotheses": "hypothesis", "syntheses": "synthesis", "theses": "thesis", "diagnoses": "diagnosis",
    "criteria": "criterion", "phenomena": "phenomenon", "indices": "index", "matrices": "matrix", "vertices": "vertex",
    "maxima": "maximum", "minima": "minimum", "spectra": "spectrum", "strata": "stratum", "nuclei": "nucleus",
    "stimuli": "stimulus", "loci": "locus", "foci": "focus", "radii": "radius", "appendices": "appendix",
}
KEEP = {"data", "frozen", "media", "means", "series", "species", "physics", "statistics", "dynamics", "mathematics",
        "economics", "politics", "news", "lens", "bias", "gas", "basis", "thesis", "status", "process", "across"}
CLEAN_RE = re.compile(r"[^A-Za-z0-9'\- ]+")


def _fts_available() -> bool:
    try:
        sqlite3.connect(":memory:").execute("CREATE VIRTUAL TABLE t USING fts5(x)")
        return True
    except sqlite3.Error:
        return False


class Lemmatizer:
    """变形词还原成原形：先查词典的变形对照（ECDICT），查不到再按规则试，候选必须是常见到一定程度的真词。"""

    def __init__(self, zipf: dict):
        self.zipf = zipf
        d = dictionary()
        self.entries, self.forms = d.entries, d.forms
        self._cache: dict = {}
        self.reverse: dict = {}
        for form, lem in self.forms.items():
            self.reverse.setdefault(lem, set()).add(form)
        for form, lem in IRREGULAR.items():
            self.reverse.setdefault(lem, set()).add(form)

    def _ok(self, cand: str, w: str) -> bool:
        if len(cand) < 3:
            return False
        zc = self.zipf.get(cand, 0.0)
        if cand not in self.entries and zc == 0.0:
            return False
        return zc >= self.zipf.get(w, 0.0) - 1.0

    def __call__(self, w: str) -> str:
        r = self._cache.get(w)
        if r is not None:
            return r
        r = self._lemma(w)
        if len(self._cache) < 300_000:
            self._cache[w] = r
        return r

    def _lemma(self, w: str) -> str:
        if w in IRREGULAR:
            return IRREGULAR[w]
        if w in KEEP or "-" in w:
            return w
        f = self.forms.get(w)
        if f and f in self.entries and f != w:
            return f
        cands: list = []
        if w.endswith("ies") and len(w) > 4:
            cands.append(w[:-3] + "y")
        elif w.endswith("es") and len(w) > 4:
            cands += [w[:-1], w[:-2]]
        elif w.endswith("s") and not w.endswith(("ss", "us", "is", "ys")) and len(w) > 3:
            cands.append(w[:-1])
        elif w.endswith("ied") and len(w) > 4:
            cands.append(w[:-3] + "y")
        elif w.endswith("ed") and len(w) > 4:
            cands += [w[:-2], w[:-1]] + ([w[:-3]] if w[-3] == w[-4] else [])
        elif w.endswith("ing") and len(w) > 5:
            cands += [w[:-3], w[:-3] + "e"] + ([w[:-4]] if w[-4] == w[-5] else [])
        for c in cands:
            if self._ok(c, w):
                return c
        return w

    def forms_of(self, lemma: str) -> list:
        """一个原形的各种写法（查原句用）：词典里的变形 + 规则生成的（多生成几个不要紧，查不到就是没有）。"""
        out = {lemma} | self.reverse.get(lemma, set())
        if " " not in lemma and "-" not in lemma and lemma not in KEEP:
            if lemma.endswith("y") and len(lemma) > 3 and lemma[-2] not in "aeiou":
                out |= {lemma[:-1] + "ies", lemma[:-1] + "ied"}
            out |= {lemma + "s", lemma + "es", lemma + "ed", lemma + "d", lemma + "ing"}
            if lemma.endswith("e"):
                out.add(lemma[:-1] + "ing")
        return sorted(out)


def sentence_ok(s: str) -> bool:
    """完整的句子：长度合适、大写或数字开头、句号问号结尾、主要是文字。"""
    if not SENT_MIN <= len(s) <= SENT_MAX:
        return False
    if not re.match(r"[A-Z0-9\"“'(\[]", s) or not re.search(r"[.?!][\"”')\]]?$", s):
        return False
    letters = sum(c.isalpha() for c in s)
    return letters >= 0.6 * len(s) and len(s.split()) >= 7


def sentence_quality(s: str) -> float:
    """当例句好不好：长短适中、括号和数字少、不是满屏引用。"""
    n = len(s)
    q = 2.0 if 60 <= n <= 220 else (1.0 if n <= 300 else 0.0)
    q -= 0.5 * min(3, s.count("(") + s.count("["))
    q -= 10 * sum(c.isdigit() for c in s) / max(1, n)
    if "et al" in s:
        q -= 0.5
    if re.search(r"\b(?:Fig|Figure|Table|Eq)\b", s):
        q -= 0.3
    return q


class CorpusIndex:
    """后台建检索表；读到一部分就能先查。"""

    def __init__(self, library, home: Path, version_of=None, known=None):
        self.library = library
        self.path = Path(home) / "cache" / "corpus.db"
        self.version_of = version_of or (lambda p: f"{p.stat().st_size}-{p.stat().st_mtime_ns}")
        self.known = known or (lambda: set())
        self.fts = _fts_available()
        self.lock = threading.Lock()
        self.state = {"state": "idle", "done": 0, "total": 0, "message": ""}
        self._thread: threading.Thread | None = None
        self._timer: threading.Timer | None = None
        self._zipf: dict | None = None
        self._lem: Lemmatizer | None = None
        self._vocab: list | None = None
        self._gloss: dict | None = None
        self.stop_flag = False

    # ---------- 数据库 ----------
    @contextmanager
    def _connect(self):
        """一次用完就关的连接；正常结束时提交。"""
        self.path.parent.mkdir(parents=True, exist_ok=True)
        c = sqlite3.connect(self.path, timeout=30)
        try:
            c.execute("PRAGMA journal_mode=WAL")
            c.execute("PRAGMA synchronous=NORMAL")
            yield c
            c.commit()
        finally:
            c.close()

    def _init_db(self) -> None:
        with self._connect() as c:
            ver = None
            try:
                ver = c.execute("SELECT v FROM meta WHERE k = 'schema'").fetchone()
            except sqlite3.Error:
                pass
            if ver and ver[0] != SCHEMA_VERSION:
                for t in ("sents_fts", "sents", "docs", "lemmas", "phrases", "vocab", "meta"):
                    c.execute(f"DROP TABLE IF EXISTS {t}")
            c.executescript("""
                CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
                CREATE TABLE IF NOT EXISTS docs(id INTEGER PRIMARY KEY, key TEXT UNIQUE, rid INTEGER, title TEXT, year TEXT,
                    version TEXT, n_sent INTEGER, n_tok INTEGER, indexed_at INTEGER);
                CREATE TABLE IF NOT EXISTS sents(id INTEGER PRIMARY KEY, doc INTEGER, page INTEGER, text TEXT);
                CREATE INDEX IF NOT EXISTS sents_doc ON sents(doc);
                CREATE TABLE IF NOT EXISTS lemmas(lemma TEXT, doc INTEGER, n INTEGER, cap INTEGER, PRIMARY KEY(lemma, doc)) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS lemmas_doc ON lemmas(doc);
                CREATE TABLE IF NOT EXISTS phrases(phrase TEXT, doc INTEGER, n INTEGER, cap INTEGER, PRIMARY KEY(phrase, doc)) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS phrases_doc ON phrases(doc);
            """)
            if self.fts:
                c.executescript("""
                    CREATE VIRTUAL TABLE IF NOT EXISTS sents_fts USING fts5(text, content='sents', content_rowid='id',
                        tokenize='unicode61 remove_diacritics 2');
                    CREATE TRIGGER IF NOT EXISTS sents_ai AFTER INSERT ON sents BEGIN
                        INSERT INTO sents_fts(rowid, text) VALUES (new.id, new.text); END;
                    CREATE TRIGGER IF NOT EXISTS sents_ad AFTER DELETE ON sents BEGIN
                        INSERT INTO sents_fts(sents_fts, rowid, text) VALUES ('delete', old.id, old.text); END;
                """)
            c.execute("INSERT OR REPLACE INTO meta(k, v) VALUES ('schema', ?)", (SCHEMA_VERSION,))

    def _resources(self):
        if self._zipf is None:
            self._zipf = load_zipf()
        if self._lem is None:
            self._lem = Lemmatizer(self._zipf)
        if self._gloss is None:
            g: dict = {}
            for t in glossary():
                en = re.sub(r"\s+", " ", str(t.get("en", "")).strip().lower())
                if en and re.fullmatch(r"[a-z][a-z0-9' \-]*", en):
                    g.setdefault(en, str(t.get("zh", "")))
            self._gloss = g
        return self._zipf, self._lem, self._gloss

    # ---------- 状态 ----------
    def status(self) -> dict:
        with self.lock:
            st = dict(self.state)
        try:
            with self._connect() as c:
                st["n_docs"] = c.execute("SELECT COUNT(*) FROM docs").fetchone()[0]
                st["n_sents"] = c.execute("SELECT COUNT(*) FROM sents").fetchone()[0]
                row = c.execute("SELECT v FROM meta WHERE k = 'aggregated_at'").fetchone()
                st["updated_at"] = int(row[0]) if row else 0
        except sqlite3.Error:
            st.update(n_docs=0, n_sents=0, updated_at=0)
        st["n_words"] = len(self._load_vocab())
        st["fts"] = self.fts
        return st

    def _set(self, **kw) -> None:
        with self.lock:
            self.state.update(kw)

    # ---------- 建表 ----------
    def start(self, full: bool = False, delay: float = 0.0) -> dict:
        with self.lock:
            if self._thread and self._thread.is_alive():
                return dict(self.state)
            self.state = {"state": "running", "done": 0, "total": 0, "message": "准备中", "started": int(time.time())}
            self.stop_flag = False
            self._thread = threading.Thread(target=self._run, args=(full, delay), daemon=True)
            self._thread.start()
            return dict(self.state)

    def schedule(self, delay: float) -> None:
        """定时检查有没有新文献（增量，很快）。"""
        if self._timer is not None:
            self._timer.cancel()
        self._timer = threading.Timer(delay, self._periodic)
        self._timer.daemon = True
        self._timer.start()

    def _periodic(self) -> None:
        try:
            self.start()
        finally:
            self.schedule(RECHECK_SECONDS)

    def wait(self, timeout: float = 600) -> None:
        t = self._thread
        if t is not None:
            t.join(timeout)

    def _run(self, full: bool, delay: float) -> None:
        try:
            if delay:
                time.sleep(delay)
            self._init_db()
            zipf, lem, gloss = self._resources()
            papers = {p["id"]: p for p in self.library.papers()}
            docs = self.library.docs_for_mining()
            with self._connect() as c:
                if full:
                    c.execute("DELETE FROM sents")
                    c.execute("DELETE FROM lemmas")
                    c.execute("DELETE FROM phrases")
                    c.execute("DELETE FROM docs")
                have = {k: (i, v) for i, k, v in c.execute("SELECT id, key, version FROM docs")}
            keys = set()
            todo = []
            for rid, title, abstract, has_pdf in docs:
                key = f"enl:{rid}"
                keys.add(key)
                ver = ""
                if has_pdf:
                    try:
                        ver = "pdf:" + self.version_of(self.library.pdf_file(rid))
                    except Exception:            # noqa: BLE001  附件暂时找不到：用摘要
                        ver = ""
                if not ver:
                    ver = "abs:" + hashlib.sha1((abstract or "").encode("utf-8")).hexdigest()[:12]
                if key in have and have[key][1] == ver:
                    continue
                todo.append((key, rid, title, abstract, ver))
            gone = [i for k, (i, _) in have.items() if k not in keys]
            with self._connect() as c:
                for i in gone:
                    self._delete_doc(c, i)
            total = len(todo)
            self._set(total=total, done=0, message="正在读论文、切句子" if total else "没有新文献")
            t0 = time.time()
            for n, (key, rid, title, abstract, ver) in enumerate(todo, 1):
                if self.stop_flag:
                    break
                paras: list = []
                if ver.startswith("pdf:"):
                    try:
                        paras = [(p.get("page", 0), p["text"]) for p in self.library.paper_text(rid)["paras"] if p.get("kind") == "p"]
                    except Exception:            # noqa: BLE001  读不出来的 PDF（扫描件等）：退回摘要
                        paras = []
                if not paras and abstract:
                    paras = [(0, abstract)]
                sents = [(page, s) for page, text in paras for s in split_sentences(text) if sentence_ok(s)]
                p = papers.get(rid, {})
                with self._connect() as c:
                    self._index_doc(c, key, rid, title, str(p.get("year", "") or ""), ver, sents, zipf, lem, gloss)
                el = time.time() - t0
                self._set(done=n, eta=int(el / n * (total - n)), message=f"正在读论文：{n}/{total}")
                if n % AGG_EVERY == 0:
                    self.aggregate()
                time.sleep(0.005)
            self.aggregate()
            self._set(state="done", message=f"完成：{self.status_counts()}", finished=int(time.time()), eta=0)
        except Exception as e:                     # noqa: BLE001  后台线程的错误报告给界面
            self._set(state="error", message=f"{type(e).__name__}: {e}")

    def status_counts(self) -> str:
        with self._connect() as c:
            d = c.execute("SELECT COUNT(*) FROM docs").fetchone()[0]
            s = c.execute("SELECT COUNT(*) FROM sents").fetchone()[0]
        return f"{d} 篇文献，{s} 个句子，{len(self._load_vocab())} 个词条"

    def _delete_doc(self, c: sqlite3.Connection, doc_id: int) -> None:
        c.execute("DELETE FROM sents WHERE doc = ?", (doc_id,))
        c.execute("DELETE FROM lemmas WHERE doc = ?", (doc_id,))
        c.execute("DELETE FROM phrases WHERE doc = ?", (doc_id,))
        c.execute("DELETE FROM docs WHERE id = ?", (doc_id,))

    def _index_doc(self, c, key, rid, title, year, ver, sents, zipf, lem, gloss) -> None:
        row = c.execute("SELECT id FROM docs WHERE key = ?", (key,)).fetchone()
        if row:
            self._delete_doc(c, row[0])
        cur = c.execute("INSERT INTO docs(key, rid, title, year, version, n_sent, n_tok, indexed_at) VALUES (?,?,?,?,?,?,?,?)",
                        (key, rid, title, year, ver, len(sents), 0, int(time.time())))
        doc = cur.lastrowid
        words, wcap, phr, pcap = Counter(), Counter(), Counter(), Counter()
        n_tok = 0
        for page, s in sents:
            c.execute("INSERT INTO sents(doc, page, text) VALUES (?,?,?)", (doc, page, s))
            toks = WORD_RE.findall(s)
            n_tok += len(toks)
            norm: list = []
            for i, t in enumerate(toks):
                low = t.lower()
                if (len(t) >= 2 and t.isupper()) or low in STOP or low in EXTRA_STOP or len(low) < 3:
                    norm.append(None)
                    continue
                cap = i > 0 and t[0].isupper()
                lm = lem(low)
                norm.append((lm, cap, low))
                if "-" in lm:
                    parts = lm.split("-")
                    if all(len(x) >= 2 for x in parts) and len(parts) <= 3:
                        phr[lm] += 1
                        pcap[lm] += cap
                    continue
                if zipf.get(lm, 0.0) > COMMON_Z:
                    continue
                words[lm] += 1
                wcap[lm] += cap
            for i in range(len(norm)):
                for k in (2, 3):
                    w = norm[i:i + k]
                    if len(w) < k or any(x is None or "-" in x[0] for x in w):
                        continue
                    if w[0][2] in VERBS or w[-1][2] in VERBS or w[0][2].endswith("ly"):
                        continue
                    if min(zipf.get(x[0], 0.0) for x in w) >= 4.8:
                        continue
                    phrase = " ".join([x[2] for x in w[:-1]] + [w[-1][0]])
                    phr[phrase] += 1
                    pcap[phrase] += all(x[1] for x in w)
        c.execute("UPDATE docs SET n_tok = ? WHERE id = ?", (n_tok, doc))
        c.executemany("INSERT INTO lemmas(lemma, doc, n, cap) VALUES (?,?,?,?)", [(w, doc, n, wcap[w]) for w, n in words.items()])
        c.executemany("INSERT INTO phrases(phrase, doc, n, cap) VALUES (?,?,?,?)",
                      [(p, doc, n, pcap[p]) for p, n in phr.items() if n >= 2 or "-" in p or p in gloss])

    # ---------- 汇总成词表 ----------
    def aggregate(self) -> None:
        zipf, lem, gloss = self._resources()
        d = dictionary()
        with self._connect() as c:
            total = c.execute("SELECT COALESCE(SUM(n_tok), 0), COUNT(*) FROM docs").fetchone()
            n_tok, n_docs = max(1, total[0]), total[1]
            min_df = 2 if n_docs < 100 else max(3, n_docs // 200)
            out = []
            for w, freq, df, cap in c.execute(
                    "SELECT lemma, SUM(n), COUNT(*), SUM(cap) FROM lemmas GROUP BY lemma HAVING SUM(n) >= 3 AND COUNT(*) >= ?",
                    (min_df,)):
                if cap > 0.5 * freq or not re.fullmatch(r"[a-z]+", w):
                    continue                         # 人名地名（大多大写）、带撇号的
                z = zipf.get(w, 0.0)
                e = d.entries.get(w)
                zc = math.log10(freq / n_tok * 1e9)
                key = zc - z if z else zc - 2.5
                rank, tags = (e[2], e[3]) if e else (0, 0)
                if w in gloss:
                    kind = "term"
                elif e is None:
                    if df < 3 or len(w) < 5:
                        continue                     # 词典里没有：断词、拼写错误，或者很专的词
                    kind = "term"
                elif 0 < rank < 1500:
                    continue                         # 太常见
                elif tags & TAG_ACADEMIC:
                    kind = "academic"                # 六级、考研、托福、雅思、GRE 词
                elif rank == 0 or rank > 15000:
                    kind = "term"
                elif key >= 0.3:
                    kind = "academic"
                else:
                    continue
                out.append({"w": w, "kind": kind, "freq": freq, "df": df, "z": round(z, 2), "key": round(key, 2),
                            "rank": rank, "ipa": e[0] if e else "", "zh": gloss.get(w) or (e[1] if e else ""), "tags": tags})
            for p, freq, df, cap in c.execute(
                    "SELECT phrase, SUM(n), COUNT(*), SUM(cap) FROM phrases GROUP BY phrase HAVING SUM(n) >= 4 AND COUNT(*) >= ?",
                    (min_df + 1 if n_docs >= 10 else min_df,)):
                if cap > 0.5 * freq:
                    continue
                e = d.entries.get(p)
                out.append({"w": p, "kind": "phrase", "freq": freq, "df": df, "z": 0.0, "key": 0.0, "rank": e[2] if e else 0,
                            "ipa": e[0] if e else "", "zh": gloss.get(p) or (e[1] if e else ""), "tags": e[3] if e else 0})
            # 搭配里被更长的搭配完全包含、而且几乎只在那里出现的去掉（active layer ⊂ active layer thickness 不去，频率差得多）
            phrases = {x["w"]: x for x in out if x["kind"] == "phrase" and " " in x["w"]}
            drop = set()
            for p, x in phrases.items():
                for q, y in phrases.items():
                    if q != p and len(q) > len(p) and (q.startswith(p + " ") or q.endswith(" " + p)) and y["freq"] >= 0.8 * x["freq"]:
                        drop.add(p)
                        break
            out = [x for x in out if x["w"] not in drop]
            c.execute("INSERT OR REPLACE INTO meta(k, v) VALUES ('vocab', ?)", (json.dumps(out, ensure_ascii=False),))
            c.execute("INSERT OR REPLACE INTO meta(k, v) VALUES ('aggregated_at', ?)", (str(int(time.time())),))
        self._vocab = out

    def _load_vocab(self) -> list:
        if self._vocab is None:
            try:
                with self._connect() as c:
                    row = c.execute("SELECT v FROM meta WHERE k = 'vocab'").fetchone()
                self._vocab = json.loads(row[0]) if row else []
            except (sqlite3.Error, ValueError):
                return []
        return self._vocab

    # ---------- 查询 ----------
    def vocab(self, kind: str = "", sort: str = "df", q: str = "", offset: int = 0, limit: int = 50,
              hide_known: bool = False, level: str = "") -> dict:
        items = self._load_vocab()
        if kind:
            items = [x for x in items if x["kind"] == kind]
        if q:
            ql = q.strip().lower()
            items = [x for x in items if ql in x["w"]]
            items.sort(key=lambda x: (not x["w"].startswith(ql), x["w"] != ql))
        if level:
            lo, hi = {"basic": (1, 5000), "mid": (5001, 12000), "adv": (12001, 10 ** 9)}.get(level, (0, 10 ** 9))
            items = [x for x in items if x["kind"] == "phrase" or lo <= (x["rank"] or 10 ** 8) <= hi]
        if hide_known:
            known = self.known()
            items = [x for x in items if x["w"] not in known]
        if not q:
            keyf = {"df": lambda x: (-x["df"], -x["freq"]), "freq": lambda x: (-x["freq"], -x["df"]),
                    "alpha": lambda x: x["w"], "key": lambda x: (-x["key"], -x["df"]),
                    "rare": lambda x: (-(x["rank"] or 10 ** 6), -x["df"])}.get(sort)
            if keyf:
                items = sorted(items, key=keyf)
        counts = Counter(x["kind"] for x in self._load_vocab())
        return {"total": len(items), "items": items[offset:offset + limit], "counts": dict(counts)}

    def _query(self, q: str) -> tuple:
        """查询词 → (FTS 查询串, 用来标出命中位置的写法列表)。"""
        _, lem, _ = self._resources()
        q = re.sub(r"\s+", " ", CLEAN_RE.sub(" ", q)).strip().lower()
        if not q:
            return "", []
        if " " in q or "-" in q:
            words = q.replace("-", " ").split()
            last = words[-1]
            variants = sorted({" ".join(words[:-1] + [f]) for f in lem.forms_of(lem(last))} | {" ".join(words)})
            hy = sorted({v.replace(" ", "-") for v in variants} | set(variants)) if "-" in q else variants
            return " OR ".join('"' + v.replace('"', '""') + '"' for v in variants), hy
        forms = lem.forms_of(lem(q))
        if q not in forms:
            forms = sorted(set(forms) | {q})
        return " OR ".join('"' + f.replace('"', '""') + '"' for f in forms), forms

    def sentences(self, q: str, offset: int = 0, limit: int = 30) -> dict:
        """一个词（或搭配）在论文里的原句：完整、长短适中的在前，同一篇不扎堆。"""
        if not self.path.is_file():
            return {"q": q, "total": 0, "forms": [], "items": []}
        fts_q, forms = self._query(q)
        if not fts_q:
            return {"q": q, "total": 0, "forms": [], "items": []}
        alts = "|".join(re.escape(f).replace("\\ ", " ").replace(" ", r"[\s\-]") for f in sorted(forms, key=len, reverse=True))
        pat = re.compile(r"(?<![A-Za-z])(" + alts + r")(?![A-Za-z])", re.I)
        with self._connect() as c:
            if self.fts:
                try:
                    rows = c.execute("SELECT s.id, s.doc, s.page, s.text FROM sents_fts f JOIN sents s ON s.id = f.rowid "
                                     "WHERE sents_fts MATCH ? LIMIT 6000", (fts_q,)).fetchall()
                except sqlite3.Error:
                    rows = []
            else:
                like = "%" + forms[0].split()[0] + "%"
                rows = c.execute("SELECT id, doc, page, text FROM sents WHERE text LIKE ? LIMIT 20000", (like,)).fetchall()
            docs = {i: (rid, title, year) for i, rid, title, year in c.execute("SELECT id, rid, title, year FROM docs")}
        hits = []
        seen = set()
        for sid, doc, page, text in rows:
            m = pat.search(text)
            if not m:
                continue
            norm = re.sub(r"\W+", "", text.lower())[:160]
            if norm in seen:
                continue                             # 不同文献里一模一样的句子（模板句、重复导入）
            seen.add(norm)
            hits.append((sentence_quality(text), doc, sid, page, text))
        # 每篇先出一句最好的，再轮第二句……
        by_doc: dict = {}
        for h in sorted(hits, key=lambda h: -h[0]):
            by_doc.setdefault(h[1], []).append(h)
        ordered = []
        rnd = 0
        while True:
            layer = [v[rnd] for v in by_doc.values() if len(v) > rnd]
            if not layer:
                break
            ordered += sorted(layer, key=lambda h: -h[0])
            rnd += 1
        items = []
        for qv, doc, sid, page, text in ordered[offset:offset + limit]:
            rid, title, year = docs.get(doc, (None, "", ""))
            spans = [[m.start(), m.end()] for m in pat.finditer(text)]
            items.append({"id": sid, "text": text, "rid": rid, "title": title, "year": year, "page": page, "spans": spans})
        return {"q": q, "total": len(ordered), "capped": len(rows) >= 6000, "forms": forms, "items": items}
