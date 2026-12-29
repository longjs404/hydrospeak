"""Hub 的 HTTP 接口。除 / 和 /api/health 外都要求令牌（请求头 Authorization: Bearer <令牌>，
或者在链接里带 ?token=<令牌>，后者用于在系统 PDF 阅读器里直接打开原文）。"""
from __future__ import annotations

import hmac
import html
import json
import time
from pathlib import Path

from fastapi import Body, Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.responses import FileResponse, HTMLResponse

from . import __version__, annotate, vocab
from .decks import DeckError, Decks
from .library import Library, LibraryError
from .netinfo import addresses
from .syncstore import SyncError, SyncStore
from .terms import TermJob
from .corpus import CorpusIndex
from .linkhub import LinkHubImporter
from .user_annots import COLL as ANNOT_COLL, AnnotApplier, PdfVersions, clean_copy, version_of


def create_app(cfg: dict, home: Path) -> FastAPI:
    app = FastAPI(title="HydroSpeak Hub", version=__version__, docs_url=None, redoc_url=None)
    store = SyncStore(Path(home) / "sync.db")
    library = Library(cfg["library"], Path(home) / "cache")
    terms = TermJob(library, Path(home) / "cache" / "terms", cfg["library"].get("own_docs_dir") or "")
    backups = Path(home) / "pdf_backup"
    pdf_versions = PdfVersions(Path(home))
    applier = AnnotApplier(store, library, Path(home), backups if cfg.get("annotate", {}).get("backup", True) else None,
                           pdf_versions)
    app.state.store, app.state.library, app.state.terms, app.state.cfg = store, library, terms, cfg
    app.state.applier = applier

    def known_words() -> set:
        return {k for k, (_, d) in store.docs("known").items() if isinstance(d, dict) and d.get("known")}

    corpus = CorpusIndex(library, Path(home), version_of=pdf_versions.effective, known=known_words)
    app.state.corpus = corpus
    linkhub = LinkHubImporter(store, cfg.get("linkhub") or {})
    app.state.linkhub = linkhub
    if cfg.get("server", {}).get("background", True):
        applier.schedule(5.0)                      # 启动后把上次没写进去的标注补写
        linkhub.schedule(10.0)                     # 启动 10 秒后看一眼联动目录，之后每分钟一次
        if cfg.get("corpus", {}).get("auto", True):
            corpus.schedule(30.0)                  # 启动半分钟后检查新文献、更新检索表，之后每 6 小时一次

    def auth(authorization: str | None = Header(default=None), token: str | None = Query(default=None)) -> None:
        given = ""
        if authorization and authorization.lower().startswith("bearer "):
            given = authorization[7:].strip()
        elif token:
            given = token.strip()
        if not given or not hmac.compare_digest(given.encode("utf-8"), str(cfg["token"]).encode("utf-8")):
            raise HTTPException(status_code=401, detail="令牌不正确：请在应用设置里填写 Hub 窗口上显示的令牌")

    def lib_call(fn, *args):
        try:
            return fn(*args)
        except KeyError:
            raise HTTPException(status_code=404, detail="找不到这篇文献（可能已从 EndNote 删除）")
        except LibraryError as e:
            raise HTTPException(status_code=503, detail=str(e))

    @app.get("/", response_class=HTMLResponse)
    def index(request: Request):
        local = request.client is not None and request.client.host in ("127.0.0.1", "::1", "localhost")
        port = cfg["server"]["port"]
        lines = [f"<li>{html.escape(a['label'])}：http://{html.escape(a['host'])}:{port}</li>" for a in addresses()]
        try:
            st = library.refresh()
            lib = f"已读取 {st['records']} 条文献（PDF {st['with_pdf']}，要点笔记 {st['with_md']}）"
        except LibraryError as e:
            lib = f"文献库不可用：{e}"
        token = html.escape(cfg["token"]) if local else "（只在 Hub 所在电脑上显示）"
        return (f"<!doctype html><meta charset='utf-8'><title>HydroSpeak Hub</title>"
                f"<body style='font-family:Microsoft YaHei UI,sans-serif;max-width:720px;margin:40px auto;color:#142033'>"
                f"<h2 style='color:#1f5fc8'>HydroSpeak Hub {__version__} 正在运行</h2><p>在应用的设置里填写下面任一地址和令牌：</p>"
                f"<ul>{''.join(lines)}</ul><p>令牌：<code>{token}</code></p><p>{html.escape(lib)}</p>"
                f"<p>同步事件：{store.stats()['events']} 条；设备：{len(store.devices())} 台</p></body>")

    @app.get("/api/health")
    def health():
        return {"ok": True, "name": "hydrospeak-hub", "version": __version__, "time": int(time.time() * 1000)}

    @app.get("/api/info", dependencies=[Depends(auth)])
    def info():
        try:
            lib = library.refresh()
        except LibraryError as e:
            lib = {"state": "error", "message": str(e)}
        return {"version": __version__, "library": lib, "sync": store.stats(), "devices": store.devices(),
                "terms": terms.status(), "linkhub": linkhub.status(), "time": int(time.time() * 1000)}

    # ---------- 联动目录（LitDesk 生词表） ----------
    @app.post("/api/linkhub/run", dependencies=[Depends(auth)])
    def linkhub_run():
        return {**linkhub.run_once(), "status": linkhub.status()}

    # ---------- 同步 ----------
    @app.post("/api/sync/push", dependencies=[Depends(auth)])
    def push(body: dict = Body(...)):
        try:
            res = store.push(body.get("device_id"), body.get("events") or [], body.get("device_name") or "",
                             body.get("platform") or "")
        except SyncError as e:
            raise HTTPException(status_code=400, detail=str(e))
        if any(isinstance(ev, dict) and ev.get("type") == "doc.put" and (ev.get("data") or {}).get("coll") == ANNOT_COLL
               for ev in body.get("events") or []):
            applier.schedule(2.0)                  # 有新的 PDF 标注：过两秒写进原文件
        return res

    @app.get("/api/sync/pull", dependencies=[Depends(auth)])
    def pull(after: int = 0, limit: int = 1000, exclude: str = "", device_name: str = "", platform: str = ""):
        if exclude:
            store.touch(exclude, device_name, platform)
        page = store.pull(after, limit, exclude)
        page["profile_version"] = (store.get_blob("profile") or {}).get("updated", 0)
        return page

    @app.get("/api/profile", dependencies=[Depends(auth)])
    def get_profile():
        return store.get_blob("profile") or {"data": "", "updated": 0}

    @app.put("/api/profile", dependencies=[Depends(auth)])
    def put_profile(body: dict = Body(...)):
        try:
            return store.put_blob("profile", body.get("data") or "")
        except SyncError as e:
            raise HTTPException(status_code=400, detail=str(e))

    # ---------- 文献库 ----------
    @app.post("/api/library/refresh", dependencies=[Depends(auth)])
    def refresh():
        return lib_call(library.refresh, True)

    @app.get("/api/papers", dependencies=[Depends(auth)])
    def papers():
        rows = lib_call(library.papers)
        idx = annot_index()
        for r in rows:
            a = idx.get(str(r["id"]))
            if a:
                r["annotated"] = a.get("count", 0)
        return {"papers": rows, "library": library.status}

    @app.get("/api/papers/{rid}", dependencies=[Depends(auth)])
    def paper(rid: int):
        return lib_call(library.paper, rid)

    @app.get("/api/papers/{rid}/text", dependencies=[Depends(auth)])
    def paper_text(rid: int):
        return lib_call(library.paper_text, rid)

    clean_dir = Path(home) / "cache" / "clean_pdf"

    def pdf_for(rid: int, clean: bool) -> Path:
        path = lib_call(library.pdf_file, rid)
        if not clean:
            return path
        try:
            return clean_copy(path, clean_dir / str(rid))
        except Exception as e:  # noqa: BLE001  打不开就给原文件
            if isinstance(e, HTTPException):
                raise
            return path

    def pdf_version(rid: int, clean: bool) -> str:
        path = lib_call(library.pdf_file, rid)
        return "c" + pdf_versions.effective(path) if clean else version_of(path)

    @app.get("/api/papers/{rid}/pdf", dependencies=[Depends(auth)])
    def paper_pdf(rid: int, clean: int = 0):
        """clean=1：去掉应用标注的副本（应用里自己画这些标注）。"""
        v = pdf_version(rid, bool(clean))
        path = pdf_for(rid, bool(clean))
        return FileResponse(path, media_type="application/pdf", filename=f"paper-{rid}.pdf",
                            content_disposition_type="inline", headers={"X-PDF-Version": v})

    @app.get("/api/papers/{rid}/pdf/version", dependencies=[Depends(auth)])
    def paper_pdf_version(rid: int, clean: int = 0):
        """版本没变就不用重新下载。clean=1 时，Hub 自己写入应用标注不算变化。"""
        return {"v": pdf_version(rid, bool(clean))}

    # ---------- 应用里做的 PDF 标注：写进原文件的进度 ----------
    @app.get("/api/annots/status", dependencies=[Depends(auth)])
    def annots_status():
        return applier.status()

    @app.get("/api/papers/{rid}/annots", dependencies=[Depends(auth)])
    def paper_annots_status(rid: int):
        return applier.status(rid)

    @app.post("/api/annots/apply", dependencies=[Depends(auth)])
    def annots_apply():
        return applier.run()

    # ---------- 生词：挑选、写入 PDF ----------
    index_path = Path(home) / "cache" / "annotations.json"

    def annot_index() -> dict:
        try:
            return json.loads(index_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}

    def annot_index_set(rid: int, value: dict | None) -> None:
        idx = annot_index()
        if value is None:
            idx.pop(str(rid), None)
        else:
            idx[str(rid)] = value
        index_path.parent.mkdir(parents=True, exist_ok=True)
        index_path.write_text(json.dumps(idx, ensure_ascii=False), encoding="utf-8")

    def annot_call(fn, *args, **kw):
        try:
            return fn(*args, **kw)
        except annotate.AnnotateError as e:
            raise HTTPException(status_code=409, detail=str(e))

    @app.get("/api/papers/{rid}/vocab", dependencies=[Depends(auth)])
    def paper_vocab(rid: int, level: int = 2, terms: int = 1, words: int = 1):
        text = lib_call(library.paper_text, rid)
        events = store.events_of(("doc.put", "term.upsert"))
        items = vocab.select(text.get("paras") or [], events, level=level, want_terms=bool(terms), want_words=bool(words))
        return {"items": items, "level": level, "status": text.get("status", ""),
                "annotated": annot_index().get(str(rid))}

    @app.get("/api/papers/{rid}/annotations", dependencies=[Depends(auth)])
    def paper_annotations(rid: int):
        pdf = lib_call(library.pdf_file, rid)
        res = annot_call(annotate.count, pdf)
        res["backup"] = (backups / str(rid) / pdf.name).is_file()
        res["file"] = pdf.name
        return res

    @app.post("/api/papers/{rid}/annotations", dependencies=[Depends(auth)])
    def paper_annotate(rid: int, body: dict = Body(...)):
        pdf = lib_call(library.pdf_file, rid)
        items = [i for i in (body.get("items") or []) if isinstance(i, dict) and i.get("key")]
        if not items:
            raise HTTPException(status_code=400, detail="没有要标注的词")
        res = annot_call(annotate.annotate, pdf, items,
                         backups / str(rid) if cfg.get("annotate", {}).get("backup", True) else None,
                         density=str(body.get("density") or "page"), style=str(body.get("style") or "highlight"))
        annot_index_set(rid, {"count": res["added"], "time": int(time.time() * 1000)})
        return res

    @app.delete("/api/papers/{rid}/annotations", dependencies=[Depends(auth)])
    def paper_unannotate(rid: int):
        pdf = lib_call(library.pdf_file, rid)
        res = annot_call(annotate.remove, pdf)
        annot_index_set(rid, None)
        return res

    @app.post("/api/papers/{rid}/annotations/restore", dependencies=[Depends(auth)])
    def paper_restore(rid: int):
        pdf = lib_call(library.pdf_file, rid)
        res = annot_call(annotate.restore, pdf, backups / str(rid))
        annot_index_set(rid, None)
        return res

    @app.get("/api/dict", dependencies=[Depends(auth)])
    def dict_lookup(w: str):
        return {"entry": vocab.dictionary().lookup(w)}

    # ---------- 汇报排练：幻灯片 ----------
    decks = Decks(Path(home) / "decks")

    def deck_call(fn, *args):
        try:
            return fn(*args)
        except KeyError:
            raise HTTPException(status_code=404, detail="找不到这份幻灯片（可能已删除）")
        except DeckError as e:
            raise HTTPException(status_code=400, detail=str(e))

    @app.post("/api/decks", dependencies=[Depends(auth)])
    async def deck_create(request: Request, title: str = ""):
        data = await request.body()
        return deck_call(decks.create, data, title)

    @app.get("/api/decks/{did}", dependencies=[Depends(auth)])
    def deck_get(did: str):
        return deck_call(decks.get, did)

    @app.get("/api/decks/{did}/pages/{n}.jpg", dependencies=[Depends(auth)])
    def deck_image(did: str, n: int):
        return FileResponse(deck_call(decks.image, did, n), media_type="image/jpeg")

    @app.delete("/api/decks/{did}", dependencies=[Depends(auth)])
    def deck_delete(did: str):
        deck_call(decks.delete, did)
        return {"deleted": did}

    # ---------- 术语 ----------
    @app.post("/api/terms/scan", dependencies=[Depends(auth)])
    def terms_scan(max_papers: int = 0):
        return terms.start(max_papers)

    @app.get("/api/terms", dependencies=[Depends(auth)])
    def terms_get():
        return {"status": terms.status(), "result": terms.result()}

    # ---------- 全库检索表：高频词汇表、论文原句 ----------
    @app.get("/api/corpus/status", dependencies=[Depends(auth)])
    def corpus_status():
        return corpus.status()

    @app.post("/api/corpus/build", dependencies=[Depends(auth)])
    def corpus_build(full: int = 0):
        """更新检索表（只处理新增、改动的文献）；full=1 从头重建。"""
        return corpus.start(full=bool(full))

    @app.get("/api/corpus/vocab", dependencies=[Depends(auth)])
    def corpus_vocab(kind: str = "", sort: str = "df", q: str = "", offset: int = 0, limit: int = 50,
                     hide_known: int = 0, level: str = ""):
        """kind：academic 学术通用词、term 专业术语、phrase 搭配；sort：df 文献数、freq 次数、alpha、key 特色、rare 难度。"""
        return corpus.vocab(kind=kind, sort=sort, q=q, offset=max(0, offset), limit=max(1, min(limit, 50000)),
                            hide_known=bool(hide_known), level=level)

    @app.get("/api/corpus/sentences", dependencies=[Depends(auth)])
    def corpus_sentences(q: str, offset: int = 0, limit: int = 30):
        """一个词或搭配在论文里的原句（任何词都能查，不限于词表）。"""
        return corpus.sentences(q, offset=max(0, offset), limit=max(1, min(limit, 200)))

    return app
