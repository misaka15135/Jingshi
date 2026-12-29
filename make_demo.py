"""Generate a bilingual Windows SAPI lecture fixture and its reference timings."""

import argparse
import json
import os
import subprocess
import tempfile
from fractions import Fraction
from pathlib import Path

import av
import numpy as np

from media import RATE, audio_file


SCRIPT = [
    ("zh-CN", "上周很多人忘了签到。"),
    ("zh-CN", "同学们现在打开学习通签到。"),
    ("zh-CN", "请大家抓紧时间签到。"),
    ("zh-CN", "签到码是七三一九。"),
    ("zh-CN", "请张浩同学。"),
    ("zh-CN", "回答一下。"),
    ("en-US", "This example shows the decoding process."),
    ("en-US", "This will be on the final exam."),
    ("en-US", "Can you hear me at the back?"),
    ("en-US", "We now compute the likelihood."),
    ("en-US", "Next question."),
    ("en-US", "Please submit your lab report by ten on Friday."),
]


def speak(folder):
    document = [{"culture": culture, "text": text} for culture, text in SCRIPT]
    (folder / "script.json").write_text(json.dumps(document, ensure_ascii=True), encoding="ascii")
    command = """
    $ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName System.Speech
    $folder = $env:JINGSHI_DEMO_VOICES
    $lines = Get-Content -Raw -LiteralPath (Join-Path $folder 'script.json') | ConvertFrom-Json
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $reader = New-Object System.Speech.Synthesis.SpeechSynthesizer
        try {
            $choice = $reader.GetInstalledVoices() | Where-Object {
                $_.Enabled -and $_.VoiceInfo.Culture.Name -eq $lines[$i].culture
            } | Select-Object -First 1
            if (-not $choice) { throw "Missing Windows SAPI voice: $($lines[$i].culture)" }
            $reader.SelectVoice($choice.VoiceInfo.Name)
            $reader.SetOutputToWaveFile((Join-Path $folder "line$i.wav"))
            $reader.Speak($lines[$i].text)
        } finally { $reader.Dispose() }
    }
    """
    subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", command],
                   env=os.environ | {"JINGSHI_DEMO_VOICES": str(folder)}, check=True)


def assemble(folder):
    clips = []
    utterances = []
    position = 0.0
    for index, (_, text) in enumerate(SCRIPT):
        track = np.frombuffer(b"".join(audio_file(folder / f"line{index}.wav")), dtype=np.int16)
        voiced = np.flatnonzero(np.abs(track.astype(np.int32)) >= 295)
        if not len(voiced):
            raise ValueError(f"第 {index + 1} 句未生成可用语音")
        stop = min(len(track), voiced[-1] + RATE // 25)
        track = track[:stop]
        utterances.append({"start": round(position + voiced[0] / RATE, 3),
                           "end": round(position + (voiced[-1] + 1) / RATE, 3), "text": text})
        pause = 0.45 if index == 4 else 0.58
        clips.extend((track, np.zeros(int(pause * RATE), dtype=np.int16)))
        position += len(track) / RATE + pause
    clips.append(np.zeros(2 * RATE, dtype=np.int16))
    return np.concatenate(clips), utterances


def make_video(path, samples):
    with av.open(str(path), "w") as target:
        audio = target.add_stream("aac", rate=RATE)
        audio.layout = "mono"
        video = target.add_stream("mpeg4", rate=5)
        video.width, video.height, video.pix_fmt = 320, 180, "yuv420p"
        image = np.full((180, 320, 3), (42, 39, 73), dtype=np.uint8)
        for offset in range(0, samples.size, 1024):
            data = samples[offset:offset + 1024]
            frame = av.AudioFrame.from_ndarray(data.reshape(1, -1), format="s16", layout="mono")
            frame.sample_rate, frame.time_base, frame.pts = RATE, Fraction(1, RATE), offset
            for packet in audio.encode(frame):
                target.mux(packet)
        for packet in audio.encode():
            target.mux(packet)
        for index in range((samples.size * 5 + RATE - 1) // RATE):
            image[164:169, :, :] = (75, 69, 115)
            image[164:169, :min(320, index * 64 * RATE // samples.size), :] = (156, 144, 226)
            for packet in video.encode(av.VideoFrame.from_ndarray(image, format="rgb24")):
                target.mux(packet)
        for packet in video.encode():
            target.mux(packet)


def annotation(utterances):
    def event(index, label, behavior, bounds=None):
        row = {"cue": utterances[index]["end"], "label": label, "behavior": behavior}
        if bounds:
            row.update(start=utterances[bounds[0]]["start"], end=utterances[bounds[1]]["end"])
        return row

    return {
        "title": "精拾双语课堂测试", "context": "学习通、签到、语音识别、解码",
        "names": "张昊, Hao", "custom": "提醒我作业什么时候交", "utterances": utterances,
        "events": [
            event(0, "签到", "mark"), event(1, "签到", "alert"), event(3, "签到", "update"),
            event(5, "点名回答", "alert", (4, 5)), event(7, "考试重点", "alert", (6, 9)),
            event(11, "提交期限", "alert"),
        ],
    }


def main():
    parser = argparse.ArgumentParser(description="生成双语课堂测试视频和事件标注")
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)
    video = args.directory / "双语课堂.mp4"
    labels = args.directory / "双语课堂.json"
    if video.exists() or labels.exists():
        parser.error("目标目录已包含样例，请使用另一个目录")
    with tempfile.TemporaryDirectory(prefix="jingshi-demo-") as directory:
        work = Path(directory)
        speak(work)
        samples, utterances = assemble(work)
        make_video(video, samples)
    labels.write_text(json.dumps(annotation(utterances), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(video.resolve())
    print(labels.resolve())


if __name__ == "__main__":
    main()
