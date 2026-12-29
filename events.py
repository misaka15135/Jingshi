import re

from pypinyin import lazy_pinyin


LABELS = ("签到", "扫码", "点名回答", "考试重点", "提交期限", "任务安排")
URGENT = set(LABELS[:3])
PAST = re.compile(r"上[周次节堂回]|之前|上学期|昨天|last (?:week|class|time)|yesterday|forgot to", re.I)
TURN = re.compile(r"下一(?:道|个)?[题章节页例]|换[一另]?(?:道|个)?[题例]|另一个例|接下来(?:我们)?(?:讲|看)|next (?:question|topic|chapter)|another example", re.I)
EXAMPLE = re.compile(r"例题|例子|这道题|举个例|example|this question", re.I)
ASIDE = re.compile(r"听得见|听得到|麦克风|后排|稍等|can you hear|microphone", re.I)
SIGN = re.compile(r"签到|签道|迁道|签倒|考勤|sign[ -]?in|check[ -]?in|take attendance|\bsign (?:your|the) attendance\b", re.I)
SIGN_NEAR = re.compile(r"(?:签到|签道|迁道|迁到|牵到|牵道|先到)")
SCAN = re.compile(r"扫(?:描|一扫|一下|下)?(?:屏幕(?:上|里)?|投影(?:上)?|[左右]上角|[左右]下角|这里|上面|下面)?(?:的)?(?:这|那)?(?:[一1]?[个张]?)(?:二维码|码(?!率|字|本|元|长|流|表|点|值|制))|\bscan (?:the |this |that |a )?(?:qr\b|code\b)", re.I)
# Colloquial requests can lose the classifier or confuse 码 with 马.
# Keep these as suspected alerts, never silently rewrite the evidence.
SCAN_NEAR = re.compile(
    r"扫(?:一?个|一下|这个)[马玛](?!路|桶|车|场|匹|蹄|铃薯|拉松)"
    # Allow one unclear syllable between 扫 and 码 at a clause boundary.
    # If 码 itself is a homophone, also require a request or action cue.
    r"|(?:扫(?!编|解|源|条|数|密|验|字)[一-鿿]码"
    r"|(?:再|在|请|大家|顺便|麻烦|同学们|现在|就)扫(?:[一-鿿]|个儿|一下|一个)?[马玛])"
    r"(?=$|[啊哈呀吧啦，。！？、,!?\s])"
    r"|再扫一下[，,、\s]*再扫一下"
)
CALL = re.compile(r"请(.{1,15}?)\s*(?:来|同学)?(?:回答|说一下|发言)|(?:could|can)\s+(.{1,32}?)\s+(?:answer|respond|speak)", re.I)
REPLY = re.compile(r"^(?:请)?(?:来)?(?:回答(?:一下)?|说一下|发言)|^(?:please )?(?:answer|respond|speak)\b", re.I)
ADDRESSEE = re.compile(r"(?:^|[。！？!?])\s*(?:有请|请|(?:could|can)\s+)([^，,。.!！？?]{1,32}?)(?:同学)?[，,。.!！？?\s]*$", re.I)
CLASSMATE = re.compile(r"^\s*([\u3400-\u9fff]{1,6})同学[，,。.!！？?\s]*$")
EXAM = re.compile(r"(?:期末|考试|测验).{0,18}(?:要会|会考|重点|再出|考|范围|复习|出题)|(?:考点|必考|要考|考试重点|考试范围|一定要会|记住|划重点)|(?:on|in|for) the (?:final|exam|test)|exam (?:focus|topic)|will be tested", re.I)
DEADLINE = re.compile(r"截止|(?:之前|前)(?:交|提交|上传|发)|(?:交|提交|上传|发).{0,22}(?:点前|之前|截止)|\b(?:due|deadline)\b|(?:submit|upload).{0,40}\bby\b", re.I)
ASSIGN = re.compile(r"负责|任务分配|安排你|请.{0,12}(?:完成|准备)|action item|in charge|assigned to", re.I)
CODE_PREFIX = r"(?:签[到道][码玛马]|验证码|口令|(?<![A-Za-z0-9])code(?![A-Za-z]))(?:是|士|为| is|[:：\s])*"
CODE_DIGITS = r"([0-9零〇一二三四五六七八九幺两](?:[ \t]*[0-9零〇一二三四五六七八九幺两]){2,11})"
CODE = re.compile(CODE_PREFIX + CODE_DIGITS + r"(?![ \t]*[0-9零〇一二三四五六七八九幺两])", re.I)
PENDING_CODE = re.compile(CODE_PREFIX + r"[。.!？?]*$", re.I)
BARE_CODE = re.compile(r"^\s*" + CODE_DIGITS + r"[。.!？?\s]*$")
NUMBER = str.maketrans("零〇一二三四五六七八九幺两", "0012345678912")


def compact(text):
    return re.sub(r"[^\w]", "", text.casefold())


def same_sound(first, second):
    return lazy_pinyin(first.casefold()) == lazy_pinyin(second.casefold())


def nearby_row(row, earlier, seconds=2.5):
    # The leading 80 ms and trailing 240 ms of adjacent CTC words may overlap.
    if earlier and -0.32 <= row["start"] - earlier[-1]["end"] <= seconds:
        return earlier[-1]
    return None


DUE_CONTEXT = re.compile(
    r"作业|实验|答辩|交(?:上来|给|到)|提交|上交|缴费|上载|上传|报名|报告|截止(?:日|时间|到|在|是|为)|今天|明天|周[一二三四五六日天]|星期|[0-9一二三四五六七八九十]+(?:点|日|号)"
    r"|\b(?:deadline|assignment|submission|report|homework|submit|upload|due (?:at|by|on|tomorrow|today|this|next|monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b", re.I)


def is_deadline(text, previous=""):
    return bool(DEADLINE.search(text) and DUE_CONTEXT.search(previous + " " + text))


def normalize_code(text):
    # Preserve leading zeros. Restrict cleanup to explicit attendance-code phrases.
    def replace(match):
        if not re.match(r"签[到道][码玛马]", match.group()):
            return match.group()
        return "签到码是" + re.sub(r"\s+", "", match[1]).translate(NUMBER)
    return CODE.sub(replace, text)


def attendance_code(text, previous=""):
    # Join only a labelled suffix and a strictly numeric continuation.
    if previous and re.fullmatch(r"[\s0-9零〇一二三四五六七八九幺两]+[。.!？?]?", text):
        combined = CODE.search(previous.rstrip("。.!？? ") + text)
        if combined and combined.end(1) > len(previous.rstrip("。.!？? ")):
            return re.sub(r"\s+", "", combined[1]).translate(NUMBER)
    match = CODE.search(text)
    if match is None and PENDING_CODE.search(previous):
        match = BARE_CODE.fullmatch(text)
    return re.sub(r"\s+", "", match[1]).translate(NUMBER) if match else ""


_DIGIT_ROW = re.compile(r"[\s0-9零〇一二三四五六七八九幺两]+[。.!？?]?")
_TRAILING_CODE = re.compile(CODE_PREFIX + r"([0-9零〇一二三四五六七八九幺两 \t]*)[。.!？?]*$", re.I)


def code_context(row, earlier):
    """Read an explicit code across short ASR pauses, retaining the original quote."""
    text = row["text"]
    if not _DIGIT_ROW.fullmatch(text):
        return attendance_code(text), row["id"], text
    part = re.sub(r"\s+", "", text.rstrip("。.!？? ")).translate(NUMBER)
    if not part:
        return "", row["id"], text
    following = row
    quote = [text]
    for before in reversed(earlier[-6:]):
        gap = following["start"] - before["end"]
        if gap < -.32 or gap > 2.5 or row["start"] - before["end"] > 12:
            break
        source = before["text"].strip()
        quote.insert(0, source)
        match = _TRAILING_CODE.search(source)
        if match:
            prefix = re.sub(r"\s+", "", match[1]).translate(NUMBER)
            if len(prefix) >= 4 and (part == prefix or len(part) >= 4 or gap > 1.2):
                break
            digits = prefix + part
            if 3 <= len(digits) <= 12:
                return digits, before["id"], " ".join(quote)
            break
        if not _DIGIT_ROW.fullmatch(source):
            break
        chunk = re.sub(r"\s+", "", source.rstrip("。.!？? ")).translate(NUMBER)
        if len(chunk) >= 4 and (chunk == part or len(part) >= 4 or gap > 1.2):
            break
        part = chunk + part
        if len(part) > 12:
            break
        following = before
    return "", row["id"], text


def focus_terms(text):
    return [word.strip() for word in re.split(r"[,，、;；\n]", text) if word.strip()]


def matched_topics(text, previous, custom):
    """Match complete English terms and phrases, including a split across two rows."""
    topics = []
    for term in focus_terms(custom):
        pattern = r"[\s\-]+".join(re.escape(part) for part in term.split())
        if term[0].isascii() and term[0].isalnum():
            pattern = r"(?<![a-z0-9])" + pattern
        if term[-1].isascii() and term[-1].isalnum():
            pattern += r"(?![a-z0-9])"
        if re.search(pattern, text, re.I):
            topics.append((term, False))
        elif previous:
            joiner = " " if term.isascii() else ""
            joined = previous.rstrip(" .…。，,") + joiner
            if any(m.start() < len(joined) < m.end() for m in re.finditer(pattern, joined + text, re.I)):
                topics.append((term, True))
    return topics


def topic_start(row, earlier, split):
    """Include a preceding clause and the setup of comparisons when available."""
    if not earlier or TURN.search(row["text"]):
        return row["id"]
    first = row["id"]
    comparison = re.match(r"^(?:versus|vs\.?\s|compared (?:to|with)|与|相比)", row["text"], re.I)
    for prior in reversed(earlier[-3:]):
        if row["start"] - prior["end"] > 6 or TURN.search(prior["text"]):
            break
        if not comparison and not split and re.search(r"[.!?。！？]$", prior["text"]):
            break
        first = prior["id"]
        split = False
        if not comparison:
            break
    return first


def detect(row, earlier, focus):
    text = row["text"]
    selected = focus["labels"]
    names = [compact(name) for name in re.split(r"[,，、/\n]", focus["names"]) if compact(name)]
    custom = focus["custom"]
    attendance_context = re.search(r"学习通|出勤|忘了|考勤|[码马玛]士 *\d", text)
    sign = SIGN.search(text) or (SIGN_NEAR.search(text) if attendance_context else None)
    prior = nearby_row(row, earlier)
    prior_text = prior["text"] if prior else ""
    named_prior = None
    if REPLY.search(text):
        prior_call = ADDRESSEE.search(prior_text) or CLASSMATE.fullmatch(prior_text)
        if prior_call:
            named_prior = compact(prior_call[1])
        elif compact(prior_text) in names:
            named_prior = compact(prior_text)
    call = CALL.search(text)
    scan = SCAN.search(text)
    code, code_first, quote = code_context(row, earlier)
    tests = {
        "签到": sign or (code and (SIGN.search(quote) or SIGN.search(prior_text))), "扫码": scan or SCAN_NEAR.search(text), "点名回答": call or named_prior,
        "考试重点": EXAM.search(text), "提交期限": is_deadline(text, prior_text),
        "任务安排": ASSIGN.search(text),
    }
    if ("作业" in custom or "报告" in custom or "deadline" in custom.lower()) and tests["提交期限"]:
        selected = [*selected, "提交期限"]
    decisions = []
    for label, match in tests.items():
        if label not in selected or not match:
            continue
        certainty = "confirmed"
        first = row["id"]
        if label == "点名回答":
            spoken = compact(call[1] or call[2]) if call else named_prior
            if not call:
                first = prior["id"]
            if spoken not in names:
                if names and not any(same_sound(spoken, name) for name in names):
                    continue
                certainty = "suspected"
        elif label == "扫码" and not scan:
            certainty = "suspected"
        elif label == "考试重点" and re.search(r"可能|也许|重点|maybe|might", text, re.I):
            certainty = "suspected"
        mark = label in {"签到", "扫码"} and PAST.search(text) and not re.search(r"现在|今天|right now|today", text, re.I)
        if label == "签到" and not mark and not code and not re.search(r"现在|开始|请|打开|同学|要|赶紧|关闭|还有|签到码|大家|剩|sign[ -]?in now|please|check[ -]?in now|code", text, re.I):
            certainty = "suspected"
        if label == "签到" and code and not sign and prior:
            first = min(code_first, prior["id"])
            mark = bool(PAST.search(quote) and not re.search(r"现在|今天|right now|today", quote, re.I))
        if label == "考试重点":
            for prior in reversed(earlier[-7:]):
                if row["start"] - prior["end"] > 45:
                    break
                if EXAMPLE.search(prior["text"]):
                    first = prior["id"]
                    break
                if TURN.search(prior["text"]):
                    break
        decisions.append((label, "mark" if mark else "alert", certainty, first))
    if custom:
        for topic, split in matched_topics(text, prior_text, custom):
            if not any(decision[0] == topic for decision in decisions):
                decisions.append(("自定义关注", "alert", "confirmed", topic_start(row, earlier, split), topic))
    return decisions


def validate(result, request_id, rows, events, labels):
    """Normalize a model's output only after validating all commands."""
    if (not isinstance(result, dict) or type(result.get("version")) is not int
            or result["version"] != 1 or result.get("request_id") != request_id
            or not isinstance(result.get("events"), list) or len(result["events"]) > 16):
        raise ValueError("判别结果的版本、请求编号或事件列表无效")
    known_rows = {row["id"] for row in rows}
    known_events = {event["id"]: event["label"] for event in events}
    required = {"action", "event_id", "label", "certainty", "first_utterance",
                "last_utterance", "evidence_utterance", "changes_required_action"}
    for item in result["events"]:
        if not isinstance(item, dict) or not required <= item.keys():
            raise ValueError("判别事件缺少必要字段")
        action, event_id, label, certainty = (item[key] for key in ("action", "event_id", "label", "certainty"))
        first, last, evidence = (item[key] for key in ("first_utterance", "last_utterance", "evidence_utterance"))
        if action not in ("alert", "mark", "update", "close") or label not in labels or certainty not in ("confirmed", "suspected"):
            raise ValueError("判别事件含无效动作或标签")
        if not all(type(value) is int and value in known_rows for value in (first, last, evidence)) or not first <= evidence <= last:
            raise ValueError("判别事件引用了无效的转写序号")
        if action in ("update", "close"):
            if type(event_id) is not int or known_events.get(event_id) != label:
                raise ValueError("判别事件引用了未知事件")
        elif event_id is not None:
            raise ValueError("创建事件时编号应为空")
        if type(item["changes_required_action"]) is not bool:
            raise ValueError("判别事件的新行动信息字段无效")
    return result["events"]
