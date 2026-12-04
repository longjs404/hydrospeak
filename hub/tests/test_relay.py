import base64
import datetime as dt
import hashlib
import json
import time
from pathlib import Path

import httpx
import pytest

from hydrospeak_hub import relay

SDK_VECTORS = json.loads((Path(__file__).parent / "oss_sdk_signatures.json").read_text(encoding="utf-8"))


def test_canonical_request_matches_aliyun_doc():
    """阿里云文档“在 Header 中包含 V4 签名”里的示例。"""
    headers = {"Content-Disposition": "attachment", "Content-Length": "3", "Content-MD5": "ICy5YqxZB1uWSwcVLSNLcA==",
               "Content-Type": "text/plain", "x-oss-date": "20250411T064124Z",
               "x-oss-content-sha256": "UNSIGNED-PAYLOAD"}
    creq = relay.canonical_request("PUT", "examplebucket", "exampleobject", {}, headers,
                                   ["content-disposition", "content-length"])
    assert hashlib.sha256(creq.encode()).hexdigest() == \
        "c46d96390bdbc2d739ac9363293ae9d710b14e48081fcb22cd8ad54b63136eca"


def test_signatures_match_official_sdk():
    """与 alibabacloud-oss-v2 官方 SDK 对同样请求算出的 Authorization 完全一致（生成见 tests/oss_sdk_signatures.json）。"""
    when = dt.datetime(2026, 12, 4, 8, 30, 5, tzinfo=dt.timezone.utc)
    cases = [("PUT", "hydrospeak/rq/1764837005000-abc", {}, {"Content-Type": "application/octet-stream"}),
             ("GET", "hydrospeak/rs/x y+z~1", {}, {}),
             ("DELETE", "hydrospeak/hb", {}, {}),
             ("GET", "", {"list-type": "2", "max-keys": "50", "prefix": "hydrospeak/rq/"}, {})]
    for (m, k, q, h), want in zip(cases, SDK_VECTORS):
        got = relay.sign(m, "my-bucket", k, q, h, "LTAI5tTestKeyId", "TestSecretValue123", "cn-beijing", when)
        assert got["Authorization"] == want


def test_seal_and_envelope():
    blob = relay.seal("tok", relay.pack({"m": "GET", "p": "/api/info"}, b"\x00body"), "rq/1")
    assert blob[:4] == b"HSE1"
    head, body = relay.unpack(relay.open_sealed("tok", blob, "rq/1"))
    assert head == {"m": "GET", "p": "/api/info"} and body == b"\x00body"
    with pytest.raises(ValueError):
        relay.open_sealed("other-token", blob, "rq/1")
    with pytest.raises(ValueError):
        relay.open_sealed("tok", blob, "rs/1")          # 密文不能挪到别的对象名下


def test_vector_for_dart():
    """固定随机数生成的密文，App 端（Dart）的测试用同一份数据解密，保证两边格式一致。"""
    blob = relay.seal("tok-123", relay.pack({"s": 200, "ct": "application/json"}, b'{"ok":true}'),
                      "rs/1764837005000-abc", nonce=bytes(range(12)))
    assert base64.b64encode(blob).decode() == (Path(__file__).parent / "relay_vector.txt").read_text().strip()


class FakeOss:
    """内存里的 OSS：支持 PUT、GET、DELETE、ListObjectsV2，检查签名头的格式。"""

    def __init__(self):
        self.objects: dict = {}
        self.times: dict = {}
        self.requests = 0

    def handler(self, request: httpx.Request) -> httpx.Response:
        self.requests += 1
        auth = request.headers.get("authorization", "")
        assert auth.startswith("OSS4-HMAC-SHA256 Credential=AK/") and ",Signature=" in auth
        assert request.headers["x-oss-content-sha256"] == "UNSIGNED-PAYLOAD"
        assert request.url.host == "bucket1.oss-cn-beijing.aliyuncs.com"
        key = request.url.path.lstrip("/")
        if request.method == "PUT":
            self.objects[key] = request.content
            self.times[key] = time.time()
            return httpx.Response(200)
        if request.method == "DELETE":
            self.objects.pop(key, None)
            return httpx.Response(204)
        if key == "" and request.url.params.get("list-type") == "2":
            prefix = request.url.params.get("prefix", "")
            keys = sorted(k for k in self.objects if k.startswith(prefix))
            xml = "".join(f"<Contents><Key>{k}</Key><LastModified>"
                          f"{dt.datetime.fromtimestamp(self.times[k], dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')}"
                          f"</LastModified></Contents>" for k in keys)
            return httpx.Response(200, content=f"<ListBucketResult xmlns='http://doc.oss-cn-hangzhou.aliyuncs.com'>"
                                               f"{xml}</ListBucketResult>".encode())
        if key in self.objects:
            return httpx.Response(200, content=self.objects[key])
        return httpx.Response(404, content=b"<Error><Code>NoSuchKey</Code></Error>")


def _worker(hub, fake, clock=time.time):
    client, cfg, headers = hub

    def forward(method, path, query, body, ctype):
        h = {"Authorization": f"Bearer {cfg['token']}"}
        if body:
            h["Content-Type"] = ctype
        r = client.request(method, path, params=query or None, content=body or None, headers=h)
        return r.status_code, r.headers.get("content-type", ""), r.content

    rc = {"endpoint": "oss-cn-beijing.aliyuncs.com", "region": "cn-beijing", "bucket": "bucket1",
          "access_key_id": "AK", "access_key_secret": "SK", "prefix": "hydrospeak/"}
    oss = relay.OssClient(rc["endpoint"], rc["region"], rc["bucket"], "AK", "SK", transport=httpx.MockTransport(fake.handler))
    return relay.RelayWorker(rc, cfg["token"], forward, oss=oss, clock=clock), cfg["token"]


def _wait(cond, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        if cond():
            return True
        time.sleep(0.02)
    return False


def test_relay_end_to_end(hub):
    fake = FakeOss()
    worker, token = _worker(hub, fake)
    rid = f"{int(time.time() * 1000)}-abc"
    fake.objects[f"hydrospeak/rq/{rid}"] = relay.seal(token, relay.pack({"m": "GET", "p": "/api/info"}), f"rq/{rid}")
    fake.times[f"hydrospeak/rq/{rid}"] = time.time()
    # 带正文的请求：推送一条事件
    rid2 = f"{int(time.time() * 1000)}-def"
    ev = {"device_id": "and-phone-0001", "events": [
        {"id": "relay-ev-1", "device_id": "and-phone-0001", "seq": 1, "ts": 1700000000000, "type": "card.add",
         "data": {"card_id": "c1"}}]}
    fake.objects[f"hydrospeak/rq/{rid2}"] = relay.seal(
        token, relay.pack({"m": "POST", "p": "/api/sync/push", "ct": "application/json"}, json.dumps(ev).encode()),
        f"rq/{rid2}")
    fake.times[f"hydrospeak/rq/{rid2}"] = time.time()
    # 解不开的请求（令牌不对）和过期请求：直接丢弃
    fake.objects["hydrospeak/rq/1-bad"] = relay.seal("wrong", relay.pack({"m": "GET", "p": "/api/info"}), "rq/1-bad")
    fake.times["hydrospeak/rq/1-bad"] = time.time()
    old = f"{int(time.time() * 1000) - 20 * 60 * 1000}-old"
    fake.objects[f"hydrospeak/rq/{old}"] = relay.seal(token, relay.pack({"m": "GET", "p": "/api/info"}), f"rq/{old}")
    fake.times[f"hydrospeak/rq/{old}"] = time.time()

    assert worker.poll_once() == 4
    assert _wait(lambda: f"hydrospeak/rs/{rid}" in fake.objects and f"hydrospeak/rs/{rid2}" in fake.objects
                 and not any(k.startswith("hydrospeak/rq/") for k in fake.objects))
    time.sleep(0.2)
    assert "hydrospeak/rs/1-bad" not in fake.objects and f"hydrospeak/rs/{old}" not in fake.objects
    head, body = relay.unpack(relay.open_sealed(token, fake.objects[f"hydrospeak/rs/{rid}"], f"rs/{rid}"))
    assert head["s"] == 200 and "library" in json.loads(body)
    head2, body2 = relay.unpack(relay.open_sealed(token, fake.objects[f"hydrospeak/rs/{rid2}"], f"rs/{rid2}"))
    assert head2["s"] == 200 and json.loads(body2)["stored"] == 1
    # 心跳：Hub 在线的标志
    beat = json.loads(relay.open_sealed(token, fake.objects["hydrospeak/hb"], "hb"))
    assert abs(beat["ts"] / 1000 - time.time()) < 10
    assert worker.status()["handled"] == 2
    worker.stop()


def test_relay_cleanup_and_errors(hub):
    fake = FakeOss()
    now = [time.time()]
    worker, token = _worker(hub, fake, clock=lambda: now[0])
    fake.objects["hydrospeak/rs/old-reply"] = b"x"
    fake.times["hydrospeak/rs/old-reply"] = now[0] - 7200
    fake.objects["hydrospeak/rs/new-reply"] = b"y"
    fake.times["hydrospeak/rs/new-reply"] = now[0] - 60
    worker.cleanup()
    assert "hydrospeak/rs/old-reply" not in fake.objects and "hydrospeak/rs/new-reply" in fake.objects
    worker.stop()

    def denied(request):
        return httpx.Response(403, content=b"<Error><Code>AccessDenied</Code><Message>no</Message></Error>")

    oss = relay.OssClient("oss-cn-beijing.aliyuncs.com", "cn-beijing", "bucket1", "AK", "SK",
                          transport=httpx.MockTransport(denied))
    with pytest.raises(relay.OssError) as e:
        oss.list("hydrospeak/rq/")
    assert "权限" in str(e.value)
