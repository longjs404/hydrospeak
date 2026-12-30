"""Read the portable LinkHub account under the current Windows user only."""
from __future__ import annotations

import ctypes
import json
import sys
from pathlib import Path


class _Blob(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint32), ("data", ctypes.c_void_p)]


def _decode(blob):
    buf = ctypes.create_string_buffer(blob)
    src = _Blob(len(blob), ctypes.addressof(buf))
    out = _Blob()
    if not ctypes.windll.crypt32.CryptUnprotectData(
        ctypes.byref(src), None, None, None, None, 1, ctypes.byref(out)
    ):
        raise ValueError("请先在 LinkHub 恢复统一账户")
    try:
        return json.loads(ctypes.string_at(out.data, out.size))
    finally:
        ctypes.memset(out.data, 0, out.size)
        ctypes.windll.kernel32.LocalFree(ctypes.c_void_p(out.data))


def apply(cfg, vault=None):
    if vault is None:
        if sys.platform != "win32" or not getattr(sys, "frozen", False):
            return False
        vault = Path(sys.executable).resolve().parents[1] / "JobFinder/data/linkhub-profiles.dpapi"
    if not vault.exists():
        return False
    data = _decode(vault.read_bytes())
    if "schema" not in data:
        return False
    if data["schema"] != "linkhub.account.v1" or not data["token"]:
        raise ValueError("请检查 LinkHub 账户")
    account = data["account"]
    cfg["token"] = data["token"]
    cfg["server"]["port"] = data["port"]
    cfg["relay"] = {
        "enabled": True, "prefix": "hydrospeak/",
        "endpoint": account["endpoint"], "region": account["region"],
        "bucket": account["bucket"], "access_key_id": account["key"],
        "access_key_secret": account["secret"],
    }
    return True

