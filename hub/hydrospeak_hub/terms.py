"""个人术语库候选：扫描 EndNote 库（以及你自己的稿件），统计你真正高频遇到的术语和搭配。

三类候选：
  * glossary  与内置术语表（源自 LitDesk）匹配上的术语，自带标准中文名；
  * phrase    2～3 个词的搭配，例如 active layer thickness、snowmelt runoff；
  * word      单个专业词，例如 evapotranspiration、permafrost。
常用英文词（按词频表判断）不算候选：单词要足够少见，搭配里至少要有一个不太常见的词。
Hub 只做统计，不调用大模型；中文释义、音标、重音由应用端补全。
"""
from __future__ import annotations

import csv
import gzip
import json
import math
import os
import re
import threading
import time
import zipfile
from collections import Counter, defaultdict
from pathlib import Path
from xml.etree import ElementTree

from . import pdftext

RES = Path(__file__).resolve().parent / "resources"
STOP = set("""a an the of in on at to for from by with and or but as is are was were be been being this that these those it
its their there here which who whom whose what when where why how than then so such not no nor into onto over under between
among within without about above below after before during through across per via also both each either neither all any
some more most less least much many few several other another same different can could may might must shall should will
would do does did done has have had having we our us you your he she they them his her i me my mine et al fig figs eq eqs
table tab doi http https www vol pp ref refs see fig. e.g i.e ie eg etc thus hence however therefore whereas while although
since because if whether only very well just yet still even further furthermore moreover respectively namely mainly
mostly largely generally usually often relatively approximately around up down out off again one two three four five six
seven eight nine ten first second third new used using use based shown show shows showed found find suggest suggests
indicate indicates indicated respectively compared""".split())
INNER_OK = {"of", "and"}
_VERB_BASES = """increase decrease contribute show indicate suggest reveal lead cause affect reduce enhance remain become occur
exhibit provide represent include result change vary dominate control drive explain account cover reach exceed rise fall
peak tend appear seem allow make take give improve compare consider estimate observe obtain produce require yield assess
evaluate investigate examine analyze analyse demonstrate confirm highlight propose present report describe apply derive
calculate compute simulate predict project capture reflect suggest associate relate link correspond induce trigger promote
accelerate amplify weaken strengthen decline grow expand shift alter modify""".split()
VERBS = set()
for _v in _VERB_BASES:
    VERBS.update({_v, _v + "s", _v + "es", _v + "d", _v + "ed", _v + "ing", _v[:-1] + "ing", _v[:-1] + "ies", _v[:-1] + "ied"})
VERBS.update("led made taken given grew fell rose shown became".split())
WORD_RE = re.compile(r"[A-Za-z][A-Za-z\-]*[A-Za-z]|[A-Za-z]")
ABBREV = ["et al.", "e.g.", "i.e.", "Fig.", "Figs.", "Eq.", "Eqs.", "vs.", "cf.", "approx.", "ca.", "No.", "Sect.", "Ref.",
          "Refs.", "Tab.", "resp.", "Dr.", "Prof.", "U.S.", "Jan.", "Feb.", "Mar.", "Apr.", "Jun.", "Jul.", "Aug.", "Sep.",
          "Sept.", "Oct.", "Nov.", "Dec."]
DOT = "․"


def split_sentences(text: str) -> list:
    s = text
    for a in ABBREV:
        s = s.replace(a, a.replace(".", DOT))
    s = re.sub(r"(\d)\.(\d)", rf"\1{DOT}\2", s)
    parts = re.split(r"(?<=[.!?])\s+(?=[A-Z(\[\"'])", s)
    return [p.replace(DOT, ".").strip() for p in parts if p.strip()]


def load_zipf() -> dict:
    out = {}
    with gzip.open(RES / "en_zipf.tsv.gz", "rt", encoding="utf-8") as f:
        for line in f:
            w, _, z = line.rstrip("\n").partition("\t")
            if w:
                out[w] = float(z)
    return out


def load_glossary() -> list:
    """[(英文别名, 中文术语, 类别, 是否区分大小写)]，只保留英文别名。"""
    out, seen = [], set()
    for path in sorted((RES / "glossary").glob("*.csv")):
        with open(path, encoding="utf-8-sig", newline="") as f:
            for row in csv.DictReader(f):
                zh, kind = (row.get("term") or "").strip(), (row.get("kind") or "").strip()
                names = [zh] + (row.get("aliases") or "").split("|")
                for a in names:
                    a = a.strip()
                    if not a or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 '\-.]*", a):
                        continue
                    exact = a.isupper() or any(ch.isdigit() for ch in a)
                    if exact and len(a) < 3:
                        continue
                    key = a if exact else a.lower()
                    if key in seen:
                        continue
                    seen.add(key)
                    out.append((a, zh, kind, exact))
    return out


def _norm_word(w: str) -> str:
    w = w.lower()
    if len(w) > 4 and w.endswith("ies"):
        return w[:-3] + "y"
    if len(w) > 4 and w.endswith("s") and not w.endswith(("ss", "us", "is", "ys")):
        return w[:-1]
    return w


class TermMiner:
    def __init__(self, zipf: dict | None = None, glossary: list | None = None):
        self.zipf = zipf if zipf is not None else load_zipf()
        self.glossary = glossary if glossary is not None else load_glossary()
        ci = sorted((g for g in self.glossary if not g[3]), key=lambda g: -len(g[0]))
        cs = sorted((g for g in self.glossary if g[3]), key=lambda g: -len(g[0]))
        self._gl_ci = re.compile(r"(?<![A-Za-z0-9\-])(" + "|".join(re.escape(g[0].lower()) for g in ci) + r")(?![A-Za-z0-9\-])") if ci else None
        self._gl_cs = re.compile(r"(?<![A-Za-z0-9\-])(" + "|".join(re.escape(g[0]) for g in cs) + r")(?![A-Za-z0-9\-])") if cs else None
        self._gl_info = {(g[0] if g[3] else g[0].lower()): g for g in self.glossary}
        self._gl_alias = {g[0].lower() for g in self.glossary}
        self.unigram: Counter = Counter()
        self.count: Counter = Counter()
        self.df: Counter = Counter()
        self.kind: dict = {}
        self.zh: dict = {}
        self.surface: dict = defaultdict(Counter)
        self.examples: dict = defaultdict(list)
        self.n_docs = 0

    def _z(self, w: str) -> float:
        lw = w.lower()
        return self.zipf.get(lw, self.zipf.get(_norm_word(lw), 0.0))

    def _example(self, key: str, sent: str, doc_id, title: str) -> None:
        ex = self.examples[key]
        if len(ex) >= 3 or not 50 <= len(sent) <= 260:
            return
        if any(e["paper_id"] == doc_id for e in ex) and len(ex) >= 1:
            return
        ex.append({"text": sent, "paper_id": doc_id, "title": title})

    def add_doc(self, doc_id, title: str, paragraphs: list, weight: int = 1) -> None:
        self.n_docs += 1
        seen: set = set()
        for para in paragraphs:
            for sent in split_sentences(para):
                low = sent.lower()
                hits = []
                if self._gl_ci:
                    hits += [m.group(1) for m in self._gl_ci.finditer(low)]
                if self._gl_cs:
                    hits += [m.group(1) for m in self._gl_cs.finditer(sent)]
                for h in hits:
                    g = self._gl_info.get(h)
                    if not g:
                        continue
                    key = "g:" + g[1]
                    self.count[key] += weight
                    self.kind[key] = "glossary"
                    self.zh[key] = g[1]
                    self.surface[key][h if g[3] else h.lower()] += 1
                    seen.add(key)
                    self._example(key, sent, doc_id, title)
                toks = WORD_RE.findall(sent)
                low_toks = [t.lower() for t in toks]
                for lt in low_toks:
                    self.unigram[_norm_word(lt)] += weight
                for n in (2, 3):
                    for i in range(len(low_toks) - n + 1):
                        g = low_toks[i:i + n]
                        if g[0] in STOP or g[-1] in STOP or len(g[0]) < 3 or len(g[-1]) < 3:
                            continue
                        if n == 3 and g[1] in STOP and g[1] not in INNER_OK:
                            continue
                        if n == 3 and g[1] in INNER_OK and self._z(g[2]) >= 4.8:
                            continue                       # 例如 catchments of area：中间是虚词、结尾是常用词
                        if n == 2 and (g[0] in INNER_OK or g[1] in INNER_OK):
                            continue
                        content = [t for t in g if t not in INNER_OK]
                        if any(t in VERBS or t.endswith("ly") for t in content):
                            continue                       # 动词、副词开头或结尾的多半不是术语
                        if min(self._z(t) for t in content) >= 4.6:
                            continue                       # 全是常用词，例如 study area、long term
                        if " ".join(g) in self._gl_alias:
                            continue                       # 已由术语表覆盖
                        key = "p:" + " ".join(g[:-1] + [_norm_word(g[-1])])
                        self.count[key] += weight
                        self.kind[key] = "phrase"
                        self.surface[key][" ".join(toks[i:i + n]).lower()] += 1
                        seen.add(key)
                        self._example(key, sent, doc_id, title)
                for t, lt in zip(toks, low_toks):
                    if len(lt) < 6 or lt in STOP or lt in VERBS or lt.endswith("ly") or self._z(lt) >= 3.8 \
                            or lt[0] == "-" or lt.count("-") > 2 or lt in self._gl_alias or _norm_word(lt) in self._gl_alias:
                        continue
                    key = "w:" + _norm_word(lt)
                    self.count[key] += weight
                    self.kind[key] = "word"
                    self.surface[key][lt] += 1
                    seen.add(key)
                    self._example(key, sent, doc_id, title)
        for key in seen:
            self.df[key] += 1
        if self.n_docs % 150 == 0:
            self._prune()

    def _prune(self) -> None:
        for key in [k for k, c in self.count.items() if c <= 1 and self.kind.get(k) != "glossary"]:
            for d in (self.count, self.df, self.kind, self.surface, self.examples):
                d.pop(key, None)

    def finish(self, top_n: int = 300, min_df: int | None = None) -> list:
        if min_df is None:
            min_df = 1 if self.n_docs < 5 else 2 if self.n_docs < 40 else 3
        phrases = {k: c for k, c in self.count.items() if self.kind.get(k) == "phrase"}
        three = {k: c for k, c in phrases.items() if k.count(" ") == 2}
        drop = set()
        for k2, c2 in phrases.items():                      # 几乎总是出现在某个三词搭配里的两词搭配去掉
            if k2.count(" ") != 1:
                continue
            inner = k2[2:]
            for k3, c3 in three.items():
                if inner in k3 and c3 >= 0.8 * c2:
                    drop.add(k2)
                    break
        out = []
        for key, c in self.count.items():
            kind = self.kind.get(key)
            if key in drop:
                continue
            if kind != "glossary" and (self.df[key] < min_df or c < 3):
                continue
            if kind == "phrase":
                parts = [w for w in key[2:].split() if w not in INNER_OK]
                base = min(self.unigram.get(_norm_word(w), 0) for w in parts) or 1
                if c / base < 0.08:
                    continue                                 # 组合很松散：其中的词大多不和别的词连用
            if kind == "glossary" and c < 2:
                continue
            surf = self.surface[key].most_common(1)[0][0] if self.surface.get(key) else key[2:]
            boost = 1.5 if kind == "glossary" else 1.0
            score = round(boost * math.log1p(c) * math.log1p(self.df[key]), 3)
            out.append({"term": surf, "key": key, "kind": kind, "zh": self.zh.get(key, ""), "count": c,
                        "df": self.df[key], "score": score, "examples": self.examples.get(key, [])})
        out.sort(key=lambda t: -t["score"])
        return out[:top_n]


def docx_paragraphs(path: Path) -> list:
    ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    with zipfile.ZipFile(path) as z:
        root = ElementTree.fromstring(z.read("word/document.xml"))
    paras = []
    for p in root.iter(ns + "p"):
        text = "".join(t.text or "" for t in p.iter(ns + "t")).strip()
        if len(text) >= 20:
            paras.append(text)
    return paras


class TermJob:
    """后台扫描任务。结果写到 out_dir/terms.json，扫描期间可以随时查询进度。"""

    def __init__(self, library, out_dir: Path, own_docs_dir: str = ""):
        self.library = library
        self.out = Path(out_dir)
        self.out.mkdir(parents=True, exist_ok=True)
        self.own_docs_dir = own_docs_dir
        self.lock = threading.Lock()
        self.state = {"state": "idle", "done": 0, "total": 0, "message": ""}
        self._thread: threading.Thread | None = None

    def status(self) -> dict:
        with self.lock:
            return dict(self.state)

    def result(self) -> dict | None:
        path = self.out / "terms.json"
        if not path.is_file():
            return None
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None

    def start(self, max_papers: int = 0) -> dict:
        with self.lock:
            if self._thread and self._thread.is_alive():
                return dict(self.state)
            self.state = {"state": "running", "done": 0, "total": 0, "message": "准备中", "started": int(time.time())}
            self._thread = threading.Thread(target=self._run, args=(max_papers,), daemon=True)
            self._thread.start()
            return dict(self.state)

    def _set(self, **kw) -> None:
        with self.lock:
            self.state.update(kw)

    def _run(self, max_papers: int) -> None:
        try:
            docs = self.library.docs_for_mining()
            if max_papers:
                docs = docs[:max_papers]
            own = []
            if self.own_docs_dir and Path(self.own_docs_dir).is_dir():
                own = sorted(p for p in Path(self.own_docs_dir).rglob("*") if p.suffix.lower() in (".pdf", ".docx"))
            miner = TermMiner()
            self._set(total=len(docs) + len(own), message="正在统计")
            done = 0
            for rid, title, abstract, has_pdf in docs:
                paras = [abstract] if abstract else []
                if has_pdf:
                    try:
                        paras += [p["text"] for p in self.library.paper_text(rid)["paras"] if p["kind"] == "p"]
                    except Exception:
                        pass
                if paras:
                    miner.add_doc(rid, title, paras)
                done += 1
                self._set(done=done)
            for path in own:
                try:
                    if path.suffix.lower() == ".docx":
                        paras = docx_paragraphs(path)
                    else:
                        paras = [p["text"] for p in pdftext.paragraphs(path)["paras"]]
                    miner.add_doc("own:" + path.name, path.stem, paras, weight=3)
                except Exception:
                    pass
                done += 1
                self._set(done=done)
            terms = miner.finish()
            res = {"generated_at": int(time.time()), "n_docs": miner.n_docs, "n_own": len(own), "terms": terms}
            tmp = self.out / "terms.tmp"
            tmp.write_text(json.dumps(res, ensure_ascii=False), encoding="utf-8")
            os.replace(tmp, self.out / "terms.json")
            self._set(state="done", message=f"完成：{miner.n_docs} 篇，{len(terms)} 个候选", finished=int(time.time()))
        except Exception as e:                              # noqa: BLE001  后台线程里的任何错误都报告给界面
            self._set(state="error", message=f"{type(e).__name__}: {e}")
