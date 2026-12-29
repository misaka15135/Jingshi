import unittest
from unittest.mock import patch
from demo_report import Demonstration, lesson


class DemoTests(unittest.TestCase):
    def setUp(self):
        clip, config, expected = lesson()
        self.assertTrue(clip.is_file())
        self.assertEqual(config["language"], "")
        self.clock = Demonstration(expected)
        self.clock.clocks = [(0, 50), (32.2, 82.2)]
        self.data = {"rows": [], "events": []}
        for i, (label, times, code) in enumerate([
            ("签到", [2.149], ""), ("签到", [5.707, 11.120], "7319"),
            ("点名回答", [14.673], ""), ("考试重点", [20.148], ""), ("提交期限", [29.588], "")
        ], 1):
            notices = []
            event = dict(id=i, label=label, start=times[0]-.5, end=times[-1]+.3,
                         notices=notices, mark_only=i == 1, trigger=times[0], evidence=i, code=code)
            if i > 1:
                for instant in times:
                    notices.append(dict(time=instant, evidence=i))
                    self.clock.notice(event, 51 + instant)
            self.data["events"].append(event)

    def test_only_painted_notices_count(self):
        result = self.clock.report(self.data)
        self.assertIn("仅标记", result)
        self.assertIn("5 项提醒均按时触发", result)
        self.assertIn("多余提醒     0 次", result)
        self.clock.popups.pop((2, 2))
        self.assertIn("未检测到", self.clock.report(self.data))

    def test_delayed_incorrect_and_interrupted(self):
        self.data["events"][1]["code"] = "7139"
        self.clock.popups[3, 1] = 68.673
        result = self.clock.report(self.data)
        self.assertIn("数字不一致", result)
        self.assertIn("4.00 秒 · 较慢", result)
        self.assertNotIn("均按时", result)
        self.clock.clocks = [(0, 50), (20., 70.)]
        self.assertIn("提前结束", self.clock.report(self.data))

    def test_pauses_excluded(self):
        with patch("demo_report.time.monotonic", side_effect=[70., 80.]):
            self.clock.set_paused(True)
            self.assertEqual(self.clock.adjusted(79), 70)
            self.clock.set_paused(False)
            self.assertEqual(self.clock.adjusted(82.5), 72.5)


if __name__ == "__main__":
    unittest.main()
