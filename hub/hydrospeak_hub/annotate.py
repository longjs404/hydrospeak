"""把生词标注写进 EndNote 关联的 PDF 原文件。

* 每处标注是标准的 PDF 高亮（或下划线）批注，批注内容是“中文释义 + 美式音标”：
  在 Acrobat、Edge 等阅读器里鼠标停在高亮上就会显示；
* 只动 HydroSpeak 自己加的批注（作者名为 HydroSpeak），你自己的批注原样保留；
* 第一次修改某个 PDF 前，先把原文件备份到 Hub 数据目录；
* 能增量保存时增量保存（原文件内容一个字节都不改，只在末尾追加），否则写临时文件后替换。
"""
from __future__ import annotations

import json
import os
import re
import shutil
import threading
import time
from pathlib import Path

from .vocab import TOKEN_RE, clean_token, dictionary, norm

MARK = "HydroSpeak"
COLORS = {"term": (0.55, 0.78, 1.0), "word": (1.0, 0.86, 0.35)}
REFERENCES_RE = re.compile(r"^\s*(\d+\.?\s*)?(references|bibliography|literature cited|works cited|参考文献)\s*$", re.I)
_locks: dict = {}
_locks_guard = threading.Lock()


class AnnotateError(Exception):
    pass


def _lock_for(path: Path) -> threading.Lock:
    with _locks_guard:
        return _locks.setdefault(str(path).lower(), threading.Lock())


def _fitz():
    try:
        import pymupdf  # type: ignore
        return pymupdf
    except ImportError:  # pragma: no cover
        import fitz  # type: ignore
        return fitz


def _ours(annot) -> bool:
    """生词标注（不含在应用里手动做的标注，那些的 /NM 以 hs- 开头）。"""
    info = annot.info or {}
    if str(info.get("id", "")).startswith("hs-"):
        return False
    return info.get("title") == MARK or str(info.get("subject", "")).startswith(MARK)


def _check_writable(path: Path) -> None:
    try:
        with open(path, "r+b"):
            pass
    except PermissionError:
        raise AnnotateError("PDF 正被别的程序占用（可能在 EndNote 或 PDF 阅读器里打开着），请先关闭这篇 PDF 再试。")
    except OSError as e:
        raise AnnotateError(f"PDF 无法写入：{e}")


def backup(pdf: Path, backup_dir: Path) -> Path:
    """第一次修改前备份原文件；已经备份过就不再覆盖（保留最初的原文件）。"""
    target = backup_dir / pdf.name
    if not target.exists():
        backup_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(pdf, target)
        (backup_dir / "source.json").write_text(json.dumps({"path": str(pdf), "time": int(time.time())},
                                                           ensure_ascii=False), encoding="utf-8")
    return target


def _save(doc, pdf: Path) -> None:
    try:
        if doc.can_save_incrementally():
            doc.saveIncr()
            return
    except Exception:  # noqa: BLE001  增量保存失败时改为整体保存
        pass
    tmp = pdf.with_name(pdf.name + ".hydrospeak.tmp")
    doc.save(tmp, garbage=1, deflate=True)
    doc.close()
    try:
        os.replace(tmp, pdf)
    except PermissionError:
        tmp.unlink(missing_ok=True)
        raise AnnotateError("PDF 正被别的程序占用（可能在 EndNote 里打开着），请先关闭这篇 PDF 再试。")


def _page_tokens(page) -> tuple:
    """页面上的词：([(规范化形式, 原词, [矩形], 是否句首)], 参考文献开始处的下标或 None)。
    行末用连字符断开的词拼回去；参考文献标题所在行之后的词不算。"""
    fitz = _fitz()
    words = page.get_text("words", sort=True)
    lines: dict = {}
    for w in words:
        lines.setdefault((w[5], w[6]), []).append(w[4])
    ref_lines = {k for k, ws in lines.items() if REFERENCES_RE.match(" ".join(ws))}
    out: list = []
    cut = None
    prev_text = ""
    pending_hyphen = None                         # 上一行末尾的“evapo-”
    for w in words:
        if cut is None and (w[5], w[6]) in ref_lines:
            cut = len(out)
        raw = clean_token(w[4])
        found = list(TOKEN_RE.finditer(raw))
        if not found:
            prev_text = raw
            pending_hyphen = None
            continue
        initial = not prev_text or prev_text.rstrip()[-1:] in ".!?:;"
        for k, m in enumerate(found):
            tok = m.group(0)
            if m.start() > 0 or m.end() < len(raw):
                hits = page.search_for(tok, clip=w[:4])
                r = hits[0] if hits else fitz.Rect(w[:4])
            else:
                r = fitz.Rect(w[:4])
            if k == 0 and pending_hyphen is not None and pending_hyphen != (w[5], w[6]) and tok[:1].islower():
                head = out.pop()
                joined = head[1] + tok
                out.append((norm(joined), joined, head[2] + [r], head[3]))
            else:
                out.append((norm(tok), tok, [r], initial and k == 0))
        last = found[-1]
        pending_hyphen = (w[5], w[6]) if raw.endswith("-") and last.end() == len(raw) - 1 else None
        prev_text = raw
    return out, cut


def _merge_lines(rects: list) -> list:
    """同一行上相邻的词合成一个矩形，多词术语显示成一整段高亮。"""
    out: list = []
    for r in rects:
        last = out[-1] if out else None
        if last is not None and abs(last.y0 - r.y0) < 2 and abs(last.y1 - r.y1) < 2 and -2 < r.x0 - last.x1 < 12:
            out[-1] = last | r
        else:
            out.append(r)
    return out


def annotate(pdf: Path, items: list, backup_dir: Path | None, density: str = "page", style: str = "highlight",
             events_known: set | None = None) -> dict:
    """写入标注。items: [{key, kind(term|word), text, zh, ipa}]。返回统计。"""
    fitz = _fitz()
    pdf = Path(pdf)
    if not pdf.is_file():
        raise AnnotateError("找不到 PDF 文件")
    dic = dictionary()
    words = {it["key"].lower(): it for it in items if it.get("kind") == "word" and it.get("key")}
    terms: dict = {}
    for it in items:
        if it.get("kind") == "term":
            toks = tuple(norm(t) for t in TOKEN_RE.findall(it.get("text") or it.get("key", "")))
            if toks:
                terms[toks] = it
    max_n = max((len(k) for k in terms), default=1)
    with _lock_for(pdf):
        _check_writable(pdf)
        backup_path = backup(pdf, backup_dir) if backup_dir else None
        doc = fitz.open(pdf)
        try:
            if doc.needs_pass or doc.is_encrypted and not doc.permissions & fitz.PDF_PERM_ANNOTATE:
                raise AnnotateError("这篇 PDF 有密码保护，不能写入标注")
            removed = 0
            for page in doc:
                for a in list(page.annots() or []):
                    if _ours(a):
                        page.delete_annot(a)
                        removed += 1
            added, pages, done_doc = 0, set(), set()
            stop = False
            for page in doc:
                if stop:
                    break
                toks, cut = _page_tokens(page)
                if cut is not None:                  # 参考文献从这一页开始：只标它前面的部分，后面的页不再标
                    toks = toks[:cut]
                    stop = True
                done_page: set = set()
                i = 0
                while i < len(toks):
                    hit, n = None, 0
                    for k in range(min(max_n, len(toks) - i), 0, -1):
                        it = terms.get(tuple(t[0] for t in toks[i:i + k]))
                        if it:
                            hit, n = it, k
                            break
                    if hit is None and words:
                        t = toks[i]
                        if not (t[1][:1].isupper() and not t[3]):
                            info = dic.lookup(t[1])
                            lemma = info["lemma"] if info else t[1].lower()
                            hit = words.get(lemma) or words.get(t[1].lower())
                            n = 1 if hit else 0
                    if hit is None:
                        i += 1
                        continue
                    key = hit["key"].lower()
                    seen = done_doc if density == "doc" else done_page
                    if density == "all" or key not in seen:
                        rects = _merge_lines([r for t in toks[i:i + n] for r in t[2]])
                        quads = [r.quad for r in rects]
                        a = page.add_underline_annot(quads) if style == "underline" else page.add_highlight_annot(quads)
                        a.set_colors(stroke=COLORS.get(hit.get("kind"), COLORS["word"]))
                        a.set_opacity(0.55 if style != "underline" else 1)
                        tip = "  ".join(x for x in (hit.get("zh", ""), f"/{hit['ipa']}/" if hit.get("ipa") else "") if x)
                        a.set_info(title=MARK, subject=f"{MARK}:{hit.get('kind')}:{hit['key']}",
                                   content=f"{hit.get('text') or hit['key']}  {tip}".strip())
                        a.update()
                        added += 1
                        pages.add(page.number + 1)
                        seen.add(key)
                    i += n
            _save(doc, pdf)
        finally:
            if not doc.is_closed:
                doc.close()
    return {"added": added, "removed": removed, "pages": sorted(pages), "file": pdf.name,
            "backup": str(backup_path) if backup_path else ""}


def remove(pdf: Path) -> dict:
    fitz = _fitz()
    pdf = Path(pdf)
    with _lock_for(pdf):
        _check_writable(pdf)
        doc = fitz.open(pdf)
        try:
            removed = 0
            for page in doc:
                for a in list(page.annots() or []):
                    if _ours(a):
                        page.delete_annot(a)
                        removed += 1
            if removed:
                _save(doc, pdf)
        finally:
            if not doc.is_closed:
                doc.close()
    return {"removed": removed, "file": pdf.name}


def count(pdf: Path) -> dict:
    fitz = _fitz()
    doc = fitz.open(pdf)
    try:
        n = sum(1 for page in doc for a in (page.annots() or []) if _ours(a))
        others = sum(1 for page in doc for a in (page.annots() or []) if not _ours(a))
    finally:
        doc.close()
    return {"count": n, "others": others}


def restore(pdf: Path, backup_dir: Path) -> dict:
    src = backup_dir / Path(pdf).name
    if not src.is_file():
        raise AnnotateError("没有这篇 PDF 的备份（还没有用 HydroSpeak 标注过）")
    with _lock_for(Path(pdf)):
        _check_writable(Path(pdf))
        tmp = Path(pdf).with_name(Path(pdf).name + ".hydrospeak.tmp")
        shutil.copy2(src, tmp)
        try:
            os.replace(tmp, pdf)
        except PermissionError:
            tmp.unlink(missing_ok=True)
            raise AnnotateError("PDF 正被别的程序占用，请先关闭这篇 PDF 再试。")
    return {"restored": True, "file": Path(pdf).name}
