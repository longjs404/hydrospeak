"""找出本机可供其它设备访问的地址，优先给出 Tailscale 地址。"""
from __future__ import annotations

import json
import shutil
import socket
import subprocess
import sys
from pathlib import Path

TAILSCALE_PATHS = [r"C:\Program Files\Tailscale\tailscale.exe", r"C:\Program Files (x86)\Tailscale\tailscale.exe"]


def _tailscale_exe() -> str | None:
    exe = shutil.which("tailscale")
    if exe:
        return exe
    if sys.platform == "win32":
        for p in TAILSCALE_PATHS:
            if Path(p).is_file():
                return p
    return None


def _run(args: list) -> str:
    kw = {}
    if sys.platform == "win32":
        kw["creationflags"] = 0x08000000               # CREATE_NO_WINDOW：不弹出黑色命令行窗口
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=4, **kw).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def _udp_source(target: str) -> str | None:
    """向目标地址“假装”发 UDP 包，读出系统选用的本机地址；不会真的发出数据。"""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect((target, 9))
            ip = s.getsockname()[0]
            return None if ip.startswith("0.") else ip
    except OSError:
        return None


def addresses() -> list:
    """[{label, host}]，按推荐程度排序。"""
    out: list = []
    exe = _tailscale_exe()
    if exe:
        raw = _run([exe, "status", "--json"])
        try:
            info = json.loads(raw) if raw else {}
        except ValueError:
            info = {}
        me = info.get("Self") or {}
        dns = (me.get("DNSName") or "").rstrip(".")
        if dns:
            out.append({"label": "Tailscale 名称", "host": dns})
        for ip in me.get("TailscaleIPs") or []:
            if ":" not in ip:
                out.append({"label": "Tailscale 地址", "host": ip})
    if not any(a["label"] == "Tailscale 地址" for a in out):
        ip = _udp_source("100.100.100.100")
        if ip and ip.startswith("100."):
            out.append({"label": "Tailscale 地址", "host": ip})
    lan = _udp_source("223.5.5.5")
    if lan and not lan.startswith("100.") and lan != "127.0.0.1":
        out.append({"label": "局域网地址", "host": lan})
    out.append({"label": "本机", "host": "127.0.0.1"})
    return out
