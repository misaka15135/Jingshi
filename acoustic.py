"""Local SenseVoice CTC decoding with bounded, vocabulary-dependent alternatives.

Use the int8 model bundled by install_classroom.py. No lookahead beyond the
existing rolling window. Costs are logit gaps, not calibrated probabilities.
"""
import re
import numpy as np
from classroom import MODEL_DIR
from media import RATE


class Acoustic:
    def __init__(self, language):
        import onnxruntime as ort
        import kaldi_native_fbank as knf

        cfg = ort.SessionOptions()
        cfg.intra_op_num_threads = 3
        self.net = ort.InferenceSession(
            str(MODEL_DIR / "model.int8.onnx"), cfg, providers=["CPUExecutionProvider"]
        )
        m = self.net.get_modelmeta().custom_metadata_map
        if (m.get("lfr_window_size"), m.get("lfr_window_shift")) != ("7", "6"):
            raise ValueError("不支持此课堂模型的特征窗口")
        self.mean = np.fromstring(m["neg_mean"], sep=",", dtype=np.float32)
        self.scale = np.fromstring(m["inv_stddev"], sep=",", dtype=np.float32)
        self.lang = np.array([int(m["lang_" + (language or "auto")])], np.int32)
        self.itn = np.array([int(m["with_itn"])], np.int32)
        self.tokens = [
            line.rsplit(" ", 1)[0].replace("▁", " ")
            for line in (MODEL_DIR / "tokens.txt").read_text("utf8").splitlines()
        ]
        if len(self.tokens) != int(m["vocab_size"]) or self.mean.size != 560 or self.scale.size != 560:
            raise ValueError("课堂模型词表或特征维度不匹配")
        self.opts = knf.FbankOptions()
        self.opts.frame_opts.dither = 0
        self.opts.frame_opts.window_type = "hamming"
        self.opts.mel_opts.num_bins = 80
        self.opts.mel_opts.debug_mel = False
        self.bank = knf.OnlineFbank

    def logits(self, samples):
        f = self.bank(self.opts)
        f.accept_waveform(RATE, samples.tolist())
        if not f.num_frames_ready:
            return np.empty((0, len(self.tokens)), np.float32)
        frames = np.array([f.get_frame(i) for i in range(f.num_frames_ready)])
        indices = np.arange(0, len(frames), 6)[:, None] + np.arange(-3, 4)
        stacked = frames[np.clip(indices, 0, len(frames) - 1)].reshape(-1, 560)
        x = ((stacked + self.mean) * self.scale)[None]
        # Skip four language, emotion, event and normalization positions.
        return self.net.run(
            None,
            dict(x=x, x_length=np.array([x.shape[1]], np.int32), language=self.lang, text_norm=self.itn),
        )[0][0, 4:]

    def prepare(self, terms, labels):
        ids = {token: i for i, token in enumerate(self.tokens)}
        phrases = set(t for t in terms if re.fullmatch("[一-鿿]{2,10}", t))
        if "签到" in labels:
            phrases.update(("点名签到", "现在签到", "开始签到", "进行签到", "打开签到", "签到码"))
        if "扫码" in labels:
            phrases.update(("扫二维码", "扫码签到"))
        self.phrases = [
            (word, [ids[c] for c in word])
            for word in sorted(phrases, key=lambda w: (-len(w), w))
            if all(c in ids for c in word)
        ]
        self.support = {}
        self.english = {}
        for term in terms:
            if not re.fullmatch("[A-Za-z]{3,16}", term):
                continue
            # Enumerate wordpiece paths, preferring fewer pieces.
            paths = []

            def visit(pos, path):
                if pos == len(term):
                    paths.append(path)
                    return
                if len(path) >= 5 or len(paths) >= 12:
                    return
                for j in range(len(term), pos, -1):
                    word = term[pos:j] if term.isupper() else term[pos:j].lower()
                    if word in ids:
                        visit(j, path + [ids[word]])

            visit(0, [])
            if term.isupper() and term[-1] == term[-2] and len(term) == 3 and all(c in ids for c in term):
                paths.append([ids[c] for c in term[:-1]])
            if paths:
                self.english[term] = paths

    def decode(self, samples, base):
        logits = self.logits(samples)
        best = logits.argmax(1)
        peaks = np.flatnonzero((best != 0) & (best != np.roll(best, 1)))
        if len(best) and best[0] and best[0] == best[-1]:
            peaks = np.insert(peaks, 0, 0)
        tokens = [self.tokens[best[j]] for j in peaks]
        costs = logits[np.arange(len(best)), best, None] - logits
        previous = self.support
        self.support = {}
        for i, frame in enumerate(peaks):
            if not re.fullmatch("[一-鿿]", tokens[i]):
                continue
            for term, path in self.phrases:
                stop = i + len(path)
                if stop > len(peaks) or costs[frame, path[0]] > 3:
                    continue
                raw = "".join(tokens[i:stop])
                if not re.fullmatch("[一-鿿]+", raw) or len(raw) != len(term):
                    continue
                if term == raw:
                    break
                loss = costs[peaks[i:stop], path]
                timestamp = base + frame * 0.06
                supported = any(abs(timestamp - t) < 0.10 for t in previous.get(term, ()))
                limit = 5.0 if len(term) >= 4 and supported else 4.2
                if (
                    min(loss) == 0
                    and max(loss) <= limit
                    and loss.sum() <= (2.5 if len(term) == 2 else 2.2 * len(term))
                ):
                    self.support.setdefault(term, []).append(timestamp)
                    tokens[i:stop] = term
                    break
        # A run of Latin fragments may be missing internal CTC peaks.
        i = 0
        while i < len(peaks):
            if not re.fullmatch(r" ?[A-Za-z]+", tokens[i]):
                i += 1
                continue
            j = i + 1
            while (
                j < len(peaks) and re.fullmatch("[A-Za-z]+", tokens[j]) and peaks[j] - peaks[j - 1] <= 6
            ):
                j += 1
            raw = "".join(tokens[i:j]).strip()
            start = peaks[i]
            stop = min(peaks[j] if j < len(peaks) else len(best), peaks[j - 1] + 6)
            chosen = None
            score = 3.55
            for term, paths in self.english.items():
                if raw.lower() == term.lower():
                    chosen = term
                    break
                if raw.islower() and term.isupper() or len(raw) > len(term) + 2:
                    continue
                for path in paths:
                    if len(path) < max(2, j - i) or costs[start, path[0]] > 2.8:
                        continue
                    # Each subword must be supported at a distinct ordered frame.
                    pos = start
                    total = costs[start, path[0]]
                    for idx in path[1:]:
                        if pos + 1 >= stop:
                            total = 100
                            break
                        pos += 1 + int(costs[pos + 1 : stop, idx].argmin())
                        total += costs[pos, idx]
                    if total / len(path) < score and total < 10 and pos >= peaks[j - 1]:
                        chosen, score = term, total / len(path)
            if chosen:
                tokens[i] = (" " if tokens[i].startswith(" ") else "") + chosen
                for k in range(i + 1, j):
                    tokens[k] = ""
            i = j
        return [
            (base + round(int(frame) * 0.06, 3), token) for frame, token in zip(peaks, tokens) if token
        ]
