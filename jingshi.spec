# -*- mode: python ; coding: utf-8 -*-
import os
from pathlib import Path
from PyInstaller.utils.hooks import collect_data_files, collect_dynamic_libs, copy_metadata

src = Path(SPECPATH)
assets = Path(os.environ.get("JINGSHI_ASSETS", src / "clients" / "assets"))
if not (assets / "asr" / "model.int8.onnx").exists():
    raise SystemExit("缺少离线模型，请检查 clients/assets/asr")
datas = [(str(src / "style.qss"), "."), (str(assets / "asr"), "asr"),
         (str(assets / "sample" / "demo.wav"), "sample"),
         (str(src / "验收样例" / "双语课堂.mp4"), "sample"),
         (str(src / "验收样例" / "双语课堂.json"), "sample")]
for package in ("opencc", "pypinyin", "faster_whisper"):
    datas.extend(collect_data_files(package))
for package in ("faster-whisper", "ctranslate2", "tokenizers", "onnxruntime", "numpy", "huggingface-hub",
                "pypinyin", "opencc-python-reimplemented", "sherpa-onnx", "kaldi-native-fbank", "av",
                "PySide6", "PySide6_Addons", "PySide6_Essentials", "shiboken6", "PyAudioWPatch"):
    datas.extend(copy_metadata(package))
binaries = []
for package in ("sherpa_onnx", "ctranslate2", "onnxruntime", "pyaudiowpatch"):
    binaries.extend(collect_dynamic_libs(package))
a = Analysis([str(src / "windows_entry.py")], pathex=[str(src)], binaries=binaries, datas=datas,
             hiddenimports=["pyaudiowpatch", "kaldi_native_fbank", "opencc", "sherpa_onnx.lib._sherpa_onnx"],
             hookspath=[], runtime_hooks=[],
             excludes=["IPython", "torch", "tensorflow", "transformers", "matplotlib", "pytest",
                       "tkinter", "pandas", "scipy", "PySide6.QtWebEngineCore", "onnxruntime.quantization"],
             noarchive=False, optimize=1)
pyz = PYZ(a.pure)
exe = EXE(pyz, a.scripts, [], exclude_binaries=True, name="精拾", debug=False,
          bootloader_ignore_signals=False, strip=False, upx=False, console=False, icon=str(src/"jingshi.ico"))
coll = COLLECT(exe, a.binaries, a.datas, strip=False, upx=False, name="精拾")
