"""Causal, overlapped SenseVoice decoding for classroom audio."""
import os
import re
from pathlib import Path
import numpy as np
from media import RATE

MODEL_DIR = Path(os.getenv("LOCALAPPDATA", Path.home())) / "Jingshi" / "models" / "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"


ROOT = Path(__file__).resolve().parent
for packaged in (ROOT / "asr", ROOT / "clients" / "assets" / "asr"):
    if all((packaged / filename).is_file() for filename in ("model.int8.onnx", "tokens.txt")):
        MODEL_DIR = packaged
        break


class RollingChunks:
    # All offsets are samples. The right margin belongs to the next commit.
    hop = round(1.2 * RATE)
    margin = round(0.42 * RATE)
    window = round(6.6 * RATE)

    def __init__(self, quick=False):
        if quick:
            self.hop = round(8.6 * RATE)
            self.margin = round(.75 * RATE)
            self.window = 12 * RATE
        self.audio = bytearray()
        self.buffer = bytearray()
        self.quiet = 0
        self.position = self.committed = 0
        self.available_at = 0.

    def emit(self, end, commit):
        base = max(self.position, end - self.window)
        start = self.committed
        block = bytes(self.audio[2*(base-self.position):2*(end-self.position)])
        self.available_at = end / RATE
        self.committed = commit
        del self.audio[:2*(base-self.position)]
        self.position = base
        return start / RATE, commit / RATE, (base / RATE, block)

    def feed(self, data):
        # Reset the acoustic context on a real pause, including language switches.
        # Process fixed frames so file reads and WASAPI packets give identical cuts.
        self.buffer.extend(data)
        size = RATE // 20 * 2
        while len(self.buffer) >= size:
            frame = self.buffer[:size]
            del self.buffer[:size]
            rms = np.sqrt(np.mean(np.frombuffer(frame, dtype=np.int16).astype(np.float32)**2))
            self.quiet = self.quiet + 1 if rms < 45 else 0
            self.audio.extend(frame)
            if self.quiet == 7:
                end = self.position + len(self.audio)//2
                if end > self.committed:
                    yield self.emit(end, end)
                self.position = self.committed = end
                self.audio.clear()
            else:
                yield from self.advance()

    def advance(self):
        while self.position + len(self.audio)//2 >= self.committed + self.hop + self.margin:
            target = self.committed + self.hop
            yield self.emit(target+self.margin, target)

    def finish(self):
        self.audio.extend(self.buffer)
        self.buffer.clear()
        end = self.position + len(self.audio)//2
        if end > self.committed:
            yield self.emit(end, end)


class ClassroomASR:
    def __init__(self, language, terms=(), labels=(), *, quick=False):
        self.quick = quick
        for file in ("model.int8.onnx", "tokens.txt"):
            if not (MODEL_DIR / file).is_file():
                raise FileNotFoundError(MODEL_DIR / file)
        self.acoustic = None
        self.fallback = None
        if terms or {"签到", "扫码"}.intersection(labels):
            try:
                from acoustic import Acoustic
                model = Acoustic(language)
                model.prepare(terms, labels)
                self.acoustic = model
            except Exception as exc:
                self.fallback = str(exc)
        if not self.acoustic:
            import sherpa_onnx
            self.model = sherpa_onnx.OfflineRecognizer.from_sense_voice(
                model=str(MODEL_DIR / "model.int8.onnx"), tokens=str(MODEL_DIR / "tokens.txt"),
                language=language or "", use_itn=True, num_threads=min(4, os.cpu_count() or 2))
        self.last = None
        self.preview = ""
        self.pending = []
        self.boundary = 0.

    def _recognize(self, samples, base):
        if getattr(self, "acoustic", None):
            return self.acoustic.decode(samples, base)
        stream = self.model.create_stream()
        stream.accept_waveform(RATE, samples / 32768.)
        self.model.decode_stream(stream)
        result = stream.result
        return [(base+round(t, 3), w) for t, w in zip(result.timestamps, result.tokens)]

    def _isolated_phrase(self, words, samples, base, start, end, ready):
        """An import can afford another look at a short phrase buried in room noise."""
        duration = len(samples) / RATE
        if duration < 5.8:
            return words
        spoken = [(t, w) for t, w in words if re.search(r"\w", w)]
        if not 4 <= len(spoken) <= 34:
            return words
        first, last = spoken[0][0], spoken[-1][0]
        if last < start or first >= end or not .5 <= last - first <= duration / 2:
            return words
        left, right = max(first - 1., base), min(last + .8, base + duration)
        original = "".join(w for _, w in spoken)
        if duration-(right-left) < 2.4 or len(original)>180 or ready(original, first):
            return words
        probe = samples[round((left-base)*RATE):round((right-base)*RATE)]
        alt = self._recognize(probe, left)
        voiced = [(t, w) for t, w in alt if re.search(r"\w", w)]
        if not voiced or abs(voiced[0][0]-first)>.52 or abs(voiced[-1][0]-last)>.62:
            return words
        candidate = "".join(w for _, w in voiced)
        if not .5*len(original) <= len(candidate) <= 1.5*len(original):
            return words
        # Reject unrelated hallucinations even if the second view has keywords.
        left_text, right_text = original.casefold(), candidate.casefold()
        lcs = [0] * (len(right_text)+1)
        for a in left_text:
            diagonal = 0
            for j, b in enumerate(right_text, 1):
                before = lcs[j]
                lcs[j] = diagonal+1 if a == b else max(before, lcs[j-1])
                diagonal = before
        return alt if lcs[-1]*2 >= max(len(left_text),len(right_text)) else words

    def decode(self, start, end, window, ready):
        """Refresh the unfinished clause. Publish on a gap, a decision or a length limit."""
        base, block = window
        samples = np.frombuffer(block, dtype=np.int16).astype(np.float32)
        heard = base + len(samples) / RATE
        final = heard - end < .001
        tail = samples[max(0, round((start-base-.15)*RATE)):]
        aligned = []
        if self.pending or (tail.size and np.max(np.abs(tail)) >= 80):
            aligned = self._recognize(samples, base)
            if getattr(self, "quick", False):
                aligned = self._isolated_phrase(aligned, samples, base, start, end, ready)
        left = max(base, self.boundary)
        if self.last:
            t, token = self.last
            matches = [s for s, w in aligned if w == token and abs(s-t) < .10]
            if matches:
                left = max(left, min(matches, key=lambda s: abs(s-t)) + .001)
        words = [(s, w) for s, w in aligned if left <= s < end]
        if not any(re.search(r"\w", w) for s,w in words):
            words = self.pending
        future = [(s,w) for s,w in aligned if s >= end and re.search(r"\w", w)]
        self.pending = []
        # Only the last decode needs a token alignment. Do not persist logits.
        self.alignments = []
        rows = []
        group = []

        def publish():
            text = "".join(w for _,w in group).strip(" ，,。.!?！？")
            if text:
                rows.append((max(base, group[0][0]-.08), min(end, group[-1][0]+.24), text))
                self.alignments.append(tuple(group))
            self.last = group[-1]
            self.boundary = self.last[0]+.055
            group.clear()

        for s, word in words:
            if group and s-group[-1][0] >= .65:
                publish()
            if group or re.search(r"\w", word):
                group.append((s, word))
        if group:
            text = "".join(w for _,w in group).strip()
            continuing = (future and future[0][0]-group[-1][0] <= .46 and (
                (re.search(r"\d$", text) and re.match(r"^\s*\d", future[0][1])) or
                (re.search(r"[A-Za-z0-9]$", text) and re.match(r"^[A-Za-z0-9]", future[0][1]))))
            quiet = heard-group[-1][0] >= .68 and not future
            complete = final or quiet or end-group[0][0] >= 3.4
            if final or end-group[0][0] >= 4.8 or (not continuing and (complete or ready(text, group[0][0]))):
                publish()
            else:
                self.pending = group
        if not self.pending:
            self.boundary = max(self.boundary, end-.06)
        self.preview = "".join(w for _,w in self.pending).strip()
        return rows
