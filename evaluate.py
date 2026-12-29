"""Run a media fixture through the desktop workflow and score the result."""

import argparse
import bisect
import json
import os
import re
import sys
import tempfile
import time
import unicodedata
from pathlib import Path


def units(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?|\d+|[\u3400-\u9fff]", unicodedata.normalize("NFKC", text).casefold())


def edit_distance(reference, output):
    previous = list(range(len(output) + 1))
    for index, left in enumerate(reference, 1):
        current = [index]
        for offset, right in enumerate(output, 1):
            current.append(min(current[-1] + 1, previous[offset] + 1,
                               previous[offset - 1] + int(left != right)))
        previous = current
    return previous[-1]


def wall_at(clocks, cue):
    positions = [position for position, _ in clocks]
    right = bisect.bisect_left(positions, cue)
    if right == len(clocks):
        return None
    if right == 0:
        position, clock = clocks[0]
        return clock - (position - cue)
    t1, w1 = clocks[right - 1]
    t2, w2 = clocks[right]
    return w1 + (w2 - w1) * (cue - t1) / (t2 - t1)


def observations(record, popups, mode):
    results = []
    for event in record["events"]:
        details = {"event_id": event["id"], "label": event["label"],
                   "start": event["start"], "end": event["end"]}
        if event.get("kind"):
            details["kind"] = event["kind"]
        if event.get("topic"):
            details["topic"] = event["topic"]
        if event.get("mark_only"):
            results.append(details | {"behavior": "mark", "cue": event["trigger"], "evidence": event["evidence"]})
        for index, notice in enumerate(event["notices"]):
            shown = popups.get((event["id"], index + 1))
            if mode == "simulate" and shown is None:
                continue
            results.append(details | {"behavior": "update" if index else "alert", "cue": notice["time"],
                                      "evidence": notice["evidence"], "shown": shown})
    rows = {row["id"]: row["text"] for row in record["rows"]}
    return [item | {"text": rows.get(item["evidence"], "")} for item in results]


def score(expected, actual, clocks, window, realtime):
    from events import URGENT

    remaining = set(range(len(actual)))
    matches = []
    # Match the closest compatible occurrences first, with a one-to-one assignment.
    ordered = sorted((abs(target["cue"] - item["cue"]), i, j)
                     for i, target in enumerate(expected) for j, item in enumerate(actual)
                     if (target["label"], target["behavior"]) == (item["label"], item["behavior"])
                     and ("kind" not in target or target["kind"] == item.get("kind"))
                     and ("topic" not in target or target["topic"] == item.get("topic"))
                     and abs(target["cue"] - item["cue"]) <= window)
    assigned = {}
    for _, i, j in ordered:
        if i not in assigned and j in remaining:
            assigned[i] = j
            remaining.remove(j)
    for i, target in enumerate(expected):
        item = actual[assigned[i]] if i in assigned else None
        match = {"expected": target, "actual": item}
        if item is not None:
            for boundary in ("start", "end"):
                if boundary in target:
                    match[f"{boundary}_error_s"] = round(item[boundary] - target[boundary], 3)
            if realtime and target["behavior"] != "mark":
                expected_clock = wall_at(clocks, target["cue"])
                if expected_clock is not None:
                    delay = round(item["shown"] - expected_clock, 3)
                    limit = target.get("deadline", 2 if target["label"] in URGENT else 5)
                    match.update(delay_s=delay, deadline_s=limit, on_time=(-0.25 <= delay <= limit))
        matches.append(match)
    return matches, [actual[i] for i in sorted(remaining)]


def execute(args, annotation):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QApplication

    from app import Window, style_application
    from events import LABELS
    from models import TO_SIMPLIFIED

    app = QApplication([])
    style_application(app)
    app.setQuitOnLastWindowClosed(False)
    window = Window()
    if not getattr(args, "visible", False):
        # Keep real QMediaPlayer clocks but never play private classroom
        # audio through the user's speakers during an unattended evaluation.
        window.audio.setMuted(True)
    window.show()
    window.config.update(asr_mode="local", text_mode="rules")
    if getattr(args, "builtin", False):
        window.config.update(classroom_asr=True, asr_path="")
    if args.model or getattr(args, "whisper", False):
        window.config["classroom_asr"] = False
    if args.model:
        window.config["asr_path"] = str(args.model.resolve())
    window.mode.setCurrentIndex(window.mode.findData(args.mode))
    window.source = args.media
    if getattr(args, "deck", None):
        from lecture import Slides, read_deck
        window.deck = Slides(read_deck(args.deck), args.deck)
    window.knowledge.setChecked(bool(window.deck or annotation.get("knowledge")))
    window.title.setText(annotation.get("title", args.media.stem))
    window.context.setText(annotation.get("context", ""))
    window.names.setText(annotation.get("names", ""))
    window.custom.setPlainText(annotation.get("custom", ""))
    window.language.setCurrentIndex(window.language.findData(annotation.get("language", "")))
    labels = annotation.get("labels", LABELS)
    for name, check in window.checks.items():
        check.setChecked(name in labels)
    clocks = []
    popups = {}
    finished = []
    errors = []
    timed_out = False
    started = time.monotonic()

    def position(milliseconds):
        seconds = milliseconds / 1000
        if seconds >= 0 and (not clocks or seconds > clocks[-1][0]):
            clocks.append((seconds, time.monotonic()))

    def notice(event, shown_at):
        popups[event["id"], len(event["notices"])] = shown_at

    def saved(folder, record):
        finished.append(record)
        QTimer.singleShot(50, app.quit)

    def timeout():
        nonlocal timed_out
        timed_out = True
        window.stop_session()

    window.warn = errors.append
    window.player.positionChanged.connect(position)
    window.notice_presented.connect(notice)
    window.session_saved.connect(saved)
    QTimer.singleShot(args.timeout * 1000, timeout)
    window.start_session()
    if not window.session:
        raise RuntimeError("无法开始验收会话：" + "；".join(errors))
    app.exec()
    elapsed = time.monotonic() - started
    if not finished or timed_out or finished[0].get("error") or errors:
        cause = "；".join(errors) or ("超时" if timed_out else
                                      finished[0].get("error", "会话未保存") if finished else "会话未保存")
        raise RuntimeError(f"验收运行未完成：{cause}")
    record = finished[0]
    if args.mode == "simulate" and not clocks:
        raise RuntimeError("未取得模拟参会的媒体时钟")
    reference = units(TO_SIMPLIFIED.convert("\n".join(row["text"] for row in annotation["utterances"])))
    predicted = units("\n".join(row["text"] for row in record["rows"]))
    actual = observations(record, popups, args.mode)
    matches, false_positives = score(annotation["events"], actual, clocks, args.window, args.mode == "simulate")
    edits = edit_distance(reference, predicted)
    draft = units("\n".join(r.get("raw_text", r["text"]) for r in record["rows"]))
    draft_edits = edit_distance(reference, draft)
    duration = record["duration"]
    return {
        "stream_model": record.get("stream_model"),
        "contextual_asr": record.get("contextual_asr"),
        "contextual_fallback": record.get("contextual_fallback"),
        "knowledge": [{k: e.get(k) for k in ("kind", "start", "end", "trigger", "slide", "text")}
                      for e in record["events"] if e.get("kind")],
        "mode": args.mode, "media": args.media.name,
        "duration_s": round(duration, 3), "elapsed_s": round(elapsed, 3),
        "real_time_factor": round(elapsed / duration, 3) if duration else None,
        "transcript_error": {"edits": edits, "reference_units": len(reference),
                             "rate": round(edits / len(reference), 4) if reference else None},
        "first_pass_error": {"edits": draft_edits, "reference_units": len(reference),
                             "rate": round(draft_edits / len(reference), 4) if reference else None},
        "revised_rows": sum("raw_text" in r for r in record["rows"]),
        "revision_error": record.get("revision_error"),
        "events_matched": sum(match["actual"] is not None for match in matches),
        "missed": sum(match["actual"] is None for match in matches),
        "late_or_early": sum(match.get("on_time") is False for match in matches),
        "unknown_timing": sum(
            match["actual"] is not None and match["expected"]["behavior"] != "mark" and "delay_s" not in match
            for match in matches
        ) if args.mode == "simulate" else 0,
        "events": matches, "false_positives": false_positives, "transcript": record["rows"],
    }


def read_annotation(path):
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(data, dict) or not isinstance(data.get("utterances"), list) or not isinstance(data.get("events"), list):
        raise ValueError("标注需包含 utterances 和 events 两个列表")
    if any(not isinstance(row, dict) or not isinstance(row.get("text"), str) for row in data["utterances"]):
        raise ValueError("utterances 每项需包含 text")
    for event in data["events"]:
        if (not isinstance(event, dict) or not isinstance(event.get("label"), str)
                or event.get("behavior") not in {"alert", "update", "mark"}
                or type(event.get("cue")) not in (int, float) or not 0 <= event["cue"] < float("inf")):
            raise ValueError("events 每项需包含 label、behavior 和非负 cue 秒数")
    return data


def main():
    parser = argparse.ArgumentParser(description="验收精拾的原生转写、提醒与重点边界")
    parser.add_argument("media", type=Path)
    parser.add_argument("annotation", type=Path)
    parser.add_argument("--mode", choices=("quick", "simulate"), default="quick")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--deck", type=Path, help="关联本地 PPTX 并打开课堂知识点")
    parser.add_argument("--whisper", action="store_true", help="强制使用 Whisper 作为比较基线")
    parser.add_argument("--builtin", action="store_true", help="仅使用便携版自带的 SenseVoice，忽略本地 Whisper")
    parser.add_argument("--model", type=Path, help="指定本地 Whisper 模型目录")
    parser.add_argument("--window", type=float, default=2.5, help="事件时刻匹配窗口（秒）")
    parser.add_argument("--timeout", type=int, default=600, help="单次运行超时（秒）")
    parser.add_argument("--strict", action="store_true", help="发生漏报、误报或提醒超时则返回失败")
    parser.add_argument("--visible", action="store_true", help="在当前桌面显示验收窗口")
    args = parser.parse_args()
    if args.builtin and (args.model or args.whisper):
        parser.error("--builtin 与 --model、--whisper 不能同时使用")
    args.media = args.media.resolve()
    if not args.media.is_file() or not args.annotation.is_file():
        parser.error("媒体或标注文件不存在")
    if args.window <= 0 or args.timeout <= 0:
        parser.error("匹配窗口和超时都必须大于零")
    if not args.visible:
        os.environ["QT_QPA_PLATFORM"] = "offscreen"
    annotation = read_annotation(args.annotation)
    with tempfile.TemporaryDirectory(prefix="jingshi-evaluate-", ignore_cleanup_errors=True) as directory:
        os.environ["JINGSHI_HOME"] = directory
        report = execute(args, annotation)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{report['mode']}，{report['duration_s']:.2f} 秒媒体，耗时 {report['elapsed_s']:.2f} 秒")
    print(f"匹配 {report['events_matched']}，漏报 {report['missed']}，误报 {len(report['false_positives'])}，"
          f"时延未达标 {report['late_or_early']}，无法测时 {report['unknown_timing']}")
    print(args.out.resolve())
    if args.strict and (report["missed"] or report["false_positives"] or report["late_or_early"] or report["unknown_timing"]):
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
