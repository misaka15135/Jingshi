"""User-initiated, read-only second pass over this recording's PCM.

The completed review has an independent transcript, notes and segment files.
It shares the original recording. The live session and popup evidence are
never replaced, even if the second pass is cancelled, interrupted or empty.
"""
from copy import deepcopy
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory
import wave

from classroom import ClassroomASR, RollingChunks
from events import LABELS, URGENT, detect, normalize_code
from media import RATE
from models import TO_SIMPLIFIED
from refinement import normalize_terms
from storage import (
    REVIEW, RECORDING, TRANSCRIPT, atomic_text, load_session, save_segment,
    transcript, write_json,
)
from terms import session_terms


def align_events(events, old_rows, rows):
    old = {r["id"]: r for r in old_rows}
    result = []
    for event in deepcopy(events):
        hit = old.get(event.get("evidence"))
        anchor = (hit["start"] + hit["end"]) / 2 if hit else event["trigger"]
        if event["label"] == "手动标记":
            anchor = event["trigger"]
        overlap = [r for r in rows if r["end"] > event["start"] and r["start"] < event["end"]]
        at = min(overlap, key=lambda r: (max(r["start"]-anchor, anchor-r["end"], 0),
                                         abs(r["start"]-anchor)), default=None)
        event["first"] = overlap[0]["id"] if overlap else 1
        event["last"] = overlap[-1]["id"] if overlap else 0
        event["evidence"] = at["id"] if at else None
        # Retain what the actual notification said. Only its timeline
        # destination and the surrounding excerpt change between editions.
        for notice in event.get("notices", []):
            previous = old.get(notice["evidence"])
            t = previous["start"] if previous else notice["time"]
            if overlap:
                notice["evidence"] = min(overlap, key=lambda row: abs(row["start"]-t))["id"]
        result.append(event)
    return result


def _stamp(file):
    stat = file.stat()
    return stat.st_ino, stat.st_size, stat.st_mtime_ns


def review_session(folder: Path, cancelled, progress):
    """Return the completed directory or None when cancelled, without network I/O."""
    if folder.name == REVIEW or folder.is_symlink():
        raise ValueError("请打开原始会话后精校")
    draft = load_session(folder)
    if not draft or not draft.get("ended"):
        raise ValueError("会话还未结束或已删除")
    target = folder / REVIEW
    if target.exists() or target.is_symlink():
        raise ValueError("精校目录已存在，未覆盖现有文件")
    source = folder / RECORDING
    if not source.is_file() or source.is_symlink():
        raise ValueError("找不到原始录音")
    watched = (source, folder / "session.json")
    snapshot = tuple(map(_stamp, watched))
    if cancelled():
        return None
    terms = draft.get("asr_terms")
    if not isinstance(terms, list) or not terms:
        terms = session_terms(draft["title"], "", None)
    terms = tuple(t[:64] for t in terms[:80] if isinstance(t, str))
    language = draft.get("language", "")
    if language not in ("zh", "en", ""):
        language = ""
    selected = draft.get("attention", LABELS)
    if not isinstance(selected, (list, tuple)):
        selected = LABELS
    focus = dict(labels=[key for key in LABELS if key in selected], names="", custom="")
    rows = []

    with wave.open(str(source), "rb") as audio:
        total = audio.getnframes()
        if (audio.getsampwidth(), audio.getframerate(), audio.getnchannels()) != (2, RATE, 1) or total < RATE // 5:
            raise ValueError("仅支持本机保存的有效单声道原声")
        if snapshot[0][1] < total*2+44:
            raise ValueError("原声文件不完整")
        progress(0)
        slicer = RollingChunks(quick=True)
        model = ClassroomASR(language, terms, focus["labels"], quick=True)

        def handle(start, end, window):
            def urgent(text, first):
                trial = dict(id=len(rows)+1, start=first, end=end, text=normalize_code(text))
                return any(key in URGENT for key, *_ in detect(trial, rows, focus))

            for a, b, text in model.decode(start, end, window, urgent):
                text = normalize_code(normalize_terms(TO_SIMPLIFIED.convert(text.strip()), draft["title"]))
                if text:
                    rows.append(dict(id=len(rows)+1, start=max(0., a), end=max(0., a, b), text=text))
            progress(min(94, int(94 * end * RATE / total)))

        while not cancelled() and (block := audio.readframes(RATE)):
            for cut in slicer.feed(block):
                if cancelled():
                    return None
                handle(*cut)
        if cancelled():
            return None
        if audio.tell() < total:
            raise ValueError("原声读取中断")
        for cut in slicer.finish():
            if cancelled():
                return None
            handle(*cut)
    if cancelled():
        return None
    if not rows:
        raise ValueError("没有找到清晰语音，已保留初稿")
    record = dict(draft, rows=rows, events=align_events(draft["events"], draft["rows"], rows),
                  reviewed=datetime.now().astimezone().isoformat(), stream_model="SenseVoice",
                  contextual_asr=bool(model.acoustic), duration=total/RATE)
    record.pop("error", None)
    record.pop("contextual_fallback", None)
    # A fresh subdirectory holds only files we just produced. Never clean an
    # existing user folder or replace a version supplied outside the app.
    with TemporaryDirectory(prefix=".review-", dir=folder) as temp:
        stage = Path(temp) / "new"
        stage.mkdir()
        atomic_text(stage / TRANSCRIPT, transcript(rows))
        for i, event in enumerate(record["events"]):
            if cancelled():
                return None
            save_segment(stage, event, rows, source=source)
            progress(94 + int(5 * (i+1) / len(record["events"])))
        write_json(stage / "session.json", record)
        if cancelled():
            return None
        if not load_session(stage) or tuple(map(_stamp, watched)) != snapshot or source.is_symlink():
            raise ValueError("原声或会话发生变化，未切换初稿")
        if target.exists() or target.is_symlink():
            raise ValueError("精校目录已存在，未覆盖现有文件")
        stage.rename(target)
    progress(100)
    return target
