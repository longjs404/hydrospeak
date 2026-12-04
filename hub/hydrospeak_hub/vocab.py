"""挑生词：在论文正文里找出值得标注的专业术语和难词，配上中文释义和美式音标。

* 词典：resources/dict_en_zh.tsv.gz（由 tools/build_dictionary.py 从 ECDICT 和 CMUdict 生成）；
* 术语：resources/glossary.json（与 App 内置术语表相同）+ 你的个人术语库（App 里的 term.upsert 事件）；
* 已认识：App 里标为“已认识”的词（doc.put 事件，coll=known），以后不再标注。
"""
from __future__ import annotations

import gzip
import json
import re
import threading
from pathlib import Path

from .terms import STOP

RES = Path(__file__).resolve().parent / "resources"
TOKEN_RE = re.compile(r"[A-Za-z][A-Za-z'’\-]*[A-Za-z]|[A-Za-z]")
INFLECTION_NOTE = re.compile(r"的(?:名词)?(?:复数|过去式|过去分词|现在分词|第三人称单数|比较级|最高级)")
LIGATURES = {"ﬁ": "fi", "ﬂ": "fl", "ﬀ": "ff", "ﬃ": "ffi", "ﬄ": "ffl", "ﬅ": "st", "’": "'"}
# 难度档：词频排名阈值，以及视为“简单”的考试标签（中考 1、高考 2、四级 4、六级 8、考研 16）
LEVELS = {1: (4000, 1 | 2), 2: (6000, 1 | 2 | 4), 3: (10000, 1 | 2 | 4 | 8 | 16)}
MAX_TERM_WORDS = 6
EXTRA_STOP = {"et", "al", "fig", "figs", "eq", "eqs", "km", "mm", "cm", "yr", "kg", "doi", "http", "https", "www"}


def clean_token(t: str) -> str:
    for a, b in LIGATURES.items():
        t = t.replace(a, b)
    return t


def norm(word: str) -> str:
    """比较用的形式：小写、去掉常见复数词尾（与术语表匹配用）。"""
    w = clean_token(word).lower().strip("'-")
    if len(w) > 4 and w.endswith("ies"):
        return w[:-3] + "y"
    if len(w) > 4 and w.endswith("s") and not w.endswith(("ss", "us", "is", "ys")):
        return w[:-1]
    return w


class Dictionary:
    """离线英汉词典。"""

    def __init__(self, path: Path = RES / "dict_en_zh.tsv.gz"):
        self.entries: dict = {}
        self.forms: dict = {}
        section = 0
        with gzip.open(path, "rt", encoding="utf-8") as f:
            for line in f:
                line = line.rstrip("\n")
                if line == "#forms":
                    section = 1
                    continue
                p = line.split("\t")
                if section == 0 and len(p) >= 5:
                    self.entries[p[0]] = (p[1], p[2], int(p[3] or 0), int(p[4] or 0))
                elif section == 1 and len(p) >= 2:
                    self.forms[p[0]] = p[1]

    def _guess(self, w: str) -> str | None:
        for cand in ([w[:-3] + "y"] if w.endswith("ies") else []) + \
                    ([w[:-2], w[:-1]] if w.endswith("es") else []) + ([w[:-1]] if w.endswith("s") else []) + \
                    ([w[:-2], w[:-1], w[:-3]] if w.endswith("ed") else []) + \
                    ([w[:-3], w[:-3] + "e", w[:-4]] if w.endswith("ing") else []):
            if len(cand) >= 3 and cand in self.entries:
                return cand
        return None

    def lookup(self, word: str) -> dict | None:
        """查词：变形词（basins、attenuated）给出原形的释义和词频；查不到返回 None。"""
        w = clean_token(word).lower().strip("'-")
        if not w:
            return None
        e = self.entries.get(w)
        lemma = self.forms.get(w)
        if e and (not lemma or lemma not in self.entries or not INFLECTION_NOTE.search(e[1])):
            le = self.entries.get(lemma) if lemma else None
            rank = min(e[2], le[2]) if le and e[2] and le[2] else e[2]
            return {"word": w, "ipa": e[0], "zh": e[1], "rank": rank, "tags": e[3] | (le[3] if le else 0),
                    "lemma": lemma if lemma in self.entries else w}
        if not lemma or lemma not in self.entries:
            lemma = self._guess(w)
        if lemma:
            le = self.entries[lemma]
            return {"word": w, "ipa": e[0] if e else le[0], "zh": le[1], "rank": le[2], "tags": le[3], "lemma": lemma}
        return None


_dict: Dictionary | None = None
_glossary: list | None = None
_lock = threading.Lock()


def dictionary() -> Dictionary:
    global _dict
    with _lock:
        if _dict is None:
            _dict = Dictionary()
        return _dict


def glossary() -> list:
    """[{en, zh, note}]，内置水文气象术语表。"""
    global _glossary
    with _lock:
        if _glossary is None:
            _glossary = json.loads((RES / "glossary.json").read_text(encoding="utf-8"))["terms"]
        return _glossary


def user_state(events: list) -> tuple:
    """从事件里得到（已认识的词集合，个人术语 {小写术语: {zh, ipa}}）。events 为 [(type, data, ts)]，按时间排好。"""
    known: dict = {}
    personal: dict = {}
    for t, d, _ in events:
        if t == "doc.put" and d.get("coll") == "known":
            k = str(d.get("id", "")).strip().lower()
            if k:
                known[k] = not d.get("deleted") and bool((d.get("data") or {}).get("known", True))
        elif t == "term.upsert":
            term = str(d.get("term", "")).strip()
            if term:
                cur = personal.setdefault(term.lower(), {"term": term, "zh": "", "ipa": ""})
                for f in ("zh", "ipa"):
                    if d.get(f):
                        cur[f] = str(d[f])
    return {k for k, v in known.items() if v}, personal


def is_hard(info: dict, level: int) -> bool:
    threshold, easy_tags = LEVELS.get(level, LEVELS[2])
    return info["rank"] > threshold and not (info["tags"] & easy_tags)


class TermIndex:
    """多词术语的最长匹配。"""

    def __init__(self, personal: dict, use_glossary: bool = True):
        self.terms: dict = {}
        if use_glossary:
            for g in glossary():
                if not g.get("rel"):                 # 只是相关说法的别名不当译名用
                    self._add(g.get("en", ""), g.get("zh", ""), "", g.get("note", ""))
        for p in personal.values():
            self._add(p["term"], p.get("zh", ""), p.get("ipa", ""), "", personal=True)
        self.max_len = max((len(k) for k in self.terms), default=1)

    def _add(self, text: str, zh: str, ipa: str, note: str, personal: bool = False) -> None:
        toks = tuple(norm(t) for t in TOKEN_RE.findall(text))
        if not toks or not zh and not personal:
            return
        cur = self.terms.get(toks)
        if cur is None or personal:
            self.terms[toks] = {"text": text.strip(), "zh": zh or (cur or {}).get("zh", ""),
                                "ipa": ipa or (cur or {}).get("ipa", ""), "note": note, "personal": personal}

    def match(self, normed: list, i: int, joinable) -> tuple:
        """从第 i 个词开始的最长术语：(长度, 术语)；joinable(j) 表示第 j 和 j+1 个词之间只隔空格或连字符。"""
        top = min(self.max_len, MAX_TERM_WORDS, len(normed) - i)
        for n in range(top, 0, -1):
            if n > 1 and not all(joinable(j) for j in range(i, i + n - 1)):
                continue
            t = self.terms.get(tuple(normed[i:i + n]))
            if t:
                return n, t
        return 0, None


def term_is_hard(text: str, dic: Dictionary, level: int) -> bool:
    """术语里至少有一个词不简单（或词典里没有）才值得标注；basin、rainfall 这类基础词不标。"""
    for t in TOKEN_RE.findall(text):
        info = dic.lookup(t)
        if info is None or is_hard(info, level):
            return True
    return False


def term_ipa(text: str, dic: Dictionary) -> str:
    parts = []
    for t in TOKEN_RE.findall(text):
        e = dic.lookup(t)
        if not e or not e["ipa"]:
            return ""
        parts.append(e["ipa"])
    return " ".join(parts)


def _sentence_at(text: str, pos: int) -> str:
    start = max(text.rfind(". ", 0, pos), text.rfind("? ", 0, pos), text.rfind("! ", 0, pos))
    start = 0 if start < 0 else start + 2
    ends = [x for x in (text.find(". ", pos), text.find("? ", pos), text.find("! ", pos)) if x >= 0]
    end = min(ends) + 1 if ends else len(text)
    s = text[start:end].strip()
    return s if len(s) <= 400 else s[:400] + "…"


def tokenize(text: str) -> list:
    """[(原词, 起点, 终点, 是否句首)]。"""
    out = []
    for m in TOKEN_RE.finditer(text):
        before = text[:m.start()].rstrip()
        initial = not before or before[-1] in ".!?:;([\"“"
        out.append((m.group(0), m.start(), m.end(), initial))
    return out


def word_key(token: str, initial: bool, dic: Dictionary, level: int, known: set) -> dict | None:
    """单个词是否算“难词”：是的话返回词典信息（含原形 lemma）。"""
    raw = clean_token(token)
    if len(raw) < 4 or "'" in raw or raw.lower() in STOP or raw.lower() in EXTRA_STOP:
        return None
    if raw.isupper() or any(c.isdigit() for c in raw):
        return None                                   # 缩写、编号
    if raw[0].isupper() and not initial:
        return None                                   # 句中大写：人名、地名、机构
    info = dic.lookup(raw)
    if not info or not info["zh"]:
        return None
    if info["lemma"] in known or info["word"] in known:
        return None
    return info if is_hard(info, level) else None


def select(paras: list, events: list, level: int = 2, want_terms: bool = True, want_words: bool = True,
           max_items: int = 300) -> list:
    """论文段落 → 生词列表（按第一次出现的位置排序）。"""
    dic = dictionary()
    known, personal = user_state(events)
    index = TermIndex(personal) if want_terms else None
    found: dict = {}
    for p in paras:
        text = p.get("text", "")
        toks = tokenize(text)
        normed = [norm(t[0]) for t in toks]

        def joinable(j: int) -> bool:
            gap = text[toks[j][2]:toks[j + 1][1]]
            return gap.strip(" -‐–") == "" and len(gap) <= 3

        i = 0
        while i < len(toks):
            if index is not None:
                n, term = index.match(normed, i, joinable)
                if n:
                    key = term["text"].lower()
                    if key not in known and (term["personal"] or term_is_hard(term["text"], dic, level)):
                        surface = text[toks[i][1]:toks[i + n - 1][2]]
                        _record(found, key, "term", term["text"], term["zh"],
                                term["ipa"] or term_ipa(term["text"], dic), 0, surface, p, text, toks[i][1])
                    i += n
                    continue
            if want_words:
                info = word_key(toks[i][0], toks[i][3], dic, level, known)
                if info:
                    _record(found, info["lemma"], "word", info["lemma"], info["zh"], info["ipa"], info["rank"],
                            toks[i][0], p, text, toks[i][1])
            i += 1
    items = sorted(found.values(), key=lambda x: (x["first"], x["key"]))
    return items[:max_items]


def _record(found: dict, key: str, kind: str, text: str, zh: str, ipa: str, rank: int, surface: str, p: dict,
            ptext: str, pos: int) -> None:
    it = found.get(key)
    if it is None:
        found[key] = {"key": key, "kind": kind, "text": text, "zh": zh, "ipa": ipa, "rank": rank,
                      "forms": [surface], "count": 1, "first": int(p.get("i", 0)), "page": int(p.get("page", 0)),
                      "example": _sentence_at(ptext, pos)}
        return
    it["count"] += 1
    if surface not in it["forms"] and len(it["forms"]) < 8:
        it["forms"].append(surface)
