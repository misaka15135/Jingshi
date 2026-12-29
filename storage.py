import json
import os
import re
import shutil
import uuid
import wave
from datetime import datetime, timedelta
from pathlib import Path

from media import RATE


ROOT = Path(os.getenv("JINGSHI_HOME") or Path(os.getenv("LOCALAPPDATA", Path.home())) / "Jingshi")
SESSIONS = ROOT / "会话"
RECORDING = "整场录音.wav"
TRANSCRIPT = "完整转写.txt"
SUMMARY = "总结.txt"
REVIEW = "精校稿"
SEGMENTS = "重点片段"
SEGMENT_FILES = {"audio": "片段音频.wav", "text": "片段转写.txt", "summary": "片段总结.txt"}


def timestamp(seconds):
    hours, seconds = divmod(max(0, int(seconds)), 3600)
    minutes, seconds = divmod(seconds, 60)
    return f"{hours:02}:{minutes:02}:{seconds:02}" if hours else f"{minutes:02}:{seconds:02}"


def safe_name(value):
    return re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", value).strip(" .")[:65] or "未命名"


def atomic_text(path, value):
    temp = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
    try:
        temp.write_text(value, encoding="utf-8")
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)


def read_json(path, default):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (ValueError, OSError):
        return default


def write_json(path, value):
    atomic_text(path, json.dumps(value, ensure_ascii=False))


def transcript(rows):
    return "".join(f"[{timestamp(row['start'])}] {row['text']}\n" for row in rows)


def segment_path(folder, event):
    return folder / SEGMENTS / f"{event['id']:03d}_{safe_name(event['label'])}"


def new_session(title, mode):
    now = datetime.now().astimezone()
    folder = SESSIONS / f"{now:%Y%m%d-%H%M%S}_{safe_name(title)}_{uuid.uuid4().hex[:6]}"
    folder.mkdir(parents=True)
    record = {"title": title, "mode": mode, "started": now.isoformat(), "ended": None,
              "duration": 0, "rows": [], "events": []}
    write_json(folder / "session.json", record)
    return folder, record


def _instant(value):
    return type(value) in (int, float) and 0 <= value < 100_000_000


def _read_event(folder, event):
    """One broken marker must not make a recording or other markers unusable."""
    if (not isinstance(event, dict) or type(event.get("id")) is not int or not 0 < event["id"] < 10**9
            or not isinstance(event.get("label"), str) or not isinstance(event.get("text"), str)
            or not all(_instant(event.get(k)) for k in ("start", "end", "trigger"))
            or event["end"] < event["start"]
            or not all(type(event.get(k)) is int for k in ("first", "last"))
            or not (event.get("evidence") is None or type(event["evidence"]) is int)
            or not all(isinstance(event.get(k), bool) for k in ("closed", "alert"))
            or not isinstance(event.get("certainty"), str)):
        return None
    if not event.get("interrupted") and not segment_path(folder, event).is_dir():
        return None
    event.setdefault("evidence", None)
    notices = event.get("notices")
    event["notices"] = [n for n in notices if isinstance(n, dict) and type(n.get("evidence")) is int
                        and _instant(n.get("time"))] if isinstance(notices, list) else []
    for key in ("kind", "topic", "code"):
        if key in event and not isinstance(event[key], str):
            event.pop(key)
    if "slide" in event:
        ref = event["slide"]
        if not isinstance(ref, dict) or not isinstance(ref.get("title"), str) or type(ref.get("page")) is not int:
            del event["slide"]
        elif not isinstance(ref.get("comparison"), list) or not all(isinstance(s, str) for s in ref["comparison"]):
            ref.pop("comparison", None)
    return event


def original_folder(folder):
    return folder.parent if folder.name == REVIEW else folder


def recording_path(folder):
    return original_folder(folder) / RECORDING


def load_session(folder):
    if folder.is_symlink() or (folder / "session.json").is_symlink():
        return None
    if folder.name == REVIEW and folder.resolve().parent != folder.parent.resolve():
        return None
    record = read_json(folder / "session.json", None)
    if not isinstance(record, dict) or "started" not in record:
        return None
    try:
        datetime.fromisoformat(record["started"])
        if record.get("ended"):
            datetime.fromisoformat(record["ended"])
        if not isinstance(record["title"], str) or not _instant(record["duration"]):
            return None
        if record.get("error") and not isinstance(record["error"], str):
            del record["error"]
        rows = record.get("rows", [])
        if not isinstance(rows, list) or not isinstance(record.get("events", []), list):
            return None
        if any(not isinstance(r, dict) or not isinstance(r.get("text"), str)
               or type(r.get("id")) is not int or not _instant(r.get("start")) or not _instant(r.get("end"))
               or r["start"] > r["end"] for r in rows):
            return None
        record["rows"] = rows if (folder / TRANSCRIPT).is_file() else []
        record["events"] = [result for e in record.get("events", [])
                            if (result := _read_event(folder, e)) is not None]
        return record
    except (KeyError, ValueError, TypeError, OverflowError, OSError):
        return None


class HistoryIndex:
    """Cache only the list/search view, in memory. Re-open the full record on selection."""

    def __init__(self):
        self.cache = {}

    @staticmethod
    def _stamp(file):
        try:
            st = file.stat()
            return st.st_mtime_ns, st.st_size, st.st_ino
        except OSError:
            return None

    def scan(self, excluded=()):
        current = {}
        if SESSIONS.is_dir():
            root = SESSIONS.resolve()
            for folder in SESSIONS.iterdir():
                if folder in excluded or not folder.is_dir() or folder.is_symlink() or folder.resolve().parent != root:
                    continue
                files = ("session.json", TRANSCRIPT, f"{REVIEW}/session.json", f"{REVIEW}/{TRANSCRIPT}")
                stamp = tuple(self._stamp(folder / name) for name in files)
                if stamp[0] is None:
                    continue
                cached = self.cache.get(folder)
                if cached and cached[0] == stamp:
                    current[folder] = cached
                    continue
                record = load_session(folder)
                if not record:
                    continue
                header = {key: record.get(key) for key in ("title", "started", "duration", "ended")}
                header["search"] = "\n".join([header["title"], *(r["text"] for r in record["rows"])]).casefold()
                second = load_session(folder / REVIEW) if stamp[2] and stamp[3] else None
                header["review_search"] = "\n".join(r["text"] for r in second["rows"]).casefold() if second else ""
                if header["review_search"]:
                    header["search"] += "\n" + header["review_search"]
                current[folder] = stamp, header
        self.cache = current
        return sorted(((k, v[1]) for k, v in current.items()), key=lambda item: item[1]["started"], reverse=True)


def subtitles(rows):
    """Emit one non-overlapping SRT cue per row, preserving timestamps and numeric strings."""
    def elapsed(ms):
        seconds, milli = divmod(ms, 1000)
        minutes, sec = divmod(seconds, 60)
        hour, minute = divmod(minutes, 60)
        return f"{hour:02}:{minute:02}:{sec:02},{milli:03}"

    cues = []
    for row in rows:
        text = " ".join(row["text"].strip().splitlines()).strip()
        if not text:
            continue
        start = round(row["start"] * 1000)
        end = max(start + 1, round(row["end"] * 1000))
        if cues and start <= cues[-1][0]:
            prior = cues[-1]
            prior[1], prior[2] = max(end, prior[1]), prior[2] + " " + text
        else:
            if cues:
                cues[-1][1] = min(start, cues[-1][1])
            cues.append([start, end, text])
    return "".join(f"{i}\n{elapsed(a)} --> {elapsed(b)}\n{text}\n\n"
                   for i, (a, b, text) in enumerate(cues, 1))


def history():
    if not SESSIONS.is_dir():
        return []
    records = [(folder, load_session(folder)) for folder in SESSIONS.iterdir()
               if folder.is_dir() and folder.resolve().parent == SESSIONS.resolve()]
    return sorted([(folder, record) for folder, record in records if record],
                  key=lambda entry: entry[1]["started"], reverse=True)


def delete_session(folder):
    if folder.resolve().parent != SESSIONS.resolve() or not (folder / "session.json").is_file():
        raise ValueError("找不到可删除的会话")
    shutil.rmtree(folder)


def cleanup(days, excluded=(), *, index=None):
    if type(days) is not int or not 0 < days <= 3650:
        return
    cutoff = datetime.now().astimezone() - timedelta(days=days)
    records = index.scan(excluded) if index else history()
    for folder, record in records:
        if folder not in excluded and record.get("ended") and datetime.fromisoformat(record["ended"]).astimezone() < cutoff:
            # Only a fresh, valid record can cause a permanent deletion.
            fresh = load_session(folder)
            if fresh and fresh.get("ended") == record["ended"]:
                delete_session(folder)


def save_segment(folder, event, rows, *, source=None):
    source = recording_path(folder) if source is None else source
    if not source.is_file() or source.is_symlink():
        raise FileNotFoundError("会话录音已被删除")
    path = segment_path(folder, event)
    path.mkdir(parents=True, exist_ok=True)
    excerpt = [row for row in rows if event["first"] <= row["id"] <= event["last"]]
    atomic_text(path / SEGMENT_FILES["text"], transcript(excerpt))
    with wave.open(str(source), "rb") as recording:
        start = min(recording.getnframes(), round(event["start"] * RATE))
        stop = min(recording.getnframes(), round(event["end"] * RATE))
        recording.setpos(start)
        target = path / SEGMENT_FILES["audio"]
        with wave.open(str(target), "wb") as clip:
            clip.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            remaining = stop - start
            while remaining > 0:
                block = recording.readframes(min(remaining, RATE * 15))
                if not block:
                    break
                clip.writeframesraw(block)
                remaining -= len(block) // 2


def export_session(folder, destination, scope="clips"):
    """Export one edition. A directory only becomes visible as final after all writes."""
    import tempfile

    if scope not in {"clips", "text", "full"}:
        raise ValueError("请选择要导出的内容")
    record = load_session(folder)
    if record is None:
        raise ValueError("会话已被删除或无法读取")
    name = folder.parent.name + "_精校" if folder.name == REVIEW else folder.name
    name += {"text": "_文字", "full": "_完整", "clips": ""}[scope]
    target = destination / name
    if target.exists() or target.is_symlink():
        target = destination / f"{name}_导出_{uuid.uuid4().hex[:8]}"
    missing = []
    root = original_folder(folder).resolve()

    def copy(source, output):
        if (source.is_file() and not source.is_symlink()
                and source.resolve().is_relative_to(root)):
            shutil.copy2(source, output)
        else:
            missing.append(output.relative_to(staging).as_posix())

    with tempfile.TemporaryDirectory(prefix=".jingshi-", dir=destination) as temp:
        staging = Path(temp) / "资料"
        staging.mkdir()
        if record["rows"]:
            atomic_text(staging / "课堂字幕.srt", subtitles(record["rows"]))
        copy(folder / TRANSCRIPT, staging / TRANSCRIPT)
        if (folder / SUMMARY).exists():
            copy(folder / SUMMARY, staging / SUMMARY)
        if scope == "full":
            copy(recording_path(folder), staging / RECORDING)
        for event in record["events"]:
            source = segment_path(folder, event)
            output = staging / source.relative_to(folder)
            output.mkdir(parents=True)
            if event.get("kind"):
                lines = [event["kind"], event["text"]]
                if ref := event.get("slide"):
                    lines += [f"相关课件 · 第 {ref['page']} 页  {ref['title']}", *ref.get("comparison", [])]
                atomic_text(output / "知识点.txt", "\n".join(lines))
            for key, filename in SEGMENT_FILES.items():
                if key == "audio" and scope == "text":
                    continue
                if key == "summary" and not (source / filename).exists():
                    continue
                copy(source / filename, output / filename)
        staging.rename(target)
    return target, missing


def recover_interruptions():
    """Call only while holding the application lock, before starting sessions.

    Never create a missing file or segment: external deletions are authoritative.
    Only JingShi's canonical 16 kHz PCM WAV header is eligible for repair.
    """
    import struct

    recovered, errors = [], []
    if not SESSIONS.is_dir():
        return recovered, errors
    for folder in SESSIONS.iterdir():
        try:
            if not folder.is_dir() or folder.resolve().parent != SESSIONS.resolve():
                continue
            path = folder / "session.json"
            if path.is_symlink():
                continue
            record = read_json(path, None)
            if not isinstance(record, dict) or not record.get("started") or record.get("ended"):
                continue
            source = folder / RECORDING
            if source.is_file() and not source.is_symlink():
                with source.open("r+b") as f:
                    header = f.read(44)
                    length = f.seek(0, os.SEEK_END) - 44
                    fmt = struct.pack("<4sIHHIIHH4s", b"fmt ", 16, 1, 1, RATE, RATE*2, 2, 16, b"data")
                    if (header[:4] == b"RIFF" and header[8:12] == b"WAVE"
                            and header[12:40] == fmt and 0 <= length <= 0xffffffff - 36):
                        length -= length % 2
                        if (int.from_bytes(header[4:8], "little") != 36 + length
                                or int.from_bytes(header[40:44], "little") != length):
                            f.seek(4)
                            f.write(struct.pack("<I", 36 + length))
                            f.seek(40)
                            f.write(struct.pack("<I", length))
                        record["duration"] = length / (2 * RATE)
            for event in record.get("events", []):
                if not event.get("closed"):
                    event["closed"] = True
                    event["interrupted"] = True
            record["interrupted"] = True
            record["error"] = "上次会话意外中断，已保留可用的录音与转写。"
            record["ended"] = datetime.now().astimezone().isoformat()
            write_json(path, record)
            recovered.append(folder)
        except (OSError, ValueError, TypeError, AttributeError) as exc:
            errors.append(f"{folder.name} · {exc}")
    return recovered, errors


def save_cue(folder, record, instant, title="手动标记"):
    """Bookmark a precise audio position including an 8 second lead-in."""
    duration = record["duration"]
    instant = min(duration, max(0., instant))
    left, right = max(0., instant - 8), min(duration, instant + 8)
    rows = [r for r in record["rows"] if r["end"] >= left and r["start"] <= right]
    evidence = min(rows, key=lambda r: abs(r["start"] - instant), default=None)
    # A bookmark may be in silence or precede the first transcript.
    index = max((event["id"] for event in record["events"]), default=0) + 1
    existing = folder / SEGMENTS
    if existing.is_dir():
        index = max(index, 1+max((int(child.name.split("_")[0]) for child in existing.iterdir()
                                 if child.name.split("_")[0].isdecimal()), default=0))
    event = dict(id=index, label="手动标记", topic=title,
                 first=rows[0]["id"] if rows else 1, last=rows[-1]["id"] if rows else 0,
                 evidence=evidence["id"] if evidence else None,
                 trigger=instant, start=left, end=right, mark_only=True, closed=True, alert=False,
                 notices=[], changes=[], code="", certainty="confirmed", shown_after=None,
                 text=evidence["text"] if evidence else "此处暂无转写，可回听原声")
    save_segment(folder, event, record["rows"])
    record["events"].append(event)
    return event
