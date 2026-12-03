"""解析文献要点 Markdown（markdown.md）。源自 LitDesk（litdesk/text/mdnotes.py）。

同时支持两种格式：
  * 早期手写模板：Main Info / Summary / Research Objective(s) / Method(s) / Evaluation / Conclusion / ...
  * 当前 AI 整理格式：文章基本信息 / 科学问题 / 摘要 / Highlight / 研究亮点 / 研究不足 / 结果 / 讨论 / 数据和方法 / ...
按标题切成带“栏目键 + 标题路径 + 行号范围”的片段，供检索、对照和来源定位使用。
模板提示语、pass 占位、[toc]、分隔线、图片行不进入索引。
"""
from __future__ import annotations

import difflib
import re
import unicodedata
from dataclasses import dataclass, field

FENCE_RE = re.compile(r"^\s{0,3}(`{3,}|~{3,})")
HEADING_RE = re.compile(r"^(#{1,6})[ \t]+(.*?)[ \t]*#*[ \t]*$")
HINT_RE = re.compile(r"^\s*([*_])(?!\1)(.+?)(?<!\1)\1\s*$")
PLACEHOLDER_RE = re.compile(r"^\s*(?:[-*+]|\d+[.)、])?\s*(?:pass|none|n/?a|无|暂无|x|-|—)?\s*$", re.I)
IMAGE_RE = re.compile(r"^\s*(?:[-*+]\s*)?!\[[^\]]*\]\([^)]*\)\s*$")
SKIP_LINE_RE = re.compile(r"^\s*(\[toc\]|-{3,}|\*{3,}|_{3,}|<!--.*-->|\*（早期笔记未记录）\*)\s*$", re.I)
TAIL_NOTE_RE = re.compile(r"^\*\*(补充说明|备注)\*\*")
CONVERTED_MARK = "md-format-converter"
KNOWN_HINTS = [
    "写完笔记之后最后填，概述文章的内容，以后查阅笔记的时候先看这一段。", "作者的研究目标是什么？",
    "研究的背景以及问题陈述：作者需要解决的问题是什么？", "作者解决问题的方法/算法是什么？",
    "作者如何评估自己的方法？", "作者给出了哪些结论？", "一些有意思的图",
    "不在以上列表中，但需要特别记录的笔记。", "列出相关性高的文献，以便之后可以继续track下去。",
    "早期笔记的 Summary，为阅读时自己写的概述",
]

# 栏目键 → 显示名
SECTION_NAMES = {
    "basic": "基本信息", "question": "科学问题", "abstract": "摘要（原文翻译）", "summary": "我的总结",
    "highlight": "要点", "overview": "文章总结",
    "novelty": "研究亮点", "limits": "研究不足", "background": "研究背景", "aim": "研究目的", "results": "结果",
    "discussion": "讨论", "conclusion": "结论", "figures": "图表", "area": "研究区域", "data": "数据",
    "method": "方法", "data_method": "数据和方法", "refs": "参考文献", "extra": "补充说明", "other": "其它",
}
# (规整后标题的正则, 栏目键)；两种格式的标题都在这里
HEADING_MAP = [
    (r"文章基本信息|基本信息|main info", "basic"),
    (r"科学问题|scientific questions?", "question"),
    (r"摘要|abstract", "abstract"),                 # 原文摘要（当前格式里是翻译）
    (r"summary|我的总结", "summary"),               # 自己写的总结，和摘要不是一回事
    (r"highlights?|key points?|要点", "highlight"),
    (r"文章总结|广泛认可的观点|广泛认可的方法", "overview"),
    (r"研究亮点|创新点", "novelty"),
    (r"研究不足|局限性?|limitations?", "limits"),
    (r"研究背景与目的|研究背景|background( problem statement)?|problem statement|前言|引言|introduction", "background"),
    (r"研究目的|research objectives?|objectives?", "aim"),
    (r"结果|results?|evaluation|main", "results"),
    (r"讨论|discussions?", "discussion"),
    (r"结论.*|conclusions?", "conclusion"),
    (r"图表|figures?", "figures"),
    (r"研究区域介绍|研究区域?|study area", "area"),
    (r"数据介绍|数据|data", "data"),
    (r"方法介绍|方法|研究方法|methods?|methodology", "method"),
    (r"数据和方法|数据与方法", "data_method"),
    (r"参考文献|references?", "refs"),
    (r"补充说明|备注|notes?|早期笔记 notes", "extra"),
]
EARLY_KEYS = {"main info", "summary", "research objectives", "research objective", "background problem statement",
              "methods", "method", "evaluation", "conclusion", "figure", "notes", "references"}
CURRENT_KEYS = {"文章基本信息", "科学问题", "摘要", "文章总结", "研究亮点", "研究不足", "研究背景与目的", "结果", "讨论",
                "图表", "数据和方法"}


@dataclass
class MdChunk:
    section: str
    heading: str
    line_start: int
    line_end: int
    text: str


@dataclass
class MdDoc:
    format: str = "unknown"          # early | current | converted | unknown
    kind: str = "md_ai"              # md_ai（AI 整理）| md_note（手写笔记）
    paper_num: int | None = None
    title: str = ""
    doi: str = ""
    chunks: list = field(default_factory=list)
    n_images: int = 0


def norm_heading(h: str) -> str:
    s = unicodedata.normalize("NFKC", h).lower()
    s = re.sub(r"\(optional\)", "", s)
    s = re.sub(r"\(s\)", "s", s)
    s = re.sub(r"^\d+[.)、]\s*", "", s.strip())
    return re.sub(r"[^0-9a-z一-鿿]+", " ", s).strip()


def section_of(heading: str) -> str | None:
    key = norm_heading(heading)
    for pat, sec in HEADING_MAP:
        if re.fullmatch(pat, key):
            return sec
    return None


def is_template_hint(line: str) -> bool:
    m = HINT_RE.match(line)
    if not m:
        return False
    body = m.group(2).strip().strip("（）()")
    if any(h in body or difflib.SequenceMatcher(None, body[:60], h[:60]).ratio() >= 0.75 for h in KNOWN_HINTS):
        return True
    return False


def _split_long(lines: list, start: int, max_chars: int) -> list:
    """把一段正文按空行/列表项切成不超过 max_chars 的片段，返回 [(起始行号, 结束行号, 文本)]。"""
    out, buf, buf_start, size = [], [], None, 0

    def flush(end):
        nonlocal buf, buf_start, size
        text = "\n".join(buf).strip()
        if text:
            out.append((buf_start, end, text))
        buf, buf_start, size = [], None, 0

    for i, ln in enumerate(lines):
        no = start + i
        boundary = not ln.strip() or re.match(r"^\s{0,3}(?:[-*+]|\d+[.)、])\s+", ln)
        if buf and (size + len(ln) > max_chars and boundary or TAIL_NOTE_RE.match(ln)):
            flush(no - 1)
        if buf and size > max_chars * 1.6:            # 没有自然断点的超长段落也强制切开
            flush(no - 1)
        if not ln.strip() and not buf:
            continue
        if buf_start is None:
            buf_start = no
        buf.append(ln)
        size += len(ln) + 1
    flush(start + len(lines) - 1)
    return out


def parse(text: str, max_chars: int = 900) -> MdDoc:
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    if text.startswith("﻿"):
        text = text[1:]
    lines = text.split("\n")
    doc = MdDoc()

    # 逐行扫描，按标题切块
    blocks = []          # [路径(标题列表), 栏目键, 起始行号, [行]]
    stack: list = []     # [(级别, 标题, 栏目键)]
    fence = None
    cur = None
    for no, ln in enumerate(lines, 1):
        m = FENCE_RE.match(ln)
        if m:
            fence = None if fence and m.group(1)[0] == fence else (fence or m.group(1)[0])
        hm = HEADING_RE.match(ln) if fence is None and not m else None
        if hm:
            level, title = len(hm.group(1)), hm.group(2).strip()
            while stack and stack[-1][0] >= level:
                stack.pop()
            sec = section_of(title) or (stack[-1][2] if stack else "other")
            stack.append((level, title, sec))
            cur = [[s[1] for s in stack], sec, no + 1, []]
            blocks.append(cur)
        elif cur is not None:
            cur[3].append(ln)

    top = [norm_heading(b[0][0]) for b in blocks if len(b[0]) == 1]
    early = sum(k in EARLY_KEYS for k in top)
    current = sum(k in CURRENT_KEYS or k.startswith("结论") for k in top)
    if CONVERTED_MARK in text:
        doc.format, doc.kind = "converted", "md_note"
    elif current >= 3 and current >= early:
        doc.format, doc.kind = "current", "md_ai"
    elif "main info" in top or early >= 3:
        doc.format, doc.kind = "early", "md_note"

    m = re.search(r"^#\s*paper\s*num\s*[:：]?\s*(\d+)", text, re.I | re.M)
    doc.paper_num = int(m.group(1)) if m else None
    m = re.search(r"\*\*\s*(?:标题|title)\s*[:：]?\s*\*\*\s*[:：]?\s*(.+)", text, re.I)
    if m:
        doc.title = re.sub(r"[（(][^（）()]*[一-鿿][^（）()]*[）)]\s*$", "", m.group(1)).strip()
    m = re.search(r"\*\*\s*DOI\s*\*\*\s*[:：]?\s*(?:https?://(?:dx\.)?doi\.org/)?(10\.\d{4,9}/[^\s|）)]+)", text, re.I)
    if m:
        doc.doi = m.group(1).lower().rstrip(".,;")

    for path, sec, start, body in blocks:
        if norm_heading(path[0]).startswith("paper num"):
            continue                                  # 编号标题下只有 AI 的开场白，不入索引
        kept, first = [], True
        for i, ln in enumerate(body):
            if IMAGE_RE.match(ln):
                doc.n_images += 1
                kept.append("")
                continue
            if SKIP_LINE_RE.match(ln):
                kept.append("")
                continue
            if first and ln.strip():
                first = False
                if is_template_hint(ln):
                    kept.append("")
                    continue
            kept.append(ln)
        if all(PLACEHOLDER_RE.match(ln) for ln in kept):
            continue
        heading = " > ".join(path)
        for a, b, chunk in _split_long(kept, start, max_chars):
            # “**补充说明**：…”这类结尾段落单独归到补充说明
            sec2 = "extra" if TAIL_NOTE_RE.match(chunk) else sec
            doc.chunks.append(MdChunk(sec2, heading, a, b, chunk))
    if not blocks and text.strip():                   # 没有任何标题的 md：整体按段落切
        for a, b, chunk in _split_long(lines, 1, max_chars):
            doc.chunks.append(MdChunk("other", "", a, b, chunk))
    return doc


def read_file(path) -> str:
    raw = open(path, "rb").read()
    if raw.startswith(b"\xef\xbb\xbf"):
        raw = raw[3:]
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("gb18030")
