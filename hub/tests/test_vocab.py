from pathlib import Path

import pymupdf
import pytest

from hydrospeak_hub import annotate, vocab

TEXT_P1 = ("Warming may exacerbate the heterogeneity of evapotranspiration in alpine river basins. "
           "The active layer thickness increased, albeit slowly, over the Tibetan Plateau. Rainfall was "
           "measured daily. Heterogeneity remains ubiquitous in mountain basins.")
TEXT_P2 = ("These processes exacerbate drought. The basin response is ubiquitous.\n"
           "References\n"
           "Wang, L. (2019) Ubiquitous heterogeneity in permafrost basins. J. Hydrol.")


def _pdf(path: Path) -> Path:
    doc = pymupdf.open()
    for text in (TEXT_P1, TEXT_P2):
        page = doc.new_page(width=420, height=600)
        page.insert_textbox(pymupdf.Rect(40, 40, 380, 560), text, fontsize=11)
    doc.save(path)
    doc.close()
    return path


def test_dictionary_lookup():
    d = vocab.dictionary()
    e = d.lookup("basins")
    assert e["lemma"] == "basin" and "盆地" in e["zh"] and e["ipa"]
    assert d.lookup("exacerbating")["lemma"] == "exacerbate"
    assert d.lookup("ﬁeld")["lemma"] == "field"                 # 连字 fi
    assert d.lookup("Albeit")["zh"].startswith("conj.")
    assert d.lookup("qwzxv") is None


def test_select_terms_words_and_known():
    paras = [{"i": 0, "page": 1, "text": TEXT_P1, "kind": "p"}]
    items = {i["key"]: i for i in vocab.select(paras, [])}
    # 术语表里的术语（中文取术语表的专业译名），多词术语整体匹配
    assert items["tibetan plateau"]["kind"] == "term" and items["tibetan plateau"]["zh"] == "青藏高原"
    assert items["evapotranspiration"]["kind"] == "term"
    assert vocab.select(paras, [], level=1)[0]["key"] == "active layer thickness"
    # 术语表里有的词按术语标（中文用专业译名）；术语和难词都按原形合并计数
    assert items["heterogeneity"]["kind"] == "term" and items["heterogeneity"]["zh"] == "异质性"
    assert items["heterogeneity"]["count"] == 2
    # 只由简单词组成的术语（basin、rainfall）不标；术语里有难词才标
    assert "basin" not in items and items["alpine"]["zh"].startswith("高山")
    assert items["exacerbate"]["kind"] == "word"
    assert items["exacerbate"]["zh"] and items["exacerbate"]["ipa"]
    assert "albeit" in items and "ubiquitous" in items
    # 常见词、句中大写的地名不算难词
    assert "rainfall" not in items and "measured" not in items and "mountain" not in items
    first = vocab.select(paras, [], level=3)
    assert len(first) < len(items) + 1
    # 标为“已认识”的词、个人术语库里的译名
    events = [("doc.put", {"coll": "known", "id": "exacerbate", "data": {"known": True}}, 1),
              ("doc.put", {"coll": "known", "id": "albeit", "data": {"known": True}}, 2),
              ("doc.put", {"coll": "known", "id": "albeit", "data": {"known": False}}, 3),
              ("doc.put", {"coll": "other", "id": "ubiquitous", "data": {"known": True}}, 3),
              ("term.upsert", {"term": "active layer thickness", "zh": "活动层厚度", "ipa": "ˈæktɪv ˈleɪɚ ˈθɪknəs"}, 4)]
    items2 = {i["key"]: i for i in vocab.select(paras, events)}
    assert "exacerbate" not in items2 and "albeit" in items2 and "ubiquitous" in items2
    # 个人术语库里的术语总会标出（哪怕都是简单词），用你自己的译名和音标
    assert items2["active layer thickness"]["zh"] == "活动层厚度"
    assert items2["active layer thickness"]["ipa"].startswith("ˈæktɪv")


def _ours(pdf: Path) -> list:
    doc = pymupdf.open(pdf)
    out = [(p.number + 1, a.type[1], a.info["content"]) for p in doc for a in (p.annots() or [])
           if a.info.get("title") == annotate.MARK]
    doc.close()
    return out


def test_annotate_pdf_roundtrip(tmp_path):
    pdf = _pdf(tmp_path / "paper.pdf")
    original = pdf.read_bytes()
    # 你自己的批注要保留
    doc = pymupdf.open(pdf)
    mine = doc[0].add_text_annot((30, 30), "my own note")
    mine.set_info(title="Longjs")
    mine.update()
    doc.saveIncr()
    doc.close()
    with_mine = pdf.read_bytes()
    paras = [{"i": 0, "page": 1, "text": TEXT_P1}, {"i": 1, "page": 2, "text": TEXT_P2}]
    items = vocab.select(paras, [])
    res = annotate.annotate(pdf, items, tmp_path / "bk", density="page")
    assert res["added"] >= 6 and res["removed"] == 0 and 1 in res["pages"]
    marks = _ours(pdf)
    contents = " | ".join(c for _, _, c in marks)
    assert "exacerbate" in contents and "/" in contents          # 释义后附美式音标
    assert all(t == "Highlight" for _, t, _ in marks)
    # 每页同一个词只标一次；参考文献部分不标
    p1 = [c for p, _, c in marks if p == 1]
    assert sum(1 for c in p1 if c.startswith("heterogeneity")) == 1
    p2 = [c for p, _, c in marks if p == 2]
    assert len(p2) <= 3 and not any("permafrost" in c for c in p2)
    # 增量保存：原文件内容原封不动，只在末尾追加
    assert pdf.read_bytes().startswith(with_mine)
    # 备份的是第一次标注前的文件
    assert (tmp_path / "bk" / "paper.pdf").read_bytes() == with_mine
    # 重复标注会先去掉旧标注，不会越标越多
    res2 = annotate.annotate(pdf, items, tmp_path / "bk", density="page")
    assert res2["removed"] == res["added"] and len(_ours(pdf)) == res2["added"]
    assert annotate.count(pdf) == {"count": res2["added"], "others": 1}
    # 下划线样式、全文只标一次
    res3 = annotate.annotate(pdf, items, None, density="doc", style="underline")
    assert all(t == "Underline" for _, t, _ in _ours(pdf)) and res3["added"] <= res2["added"]
    # 去掉标注：只去掉 HydroSpeak 的
    assert annotate.remove(pdf)["removed"] == res3["added"]
    assert annotate.count(pdf) == {"count": 0, "others": 1}
    # 恢复备份
    annotate.restore(pdf, tmp_path / "bk")
    assert pdf.read_bytes() == with_mine
    assert original != with_mine


def test_annotate_hyphenated_and_full_save(tmp_path):
    pdf = tmp_path / "h.pdf"
    doc = pymupdf.open()
    page = doc.new_page(width=300, height=300)
    page.insert_text((20, 40), "Rates of evapo-", fontsize=11)
    page.insert_text((20, 56), "transpiration exacerbate losses.", fontsize=11)
    doc.save(pdf)
    doc.close()
    items = [{"key": "evapotranspiration", "kind": "term", "text": "evapotranspiration", "zh": "蒸散发", "ipa": ""},
             {"key": "exacerbate", "kind": "word", "text": "exacerbate", "zh": "使恶化", "ipa": "ɪgˈzæsɚˌbeɪt"}]
    res = annotate.annotate(pdf, items, None)
    assert res["added"] == 2
    doc = pymupdf.open(pdf)
    rects = [a.vertices for a in doc[0].annots()]
    doc.close()
    assert max(len(v) for v in rects) == 8                      # 跨行的词：两段高亮


def test_annotate_errors(tmp_path):
    with pytest.raises(annotate.AnnotateError):
        annotate.annotate(tmp_path / "missing.pdf", [], None)
    with pytest.raises(annotate.AnnotateError):
        annotate.restore(_pdf(tmp_path / "p.pdf"), tmp_path / "nobackup")


def test_vocab_api(hub):
    client, cfg, headers = hub
    papers = client.get("/api/papers", headers=headers).json()["papers"]
    rid = next(p["id"] for p in papers if p["has_pdf"])
    r = client.get(f"/api/papers/{rid}/vocab", headers=headers)
    assert r.status_code == 200
    items = r.json()["items"]
    assert any(i["kind"] == "term" for i in items)
    r = client.post(f"/api/papers/{rid}/annotations", headers=headers, json={"items": items[:5]})
    assert r.status_code == 200, r.text
    added = r.json()["added"]
    assert added >= 1
    st = client.get(f"/api/papers/{rid}/annotations", headers=headers).json()
    assert st["count"] == added and st["backup"] is True
    listed = {p["id"]: p for p in client.get("/api/papers", headers=headers).json()["papers"]}
    assert listed[rid]["annotated"] == added
    # 标为已认识后不再出现
    key = items[0]["key"]
    r = client.post("/api/sync/push", headers=headers, json={"device_id": "win-test-device-01", "events": [
        {"id": "known-001", "device_id": "win-test-device-01", "seq": 1, "ts": 5, "type": "doc.put",
         "data": {"coll": "known", "id": key, "data": {"known": True}}}]})
    assert r.status_code == 200, r.text
    keys = {i["key"] for i in client.get(f"/api/papers/{rid}/vocab", headers=headers).json()["items"]}
    assert key not in keys
    assert client.delete(f"/api/papers/{rid}/annotations", headers=headers).json()["removed"] == added
    assert client.post(f"/api/papers/{rid}/annotations", headers=headers, json={"items": []}).status_code == 400
    assert client.get("/api/dict", params={"w": "basins"}, headers=headers).json()["entry"]["lemma"] == "basin"
