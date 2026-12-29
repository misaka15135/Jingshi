"""Measure the built-in demonstration after decoding. Never drive recognition."""
import json
import time
from pathlib import Path

from evaluate import observations, score
from events import LABELS
from terms import session_terms

REPORT = "演示报告.txt"


def lesson():
    root = Path(__file__).resolve().parent
    clip = root / "sample" / "双语课堂.mp4"
    if not clip.is_file():
        clip = root / "验收样例" / "双语课堂.mp4"
    metadata = json.loads(clip.with_suffix(".json").read_text("utf-8-sig"))
    note = metadata["context"]
    config = dict(title="双语课堂演示", language="", context=note,
                  names=metadata["names"], custom=metadata.get("custom", ""),
                  terms=session_terms("语音识别", note, None), labels=list(LABELS),
                  knowledge=False, microphone=False, deck=None)
    return clip, config, metadata["events"]


class Demonstration:
    def __init__(self, expected):
        self.expected = expected
        self.clocks = []
        self.popups = {}
        self.paused = None
        self.excluded = 0.

    def set_paused(self, paused):
        if paused and self.paused is None:
            self.paused = time.monotonic()
        elif not paused and self.paused is not None:
            self.excluded += time.monotonic() - self.paused
            self.paused = None

    def adjusted(self, now):
        return (now if self.paused is None else min(now, self.paused)) - self.excluded

    def position(self, ms):
        if ms >= 0 and (not self.clocks or self.clocks[-1][0] < ms/1000):
            self.clocks.append((ms/1000, self.adjusted(time.monotonic())))

    def notice(self, event, shown_at):
        self.popups[event["id"], len(event["notices"])] = self.adjusted(shown_at)

    def report(self, record):
        actual = observations(record, self.popups, "simulate")
        result, extra = score(self.expected, actual, self.clocks, window=2.5, realtime=True)
        complete = (bool(self.clocks) and self.clocks[-1][0] >= 32.0 and
                    not record.get("error") and "processed_until" not in record)
        valid_code = {e["id"] for e in record["events"] if e.get("code") == "7319"}
        rows = []
        past = False
        timely = detected = 0
        for match in result:
            expected, seen = match["expected"], match["actual"]
            if expected["behavior"] == "mark":
                past = seen is not None
                rows.append("回顾上周签到     " + ("仅标记" if past else "未按预期标记"))
                continue
            code = expected["behavior"] == "update"
            label = "签到码 7319" if code else expected["label"]
            if not seen:
                outcome = "未检测到"
            elif code and seen["event_id"] not in valid_code:
                outcome = "数字不一致"
            else:
                detected += 1
                if "delay_s" not in match:
                    outcome = "未取得播放时钟"
                else:
                    delay = match["delay_s"]
                    timely += int(match["on_time"])
                    state = "达标" if match["on_time"] else "过早" if delay < 0 else "较慢"
                    outcome = f"{delay:.2f} 秒 · {state}"
            rows.append(f"{label}     {outcome}")
        count = sum(x["expected"]["behavior"] != "mark" for x in result)
        extra_count = len([e for e in extra if e["behavior"] != "mark"])
        status = "提前结束，以下为部分结果" if not complete else (
            f"{timely} 项提醒均按时触发" if timely == count and past and extra_count == 0 else
            f"识别 {detected} / {count} 项，{timely} 项按时")
        return "\n".join(["精拾 2.0.1 · Windows · 双语演示", status, "", *rows,
                          f"多余提醒     {extra_count} 次", "",
                          "按演示标注到实际绘制弹窗的时间计，扣除暂停时间。",
                          "签到、扫码和点名以 2 秒为目标，其他提醒以 5 秒为目标。",
                          "实际录课会受音质、设备性能和系统负载影响。"])
