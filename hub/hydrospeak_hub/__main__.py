"""命令行方式运行 Hub：python -m hydrospeak_hub [--host H] [--port P] [--print-token]"""
from __future__ import annotations

import argparse
import sys

from . import __version__, config


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="hydrospeak_hub", description="HydroSpeak Hub")
    ap.add_argument("--host")
    ap.add_argument("--port", type=int)
    ap.add_argument("--enl", help="EndNote 文献库 .enl 的路径（会写入配置）")
    ap.add_argument("--print-token", action="store_true", help="只显示令牌后退出")
    a = ap.parse_args(argv)
    cfg = config.load()
    if a.enl:
        cfg["library"]["enl_path"] = a.enl
        config.save(cfg)
    if a.print_token:
        print(cfg["token"])
        return 0
    import uvicorn

    from .server import create_app
    host = a.host or cfg["server"]["host"]
    port = a.port or int(cfg["server"]["port"])
    print(f"HydroSpeak Hub {__version__}  http://{host}:{port}  数据目录：{config.home()}")
    uvicorn.run(create_app(cfg, config.home()), host=host, port=port, log_level="warning")
    return 0


if __name__ == "__main__":
    sys.exit(main())
