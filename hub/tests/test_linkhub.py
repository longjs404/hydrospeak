"""Hub 读联动目录里 LitDesk 发来的生词表（kind=vocab），写成同步事件；结果必须和应用端（wordbooks.dart）一致。"""
import json
from pathlib import Path

from hydrospeak_hub.linkhub import DEVICE_ID, LinkHubImporter, as_int, iso_millis, vocab_docs, word_key
from hydrospeak_hub.syncstore import SyncStore

FIXTURES = Path(__file__).resolve().parents[2] / "app" / "test" / "fixtures" / "linkhub_vocab"


def fixture(name: str) -> dict:
    return json.loads((FIXTURES / name).read_text(encoding="utf-8"))


def test_vocab_docs_match_app():
    """和 app/test/wordbook_test.dart 用同一组数据：电脑版和 Hub 谁先导入，结果都一样。"""
    expected = fixture("expected.json")
    state = {"wordbook": {}, "wordbook_word": {}}
    for name, key in [("item1.json", "after_item1"), ("item2.json", "after_item2"), ("item3_nolistid.json", "after_item3")]:
        for coll, did, data in vocab_docs(fixture(name), lambda c, i: state[c].get(i)):
            state[coll][did] = data
        assert json.loads(json.dumps(state)) == expected[key], key


def test_helpers_follow_dart_rules():
    assert word_key("  Snow   Water - Equivalent ") == "snow water-equivalent"
    assert as_int(" 12 ") == 12 and as_int("0x1F") == 31 and as_int("1_000") == 0 and as_int("１２") == 0
    assert as_int(True) == 0 and as_int(9000.0) == 9000 and as_int(None) == 0
    assert iso_millis("2026-12-11T10:00:00+08:00") == 1796954400000
    assert iso_millis("2026-12-12T11:00:00Z") == 1797073200000
    assert iso_millis("not a time") == 0


def _write(p: Path, data) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(data if isinstance(data, str) else json.dumps(data, ensure_ascii=False), encoding="utf-8")


def test_importer_inbox_words_and_register(tmp_path):
    store = SyncStore(tmp_path / "sync.db")
    hub_dir = tmp_path / "LinkHub"
    inbox = hub_dir / "inbox" / "hydrospeak"
    _write(inbox / "001.json", fixture("item1.json"))
    sentence = {**fixture("item1.json"), "kind": "sentence", "text": "A sentence for the desktop app."}
    _write(inbox / "002.json", sentence)
    _write(inbox / "003.json", "{broken")
    _write(inbox / "004.json", {**fixture("item2.json"), "extra": {"list_id": "x", "items": []}})
    imp = LinkHubImporter(store, {"enabled": True, "dir": str(hub_dir)})

    res = imp.run_once()
    assert res["imported"] == 1
    assert (inbox / "done" / "001.json").exists()
    assert (inbox / "002.json").exists(), "sentence 留给电脑版"
    assert (inbox / "003.json").exists(), "坏文件留给电脑版移到 failed"
    assert (inbox / "failed" / "004.error.txt").read_text(encoding="utf-8") == "生词表是空的"
    books = store.docs("wordbook")
    assert books["litdesk:paper-12"][1]["title"] == "Yang 2021 冻土退化与冬季基流"
    words = {k: v[1] for k, v in store.docs("wordbook_word").items()}
    assert words == fixture("expected.json")["after_item1"]["wordbook_word"]
    pulled = store.pull(0)["events"]
    assert {e["device_id"] for e in pulled} == {DEVICE_ID}
    assert [e["seq"] for e in pulled] == list(range(len(pulled)))

    # 同一条再来一次：内容没变，不写新事件；更新的条目只写变了的文档
    _write(inbox / "005.json", fixture("item1.json"))
    n = store.stats()["events"]
    imp.run_once()
    assert store.stats()["events"] == n
    _write(inbox / "006.json", fixture("item2.json"))
    imp.run_once()
    assert store.stats()["events"] == n + 4, "单词本 + talik、suprapermafrost water、attribute to"
    assert store.docs("wordbook_word")["litdesk:paper-12|talik"][1]["zh"] == "融区（多年冻土中的不冻层）"
    assert max(e["seq"] for e in store.pull(0)["events"]) == n + 3

    # 登记：没有 apps/hydrospeak.json 时登记一份，只接收 vocab；已有的（电脑版写的）不动
    reg = json.loads((hub_dir / "apps" / "hydrospeak.json").read_text(encoding="utf-8"))
    assert reg["accepts"] == ["vocab"] and reg["via"] == "hub" and reg["scheme"] == "hydrospeak"
    _write(hub_dir / "apps" / "hydrospeak.json", {"format": "linkhub-app", "app": "hydrospeak", "accepts": ["sentence", "vocab"]})
    imp.run_once()
    assert json.loads((hub_dir / "apps" / "hydrospeak.json").read_text(encoding="utf-8"))["accepts"] == ["sentence", "vocab"]

    # words.json：手机上标认识、学新词后，电脑版没开也更新
    store.push("android-phone-1", [
        {"id": "ev-known-0001", "seq": 0, "ts": 1797000000000, "type": "doc.put",
         "data": {"coll": "known", "id": "recession", "data": {"known": True}}},
        {"id": "ev-card-00001", "seq": 1, "ts": 1797000000001, "type": "card.add",
         "data": {"card_id": "c1", "kind": "term", "front": "融区", "back": "Talik"}},
        {"id": "ev-card-00002", "seq": 2, "ts": 1797000000002, "type": "card.add",
         "data": {"card_id": "c2", "kind": "sentence", "front": "", "back": "A sentence."}},
        {"id": "ev-card-00003", "seq": 3, "ts": 1797000000003, "type": "card.add",
         "data": {"card_id": "c3", "kind": "word", "front": "", "back": "deleted word"}},
        {"id": "ev-card-00004", "seq": 4, "ts": 1797000000004, "type": "card.delete", "data": {"card_id": "c3"}},
    ])
    imp.run_once()
    words_json = json.loads((hub_dir / "hydrospeak" / "words.json").read_text(encoding="utf-8"))
    assert words_json["format"] == "hydrospeak-words"
    assert words_json["known"] == ["recession"]
    assert words_json["learning"] == ["talik"]
    assert imp.write_words() is False, "没变化不重写"


def test_api_run_and_phone_pull(hub, tmp_path):
    from fastapi.testclient import TestClient

    from hydrospeak_hub.server import create_app
    _, cfg, auth = hub
    hub_dir = tmp_path / "LH"
    _write(hub_dir / "inbox" / "hydrospeak" / "a.json", fixture("item3_nolistid.json"))
    cfg = {**cfg, "linkhub": {"enabled": True, "dir": str(hub_dir)}, "server": {**cfg["server"], "background": False}}
    client = TestClient(create_app(cfg, tmp_path / "home2"))
    r = client.post("/api/linkhub/run", headers=auth)
    assert r.status_code == 200 and r.json()["imported"] == 1
    assert client.get("/api/info", headers=auth).json()["linkhub"]["imported"] == 1
    events = client.get("/api/sync/pull", params={"after": 0, "exclude": "android-phone"}, headers=auth).json()["events"]
    ids = {e["data"]["id"] for e in events if e["type"] == "doc.put"}
    assert any(i.startswith("litdesk:list-") and i.endswith("|sublimation") for i in ids)
    assert client.post("/api/linkhub/run").status_code == 401
