"""Offline lecture evidence. Slides provide retrieval hints, never a transcript."""
import math
import posixpath
import re
import zipfile
from collections import Counter
from xml.etree import ElementTree as ET

# Cross-language terms for matching speech to English slide text only.
TERMS = {
    "alignment": "对齐", "blank": "空白", "input": "输入", "output": "输出",
    "sequence": "序列", "length": "长度", "state": "状态", "hidden": "隐藏",
    "valid": "合法", "invalid": "非法", "loss": "损失", "objective": "目标函数",
    "training": "训练", "prediction": "预测", "cluster": "聚类", "unit": "单元",
    "quantization": "量化", "vector": "向量", "representation": "表示",
    "attention": "注意力", "probability": "概率", "network": "网络",
    "character": "字符", "label": "标签", "mask": "掩码", "feature": "特征",
}


def read_deck(path):
    # Use presentation order, which need not match slide filenames.
    with zipfile.ZipFile(path) as archive:
        budget = 32 * 1024 * 1024

        def xml(name):
            nonlocal budget
            size = archive.getinfo(name).file_size
            budget -= size
            if size > 4 * 1024 * 1024 or budget < 0:
                raise ValueError("课件文本过大，请分章节导入")
            return ET.fromstring(archive.read(name))

        links = {r.get("Id"): r.get("Target") for r in xml("ppt/_rels/presentation.xml.rels")
                 if r.get("Type", "").endswith("/slide") and not r.get("TargetMode") == "External"}
        pages = []
        for i, slide in enumerate(xml("ppt/presentation.xml").findall(".//{*}sldId"), 1):
            key = next((v for k, v in slide.items() if k.endswith("}id")), "")
            name = posixpath.normpath(posixpath.join("ppt", links.get(key, ""))).lstrip("/")
            if not re.fullmatch(r"ppt/slides/slide\d+\.xml", name):
                continue
            root = xml(name)
            lines = ["".join(t.text or "" for t in p.findall(".//{*}t")).strip()
                     for p in root.findall(".//{*}p")]
            lines = [line for line in lines if line]
            if lines:
                tables = []
                for table in root.findall(".//{*}tbl"):
                    rows = [["".join(w.text or "" for w in cell.findall(".//{*}t")).strip()[:64]
                             for cell in tr.findall("{*}tc")] for tr in table.findall("{*}tr")]
                    if rows and 3 <= len(rows[0]) <= 5:
                        tables.append(rows[:80])
                pages.append((i, lines[0][:80], " ".join(lines)[:6000], tables))
    if not pages:
        raise ValueError("未找到可读取的幻灯片文字")
    return pages


def features(text):
    tokens = set(re.findall(r"[A-Za-z][a-zA-Z0-9-]{2,}", text.lower()))
    tokens.difference_update("the and this that with these those for are from which there they have can will not was example what how into then about".split())
    for group in re.findall(r"\[((?:[a-z]\s*,\s*){2,}[a-z])\]", text.lower()):
        tokens.add(re.sub("[^a-z]", "", group))
    for token in list(tokens):
        if token.endswith("s") and len(token)>4:
            tokens.add(token[:-1])
        if token.rstrip("s") in TERMS:
            tokens.add(TERMS[token.rstrip("s")])
    for run in re.findall("[一-鿿]{2,}", text):
        tokens.update(run[i:i+2] for i in range(len(run)-1))
    return tokens


class Slides:
    def __init__(self, pages, filename=""):
        from terms import vocabulary
        self.terms = vocabulary(pages, filename)
        self.tables = {page: tables for page, _, _, tables in pages}
        self.pages = [(page, title, features(text), features(title)) for page, title, text, _ in pages]
        counts = Counter(t for _, _, words, _ in self.pages for t in words)
        self.weights = {t: 1 + math.log((len(pages)+1)/(n+1)) for t, n in counts.items()}

    def search(self, text, section=None):
        local = features(section) if section is not None else None
        query = features(text)
        best = None
        high = 0
        for page, title, words, heading in self.pages:
            common = query & words
            anchors = {w for w in common if w.isascii() or w in TERMS.values()}
            if local is not None and not (local & anchors - {"输入", "输出", "表示", "长度", "状态", "特征"}) and len(common & heading) < 2:
                # A related example can borrow a pair of terms from the explanation.
                if not (heading & anchors) or len({t for t in anchors if t.isascii()}) < 2:
                    continue
            if not anchors and len(common & heading) < 2:
                continue
            if len(common) < 2 and not any(len(w) >= 4 and w.isascii() for w in common & heading):
                continue
            score = sum(self.weights[t] * (2.5 if t in heading else 1 if t in anchors else .15) for t in common)
            if score > high:
                best = {"page": page, "title": title, "matches": sorted(common)[:8]}
                high = score
        if best:
            rank = 0
            for table in self.tables[best["page"]]:
                for row in table[1:]:
                    if len(row) != len(table[0]) or not all(row) or len(set(row[1:])) == 1:
                        continue
                    strength = len(features(" ".join(row)) & query)
                    if strength >= 2 and strength > rank:
                        rank = strength
                        best["comparison"] = [row[0], *[f"{k} · {v}" for k, v in zip(table[0][1:], row[1:])]]
        return best


KINDS = [
    ("概念对比", r"区别在|不同之处|相比之下|不(?:再)?是.{1,55}而是|前者.{1,45}后者|difference between|whereas|in contrast"),
    ("推导步骤", r"代入|化简|推导|由此可得|(?:先|首先).{2,40}(?:然后|再|接着)|先求|substitut|derive|therefore"),
    ("概念解释", r"本质上|定义为|指的是|称之为|叫做|(?:目的|目标)[^不非是]{0,4}是|意味着|is defined as|refers to|the goal is"),
    ("例题与类比", r"举个?例|举一个例|比如说|例如|打个比方|for example|for instance"),
    ("原理与结论", r"之所以|原因在于|因此|所以.{1,12}(?:得到|需要|我们|必须)|也就是说|可以看出|这就解释|because|as a result|which means"),
    ("老师强调", r"要注意|注意一下|容易(?:错|混)|不要混淆|非常重要|核心是|关键在|keep in mind|pay attention"),
]
CUES = [(name, re.compile(pattern, re.I)) for name, pattern in KINDS]
BREAK = re.compile(r"下课|休息一下|课间休息|听得见吗|签到码|打开学习通|扫个码|take a break|class dismissed", re.I)


def joined(rows):
    text = ""
    for r in rows:
        part = r["text"].strip()
        if text and text[-1].isascii() and part and part[0].isascii():
            text += " "
        text += part
    return text


def phrase_time(recent, match_end, aligned):
    """Locate an explanation on its spoken cue, not the end of a long ASR row.

    Only accept matching token text. When spelling normalization changes the
    prefix, the row-end fallback is more honest than a fabricated interpolation.
    """
    def compact(text):
        return re.sub(r"[\W_]+", "", text.casefold())

    for index, part in enumerate(recent):
        last = len(joined(recent[:index+1]))
        if match_end > last:
            continue
        body = part["text"].strip()
        local = match_end - (last-len(body))
        if local <= 0:
            return None
        prefix = compact(body[:local])
        text = ""
        for at, token in aligned.get(part["id"], ()):
            text += compact(token)
            if prefix and text == prefix and part["start"]-.05 <= at <= part["end"]:
                return min(part["end"], max(part["start"], at))
            if len(text) > len(prefix):
                break
        break
    return None


class LectureTracker:
    """One open, silent knowledge clip. Keep source rows and slide hints separate."""
    def __init__(self, deck=None):
        self.deck = deck
        self.active = None
        self.floor = 0
        self.number = 0
        self.aligned = {}

    def finish(self, session):
        if self.active:
            session.close_event(self.active)
            self.floor = self.active["last"]
            self.active = None

    def feed(self, session, row, tokens=()):
        from copy import deepcopy
        self.aligned = {k: v for k, v in self.aligned.items() if k > row["id"]-6}
        if tokens:
            self.aligned[row["id"]] = tokens
        rows = session.rows
        if BREAK.search(row["text"]):
            self.finish(session)
            self.number = 0
            self.floor = row["id"]
            return
        if self.active and (row["start"]-self.active["end"] > 5 or row["end"]-self.active["start"] > 42):
            self.finish(session)
        recent = []
        for r in reversed(rows[max(self.floor, len(rows)-6):]):
            if row["end"]-r["end"] > 12 or (recent and recent[0]["start"]-r["end"] > 5):
                break
            recent.insert(0, r)
        excerpt = joined(recent)
        boundary = len(excerpt)-len(row["text"].strip())

        def ready(kind, match):
            if kind != "例题与类比":
                return match.end() > boundary
            # Accept a trailing example cue once enough of the example arrives.
            tail = re.sub(r"\W", "", excerpt[match.end():])
            prior = re.sub(r"\W", "", excerpt[match.end():boundary])
            return len(prior) < 5 <= len(tail)

        cue = next(((kind, m) for kind, pattern in CUES for m in pattern.finditer(excerpt)
                    if ready(kind, m)), None)
        kind = cue[0] if cue else None
        # Keep examples within the item they illustrate. Start a new clip for
        # the next numbered item only when a sequence has been established.
        if len(recent) == 1:
            self.number = 0
        match = re.search(r"第([一二三四五六七八九])(?:个|种|步|点|项|类)", row["text"])
        if match:
            ordinal = "零一二三四五六七八九".index(match[1])
            if (ordinal == 1 and re.search(r"任务|方法|步骤|分为|分成|包括|有.{0,4}个问题", excerpt)
                    and "这是第一" not in row["text"]) or (self.number and ordinal == self.number+1):
                self.finish(session)
                self.number = ordinal
                kind = "分项讲解"
                cue = None
        previous = self.active
        if previous and previous["kind"] == "分项讲解" and kind in ("例题与类比", "概念解释"):
            kind = None
        if previous and kind and previous["kind"] != kind:
            transition = kind in ("概念对比", "老师强调", "例题与类比")
            if transition or row["start"]-previous["start"] >= 15:
                self.finish(session)
        if not self.active:
            if not kind or (cue and len(re.sub(r"\W", "", excerpt)) < 8):
                return
            # Keep a preceding fragment when the cue spans a recognition boundary.
            first = row["id"]
            if cue and len(recent)>1 and recent[-2]["id"] > self.floor and (
                    cue[1].start() < boundary or len(recent[-2]["text"]) <= 8):
                first -= 1
            if cue and cue[1].start() < boundary:
                for i, part in enumerate(recent):
                    if len(joined(recent[:i+1])) > cue[1].start():
                        first = max(self.floor + 1, part["id"])
                        break
            end_at = cue[1].end() if cue else boundary + match.end()
            aligned = phrase_time(recent, end_at, self.aligned)
            anchored = aligned is not None and rows[first-1]["start"] <= aligned <= row["end"]
            self.active = dict(id=len(session.events)+1, label="课堂知识点", kind=kind,
                               first=first, last=row["id"], evidence=row["id"],
                               trigger=aligned if anchored else row["end"],
                               trigger_source="ctc" if anchored else "row",
                               start=rows[first-1]["start"], end=row["end"], mark_only=True,
                               closed=False, alert=False, notices=[], changes=[], code="", certainty="confirmed",
                               shown_after=None, text=row["text"])
            session.events.append(self.active)
        e = self.active
        e["last"], e["end"] = row["id"], row["end"]
        section = rows[e["first"]-1:e["last"]]
        # Prefer a complete explanation to a trailing filler or a later aside.
        quote = joined(section)
        cut = 105
        if len(quote) > cut:
            stops = [m.end() for m in re.finditer(r"[。！？.!?]", quote[:cut]) if m.end() >= 55]
            if stops:
                cut = stops[-1]
        e["text"] = quote[:cut] + ("…" if len(quote)>cut else "")
        if self.deck:
            context = rows[max(0, e["first"]-1-12):e["last"]]
            context = [r for r in context if e["start"]-r["end"] < 35]
            ref = self.deck.search(joined(context), quote)
            if ref:
                e["slide"] = ref
            else:
                e.pop("slide", None)
        session.event_ready.emit(deepcopy(e), False)
