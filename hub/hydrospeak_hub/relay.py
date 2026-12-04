"""阿里云 OSS 中转：没有 Tailscale、也不在同一局域网时，App 把请求加密后放进你自己的 OSS 存储桶，
Hub 定时取出、交给本机的 HTTP 接口处理，再把加密的回复放回存储桶。

  App ──PUT rq/<id>──▶ OSS ◀──LIST/GET rq/── Hub ──▶ http://127.0.0.1:端口
  App ◀──GET rs/<id>── OSS ◀──PUT rs/<id>──── Hub

* 加密：AES-256-GCM，密钥由 Hub 令牌派生（PBKDF2-HMAC-SHA256，盐 hydrospeak-relay-v1，2 万次）；
  附加数据为对象名（rq/<id>、rs/<id>），密文不能被挪作他用。阿里云只看到密文。
* 信封：b"HSR1" + 4 字节头长度 + 头部 JSON + 正文；整体 zlib 压缩后再加密。
* OSS 访问用 V4 签名（OSS4-HMAC-SHA256），只用 PUT、GET、DELETE、ListObjectsV2 四种操作。
"""
from __future__ import annotations

import base64
import datetime as _dt
import hashlib
import hmac
import json
import logging
import os
import struct
import threading
import time
import urllib.parse
import uuid
import zlib
from concurrent.futures import ThreadPoolExecutor
from xml.etree import ElementTree

import httpx

log = logging.getLogger("hydrospeak.relay")
SALT = b"hydrospeak-relay-v1"
ITERATIONS = 20000
SEAL_MAGIC = b"HSE1"
ENV_MAGIC = b"HSR1"
REQUEST_MAX_AGE_MS = 10 * 60 * 1000
OSS_ERRORS = {
    "NoSuchBucket": "存储桶不存在：请检查 Bucket 名称和地域（Endpoint）",
    "AccessDenied": "没有权限：请确认 AccessKey 对这个存储桶有读写和列举权限",
    "InvalidAccessKeyId": "AccessKey ID 不正确或已停用",
    "SignatureDoesNotMatch": "AccessKey Secret 不正确",
    "RequestTimeTooSkewed": "这台电脑的时间不准，请同步系统时间",
    "InvalidBucketName": "存储桶名称不合法",
}


# ---------- 加密与信封 ----------
_keys: dict = {}


def derive_key(token: str) -> bytes:
    k = _keys.get(token)
    if k is None:
        k = hashlib.pbkdf2_hmac("sha256", token.encode("utf-8"), SALT, ITERATIONS, 32)
        _keys[token] = k
    return k


def seal(token: str, plain: bytes, aad: str, nonce: bytes | None = None) -> bytes:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    nonce = nonce or os.urandom(12)
    return SEAL_MAGIC + nonce + AESGCM(derive_key(token)).encrypt(nonce, plain, aad.encode("utf-8"))


def open_sealed(token: str, blob: bytes, aad: str) -> bytes:
    from cryptography.exceptions import InvalidTag
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    if blob[:4] != SEAL_MAGIC or len(blob) < 4 + 12 + 16:
        raise ValueError("不是 HydroSpeak 中转数据")
    try:
        return AESGCM(derive_key(token)).decrypt(blob[4:16], blob[16:], aad.encode("utf-8"))
    except InvalidTag:
        raise ValueError("解密失败：令牌不一致（App 和 Hub 的令牌要相同）")


def pack(header: dict, body: bytes = b"") -> bytes:
    h = json.dumps(header, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return zlib.compress(ENV_MAGIC + struct.pack(">I", len(h)) + h + body, 6)


def unpack(data: bytes) -> tuple:
    raw = zlib.decompress(data)
    if raw[:4] != ENV_MAGIC:
        raise ValueError("中转信封格式不对")
    n = struct.unpack(">I", raw[4:8])[0]
    return json.loads(raw[8:8 + n].decode("utf-8")), raw[8 + n:]


# ---------- OSS（V4 签名） ----------
def _uri_encode(s: str, keep_slash: bool) -> str:
    return urllib.parse.quote(s, safe="/~" if keep_slash else "~")


def _hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def signing_key(secret: str, date: str, region: str) -> bytes:
    k = _hmac(("aliyun_v4" + secret).encode("utf-8"), date)
    k = _hmac(k, region)
    k = _hmac(k, "oss")
    return _hmac(k, "aliyun_v4_request")


def canonical_request(method: str, bucket: str, key: str, query: dict, headers: dict, additional: list) -> str:
    uri = _uri_encode(f"/{bucket}/{key}" if bucket else "/", keep_slash=True)
    items = sorted((_uri_encode(k, False), _uri_encode(v, False) if v != "" else None) for k, v in query.items())
    qs = "&".join(k if v is None else f"{k}={v}" for k, v in items)
    lower = {k.lower(): str(v).strip() for k, v in headers.items()}
    names = sorted(n for n in lower if n.startswith("x-oss-") or n in ("content-type", "content-md5") or n in additional)
    canon = "".join(f"{n}:{lower[n]}\n" for n in names)
    return "\n".join([method, uri, qs, canon, ";".join(sorted(additional)), "UNSIGNED-PAYLOAD"])


def sign(method: str, bucket: str, key: str, query: dict, headers: dict, access_key_id: str, secret: str,
         region: str, when: _dt.datetime | None = None, additional: list | None = None) -> dict:
    """给请求加上 x-oss-date、x-oss-content-sha256 和 Authorization 头，返回新的头部。"""
    when = when or _dt.datetime.now(_dt.timezone.utc)
    stamp = when.strftime("%Y%m%dT%H%M%SZ")
    date = stamp[:8]
    h = dict(headers)
    h["x-oss-date"] = stamp
    h["x-oss-content-sha256"] = "UNSIGNED-PAYLOAD"
    additional = sorted(a.lower() for a in (additional or []))
    creq = canonical_request(method, bucket, key, query, h, additional)
    scope = f"{date}/{region}/oss/aliyun_v4_request"
    sts = "\n".join(["OSS4-HMAC-SHA256", stamp, scope, hashlib.sha256(creq.encode("utf-8")).hexdigest()])
    sig = hmac.new(signing_key(secret, date, region), sts.encode("utf-8"), hashlib.sha256).hexdigest()
    # 与官方 SDK（alibabacloud-oss-v2）写法一致：逗号后不加空格
    auth = f"OSS4-HMAC-SHA256 Credential={access_key_id}/{scope}"
    if additional:
        auth += f",AdditionalHeaders={';'.join(additional)}"
    h["Authorization"] = auth + f",Signature={sig}"
    return h


class OssError(Exception):
    def __init__(self, message: str, status: int = 0, code: str = ""):
        super().__init__(message)
        self.status, self.code = status, code


class OssClient:
    def __init__(self, endpoint: str, region: str, bucket: str, access_key_id: str, secret: str,
                 transport: httpx.BaseTransport | None = None, timeout: float = 30):
        host = endpoint.replace("https://", "").replace("http://", "").strip("/")
        self.base = f"https://{bucket}.{host}"
        self.bucket, self.region, self.ak, self.sk = bucket, region, access_key_id, secret
        self.http = httpx.Client(transport=transport, timeout=timeout)

    def _req(self, method: str, key: str = "", query: dict | None = None, body: bytes | None = None,
             content_type: str | None = None) -> httpx.Response:
        query = query or {}
        headers = {"Content-Type": content_type} if content_type else {}
        headers = sign(method, self.bucket, key, query, headers, self.ak, self.sk, self.region)
        qs = "&".join(f"{_uri_encode(k, False)}={_uri_encode(v, False)}" for k, v in sorted(query.items()))
        url = f"{self.base}/{_uri_encode(key, keep_slash=True)}" + (f"?{qs}" if qs else "")
        r = self.http.request(method, url, content=body, headers=headers)
        if r.status_code >= 400 and not (method == "GET" and r.status_code == 404 and key):
            code, msg = "", r.text[:300]
            try:
                root = ElementTree.fromstring(r.content)
                code = root.findtext("Code") or ""
                msg = root.findtext("Message") or msg
            except ElementTree.ParseError:
                pass
            raise OssError(OSS_ERRORS.get(code, f"OSS 返回错误 {r.status_code} {code}：{msg}"), r.status_code, code)
        return r

    def put(self, key: str, data: bytes) -> None:
        self._req("PUT", key, body=data, content_type="application/octet-stream")

    def get(self, key: str) -> bytes | None:
        r = self._req("GET", key)
        return None if r.status_code == 404 else r.content

    def delete(self, key: str) -> None:
        self._req("DELETE", key)

    def list(self, prefix: str, max_keys: int = 100) -> list:
        """[(对象名, 修改时间 epoch 秒)]"""
        r = self._req("GET", "", {"list-type": "2", "prefix": prefix, "max-keys": str(max_keys)})
        root = ElementTree.fromstring(r.content)
        ns = root.tag.split("}")[0] + "}" if root.tag.startswith("{") else ""
        out = []
        for c in root.findall(f"{ns}Contents"):
            k = c.findtext(f"{ns}Key") or ""
            lm = c.findtext(f"{ns}LastModified") or ""
            try:
                ts = _dt.datetime.strptime(lm[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=_dt.timezone.utc).timestamp()
            except ValueError:
                ts = 0
            out.append((k, ts))
        return out

    def close(self) -> None:
        self.http.close()


# ---------- Hub 端的中转工作线程 ----------
def forward_local(port: int, token: str):
    """把中转来的请求交给本机的 Hub HTTP 接口。"""
    client = httpx.Client(base_url=f"http://127.0.0.1:{port}", timeout=180)

    def call(method: str, path: str, query: dict, body: bytes, content_type: str) -> tuple:
        headers = {"Authorization": f"Bearer {token}"}
        if body:
            headers["Content-Type"] = content_type or "application/json"
        r = client.request(method, path, params=query or None, content=body or None, headers=headers)
        return r.status_code, r.headers.get("content-type", ""), r.content

    return call


class RelayWorker:
    def __init__(self, relay_cfg: dict, token: str, forward, oss: OssClient | None = None, clock=time.time):
        self.cfg = relay_cfg
        self.token = token
        self.forward = forward
        self.prefix = relay_cfg.get("prefix", "hydrospeak/")
        self.oss = oss or OssClient(relay_cfg["endpoint"], relay_cfg["region"], relay_cfg["bucket"],
                                    relay_cfg["access_key_id"], relay_cfg["access_key_secret"])
        self.clock = clock
        self.pool = ThreadPoolExecutor(max_workers=4, thread_name_prefix="relay")
        self.inflight: set = set()
        self.lock = threading.Lock()
        self.stop_event = threading.Event()
        self.thread: threading.Thread | None = None
        self.last_active = 0.0
        self.last_beat = 0.0
        self.last_clean = 0.0
        self.handled = 0
        self.error = ""
        self.last_poll = 0.0

    # 单次轮询（测试里直接调用）
    def poll_once(self) -> int:
        now = self.clock()
        self.last_poll = now
        if now - self.last_beat > 60:
            self.heartbeat()
        if now - self.last_clean > 1800:
            self.cleanup()
        found = 0
        for key, _ in self.oss.list(self.prefix + "rq/", max_keys=50):
            with self.lock:
                if key in self.inflight:
                    continue
                self.inflight.add(key)
            found += 1
            self.pool.submit(self._handle, key)
        if found:
            self.last_active = now
        self.error = ""
        return found

    def heartbeat(self) -> None:
        self.last_beat = self.clock()
        body = json.dumps({"ts": int(self.last_beat * 1000)}).encode("utf-8")
        self.oss.put(self.prefix + "hb", seal(self.token, body, "hb"))

    def cleanup(self) -> None:
        """删掉一小时前没人取走的回复、十分钟前没人处理的请求。"""
        self.last_clean = self.clock()
        now = self.clock()
        for sub, age in (("rs/", 3600), ("rq/", REQUEST_MAX_AGE_MS / 1000)):
            for key, ts in self.oss.list(self.prefix + sub, max_keys=200):
                if ts and now - ts > age:
                    try:
                        self.oss.delete(key)
                    except OssError:
                        pass

    def _handle(self, key: str) -> None:
        rel = key[len(self.prefix):]
        rid = rel[3:]
        try:
            blob = self.oss.get(key)
            self.oss.delete(key)
            if blob is None:
                return
            try:
                header, body = unpack(open_sealed(self.token, blob, rel))
            except (ValueError, zlib.error) as e:
                log.warning("丢弃无法解开的中转请求 %s：%s", key, e)
                return
            sent = int(rid.split("-")[0]) if rid.split("-")[0].isdigit() else 0
            if sent and self.clock() * 1000 - sent > REQUEST_MAX_AGE_MS:
                return
            try:
                status, ctype, out = self.forward(header.get("m", "GET"), header.get("p", "/"), header.get("q") or {},
                                                  body, header.get("ct", ""))
            except Exception as e:  # noqa: BLE001
                status, ctype = 502, "application/json"
                out = json.dumps({"detail": f"Hub 处理中转请求失败：{e}"}, ensure_ascii=False).encode("utf-8")
            reply_rel = "rs/" + rid
            self.oss.put(self.prefix + reply_rel, seal(self.token, pack({"s": status, "ct": ctype}, out), reply_rel))
            self.handled += 1
        except OssError as e:
            self.error = str(e)
            log.warning("中转出错：%s", e)
        finally:
            with self.lock:
                self.inflight.discard(key)

    # 后台循环
    def start(self) -> None:
        self.thread = threading.Thread(target=self._loop, name="relay-loop", daemon=True)
        self.thread.start()

    def _loop(self) -> None:
        backoff = 0
        while not self.stop_event.is_set():
            try:
                self.poll_once()
                backoff = 0
                active = self.clock() - self.last_active < 300
                self.stop_event.wait(1.5 if active else 4)
            except Exception as e:  # noqa: BLE001
                self.error = str(e)
                log.warning("中转轮询失败：%s", e)
                backoff = min(60, backoff * 2 or 5)
                self.stop_event.wait(backoff)

    def stop(self) -> None:
        self.stop_event.set()
        self.pool.shutdown(wait=False, cancel_futures=True)
        self.oss.close()

    def status(self) -> dict:
        return {"running": self.thread is not None and self.thread.is_alive(), "handled": self.handled,
                "error": self.error, "last_poll": int(self.last_poll)}


def self_test(relay_cfg: dict, token: str) -> str:
    """写、读、列、删一个测试对象，返回结果说明（出错抛 OssError）。"""
    oss = OssClient(relay_cfg["endpoint"], relay_cfg["region"], relay_cfg["bucket"], relay_cfg["access_key_id"],
                    relay_cfg["access_key_secret"])
    try:
        key = f"{relay_cfg.get('prefix', 'hydrospeak/')}test/{uuid.uuid4().hex}"
        payload = seal(token, b"hello", "test")
        oss.put(key, payload)
        got = oss.get(key)
        if got != payload:
            raise OssError("写入后读回的内容不一致")
        listed = [k for k, _ in oss.list(key)]
        oss.delete(key)
        if key not in listed:
            raise OssError("没有列举权限（ListObjects），请在 RAM 权限里加上 oss:ListObjects")
        return "OSS 连接正常：可以读、写、列举、删除"
    finally:
        oss.close()


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")
