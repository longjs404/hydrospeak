"""全库检索表：词形还原、词分类、原句排序、增量更新、没有 FTS5 时也能查；接口。"""
import time

import pytest

from hydrospeak_hub import corpus as corpus_mod
from hydrospeak_hub.corpus import CorpusIndex, Lemmatizer, sentence_ok
from hydrospeak_hub.terms import load_zipf

S = {
    "perm": "Permafrost degradation substantially increases winter baseflow in cold-region catchments.",
    "alt": "The active layer thickness has increased markedly over recent decades across the study area.",
    "attr": "The observed decline in streamflow was largely attributed to enhanced evapotranspiration under warming.",
    "attr2": "These changes are attributable to the long-term warming trend rather than to precipitation variability.",
    "exa": "Rising air temperature may exacerbate permafrost thaw and alter the seasonal distribution of runoff.",
    "tib": "Field observations on the Tibetan Plateau were collected by the Tibetan Plateau monitoring network.",
    "water": "Water and water vapour in the water cycle were measured with water sensors near the water table.",
    "subst": "A substantial fraction of annual runoff originates from glacier melt in the upper basins.",
    "lt": "Long-term records show that the active layer thickness responds to summer air temperature.",
}


def paper(*keys, extra=""):
    return [(1, " ".join(S[k] for k in keys) + (" " + extra if extra else ""))]


class FakeLibrary:
    def __init__(self, root, docs):
        self.root, self.docs = root, docs
        for rid, d in docs.items():
            if d["paras"] is not None:
                (root / f"{rid}.pdf").write_text(str(d["paras"]), encoding="utf-8")

    def papers(self):
        return [{"id": rid, "year": d.get("year", "2024"), "title": d["title"], "has_pdf": d["paras"] is not None}
                for rid, d in self.docs.items()]

    def docs_for_mining(self):
        return [(rid, d["title"], d.get("abstract", ""), d["paras"] is not None) for rid, d in self.docs.items()]

    def pdf_file(self, rid):
        return self.root / f"{rid}.pdf"

    def paper_text(self, rid):
        return {"paras": [{"page": p, "text": t, "kind": "p"} for p, t in self.docs[rid]["paras"]]}


@pytest.fixture
def lib(tmp_path):
    docs = {
        1: {"title": "Permafrost and baseflow", "paras": paper("perm", "alt", "attr", "tib", "water", "exa")},
        2: {"title": "Active layer trends", "paras": paper("alt", "attr2", "subst", "perm", "tib", "lt")},
        3: {"title": "Glacier melt runoff", "paras": paper("subst", "exa", "attr", "water", "lt")},
        4: {"title": "Evapotranspiration and streamflow", "paras": paper("attr", "attr2", "perm", "exa", "subst", "tib")},
        5: {"title": "Only an abstract", "paras": None, "abstract": S["alt"] + " " + S["perm"]},
    }
    root = tmp_path / "lib"
    root.mkdir()
    return FakeLibrary(root, docs)


def build(lib, tmp_path, **kw) -> CorpusIndex:
    c = CorpusIndex(lib, tmp_path / "home", **kw)
    c.start()
    c.wait(60)
    assert c.status()["state"] == "done", c.status()
    return c


def test_lemmatizer():
    lem = Lemmatizer(load_zipf())
    cases = {"increases": "increase", "studies": "study", "analyses": "analysis", "melting": "melt", "attributed": "attribute",
             "data": "data", "frozen": "frozen", "glaciers": "glacier", "fluxes": "flux", "series": "series",
             "long-term": "long-term", "rose": "rise", "spring": "spring", "string": "string", "basins": "basin",
             "catchments": "catchment", "decades": "decade", "processes": "process", "species": "species"}
    for w, want in cases.items():
        assert lem(w) == want, w
    forms = lem.forms_of("attribute")
    assert {"attribute", "attributes", "attributed", "attributing"} <= set(forms)
    assert "studies" in lem.forms_of("study") and "analyses" in lem.forms_of("analysis")


def test_sentence_filter():
    assert sentence_ok(S["perm"])
    assert not sentence_ok("Fig. 3")
    assert not sentence_ok("the end of a sentence without capital letter at the start of it.")
    assert not sentence_ok("1990 2000 2010 2020 1.2 3.4 5.6 7.8 9.0 (a) (b) (c) (d) 12 13 14.")


def test_build_vocab_and_sentences(lib, tmp_path):
    c = build(lib, tmp_path)
    st = c.status()
    assert st["n_docs"] == 5 and st["n_sents"] > 20 and st["n_words"] > 5 and st["fts"] is True
    items = {x["w"]: x for x in c.vocab(limit=500)["items"]}
    assert items["permafrost"]["kind"] == "term" and items["permafrost"]["df"] == 5
    assert items["evapotranspiration"]["kind"] == "term"
    assert items["substantial"]["kind"] == "academic" and items["substantial"]["zh"]
    assert items["exacerbate"]["kind"] == "academic" and items["exacerbate"]["ipa"]
    assert items["attribute"]["freq"] == 3 and items["attribute"]["df"] == 3, "attributed 归到 attribute"
    assert items["active layer thickness"]["kind"] == "phrase"
    assert items["long-term"]["kind"] == "phrase"
    for w in ("water", "tibetan", "plateau", "the", "were"):
        assert w not in items, w
    # 分类、排序、搜索
    terms = c.vocab(kind="term")
    assert terms["items"] and all(x["kind"] == "term" for x in terms["items"])
    assert terms["counts"]["academic"] >= 2
    dfs = [x["df"] for x in c.vocab(sort="df", limit=500)["items"]]
    assert dfs == sorted(dfs, reverse=True)
    assert c.vocab(q="evapo")["items"][0]["w"] == "evapotranspiration"
    assert [x["w"] for x in c.vocab(sort="alpha", limit=3)["items"]] == sorted(x["w"] for x in c.vocab(sort="alpha", limit=3)["items"])

    # 原句：各种变形都找得到，标出命中位置；同一篇不扎堆；完全相同的句子只出一次
    r = c.sentences("attribute")
    assert r["total"] == 1, "attributed 的句子（各篇重复的只算一次）；attributable 是另一个词"
    assert r["items"][0]["text"] == S["attr"]
    assert c.sentences("attributable")["items"][0]["text"] == S["attr2"]
    for x in r["items"]:
        a, b = x["spans"][0]
        assert x["text"][a:b].lower().startswith("attribut")
        assert x["title"] and x["rid"] in (1, 2, 3, 4)
    r = c.sentences("active layer thickness")
    assert r["total"] == 2 and all("active layer thickness" in x["text"] for x in r["items"])
    r = c.sentences("long-term")
    assert r["total"] == 2 and all("ong-term" in x["text"] for x in r["items"])
    assert c.sentences("nonexistentword")["total"] == 0
    assert c.sentences("  ")["total"] == 0
    # 分页
    p1, p2 = c.sentences("permafrost", limit=1), c.sentences("permafrost", offset=1, limit=1)
    assert p1["items"][0]["id"] != p2["items"][0]["id"]


def test_incremental_and_known(lib, tmp_path):
    c = build(lib, tmp_path, known=lambda: {"permafrost"})
    # 什么都没变：不用再读
    c.start()
    c.wait(60)
    assert c.status()["total"] == 0
    # 改一篇、删一篇
    time.sleep(0.02)
    lib.docs[3]["paras"] = paper("subst", "exa", "lt", extra="Thermokarst lakes expanded rapidly across the warming lowlands during the past two decades.")
    (lib.root / "3.pdf").write_text("changed", encoding="utf-8")
    del lib.docs[4]
    c.start()
    c.wait(60)
    st = c.status()
    assert st["total"] == 1 and st["n_docs"] == 4
    assert c.sentences("thermokarst")["total"] == 1
    assert all(x["rid"] != 4 for x in c.sentences("evapotranspiration")["items"])
    # 已认识的词可以隐藏
    assert "permafrost" in {x["w"] for x in c.vocab(limit=500)["items"]}
    assert "permafrost" not in {x["w"] for x in c.vocab(limit=500, hide_known=True)["items"]}


def test_without_fts(lib, tmp_path, monkeypatch):
    monkeypatch.setattr(corpus_mod, "_fts_available", lambda: False)
    c = build(lib, tmp_path)
    assert c.status()["fts"] is False
    assert c.sentences("attribute")["total"] == 1
    assert c.sentences("active layer thickness")["total"] == 2


def test_api(hub):
    client, cfg, headers = hub
    r = client.post("/api/corpus/build", headers=headers)
    assert r.status_code == 200
    client.app.state.corpus.wait(120)
    st = client.get("/api/corpus/status", headers=headers).json()
    assert st["state"] == "done" and st["n_docs"] >= 2 and st["n_sents"] > 0
    v = client.get("/api/corpus/vocab?limit=500", headers=headers).json()
    words = {x["w"] for x in v["items"]}
    assert "baseflow" in words or "permafrost" in words
    s = client.get("/api/corpus/sentences", params={"q": "baseflow"}, headers=headers).json()
    assert s["total"] >= 1 and s["items"][0]["title"]
    assert client.get("/api/corpus/vocab", headers={}).status_code == 401
