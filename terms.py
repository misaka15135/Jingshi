"""Local vocabulary inferred from the linked lecture and its filename."""

import re
from collections import Counter
from pathlib import Path


# Expand topic names only when they actually occur in the material.
RELATED = {
    "ctc": "alignment blank beam search 对齐 路径 概率 空白符",
    "ssl": "self-supervised wav2vec HuBERT BERT 自监督 对比学习 量化",
    "attention": "attention encoder decoder embedding Transformer 注意力 编码器 解码器",
    "transformer": "embedding encoder decoder attention 向量 注意力 编码器 解码器",
    "cnn": "卷积神经网络 卷积层",
    "rnn": "循环神经网络",
    "lstm": "长短期记忆网络",
    "hmm": "隐马尔可夫模型",
    "embedding": "嵌入 向量",
    "quantization": "量化",
    "vector": "向量",
    "语音识别": "ASR 音频 声学模型 语言模型 神经网络",
}
STOP = set(
    "based all can why are over between each other more which way from ch chapter lecture the this that and with what for from another into view one model models "
    "example open task human computer interaction learning recap using pptx".split()
)


def vocabulary(pages, filename=""):
    scores = Counter()
    forms = {}

    def add(word, weight):
        key = word.lower()
        if key not in STOP and 2 <= len(key) <= 24 and not re.fullmatch(r"ch\d+", key):
            scores[key] += weight
            if key in RELATED or word.isupper() or any(c.isdigit() for c in word):
                scores[key] += 16
            forms.setdefault(key, word)
            if word.isupper():
                forms[key] = word

    def collect(text, weight):
        for word in re.findall(r"[A-Za-z][A-Za-z0-9]*(?:-[A-Za-z]+)*|[一-鿿]{2,}", text):
            if word.isascii():
                if len(word) >= 3 or word.isupper():
                    add(word, weight + int(word.isupper()))
                if weight >= 5:
                    for piece in re.sub(r"([a-z])([A-Z])", r"\1 \2", word).replace("-", " ").split():
                        if piece != word:
                            add(piece, weight)
            else:
                for key in RELATED:
                    if key in word:
                        add(key, weight)
                if len(word) <= 8 and (
                    weight > 1 or word.endswith(("模型", "网络", "向量", "特征", "学习", "编码", "解码"))
                ):
                    add(word, weight)

    collect(Path(filename).stem, 1000)
    for _, title, text, _ in pages:
        collect(title, 6)
        collect(text, 1)
    for key in list(scores):
        for term in RELATED.get(key, "").split():
            add(term, 8)
    return tuple(forms[k] for k, _ in scores.most_common(96))

# Course presets seed the recognizer even when no slides are available.
COURSES = {
    "语音识别": "ASR CTC Transformer 声学模型 语言模型 语音识别 梅尔频谱 MFCC 解码器 注意力 编码器 CNN RNN 卷积神经网络 循环神经网络 向量 量化 音素 HMM Whisper",
    "计算机视觉": "CNN 卷积神经网络 目标检测 图像分割 特征提取 ResNet Transformer 视觉模型 像素 YOLO 池化",
    "系统分析与设计": "UML 用例图 时序图 类图 需求分析 系统建模 数据流图 状态图 领域模型",
    "习近平新时代中国特色社会主义思想概论": "中国式现代化 共同富裕 一国两制 高质量发展 现代化建设",
}


def decoding_terms(focus):
    """Bias CTC towards nominated Chinese names without storing them as course terms."""
    terms = focus.get("terms", getattr(focus.get("deck"), "terms", ()))
    if "点名回答" not in focus.get("labels", ()):
        return tuple(terms)
    names = [n.strip() for n in re.split(r"[,，、;；\n/]+", focus.get("names", ""))
             if re.fullmatch("[一-鿿]{2,5}", n.strip())]
    return tuple(dict.fromkeys([*names[:6], *terms]))


def session_terms(title, context, deck=None):
    """Prioritize explicit additions, then course topics and slide candidates."""
    items = re.findall(r"[a-zA-Z][a-zA-Z0-9-]{1,23}|[一-鿿]{2,10}", context[:500])
    for name, preset in COURSES.items():
        if name in title or (name.startswith("习近平") and "习近平新时代" in title):
            items.extend(preset.split())
    items.extend(vocabulary([], title[:120]) if title.strip() else ())
    items.extend(getattr(deck, "terms", ()))
    unique = {}
    for term in items:
        unique.setdefault(term.casefold(), term)
    return tuple(list(unique.values())[:120])
