import io
import queue
import time
import wave

import av
import numpy as np


RATE = 16000


def resampler():
    return av.AudioResampler(format="s16", layout="mono", rate=RATE)


def frame_bytes(frames):
    return b"".join(frame.to_ndarray().tobytes() for frame in frames)


def audio_file(path):
    """Yield mono PCM aligned to the source media clock."""
    with av.open(str(path)) as source:
        if not source.streams.audio:
            raise ValueError("文件中没有可读取的音轨")
        audio = source.streams.audio[0]
        origin = (source.start_time or 0) / av.time_base
        convert = resampler()
        samples = 0
        for frame in source.decode(audio):
            for pcm in convert.resample(frame):
                data = pcm.to_ndarray().tobytes()
                position = round((pcm.time - origin) * RATE) if pcm.time is not None else samples
                # Preserve real timeline gaps while ignoring sample rounding jitter.
                if position > samples + 16:
                    gap = position - samples
                    while gap:
                        size = min(gap, RATE)
                        yield bytes(size * 2)
                        gap -= size
                    samples = position
                elif position < samples - 16:
                    data = data[min(len(data), (samples - position) * 2):]
                if data:
                    samples += len(data) // 2
                    yield data
        remaining = frame_bytes(convert.resample(None))
        if remaining:
            yield remaining


def microphone_devices():
    """Enumerate WASAPI inputs without opening a stream or requesting access."""
    import pyaudiowpatch as pa
    with pa.PyAudio() as host:
        api = host.get_host_api_info_by_type(pa.paWASAPI)["index"]
        return [device["name"] for device in host.get_device_info_generator()
                if device["hostApi"] == api and device["maxInputChannels"] > 0
                and not device.get("isLoopbackDevice", False)]


def desktop_audio(stopped, microphone=False, device_name=""):
    """Open exactly one device. Never substitute a microphone for system sound."""
    import pyaudiowpatch as pa

    blocks = queue.Queue(maxsize=120)
    lost = []
    with pa.PyAudio() as host:
        if microphone:
            api = host.get_host_api_info_by_type(pa.paWASAPI)
            if device_name:
                device = next((item for item in host.get_device_info_generator()
                               if item["name"] == device_name and item["hostApi"] == api["index"]
                               and item["maxInputChannels"] and not item.get("isLoopbackDevice")), None)
                if device is None:
                    raise RuntimeError("选定的麦克风不可用，请重新选择")
            else:
                if int(api["defaultInputDevice"]) < 0:
                    raise RuntimeError("未找到麦克风，请检查设备和录音权限")
                device = host.get_device_info_by_index(int(api["defaultInputDevice"]))
            if device.get("isLoopbackDevice"):
                raise RuntimeError("所选设备不是麦克风")
        else:
            device = host.get_default_wasapi_loopback()
        rate = int(device["defaultSampleRate"])
        channels = int(device["maxInputChannels"])
        layout = {1: "mono", 2: "stereo", 4: "quad", 6: "5.1", 8: "7.1"}.get(channels)
        if not layout:
            raise RuntimeError(f"暂不支持 {channels} 声道的播放设备")
        frames = rate // 10
        convert = resampler()

        def capture(data, count, timing, status):
            try:
                blocks.put_nowait(data)
            except queue.Full:
                lost.append(True)
                return None, pa.paAbort
            return None, pa.paContinue

        with host.open(format=pa.paInt16, channels=channels, rate=rate, input=True,
                       input_device_index=device["index"], frames_per_buffer=frames,
                       stream_callback=capture) as stream:
            # Some endpoints stop delivering buffers while idle. Keep elapsed silence.
            started = time.monotonic()
            received = 0
            while not stopped.is_set():
                try:
                    data = blocks.get(timeout=0.12)
                except queue.Empty:
                    if lost:
                        raise RuntimeError("音频写入跟不上采集，已停止以保留现有文件")
                    if not stream.is_active():
                        raise RuntimeError("音频设备已断开，请检查设备并重新开始会话")
                    elapsed = int((time.monotonic() - started) * rate)
                    if elapsed - received < frames * 3:
                        continue
                    data = bytes(frames * channels * 2)
                received += len(data) // (channels * 2)
                raw = np.frombuffer(data, dtype=np.int16).reshape(1, -1)
                frame = av.AudioFrame.from_ndarray(raw, format="s16", layout=layout)
                frame.sample_rate = rate
                pcm = frame_bytes(convert.resample(frame))
                if pcm:
                    yield pcm
            tail = frame_bytes(convert.resample(None))
            if tail:
                yield tail


class SpeechChunks:
    """Split on short pauses, with a maximum window for continuous speech."""

    step = RATE // 10 * 2
    limit = 30

    def __init__(self):
        self.buffer = bytearray()
        self.pending = []
        self.position = 0
        self.start = 0
        self.quiet = 0
        self.voiced = 0
        self.available_at = 0.0

    @staticmethod
    def pause_boundary(data):
        """Prefer the last quiet 120 ms interval over cutting a continuous word."""
        samples = np.frombuffer(data, dtype=np.int16).astype(np.float32)
        levels = np.sqrt(np.mean(samples.reshape(-1, RATE // 50) ** 2, axis=1))
        threshold = np.clip(np.percentile(levels, 70) * 0.16, 90, 400)
        quiet = np.convolve(levels, np.ones(6) / 6, mode="valid")
        candidates = np.flatnonzero(quiet < threshold)
        if candidates.size and candidates[-1] > len(levels) * 0.56:
            return (int(candidates[-1]) + 3) * (RATE // 50) * 2
        return len(data)

    def feed(self, data):
        self.buffer.extend(data)
        offset = 0
        while offset + self.step <= len(self.buffer):
            frame = bytes(self.buffer[offset:offset + self.step])
            offset += self.step
            samples = np.frombuffer(frame, dtype=np.int16).astype(np.float32)
            loud = np.sqrt(np.mean(samples * samples)) >= 90
            if loud and not self.pending:
                self.start = self.position
            if loud or self.pending:
                self.pending.append(frame)
                self.quiet = 0 if loud else self.quiet + 1
                self.voiced += int(loud)
            self.position += len(frame) // 2
            if self.quiet == 3 or len(self.pending) >= self.limit:
                if self.voiced >= 3:
                    block = b"".join(self.pending)
                    self.available_at = self.position / RATE
                    if self.quiet == 0 and len(self.pending) == self.limit:
                        cut = self.pause_boundary(block)
                        # Reconsume the unprocessed tail once, even across feed calls.
                        if cut < len(block):
                            tail = block[cut:]
                            self.buffer[:offset] = tail
                            offset = 0
                            self.position -= len(tail) // 2
                            block = block[:cut]
                    yield self.start / RATE, self.position / RATE, block
                self.pending.clear()
                self.quiet = 0
                self.voiced = 0
        del self.buffer[:offset]

    def finish(self):
        if self.voiced >= 3:
            end = self.position + len(self.buffer) // 2
            self.available_at = end / RATE
            yield self.start / RATE, end / RATE, b"".join(self.pending) + self.buffer


def write_pcm(target, data):
    with wave.open(str(target) if hasattr(target, "__fspath__") else target, "wb") as output:
        output.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        output.writeframes(data)


def wav_bytes(data):
    target = io.BytesIO()
    write_pcm(target, data)
    return target.getvalue()
