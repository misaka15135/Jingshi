import unittest
from concurrent.futures import Future
from tempfile import TemporaryDirectory
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
from storage import SEGMENT_FILES, segment_path
from events import attendance_code, normalize_code
from refinement import RevisionQueue, align, normalize_terms


class RevisionTests(unittest.TestCase):
    def test_format(self):
        self.assertEqual(normalize_code("签到马士7 3 19"), "签到码是7319")
        self.assertEqual(normalize_code("口令是0001"), "口令是0001")
        self.assertEqual(normalize_code("签到码是零幺两三"), "签到码是0123")

    def test_code(self):
        self.assertEqual(attendance_code("两 三4。", "签到码是零幺"), "01234")
        self.assertEqual(attendance_code("34", "签到码 12"), "1234")
        self.assertEqual(attendance_code("34个同学", "签到码12"), "")
        self.assertEqual(attendance_code("345", "今年20"), "")
        self.assertEqual(attendance_code("1234567890123", "签到码是"), "")

    def test_technical_vocabulary(self):
        self.assertEqual(normalize_terms("做标系", "坐标系"), "坐标系")
        self.assertEqual(normalize_terms("做标系", "数学"), "做标系")
        self.assertEqual(normalize_terms("做标系", "坐标系、座标系"), "做标系")

    def test_weak_nasal_requires_context_and_three_matching_characters(self):
        self.assertEqual(normalize_terms("完成图像批接", "图像拼接"), "完成图像拼接")
        self.assertEqual(normalize_terms("完成图像批接", "图像处理"), "完成图像批接")
        self.assertEqual(normalize_terms("完成图象批接", "图像拼接"), "完成图象批接")

    def test_boundary(self):
        rows = [dict(start=0, end=1, text="about 60"), dict(start=1, end=2, text="5000 words")]
        words = [(0,.5,"about"), (.5,.9," 65"), (1,1.3,",000"), (1.4,2," words")]
        self.assertIn("65,000", " ".join(align(rows, words)))
        self.assertEqual(align(rows, words[:1]), [])
        chinese = [(0,.4,"正常"), (.4,.9,"通"), (1,1.3,"勤"), (1.3,2,"效率")]
        self.assertIn("通勤", " ".join(align(rows, chinese, "通勤")))

    def test_revision_updates_closed_clip_without_alerting(self):
        with TemporaryDirectory() as folder:
            event = dict(first=1, last=1, closed=True, label="签到", id=1, start=1)
            rows = [dict(id=1, start=1, end=2, text="原稿")]
            session = SimpleNamespace(folder=Path(folder), rows=rows, events=[event],
                                      row_revised=Mock(), event_ready=Mock(), record={}, progress=Mock())
            path = segment_path(session.folder, event) / SEGMENT_FILES["text"]
            path.parent.mkdir(parents=True)
            path.write_text("原稿", encoding="utf8")
            queue = RevisionQueue(session)
            queue.future = Future()
            queue.future.set_result([(1, "校正稿")])
            queue.finish()
            self.assertIn("校正稿", path.read_text(encoding="utf8"))
            self.assertEqual(rows[0]["raw_text"], "原稿")
            session.event_ready.emit.assert_not_called()
            session.row_revised.emit.assert_called_once()

    def test_failed_revision_keeps_draft(self):
        session = SimpleNamespace(rows=[{"text": "原稿"}], record={}, progress=Mock())
        queue = RevisionQueue(session)
        queue.future = Future()
        queue.future.set_exception(RuntimeError("model unavailable"))
        queue.finish()
        self.assertEqual(session.rows, [{"text": "原稿"}])
        self.assertIn("revision_error", session.record)
