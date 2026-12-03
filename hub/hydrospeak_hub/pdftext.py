"""PDF 正文抽取（PyMuPDF）。源自 LitDesk（litdesk/text/pdf.py）。

能力范围：抽取带文本层的 PDF 的文字，按页切片，来源可定位到页码。
限制：扫描件（无文本层）不做 OCR，会标记为 no_text_layer；公式、表格、双栏排版的阅读顺序可能有误；
      “参考文献”标题之后的内容不进入索引（按标题行启发式判断，可能偶有误判）。
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field

REF_HEAD_RE = re.compile(r"^\s*(references|bibliography|literature cited|参考文献|references and notes)\s*$", re.I)


@dataclass
class PdfChunk:
    page: int
    text: str


@dataclass
class PdfDoc:
    status: str = "ok"               # ok | no_text_layer | unreadable
    n_pages: int = 0
    n_chars: int = 0
    truncated_at_references: bool = False
    error: str = ""
    chunks: list = field(default_factory=list)


def _import():
    try:
        import pymupdf  # type: ignore
        return pymupdf
    except ImportError:
        import fitz  # type: ignore  # PyMuPDF 旧版本的模块名
        return fitz


def _clean(s: str) -> str:
    s = s.replace("­", "")
    s = re.sub(r"(\w)-\n(\w)", r"\1\2", s)            # 行尾连字符断词
    s = re.sub(r"[ \t]*\n[ \t]*", " ", s)
    return re.sub(r"[ \t]{2,}", " ", s).strip()


def extract(path, max_chars: int = 1200, max_pages: int = 400) -> PdfDoc:
    doc = PdfDoc()
    try:
        mu = _import()
        pdf = mu.open(str(path))
    except Exception as e:
        doc.status, doc.error = "unreadable", f"{type(e).__name__}: {e}"
        return doc
    try:
        if getattr(pdf, "needs_pass", False):
            doc.status, doc.error = "unreadable", "PDF 已加密"
            return doc
        doc.n_pages = pdf.page_count
        stop = False
        for pno in range(min(pdf.page_count, max_pages)):
            try:
                blocks = pdf[pno].get_text("blocks", sort=True)
            except Exception as e:
                doc.error = f"第 {pno + 1} 页读取失败：{e}"
                continue
            buf, size = [], 0
            for b in blocks:
                if len(b) >= 7 and b[6] != 0:          # 非文本块
                    continue
                raw = b[4] if len(b) > 4 else ""
                if REF_HEAD_RE.match(raw.strip()) and pno >= pdf.page_count * 0.4:
                    stop = doc.truncated_at_references = True
                    break
                t = _clean(raw)
                if len(t) < 3:
                    continue
                if buf and size + len(t) > max_chars:
                    doc.chunks.append(PdfChunk(pno + 1, "\n".join(buf)))
                    buf, size = [], 0
                buf.append(t)
                size += len(t) + 1
            if buf:
                doc.chunks.append(PdfChunk(pno + 1, "\n".join(buf)))
            if stop:
                break
    finally:
        pdf.close()
    doc.n_chars = sum(len(c.text) for c in doc.chunks)
    if doc.n_pages and doc.n_chars < 200:
        doc.status, doc.chunks = "no_text_layer", []
    return doc


def edge_text(path, head_pages: int = 2, tail_pages: int = 2) -> tuple:
    """返回 (前几页文字, 后几页文字)，用于识别通讯作者等只出现在首尾页的信息。读不了返回 ("", "")。"""
    try:
        pdf = _import().open(str(path))
    except Exception:
        return "", ""
    try:
        if getattr(pdf, "needs_pass", False):
            return "", ""
        n = pdf.page_count
        get = lambda i: pdf[i].get_text("text") or ""
        head = "\n".join(get(i) for i in range(min(head_pages, n)))
        tail = "\n".join(get(i) for i in range(max(head_pages, n - tail_pages), n))
        return head, tail
    except Exception:
        return "", ""
    finally:
        pdf.close()


def paragraphs(path, max_pages: int = 300, max_paras: int = 1500) -> dict:
    """按段落抽取全文（阅读与逐段翻译用）。返回 {status, pages, paras: [{page, text}], truncated_at_references}。"""
    out = {"status": "ok", "pages": 0, "paras": [], "truncated_at_references": False, "error": ""}
    try:
        pdf = _import().open(str(path))
    except Exception as e:
        out.update(status="unreadable", error=f"{type(e).__name__}: {e}")
        return out
    try:
        if getattr(pdf, "needs_pass", False):
            out.update(status="unreadable", error="PDF 已加密")
            return out
        out["pages"] = pdf.page_count
        for pno in range(min(pdf.page_count, max_pages)):
            try:
                blocks = pdf[pno].get_text("blocks", sort=True)
            except Exception:
                continue
            for b in blocks:
                if len(b) >= 7 and b[6] != 0:
                    continue
                raw = b[4] if len(b) > 4 else ""
                if REF_HEAD_RE.match(raw.strip()) and pno >= pdf.page_count * 0.4:
                    out["truncated_at_references"] = True
                    break
                t = _clean(raw)
                if len(t) < 3 or re.fullmatch(r"[\d\s.,|/-]+", t):       # 页码、行号之类
                    continue
                out["paras"].append({"page": pno + 1, "text": t})
            if out["truncated_at_references"] or len(out["paras"]) >= max_paras:
                break
    finally:
        pdf.close()
    if out["pages"] and sum(len(p["text"]) for p in out["paras"]) < 200:
        out.update(status="no_text_layer", paras=[])
    return out
