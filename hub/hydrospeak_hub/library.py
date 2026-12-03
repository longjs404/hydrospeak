"""EndNote 文献库服务：快照缓存、论文列表、要点笔记、正文段落、PDF 文件。对 EndNote 只读。

库文件有改动（大小或修改时间变化）时自动重新读取；读取方式沿用 LitDesk：先做一致性快照，再只读打开快照。
"""
from __future__ import annotations

import fnmatch
import hashlib
import json
import os
import re
import threading
import time
from collections import Counter
from pathlib import Path

from . import endnote_reader as reader
from . import mdnotes, pdftext

TEXT_CACHE_VERSION = "t2"
# 笔记栏目的展示顺序：摘要（原文翻译）和我的总结排在最前面
SECTION_ORDER = ["abstract", "summary", "question", "highlight", "overview", "novelty", "limits", "background", "aim",
                 "results", "discussion", "conclusion", "area", "data", "method", "data_method", "figures", "extra",
                 "other"]
SENT_END_RE = re.compile(r"[.?!:;)\]”’\"']\s*$")
HEADING_RE = re.compile(r"^(?:\d+(?:\.\d+)*\.?\s+)?[A-Z][A-Za-z0-9 ,:&/\-–()']{1,78}$")
NUMBERED_HEADING_RE = re.compile(r"^\d+(?:\.\d+)*\.?\s+\S")


class LibraryError(Exception):
    pass


def _paper_files(pdf_root: Path | None, attachments: list, md_patterns: list) -> tuple:
    pdfs, mds = [], []
    for rel, _pos in sorted(attachments, key=lambda a: a[1]):
        p = reader.resolve_attachment(pdf_root, rel) if pdf_root else None
        if p is None or not p.is_file():
            continue
        if p.suffix.lower() == ".pdf":
            pdfs.append(p)
        elif p.suffix.lower() == ".md":
            mds.append(p)
    md = None
    for pat in md_patterns or ["markdown.md", "*.md"]:
        md = next((p for p in mds if fnmatch.fnmatch(p.name.lower(), pat.lower())), None)
        if md:
            break
    return (pdfs[0] if pdfs else None), md


def _is_heading(text: str) -> bool:
    t = text.strip()
    if len(t) > 80 or SENT_END_RE.search(t) and not NUMBERED_HEADING_RE.match(t):
        return False
    if NUMBERED_HEADING_RE.match(t) and len(t.split()) <= 10:
        return True
    words = t.split()
    return 1 <= len(words) <= 8 and bool(HEADING_RE.match(t)) and t.lower() not in {"and", "or"}


def tidy_paragraphs(paras: list) -> list:
    """把 PDF 抽出的段落整理成适合阅读的样子：去掉页眉页脚，合并跨栏、跨页断开的段落，标出小标题。"""
    if not paras:
        return []
    short = Counter(p["text"].strip() for p in paras if len(p["text"]) < 120)
    pages_of: dict = {}
    for p in paras:
        if len(p["text"]) < 120:
            pages_of.setdefault(p["text"].strip(), set()).add(p["page"])
    repeated = {t for t, n in short.items() if n >= 3 and len(pages_of.get(t, ())) >= 3}
    out: list = []
    for p in paras:
        text = re.sub(r"\s+", " ", p["text"]).strip()
        if not text or text in repeated:
            continue
        if re.fullmatch(r"(?:page\s*)?\d+(?:\s*of\s*\d+)?", text, re.I):
            continue
        heading = _is_heading(text)
        if out and not heading and out[-1]["kind"] == "p" and not SENT_END_RE.search(out[-1]["text"]) \
                and (text[:1].islower() or text[:1] in ",;)" or len(out[-1]["text"]) < 40):
            out[-1]["text"] = (out[-1]["text"] + " " + text).strip()
            continue
        if not heading and len(text) < 25:
            continue                                         # 图中的零散文字、单位等
        out.append({"page": p["page"], "text": text, "kind": "h" if heading else "p"})
    for i, p in enumerate(out):
        p["i"] = i
    return out


class Library:
    def __init__(self, lib_cfg: dict, cache_dir: Path):
        self.cfg = lib_cfg
        self.cache = Path(cache_dir)
        self.cache.mkdir(parents=True, exist_ok=True)
        self.lock = threading.RLock()
        self.records: dict = {}
        self.files: dict = {}
        self.pdf_root: Path | None = None
        self._sig = None
        self._checked = 0.0
        self.status: dict = {"state": "empty", "message": "尚未读取文献库"}

    # ---------- 读取与缓存 ----------
    def enl_path(self) -> Path:
        return Path(self.cfg.get("enl_path") or "")

    def refresh(self, force: bool = False) -> dict:
        with self.lock:
            enl = self.enl_path()
            if not str(enl) or not enl.is_file():
                self.status = {"state": "error", "message": f"找不到 EndNote 文献库：{enl}。请在 Hub 窗口里选择 .enl 文件。"}
                raise LibraryError(self.status["message"])
            st = enl.stat()
            sig = (str(enl), st.st_size, st.st_mtime_ns)
            if not force and sig == self._sig and self.records:
                return self.status
            snap = self.cache / "snapshot.enl"
            try:
                info = reader.take_snapshot(enl, snap)
                con = reader.open_snapshot(snap)
                try:
                    data = reader.read_library(con, self.cfg.get("readnum_field") or "custom_3",
                                               self.cfg.get("label_field") or "label",
                                               self.cfg.get("notes_field") or "notes")
                finally:
                    con.close()
            except reader.EndNoteError as e:
                self.status = {"state": "error", "message": str(e)}
                raise LibraryError(str(e)) from e
            data_dir = reader.data_dir_for(enl, self.cfg.get("data_dir") or "")
            self.pdf_root = data_dir / "PDF"
            self.records = {rid: rec for rid, rec in data["records"].items() if not rec.trashed}
            patterns = self.cfg.get("md_patterns") or ["markdown.md", "*.md"]
            self.files = {rid: _paper_files(self.pdf_root, rec.attachments, patterns) for rid, rec in self.records.items()}
            self._sig = sig
            self.status = {"state": "ok", "enl_path": str(enl), "records": len(self.records),
                           "with_pdf": sum(1 for f in self.files.values() if f[0]),
                           "with_md": sum(1 for f in self.files.values() if f[1]),
                           "method": info["method"], "loaded_at": int(time.time())}
            return self.status

    def ensure(self) -> None:
        """每次请求前调用：最多每 3 秒看一次库文件是否有改动。"""
        now = time.monotonic()
        if self.records and now - self._checked < 3:
            return
        self._checked = now
        self.refresh()

    def _get(self, rid: int):
        self.ensure()
        rec = self.records.get(int(rid))
        if rec is None:
            raise KeyError(rid)
        return rec

    # ---------- 对外接口 ----------
    def papers(self) -> list:
        self.ensure()
        out = []
        for rid, rec in self.records.items():
            num, note = reader.parse_readnum(rec.readnum_raw)
            pdf, md = self.files.get(rid, (None, None))
            out.append({"id": rid, "readnum": num, "readnum_note": note, "title": rec.title,
                        "authors": rec.authors[:3], "n_authors": len(rec.authors), "year": rec.year,
                        "journal": rec.journal, "doi": rec.doi, "label": rec.label, "has_pdf": pdf is not None,
                        "has_md": md is not None, "has_abstract": bool(rec.abstract), "added_at": rec.added_at})
        out.sort(key=lambda p: (p["readnum"] is None, -(p["readnum"] or 0), -(p["added_at"] or 0), p["id"]))
        return out

    def paper(self, rid: int) -> dict:
        rec = self._get(rid)
        num, note = reader.parse_readnum(rec.readnum_raw)
        pdf, md = self.files.get(rec.enl_id, (None, None))
        notes, md_format = [], ""
        if md is not None:
            try:
                doc = mdnotes.parse(mdnotes.read_file(md))
                md_format = doc.format
                merged: dict = {}
                for ch in doc.chunks:
                    merged.setdefault(ch.section, []).append(ch.text)
                order = {s: i for i, s in enumerate(SECTION_ORDER)}
                notes = [{"section": s, "name": mdnotes.SECTION_NAMES.get(s, s), "text": "\n\n".join(parts)}
                         for s, parts in sorted(merged.items(), key=lambda kv: order.get(kv[0], 99))]
            except OSError:
                notes = []
        return {"id": rec.enl_id, "readnum": num, "readnum_note": note, "title": rec.title, "authors": rec.authors,
                "year": rec.year, "journal": rec.journal, "volume": rec.volume, "issue": rec.issue, "pages": rec.pages,
                "doi": rec.doi, "label": rec.label, "keywords": rec.keywords, "abstract": rec.abstract,
                "has_pdf": pdf is not None, "has_md": md is not None, "md_format": md_format, "notes": notes}

    def pdf_file(self, rid: int) -> Path:
        rec = self._get(rid)
        pdf, _ = self.files.get(rec.enl_id, (None, None))
        if pdf is None:
            raise LibraryError("这篇文献没有可用的 PDF 附件")
        return pdf

    def paper_text(self, rid: int) -> dict:
        pdf = self.pdf_file(rid)
        st = pdf.stat()
        key = hashlib.sha1(f"{pdf}|{st.st_size}|{st.st_mtime_ns}|{TEXT_CACHE_VERSION}".encode("utf-8")).hexdigest()[:16]
        path = self.cache / "text" / f"{int(rid)}-{key}.json"
        if path.is_file():
            try:
                return json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                pass
        raw = pdftext.paragraphs(pdf)
        res = {"id": int(rid), "status": raw["status"], "pages": raw["pages"], "error": raw.get("error", ""),
               "truncated_at_references": raw["truncated_at_references"], "paras": tidy_paragraphs(raw["paras"])}
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(res, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, path)
        return res

    def docs_for_mining(self) -> list:
        """术语扫描用：[(id, 标题, 摘要)]，按 ReadNum 新到旧。"""
        self.ensure()
        out = []
        for p in self.papers():
            rec = self.records[p["id"]]
            out.append((p["id"], rec.title, rec.abstract, p["has_pdf"]))
        return out
