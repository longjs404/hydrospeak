"""生成离线英汉词典 dict_en_zh.tsv.gz（App 查词和 Hub 选生词共用）。

数据来源：
  * ECDICT（MIT 许可，https://github.com/skywind3000/ECDICT）：中文释义、考试标签、COCA/BNC 词频、词形变化；
  * CMUdict（BSD 许可，pip install cmudict）：美式发音，转换成国际音标。
用法：python tools/build_dictionary.py <ECDICT 目录或 ecdict.csv>

输出格式（UTF-8，gzip）：
  每行 word<TAB>美式音标<TAB>中文释义<TAB>词频排名<TAB>考试标签位
  一行 "#forms" 之后是词形变化：变形<TAB>原形
考试标签位：中考 1、高考 2、四级 4、六级 8、考研 16、托福 32、雅思 64、GRE 128。
"""
from __future__ import annotations

import csv
import gzip
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = [ROOT / "app" / "assets" / "content" / "dict_en_zh.tsv.gz",
       ROOT / "hub" / "hydrospeak_hub" / "resources" / "dict_en_zh.tsv.gz"]
TAG_BITS = {"zk": 1, "gk": 2, "cet4": 4, "cet6": 8, "ky": 16, "toefl": 32, "ielts": 64, "gre": 128}
WORD_RE = re.compile(r"^[a-z][a-z'-]*[a-z]$|^[a-z]$")

# ---------- CMUdict（ARPAbet）→ 美式国际音标 ----------
VOWELS = {"AA": "ɑ", "AE": "æ", "AH": "ʌ", "AO": "ɔ", "AW": "aʊ", "AY": "aɪ", "EH": "ɛ", "ER": "ɝ", "EY": "eɪ",
          "IH": "ɪ", "IY": "i", "OW": "oʊ", "OY": "ɔɪ", "UH": "ʊ", "UW": "u"}
CONS = {"B": "b", "CH": "tʃ", "D": "d", "DH": "ð", "F": "f", "G": "g", "HH": "h", "JH": "dʒ", "K": "k", "L": "l",
        "M": "m", "N": "n", "NG": "ŋ", "P": "p", "R": "r", "S": "s", "SH": "ʃ", "T": "t", "TH": "θ", "V": "v",
        "W": "w", "Y": "j", "Z": "z", "ZH": "ʒ"}
ONSETS2 = {("P", "R"), ("P", "L"), ("B", "R"), ("B", "L"), ("T", "R"), ("D", "R"), ("K", "R"), ("K", "L"),
           ("G", "R"), ("G", "L"), ("F", "R"), ("F", "L"), ("TH", "R"), ("SH", "R"), ("S", "P"), ("S", "T"),
           ("S", "K"), ("S", "M"), ("S", "N"), ("S", "L"), ("S", "W"), ("T", "W"), ("D", "W"), ("K", "W"),
           ("G", "W"), ("P", "Y"), ("B", "Y"), ("K", "Y"), ("M", "Y"), ("F", "Y"), ("V", "Y"), ("HH", "Y"),
           ("S", "F"), ("TH", "W")}
ONSETS3 = {("S", "P", "R"), ("S", "P", "L"), ("S", "T", "R"), ("S", "K", "R"), ("S", "K", "W"), ("S", "K", "Y"),
           ("S", "P", "Y")}


def _legal_onset(c: tuple) -> bool:
    if not c:
        return True
    if len(c) == 1:
        return c[0] != "NG"
    if len(c) == 2:
        return c in ONSETS2
    if len(c) == 3:
        return c in ONSETS3
    return False


def arpabet_to_ipa(phones: list) -> str:
    """["P","R","IH0","S","IH2",...] → "prɪˌsɪpɪˈteɪʃən"（重音符号放在音节开头，按最大声母原则切分）。"""
    sym: list = []          # (ipa, is_vowel, stress, arpabet)
    for p in phones:
        base, stress = (p[:-1], p[-1]) if p[-1].isdigit() else (p, "")
        if base in VOWELS:
            ipa = VOWELS[base]
            if base == "AH" and stress == "0":
                ipa = "ə"
            elif base == "ER" and stress == "0":
                ipa = "ɚ"
            sym.append((ipa, True, stress, base))
        else:
            sym.append((CONS.get(base, base.lower()), False, "", base))
    marks: dict = {}
    first_vowel = next((i for i, s in enumerate(sym) if s[1]), None)
    for i, s in enumerate(sym):
        if not s[1] or s[2] not in ("1", "2"):
            continue
        j = i
        while j > 0 and not sym[j - 1][1]:
            j -= 1
        cluster_start = j
        if i == first_vowel:
            start = 0
        else:
            start = i
            for k in range(cluster_start, i + 1):
                if _legal_onset(tuple(x[3] for x in sym[k:i])):
                    start = k
                    break
        marks[start] = "ˈ" if s[2] == "1" else "ˌ"
    out = []
    for i, s in enumerate(sym):
        if i in marks:
            out.append(marks[i])
        out.append(s[0])
    text = "".join(out)
    # 单音节词不标重音
    if sum(1 for s in sym if s[1]) == 1:
        text = text.replace("ˈ", "").replace("ˌ", "")
    return text


def ecdict_phonetic(p: str) -> str:
    """ECDICT 的音标多为英式旧写法；CMUdict 没有的词才用，尽量改成美式写法（启发式）。"""
    p = p.strip().strip("/[]").replace("\\", "")
    if not p:
        return ""
    p = p.replace("ә", "ə").replace("'", "ˈ").replace(",", "ˌ").replace("(:)", "").replace("(ː)", "")
    p = p.replace(":", "ː")
    for a, b in (("əː", "ɝ"), ("ɜː", "ɝ"), ("iː", "\x01"), ("uː", "\x02"), ("ɔː", "ɔ"), ("ɑː", "ɑ"),
                 ("ai", "aɪ"), ("ei", "eɪ"), ("au", "aʊ"), ("əu", "oʊ"), ("ou", "oʊ"), ("ɔi", "ɔɪ"), ("oi", "ɔɪ"),
                 ("ɒ", "ɑ")):
        p = p.replace(a, b)
    out = []
    for i, ch in enumerate(p):
        nxt = p[i + 1] if i + 1 < len(p) else ""
        if ch == "i":
            out.append("ɪ")
        elif ch == "u" and nxt != "ː":
            out.append("ʊ")
        elif ch == "e" and nxt != "ɪ":
            out.append("ɛ")
        else:
            out.append(ch)
    p = "".join(out).replace("\x01", "i").replace("\x02", "u").replace("ː", "")
    if p.endswith("ɪ"):                 # 词尾的 -y 读 /i/
        p = p[:-1] + "i"
    return p


# ---------- 中文释义 ----------
def short_gloss(translation: str, limit: int = 44) -> str:
    lines = [ln.strip() for ln in translation.replace("\\n", "\n").split("\n") if ln.strip()]
    main = [ln for ln in lines if not ln.startswith("[")] or lines[:1]
    parts = []
    for ln in main[:3]:
        m = re.match(r"^((?:[a-z]+\.\s*)+)?(.*)$", ln)
        pos, rest = (m.group(1) or "").strip(), (m.group(2) or "").strip()
        rest = re.sub(r"^\[[^\]]+\]\s*", "", rest)
        senses = [x.strip() for x in re.split(r"[,，;；]", rest) if x.strip()]
        if not senses:
            continue
        parts.append((pos + " " if pos else "") + "，".join(senses[:4]))
    text = re.sub(r"\s+", " ", "；".join(parts)).strip()
    if len(text) > limit:
        text = text[:limit].rstrip("，；; ") + "…"
    return text


def main(src: str) -> None:
    import cmudict

    path = Path(src)
    if path.is_dir():
        path = path / "ecdict.csv"
    cmu = cmudict.dict()
    zipf_words = []
    with gzip.open(ROOT / "hub" / "hydrospeak_hub" / "resources" / "en_zipf.tsv.gz", "rt", encoding="utf-8") as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) >= 2:
                try:
                    zipf_words.append((float(p[1]), p[0]))
                except ValueError:
                    pass
    zipf_rank = {w: i + 1 for i, (_, w) in enumerate(sorted(zipf_words, reverse=True))}
    glossary_words = set()
    for item in json.loads((ROOT / "app" / "assets" / "content" / "glossary.json").read_text(encoding="utf-8"))["terms"]:
        for alias in [item.get("en", "")] + list(item.get("aliases", []) or []):
            a = str(alias).strip().lower()
            if WORD_RE.match(a):
                glossary_words.add(a)

    entries: dict = {}
    forms: dict = {}
    with path.open(encoding="utf-8") as f:
        for row in csv.DictReader(f):
            w = row["word"]
            if not WORD_RE.match(w) or not row["translation"]:
                continue
            frq, bnc = int(row["frq"] or 0), int(row["bnc"] or 0)
            tags = sum(TAG_BITS.get(t, 0) for t in row["tag"].split())
            keep = (0 < frq <= 60000 or 0 < bnc <= 60000 or tags or row["collins"] or row["oxford"]
                    or w in zipf_rank or w in glossary_words)
            ex = row["exchange"]
            lemma = ""
            for part in ex.split("/"):
                if part.startswith("0:"):
                    lemma = part[2:]
            if lemma and lemma != w:
                forms.setdefault(w, lemma)            # 本身就是变形词（如 basins → basin）
            if not keep:
                continue
            gloss = short_gloss(row["translation"])
            if not gloss:
                continue
            if w in cmu:
                ipa = arpabet_to_ipa(cmu[w][0])
            else:
                ipa = ecdict_phonetic(row["phonetic"])
            rank = frq or bnc or zipf_rank.get(w, 0) or 99999
            entries[w] = (re.sub(r"\s+", "", ipa), gloss, rank, tags)
            for part in ex.split("/"):
                if len(part) > 2 and part[1] == ":" and part[0] in "pdi3rts":
                    for form in part[2:].split(","):
                        form = form.strip()
                        if WORD_RE.match(form) and form != w:
                            forms.setdefault(form, w)
    # 只保留指向词典里已有词条的变形（变形本身也可以是词条，例如 basins 有“流域”的释义）
    forms = {f: l for f, l in forms.items() if l in entries and f != l}
    lines = [f"{w}\t{ipa}\t{gloss}\t{rank}\t{tags}" for w, (ipa, gloss, rank, tags) in sorted(entries.items())]
    lines.append("#forms")
    lines += [f"{f}\t{l}" for f, l in sorted(forms.items())]
    data = ("\n".join(lines) + "\n").encode("utf-8")
    for out in OUT:
        out.parent.mkdir(parents=True, exist_ok=True)
        with gzip.GzipFile(filename="", mode="wb", fileobj=out.open("wb"), mtime=0) as g:
            g.write(data)
        print(f"{out.relative_to(ROOT)}: {len(entries)} 词条，{len(forms)} 个变形，{out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
