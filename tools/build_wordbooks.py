"""生成应用内置的单词本 app/assets/content/wordbooks.json。

来源：tools/wordbooks/*.txt（手写的词条），每个文件一本：
  # id: hydromet-core          单词本 id（学习进度按词记，不按本记，所以改 id 不丢进度）
  # title: 水文气象核心词汇      中文名
  # en: Hydrometeorology core  英文名
  # desc: …                    一句话介绍
  # default: true              开箱默认在学的那本（只能有一本）
  ## 单元名
  词 | 词性 | 中文释义 | 搭配1; 搭配2 | 英文例句 | 例句中文 | 用法提示（可省）

音标取自离线词典（与 App、Hub 同一份 dict_en_zh.tsv.gz，美式）；词组逐词拼接，有一个词查不到就留空。
检查：每句例句都要用到它的词（允许 -s、-ed、-ing 等变形，词组允许中间插入宾语），同一本里不重复。
用法：python tools/build_wordbooks.py
"""
from __future__ import annotations

import gzip
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "tools" / "wordbooks"
OUT = ROOT / "app" / "assets" / "content" / "wordbooks.json"
DICT = ROOT / "app" / "assets" / "content" / "dict_en_zh.tsv.gz"
ORDER = ["hydromet-core", "academic-writing", "ai-data"]
TOKEN = re.compile(r"[A-Za-z][A-Za-z']*")


def load_dict() -> dict:
    out = {}
    with gzip.open(DICT, "rt", encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if line == "#forms":
                break
            p = line.split("\t")
            if len(p) >= 5:
                out[p[0]] = p[1]
    return out


# 词典里没有的词（多为专业词和复合词），手工补美式音标，写法和词典一致
IPA_EXTRA = {
    "precipitable": "prɪˈsɪpɪtəbəl", "anticyclone": "ˌæntiˈsaɪkloʊn", "budyko": "bʊˈdikoʊ",
    "stomatal": "ˈstoʊmətəl", "longwave": "ˈlɔŋˌweɪv", "baseflow": "ˈbeɪsˌfloʊ", "gauging": "ˈgeɪdʒɪŋ",
    "ungauged": "ʌnˈgeɪdʒd", "vadose": "ˈveɪdoʊs", "core": "kɔr", "firn": "fɪrn", "pole": "poʊl",
    "asian": "ˈeɪʒən", "thermokarst": "ˈθɝmoʊˌkɑrst", "in situ": "ɪn ˈsaɪtu", "undercatch": "ˈʌndɚˌkætʃ",
    "grace": "greɪs", "parameterization": "pəˌræmətərəˈzeɪʃən", "downscaling": "ˈdaʊnˌskeɪlɪŋ",
    "hindcast": "ˈhaɪndˌkæst", "nowcasting": "ˈnaʊˌkæstɪŋ", "equifinality": "ˌikwəfaɪˈnæləti",
    "nash": "næʃ", "sutcliffe": "ˈsʌtklɪf", "kling": "klɪŋ", "gupta": "ˈgʊptə", "quantile": "ˈkwɑntaɪl",
    "co-author": "koʊˈɔθɚ", "overfitting": "ˌoʊvɚˈfɪtɪŋ", "underfitting": "ˌʌndɚˈfɪtɪŋ",
    "hyperparameter": "ˈhaɪpɚpəˌræmətɚ", "convolutional": "ˌkɑnvəˈluʃənəl",
    "backpropagation": "ˌbækˌprɑpəˈgeɪʃən", "preprocessing": "priˈprɑsɛsɪŋ", "explainable": "ɪkˈspleɪnəbəl",
    "pretrained": "priˈtreɪnd", "monte": "ˈmɑnti", "el niño": "ɛl ˈninjoʊ", "cyclone": "ˈsaɪkloʊn",
}


def ipa_of(head: str, d: dict) -> str:
    """词组逐词拼接；缩写（全大写、带数字）不给音标。"""
    whole = IPA_EXTRA.get(head.lower())
    if whole:
        return whole
    if any(c.isdigit() for c in head) or head.isupper():
        return ""
    parts = []
    for tok in re.split(r"[\s\-]+", head):
        if not tok:
            continue
        if tok.isupper() and len(tok) > 1 and tok.lower() not in IPA_EXTRA:
            return ""
        ipa = IPA_EXTRA.get(tok.lower()) or d.get(tok.lower())
        if not ipa:
            return ""
        parts.append(ipa)
    return " ".join(parts)


IRREGULAR = {
    "drive": ["drove", "driven"], "rise": ["rose", "risen"], "fall": ["fell", "fallen"], "show": ["showed", "shown"],
    "grow": ["grew", "grown"], "take": ["took", "taken"], "give": ["gave", "given"], "bring": ["brought"],
    "lead": ["led"], "find": ["found"], "hold": ["held"], "run": ["ran"], "begin": ["began", "begun"],
    "freeze": ["froze", "frozen"], "write": ["wrote", "written"], "make": ["made"], "keep": ["kept"],
    "leave": ["left"], "see": ["saw", "seen"], "become": ["became"], "choose": ["chose", "chosen"],
    "undergo": ["underwent", "undergone"], "outweigh": ["outweighed"], "shed": ["shed"], "set": ["set"],
    "spread": ["spread"], "split": ["split"], "feed": ["fed"], "meet": ["met"], "build": ["built"],
}


def inflections(word: str) -> set:
    """一个英文词的常见变形（与 app/lib/core/wordbooks.dart 的 wordForms 一致）。"""
    w = word.lower()
    out = {w, w + "s", w + "es", w + "ed", w + "d", w + "ing", *IRREGULAR.get(w, [])}
    if w.endswith("y") and len(w) > 2 and w[-2] not in "aeiou":
        out |= {w[:-1] + "ies", w[:-1] + "ied"}
    if w.endswith("e"):
        out |= {w[:-1] + "ing", w[:-1] + "ed"}
    if len(w) >= 3 and w[-1] not in "aeiouwxy" and w[-2] in "aeiou" and w[-3] not in "aeiou":
        out |= {w + w[-1] + "ed", w + w[-1] + "ing"}
    return out


def matches(head: str, example: str) -> bool:
    words = [t for t in re.split(r"[\s]+", head.lower()) if t]
    text = example.lower()
    if len(words) == 1:
        alts = inflections(words[0])
        return any(re.search(r"(?<![a-z])" + re.escape(a) + r"(?![a-z])", text) for a in alts)
    # 词组：第一个词和最后一个词可以变形；连续出现，或者按顺序出现（中间插宾语，如 attribute A to B）
    first, last = inflections(words[0]), inflections(words[-1])
    mid = [re.escape(x) for x in words[1:-1]]
    for a in first:
        for b in last:
            seq = [re.escape(a), *mid, re.escape(b)]
            if re.search(r"(?<![a-z])" + r"\s+".join(seq) + r"(?![a-z])", text):
                return True
            if re.search(r"(?<![a-z])" + r"(?![a-z]).*?(?<![a-z])".join(seq) + r"(?![a-z])", text):
                return True
    return False


def parse(path: Path, d: dict) -> dict:
    meta: dict = {}
    units: list = []
    words: list = []
    seen: set = set()
    errors: list = []
    for n, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line:
            continue
        if line.startswith("## "):
            units.append(line[3:].strip())
            continue
        if line.startswith("# "):
            k, _, v = line[2:].partition(":")
            meta[k.strip()] = v.strip()
            continue
        p = [x.strip() for x in re.split(r"\s*\|\s*", line)]
        if len(p) not in (6, 7):
            errors.append(f"{path.name}:{n} 应有 6 或 7 栏，实际 {len(p)} 栏")
            continue
        head, pos, zh, col, ex, ex_zh = p[:6]
        note = p[6] if len(p) == 7 else ""
        key = head.lower()
        if not units:
            errors.append(f"{path.name}:{n} 词条前面缺少 ## 单元名")
        if key in seen:
            errors.append(f"{path.name}:{n} 重复的词：{head}")
        seen.add(key)
        if not (head and zh and ex and ex_zh):
            errors.append(f"{path.name}:{n} 词、释义、例句、例句中文都不能空")
        if not matches(head, ex):
            errors.append(f"{path.name}:{n} 例句没用到“{head}”：{ex}")
        if not ex.rstrip().endswith((".", "?", "!")):
            errors.append(f"{path.name}:{n} 例句要以句号、问号或叹号结尾：{ex}")
        item = {"w": head, "pos": pos, "zh": zh, "ipa": ipa_of(head, d), "ex": ex, "exZh": ex_zh,
                "u": len(units) - 1}
        cols = [c.strip() for c in col.split(";") if c.strip()]
        if cols:
            item["col"] = cols
        if note:
            item["note"] = note
        words.append(item)
    if errors:
        raise SystemExit("\n".join(errors))
    for k in ("id", "title", "en", "desc"):
        if not meta.get(k):
            raise SystemExit(f"{path.name} 缺少 # {k}:")
    return {"id": meta["id"], "title": meta["title"], "en": meta["en"], "desc": meta["desc"],
            "default": meta.get("default", "false").lower() == "true", "units": units, "words": words}


def main() -> int:
    d = load_dict()
    books = [parse(p, d) for p in sorted(SRC.glob("*.txt"))]
    books.sort(key=lambda b: ORDER.index(b["id"]) if b["id"] in ORDER else len(ORDER))
    defaults = [b["id"] for b in books if b["default"]]
    if len(defaults) != 1:
        raise SystemExit(f"必须正好有一本 default: true，现在是 {defaults}")
    OUT.write_text(json.dumps({"version": 1, "books": books}, ensure_ascii=False, separators=(",", ":")),
                   encoding="utf-8")
    for b in books:
        no_ipa = [w["w"] for w in b["words"] if not w["ipa"]]
        print(f"{b['id']}: {len(b['words'])} 词，{len(b['units'])} 单元；没有音标 {len(no_ipa)} 个：{', '.join(no_ipa[:30])}")
    print(f"写入 {OUT.relative_to(ROOT)}（{OUT.stat().st_size // 1024} KB）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
