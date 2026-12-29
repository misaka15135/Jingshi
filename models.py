import json
import os
import secrets
import socket
import subprocess
import time
from pathlib import Path

import numpy as np
import requests
from opencc import OpenCC
from faster_whisper import WhisperModel

from media import RATE, wav_bytes
from storage import ROOT, read_json, write_json


# Source installs may reuse the older local project. Bundles can be
# extracted at any depth (including the root of a removable disk).
BASE = Path(__file__).resolve()
LEGACY = (BASE.parents[3] if len(BASE.parents) > 3 else BASE.parent) / "usefulTools" / "寝室录音客户端"
LEGACY_ASR = LEGACY / "models" / "whisper-small"
LEGACY_LLM = LEGACY / "models" / "qwen2.5-1.5b-instruct-q4_k_m.gguf"
LEGACY_SERVER = LEGACY / "runtime" / "llama" / "llama-server.exe"
SETTINGS_FILE = ROOT / "设置.json"
TO_SIMPLIFIED = OpenCC("t2s")
DEFAULTS = {
    "classroom_asr": True,
    "asr_mode": "local", "asr_path": str(LEGACY_ASR) if LEGACY_ASR.is_dir() else "",
    "asr_url": "https://api.openai.com/v1", "asr_model": "whisper-1", "asr_key": "OPENAI_API_KEY",
    "text_mode": "local" if LEGACY_LLM.is_file() and LEGACY_SERVER.is_file() else "rules",
    "text_url": "https://api.openai.com/v1", "text_model": "", "text_key": "OPENAI_API_KEY",
    "llm_path": str(LEGACY_LLM) if LEGACY_LLM.is_file() else "",
    "llm_server": str(LEGACY_SERVER) if LEGACY_SERVER.is_file() else "",
    "local_enhance": False,
    "cleanup_days": 0,
}


def load_settings():
    raw = read_json(SETTINGS_FILE, {})
    if not isinstance(raw, dict):
        return dict(DEFAULTS)
    values = DEFAULTS | {key: value for key, value in raw.items()
                         if key not in DEFAULTS or type(value) is type(DEFAULTS[key])}
    for key, options in (("text_mode", {"local", "cloud", "rules"}), ("asr_mode", {"local", "cloud"})):
        if values[key] not in options:
            values[key] = DEFAULTS[key]
    if not 0 <= values["cleanup_days"] <= 3650:
        values["cleanup_days"] = 0
    return values


def save_settings(settings):
    ROOT.mkdir(parents=True, exist_ok=True)
    write_json(SETTINGS_FILE, settings)


def headers(variable):
    key = os.getenv(variable)
    return {"Authorization": f"Bearer {key}"} if key else {}


def request_json(url, **kwargs):
    try:
        response = requests.post(url, **kwargs)
        response.raise_for_status()
        return response.json()
    except requests.RequestException as error:
        status = error.response.status_code if error.response is not None else "连接失败或超时"
        raise RuntimeError(f"模型服务请求失败（{status}）") from error


class ShortWindowWhisper(WhisperModel):
    def encode(self, features):
        # Two consecutive speech chunks fit within six seconds. Avoid encoding
        # an otherwise empty 30-second window.
        return super().encode(features[..., :600])


class Transcriber:
    def __init__(self, threads=8):
        self.threads = threads
        self.path = None
        self.model = None
        self.offline = None
        self.offline_language = None

    def prepare(self, config, *, long_form=False):
        path = config["asr_path"]
        if not path or not (Path(path) / "model.bin").is_file():
            raise RuntimeError("找不到本地语音模型。请在设置中选择包含 model.bin 的 Whisper 模型文件夹。")
        model_class = WhisperModel if long_form else ShortWindowWhisper
        if self.path != path or type(self.model) is not model_class:
            self.model = model_class(path, device="cpu", compute_type="int8",
                                     cpu_threads=min(self.threads, os.cpu_count() or 4), local_files_only=True)
            self.path = path

    def long_form(self, config, pcm, prompt, language):
        self.prepare(config, long_form=True)
        samples = np.frombuffer(pcm, dtype=np.int16).astype(np.float32) / 32768
        segments, _ = self.model.transcribe(
            samples, language=language, beam_size=3, temperature=0, word_timestamps=True,
            initial_prompt=prompt or None, condition_on_previous_text=False,
        )
        for segment in segments:
            if segment.compression_ratio <= 2.4 and segment.no_speech_prob < 0.8:
                yield segment.start, segment.end, segment.text, segment.words

    def local(self, config, pcm, prompt, language):
        if not config.get("asr_path") or not (Path(config["asr_path"]) / "model.bin").is_file():
            # Cloud outages may arrive in the middle of the short-window path.
            from classroom import ClassroomASR
            if self.offline is None or self.offline_language != language:
                self.offline = ClassroomASR(language, labels=("签到", "扫码"))
                self.offline_language = language
            self.offline.last = None
            self.offline.boundary = 0.
            self.offline.pending = []
            if self.offline.acoustic:
                self.offline.acoustic.support.clear()
            return self.offline.decode(0., len(pcm)/(2*RATE), (0., pcm), lambda *_: True)
        self.prepare(config)
        samples = np.frombuffer(pcm, dtype=np.int16).astype(np.float32) / 32768
        segments, _ = self.model.transcribe(
            samples, language=language or "zh", multilingual=language is None, beam_size=1, temperature=0,
            initial_prompt=prompt or None, condition_on_previous_text=False,
            max_new_tokens=64, compression_ratio_threshold=2.1,
        )
        return [(segment.start, segment.end, segment.text) for segment in segments
                if segment.compression_ratio <= 2.1 and segment.no_speech_prob < 0.8]

    def transcribe(self, config, pcm, prompt, language, status):
        duration = len(pcm) / (2 * RATE)
        if config["asr_mode"] == "cloud":
            try:
                data = {"model": config["asr_model"], "response_format": "verbose_json"}
                if prompt:
                    data["prompt"] = prompt
                if language:
                    data["language"] = language
                result = request_json(
                    config["asr_url"].rstrip("/") + "/audio/transcriptions",
                    headers=headers(config["asr_key"]), data=data,
                    files={"file": ("audio.wav", wav_bytes(pcm), "audio/wav")}, timeout=(3, 10),
                )
                parts = [(part["start"], part["end"], part["text"]) for part in result.get("segments", [])]
                return parts or [(0, duration, result.get("text", ""))]
            except (RuntimeError, ValueError, KeyError, TypeError) as error:
                status(f"{error}，本场已切换到本地转写")
                config["asr_mode"] = "local"
        return self.local(config, pcm, prompt, language)


class TextModel:
    def __init__(self, config):
        self.config = config
        self.process = None
        self.url = None
        self.key = secrets.token_hex(18)

    def start_local(self):
        model = Path(self.config["llm_path"])
        executable = Path(self.config["llm_server"])
        if not model.is_file() or not executable.is_file():
            raise RuntimeError("请在设置中选择本地 GGUF 模型和 llama-server.exe")
        if self.process is not None and self.process.poll() is None:
            return
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            port = listener.getsockname()[1]
        self.url = f"http://127.0.0.1:{port}/v1"
        self.process = subprocess.Popen(
            [str(executable), "-m", str(model), "--host", "127.0.0.1", "--port", str(port),
             "--api-key", self.key, "-c", "8192", "-t", str(min(os.cpu_count() or 4, 4))],
            cwd=executable.parent, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        for _ in range(120):
            if self.process.poll() is not None:
                break
            try:
                if requests.get(self.url.removesuffix("/v1") + "/health", timeout=1).ok:
                    return
            except requests.RequestException:
                pass
            time.sleep(0.25)
        self.close()
        raise RuntimeError("本地文本模型未能启动")

    def close(self):
        if self.process is not None:
            if self.process.poll() is None:
                self.process.terminate()
                try:
                    self.process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait()
            self.process = None

    def call(self, instruction, content, structured=False, fallback=True):
        mode = self.config["text_mode"]
        if mode == "rules":
            raise RuntimeError("请在设置中选择可用的文本模型")
        data = {
            "model": self.config["text_model"] or "local",
            "messages": [{"role": "system", "content": instruction},
                         {"role": "user", "content": content}],
            "temperature": 0.1, "max_tokens": 950,
        }
        if structured:
            data["response_format"] = {"type": "json_object"}
        if mode == "cloud":
            try:
                result = request_json(
                    self.config["text_url"].rstrip("/") + "/chat/completions",
                    headers=headers(self.config["text_key"]), json=data, timeout=(3, 20),
                )
                return extract(result, structured)
            except (RuntimeError, ValueError, KeyError, IndexError, TypeError):
                if not fallback or not self.config["llm_path"] or not self.config["llm_server"]:
                    raise
        self.start_local()
        data["model"] = "local"
        return extract(request_json(self.url + "/chat/completions",
                                    headers={"Authorization": f"Bearer {self.key}"},
                                    json=data, timeout=(3, 90)), structured)


def extract(result, structured):
    output = result["choices"][0]["message"]["content"].strip()
    if not output:
        raise ValueError("模型返回了空文本")
    return json.loads(output) if structured else output
