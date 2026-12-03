"""只读读取 EndNote 20/21 的 .enl 文献库。源自 LitDesk（litdesk/endnote/reader.py），保持同步修改。


已核实的事实（基于用户提供的 EndNote 21 库 DailyRead.enl）：
  * .enl 是 SQLite 3 数据库；题录在 refs 表，附件在 file_res 表（路径相对于 <库名>.Data/PDF）。
  * 部分列使用 EndNote 私有排序规则（ENCI_Base、ENCIN_zh_CN），读取时需注册同名排序规则才能打开相关表。
  * refs 表上有触发器调用 EndNote 私有函数 EN_MAKE_SORT_KEY，外部程序改写 refs 不安全——本模块从不写入。
  * 分组成员（groups.members）是小端 uint32 数组：[头, 数量, 记录号...]；Tags 在 tag_groups / tag_members。
未核实因而不使用的：read_status 字段的取值含义；reference_type 各代码的含义（仅 0 对应期刊论文有数据支持）。

读取方式：先用 SQLite 在线备份接口把 .enl 复制成快照，再只读打开快照，不长时间占用原库。
"""
from __future__ import annotations

import html
import os
import re
import sqlite3
import struct
import time
from dataclasses import dataclass, field
from pathlib import Path

BUILTIN_COLLATIONS = {"BINARY", "NOCASE", "RTRIM"}
REFS_REQUIRED = ["id", "trash_state", "reference_type", "author", "year", "title", "secondary_title", "volume",
                 "number", "pages", "keywords", "abstract", "label", "url", "notes",
                 "electronic_resource_number", "added_to_library", "record_last_updated"]
REFS_OPTIONAL = ["research_notes", "rating", "language", "type_of_work", "author_address"]
FIELD_NAME_RE = re.compile(r"^[a-z][a-z0-9_]*$")


class EndNoteError(Exception):
    pass


@dataclass
class EnRecord:
    enl_id: int
    trashed: bool
    ref_type: int
    title: str
    authors: list
    year: int | None
    journal: str
    volume: str
    issue: str
    pages: str
    doi: str
    urls: list
    abstract: str
    keywords: list
    label: str
    notes: str
    research_notes: str
    readnum_raw: str
    rating: int | None
    language: str
    type_of_work: str
    added_at: int | None
    updated_at: int | None
    doi_raw: str = ""
    author_address: str = ""
    attachments: list = field(default_factory=list)   # [(rel_path, pos)]
    groups: list = field(default_factory=list)
    tags: list = field(default_factory=list)


def _shim(a: str, b: str) -> int:
    a, b = a.casefold(), b.casefold()
    return (a > b) - (a < b)


def _uri(path: Path) -> str:
    return Path(path).resolve().as_uri() + "?mode=ro"


def _stat(p: Path):
    st = p.stat()
    return st.st_size, st.st_mtime_ns


def _raw_copy(src: Path, dst: Path) -> None:
    """按字节读写的复制。不用 shutil.copy*：Windows 上它走系统的 CopyFile，
    源文件被别的程序（EndNote）以写方式打开时会报“文件正被占用”，而普通的只读打开是允许的。"""
    with open(src, "rb") as fi, open(dst, "wb") as fo:
        while True:
            buf = fi.read(1 << 20)
            if not buf:
                break
            fo.write(buf)


def _remove(*paths: Path) -> None:
    for p in paths:
        for q in (p, Path(str(p) + "-journal"), Path(str(p) + "-wal"), Path(str(p) + "-shm")):
            try:
                q.unlink()
            except OSError:
                pass


def _check_copy(tmp: Path) -> None:
    """打开副本做完整性检查。副本旁边若带着未完成事务的日志，SQLite 会在这一步把它回滚到一致状态。"""
    con = sqlite3.connect(tmp)
    try:
        names = set()
        for (sql,) in con.execute("select sql from sqlite_master where sql is not null").fetchall():
            names.update(re.findall(r"COLLATE\s+([A-Za-z_][A-Za-z0-9_]*)", sql, re.I))
        for n in names:
            if n.upper() not in BUILTIN_COLLATIONS:
                con.create_collation(n, _shim)
        ok = con.execute("pragma quick_check").fetchone()[0]
        if ok != "ok":
            raise sqlite3.DatabaseError(f"完整性检查未通过：{ok}")
        con.execute("select count(*) from sqlite_master").fetchone()
    finally:
        con.close()


def _snap_backup(enl: Path, tmp: Path, timeout: float) -> None:
    """SQLite 在线备份。库被别的程序锁住时，Python 的 backup() 会无限期重试，
    所以这里用进度回调设一个期限：超过期限仍然拿不到锁就放弃，改用别的方式。"""
    src = sqlite3.connect(_uri(enl), uri=True, timeout=min(1.0, timeout))
    deadline = time.monotonic() + timeout

    def progress(status, remaining, total):
        if status in (5, 6) and time.monotonic() > deadline:      # 5=SQLITE_BUSY, 6=SQLITE_LOCKED
            raise sqlite3.OperationalError("database is locked（库正被别的程序占用）")

    try:
        dst = sqlite3.connect(tmp)
        try:
            src.backup(dst, progress=progress, sleep=0.1)
        finally:
            dst.close()
    finally:
        src.close()


def _snap_copy(enl: Path, tmp: Path) -> None:
    """EndNote 开着并占用库时用：直接复制库文件及其事务日志，再由 SQLite 在副本上恢复一致状态。
    复制前后文件大小和修改时间有变化（说明 EndNote 正在写）就重来，最多三次。"""
    last = None
    for attempt in range(3):
        _remove(tmp)
        before = _stat(enl)
        _raw_copy(enl, tmp)
        for suffix in ("-journal", "-wal", "-shm"):
            side = Path(str(enl) + suffix)
            if side.exists():
                try:
                    _raw_copy(side, Path(str(tmp) + suffix))
                except OSError:
                    pass
        if _stat(enl) != before:
            last = EndNoteError("复制过程中库文件发生了变化")
            time.sleep(0.6)
            continue
        try:
            _check_copy(tmp)
            return
        except sqlite3.Error as e:
            last = e
            time.sleep(0.6)
    raise last or EndNoteError("复制失败")


def _snap_immutable(enl: Path, tmp: Path) -> None:
    """不加任何锁地读取（SQLite 的 immutable 方式），再检查完整性。"""
    src = sqlite3.connect(Path(enl).resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
    try:
        dst = sqlite3.connect(tmp)
        try:
            src.backup(dst)
        finally:
            dst.close()
    finally:
        src.close()
    _check_copy(tmp)


METHOD_NAMES = {"backup": "只读快照", "copy": "直接复制（库正被占用）", "immutable": "免锁读取（库正被占用）"}


def take_snapshot(enl_path: Path, dest: Path, timeout: float = 2.5) -> dict:
    """把 .enl 一致性地复制到 dest，不需要关闭 EndNote。返回 {method, size, mtime, attempts}。

    依次尝试三种方式，前一种失败才用后一种：
      1. backup    SQLite 在线备份（EndNote 没开，或开着但没有独占库时）
      2. copy      按字节复制库文件和事务日志，在副本上恢复并检查完整性
      3. immutable 免锁读取后检查完整性
    三种都不行时抛出 EndNoteError，并带上每种方式的失败原因。任何方式都不会写原库。
    """
    enl_path = Path(enl_path)
    if not enl_path.is_file():
        raise EndNoteError(f"找不到文献库文件：{enl_path}")
    try:
        with open(enl_path, "rb") as f:
            head = f.read(16)
    except OSError as e:
        raise EndNoteError(f"无法打开文献库文件（{e}）。如果 EndNote 正开着这个库，请关闭后重试。")
    if not head.startswith(b"SQLite format 3\x00"):
        raise EndNoteError("这个 .enl 不是 SQLite 格式，可能是旧版 EndNote 的库，本软件无法读取。")
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(".tmp")
    attempts = []
    for method, fn in (("backup", lambda: _snap_backup(enl_path, tmp, timeout)),
                       ("copy", lambda: _snap_copy(enl_path, tmp)),
                       ("immutable", lambda: _snap_immutable(enl_path, tmp))):
        _remove(tmp)
        try:
            fn()
        except (sqlite3.Error, OSError, EndNoteError) as e:
            attempts.append({"method": method, "error": f"{type(e).__name__}: {e}"})
            continue
        _remove(dest)
        os.replace(tmp, dest)
        _remove(tmp)
        st = enl_path.stat()
        return {"method": method, "size": st.st_size, "mtime": st.st_mtime, "attempts": attempts}
    _remove(tmp)
    detail = "；".join(f"{METHOD_NAMES[a['method']]}：{a['error']}" for a in attempts)
    raise EndNoteError(f"三种读取方式都没有成功（{detail}）。请关闭 EndNote 后重试，并把这段信息反馈给开发者。")


def _open(path: Path) -> sqlite3.Connection:
    con = sqlite3.connect(_uri(path), uri=True)
    con.row_factory = sqlite3.Row
    names = set()
    for (sql,) in con.execute("select sql from sqlite_master where sql is not null").fetchall():
        names.update(re.findall(r"COLLATE\s+([A-Za-z_][A-Za-z0-9_]*)", sql, re.I))
    for n in names:
        if n.upper() not in BUILTIN_COLLATIONS:
            con.create_collation(n, _shim)
    return con


def open_snapshot(path: Path) -> sqlite3.Connection:
    return _open(path)


def check_schema(con: sqlite3.Connection, extra_fields: list) -> dict:
    """核对快照是否具备本软件依赖的表和列；不具备就明确报告，而不是硬读。"""
    tables = {r[0] for r in con.execute("select name from sqlite_master where type='table'")}
    problems = []
    cols = set()
    if "refs" not in tables:
        problems.append("缺少 refs 表")
    else:
        cols = {r[1] for r in con.execute("pragma table_info(refs)")}
        miss = [c for c in REFS_REQUIRED + list(extra_fields) if c not in cols]
        if miss:
            problems.append("refs 表缺少列：" + ", ".join(miss))
    if "file_res" not in tables:
        problems.append("缺少 file_res 表（附件）")
    return {"ok": not problems, "problems": problems, "tables": sorted(tables), "refs_columns": sorted(cols),
            "has_groups": "groups" in tables, "has_tags": {"tag_groups", "tag_members"} <= tables}


def _lines(v) -> list:
    return [s.strip() for s in re.split(r"[\r\n]+", v or "") if s.strip()]


def _text(v) -> str:
    return (v or "").replace("\r\n", "\n").replace("\r", "\n").strip()


def clean_doi(v: str, urls: list | None = None) -> str:
    v = (v or "").strip()
    v = re.sub(r"^(https?://(dx\.)?doi\.org/|doi:\s*)", "", v, flags=re.I).strip().lower()
    if not v and urls:
        for u in urls:
            m = re.search(r"doi\.org/(10\.\d{4,9}/\S+)", u, re.I)
            if m:
                return m.group(1).lower().rstrip(".,;")
    return v


def split_keywords(v: str) -> list:
    out, seen = [], set()
    for part in re.split(r"[\r\n;；]+", v or ""):
        for k in re.split(r"[,，、]", part) if part.count(",") + part.count("，") + part.count("、") >= 1 else [part]:
            k = k.strip()
            if k and k.casefold() not in seen:
                seen.add(k.casefold())
                out.append(k)
    return out


def _int(v):
    try:
        return int(str(v).strip())
    except (TypeError, ValueError):
        return None


def _spec_name(blob) -> tuple:
    s = blob.decode("utf-8", "replace") if isinstance(blob, (bytes, bytearray)) else str(blob or "")
    name = re.search(r"<name>(.*?)</name>", s, re.S)
    gid = re.search(r"<id>(.*?)</id>", s, re.S)
    color = re.search(r"<rule>COLOR;([0-9a-fA-F]{6})</rule>", s)
    members = re.findall(r"<member>(.*?)</member>", s)
    return (html.unescape(name.group(1)) if name else "", gid.group(1) if gid else "",
            color.group(1) if color else "", members)


def _decode_members(blob, valid_ids: set) -> list:
    if not blob or len(blob) % 4:
        return []
    arr = struct.unpack("<%dI" % (len(blob) // 4), blob)
    if len(arr) >= 2 and arr[1] == len(arr) - 2:        # [头, 数量, id...]
        ids = arr[2:]
    else:
        ids = arr
    return [i for i in ids if i in valid_ids]


def read_library(con: sqlite3.Connection, readnum_field: str = "custom_3", label_field: str = "label",
                 notes_field: str = "notes") -> dict:
    for f in (readnum_field, label_field, notes_field):
        if not FIELD_NAME_RE.match(f or ""):
            raise EndNoteError(f"字段名不合法：{f!r}")
    schema = check_schema(con, [readnum_field, label_field, notes_field])
    if not schema["ok"]:
        raise EndNoteError("文献库结构与预期不符，已停止读取：" + "；".join(schema["problems"]))
    cols = set(schema["refs_columns"])
    opt = [c for c in REFS_OPTIONAL if c in cols]
    sel = ", ".join(dict.fromkeys(REFS_REQUIRED + opt + [readnum_field, label_field, notes_field]))
    records: dict = {}
    for r in con.execute(f"select {sel} from refs"):
        urls = _lines(r["url"])
        ym = re.search(r"(1[5-9]|20)\d{2}", r["year"] or "")
        records[r["id"]] = EnRecord(
            enl_id=r["id"], trashed=bool(_int(r["trash_state"])), ref_type=_int(r["reference_type"]) or 0,
            title=_text(r["title"]).replace("\n", " "), authors=_lines(r["author"]),
            year=int(ym.group(0)) if ym else None, journal=_text(r["secondary_title"]).replace("\n", " "),
            volume=_text(r["volume"]), issue=_text(r["number"]), pages=_text(r["pages"]),
            doi=clean_doi(r["electronic_resource_number"], urls), urls=urls, abstract=_text(r["abstract"]),
            keywords=split_keywords(r["keywords"]), label=_text(r[label_field]), notes=_text(r[notes_field]),
            research_notes=_text(r["research_notes"]) if "research_notes" in opt else "",
            readnum_raw=_text(r[readnum_field]), rating=_int(r["rating"]) if "rating" in opt else None,
            language=_text(r["language"]) if "language" in opt else "",
            type_of_work=_text(r["type_of_work"]) if "type_of_work" in opt else "",
            added_at=_int(r["added_to_library"]), updated_at=_int(r["record_last_updated"]),
            doi_raw=(r["electronic_resource_number"] or "").replace("\r", " ").replace("\n", " "),
            author_address=_text(r["author_address"]) if "author_address" in opt else "")
    for r in con.execute("select refs_id, file_path, file_pos from file_res order by refs_id, file_pos"):
        if r["refs_id"] in records and r["file_path"]:
            records[r["refs_id"]].attachments.append((r["file_path"], r["file_pos"] or 0))
    valid = set(records)
    groups, tags = [], {}
    if schema["has_groups"]:
        set_of = {}
        try:
            for (val,) in con.execute("select value from misc where code=17"):
                sname, _, _, members = _spec_name(val)
                for m in members:
                    set_of[m] = sname
        except sqlite3.Error:
            pass
        for r in con.execute("select spec, members from groups"):
            name, gid, _, _ = _spec_name(r["spec"])
            ids = _decode_members(r["members"], valid)
            if name:
                full = f"{set_of[gid]} / {name}" if gid in set_of else name
                groups.append({"name": full, "count": len(ids)})
                for i in ids:
                    records[i].groups.append(full)
    if schema["has_tags"]:
        for r in con.execute("select group_id, spec from tag_groups"):
            name, _, color, _ = _spec_name(r["spec"])
            tags[str(r["group_id"])] = {"name": name, "color": color}
        for r in con.execute("select rowid, tag_ids from tag_members"):
            if r["rowid"] in records:
                for t in (r["tag_ids"] or "").split():
                    if t in tags:
                        records[r["rowid"]].tags.append(tags[t]["name"])
    return {"records": records, "groups": groups, "tags": list(tags.values()), "schema": schema}


READNUM_RE = re.compile(r"^\s*(\d{1,9})\s*(?:[-—–_:：\s]\s*(.+?))?\s*$")


def parse_readnum(raw: str) -> tuple:
    """'10028-需要再精读' → (10028, '需要再精读')；无法解析返回 (None, '')。"""
    m = READNUM_RE.match(raw or "")
    return (int(m.group(1)), (m.group(2) or "").strip()) if m else (None, "")


IMPORT_NOISE_RE = re.compile(
    r"^(times cited|cited reference count|isi document delivery|export date|using smart source parsing)", re.I)


def classify_notes(notes: str) -> str:
    """区分用户自己写的笔记与数据库导入时带来的杂项。user | import | other | ''"""
    s = (notes or "").strip()
    if not s:
        return ""
    if re.search(r"[一-鿿]", s):
        return "user"
    if IMPORT_NOISE_RE.match(s) or re.search(r"\b(Times Cited|Cited Reference Count)\b", s):
        return "import"
    if re.search(r"\beng\b.*\b(19|20)\d{2}/\d{2}/\d{2}\b", s):      # PubMed 导入格式
        return "import"
    return "other"


def data_dir_for(enl_path: Path, override: str = "") -> Path:
    return Path(override) if override else Path(enl_path).with_suffix(".Data")


def resolve_attachment(pdf_root: Path, rel: str) -> Path | None:
    """附件相对路径 → 绝对路径；拒绝越出 PDF 目录的路径。绝对路径（链接型附件）原样返回。"""
    rel = (rel or "").strip()
    rel = re.sub(r"^internal-pdf://", "", rel)
    if re.match(r"^(file:///|[A-Za-z]:[\\/]|/)", rel):
        return Path(re.sub(r"^file:///", "", rel))
    p = (pdf_root / rel.replace("\\", "/")).resolve()
    try:
        p.relative_to(pdf_root.resolve())
    except ValueError:
        return None
    return p
