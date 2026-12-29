"""Second pass for local streaming. Only the session thread mutates the timeline."""
import re
import wave
from concurrent.futures import ThreadPoolExecutor, wait
from functools import lru_cache
from pypinyin import lazy_pinyin

from events import normalize_code
from media import RATE
from models import TO_SIMPLIFIED, Transcriber
from storage import RECORDING, SEGMENT_FILES, atomic_text, segment_path, transcript


@lru_cache(maxsize=32)
def glossary(context):
    # Only use technical expressions explicitly provided by the user.
    terms = re.findall(r"[一-鿿]{2,10}", context)
    sounds = {}
    for term in terms:
        if len(term) >= 3:
            key = tuple(lazy_pinyin(term))
            if sounds.setdefault(key, term) != term:
                sounds[key] = None
    # A weak nasal ending can disappear in classroom audio. Require every
    # other character to match and suppress ambiguous vocabulary entries.
    aliases = {}
    for key, term in sounds.items():
        if term and len(term) >= 4:
            for i, syllable in enumerate(key):
                weak = re.sub(r"ng?$", "", syllable)
                if weak != syllable:
                    alias = key[:i] + (weak,) + key[i+1:]
                    if alias not in sounds and aliases.setdefault(alias, term) != term:
                        aliases[alias] = None
    return terms, sounds, aliases


def normalize_terms(text, context):
    _, sounds, aliases = glossary(context)
    if not sounds:
        return text

    def restore(match):
        chars = list(match.group())
        syllables = lazy_pinyin(match.group())
        for key, term in aliases.items():
            if not term:
                continue
            for i in range(len(chars) - len(key) + 1):
                part = chars[i:i+len(key)]
                if tuple(syllables[i:i+len(key)]) == key and sum(a != b for a,b in zip(part, term)) == 1:
                    chars[i:i+len(key)] = term
        for key, term in sounds.items():
            if not term:
                continue
            for i in range(len(chars) - len(key) + 1):
                if tuple(syllables[i:i+len(key)]) == key:
                    chars[i:i+len(key)] = term
        return "".join(chars)

    return re.sub(r"[一-鿿]{3,}", restore, text)


def align(rows, words, context=""):
    """Assign whole words by time without breaking a number across timeline cards."""
    groups = []
    for start, end, word in words:
        if not word.strip():
            continue
        if groups and re.search(r"\d[,.，．]?$", groups[-1][2]) and re.match(r"^[,.，．]?\d", word):
            groups[-1] = (groups[-1][0], end, groups[-1][2] + word)
        else:
            groups.append((start, end, word))
    if len(groups) < len(rows):
        return []
    terms, _, _ = glossary(context)
    result = []
    pos = 0
    for i, row in enumerate(rows):
        boundary = (row["end"] + rows[i+1]["start"]) / 2 if i+1 < len(rows) else float("inf")
        first = pos
        while pos < len(groups) - (len(rows)-i-1):
            start, end, _ = groups[pos]
            if pos > first and (start + end) / 2 > boundary:
                break
            pos += 1
        if i + 1 < len(rows):
            # Prefer a nearby boundary supported by the original short decode.
            def score(k):
                left = "".join(g[2] for g in groups[max(first,k-10):k]).strip()
                right = "".join(g[2] for g in groups[k:k+10]).strip()
                broken = any(left.endswith(t[:j]) and right.startswith(t[j:])
                             for t in terms for j in range(1, len(t)))
                hits = sum(row["text"].endswith(left[-j:]) for j in (1,2,3) if len(left)>=j)
                hits += sum(rows[i+1]["text"].startswith(right[:j]) for j in (1,2,3) if len(right)>=j)
                return 8 * broken + abs(k-pos) - 1.4 * hits
            candidates = [k for k in range(max(first+1,pos-3), min(len(groups)-len(rows)+i+2,pos+4))
                          if k == pos or abs(groups[k][0] - boundary) < 0.85]
            pos = min(candidates, key=score)
        line = TO_SIMPLIFIED.convert("".join(g[2] for g in groups[first:pos]).strip())
        result.append(normalize_code(normalize_terms(line, context)))
    return result


class RevisionQueue:
    def __init__(self, session):
        self.session = session
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="jingshi-revise")
        self.model = Transcriber(threads=4)
        self.future = self.block = None

    def feed(self, start, end, begin):
        self.poll()
        if self.block and (start - self.block[1] > 2 or end - self.block[0] > 29):
            self.submit()
        if begin == len(self.session.rows):
            return
        origin, _, first, _ = self.block or (start, end, begin, begin)
        self.block = (origin, end, first, len(self.session.rows))
        if end - origin >= 24:
            self.submit()

    def submit(self):
        start, end, first, stop = self.block
        self.block = None
        if stop-first < 2 or end-start < 4 or self.future:
            return
        rows = [dict(r) for r in self.session.rows[first:stop]]
        self.future = self.pool.submit(self.decode, start, end, rows)

    def decode(self, start, end, rows):
        s = self.session
        prompt, language = s.asr_prompt()
        if not language:
            langs = {"zh" if re.search("[一-鿿]", r["text"]) else "en" for r in rows}
            if len(langs) != 1:
                return []
            language = langs.pop()
        with s.audio_lock, wave.open(str(s.folder / RECORDING), "rb") as audio:
            audio.setpos(round(start * RATE))
            pcm = audio.readframes(round((end-start) * RATE))
        words = [(start+w.start, start+w.end, w.word)
                 for _, _, _, part in self.model.long_form(s.config, pcm, prompt, language)
                 for w in part or ()]
        texts = align(rows, words, prompt + "，" + s.focus["custom"])
        if not texts or not 0.55 <= sum(map(len, texts)) / sum(len(r["text"]) for r in rows) <= 1.8:
            return []
        return [(row["id"], text) for row, text in zip(rows, texts)]

    def poll(self):
        if not self.future or not self.future.done():
            return
        future, self.future = self.future, None
        s = self.session
        try:
            changed = set()
            for idx, text in future.result():
                row = s.rows[idx-1]
                row["raw_text"], row["text"] = row["text"], text
                changed.add(idx)
                s.row_revised.emit(dict(row))
            for event in s.events:
                if event["closed"] and any(event["first"] <= i <= event["last"] for i in changed):
                    path = segment_path(s.folder, event) / SEGMENT_FILES["text"]
                    if path.is_file():
                        atomic_text(path, transcript(s.rows[event["first"]-1:event["last"]]))
        except Exception as exc:
            s.record["revision_error"] = str(exc)
            s.progress.emit("后台校正异常，保留已有转写")

    def finish(self):
        try:
            if self.future:
                wait([self.future])
                self.poll()
            if self.block:
                self.submit()
        finally:
            self.pool.shutdown(wait=True)
            self.poll()
