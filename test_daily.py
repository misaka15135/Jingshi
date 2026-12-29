"""Persistence, microphone isolation and fallback tests. No real audio devices."""
import json
import tempfile
import unittest
import wave
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

import engine
import models
import storage as store
from events import is_deadline, nearby_row
from media import RATE, write_pcm
from summaries import generate


class DailySessionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        sessions = patch.object(store, "SESSIONS", self.root / "会话")
        sessions.start()
        self.addCleanup(sessions.stop)
        self.focus = dict(title="双语课堂", names="张昊", language="zh", labels=["签到", "扫码", "提交期限"],
                          custom="", context="序列模型", terms=("CTC",), knowledge=False)
        self.config = dict(models.DEFAULTS, asr_mode="local", asr_path="", text_mode="rules")

    def recorded(self):
        folder, record = store.new_session("长课", "live")
        record.update(duration=22.5, rows=[
            {"id": 1, "start": 0., "end": 1.8, "text": "大家好"},
            {"id": 2, "start": 10., "end": 12., "text": "课程作业在周五截止"},
            {"id": 3, "start": 17., "end": 19., "text": "请大家在下课以前签到"}])
        store.atomic_text(folder/store.TRANSCRIPT, store.transcript(record["rows"]))
        write_pcm(folder/store.RECORDING, b"\x02\x00" * round(RATE * record["duration"]))
        store.write_json(folder/"session.json", record)
        return folder, record

    def test_interrupt_repairs_header_without_inventing_words(self):
        folder, record = self.recorded()
        with (folder / store.RECORDING).open("r+b") as file:
            file.seek(4)
            file.write(b"\0" * 4)
            file.seek(40)
            file.write(b"\0" * 4)
        recovered, errors = store.recover_interruptions()
        self.assertEqual(([folder], []), (recovered, errors))
        recovered = store.load_session(folder)
        self.assertTrue(recovered["interrupted"])
        self.assertEqual(recovered["rows"], record["rows"])
        self.assertEqual(recovered["duration"], record["duration"])
        with wave.open(str(folder/store.RECORDING), "rb") as audio:
            self.assertEqual(audio.getnframes(), round(RATE * record["duration"]))
        self.assertEqual(store.recover_interruptions(), ([], []))

    def test_export_scopes_keep_original_and_other_exports(self):
        folder, record = self.recorded()
        store.save_cue(folder, record, 10.)
        record["ended"] = datetime.now().astimezone().isoformat()
        store.write_json(folder / "session.json", record)
        for mode, count in [("clips", 1), ("text", 0), ("full", 2), ("text", 0)]:
            target, missing = store.export_session(folder, self.root, mode)
            self.assertFalse(missing)
            self.assertEqual(len(list(target.rglob("*.wav"))), count)
            self.assertTrue((target / "课堂字幕.srt").is_file())
            self.assertTrue((target / store.TRANSCRIPT).is_file())
            self.assertEqual((target / store.RECORDING).exists(), mode == "full")
        self.assertEqual(len(list(self.root.glob("*长课*"))), 4)
        self.assertTrue((folder / store.RECORDING).exists())

    def test_failed_export_is_not_published(self):
        folder, _ = self.recorded()
        with patch("storage.shutil.copy2", side_effect=OSError("模拟空间不足")):
            with self.assertRaises(OSError):
                store.export_session(folder, self.root, "full")
        self.assertEqual(list(self.root.iterdir()), [store.SESSIONS])
        self.assertTrue((folder / store.RECORDING).is_file())
        with self.assertRaises(ValueError):
            store.export_session(folder, self.root, "unexpected")

    def test_urgent_replay_includes_final_syllable_and_rolling_context(self):
        rows = [{"start": 8., "end": 11.}, {"start": 11.67, "end": 12.17},
                {"start": 12.9, "end": 13.3}]
        e = dict(label="签到", first=2, last=2, start=11.67, end=12.17, trigger=12.17)
        engine.pad_urgent_audio(e, rows, 21.)
        self.assertEqual((e["first"],e["last"]),(1,3))
        self.assertAlmostEqual(e["start"],10.42)
        self.assertAlmostEqual(e["end"],13.67)
        self.assertEqual(e["trigger"],12.17)
        engine.pad_urgent_audio(e, rows, 21.)
        self.assertAlmostEqual(e["start"],10.42)
        tail = dict(label="扫码",first=1,last=1,start=0.,end=.4,trigger=.4)
        engine.pad_urgent_audio(tail, rows[:1], .55)
        self.assertEqual((tail["start"],tail["end"]),(0.,.55))

    def test_external_delete_preserved(self):
        folder, _ = self.recorded()
        (folder/store.RECORDING).unlink()
        (folder/store.TRANSCRIPT).unlink()
        store.recover_interruptions()
        self.assertFalse((folder/store.RECORDING).exists())
        self.assertFalse((folder/store.TRANSCRIPT).exists())
        self.assertEqual(store.load_session(folder)["rows"], [])

    def test_bookmarks_limits_summary_and_export(self):
        folder, record = self.recorded()
        event = store.save_cue(folder, record, 10.)
        self.assertEqual((event["start"],event["end"],event["evidence"]), (2.,18.,2))
        part = store.segment_path(folder, event)
        with wave.open(str(part/store.SEGMENT_FILES["audio"]), "rb") as file:
            self.assertEqual(file.getnframes(), RATE * 16)
        self.assertFalse((part/store.SEGMENT_FILES["summary"]).exists())
        self.assertFalse((folder/store.SUMMARY).exists())
        record["ended"] = datetime.now().astimezone().isoformat()
        store.write_json(folder/"session.json", record)
        with patch("summaries.TextModel", side_effect=AssertionError):
            self.assertEqual(generate(folder, record, self.config, None, lambda *_: None), [])
        output, missing = store.export_session(folder, self.root)
        self.assertFalse(missing)
        digest = (output/store.SUMMARY).read_text("utf8")
        self.assertIn("周五", digest)
        self.assertIn("本地原文摘录", digest)
        self.assertEqual(store.save_cue(folder,record,-20)["start"], 0)
        self.assertEqual(store.save_cue(folder,record,200)["end"], 22.5)

    def test_cleanup_and_malformed_records(self):
        folder, record = self.recorded()
        record["ended"] = "2003-01-01T01:30:00"
        store.write_json(folder/"session.json", record)
        for days in (0,-1,True,"7",None):
            store.cleanup(days)
            self.assertTrue(folder.exists())
        store.cleanup(7, excluded={folder})
        self.assertTrue(folder.exists())
        store.cleanup(7)
        self.assertFalse(folder.exists())
        other, record = self.recorded()
        record["duration"] = "NaN"
        store.write_json(other/"session.json",record)
        self.assertEqual(store.history(), [])

    def test_bad_highlight_or_notice_is_isolated(self):
        folder, record = self.recorded()
        event = store.save_cue(folder, record, 10.)
        event.update(notices=[None, {"evidence": 2, "time": "ten"}], slide=[7], kind=5)
        record["events"].extend([event | {"start": False}, event | {"trigger": float("nan")}, {}])
        store.write_json(folder/"session.json", record)
        checked = store.load_session(folder)
        self.assertEqual(len(checked["events"]), 1)
        self.assertEqual(checked["events"][0]["notices"], [])
        self.assertNotIn("slide", checked["events"][0])
        self.assertEqual(len(checked["rows"]), 3)

    def test_history_cache_sees_external_deletions(self):
        folder, record = self.recorded()
        index = store.HistoryIndex()
        with patch("storage.load_session", wraps=store.load_session) as load:
            self.assertIn("签到", index.scan()[0][1]["search"])
            self.assertIn("签到", index.scan()[0][1]["search"])
            self.assertEqual(load.call_count, 1)
            (folder/store.TRANSCRIPT).unlink()
            self.assertNotIn("签到", index.scan()[0][1]["search"])
            self.assertEqual(load.call_count, 2)
            store.delete_session(folder)
            self.assertEqual(index.scan(), [])
            self.assertEqual(index.cache, {})

    def test_subtitles_have_nonoverlapping_numeric_cues(self):
        rows = [{"start": 3599.8, "end": 3600.2, "text": "CTC\n与 ASR"},
                {"start": 3600., "end": 3601.1, "text": "签到码 0075"}]
        srt = store.subtitles(rows)
        self.assertIn("00:59:59,800 --> 01:00:00,000\nCTC 与 ASR", srt)
        self.assertIn("01:00:00,000 --> 01:00:01,100\n签到码 0075", srt)
        folder, _ = self.recorded()
        dest, _ = store.export_session(folder, self.root)
        self.assertIn("签到", (dest/"课堂字幕.srt").read_text("utf8"))

    def test_invalid_settings_do_not_enable_automatic_cleanup(self):
        path = self.root/"settings.json"
        with patch.object(models, "SETTINGS_FILE", path):
            for v in ([], None, {"cleanup_days":-30}, {"cleanup_days":True}, {"cleanup_days":"1"}):
                path.write_text(json.dumps(v), "utf8")
                self.assertEqual(models.load_settings()["cleanup_days"],0)

    def test_mic_recording_stops_and_drains_written_frames(self):
        self.focus.update(microphone=True, device="虚拟课堂")
        s = engine.Session(self.config, self.focus, "live", "", models.Transcriber())
        def source(stop, microphone, device):
            self.assertTrue(microphone)
            self.assertEqual(device,"虚拟课堂")
            self.assertFalse(stop.is_set())
            for _ in range(51):
                yield b"\x00\x10" * (RATE//10)
            s.end()
        class Fake:
            acoustic, fallback, preview = True, None, ""
            def decode(self, start, end, pcm, ready):
                self.last = end
                return [(0., .7, "请大家签到")] if start==0 else []
        decoder=Fake()
        with patch("engine.desktop_audio", source), patch("engine.ClassroomASR", return_value=decoder):
            s.bookmark(2.)
            s.run()
        self.assertFalse(s.capture_thread.is_alive())
        self.assertFalse(s.record.get("error"), s.record)
        self.assertEqual(s.record["input"], "microphone")
        self.assertAlmostEqual(s.elapsed, 5.1)
        self.assertAlmostEqual(decoder.last, 5.1)
        self.assertEqual({e["label"] for e in s.events}, {"签到", "手动标记"})
        self.assertEqual(len(store.load_session(s.folder)["events"]),2)

    def test_offline_quick_and_english_without_whisper(self):
        path=self.root/"local.wav"
        write_pcm(path, b"\x00\x10"*RATE*2)
        for lang in ("en","zh",None):
            self.focus["language"]=lang
            s=engine.Session(self.config,self.focus,"quick",str(path),models.Transcriber())
            with patch("engine.ClassroomASR") as recognize:
                recognize.return_value.decode.return_value=[(.1,1.9,"Please sign in")]
                recognize.return_value.preview=""
                recognize.return_value.fallback=None
                s.run()
            self.assertFalse(s.record.get("error"),s.record)
            self.assertEqual(s.record["stream_model"],"SenseVoice")
            self.assertFalse(s.long_form)
            self.assertEqual(s.rows[0]["text"],"Please sign in")

    def test_negative_context_and_ctc_overlap(self):
        self.assertFalse(is_deadline("音频的截止"))
        self.assertFalse(is_deadline("due to its length"))
        self.assertTrue(is_deadline("周五前提交实验报告"))
        self.assertTrue(is_deadline("is due on Friday"))
        self.assertTrue(is_deadline("周五截止","作业"))
        previous={"end":3.28}
        self.assertIs(nearby_row({"start":3.15},[previous]),previous)
        self.assertIsNone(nearby_row({"start":1.},[previous]))


if __name__=="__main__":
    unittest.main()
