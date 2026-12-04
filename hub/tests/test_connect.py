from hydrospeak_hub import connect


def _cfg(relay: bool):
    cfg = {"token": "tok-123", "relay": {"enabled": relay, "endpoint": "oss-cn-beijing.aliyuncs.com",
                                         "region": "cn-beijing", "bucket": "b1", "access_key_id": "AK",
                                         "access_key_secret": "SK", "prefix": "hydrospeak/"}}
    addrs = [{"label": "Tailscale 地址", "host": "100.1.2.3"}, {"label": "本机", "host": "127.0.0.1"},
             {"label": "重复", "host": "100.1.2.3"}]
    return cfg, addrs


def test_code_roundtrip_with_and_without_relay():
    cfg, addrs = _cfg(False)
    info = connect.connection_info(cfg, addrs, 8790)
    assert info == {"v": 1, "u": ["http://100.1.2.3:8790", "http://127.0.0.1:8790"], "t": "tok-123"}
    code = connect.encode(info)
    assert code.startswith("HS1.") and "=" not in code
    # 粘贴时多出的空格、换行不影响解析
    assert connect.decode(" " + code[:20] + "\n" + code[20:] + " ") == info

    cfg, addrs = _cfg(True)
    info = connect.connection_info(cfg, addrs, 8790)
    assert info["o"] == {"e": "oss-cn-beijing.aliyuncs.com", "r": "cn-beijing", "b": "b1", "k": "AK", "s": "SK",
                         "p": "hydrospeak/"}
    assert connect.decode(connect.encode(info)) == info


def test_bad_code_and_qr():
    try:
        connect.decode("hello")
        raise AssertionError("应当报错")
    except ValueError as e:
        assert "连接码" in str(e)
    m = connect.qr_matrix(connect.encode({"v": 1, "u": ["http://100.1.2.3:8790"], "t": "x" * 24}))
    assert len(m) == len(m[0]) and len(m) >= 21 + 6
    assert any(any(row) for row in m)
