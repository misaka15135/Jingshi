import unittest
from unittest.mock import Mock
from tempfile import TemporaryDirectory
from pathlib import Path
from zipfile import ZipFile

from lecture import LectureTracker, Slides, read_deck


class LectureTests(unittest.TestCase):
    def track(self, *lines, deck=None, gap=3):
        session = Mock(rows=[], events=[])
        tracker = LectureTracker(deck)
        for i, text in enumerate(lines):
            row = dict(id=i+1, start=i*gap, end=i*gap+2, text=text)
            session.rows.append(row)
            tracker.feed(session, row)
        return session

    def test_contrast_spans_rows_and_stays_silent(self):
        s = self.track("目标不再是预测两个向量之间的距离", "而是预测类别", "输出的是离散编号")
        self.assertEqual(len(s.events), 1)
        e = s.events[0]
        self.assertEqual((e["kind"], e["first"], e["last"]), ("概念对比", 1, 3))
        self.assertFalse(e["alert"])
        self.assertTrue(all(not c.args[1] for c in s.event_ready.emit.call_args_list))

    def test_wait_for_example(self):
        self.assertFalse(self.track("还有其他可能，比如说", "这个").events)
        s = self.track("有多种可能，比如说", "这个", "空格接着两个重复字母")
        self.assertEqual((s.events[0]["first"], s.events[0]["evidence"]), (1, 3))
        self.assertFalse(self.track("举个例子", "空格接着两个重复字母", gap=10).events)

    def test_numbered_items_keep_examples(self):
        s = self.track("这个模型有三个任务，第一个是识别语音",
                       "比如说输入中文的音频", "输出中文的文本，这是第一个",
                       "然后第二个就是翻译", "比如说输入法语输出英语")
        self.assertEqual([(e["kind"],e["first"],e["last"]) for e in s.events],
                         [("分项讲解",1,3), ("分项讲解",4,5)])

    def test_long_row_uses_actual_cue_token_and_keeps_clip(self):
        session = Mock(rows=[], events=[])
        tracker = LectureTracker()
        row = dict(id=1, start=0., end=9., text="先看一个问题，比如说从南门到北门")
        session.rows.append(row)
        tracker.feed(session, row, [(i*.4, t) for i, t in enumerate(row["text"])])
        event = session.events[0]
        self.assertEqual(event["trigger_source"], "ctc")
        self.assertAlmostEqual(event["trigger"], row["text"].index("说")*.4)
        self.assertEqual((event["start"], event["end"]), (0., 9.))
        session.event_ready.emit.assert_called_once()
        self.assertFalse(session.event_ready.emit.call_args[0][-1])

    def test_example_across_rows_anchors_prior_words_and_unknown_uses_fallback(self):
        for aligned in [True, False]:
            session = Mock(rows=[], events=[])
            tracker = LectureTracker()
            for i, text in enumerate(["好我们举个例子", "这里有两条合法路径"]):
                row = dict(id=i+1, start=4.*i, end=4.*i+3.9, text=text)
                session.rows.append(row)
                tokens = [(i*4.+j*.3, w) for j, w in enumerate(text)] if aligned else [(4.*i, "错")]
                tracker.feed(session, row, tokens)
            event = session.events[0]
            self.assertEqual(event["trigger_source"], "ctc" if aligned else "row")
            self.assertAlmostEqual(event["trigger"], 1.5 if aligned else 7.9)
            self.assertEqual((event["first"], event["last"]), (1, 2))

    def test_old_topic_cannot_match_on_generic_input_output(self):
        deck = Slides([(2,"Architecture","Transformer block 输入 输出",[])])
        self.assertIsNone(deck.search("Transformer block 输入 输出", "这次输入和输出都是文本"))

    def test_new_example_and_break(self):
        s = self.track("这里定义为可行路径的集合", "接着计算概率", "举个例子，我们从南门走", "下课休息一下")
        self.assertEqual([e["kind"] for e in s.events], ["概念解释", "例题与类比"])
        self.assertEqual(s.events[0]["last"], 2)
        self.assertEqual(s.events[1]["last"], 3)
        self.assertEqual(s.close_event.call_count, 2)

    def test_no_card_from_slide_alone(self):
        deck = Slides([(3, "语音识别", "课堂录音", [])])
        self.assertFalse(self.track("课堂录音", "休息一下", deck=deck).events)

    def test_related_slide_separate_from_evidence(self):
        deck = Slides([(8, "Valid alignments", "Valid alignments [c, a, t]", [])])
        s = self.track("CAT对应的这条路径叫做一个合法的alignment", deck=deck)
        self.assertEqual(s.events[0]["slide"]["page"], 8)
        self.assertNotIn("Valid", s.events[0]["text"])
        self.assertIsNone(deck.search("播放声音时看看屏幕"))

    def test_slide_order(self):
        with TemporaryDirectory() as folder:
            file = Path(folder) / "deck.pptx"
            with ZipFile(file, "w") as z:
                z.writestr("ppt/presentation.xml", '<p xmlns:r="urn:test"><sldId r:id="b"/><sldId r:id="a"/></p>')
                z.writestr("ppt/_rels/presentation.xml.rels", '<r><item Type="t/slide" Id="a" Target="slides/slide1.xml"/><item Type="t/slide" Id="b" Target="slides/slide2.xml"/></r>')
                for i in [1,2]:
                    z.writestr(f"ppt/slides/slide{i}.xml", f"<slide><p><t>Title {i}</t></p></slide>")
            self.assertEqual([(i,t) for i,t,_,_ in read_deck(file)], [(1,"Title 2"),(2,"Title 1")])
