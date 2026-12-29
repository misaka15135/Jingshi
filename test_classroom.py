import unittest
from types import SimpleNamespace
from unittest.mock import Mock

from classroom import ClassroomASR, RollingChunks
from media import RATE


class WindowTests(unittest.TestCase):
    def test_packet_invariance_pause_and_tail(self):
        pcm = b"\x00\x01"*RATE*8 + bytes(RATE) + b"\x04\x01"*(RATE*3+291)

        def windows(size):
            chunks = RollingChunks()
            result = []
            for i in range(0, len(pcm), size):
                for item in chunks.feed(pcm[i:i+size]):
                    result.append((*item, chunks.available_at))
            for item in chunks.finish():
                result.append((*item, chunks.available_at))
            return result

        expected = windows(len(pcm))
        self.assertEqual(expected, windows(3198))
        cursor = 0
        for start, end, (base, block), available in expected:
            self.assertEqual(start, cursor)
            self.assertGreater(end, start)
            self.assertLessEqual(end, available)
            self.assertLessEqual(len(block), 2*RollingChunks.window)
            self.assertEqual(block, pcm[2*round(base*RATE):2*round(available*RATE)])
            if start >= 8.35:
                self.assertGreaterEqual(base, 8.35)
            cursor = end
        self.assertEqual(round(cursor*RATE)*2, len(pcm))

    def test_refresh_partial_and_flush_once(self):
        recognizer = ClassroomASR.__new__(ClassroomASR)
        recognizer.model = Mock()
        recognizer.last, recognizer.pending, recognizer.boundary = None, [], 0
        def decode(words, times, start, end, heard):
            recognizer.model.create_stream.return_value.result = SimpleNamespace(tokens=words, timestamps=times)
            block = b"\x00\x01"*round(RATE*heard)
            return recognizer.decode(start, end, (0, block), lambda *_: False)
        self.assertFalse(decode(["暂"], [1.08], 0, 1.2, 1.62))
        self.assertEqual(recognizer.preview, "暂")
        result = decode(["正", "确"], [1.08, 1.5], 1.2, 2.4, 2.82)
        self.assertEqual([r[2] for r in result], ["正确"])
        self.assertFalse(decode(["正", "确"], [1.08, 1.5], 2.4, 3, 3))
        self.assertEqual(recognizer.preview, "")

    def test_file_import_second_look_uses_voiced_timestamps_only(self):
        r = ClassroomASR.__new__(ClassroomASR)
        r.quick, r.pending, r.last, r.boundary = True, [], None, 8.6
        draft = [(8.95, "那"),(9.15,"就"),(9.65,"直接"),(10.12,"点名"),(10.6,"结果")]
        better = draft[:-1]+[(10.6,"签到")]
        r._recognize = Mock(side_effect=[draft,better])
        out = r.decode(8.6,17.2,(5.95,b"\x00\x01"*RATE*12),lambda t, _: "签到" in t)
        self.assertEqual(out[0][2],"那就直接点名签到")
        self.assertAlmostEqual(r._recognize.call_args_list[1].args[1],7.95)
        self.assertEqual(r._recognize.call_count,2)

    def test_alert_check_precedes_silence(self):
        recognizer = ClassroomASR.__new__(ClassroomASR)
        recognizer.model = Mock()
        recognizer.last, recognizer.pending, recognizer.boundary = None, [], 0
        recognizer.model.create_stream.return_value.result = SimpleNamespace(
            tokens=["签","到"], timestamps=[.92,1.08])
        rows = recognizer.decode(0, 1.2, (0, b"\x00\x01"*25920), lambda text, t: text=="签到")
        self.assertEqual(rows[0][2], "签到")
