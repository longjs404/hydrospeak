"""应用里做的 PDF 标注：同步过来后写进原文件，可以改、删；生词标注互不影响；占用时记下错误，之后重试。"""
import time

import pymupdf

from hydrospeak_hub import user_annots
from hydrospeak_hub.annotate import AnnotateError
from hydrospeak_hub.user_annots import apply_to_pdf

DEV = "dev-annot-test"
_seq = {"n": 0}


def push(client, headers, docs: list):
    events = []
    for d in docs:
        _seq["n"] += 1
        n = _seq["n"]
        events.append({"id": f"evt-{n:04d}-annot", "device_id": DEV, "seq": n, "ts": d.pop("_ts", 1_790_000_000_000 + n),
                       "type": "doc.put", "data": d})
    r = client.post("/api/sync/push", json={"device_id": DEV, "events": events}, headers=headers)
    assert r.status_code == 200, r.text


def paper_with_pdf(client, headers) -> int:
    papers = client.get("/api/papers", headers=headers).json()["papers"]
    return next(p["id"] for p in papers if "Yellow River" in p["title"])


def word_rect(pdf, word: str, page: int = 0) -> list:
    """一个词在“显示出来的页面”上的归一化矩形（和应用存的一样）。"""
    with pymupdf.open(pdf) as doc:
        pg = doc[page]
        w = next(x for x in pg.get_text("words") if x[4].strip(".,") == word)
        r = pymupdf.Rect(w[:4]) * pg.rotation_matrix
        W, H = pg.rect.width, pg.rect.height
        return [r.x0 / W, r.y0 / H, r.x1 / W, r.y1 / H]


def ours(pdf) -> dict:
    out = {}
    with pymupdf.open(pdf) as doc:
        for page in doc:
            for a in page.annots() or []:
                nm = a.info.get("id", "")
                if nm.startswith("hs-"):
                    out[nm[3:]] = {"type": a.type[1], "page": page.number + 1, "content": a.info.get("content"),
                                   "title": a.info.get("title"), "stroke": a.colors.get("stroke"),
                                   "under": page.get_textbox(a.rect).strip()}
    return out


def test_sync_then_write_update_delete(hub):
    client, cfg, headers = hub
    rid = paper_with_pdf(client, headers)
    pdf = client.app.state.library.pdf_file(rid)
    rect = word_rect(pdf, "baseflow")
    push(client, headers, [{"coll": "pdf_annot", "id": "a1", "data": {
        "rid": rid, "page": 1, "type": "highlight", "color": "#FFD54F", "rects": [rect], "text": "baseflow", "note": "基流"}}])
    assert client.get("/api/annots/status", headers=headers).status_code == 200
    r = client.post("/api/annots/apply", headers=headers).json()
    assert r["applied"] == 1 and r["pending"] == {} and r["errors"] == {}
    got = ours(pdf)
    assert got["a1"]["type"] == "Highlight"
    assert got["a1"]["content"] == "基流"
    assert got["a1"]["title"] == "HydroSpeak·标注"
    assert "baseflow" in got["a1"]["under"]
    assert [round(c, 2) for c in got["a1"]["stroke"]] == [1.0, 0.84, 0.31]
    assert (cfg and (client.app.state.applier.backup_root / str(rid) / pdf.name).is_file()), "第一次写入前备份"

    # 再写一遍什么都不变（已经写过）
    assert client.post("/api/annots/apply", headers=headers).json()["applied"] == 0

    # 改成绿色下划线：仍然只有一条
    push(client, headers, [{"coll": "pdf_annot", "id": "a1", "data": {
        "rid": rid, "page": 1, "type": "underline", "color": "#66BB6A", "rects": [rect], "text": "baseflow", "note": ""}}])
    client.post("/api/annots/apply", headers=headers)
    got = ours(pdf)
    assert list(got) == ["a1"] and got["a1"]["type"] == "Underline"

    # 手写和便签
    push(client, headers, [
        {"coll": "pdf_annot", "id": "ink1", "data": {"rid": rid, "page": 2, "type": "ink", "color": "#E53935", "width": 0.004,
                                                     "ink": [[[0.1, 0.1], [0.2, 0.15], [0.3, 0.12]]]}},
        {"coll": "pdf_annot", "id": "n1", "data": {"rid": rid, "page": 3, "type": "note", "point": [0.5, 0.5], "note": "回头细看"}},
        {"coll": "pdf_annot", "id": "bad", "data": {"rid": rid, "page": 99, "type": "highlight", "rects": [rect]}},
    ])
    client.post("/api/annots/apply", headers=headers)
    got = ours(pdf)
    assert got["ink1"]["type"] == "Ink" and got["ink1"]["page"] == 2
    assert got["n1"]["type"] == "Text" and got["n1"]["content"] == "回头细看"
    assert "bad" not in got, "页码不对的跳过"

    # 删除
    push(client, headers, [{"coll": "pdf_annot", "id": "a1", "deleted": True}])
    client.post("/api/annots/apply", headers=headers)
    assert set(ours(pdf)) == {"ink1", "n1"}
    assert client.get(f"/api/papers/{rid}/annots", headers=headers).json() == {
        "pending": 0, "error": "", "last_run": client.app.state.applier.last_run}


def test_clean_copy_and_vocab_annotations_are_separate(hub):
    client, cfg, headers = hub
    rid = paper_with_pdf(client, headers)
    pdf = client.app.state.library.pdf_file(rid)
    # 先写生词标注，再写一条应用标注
    r = client.post(f"/api/papers/{rid}/annotations", json={"items": [
        {"key": "baseflow", "kind": "term", "text": "baseflow", "zh": "基流", "ipa": "ˈbeɪsfloʊ"}]}, headers=headers)
    assert r.status_code == 200 and r.json()["added"] > 0
    push(client, headers, [{"coll": "pdf_annot", "id": "c1", "data": {
        "rid": rid, "page": 1, "type": "highlight", "rects": [word_rect(pdf, "Permafrost")], "text": "Permafrost"}}])
    client.post("/api/annots/apply", headers=headers)
    assert "c1" in ours(pdf)

    # 给应用看的副本没有应用标注，但生词标注还在
    v1 = client.get(f"/api/papers/{rid}/pdf/version?clean=1", headers=headers).json()["v"]
    # Hub 自己再写一条应用标注：原文件变了，副本版本不变（手机不用重新下载）
    raw1 = client.get(f"/api/papers/{rid}/pdf/version", headers=headers).json()["v"]
    push(client, headers, [{"coll": "pdf_annot", "id": "c2", "data": {
        "rid": rid, "page": 2, "type": "underline", "rects": [[0.1, 0.1, 0.3, 0.12]]}}])
    client.post("/api/annots/apply", headers=headers)
    assert client.get(f"/api/papers/{rid}/pdf/version", headers=headers).json()["v"] != raw1
    assert client.get(f"/api/papers/{rid}/pdf/version?clean=1", headers=headers).json()["v"] == v1
    r = client.get(f"/api/papers/{rid}/pdf?clean=1", headers=headers)
    assert r.status_code == 200 and r.headers["x-pdf-version"] == v1
    with pymupdf.open(stream=r.content, filetype="pdf") as doc:
        infos = [a.info for p in doc for a in (p.annots() or [])]
    assert not any(i.get("id", "").startswith("hs-") for i in infos)
    assert any(i.get("title") == "HydroSpeak" for i in infos)
    # 原文件两种都有
    assert client.get(f"/api/papers/{rid}/pdf", headers=headers).content != r.content

    # 撤销生词标注不会删掉应用标注
    assert client.delete(f"/api/papers/{rid}/annotations", headers=headers).status_code == 200
    assert "c1" in ours(pdf)
    # 原文件变了，副本版本也跟着变
    assert client.get(f"/api/papers/{rid}/pdf/version?clean=1", headers=headers).json()["v"] != v1


def test_locked_file_keeps_pending_and_retries(hub, monkeypatch):
    client, cfg, headers = hub
    rid = paper_with_pdf(client, headers)
    pdf = client.app.state.library.pdf_file(rid)

    def locked(_):
        raise AnnotateError("PDF 正被别的程序占用（可能在 EndNote 或 PDF 阅读器里打开着），请先关闭这篇 PDF 再试。")

    monkeypatch.setattr(user_annots, "_check_writable", locked)
    push(client, headers, [{"coll": "pdf_annot", "id": "L1", "data": {
        "rid": rid, "page": 1, "type": "strike", "rects": [word_rect(pdf, "winter")]}}])
    r = client.post("/api/annots/apply", headers=headers).json()
    assert r["pending"] == {str(rid): 1}
    st = client.get(f"/api/papers/{rid}/annots", headers=headers).json()
    assert st["pending"] == 1 and "占用" in st["error"]
    monkeypatch.undo()
    r = client.post("/api/annots/apply", headers=headers).json()
    assert r["pending"] == {} and r["errors"] == {}
    assert ours(pdf)["L1"]["type"] == "StrikeOut"


def test_rotated_page_and_lww(tmp_path, hub):
    client, cfg, headers = hub
    # 旋转 90° 的页面：按显示坐标存的矩形要落回同一个词上
    pdf = tmp_path / "rot.pdf"
    doc = pymupdf.open()
    page = doc.new_page(width=595, height=842)
    page.insert_text((100, 150), "Rotated permafrost text", fontsize=16)
    page.set_rotation(90)
    doc.save(pdf)
    doc.close()
    rect = word_rect(pdf, "permafrost")
    apply_to_pdf(pdf, [("r1", {"page": 1, "type": "highlight", "rects": [rect]})], None)
    assert "permafrost" in ours(pdf)["r1"]["under"]

    # 同一毫秒的两次修改：事件 id 大的胜出（和应用端一样）
    store = client.app.state.store
    ts = int(time.time() * 1000)
    store.push(DEV, [
        {"id": "evt-zzzz-0001", "device_id": DEV, "seq": 900, "ts": ts, "type": "doc.put",
         "data": {"coll": "pdf_annot", "id": "x", "data": {"type": "highlight", "color": "#111111"}}},
        {"id": "evt-aaaa-0001", "device_id": DEV, "seq": 901, "ts": ts, "type": "doc.put",
         "data": {"coll": "pdf_annot", "id": "x", "data": {"type": "highlight", "color": "#222222"}}},
    ])
    ver, data = store.docs("pdf_annot")["x"]
    assert data["color"] == "#111111" and ver.endswith("evt-zzzz-0001")


def test_hex_color():
    assert user_annots.hex_color("#FF0000") == (1.0, 0.0, 0.0)
    assert user_annots.hex_color("FF00FF00") == (0.0, 1.0, 0.0)
    assert user_annots.hex_color("nonsense") == (1.0, 0.84, 0.31)
