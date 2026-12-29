"""Portable launch and offline package self-check.

The self-check creates a separate temporary library and uses only the bundled
synthetic recording. It never opens an audio input or queries a model server.
"""
import json
import multiprocessing
import os
import sys
import tempfile
import traceback
from pathlib import Path


def verify(destination):
    with tempfile.TemporaryDirectory(prefix="Jingshi-check-") as folder:
        os.environ.update(QT_QPA_PLATFORM="offscreen", JINGSHI_HOME=folder, HF_HUB_OFFLINE="1")
        data = {"ok": False}
        try:
            from app import QApplication, Window, style_application, ReviewDialog, ExportDialog
            from engine import Session
            from models import DEFAULTS, Transcriber
            from storage import export_session, load_session, SUMMARY, RECORDING, recording_path
            from summaries import generate
            from terms import session_terms
            import pyaudiowpatch as sound
            import av
            app = QApplication([])
            style_application(app)
            example = Path(__file__).resolve().parent / "sample" / "demo.wav"
            if not example.is_file():
                example = Path(__file__).resolve().parent / "验收样例" / "双语课堂.mp4"
            config = dict(DEFAULTS, asr_path="", asr_mode="local", text_mode="rules", local_enhance=False)
            focus = dict(title="语音识别", language="", context="学习通，签到，语音识别，解码", names="张昊，Hao",
                         terms=session_terms("语音识别", "", None), labels=["签到", "扫码", "点名回答", "考试重点", "提交期限"],
                         custom="", knowledge=False)
            window = Window()
            window.show()
            app.processEvents()
            session = Session(config, focus, "quick", str(example), Transcriber())
            session.run()
            record = load_session(session.folder)
            if not record or record.get("error"):
                raise RuntimeError(str(record and record.get("error") or "未生成记录"))
            data.update(model=record.get("stream_model"), acoustic=record.get("contextual_asr"),
                        events=[(e["label"], e.get("code")) for e in record["events"]],
                        av=av.__version__, capture=sound.__version__, duration=record["duration"],
                        text=[row["text"] for row in record["rows"]])
            window.show_record(session.folder, record)
            app.processEvents()
            errors = generate(session.folder, record, config, None, lambda *_: None)
            out, missing = export_session(session.folder, Path(folder))
            scope = ExportDialog(window, session.folder)
            if scope.scope.currentData() != "clips":
                raise RuntimeError("导出默认选项应为只附重点原声")
            text, misses_text = export_session(session.folder, Path(folder), "text")
            full, misses_full = export_session(session.folder, Path(folder), "full")
            data["exports"] = [len(list(p.rglob("*.wav"))) for p in (text, out, full)]
            count = len(record["events"])
            if data["exports"] != [0, count, count+1] or misses_text or misses_full:
                raise RuntimeError("导出内容或原声数量错误")
            data["notes"] = (out / SUMMARY).is_file()
            data["missing"] = missing
            data["subtitles"] = (out / "课堂字幕.srt").is_file()
            dialog = ReviewDialog(window, session.folder)
            dialog.run()
            if not dialog.output:
                raise RuntimeError(dialog.problem or "未完成精校")
            reviewed = load_session(dialog.output)
            window.show_record(dialog.output, reviewed)
            app.processEvents()
            data["review"] = {"rows": len(reviewed["rows"]), "events": len(reviewed["events"]),
                              "shared_audio": recording_path(dialog.output) == session.folder / RECORDING,
                              "summary_isolated": not (dialog.output / SUMMARY).exists()}
            window.review_transcript()
            if window.folder != session.folder:
                raise RuntimeError("切回初稿失败")
            window.review_transcript()
            app.processEvents()
            if (window.folder != dialog.output or not data["subtitles"] or not all(data["review"].values())
                    or len(reviewed["events"]) != len(record["events"])):
                raise RuntimeError("精校切换或字幕导出失败")
            from PySide6.QtCore import QEventLoop, QTimer
            from demo_report import REPORT
            loop = QEventLoop()
            timeout = QTimer(window)
            timeout.setSingleShot(True)
            timeout.timeout.connect(window.stop_session)
            window.session_saved.connect(lambda *_: loop.quit())
            window.warn = lambda text: errors.append(text)
            window.audio.setMuted(True)
            window.start_lesson()
            if not window.session:
                raise RuntimeError("无法启动内置演示")
            timeout.start(105000)
            loop.exec()
            timeout.stop()
            data["demo"] = (window.folder / REPORT).read_text(encoding="utf8")
            if ("仅标记" not in data["demo"] or "数字不一致" in data["demo"]
                    or "未检测到" in data["demo"] or "提前结束" in data["demo"]):
                raise RuntimeError("模拟参会和弹窗验收未通过")
            window.close()
            if errors or missing or not data["notes"] or not data["acoustic"]:
                raise RuntimeError(str(errors or "模型、总结或片段校验未通过"))
            if not ({"签到", "点名回答", "考试重点"} <= {e[0] for e in data["events"]} and
                    "7319" in "".join(data["text"])):
                raise RuntimeError("示例提醒或数字不完整")
            data["ok"] = True
        except Exception:
            data["failure"] = traceback.format_exc()
        destination.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf8")
        return 0 if data["ok"] else 1


if __name__ == "__main__":
    multiprocessing.freeze_support()
    if len(sys.argv) == 3 and sys.argv[1] == "--self-test":
        sys.exit(verify(Path(sys.argv[2]).resolve()))
    from app import main
    sys.exit(main())
