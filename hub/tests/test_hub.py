import time
import uuid

from hydrospeak_hub.terms import TermMiner, split_sentences


def ev(device, seq, etype="card.add", **data):
    return {"id": str(uuid.uuid4()), "device_id": device, "seq": seq, "ts": int(time.time() * 1000) + seq,
            "type": etype, "data": data}


def test_health_and_auth(hub):
    client, cfg, headers = hub
    assert client.get("/api/health").json()["name"] == "hydrospeak-hub"
    assert client.get("/api/info").status_code == 401
    assert client.get("/api/info", headers={"Authorization": "Bearer wrong"}).status_code == 401
    info = client.get("/api/info", headers=headers).json()
    assert info["library"]["state"] == "ok"
    assert info["library"]["records"] == 3                  # 回收站里的那条不算
    assert client.get(f"/api/info?token={cfg['token']}").status_code == 200


def test_sync_push_pull_idempotent(hub):
    client, _, headers = hub
    a = [ev("dev-A", i, front=f"a{i}") for i in range(3)]
    b = [ev("dev-B", i, front=f"b{i}") for i in range(2)]
    r = client.post("/api/sync/push", headers=headers, json={"device_id": "dev-A", "device_name": "办公室", "events": a})
    assert r.json()["stored"] == 3
    r = client.post("/api/sync/push", headers=headers, json={"device_id": "dev-A", "events": a})
    assert r.json()["stored"] == 0 and r.json()["duplicates"] == 3       # 重传不会重复保存
    client.post("/api/sync/push", headers=headers, json={"device_id": "dev-B", "platform": "android", "events": b})
    # A 拉取：只拿到 B 的两条，游标越过 A 自己的事件
    r = client.get("/api/sync/pull?after=0&exclude=dev-A", headers=headers).json()
    assert [e["data"]["front"] for e in r["events"]] == ["b0", "b1"]
    assert r["cursor"] == r["events"][-1]["hub_seq"] and r["more"] is False
    assert client.get(f"/api/sync/pull?after={r['cursor']}", headers=headers).json()["events"] == []
    # 分页
    r1 = client.get("/api/sync/pull?after=0&limit=2", headers=headers).json()
    assert len(r1["events"]) == 2 and r1["more"] is True
    r2 = client.get(f"/api/sync/pull?after={r1['cursor']}&limit=10", headers=headers).json()
    assert len(r2["events"]) == 3 and r2["more"] is False
    devices = {d["device_id"]: d for d in client.get("/api/info", headers=headers).json()["devices"]}
    assert devices["dev-A"]["name"] == "办公室" and devices["dev-B"]["platform"] == "android"


def test_sync_rejects_bad_events(hub):
    client, _, headers = hub
    bad = ev("dev-A", 0)
    bad["device_id"] = "someone-else"
    assert client.post("/api/sync/push", headers=headers, json={"device_id": "dev-A", "events": [bad]}).status_code == 400
    assert client.post("/api/sync/push", headers=headers,
                       json={"device_id": "dev-A", "events": [{"id": "x", "type": "t", "seq": 0, "ts": 1}]}).status_code == 400


def test_profile_blob(hub):
    client, _, headers = hub
    assert client.get("/api/profile", headers=headers).json()["data"] == ""
    client.put("/api/profile", headers=headers, json={"data": "ciphertext=="})
    assert client.get("/api/profile", headers=headers).json()["data"] == "ciphertext=="


def test_papers_list_detail_text_pdf(hub):
    client, _, headers = hub
    papers = client.get("/api/papers", headers=headers).json()["papers"]
    assert [p["readnum"] for p in papers] == [10201, 10002, None]           # 按 ReadNum 从新到旧
    first = papers[0]
    assert first["has_pdf"] and first["has_md"] and first["doi"] == "10.1016/j.accre.2019.02.001"
    assert papers[1]["readnum_note"] == "粗"
    detail = client.get(f"/api/papers/{first['id']}", headers=headers).json()
    sections = {n["section"]: n for n in detail["notes"]}
    assert "活动层增厚" in sections["abstract"]["text"] and sections["abstract"]["name"].startswith("摘要")
    assert detail["notes"][0]["section"] == "abstract"
    text = client.get(f"/api/papers/{first['id']}/text", headers=headers).json()
    assert text["status"] == "ok"
    kinds = [p["kind"] for p in text["paras"]]
    assert "h" in kinds and "p" in kinds
    joined = " ".join(p["text"] for p in text["paras"])
    assert "Journal of Testing" not in joined                 # 每页重复的页眉被去掉
    assert "Glacier meltwater contributes" in joined
    pdf = client.get(f"/api/papers/{first['id']}/pdf", headers=headers)
    assert pdf.status_code == 200 and pdf.content[:4] == b"%PDF"
    assert client.get("/api/papers/9999", headers=headers).status_code == 404
    assert client.get(f"/api/papers/{papers[1]['id']}/text", headers=headers).status_code == 503


def test_sentence_split_keeps_abbreviations():
    s = split_sentences("Runoff rose by 3.5 mm per decade (Wang et al. 2019). See Fig. 2 for details. It peaks in July.")
    assert s == ["Runoff rose by 3.5 mm per decade (Wang et al. 2019).", "See Fig. 2 for details.", "It peaks in July."]


def test_term_miner_finds_domain_terms():
    m = TermMiner()
    fillers = ["Our team visited station {i} twice.", "The weather in year {i} was unusual for the site.",
               "Data from gauge {i} were checked by hand.", "Model run {i} took nearly a week to finish."]
    for i in range(8):
        text = (f"In basin {i}, the frozen soil hydrology changed and the soil ice content declined. "
                f"Permafrost degradation increases winter baseflow in cold-region catchments of area {i}. "
                f"{fillers[i % 4].format(i=i)} The study area is large. "
                f"Glacier meltwater contributes substantially to streamflow in high mountain basins. "
                f"Evapotranspiration was estimated from eddy covariance towers at site {i}.")
        m.add_doc(i, f"paper {i}", [text])
    result = m.finish()
    terms = {t["term"]: t for t in result}
    keys = {t["key"]: t for t in result}
    assert keys["p:eddy covariance tower"]["term"] == "eddy covariance towers"     # 复数归并，显示原文写法
    assert keys["p:soil ice content"]["kind"] == "phrase"
    assert keys["w:degradation"]["kind"] == "word"
    assert "study area" not in terms                          # 全是常用词的搭配不算
    assert not any(w in t for t in terms for w in ("contributes", "substantially", "increases"))   # 动词、副词不算
    assert "catchments of area" not in terms and "baseflow in cold-region" not in terms
    assert terms["evapotranspiration"]["zh"] == "蒸散发"
    zh = {t["zh"] for t in terms.values() if t["kind"] == "glossary"}
    assert {"冰川融水", "冻土退化", "基流"} <= zh
    assert "permafrost degradation" not in [t for t, v in terms.items() if v["kind"] != "glossary"]
    assert all(len(t["examples"]) <= 3 for t in terms.values())


def test_terms_scan_job(hub):
    client, _, headers = hub
    client.post("/api/terms/scan", headers=headers)
    for _ in range(100):
        st = client.get("/api/terms", headers=headers).json()
        if st["status"]["state"] in ("done", "error"):
            break
        time.sleep(0.1)
    assert st["status"]["state"] == "done", st["status"]
    terms = st["result"]["terms"]
    assert st["result"]["n_docs"] == 2 and terms       # 第二篇既没有 PDF 也没有摘要
    assert any(t["term"] == "active layer thickness" for t in terms)


def test_decks(hub):
    import pymupdf
    client, cfg, headers = hub
    doc = pymupdf.open()
    for t in ("Permafrost and runoff", "Methods: differentiable model", "Thank you"):
        page = doc.new_page(width=960, height=540)
        page.insert_text((60, 120), t, fontsize=36)
    data = doc.tobytes()
    r = client.post("/api/decks", params={"title": "Group meeting"}, content=data,
                    headers={**headers, "Content-Type": "application/pdf"})
    assert r.status_code == 200, r.text
    meta = r.json()
    assert meta["title"] == "Group meeting" and len(meta["pages"]) == 3
    assert meta["pages"][1]["text"].startswith("Methods")
    img = client.get(f"/api/decks/{meta['id']}/pages/2.jpg", headers=headers)
    assert img.status_code == 200 and img.content[:3] == b"\xff\xd8\xff" and img.headers["content-type"] == "image/jpeg"
    assert client.get(f"/api/decks/{meta['id']}", headers=headers).json()["id"] == meta["id"]
    assert client.get("/api/decks/zzz/pages/1.jpg", headers=headers).status_code == 404
    bad = client.post("/api/decks", content=b"not a pdf", headers={**headers, "Content-Type": "application/pdf"})
    assert bad.status_code == 400 and "PDF" in bad.json()["detail"]
    assert client.delete(f"/api/decks/{meta['id']}", headers=headers).status_code == 200
    assert client.get(f"/api/decks/{meta['id']}", headers=headers).status_code == 404
