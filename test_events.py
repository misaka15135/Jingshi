import unittest
from unittest.mock import Mock, patch

import numpy as np

from engine import Session
from events import attendance_code, detect
from media import RATE, SpeechChunks


FOCUS = {"labels": ["点名回答", "签到"], "names": "张昊, Hao", "custom": ""}


def row(index, start, end, text):
    return {"id": index, "start": start, "end": end, "text": text}


class SplitSpeechTests(unittest.TestCase):
    def test_name_and_request_split_across_rows(self):
        previous = row(1, 0, 1, "张昊同学")
        reply = row(2, 1.4, 2, "回答一下。")
        self.assertEqual(detect(reply, [previous], FOCUS), [("点名回答", "alert", "confirmed", 1)])

    def test_homophone_is_suspected_but_different_student_is_ignored(self):
        reply = row(2, 1.4, 2, "回答一下。")
        self.assertEqual(detect(reply, [row(1, 0, 1, "请张浩同学。")], FOCUS),
                         [("点名回答", "alert", "suspected", 1)])
        self.assertEqual(detect(reply, [row(1, 0, 1, "李华同学")], FOCUS), [])

    def test_old_name_does_not_trigger_an_unrelated_request(self):
        self.assertEqual(detect(row(2, 9, 10, "回答一下。"), [row(1, 0, 1, "张昊同学")], FOCUS), [])

    def test_sign_in_code_can_arrive_in_the_next_row(self):
        previous = row(1, 0, 1, "签到码是。")
        current = row(2, 1.2, 2, "7 三 19。")
        self.assertEqual(detect(current, [previous], FOCUS), [("签到", "alert", "confirmed", 1)])
        self.assertEqual(attendance_code(current["text"], previous["text"]), "7319")
        self.assertEqual(attendance_code(current["text"], "请记下"), "")


class PausedNumberTests(unittest.TestCase):
    def test_code_spoken_in_short_groups(self):
        from events import code_context
        history = [row(1, 0., 1., "现在签到码是"), row(2, 1.2, 1.5, "零"), row(3, 2., 2.4, "〇")]
        finish = row(4, 3., 3.7, "七五")
        self.assertEqual(code_context(finish, history), ("0075", 1, "现在签到码是 零 〇 七五"))
        focus = FOCUS | {"labels": ["签到"]}
        self.assertEqual(detect(finish, history, focus), [("签到", "alert", "confirmed", 1)])
        history[0]["text"] = "上周签到码是"
        self.assertEqual(detect(finish, history, focus), [("签到", "mark", "confirmed", 1)])
        self.assertFalse(detect(row(4, 6., 7., "七五"), history, focus))

    def test_unrelated_or_repeated_numbers(self):
        from events import code_context
        for prior in ["学号是", "签到码是7319", "decode", "源代码"]:
            self.assertEqual(code_context(row(2, 2, 3, "7319"), [row(1, 0, 1, prior)])[0], "")


class SpokenScanTests(unittest.TestCase):
    focus = FOCUS | {"labels": ["签到", "扫码"]}

    def test_spoken_and_uncertain_scan(self):
        for text in ("顺便再扫个码", "请扫一个二维码", "扫一下码", "请扫一码", "扫下屏幕上这个二维码", "扫一扫右上角的码", "scan that QR code"):
            self.assertEqual(detect(row(1, 0, 3, text), [], self.focus),
                             [("扫码", "alert", "confirmed", 1)])
        for text in ("顺便再扫就马", "然后就扫个马", "再扫一马", "诗明在扫用码", "再扫一下再扫一下"):
            self.assertEqual(detect(row(1, 0, 3, text), [], self.focus),
                             [("扫码", "alert", "suspected", 1)])

    def test_not_scan(self):
        for text in ("扫一下马路", "再扫一马路", "扫一下码本", "看扫频的结果", "扫密码", "扫源码", "扫编码", "扫个马桶", "再扫一遍"):
            self.assertFalse(detect(row(1, 0, 3, text), [], self.focus))

    def test_repeated_scan_one_notification(self):
        with patch("engine.new_session", return_value=(None, {"events": [], "rows": []})):
            s = Session({"asr_mode": "local"}, self.focus | {"title": "课堂"}, "live", None, None)
            for i, text in enumerate(["顺便再扫就马", "然后就扫个马", "再扫个码"], 1):
                r = row(i, i*10, i*10+3, text)
                decisions = detect(r, s.rows, self.focus)
                s.rows.append(r)
                s.advance_events(r, decisions)
            self.assertEqual(len(s.events), 1)
            self.assertEqual(len(s.events[0]["notices"]), 1)
            self.assertEqual(s.events[0]["certainty"], "confirmed")


class ContinuationTests(unittest.TestCase):
    def setUp(self):
        self.asr = Mock()
        with patch("engine.new_session", return_value=(None, {"events": [], "rows": []})):
            self.session = Session({"asr_mode": "local"}, FOCUS | {"title": "课堂"}, "live", None, self.asr)
        self.first = bytes(6 * RATE)
        self.asr.transcribe.return_value = [(0, 2.8, "课堂"), (2.8, 3, "所以")]
        self.session.stream_text(0, 3, self.first, "", "zh")

    def test_continuation_does_not_duplicate_prior_sentence(self):
        self.asr.local.return_value = [(0, 2.62, "课堂"), (2.62, 4.86, "所以也是我们最后一次签到")]
        text = self.session.stream_text(3, 5.6, bytes(83200), "", "zh")
        self.assertEqual(len(text), 1)
        self.assertEqual(text[0][0], 0)
        self.assertAlmostEqual(text[0][1], 1.86)
        self.assertEqual(text[0][2], "也是我们最后一次签到")

    def test_gap_discards_context(self):
        self.session.stream_text(5, 7, bytes(64000), "", "zh")
        self.asr.local.assert_not_called()

    def test_unaligned_result_falls_back_to_current_audio(self):
        self.asr.local.return_value = [(0, 5, "合并成整句话")]
        self.asr.transcribe.return_value = [(0, 2, "单独识别")]
        self.assertEqual(self.session.stream_text(3, 5, bytes(64000), "", "zh"), [(0, 2, "单独识别")])


class ContinuousLectureTests(unittest.TestCase):
    def test_repeat_is_merged_until_another_topic_or_transition(self):
        focus = FOCUS | {"title": "lecture", "custom": "pattern recognition, vocabulary"}
        with patch("engine.new_session", return_value=(None, {"events": [], "rows": []})), \
                patch("engine.save_segment"):
            session = Session({"asr_mode": "local"}, focus, "simulate", None, None)
            lines = [
                "We start with pattern", "recognition.", "Here is an example.",
                "Now we can try pattern recognition.", "Vocabulary has changed.",
                "Let me explain.", "Next topic.", "Vocabulary is also important here.",
            ]
            for index, text in enumerate(lines, 1):
                current = row(index, index * 2, index * 2 + 2, text)
                decisions = detect(current, session.rows, focus)
                session.rows.append(current)
                session.advance_events(current, decisions)
            self.assertEqual([event["topic"] for event in session.events],
                             ["pattern recognition", "vocabulary", "vocabulary"])
            self.assertEqual([(e["first"], e["last"]) for e in session.events[:2]], [(1, 4), (5, 6)])
            self.assertTrue(all(len(event["notices"]) == 1 for event in session.events))

    def test_pause_split_never_loses_or_duplicates_samples(self):
        samples = np.full(RATE * 7, 2200, dtype=np.int16)
        samples[int(2.2 * RATE):int(2.4 * RATE)] = 130
        pcm = samples.tobytes()
        for block_size in (3200, 32000, len(pcm)):
            slicer = SpeechChunks()
            chunks = []
            for offset in range(0, len(pcm), block_size):
                chunks.extend(slicer.feed(pcm[offset:offset + block_size]))
            chunks.extend(slicer.finish())
            self.assertTrue(2.2 < chunks[0][1] < 2.4)
            self.assertEqual(b"".join(block for _, _, block in chunks), pcm)
            for left, right in zip(chunks, chunks[1:]):
                self.assertEqual(left[1], right[0])


if __name__ == "__main__":
    unittest.main()
