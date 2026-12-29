"""Small deterministic CTC fixtures. No model or campus media required."""

import unittest
import numpy as np

from acoustic import Acoustic
from terms import vocabulary, session_terms, decoding_terms


class VocabularyTests(unittest.TestCase):
    def test_on_device_hints_are_transient(self):
        focus = dict(labels=["点名回答"], names="林子涵，Hao，小明", terms=("CNN",))
        self.assertEqual(decoding_terms(focus), ("林子涵", "小明", "CNN"))
        self.assertEqual(focus["terms"], ("CNN",))
        focus["labels"] = ["扫码"]
        self.assertEqual(decoding_terms(focus), ("CNN",))

    def test_filename_and_content(self):
        terms = vocabulary([(1, "CNN", "CNN Encoder CNN", [])], "ch12 SSL.pptx")
        for word in ("SSL", "量化", "CNN", "卷积神经网络", "Encoder"):
            self.assertIn(word, terms)
        self.assertNotIn("ch12", terms)
        self.assertNotIn("签到", terms)
        self.assertLessEqual(len(terms), 96)

    def test_course_change_and_priority(self):
        self.assertIn("CTC", session_terms("语音识别", ""))
        terms = session_terms("计算机视觉", "YOLO, 目标跟踪")
        self.assertEqual(terms[:2], ("YOLO", "目标跟踪"))
        self.assertEqual(terms.count("YOLO"), 1)
        self.assertNotIn("CTC", terms)
        self.assertFalse(session_terms("", ""))

    def test_unrelated_topic(self):
        self.assertNotIn("量化", vocabulary([], "chapter4 History.pptx"))

    def run_ctc(self, draft, terms, alternatives=(), labels=()):
        m = Acoustic.__new__(Acoustic)
        m.tokens = ["<unk>", *sorted(set(draft + "".join(terms) + "点名签到开始现在进行打开") - {"_"})]
        m.prepare(terms, labels)
        values = np.full((len(draft), len(m.tokens)), -20.0, np.float32)
        for i, w in enumerate(draft):
            values[i, 0 if w == "_" else m.tokens.index(w)] = 0
        for i, token, margin in alternatives:
            values[i, m.tokens.index(token)] = -margin
        m.logits = lambda x: values
        return "".join(t for _, t in m.decode(None, 0))

    def test_acoustic_evidence_required(self):
        self.assertEqual(self.run_ctc("变化", ["量化"]), "变化")
        self.assertEqual(self.run_ctc("变化", ["量化"], [(0, "量", 1)]), "量化")
        self.assertEqual(self.run_ctc("______", ["量化", "RNN"]), "")

    def test_acronym_and_number(self):
        self.assertEqual(self.run_ctc("R___101", ["RNN"]), "R101")
        self.assertEqual(self.run_ctc("R___101", ["RNN"], [(2, "N", 2)]), "RNN101")
        self.assertEqual(self.run_ctc("C_N_1_1", ["CNN"]), "CNN11")

    def test_alerts_require_selected_label_and_evidence(self):
        alts = [(1, "名", 1), (2, "签", 3), (3, "到", 3)]
        self.assertEqual(self.run_ctc("点成青州", [], alts), "点成青州")
        self.assertEqual(self.run_ctc("点成青州", [], [], ["签到"]), "点成青州")
        self.assertEqual(self.run_ctc("点成青州", [], alts, ["签到"]), "点名签到")
