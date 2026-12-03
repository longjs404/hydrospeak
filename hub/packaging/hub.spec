# -*- mode: python ; coding: utf-8 -*-
# PyInstaller 打包配置：生成文件夹版 dist/HydroSpeakHub/HydroSpeakHub.exe（启动快，杀毒软件误报少）。
# 用法：在 hub 目录下运行  python -m PyInstaller --noconfirm --clean packaging/hub.spec
from pathlib import Path

from PyInstaller.utils.hooks import collect_submodules

ROOT = Path(SPECPATH).resolve().parent
hidden = collect_submodules("uvicorn") + collect_submodules("hydrospeak_hub")
datas = [
    (str(ROOT / "hydrospeak_hub" / "resources"), "hydrospeak_hub/resources"),
    (str(ROOT / "packaging" / "hub.ico"), "packaging"),
]

a = Analysis(
    [str(ROOT / "launcher.py")],
    pathex=[str(ROOT)],
    hiddenimports=hidden,
    datas=datas,
    excludes=["torch", "tensorflow", "matplotlib", "pandas", "scipy", "numpy", "IPython", "notebook", "pytest",
              "PyQt5", "PyQt6", "PySide2", "PySide6"],
    noarchive=False,
)
pyz = PYZ(a.pure)
exe = EXE(pyz, a.scripts, [], exclude_binaries=True, name="HydroSpeakHub", console=False,
          icon=str(ROOT / "packaging" / "hub.ico"), upx=False)
coll = COLLECT(exe, a.binaries, a.datas, name="HydroSpeakHub", upx=False)
