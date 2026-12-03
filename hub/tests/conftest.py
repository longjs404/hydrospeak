"""测试夹具：造一个与 EndNote 21 库结构兼容的小型 .enl（SQLite）和附件目录（改编自 LitDesk 的测试夹具）。"""
import sqlite3
import struct
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

SHIM = lambda a, b: (a.lower() > b.lower()) - (a.lower() < b.lower())  # noqa: E731
COLS = ["trash_state", "reference_type", "author", "year", "title", "secondary_title", "volume", "number", "pages",
        "keywords", "abstract", "label", "url", "notes", "research_notes", "electronic_resource_number", "rating",
        "language", "type_of_work", "custom_3", "added_to_library", "record_last_updated", "author_address"]

MD_CURRENT = """[toc]

# Paper Num： {num}

我将仔细阅读这篇文献。

---

# 文章基本信息

- **标题**: {title}
- **DOI**: {doi}

---

# 科学问题

1. 多年冻土退化如何改变寒区流域的冬季基流？

---

# 摘要

本文利用长期观测，发现活动层增厚使冷季径流增加。

---

# 研究不足

1. 站点稀疏，观测记录较短。
"""

BODY = ("Permafrost degradation increases winter baseflow in cold-region catchments. "
        "The active layer thickness has increased by about 20 cm since 1980. "
        "Glacier meltwater contributes substantially to streamflow in high mountain basins. "
        "Snowmelt runoff peaks earlier under climate warming, as shown in Fig. 2 and by Wang et al. (2019). ")


def make_library(root: Path) -> Path:
    import pymupdf
    root.mkdir(parents=True, exist_ok=True)
    enl = root / "Test.enl"
    con = sqlite3.connect(enl)
    con.create_collation("ENCI_Base", SHIM)
    con.execute("CREATE TABLE refs(id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                ", ".join((f"{c} INTEGER NOT NULL DEFAULT 0" if c in ("trash_state", "reference_type") else
                           f"{c} TEXT NOT NULL DEFAULT ''" + (" COLLATE ENCI_Base" if c in ("title", "author") else ""))
                          for c in COLS) + ")")
    con.execute("CREATE TABLE file_res(refs_id INTEGER NOT NULL, file_path TEXT NOT NULL, file_type INTEGER NOT NULL, "
                "file_pos INTEGER NOT NULL)")
    con.execute("CREATE TABLE groups(group_id INTEGER PRIMARY KEY AUTOINCREMENT, recs_stamp INT, spec BLOB, members BLOB)")
    con.execute("CREATE TABLE tag_groups(group_id INTEGER PRIMARY KEY AUTOINCREMENT, spec BLOB)")
    con.execute("CREATE TABLE tag_members(tag_ids TEXT)")
    con.execute("CREATE TABLE misc(code INT, subcode INT, value BLOB)")
    records = [
        dict(title="Impacts of degrading permafrost on streamflow in the source area of Yellow River",
             author="Ma, Qiang\rJin, Hui-Jun", year="2019", secondary_title="Advances in Climate Change Research",
             electronic_resource_number="10.1016/j.accre.2019.02.001",
             abstract="Permafrost degradation alters runoff generation and increases winter baseflow in cold regions.",
             label="冻土径流", custom_3="10201", files=[("0001/markdown.md", MD_CURRENT), ("0001/paper.pdf", "PDF")]),
        dict(title="Development of a land surface model with coupled snow and frozen soil physics",
             author="Wang, Lei\rZhou, Jing", year="2017", secondary_title="Water Resources Research",
             electronic_resource_number="10.1002/2017WR020451", custom_3="10002-粗", files=[]),
        dict(title="Glacier runoff projection under climate warming", author="Li, Hua", year="2021",
             secondary_title="Journal of Hydrology", abstract="Glacier melt runoff will peak around mid-century.",
             custom_3="", files=[("0003/main.pdf", "PDF")]),
        dict(title="A trashed record", author="Nobody", year="2000", trash_state="1", custom_3="10999", files=[]),
    ]
    pdf_root = root / "Test.Data" / "PDF"
    for r in records:
        files = r.pop("files", [])
        r.setdefault("reference_type", 0)
        r["trash_state"] = int(r.get("trash_state", 0))
        r.setdefault("added_to_library", "1790000000")
        r.setdefault("record_last_updated", "1790000000")
        cols = list(r)
        cur = con.execute(f"insert into refs({','.join(cols)}) values({','.join('?' * len(cols))})", [r[c] for c in cols])
        rid = cur.lastrowid
        con.execute("insert into tag_members(rowid, tag_ids) values(?, ?)", (rid, ""))
        for pos, (rel, content) in enumerate(files):
            con.execute("insert into file_res values(?,?,?,?)", (rid, rel, 1 if rel.endswith(".pdf") else 0, pos))
            p = pdf_root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            if content == "PDF":
                doc = pymupdf.open()
                for k in range(3):
                    page = doc.new_page()
                    page.insert_textbox(pymupdf.Rect(60, 40, 540, 60), "Journal of Testing 12 (2024) 1-10", fontsize=8)
                    page.insert_textbox(pymupdf.Rect(60, 70, 540, 90), ["1. Introduction", "2. Results", "3. Discussion"][k],
                                        fontsize=11)
                    page.insert_textbox(pymupdf.Rect(60, 100, 540, 780), (r["title"] + ". ") + BODY * 4, fontsize=10)
                doc.save(p)
                doc.close()
            else:
                num = (r.get("custom_3") or "").split("-")[0]
                p.write_text(content.format(num=num, title=r["title"], doi=r.get("electronic_resource_number", "")),
                             encoding="utf-8", newline="\r\n")
    spec = b"<group><name>frozen</name><id>G-1</id><type>TYPE;3</type></group>"
    con.execute("insert into groups(recs_stamp, spec, members) values(1, ?, ?)", (spec, struct.pack("<4I", 0x02000000, 2, 1, 2)))
    con.commit()
    con.close()
    return enl


@pytest.fixture()
def hub(tmp_path, monkeypatch):
    """返回 (TestClient, cfg, 认证头)。"""
    from fastapi.testclient import TestClient

    from hydrospeak_hub import config
    from hydrospeak_hub.server import create_app
    home = tmp_path / "hubhome"
    monkeypatch.setenv("HYDROSPEAK_HUB_HOME", str(home))
    enl = make_library(tmp_path / "lib")
    cfg = config.load(home)
    cfg["library"]["enl_path"] = str(enl)
    config.save(cfg, home)
    client = TestClient(create_app(cfg, home))
    return client, cfg, {"Authorization": f"Bearer {cfg['token']}"}
