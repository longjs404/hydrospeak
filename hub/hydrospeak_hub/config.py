"""Hub 配置。保存在数据目录下的 config.json；首次运行时自动生成访问令牌。"""
from __future__ import annotations

import copy
import json
import os
import secrets
import sys
from pathlib import Path

DEFAULTS: dict = {
    "server": {
        # 0.0.0.0：本机、局域网和 Tailscale 都能访问；所有接口都要求令牌
        "host": "0.0.0.0",
        "port": 8790,
    },
    # 三台设备共用的访问令牌，首次运行时随机生成
    "token": "",
    "library": {
        # 与 LitDesk 默认值一致：口袋盘电脑上的 DailyRead 库
        "enl_path": r"D:\desktop\PaperRead\DailyRead.enl",
        # 留空则按 EndNote 约定取 <库名>.Data
        "data_dir": "",
        # ReadNum 存放在 Custom 3（LitDesk 已核实）
        "readnum_field": "custom_3",
        "label_field": "label",
        "notes_field": "notes",
        "md_patterns": ["markdown.md", "*.md"],
        # 你自己的稿件（PDF 或 DOCX）所在文件夹，扫描术语时一并统计，权重更高；留空则不扫描
        "own_docs_dir": "",
    },
    # 阿里云 OSS 中转：没有 Tailscale 时，App 通过你自己的 OSS 存储桶和 Hub 交换（端到端加密的）请求
    "relay": {
        "enabled": False,
        "endpoint": "",            # 例如 oss-cn-beijing.aliyuncs.com
        "region": "",              # 例如 cn-beijing
        "bucket": "",
        "access_key_id": "",
        "access_key_secret": "",
        "prefix": "hydrospeak/",
    },
    # 写回 PDF 的生词标注
    "annotate": {
        "backup": True,            # 第一次修改某个 PDF 之前，先在数据目录里备份原文件
    },
    # 和 LitDesk 联动：读联动目录 inbox/hydrospeak 里的生词表（kind=vocab）建成单词本，电脑版没开也能同步到手机
    "linkhub": {
        "enabled": True,
        "dir": "",                 # 留空则用 文档/LinkHub（和 LitDesk、HydroSpeak 电脑版的默认值一致）
    },
    "app": {"config_version": 1},
}


def _writable(p: Path) -> bool:
    try:
        p.mkdir(parents=True, exist_ok=True)
        probe = p / ".write_test"
        probe.write_text("ok", encoding="utf-8")
        probe.unlink()
        return True
    except OSError:
        return False


def home() -> Path:
    """数据目录。优先级：环境变量 HYDROSPEAK_HUB_HOME > exe 旁边的 hub_data（打包版）> 源码目录下的 hub_data。"""
    env = os.environ.get("HYDROSPEAK_HUB_HOME")
    if env:
        p = Path(env)
    elif getattr(sys, "frozen", False):
        p = Path(sys.executable).resolve().parent / "hub_data"
        if not _writable(p):
            p = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "HydroSpeakHub"
    else:
        p = Path(__file__).resolve().parent.parent / "hub_data"
    p.mkdir(parents=True, exist_ok=True)
    return p


def _merge(base: dict, over: dict) -> dict:
    out = copy.deepcopy(base)
    for k, v in (over or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = _merge(out[k], v)
        else:
            out[k] = v
    return out


def config_path(root: Path | None = None) -> Path:
    return (root or home()) / "config.json"


def load(root: Path | None = None) -> dict:
    path = config_path(root)
    data = {}
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            data = {}
    cfg = _merge(DEFAULTS, data)
    if not cfg.get("token"):
        cfg["token"] = secrets.token_urlsafe(18)
        save(cfg, root)
    return cfg


def save(cfg: dict, root: Path | None = None) -> dict:
    path = config_path(root)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(cfg, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, path)
    return cfg
