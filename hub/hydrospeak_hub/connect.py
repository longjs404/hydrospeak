"""连接码：把 Hub 的访问地址、令牌和 OSS 中转设置打包成一串文字（或二维码），App 粘贴或扫码就能连上。

格式：HS1.<base64url(zlib(JSON))>，JSON 为
  {"v":1, "u":[地址...], "t":令牌, "o":{"e":endpoint,"r":region,"b":bucket,"k":AccessKeyId,"s":AccessKeySecret,"p":前缀}}
连接码里有令牌和 OSS 密钥，等同于密码，只发给自己的设备。
"""
from __future__ import annotations

import base64
import json
import zlib

PREFIX = "HS1."


def connection_info(cfg: dict, addrs: list, port: int) -> dict:
    urls: list = []
    for a in addrs:
        u = f"http://{a['host']}:{port}"
        if u not in urls:
            urls.append(u)
    info: dict = {"v": 1, "u": urls, "t": cfg["token"]}
    relay = cfg.get("relay") or {}
    if relay.get("enabled") and relay.get("bucket") and relay.get("access_key_id"):
        info["o"] = {"e": relay.get("endpoint", ""), "r": relay.get("region", ""), "b": relay["bucket"],
                     "k": relay["access_key_id"], "s": relay.get("access_key_secret", ""),
                     "p": relay.get("prefix", "hydrospeak/")}
    return info


def encode(info: dict) -> str:
    raw = json.dumps(info, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return PREFIX + base64.urlsafe_b64encode(zlib.compress(raw, 9)).decode("ascii").rstrip("=")


def decode(code: str) -> dict:
    code = "".join(code.split())
    if not code.startswith(PREFIX):
        raise ValueError("这不是 HydroSpeak 连接码")
    body = code[len(PREFIX):]
    body += "=" * (-len(body) % 4)
    return json.loads(zlib.decompress(base64.urlsafe_b64decode(body)).decode("utf-8"))


def qr_matrix(text: str) -> list:
    """二维码点阵（含白边），True 为黑点。"""
    import qrcode

    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M, border=3)
    qr.add_data(text)
    qr.make(fit=True)
    return qr.get_matrix()
