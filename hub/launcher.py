"""HydroSpeak Hub 启动器（打包成 HydroSpeakHub.exe 的入口）。

启动本机服务，并显示一个小控制窗口：访问地址、令牌、文献库位置、开机自启。
参数：--no-window 不显示窗口（命令行里按 Ctrl+C 退出）；--minimized 启动后最小化（开机自启时使用）。
"""
from __future__ import annotations

import logging
import logging.handlers
import os
import socket
import sys
import threading
import time
import urllib.request
from pathlib import Path

APP_NAME = "HydroSpeakHub"
BLUE, WHITE, INK, GREY = "#1f5fc8", "#ffffff", "#142033", "#54627a"


def _resource(rel: str) -> Path:
    return Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parent)) / rel


def _port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind(("0.0.0.0", port))
            return True
        except OSError:
            return False


def _already_running(port: int) -> bool:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/health", timeout=1.5) as r:
            return b"hydrospeak-hub" in r.read(300)
    except Exception:
        return False


def _open_folder(path: Path) -> None:
    try:
        if sys.platform == "win32":
            os.startfile(str(path))  # type: ignore[attr-defined]
        else:
            import subprocess
            subprocess.Popen(["xdg-open", str(path)])
    except Exception:
        pass


def _autostart_get() -> bool:
    if sys.platform != "win32":
        return False
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Run") as k:
            winreg.QueryValueEx(k, APP_NAME)
            return True
    except OSError:
        return False


def _autostart_set(on: bool) -> None:
    if sys.platform != "win32":
        return
    import winreg
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Run", 0,
                        winreg.KEY_SET_VALUE) as k:
        if on:
            exe = sys.executable if getattr(sys, "frozen", False) else f'"{sys.executable}" "{Path(__file__).resolve()}"'
            cmd = f'"{exe}" --minimized' if getattr(sys, "frozen", False) else f"{exe} --minimized"
            winreg.SetValueEx(k, APP_NAME, 0, winreg.REG_SZ, cmd)
        else:
            try:
                winreg.DeleteValue(k, APP_NAME)
            except OSError:
                pass


def _setup_logging(home: Path) -> Path:
    log_dir = home / "logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    handler = logging.handlers.RotatingFileHandler(log_dir / "hub.log", maxBytes=2_000_000, backupCount=3,
                                                   encoding="utf-8")
    handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s"))
    root = logging.getLogger()
    root.setLevel(logging.INFO)
    root.addHandler(handler)
    return log_dir


def main() -> int:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from hydrospeak_hub import __version__, config
    from hydrospeak_hub.netinfo import addresses

    home = config.home()
    log_dir = _setup_logging(home)
    if sys.stdout is None or sys.stderr is None:            # 无控制台的 exe：零散输出写进日志
        out = open(log_dir / "console.log", "a", encoding="utf-8", buffering=1)
        sys.stdout = sys.stderr = out
    cfg = config.load()
    port = int(cfg["server"]["port"])
    if _already_running(port):
        print("Hub 已经在运行。")
        return 0
    if not _port_free(port):
        msg = f"端口 {port} 被别的程序占用，Hub 无法启动。可以在 {config.config_path()} 里改 server.port。"
        logging.error(msg)
        _message_box("HydroSpeak Hub 无法启动", msg)
        return 1

    import uvicorn

    from hydrospeak_hub.server import create_app
    app = create_app(cfg, home)
    server = uvicorn.Server(uvicorn.Config(app, host=cfg["server"]["host"], port=port, log_level="warning",
                                           log_config=None))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    for _ in range(150):
        if getattr(server, "started", False) or not thread.is_alive():
            break
        time.sleep(0.1)
    if not thread.is_alive():
        _message_box("HydroSpeak Hub 无法启动", f"服务启动失败，详见日志：{log_dir}")
        return 1
    logging.info("Hub %s 已启动，端口 %s", __version__, port)

    def stop():
        server.should_exit = True
        thread.join(timeout=5)

    if "--no-window" in sys.argv:
        print(f"HydroSpeak Hub {__version__} 已启动，端口 {port}，令牌 {cfg['token']}。按 Ctrl+C 退出。")
        try:
            while thread.is_alive():
                time.sleep(0.5)
        except KeyboardInterrupt:
            pass
        stop()
        return 0

    import tkinter as tk
    from tkinter import filedialog, messagebox

    root = tk.Tk()
    root.title("HydroSpeak Hub")
    root.resizable(False, False)
    try:
        root.iconbitmap(str(_resource("packaging/hub.ico")))
    except Exception:
        pass
    root.configure(bg=WHITE)
    tk.Frame(root, bg=BLUE, height=6).pack(fill="x")
    body = tk.Frame(root, bg=WHITE, padx=22, pady=16)
    body.pack()
    font = ("Microsoft YaHei UI", 10)
    small = ("Microsoft YaHei UI", 9)
    tk.Label(body, text=f"HydroSpeak Hub {__version__} 正在运行", bg=WHITE, fg=INK,
             font=("Microsoft YaHei UI", 13, "bold")).pack(anchor="w")
    tk.Label(body, text="在应用的 设置 › Hub 里填写下面任一地址和令牌（手机和另一台电脑建议用 Tailscale 地址）：",
             bg=WHITE, fg=GREY, font=small, wraplength=460, justify="left").pack(anchor="w", pady=(6, 2))
    addr_var = tk.StringVar()

    def refresh_addresses():
        addr_var.set("\n".join(f"{a['label']}：http://{a['host']}:{port}" for a in addresses()))

    refresh_addresses()
    tk.Label(body, textvariable=addr_var, bg=WHITE, fg=BLUE, font=font, justify="left").pack(anchor="w")
    row = tk.Frame(body, bg=WHITE)
    row.pack(anchor="w", pady=(8, 0))
    tk.Label(row, text=f"令牌：{cfg['token']}", bg=WHITE, fg=INK, font=font).pack(side="left")

    def copy_token():
        root.clipboard_clear()
        root.clipboard_append(cfg["token"])

    tk.Button(row, text="复制令牌", command=copy_token, relief="groove", padx=8, font=small).pack(side="left", padx=10)

    lib_var = tk.StringVar()

    def refresh_library():
        try:
            st = app.state.library.refresh(True)
            lib_var.set(f"文献库：{st['enl_path']}\n已读取 {st['records']} 条（PDF {st['with_pdf']}，要点笔记 {st['with_md']}）")
        except Exception as e:  # noqa: BLE001
            lib_var.set(f"文献库：{cfg['library']['enl_path']}\n{e}")

    def choose_library():
        path = filedialog.askopenfilename(title="选择 EndNote 文献库", filetypes=[("EndNote 文献库", "*.enl")])
        if path:
            cfg["library"]["enl_path"] = path
            cfg["library"]["data_dir"] = ""
            config.save(cfg)
            refresh_library()

    refresh_library()
    tk.Label(body, textvariable=lib_var, bg=WHITE, fg=GREY, font=small, wraplength=460, justify="left").pack(
        anchor="w", pady=(10, 4))
    auto = tk.BooleanVar(value=_autostart_get())

    def toggle_auto():
        try:
            _autostart_set(auto.get())
        except OSError as e:
            messagebox.showerror("设置失败", str(e))
            auto.set(_autostart_get())

    tk.Checkbutton(body, text="开机自动启动（最小化运行）", variable=auto, command=toggle_auto, bg=WHITE, font=small,
                   state="normal" if sys.platform == "win32" else "disabled").pack(anchor="w")
    btns = tk.Frame(body, bg=WHITE)
    btns.pack(anchor="w", pady=(12, 0))
    tk.Button(btns, text="选择文献库…", command=choose_library, bg=BLUE, fg=WHITE, activebackground="#123a7c",
              activeforeground=WHITE, relief="flat", padx=12, pady=4, font=font).pack(side="left")
    tk.Button(btns, text="刷新地址", command=refresh_addresses, relief="groove", padx=8, pady=3, font=font).pack(
        side="left", padx=(10, 0))
    tk.Button(btns, text="打开数据文件夹", command=lambda: _open_folder(home), relief="groove", padx=8, pady=3,
              font=font).pack(side="left", padx=(10, 0))

    def on_close():
        if messagebox.askyesno("退出 Hub？", "退出后，手机和另一台电脑将无法同步，也读不到 EndNote 里的论文。\n\n"
                                            "选“否”会把窗口最小化，Hub 继续运行。确定退出吗？"):
            root.destroy()
        else:
            root.iconify()

    tk.Button(btns, text="退出", command=on_close, relief="groove", padx=12, pady=3, font=font).pack(side="left", padx=10)
    root.protocol("WM_DELETE_WINDOW", on_close)
    if "--minimized" in sys.argv:
        root.iconify()
    root.mainloop()
    logging.info("用户退出 Hub")
    stop()
    return 0


def _message_box(title: str, text: str) -> None:
    if "--no-window" in sys.argv:
        print(text)
        return
    try:
        import tkinter as tk
        from tkinter import messagebox
        r = tk.Tk()
        r.withdraw()
        messagebox.showerror(title, text)
        r.destroy()
    except Exception:
        print(text)


if __name__ == "__main__":
    sys.exit(main())
