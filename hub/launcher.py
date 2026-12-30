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
    from hydrospeak_hub import __version__, config, connect, relay
    from hydrospeak_hub.netinfo import addresses

    home = config.home()
    log_dir = _setup_logging(home)
    if sys.stdout is None or sys.stderr is None:            # 无控制台的 exe：零散输出写进日志
        out = open(log_dir / "console.log", "a", encoding="utf-8", buffering=1)
        sys.stdout = sys.stderr = out
    from hydrospeak_hub import managed
    cfg = config.load()
    try:
        central = managed.apply(cfg)
    except Exception:
        _message_box("LinkHub", "统一账户无法读取，请先恢复 LinkHub 配置。旧中转已暂停。")
        return 1

    def save_local():
        if central:
            original = config.load()
            for key in ("relay", "token", "server"):
                original.setdefault(key, {})
            config.save({**cfg, **{k: original[k] for k in ("relay", "token", "server")}})
        else:
            config.save(cfg)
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
    relay_box: dict = {"worker": None}

    def start_relay():
        old = relay_box["worker"]
        if old is not None:
            old.stop()
            relay_box["worker"] = None
        rc = cfg.get("relay") or {}
        if rc.get("enabled") and rc.get("bucket") and rc.get("access_key_id"):
            try:
                w = relay.RelayWorker(rc, cfg["token"], relay.forward_local(port, cfg["token"]))
                w.start()
                relay_box["worker"] = w
                logging.info("OSS 中转已启动：%s/%s", rc.get("endpoint"), rc.get("bucket"))
            except Exception as e:  # noqa: BLE001
                logging.error("OSS 中转启动失败：%s", e)

    # OSS has no push channel to this local process. Stay offline until
    # explicitly opened, without changing LAN service or saved credentials.
    if "--relay-live" in sys.argv:
        start_relay()

    def stop():
        if relay_box["worker"] is not None:
            relay_box["worker"].stop()
        server.should_exit = True
        thread.join(timeout=5)

    if "--no-window" in sys.argv:
        print(f"HydroSpeak Hub {__version__} 已启动，端口 {port}。按 Ctrl+C 退出。")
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
    tk.Label(body, text="最省事：手机 App 在 设置 › Hub 里点“扫码连接”；电脑上点“复制连接码”，再到 App 里点“粘贴连接码”。"
                        "也可以手动填写下面任一地址和令牌（App 会自动选能连上的地址）。",
             bg=WHITE, fg=GREY, font=small, wraplength=470, justify="left").pack(anchor="w", pady=(6, 4))
    status_var = tk.StringVar()

    def copy(text: str, what: str) -> None:
        root.clipboard_clear()
        root.clipboard_append(text)
        root.update()                                   # 让剪贴板内容在窗口最小化后仍然有效
        status_var.set(f"已复制{what}")
        root.after(2500, lambda: status_var.set(""))

    def ro_entry(parent, text: str, width: int, color: str = INK):
        """只读但可以选中复制的文本框。"""
        e = tk.Entry(parent, font=font, fg=color, relief="flat", width=width, readonlybackground="#f3f6fb",
                     highlightthickness=0)
        e.insert(0, text)
        e.configure(state="readonly")
        return e

    addr_frame = tk.Frame(body, bg=WHITE)
    addr_frame.pack(anchor="w", fill="x")

    def refresh_addresses():
        for w in addr_frame.winfo_children():
            w.destroy()
        for a in addresses():
            url = f"http://{a['host']}:{port}"
            r = tk.Frame(addr_frame, bg=WHITE)
            r.pack(anchor="w", fill="x", pady=1)
            tk.Label(r, text=a["label"], width=12, anchor="w", bg=WHITE, fg=GREY, font=small).pack(side="left")
            ro_entry(r, url, 36, BLUE).pack(side="left", ipady=2)
            tk.Button(r, text="复制", command=lambda u=url, lb=a["label"]: copy(u, lb), relief="groove", padx=6,
                      font=small).pack(side="left", padx=6)

    refresh_addresses()
    row = tk.Frame(body, bg=WHITE)
    row.pack(anchor="w", fill="x", pady=(4, 0))
    tk.Label(row, text="令牌", width=12, anchor="w", bg=WHITE, fg=GREY, font=small).pack(side="left")
    ro_entry(row, cfg["token"], 36).pack(side="left", ipady=2)
    tk.Button(row, text="复制", command=lambda: copy(cfg["token"], "令牌"), relief="groove", padx=6,
              font=small).pack(side="left", padx=6)

    def current_code() -> str:
        return connect.encode(connect.connection_info(cfg, addresses(), port))

    def show_qr():
        try:
            matrix = connect.qr_matrix(current_code())
        except Exception as e:  # noqa: BLE001
            messagebox.showerror("无法生成二维码", str(e))
            return
        n = len(matrix)
        cell = max(3, min(9, 380 // n))
        top = tk.Toplevel(root)
        top.title("用手机扫码连接 Hub")
        top.configure(bg=WHITE)
        top.resizable(False, False)
        cv = tk.Canvas(top, width=n * cell, height=n * cell, bg=WHITE, highlightthickness=0)
        cv.pack(padx=24, pady=(20, 8))
        for y, line in enumerate(matrix):
            for x, dark in enumerate(line):
                if dark:
                    cv.create_rectangle(x * cell, y * cell, (x + 1) * cell, (y + 1) * cell, fill="#000000", width=0)
        tk.Label(top, text="手机打开 HydroSpeak → 设置 › Hub → 扫码连接\n二维码里有令牌和中转密钥，不要发给别人",
                 bg=WHITE, fg=GREY, font=small, justify="center").pack(pady=(0, 16))

    code_row = tk.Frame(body, bg=WHITE)
    code_row.pack(anchor="w", pady=(8, 0))
    tk.Button(code_row, text="复制连接码", command=lambda: copy(current_code(), "连接码（含令牌，只发给自己）"),
              bg=BLUE, fg=WHITE, activebackground="#123a7c", activeforeground=WHITE, relief="flat", padx=10, pady=3,
              font=font).pack(side="left")
    tk.Button(code_row, text="显示二维码", command=show_qr, relief="groove", padx=10, pady=2, font=font).pack(
        side="left", padx=(10, 0))
    tk.Label(code_row, textvariable=status_var, bg=WHITE, fg="#1d7a3a", font=small).pack(side="left", padx=10)

    relay_var = tk.StringVar()

    relay_end = [None]

    def pause_relay():
        if relay_end[0] is not None:
            root.after_cancel(relay_end[0])
            relay_end[0] = None
        w = relay_box["worker"]
        if w is not None:
            w.stop()
            relay_box["worker"] = None

    def open_relay(timed=True):
        if not (cfg.get("relay") or {}).get("enabled"):
            messagebox.showinfo("OSS 中转", "请先在设置中启用并保存中转配置。")
            return
        pause_relay()
        start_relay()
        if relay_box["worker"] is None:
            messagebox.showerror("OSS 中转", "中转启动失败，请检查配置和日志。")
        elif timed:
            relay_end[0] = root.after(15 * 60 * 1000, pause_relay)

    def refresh_relay_status():
        w = relay_box["worker"]
        rc = cfg.get("relay") or {}
        if w is None:
            relay_var.set("OSS 中转：未启用（没有 Tailscale 时，手机可经你的阿里云 OSS 连到 Hub）"
                          if not rc.get("enabled") else "OSS 中转已暂停，不产生轮询请求。直连仍可使用。")
        else:
            st = w.status()
            relay_var.set(f"OSS 中转：{'出错：' + st['error'] if st['error'] else '运行中'}，"
                          f"已转发 {st['handled']} 个请求（{rc.get('bucket')}）")
        root.after(3000, refresh_relay_status)

    def relay_dialog():
        if central:
            _message_box("LinkHub", "中转使用统一账户的 hydrospeak/ 目录，请在 LinkHub 修改。")
            return
        rc = dict(cfg.get("relay") or {})
        top = tk.Toplevel(root)
        top.title("OSS 中转设置")
        top.configure(bg=WHITE)
        top.resizable(False, False)
        frm = tk.Frame(top, bg=WHITE, padx=18, pady=14)
        frm.pack()
        tk.Label(frm, text="在阿里云开通 OSS、建一个私有存储桶和只能访问它的 AccessKey（步骤见仓库 docs/OSS.md），"
                           "填在下面。数据用令牌加密后才放进存储桶。", bg=WHITE, fg=GREY, font=small, wraplength=430,
                 justify="left").grid(row=0, column=0, columnspan=2, sticky="w", pady=(0, 8))
        fields = [("Endpoint", "endpoint", "例如 oss-cn-beijing.aliyuncs.com"), ("Bucket", "bucket", ""),
                  ("AccessKey ID", "access_key_id", ""), ("AccessKey Secret", "access_key_secret", ""),
                  ("前缀", "prefix", "")]
        entries = {}
        for i, (label, key, hint) in enumerate(fields, start=1):
            tk.Label(frm, text=label, bg=WHITE, fg=INK, font=small).grid(row=i, column=0, sticky="w", pady=3)
            e = tk.Entry(frm, width=40, font=font, show="•" if key == "access_key_secret" else "")
            e.insert(0, rc.get(key, "hydrospeak/" if key == "prefix" else ""))
            e.grid(row=i, column=1, sticky="w", pady=3)
            entries[key] = e
        enabled = tk.BooleanVar(value=bool(rc.get("enabled")))
        tk.Checkbutton(frm, text="启用 OSS 中转", variable=enabled, bg=WHITE, font=small).grid(
            row=len(fields) + 1, column=1, sticky="w")
        msg = tk.StringVar()
        tk.Label(frm, textvariable=msg, bg=WHITE, fg=INK, font=small, wraplength=430, justify="left").grid(
            row=len(fields) + 3, column=0, columnspan=2, sticky="w", pady=(6, 0))

        def collect() -> dict:
            out = {k: e.get().strip() for k, e in entries.items()}
            out["endpoint"] = out["endpoint"].replace("https://", "").replace("http://", "").strip("/")
            host = out["endpoint"]
            out["region"] = host[4:].split(".")[0].replace("-internal", "") if host.startswith("oss-") else ""
            out["prefix"] = (out["prefix"] or "hydrospeak/").rstrip("/") + "/"
            out["enabled"] = enabled.get()
            return out

        def test():
            c = collect()
            if not all(c[k] for k in ("endpoint", "region", "bucket", "access_key_id", "access_key_secret")):
                msg.set("请把五项都填好（Endpoint 形如 oss-cn-beijing.aliyuncs.com）")
                return
            msg.set("正在测试…")

            def run():
                try:
                    text = relay.self_test(c, cfg["token"])
                except Exception as e:  # noqa: BLE001
                    text = f"测试失败：{e}"
                root.after(0, lambda: msg.set(text))

            threading.Thread(target=run, daemon=True).start()

        def save():
            c = collect()
            cfg["relay"] = c
            save_local()
            pause_relay()
            top.destroy()
            messagebox.showinfo("已保存", "OSS 中转设置已保存。\n\n请在手机和另一台电脑上重新扫码或粘贴连接码，"
                                         "它们才会知道怎么经 OSS 连到 Hub。")

        btn = tk.Frame(frm, bg=WHITE)
        btn.grid(row=len(fields) + 2, column=1, sticky="w", pady=(8, 0))
        tk.Button(btn, text="测试连接", command=test, relief="groove", padx=10, font=small).pack(side="left")
        tk.Button(btn, text="保存", command=save, bg=BLUE, fg=WHITE, relief="flat", padx=14, font=small).pack(
            side="left", padx=8)
        tk.Button(btn, text="取消", command=top.destroy, relief="groove", padx=10, font=small).pack(side="left")

    relay_row = tk.Frame(body, bg=WHITE)
    relay_row.pack(anchor="w", fill="x", pady=(10, 0))
    tk.Label(relay_row, textvariable=relay_var, bg=WHITE, fg=GREY, font=small, wraplength=380, justify="left").pack(
        side="left")
    tk.Button(relay_row, text="设置…", command=relay_dialog, relief="groove", padx=8, font=small).pack(
        side="left", padx=8)
    controls = tk.Frame(body, bg=WHITE)
    controls.pack(anchor="w", pady=4)
    for text, command in [("中转 15 分钟", open_relay),
                          ("持续中转（会轮询）", lambda: open_relay(False)),
                          ("暂停中转", pause_relay)]:
        tk.Button(controls, text=text, command=command, relief="groove", padx=6, font=small).pack(
            side="left", padx=3)
    refresh_relay_status()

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
            save_local()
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
