"""汇报排练用的幻灯片：App 上传 PDF（PowerPoint 另存为 PDF 即可），Hub 抽出每页文字、渲染缩略图。

存放在数据目录 decks/<id>/：deck.pdf、deck.json（标题、每页文字）、p<页码>.jpg。
"""
from __future__ import annotations

import json
import re
import shutil
import time
import uuid
from pathlib import Path

MAX_BYTES = 80 * 1024 * 1024
MAX_PAGES = 150
IMAGE_WIDTH = 1280


class DeckError(Exception):
    pass


def _fitz():
    try:
        import pymupdf  # type: ignore
        return pymupdf
    except ImportError:  # pragma: no cover
        import fitz  # type: ignore
        return fitz


def _clean(text: str) -> str:
    text = text.replace("­", "")
    lines = [re.sub(r"\s+", " ", ln).strip() for ln in text.splitlines()]
    return "\n".join(ln for ln in lines if ln)


class Decks:
    def __init__(self, root: Path):
        self.root = Path(root)

    def _dir(self, did: str) -> Path:
        if not re.fullmatch(r"[0-9a-f]{12}", did or ""):
            raise KeyError(did)
        d = self.root / did
        if not (d / "deck.json").is_file():
            raise KeyError(did)
        return d

    def create(self, data: bytes, title: str = "") -> dict:
        if not data or len(data) > MAX_BYTES:
            raise DeckError("文件太大（最多 80 MB）或为空")
        fitz = _fitz()
        try:
            doc = fitz.open(stream=data, filetype="pdf")
        except Exception:  # noqa: BLE001
            raise DeckError("打不开这个文件：请上传 PDF（PowerPoint 里“文件 › 导出 › PDF”）")
        if doc.needs_pass:
            raise DeckError("PDF 有密码保护")
        did = uuid.uuid4().hex[:12]
        d = self.root / did
        d.mkdir(parents=True, exist_ok=True)
        (d / "deck.pdf").write_bytes(data)
        pages = []
        for i, page in enumerate(doc):
            if i >= MAX_PAGES:
                break
            zoom = IMAGE_WIDTH / max(page.rect.width, 1)
            pix = page.get_pixmap(matrix=fitz.Matrix(zoom, zoom), alpha=False)
            (d / f"p{i + 1}.jpg").write_bytes(pix.tobytes("jpeg", jpg_quality=80))
            pages.append({"n": i + 1, "text": _clean(page.get_text("text"))[:4000], "w": pix.width, "h": pix.height})
        doc.close()
        meta = {"id": did, "title": title.strip() or f"汇报 {time.strftime('%Y-%m-%d')}", "pages": pages,
                "created": int(time.time() * 1000)}
        (d / "deck.json").write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
        return meta

    def get(self, did: str) -> dict:
        return json.loads((self._dir(did) / "deck.json").read_text(encoding="utf-8"))

    def image(self, did: str, n: int) -> Path:
        p = self._dir(did) / f"p{int(n)}.jpg"
        if not p.is_file():
            raise KeyError(n)
        return p

    def delete(self, did: str) -> None:
        shutil.rmtree(self._dir(did), ignore_errors=True)
