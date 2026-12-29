import tempfile
import threading
import unittest
import wave
from pathlib import Path
from unittest.mock import patch

import storage as store
from media import RATE, write_pcm
from review import review_session


class ReviewTests(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.TemporaryDirectory()
        self.addCleanup(self.base.cleanup)
        sessions = patch.object(store, "SESSIONS", Path(self.base.name) / "sessions")
        sessions.start()
        self.addCleanup(sessions.stop)
        self.folder, draft = store.new_session("语音识别", "live")
        write_pcm(self.folder / store.RECORDING, b"\x84\x03" * (RATE * 16))
        draft.update(ended=draft["started"], language="zh", duration=16.,
                     rows=[dict(id=1, start=.8, end=4., text="原始录音"),
                           dict(id=2, start=8.3, end=9., text="现在签到")])
        store.atomic_text(self.folder / store.TRANSCRIPT, store.transcript(draft["rows"]))
        store.atomic_text(self.folder / store.SUMMARY, "已经手动生成的小结")
        event = store.save_cue(self.folder, draft, 8.5)
        event.update(notices=[{"time": 8.5, "evidence": 2}], code="0075")
        store.write_json(self.folder / "session.json", draft)
        self.stop = threading.Event()
        self.decoder = patch("review.ClassroomASR")
        self.model = self.decoder.start().return_value
        self.addCleanup(self.decoder.stop)
        self.model.decode.side_effect = [[(.6, 1., "新版本"), (1.3, 3., "Transformer"), (8.1, 8.55, "现在签到")],
                                         [(9.5, 11.3, "继续上课")]]
        self.snapshot = {p.relative_to(self.folder): p.read_bytes() for p in self.folder.rglob("*") if p.is_file()}

    def verify_initial(self):
        for rel, raw in self.snapshot.items():
            self.assertEqual((self.folder / rel).read_bytes(), raw)

    def test_rollback_and_notes(self):
        calls = []
        index = store.HistoryIndex()
        self.assertNotIn("transformer", index.scan()[0][1]["search"])
        target = review_session(self.folder, self.stop.is_set, calls.append)
        self.assertEqual(calls, sorted(calls))
        self.assertEqual((calls[0], calls[-1]), (0, 100))
        self.verify_initial()
        self.assertEqual(store.recording_path(target), self.folder / store.RECORDING)
        self.assertFalse((target / store.RECORDING).exists())
        self.assertFalse((target / store.SUMMARY).exists())
        self.assertIn("transformer", index.scan()[0][1]["search"])
        self.assertEqual(len(index.scan()), 1)
        revised = store.load_session(target)
        self.assertEqual(len(revised["rows"]), 4)
        event = revised["events"][0]
        self.assertEqual((event["evidence"], event["notices"][0]["evidence"]), (3, 3))
        self.assertEqual(event["code"], "0075")
        marker = store.save_cue(target, revised, 15.5)
        clip = store.segment_path(target, marker) / store.SEGMENT_FILES["audio"]
        with wave.open(str(clip)) as wav:
            self.assertEqual(wav.getnframes(), int(8.5*RATE))
        destination, _ = store.export_session(target, Path(self.base.name))
        self.assertIn("精校", destination.name)
        self.assertIn("Transformer", (destination / "课堂字幕.srt").read_text("utf8"))
        with self.assertRaises(ValueError):
            review_session(self.folder, self.stop.is_set, calls.append)
        self.verify_initial()

    def test_cancel_during_decode_and_segments(self):
        for when in [10, 94]:
            self.stop.clear()
            self.model.decode.side_effect = lambda *_: [(1., 2., "测试")]
            output = review_session(self.folder, self.stop.is_set, lambda v: self.stop.set() if v >= when else None)
            self.assertIsNone(output)
            self.assertFalse((self.folder / store.REVIEW).exists())
            self.assertFalse(list(self.folder.glob(".review-*")))
            self.verify_initial()

    def test_silent_or_missing(self):
        self.model.decode.side_effect = lambda *_: []
        with self.assertRaisesRegex(ValueError, "清晰语音"):
            review_session(self.folder, self.stop.is_set, lambda v: None)
        self.verify_initial()
        (self.folder / store.RECORDING).unlink()
        with self.assertRaisesRegex(ValueError, "原始录音"):
            review_session(self.folder, self.stop.is_set, lambda v: None)
        self.assertFalse((self.folder / store.REVIEW).exists())

    def test_preserves_external_files_and_concurrent_changes(self):
        def change(v):
            if v >= 94:
                with (self.folder / "session.json").open("a", encoding="utf8") as f:
                    f.write("\n")
        with self.assertRaisesRegex(ValueError, "发生变化"):
            review_session(self.folder, self.stop.is_set, change)
        self.assertFalse((self.folder / store.REVIEW).exists())
        existing = self.folder / store.REVIEW
        existing.mkdir()
        (existing / "notes").write_text("keep")
        with self.assertRaisesRegex(ValueError, "未覆盖"):
            review_session(self.folder, self.stop.is_set, change)
        self.assertEqual((existing / "notes").read_text(), "keep")


if __name__ == "__main__":
    unittest.main()
