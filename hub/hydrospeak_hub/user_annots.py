"""在应用里给 PDF 做的标注（高亮、下划线、删除线、波浪线、批注、手写），由 Hub 写进 EndNote 关联的 PDF 原文件。

* 标注在设备之间通过同步事件传递（文档集合 pdf_annot），离线时先存在设备上，联网后一起同步；
* 每条标注在 PDF 里是一个标准批注：作者“HydroSpeak·标注”，/NM 为 hs-<id>，按 id 更新或删除；
  你在 EndNote 或其它阅读器里自己做的批注、生词标注都不动；
* 坐标按“显示出来的页面”归一化（0～1，左上角为原点），写入时换算成 PDF 的未旋转坐标；
* 第一次写某份 PDF 前先备份（和生词标注共用备份目录）；
* PDF 被占用（比如在 EndNote 里开着）时先记下，过一会儿自动重试。
"""
from __future__ import annotations

import hashlib
import json
import threading
import time
from pathlib import Path

from .annotate import AnnotateError, _check_writable, _fitz, _lock_for, _save, backup

COLL = "pdf_annot"
AUTHOR = "HydroSpeak·标注"
PREFIX = "hs-"
TYPES = ("highlight", "underline", "strike", "squiggly", "note", "ink")
RETRY_SECONDS = 60


def hex_color(s: str, default=(1.0, 0.84, 0.31)) -> tuple:
    s = str(s or "").lstrip("#")
    if len(s) == 8:           # AARRGGBB
        s = s[2:]
    if len(s) != 6:
        return default
    try:
        return tuple(int(s[i:i + 2], 16) / 255 for i in (0, 2, 4))
    except ValueError:
        return default


def _num(v) -> float:
    try:
        return min(1.0, max(0.0, float(v)))
    except (TypeError, ValueError):
        return 0.0


def _rects(page, data: dict) -> list:
    fitz = _fitz()
    w, h = page.rect.width, page.rect.height
    out = []
    for r in data.get("rects") or []:
        if not isinstance(r, (list, tuple)) or len(r) != 4:
            continue
        x0, y0, x1, y1 = (_num(v) for v in r)
        rect = (fitz.Rect(x0 * w, y0 * h, x1 * w, y1 * h) * page.derotation_matrix).normalize()
        if rect.width > 0.2 and rect.height > 0.2:
            out.append(rect)
    return out


def _point(page, p) -> object:
    fitz = _fitz()
    w, h = page.rect.width, page.rect.height
    return fitz.Point(_num(p[0]) * w, _num(p[1]) * h) * page.derotation_matrix


def add_annot(doc, page, aid: str, data: dict):
    """按一条标注的数据在页面上加批注；数据不完整时返回 None。"""
    fitz = _fitz()
    kind = data.get("type")
    color = hex_color(data.get("color"))
    note = str(data.get("note") or "").strip()
    text = str(data.get("text") or "").strip()
    rects = _rects(page, data)
    annot = None
    if kind in ("highlight", "underline", "strike", "squiggly") or (kind == "note" and rects):
        if not rects:
            return None
        quads = [r.quad for r in rects]
        add = {"underline": page.add_underline_annot, "strike": page.add_strikeout_annot,
               "squiggly": page.add_squiggly_annot}.get(kind, page.add_highlight_annot)
        annot = add(quads)
    elif kind == "note":
        p = data.get("point")
        if not isinstance(p, (list, tuple)) or len(p) != 2:
            return None
        annot = page.add_text_annot(_point(page, p), note or text or " ", icon="Note")
    elif kind == "ink":
        strokes = []
        for s in data.get("ink") or []:
            pts = [_point(page, p) for p in s if isinstance(p, (list, tuple)) and len(p) == 2]
            if len(pts) >= 2:
                strokes.append([(q.x, q.y) for q in pts])
        if not strokes:
            return None
        annot = page.add_ink_annot(strokes)
        annot.set_border(width=max(0.5, min(12.0, float(data.get("width") or 0.003) * page.rect.width)))
    else:
        return None
    annot.set_colors(stroke=color)
    annot.set_info(title=AUTHOR, subject="标注", content=note)
    annot.update()
    doc.xref_set_key(annot.xref, "NM", fitz.get_pdf_str(PREFIX + aid))
    return annot


def apply_to_pdf(pdf: Path, items: list, backup_dir: Path | None) -> dict:
    """items：[(id, 数据或 None)]。先删掉这些 id 原有的批注，再按新数据加上（None 表示删除）。"""
    fitz = _fitz()
    with _lock_for(pdf):
        _check_writable(pdf)
        if backup_dir is not None:
            backup(pdf, backup_dir)
        doc = fitz.open(pdf)
        try:
            ids = {i for i, _ in items}
            removed = added = 0
            for page in doc:
                for annot in list(page.annots() or []):
                    nm = str((annot.info or {}).get("id", ""))
                    if nm.startswith(PREFIX) and nm[len(PREFIX):] in ids:
                        page.delete_annot(annot)
                        removed += 1
            for aid, data in items:
                if data is None:
                    continue
                try:
                    pno = int(data.get("page")) - 1
                except (TypeError, ValueError):
                    continue
                if 0 <= pno < doc.page_count and add_annot(doc, doc[pno], aid, data) is not None:
                    added += 1
            if removed or added:
                _save(doc, pdf)
            return {"added": added, "removed": removed}
        finally:
            if not doc.is_closed:
                doc.close()


def has_user_annots(pdf: Path) -> bool:
    fitz = _fitz()
    with fitz.open(pdf) as doc:
        for page in doc:
            for annot in page.annots() or []:
                if str((annot.info or {}).get("id", "")).startswith(PREFIX):
                    return True
    return False


def clean_copy(pdf: Path, cache_dir: Path) -> Path:
    """去掉应用标注的副本，给应用显示用（应用自己画这些标注，避免显示两遍）。没有应用标注时直接用原文件。"""
    fitz = _fitz()
    st = pdf.stat()
    key = hashlib.sha1(f"{pdf}|{st.st_size}|{st.st_mtime_ns}".encode("utf-8")).hexdigest()[:16]
    target = cache_dir / f"{key}.pdf"
    if target.is_file():
        return target
    if not has_user_annots(pdf):
        return pdf
    cache_dir.mkdir(parents=True, exist_ok=True)
    for old in cache_dir.glob("*.pdf"):          # 只留最近的几份
        if time.time() - old.stat().st_mtime > 7 * 86400:
            old.unlink(missing_ok=True)
    with fitz.open(pdf) as doc:
        for page in doc:
            for annot in list(page.annots() or []):
                if str((annot.info or {}).get("id", "")).startswith(PREFIX):
                    page.delete_annot(annot)
        tmp = target.with_suffix(".tmp")
        doc.save(tmp, garbage=1, deflate=True)
    tmp.replace(target)
    return target


def version_of(pdf: Path) -> str:
    st = pdf.stat()
    return f"{st.st_size}-{st.st_mtime_ns}"


class PdfVersions:
    """给应用看的 PDF 版本号（去掉应用标注的副本）。

    Hub 把应用标注写进原文件后，原文件变了，但去掉应用标注的副本看起来和原来一样。这里记下
    “现在的文件等同于写之前的版本”，手机上就不用为此重新下载整篇 PDF。生词标注、在 EndNote 里改动
    会让版本真正变化，应用会重新下载。
    """

    def __init__(self, home: Path):
        self.path = Path(home) / "cache" / "pdf_versions.json"
        self.lock = threading.Lock()

    def _load(self) -> dict:
        try:
            return json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}

    def effective(self, pdf: Path) -> str:
        v = version_of(pdf)
        a = self._load().get(str(pdf))
        return str(a["as"]) if isinstance(a, dict) and a.get("now") == v and a.get("as") else v

    def alias(self, pdf: Path, before: str) -> None:
        with self.lock:
            m = self._load()
            m[str(pdf)] = {"now": version_of(pdf), "as": before}
            self.path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.path.with_suffix(".tmp")
            tmp.write_text(json.dumps(m, ensure_ascii=False), encoding="utf-8")
            tmp.replace(self.path)


class AnnotApplier:
    """把同步过来的标注写进 PDF：有新事件时延迟几秒写一次；写不进去（文件被占用）时每分钟重试。"""

    def __init__(self, store, library, home: Path, backup_root: Path | None, versions: PdfVersions | None = None):
        self.store, self.library = store, library
        self.versions = versions or PdfVersions(home)
        self.path = Path(home) / "cache" / "user_annots.json"
        self.backup_root = backup_root
        self.lock = threading.Lock()
        self._timer: threading.Timer | None = None
        self.errors: dict = {}
        self.pending: dict = {}
        self.last_run = 0

    def applied(self) -> dict:
        try:
            return json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}

    def _save_applied(self, m: dict) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(m, ensure_ascii=False), encoding="utf-8")
        tmp.replace(self.path)

    def plan(self) -> dict:
        """还没写进 PDF 的改动：{rid: [(id, 数据或 None, 版本)]}。"""
        applied = self.applied()
        work: dict = {}
        for aid, (ver, data) in self.store.docs(COLL).items():
            done = applied.get(aid)
            if data is None:
                if done and done.get("v") != "deleted":
                    work.setdefault(int(done["rid"]), []).append((aid, None, "deleted"))
                continue
            try:
                rid = int(data.get("rid"))
            except (TypeError, ValueError):
                continue
            if data.get("type") not in TYPES:
                continue
            if not done or done.get("v") != ver:
                work.setdefault(rid, []).append((aid, data, ver))
                if done and int(done.get("rid", rid)) != rid:      # 换了文献（几乎不会）：旧文献里删掉
                    work.setdefault(int(done["rid"]), []).append((aid, None, "moved"))
        return work

    def run(self) -> dict:
        with self.lock:
            self.last_run = int(time.time() * 1000)
            applied = self.applied()
            work = self.plan()
            done = 0
            for rid, items in work.items():
                try:
                    pdf = self.library.pdf_file(rid)
                    before = self.versions.effective(pdf)
                    r = apply_to_pdf(pdf, [(i, d) for i, d, _ in items], self.backup_root / str(rid) if self.backup_root else None)
                    if r["added"] or r["removed"]:
                        self.versions.alias(pdf, before)
                except (AnnotateError, KeyError, OSError, ValueError, RuntimeError) as e:
                    self.errors[str(rid)] = str(e) or type(e).__name__
                    continue
                except Exception as e:  # noqa: BLE001  文献库不可用等
                    self.errors[str(rid)] = str(e) or type(e).__name__
                    continue
                self.errors.pop(str(rid), None)
                for aid, data, ver in items:
                    if data is None:
                        if ver == "moved":
                            continue
                        applied[aid] = {"v": "deleted", "rid": rid}
                    else:
                        applied[aid] = {"v": ver, "rid": rid}
                    done += 1
            self._save_applied(applied)
            self.pending = {str(rid): len(items) for rid, items in self.plan().items()}
            if self.pending:
                self.schedule(RETRY_SECONDS)
            return {"applied": done, "pending": self.pending, "errors": dict(self.errors)}

    def schedule(self, delay: float = 3.0) -> None:
        if self._timer is not None:
            self._timer.cancel()
        self._timer = threading.Timer(delay, self._safe_run)
        self._timer.daemon = True
        self._timer.start()

    def _safe_run(self) -> None:
        try:
            self.run()
        except Exception:  # noqa: BLE001  后台任务不能让 Hub 退出
            pass

    def status(self, rid: int | None = None) -> dict:
        """pending 按当前同步数据现算（刚同步过来、还没轮到写的也算上）。"""
        pending = {str(r): len(items) for r, items in self.plan().items()}
        if rid is None:
            return {"pending": pending, "errors": dict(self.errors), "last_run": self.last_run}
        return {"pending": pending.get(str(rid), 0), "error": self.errors.get(str(rid), ""), "last_run": self.last_run}
