import html
import re
import sys
import threading
import time
from datetime import datetime
from pathlib import Path

from PySide6.QtCore import Qt, QTimer, QUrl, QObject, Signal, QLockFile
from PySide6.QtGui import QDesktopServices, QFont, QFontDatabase, QKeySequence, QShortcut
from PySide6.QtMultimedia import QAudioOutput, QMediaPlayer
from PySide6.QtMultimediaWidgets import QVideoWidget
from PySide6.QtWidgets import (
    QApplication, QCheckBox, QComboBox, QDialog, QFileDialog, QFormLayout, QFrame, QGridLayout,
    QHBoxLayout, QLabel, QLineEdit, QListWidget, QListWidgetItem, QMainWindow, QMessageBox,
    QPlainTextEdit, QPushButton, QScrollArea, QSpinBox, QSplitter, QStackedWidget,
    QTextBrowser, QVBoxLayout, QWidget, QSystemTrayIcon, QMenu, QSlider, QProgressBar,
)

from desk_widgets import app_icon, Activity
from media import microphone_devices
from engine import Session
from terms import COURSES, session_terms
from lecture import Slides, read_deck
from events import LABELS
from models import Transcriber, load_settings, save_settings
from storage import (ROOT, RECORDING, TRANSCRIPT, SUMMARY, SEGMENT_FILES, cleanup,
                     delete_session, export_session, HistoryIndex, load_session, segment_path, timestamp)
from storage import REVIEW, original_folder, recording_path, recover_interruptions, read_json, write_json, save_cue
from review import review_session
from demo_report import Demonstration, REPORT, lesson
from storage import atomic_text
from summaries import generate


def label(text, style="", wrap=False):
    widget = QLabel(text)
    widget.setTextFormat(Qt.TextFormat.PlainText)
    widget.setObjectName(style)
    widget.setWordWrap(wrap)
    return widget


def button(text, callback, style=""):
    widget = QPushButton(text)
    widget.setObjectName(style)
    widget.clicked.connect(callback)
    return widget


def layout(widget, margin=0, gap=10, horizontal=False):
    result = QHBoxLayout(widget) if horizontal else QVBoxLayout(widget)
    result.setContentsMargins(margin, margin, margin, margin)
    result.setSpacing(gap)
    return result


def frame(style):
    widget = QFrame()
    widget.setObjectName(style)
    return widget


def options(choices):
    widget = QComboBox()
    for text, value in choices:
        widget.addItem(text, value)
    return widget


def scroll_body():
    scroll = QScrollArea()
    scroll.setWidgetResizable(True)
    body = QWidget()
    body.setObjectName("ScrollBody")
    scroll.setWidget(body)
    return scroll, layout(body, 2, 8)


def clear(box):
    while box.count():
        item = box.takeAt(0)
        if item.widget():
            item.widget().hide()
            item.widget().deleteLater()


def event_title(event):
    if event.get("kind"):
        return event["kind"]
    if event.get("topic"):
        return event["topic"]
    if event["certainty"] == "confirmed":
        return event["label"]
    return "疑似点名" if event["label"] == "点名回答" else "疑似" + event["label"]


class Alert(QWidget):
    painted_notice = Signal(dict, float)

    def __init__(self, owner, title, text, callback):
        super().__init__(None, Qt.WindowType.Tool | Qt.WindowType.FramelessWindowHint
                         | Qt.WindowType.WindowStaysOnTopHint | Qt.WindowType.WindowDoesNotAcceptFocus)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating)
        self.setAttribute(Qt.WidgetAttribute.WA_QuitOnClose, False)
        self.pending_notice = None
        self.setObjectName("Alert")
        self.setStyleSheet("QWidget#Alert { background: white; border: 1px solid #c4dbd5;"
                           " border-top: 4px solid #007b6e; }")
        self.setFixedWidth(370)
        box = layout(self, 13)
        header = QHBoxLayout()
        self.title = label(title, "Signal")
        header.addWidget(self.title)
        header.addStretch()
        close = button("×", self.hide)
        close.setAccessibleName("关闭提醒")
        header.addWidget(close)
        box.addLayout(header)
        self.body = label(text, wrap=True)
        self.body.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        box.addWidget(self.body)
        box.addWidget(button("立即查看上下文", callback), 0, Qt.AlignmentFlag.AlignLeft)

    def paintEvent(self, event):
        super().paintEvent(event)
        if self.pending_notice is not None:
            notice, self.pending_notice = self.pending_notice, None
            self.painted_notice.emit(notice, time.monotonic())


class ReviewDialog(QDialog):
    """A modal view keeps deletion, retention and live recording away from this job."""
    progress = Signal(int)
    finished_work = Signal(object, str)

    def __init__(self, owner, folder):
        super().__init__(owner)
        self.setWindowTitle("离线精校")
        self.setMinimumWidth(390)
        self.cancelled = threading.Event()
        self.folder, self.output, self.problem = folder, None, ""
        self.state = label("正在准备离线模型…", "Section")
        self.bar = QProgressBar()
        self.bar.setRange(0, 100)
        self.bar.setValue(0)
        self.cancel = button("取消精校", self.reject)
        box = layout(self, 24, 15)
        box.addWidget(self.state)
        box.addWidget(self.bar)
        box.addWidget(label("精校只读取本机原声。取消后保留录音、初稿和原有重点。", "Muted", True))
        box.addWidget(self.cancel, 0, Qt.AlignmentFlag.AlignRight)
        self.progress.connect(self.update_progress)
        self.finished_work.connect(self.done_work)

    def update_progress(self, value):
        self.bar.setValue(value)
        if not self.cancelled.is_set():
            self.state.setText("正在整理重点片段…" if value >= 94 else
                               "正在精校转写…" if value else "正在准备离线模型…")

    def reject(self):
        self.cancelled.set()
        self.state.setText("正在取消，请稍候…")
        self.cancel.setEnabled(False)

    def run(self):
        def work():
            try:
                output = review_session(self.folder, self.cancelled.is_set, self.progress.emit)
                self.finished_work.emit(output, "")
            except Exception as exc:
                self.finished_work.emit(None, str(exc))
        threading.Thread(target=work, daemon=True, name="jingshi-review").start()
        self.exec()

    def done_work(self, output, problem):
        self.output, self.problem = output, problem
        self.accept()


class ExportDialog(QDialog):
    completed = Signal(object, list, str)

    def __init__(self, owner, folder):
        super().__init__(owner)
        self.folder = folder
        self.setWindowTitle("导出资料")
        self.setMinimumWidth(404)
        self.busy = False
        self.scope = options([("只附重点原声", "clips"), ("只导出文字", "text"),
                              ("附上完整录音及重点原声", "full")])
        self.hint = label("包含当前版本的转写、字幕、重点和已有总结。\n分享前请核对原文中的个人信息。", "Muted", True)
        self.choose = button("选择保存位置", self.prepare, "Primary")
        box = layout(self, 22, 14)
        box.addWidget(label("导出内容", "Section"))
        box.addWidget(self.hint)
        box.addWidget(self.scope)
        self.bar = QProgressBar()
        self.bar.setRange(0, 0)
        box.addWidget(self.bar)
        self.bar.hide()
        actions = QHBoxLayout()
        actions.addStretch()
        self.cancel = button("取消", self.reject)
        actions.addWidget(self.cancel)
        actions.addWidget(self.choose)
        box.addLayout(actions)
        self.completed.connect(self.finish)

    def reject(self):
        if not self.busy:
            super().reject()

    def prepare(self):
        chosen = QFileDialog.getExistingDirectory(self, "选择导出位置")
        if not chosen:
            return
        self.write(Path(chosen))

    def write(self, destination):
        if self.busy:
            return
        scope = self.scope.currentData()
        self.busy = True
        self.hint.setText("正在导出，请等待资料保存完成。")
        self.bar.show()
        for widget in self.scope, self.cancel, self.choose:
            widget.setEnabled(False)

        def copy():
            try:
                target, missing = export_session(self.folder, destination, scope)
            except Exception as exc:
                self.completed.emit(None, [], str(exc))
            else:
                self.completed.emit(target, missing, "")

        threading.Thread(target=copy, name="jingshi-export", daemon=True).start()

    def finish(self, target, missing, error):
        self.busy = False
        if error or target is None:
            self.reject()
            self.parent().warn(f"未能导出资料。{error}")
            return
        self.accept()
        message = f"已导出至\n{target}"
        if missing:
            message += "\n\n未能复制以下文件\n" + "\n".join(missing[:12])
        QMessageBox.information(self.parent(), "导出资料", message)


class SummarySignals(QObject):
    completed = Signal(object, object, str)
    segment = Signal(object, dict, str)


class Window(QMainWindow):
    notice_presented = Signal(dict, float)
    session_saved = Signal(object, dict)

    def __init__(self):
        super().__init__()
        self.setWindowTitle("精拾")
        self.resize(1240, 870)
        self.setWindowIcon(app_icon())
        self.tray = None
        self.profiles = read_json(ROOT / "课程预设.json", {})
        if not isinstance(self.profiles, dict):
            self.profiles = {}
        self.setMinimumSize(880, 620)
        self.config = load_settings()
        self.transcriber = Transcriber()
        self.session = None
        self.folder = None
        self.record = None
        self.history_index = HistoryIndex()
        self.summaries = {}
        self.alerts = {}
        self.line_widgets = {}
        self.row_text = {}
        self.window_rows = 108
        self.row_data, self.row_ids = {}, []
        self.offset = 0
        self.focus_widgets = {}
        self.events = {}
        self.follow = True
        self.selected_row = None
        self.rebuilding = False
        self.clip_end = None
        self.seek_at_load = None
        self.sim_fallback = False
        self.summary_signals = SummarySignals(self)
        self.summary_signals.completed.connect(self.summary_finished)
        self.summary_signals.segment.connect(self.segment_finished)
        self.demo = None
        self.notice_presented.connect(self.demo_notice)
        self.player = QMediaPlayer(self)
        self.audio = QAudioOutput(self)
        self.player.setAudioOutput(self.audio)
        self.player.positionChanged.connect(self.playback_position)
        self.player.mediaStatusChanged.connect(self.media_status)
        self.player.errorOccurred.connect(self.playback_error)
        self.build()
        self.refresh_history(run_cleanup=True)
        self.timer = QTimer(self)
        self.timer.setInterval(60_000)
        self.timer.timeout.connect(lambda: self.refresh_history(run_cleanup=True))
        self.timer.start()
        self.meter_timer = QTimer(self)
        self.meter_timer.timeout.connect(self.refresh_meter)
        self.meter_timer.start(180)
        if QSystemTrayIcon.isSystemTrayAvailable() and QApplication.platformName() != "offscreen":
            self.tray = QSystemTrayIcon(self.windowIcon(), self)
            self.tray.setToolTip("精拾")
            menu = QMenu(self)
            menu.addAction("打开精拾", self.restore_window)
            menu.addAction("结束当前会话", self.stop_session)
            menu.addSeparator()
            menu.addAction("退出精拾", self.close)
            self.tray.setContextMenu(menu)
            self.tray.activated.connect(lambda reason: self.restore_window()
                                        if reason in (QSystemTrayIcon.ActivationReason.Trigger,
                                                      QSystemTrayIcon.ActivationReason.DoubleClick) else None)
            self.tray.show()

    def restore_window(self):
        if self.session:
            self.show_active()
        self.showNormal()
        self.raise_()
        self.activateWindow()

    def build(self):
        root = QWidget()
        self.setCentralWidget(root)
        shell = layout(root, horizontal=True, gap=0)
        side = QWidget()
        side.setObjectName("Sidebar")
        side.setFixedWidth(230)
        sidebar = layout(side, 18, 12)
        name = QHBoxLayout()
        mark = label("")
        mark.setPixmap(self.windowIcon().pixmap(40, 40))
        mark.setAlignment(Qt.AlignmentFlag.AlignCenter)
        mark.setFixedSize(40, 40)
        name.addWidget(mark)
        name.addWidget(label("精拾", "Brand"))
        name.addStretch()
        sidebar.addLayout(name)
        self.new_button = button("＋ 新建会话", self.new_page, "Primary")
        sidebar.addWidget(self.new_button)
        self.current_button = button("返回正在进行的会话", self.show_active)
        self.current_button.hide()
        sidebar.addWidget(self.current_button)
        history_header = QHBoxLayout()
        history_header.addWidget(label("会话历史", "Muted"))
        history_header.addStretch()
        refresh = button("刷新", lambda: self.refresh_history())
        history_header.addWidget(refresh)
        sidebar.addLayout(history_header)
        self.filter_text = QLineEdit()
        self.filter_text.setPlaceholderText("搜索标题或原文")
        self.filter_text.setClearButtonEnabled(True)
        self.filter_text.textChanged.connect(self.filter_history)
        sidebar.addWidget(self.filter_text)
        self.history = QListWidget()
        self.history.itemClicked.connect(self.open_history)
        sidebar.addWidget(self.history, 1)
        sidebar.addWidget(button("模型与存储设置", self.settings))
        sidebar.addWidget(label("精拾  2.0.1  ·  本机历史", "Muted"))
        shell.addWidget(side)
        self.pages = QStackedWidget()
        self.pages.setObjectName("Workspace")
        shell.addWidget(self.pages, 1)
        self.build_start()
        self.build_session()

    def build_start(self):
        scroll, outer = scroll_body()
        outer.setContentsMargins(30, 22, 30, 20)
        outer.setSpacing(16)
        action = QHBoxLayout()
        self.start_button = button("开始处理视频", self.start_session, "Primary")
        self.start_button.setMinimumWidth(164)
        action.addWidget(label("新建会话", "Title"))
        action.addStretch()
        self.try_sample = button("试用 32 秒", self.try_lesson)
        action.addWidget(self.try_sample)
        action.addWidget(button("保存课程预设", self.save_profile))
        action.addWidget(self.start_button)
        outer.addLayout(action)
        form_panel = frame("Composer")
        form_panel.setMaximumWidth(1100)
        box = layout(form_panel, 18, 10)
        box.addWidget(label("识别设置", "Heading"))
        source_line = QHBoxLayout()
        self.mode = options([("电脑声音 · 线上会议", "live"), ("麦克风 · 线下课堂", "mic"),
                             ("导入音视频 · 快速总结", "quick"), ("导入音视频 · 模拟参会", "simulate")])
        self.device = options([("系统默认麦克风", "")])
        self.device.setMaximumWidth(285)
        self.refresh_device = button("刷新设备", self.list_inputs)
        self.source = None
        self.mode.currentIndexChanged.connect(self.update_source)
        self.source_button = button("选择媒体文件", self.choose_source)
        source_line.addWidget(self.mode)
        source_line.addWidget(self.source_button)
        source_line.addWidget(self.device)
        source_line.addWidget(self.refresh_device)

        box.addLayout(source_line)
        self.media_label = label("尚未选择文件", "Muted", True)
        source_line.addWidget(self.media_label, 1)
        fields = QGridLayout()
        fields.setHorizontalSpacing(12)
        fields.addWidget(label("课程名或会议主题"), 0, 0)
        fields.addWidget(label("主要语言"), 0, 1)
        self.course = QComboBox()
        self.course.setEditable(True)
        self.course.addItems(list(dict.fromkeys([*self.profiles, *COURSES])))
        self.course.activated.connect(self.use_profile)
        self.course.setCurrentIndex(-1)
        self.course.setInsertPolicy(QComboBox.InsertPolicy.NoInsert)
        self.course.setSizeAdjustPolicy(QComboBox.SizeAdjustPolicy.AdjustToMinimumContentsLengthWithIcon)
        self.title = self.course.lineEdit()
        self.title.setPlaceholderText("选择课程，或直接输入课程名、会议主题")
        self.language = options([("自动识别中英文", ""), ("中文为主（含英文术语）", "zh"), ("英语为主", "en")])
        fields.addWidget(self.course, 1, 0)
        fields.addWidget(self.language, 1, 1)
        fields.setColumnStretch(0, 2)
        fields.setColumnStretch(1, 1)
        box.addLayout(fields)
        self.context = QLineEdit()
        self.context.setPlaceholderText("补充本节术语或背景，例如 HuBERT、预加重、声学特征（选填）")
        self.hint_preview = label("", "Hints", True)
        box.addWidget(self.hint_preview)
        box.addWidget(self.context)
        study = QHBoxLayout()
        self.knowledge = QCheckBox("标记课堂知识点（不弹窗）")
        self.deck = None
        self.deck_button = button("关联 PPTX 课件", self.choose_deck)
        self.deck_name = label("", "Muted", True)
        study.addWidget(self.knowledge)
        study.addWidget(self.deck_name, 1)
        study.addWidget(self.deck_button)
        box.addLayout(study)
        outer.addWidget(form_panel)
        focus_panel = frame("Composer")
        focus_panel.setMaximumWidth(1100)
        focus = layout(focus_panel, 19, 13)
        focus.addWidget(label("关注事项", "Heading"))
        row = QHBoxLayout()
        self.checks = {}
        for index, name in enumerate(LABELS):
            check = QCheckBox(name)
            check.setChecked(index < 4)
            self.checks[name] = check
            row.addWidget(check)
        row.addStretch()
        focus.addLayout(row)
        self.names = QLineEdit()
        self.names.setPlaceholderText("例如 张昊，Hao（选填，用逗号分隔）")
        focus.addWidget(label("本人姓名或昵称"))
        focus.addWidget(self.names)
        self.custom = QPlainTextEdit()
        self.custom.setPlaceholderText("例如 提醒我作业截止时间，或输入希望捕捉的关键词")
        self.custom.setFixedHeight(67)
        focus.addWidget(label("补充关注"))
        focus.addWidget(self.custom)
        outer.addWidget(focus_panel)
        outer.addStretch()
        self.source = None
        self.setup_note = label("", "Muted", True)
        outer.insertWidget(3, self.setup_note)
        self.title.textChanged.connect(self.refresh_terms)
        self.context.textChanged.connect(self.refresh_terms)
        self.refresh_terms()
        self.update_source()
        self.pages.addWidget(scroll)

    def build_session(self):
        page = QWidget()
        box = layout(page, 22, 13)
        title_row = QHBoxLayout()
        self.session_title = label("", "Title")
        title_row.addWidget(self.session_title, 1)
        self.context_button = button("立即查看上下文", lambda: self.jump_to(self.selected_row or self.latest(), reveal=True))
        title_row.addWidget(self.context_button)
        self.pin_button = button("标记此处", self.mark_now)
        title_row.addWidget(self.pin_button)
        self.background = button("后台运行", self.send_to_background)
        title_row.addWidget(self.background)
        self.stop_button = button("结束会话", self.stop_session, "Danger")
        title_row.addWidget(self.stop_button)
        box.addLayout(title_row)
        status_row = QHBoxLayout()
        self.status = label("", "Signal", True)
        self.meter = Activity()
        status_row.addWidget(self.meter)
        status_row.addWidget(self.status, 1)
        status_row.addStretch()
        self.review_button = button("离线精校", self.review_transcript)
        self.demo_button = button("演示报告", lambda: self.show_text("这台电脑的演示结果", self.folder / REPORT))
        self.folder_button = button("打开文件夹", self.open_folder)
        self.export_button = button("导出资料", self.export)
        self.delete_button = button("删除会话", self.delete_current, "Danger")
        for control in (self.demo_button, self.review_button, self.folder_button, self.export_button, self.delete_button):
            status_row.addWidget(control)
        box.addLayout(status_row)
        self.video = QVideoWidget()
        self.video.setFixedHeight(175)
        self.video.hide()
        self.player.setVideoOutput(self.video)
        box.addWidget(self.video)
        split = QSplitter()
        transcript_panel = frame("Panel")
        text_box = layout(transcript_panel, 14, 9)
        line = QHBoxLayout()
        line.addWidget(label("转写时间线", "Heading"))
        line.addStretch()
        self.follow_button = button("回到实时", self.resume)
        line.addWidget(self.follow_button)
        text_box.addLayout(line)
        finder = QHBoxLayout()
        self.search = QLineEdit()
        self.search.setClearButtonEnabled(True)
        self.search.setPlaceholderText("在转写中查找  ·  Ctrl+F")
        self.matches = []
        self.match_index = -1
        self.search_key = QShortcut(QKeySequence.StandardKey.Find, page)
        self.search_key.activated.connect(self.search.setFocus)
        self.search.textChanged.connect(self.search_rows)
        self.search.returnPressed.connect(lambda: self.step_match(1))
        self.search_count = label("", "Muted")
        finder.addWidget(self.search, 1)
        finder.addWidget(self.search_count)
        finder.addWidget(button("上一条", lambda: self.step_match(-1)))
        finder.addWidget(button("下一条", lambda: self.step_match(1)))
        text_box.addLayout(finder)
        self.timeline, self.lines = scroll_body()
        self.timeline.verticalScrollBar().valueChanged.connect(self.scrolled)
        text_box.addWidget(self.timeline, 1)
        self.paging = QWidget()
        choices = layout(self.paging, 0, 6, horizontal=True)
        self.before_rows = button("更早", lambda: self.page_rows(-1))
        self.after_rows = button("更晚", lambda: self.page_rows(1))
        self.range_rows = label("", "Muted")
        choices.addWidget(self.before_rows)
        choices.addStretch()
        choices.addWidget(self.range_rows)
        choices.addStretch()
        choices.addWidget(self.after_rows)
        text_box.addWidget(self.paging)
        split.addWidget(transcript_panel)
        focus_panel = frame("Panel")
        focus_box = layout(focus_panel, 14, 9)
        focus_head = QHBoxLayout()
        focus_head.addWidget(label("关注重点", "Heading"), 1)
        self.generate_button = button("生成整场总结", lambda: self.summarize(None), "Primary")
        focus_head.addWidget(self.generate_button)
        focus_box.addLayout(focus_head)
        self.focus_scroll, self.focus_box = scroll_body()
        focus_box.addWidget(self.focus_scroll, 1)
        self.summary_button = button("查看整场总结", self.show_summary)
        focus_box.addWidget(self.summary_button)
        split.addWidget(focus_panel)
        split.setSizes([660, 350])
        split.setChildrenCollapsible(False)
        box.addWidget(split, 1)
        player_controls = QHBoxLayout()
        self.play_button = button("播放 / 暂停", self.toggle_playback)
        self.timer_label = label("00:00", "Timestamp")
        player_controls.addWidget(self.play_button)
        player_controls.addWidget(self.timer_label)
        self.position = QSlider(Qt.Orientation.Horizontal)
        self.position.setAccessibleName("播放位置")
        self.position.sliderReleased.connect(lambda: self.replay(self.position.value()/1000))
        self.position.sliderMoved.connect(lambda value: self.timer_label.setText(timestamp(value/1000)))
        player_controls.addWidget(self.position, 1)
        self.duration_label = label("", "Muted")
        player_controls.addWidget(self.duration_label)
        self.pause_mic = button("暂停录音", self.toggle_recording)
        player_controls.addWidget(self.pause_mic)
        self.replay_button = button("从头回听", lambda: self.replay(0))
        player_controls.addWidget(self.replay_button)
        box.addLayout(player_controls)
        self.pages.addWidget(page)

    def update_source(self):
        mode = self.mode.currentData()
        self.source_button.setVisible(mode in ("quick", "simulate"))
        self.device.setVisible(mode == "mic")
        self.refresh_device.setVisible(mode == "mic")
        if mode == "mic" and self.device.count() == 1:
            self.list_inputs()
        self.media_label.setText("仅采集 Windows 默认播放设备" if mode == "live" else
                                 "仅采集所选麦克风" if mode == "mic" else
                                 self.source.name if self.source else "尚未选择文件")
        self.start_button.setText({"live": "开始监听", "mic": "开始录音", "quick": "开始转写",
                                   "simulate": "开始模拟参会"}[mode])
        info = "本机录音与转写" if self.config["asr_mode"] == "local" else "音频将发送至已配置的云端转写服务"
        if self.config["text_mode"] == "cloud":
            info += " · 转写将发送至云端分析"
        self.setup_note.setText(info + "。请在获得录音许可后开始。")

    def list_inputs(self):
        prior = self.device.currentData()
        self.device.clear()
        self.device.addItem("系统默认麦克风", "")
        try:
            for name in microphone_devices():
                self.device.addItem(name, name)
        except Exception as error:
            self.warn(f"无法读取录音设备：{error}")
        self.device.setCurrentIndex(max(0, self.device.findData(prior)))

    def save_profile(self):
        name = self.title.text().strip()
        if not name:
            self.warn("请先填写课程名或会议主题")
            return
        self.profiles[name] = {"language": self.language.currentData(), "context": self.context.text(),
                               "labels": [key for key, check in self.checks.items() if check.isChecked()],
                               "names": self.names.text(), "custom": self.custom.toPlainText(),
                               "knowledge": self.knowledge.isChecked()}
        try:
            write_json(ROOT / "课程预设.json", self.profiles)
        except OSError as error:
            self.warn(f"预设未保存：{error}")
            return
        if self.course.findText(name) < 0:
            self.course.addItem(name)
        self.setup_note.setText(f"已保存「{name}」的语言、术语、姓名和关注设置。音源和课件需另选。")

    def use_profile(self, index):
        saved = self.profiles.get(self.course.itemText(index))
        if not isinstance(saved, dict):
            return
        self.language.setCurrentIndex(max(0, self.language.findData(saved.get("language", ""))))
        self.context.setText(saved.get("context", ""))
        self.knowledge.setChecked(bool(saved.get("knowledge")))
        self.names.setText(saved.get("names", ""))
        self.custom.setPlainText(saved.get("custom", ""))
        for key, check in self.checks.items():
            check.setChecked(key in saved.get("labels", []))
        self.update_source()

    def send_to_background(self):
        if self.tray and self.tray.isVisible():
            self.hide()
        else:
            self.showMinimized()

    def refresh_meter(self):
        s = self.session
        if not s or s.mode != "live" or self.folder != s.folder:
            return
        self.meter.push(s.level)
        self.timer_label.setText(timestamp(s.elapsed))
        if s.stop.is_set() or not s.elapsed or s.record.get("error"):
            return
        lag = max(0., s.elapsed - s.decoded_until)
        if s.paused.is_set():
            detail = "录音已暂停"
        elif s.elapsed - s.last_signal > 12:
            detail = "持续无声音，请检查音源"
        elif lag > 5 and s.elapsed - s.last_signal < 3:
            detail = f"录音已保存 · 转写落后约 {int(lag)} 秒"
        else:
            detail = "麦克风录音中" if s.mic else "正在监听电脑声音"
        self.status.setText(detail)

    def toggle_recording(self):
        if self.session and self.session.mode == "live" and not self.session.stop.is_set():
            pause = not self.session.paused.is_set()
            self.session.pause_recording(pause)
            self.pause_mic.setText("继续录音" if pause else "暂停录音")
            if self.tray:
                self.tray.setToolTip("精拾 · " + ("已暂停" if pause else "录音中"))

    def mark_now(self):
        if self.is_active_view():
            self.session.bookmark()
            self.pin_button.setText("已标记")
            QTimer.singleShot(1400, lambda: self.pin_button.setText("标记此处"))
        elif self.folder and not self.session:
            if self.folder in self.summaries:
                self.warn("请等待总结完成后再添加标记")
                return
            try:
                record = load_session(self.folder)
                if not record:
                    raise ValueError("此会话已经不可用")
                event = save_cue(self.folder, record, self.player.position()/1000)
                write_json(self.folder / "session.json", record)
                self.record = record
                self.add_event(event)
                self.status.setText("已标记 " + timestamp(event["trigger"]))
            except (OSError, ValueError) as exc:
                self.warn(f"标记未保存：{exc}")

    def search_rows(self):
        query = self.search.text().strip().casefold()
        self.matches = [i for i, text in self.row_text.items() if query in text.casefold()] if query else []
        self.match_index = -1
        self.search_count.setText("未找到" if query and not self.matches else "")
        if self.matches:
            self.step_match(1)

    def step_match(self, step):
        if self.matches:
            self.match_index = (self.match_index + step) % len(self.matches)
            self.search_count.setText(f"{self.match_index + 1}/{len(self.matches)}")
            self.jump_to(self.matches[self.match_index])

    def filter_history(self):
        key = self.filter_text.text().strip().casefold()
        for i in range(self.history.count()):
            item = self.history.item(i)
            item.setHidden(bool(key) and key not in (item.data(Qt.ItemDataRole.UserRole + 1) or ""))

    def refresh_terms(self):
        terms = session_terms(self.title.text(), self.context.text(), self.deck)
        self.hint_preview.setToolTip("、".join(terms))
        if terms:
            preview = "  ·  ".join(terms[:8])
            suffix = f"  等 {len(terms)} 项" if len(terms) > 8 else ""
            self.hint_preview.setText("术语提示    " + preview + suffix)
        else:
            self.hint_preview.setText("术语提示    选择课程或关联课件后，在这里预览推荐词。")

    def choose_deck(self):
        if self.deck is not None:
            self.deck = None
            self.refresh_terms()
            self.deck_name.clear()
            self.deck_name.setToolTip("")
            self.deck_button.setText("关联 PPTX 课件")
            return
        path, _ = QFileDialog.getOpenFileName(self, "选择本地课件", "", "PowerPoint (*.pptx)")
        if not path:
            return
        try:
            self.deck = Slides(read_deck(path), path)
        except Exception as exc:
            self.warn(f"无法读取课件：{exc}")
            return
        self.refresh_terms()
        self.deck_button.setText("移除课件")
        self.deck_name.setText(f"{Path(path).name} · {len(self.deck.terms)} 个候选术语")
        self.deck_name.setToolTip("、".join(self.deck.terms))
        self.knowledge.setChecked(True)

    def choose_source(self):
        path, _ = QFileDialog.getOpenFileName(
            self, "选择媒体文件", "", "媒体文件 (*.mp4 *.mkv *.mov *.webm *.avi *.m4v *.wav *.mp3 *.m4a *.flac *.aac);;所有文件 (*)")
        if path:
            self.source = Path(path)
            self.update_source()

    def new_page(self):
        self.pages.setCurrentIndex(0)

    def start_session(self):
        if self.session:
            self.show_active()
            return
        mic = self.mode.currentData() == "mic"
        mode = "live" if mic else self.mode.currentData()
        if mode != "live" and self.source is None:
            self.choose_source()
            if self.source is None:
                return
        name = self.title.text().strip() or (self.source.stem if mode != "live" else "线下录音" if mic else "电脑声音会话")
        focus = {"microphone": mic, "device": self.device.currentData() if mic else "",
                 "knowledge": self.knowledge.isChecked(), "deck": self.deck,
                 "terms": session_terms(self.title.text(), self.context.text(), self.deck),
                 "title": name, "context": " · ".join(filter(None, (self.title.text().strip(), self.context.text().strip()))),
                 "language": self.language.currentData(), "names": self.names.text().strip(),
                 "custom": self.custom.toPlainText().strip(),
                 "labels": [name for name, check in self.checks.items() if check.isChecked()]}
        try:
            session = Session(self.config, focus, mode, self.source, self.transcriber)
        except OSError as error:
            self.warn(str(error))
            return
        self.launch(session)

    def try_lesson(self):
        if self.session:
            return
        answer = QMessageBox.question(self, "试一段双语课堂",
                "将播放 32 秒示例并显示真实提醒。使用内置模型，不采集麦克风、不使用云端。"
                "结束后，可点「演示报告」查看用时，也可从历史中删除这次演示。")
        if answer != QMessageBox.StandardButton.Yes:
            return
        self.start_lesson()

    def start_lesson(self):
        if self.session:
            return
        try:
            clip, focus, expected = lesson()
            if not clip.is_file():
                raise OSError("找不到内置演示文件")
            config = dict(self.config, asr_mode="local", asr_path="", classroom_asr=True,
                          text_mode="rules", local_enhance=False)
            session = Session(config, focus, "simulate", clip, self.transcriber)
            session.record["demo"] = True
            self.demo = Demonstration(expected)
            self.launch(session)
        except (KeyError, OSError, ValueError) as error:
            self.warn(f"无法打开演示。{error}")

    def demo_notice(self, event, shown_at):
        if self.demo:
            self.demo.notice(event, shown_at)

    def launch(self, session):
        mode = session.mode
        self.session = session
        session.preview_ready.connect(self.active_preview)
        session.row_ready.connect(self.active_row)
        session.row_revised.connect(self.revise_row)
        session.event_ready.connect(self.active_event)
        session.progress.connect(self.active_progress)
        session.finished.connect(self.finish_session)
        session.media_ready.connect(self.start_media)
        self.sim_fallback = False
        self.current_button.show()
        self.new_button.setEnabled(False)
        if self.tray:
            self.tray.setToolTip("精拾 · " + ("录音中" if mode == "live" else "处理中"))
        self.show_record(session.folder, session.record, active=True)
        session.start()

    def show_active(self):
        if self.session:
            if self.folder == self.session.folder:
                self.pages.setCurrentIndex(1)
            else:
                self.show_record(self.session.folder, self.session.record, active=True)

    def show_record(self, folder, record, active=False):
        self.folder, self.record = folder, record
        self.pages.setCurrentIndex(1)
        if not active:
            self.player.stop()
            self.player.setSource(QUrl())
            self.video.hide()
        self.session_title.setText(record["title"][:32])
        self.session_title.setToolTip(record["title"])
        self.row_text.clear()
        self.search.clear()
        self.timer_label.setText("00:00")
        self.position.setRange(0, int(record["duration"]*1000))
        self.position.setValue(0)
        self.position.setVisible(not active)
        self.duration_label.setText("" if active else timestamp(record["duration"]))
        live = active and self.session and self.session.mode == "live"
        self.meter.setVisible(bool(live))
        self.pause_mic.setVisible(bool(live))
        self.pause_mic.setText("继续录音" if live and self.session.paused.is_set() else "暂停录音")
        self.background.setVisible(active)
        self.play_button.setVisible(not live and not (active and self.session.mode == "quick"))
        self.replay_button.setVisible(not active)
        self.pin_button.setVisible(not active or self.session.mode != "quick")
        self.pin_button.setEnabled(active or recording_path(folder).is_file())
        self.status.setText(record.get("error") or ("正在处理" if active else
                            "演示结束 · 可查看本机提醒用时" if record.get("demo") else
                            "精校稿 · 重点保留初始提醒原文" if folder.name == REVIEW else
                            "初稿 · 已有精校稿" if (folder / REVIEW / "session.json").is_file() else "会话已保存"))
        self.stop_button.setVisible(active)
        self.export_button.setEnabled(not active)
        self.delete_button.setEnabled(not active)
        self.selected_row = None
        self.rebuilding = True
        self.follow = True
        clear(self.lines)
        clear(self.focus_box)
        self.line_widgets.clear()
        self.focus_widgets.clear()
        self.events.clear()
        self.empty_lines = label("正在等待转写…" if active else "完整转写不可用", "Muted", True)
        self.empty_focus = label("识别到关注内容后，会在这里标出对应片段。", "Muted", True)
        self.lines.addWidget(self.empty_lines)
        self.focus_box.addWidget(self.empty_focus)
        self.preview = label("", "Muted", True)
        self.preview.hide()
        self.lines.addWidget(self.preview)
        self.lines.addStretch()
        self.focus_box.addStretch()
        # Keep the text searchable, but avoid tens of thousands of live Qt
        # widgets when opening a two-hour lecture.
        self.row_data = {r["id"]: r for r in list(record["rows"])}
        self.row_ids = list(self.row_data)
        self.row_text.update((index, row["text"]) for index, row in self.row_data.items())
        self.follow_button.setText("回到实时" if active else "转到末尾")
        self.render_rows(len(self.row_ids) if active else 0)
        for event in list(record["events"]):
            self.add_event(event)
        self.rebuilding = False
        self.update_controls()
        if active:
            self.resume()

    def is_active_view(self):
        return self.session is not None and self.folder == self.session.folder

    def update_range(self):
        size = len(self.row_ids)
        end = self.offset + len(self.line_widgets)
        self.paging.setVisible(size > self.window_rows)
        self.range_rows.setText(f"{self.offset+1} – {end}  /  {size} 段")
        self.before_rows.setEnabled(self.offset > 0)
        self.after_rows.setEnabled(end < size)

    def render_rows(self, offset):
        was_rebuilding = self.rebuilding
        self.rebuilding = True
        self.offset = max(0, min(offset, len(self.row_ids) - self.window_rows))
        for card in self.line_widgets.values():
            self.lines.removeWidget(card)
            card.hide()
            card.deleteLater()
        self.line_widgets.clear()
        for index in self.row_ids[self.offset:self.offset+self.window_rows]:
            self.render_row(self.row_data[index])
        for event in self.events.values():
            self.highlight(event["evidence"])
            for notice in event.get("notices", []):
                self.highlight(notice["evidence"])
        self.preview.setVisible(bool(self.preview.text()) and self.offset+len(self.line_widgets) == len(self.row_ids))
        self.update_range()
        self.rebuilding = was_rebuilding

    def page_rows(self, direction):
        total = len(self.row_ids)
        if not total:
            return
        # Last page overlaps an earlier page when the final batch is short.
        start = self.offset+len(self.line_widgets) if direction > 0 else max(0, self.offset-self.window_rows)
        self.follow = False
        if start < total:
            self.render_rows(start)
            self.jump_to(self.row_ids[start])

    def add_row(self, row):
        index = row["id"]
        if index in self.row_data:
            return
        self.row_text[index] = row["text"]
        self.row_data[index] = row
        self.row_ids.append(index)
        if self.follow or (self.offset+len(self.line_widgets)==len(self.row_ids)-1 and len(self.line_widgets)<self.window_rows):
            if self.offset+len(self.line_widgets) < len(self.row_ids)-1:
                self.render_rows(len(self.row_ids))
            else:
                if len(self.line_widgets)>=self.window_rows:
                    removed = self.line_widgets.pop(self.row_ids[self.offset])
                    self.offset += 1
                    self.lines.removeWidget(removed)
                    removed.hide()
                    removed.deleteLater()
                self.render_row(row)
        else:
            self.preview.hide()
        self.update_range()
        query = self.search.text().strip().casefold()
        if query and query in row["text"].casefold():
            self.matches.append(index)
            self.search_count.setText(f"{max(0,self.match_index+1)}/{len(self.matches)}")

    def render_row(self, row):
        self.empty_lines.hide()
        card = frame("lineItem")
        box = layout(card, 9, 9, horizontal=True)
        clock = button(timestamp(row["start"]), lambda: self.replay(row["start"]), "Timestamp")
        clock.setToolTip("回听此处")
        clock.setEnabled(not self.is_active_view())
        box.addWidget(clock, 0, Qt.AlignmentFlag.AlignTop)
        body = label(row["text"], wrap=True)
        body.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        card.body = body
        box.addWidget(body, 1)
        self.lines.insertWidget(self.lines.count() - 2, card)
        card.show()
        self.line_widgets[row["id"]] = card
        if row.get("raw_text"):
            body.setToolTip("初稿：" + row["raw_text"])

    def active_preview(self, text):
        if self.is_active_view():
            self.preview.setText(text)
            self.preview.setVisible(bool(text) and self.offset+len(self.line_widgets)==len(self.row_ids))
            if text:
                self.empty_lines.hide()
            if self.follow:
                QTimer.singleShot(0, self.scroll_bottom)

    def revise_row(self, row):
        card = self.line_widgets.get(row["id"])
        if self.is_active_view() and row["id"] in self.row_data:
            self.row_data[row["id"]] = row
            self.row_text[row["id"]] = row["text"]
            if card:
                card.body.setText(row["text"])
                card.body.setToolTip("初稿：" + row["raw_text"])
            if self.search.text():
                self.search_rows()
            if self.follow:
                QTimer.singleShot(0, self.scroll_bottom)

    def active_row(self, row):
        if self.is_active_view():
            follow = self.follow
            self.add_row(row)
            if follow:
                QTimer.singleShot(0, self.scroll_bottom)

    def scroll_bottom(self):
        if self.follow:
            bar = self.timeline.verticalScrollBar()
            bar.setValue(bar.maximum())

    def scrolled(self, value):
        if not self.rebuilding:
            self.follow = (self.offset + len(self.line_widgets) == len(self.row_ids) and
                           self.timeline.verticalScrollBar().maximum() - value < 18)

    def resume(self):
        if self.offset+len(self.line_widgets) < len(self.row_ids):
            self.render_rows(len(self.row_ids))
        self.follow = True
        self.selected_row = None
        QTimer.singleShot(0, self.scroll_bottom)

    def latest(self):
        return self.row_ids[-1] if self.row_ids else None

    def jump_to(self, row, reveal=False):
        if row in self.row_data and row not in self.line_widgets:
            self.render_rows(self.row_ids.index(row) - self.window_rows//3)
            self.lines.activate()
            # Child widgets are shown by the next layout pass. Ensure the
            # requested row is visible after Qt has sized the new page.
            QTimer.singleShot(60, lambda: self.reveal_row(row))
        widget = self.line_widgets.get(row)
        if reveal:
            self.pages.setCurrentIndex(1)
        if widget:
            if self.selected_row and self.selected_row in self.line_widgets:
                old = self.line_widgets[self.selected_row]
                old.setProperty("selected", False)
                old.style().unpolish(old)
                old.style().polish(old)
            widget.setProperty("selected", True)
            self.timeline.ensureWidgetVisible(widget, 0, max(85, self.timeline.height() // 3))
            self.follow = False
            self.selected_row = row
            self.highlight(row)

    def reveal_row(self, row):
        widget = self.line_widgets.get(row)
        if widget and row == self.selected_row:
            self.timeline.ensureWidgetVisible(widget, 0, max(85, self.timeline.height() // 3))
            self.follow = False

    def highlight(self, row):
        widget = self.line_widgets.get(row)
        if widget:
            widget.setProperty("important", True)
            widget.style().unpolish(widget)
            widget.style().polish(widget)

    def add_event(self, event):
        event_id = event["id"]
        self.events[event_id] = event
        self.empty_focus.hide()
        self.highlight(event["evidence"])
        for notice in event.get("notices", []):
            self.highlight(notice["evidence"])
        card = self.focus_widgets.get(event_id)
        if card is None:
            card = frame("FocusItem")
            self.focus_widgets[event_id] = card
            self.focus_box.insertWidget(self.focus_box.count() - 1, card)
            layout(card, 9)
        box = card.layout()
        clear(box)
        title = event_title(event)
        path = segment_path(self.folder, event)
        playable = event["closed"] and (path / SEGMENT_FILES["audio"]).is_file() and not self.is_active_view()
        header = QWidget()
        header_box = layout(header, gap=8, horizontal=True)
        header_box.addWidget(label(title, "Signal"))
        if event.get("mark_only", False):
            header_box.addWidget(label("仅标记", "Muted"))
        header_box.addStretch()
        notices = event.get("notices", [])
        first = notices[0]["evidence"] if notices else event["evidence"]
        header_box.addWidget(button(timestamp(event["trigger"]), lambda: self.event_context(event, path, playable, first),
                                    "Timestamp"))
        box.addWidget(header)
        box.addWidget(label(event["text"], wrap=True))
        if ref := event.get("slide"):
            box.addWidget(label(f"相关课件 · 第 {ref['page']} 页  {ref['title']}", "Muted", True))
            if ref.get("comparison"):
                box.addWidget(label("\n".join(ref["comparison"]), wrap=True))
        if len(notices) > 1:
            newest = notices[-1]
            box.addWidget(button(f"更新 {timestamp(newest['time'])}",
                                 lambda: self.jump_to(newest["evidence"]), "Timestamp"),
                          0, Qt.AlignmentFlag.AlignLeft)
        buttons = QWidget()
        line = layout(buttons, gap=5, horizontal=True)
        line.addWidget(button("上下文", lambda: self.jump_to(event["evidence"])))
        if playable:
            line.addWidget(button("回听", lambda: self.replay(event["start"], event["end"],
                                                            path / SEGMENT_FILES["audio"])))
        note = path / SEGMENT_FILES["summary"]
        in_progress = self.summaries.get(self.folder)
        if note.is_file():
            line.addWidget(button("小结", lambda: self.show_text(title, note)))
        elif event["closed"] and (path / SEGMENT_FILES["text"]).is_file():
            generate_button = button("生成小结", lambda: self.summarize(event_id))
            generate_button.setEnabled(in_progress is None)
            line.addWidget(generate_button)
        line.addStretch()
        box.addWidget(buttons)

    def event_context(self, event, path, playable, evidence):
        self.jump_to(evidence)
        if playable:
            self.replay(event["start"], event["end"], path / SEGMENT_FILES["audio"])

    def active_event(self, event, alert):
        if not self.session:
            return
        folder = self.session.folder
        if self.is_active_view():
            self.add_event(event)
        if alert:
            self.notify((folder, event["id"]), event_title(event), event["text"], event["evidence"], event)

    def notify(self, key, title, text, evidence, notice=None):
        existing = self.alerts.get(key)
        if existing is None:
            def context():
                if self.session and key[0] == self.session.folder:
                    self.show_active()
                elif (record := load_session(key[0])) is not None:
                    self.show_record(key[0], record)
                self.showNormal()
                self.raise_()
                self.activateWindow()
                self.jump_to(evidence if key not in self.alerts else self.alerts[key].evidence)

            existing = Alert(self, title, text, context)
            existing.painted_notice.connect(self.notice_presented)
            self.alerts[key] = existing
        existing.pending_notice = notice
        existing.evidence = evidence
        existing.title.setText(title)
        existing.body.setText(text)
        existing.adjustSize()
        existing.show()
        self.place_alerts()
        existing.update()

    def place_alerts(self):
        screen = QApplication.screenAt(self.frameGeometry().center()) or QApplication.primaryScreen()
        area = screen.availableGeometry()
        bottom = area.bottom() - 22
        right = area.right() - 18
        for popup in reversed(list(self.alerts.values())):
            if not popup.isVisible():
                continue
            if bottom - popup.height() < area.top() and bottom < area.bottom() - 23:
                bottom = area.bottom() - 22
                right -= popup.width() + 10
            popup.move(max(area.left(), right - popup.width()), max(area.top(), bottom - popup.height()))
            bottom -= popup.height() + 10

    def active_progress(self, message):
        if self.is_active_view():
            self.status.setText(message)

    def stop_session(self):
        if self.session:
            self.stop_button.setEnabled(False)
            if self.session.mode == "simulate":
                self.player.pause()
            self.session.end()
            self.status.setText("正在保存会话")

    def finish_session(self, folder, record):
        if self.demo is not None:
            try:
                atomic_text(folder / REPORT, self.demo.report(record))
            except (ValueError, TypeError, KeyError, OSError) as error:
                record["error"] = f"无法保存演示报告。{error}"
            finally:
                self.demo = None
        selected = self.folder == folder
        self.session = None
        self.current_button.hide()
        self.new_button.setEnabled(True)
        if self.tray:
            self.tray.setToolTip("精拾 · 会话已保存")
        self.stop_button.setEnabled(True)
        self.player.stop()
        self.video.hide()
        if selected:
            self.show_record(folder, record)
        self.refresh_history()
        self.session_saved.emit(folder, record)

    def update_controls(self):
        is_active = self.is_active_view()
        audio = self.folder and recording_path(self.folder).is_file()
        self.demo_button.setVisible(bool(not is_active and self.folder and self.record.get("demo") and (self.folder / REPORT).is_file()))
        if self.folder:
            reviewed = self.folder.name == REVIEW
            alternate = self.folder.parent if reviewed else self.folder / REVIEW
            existing = (alternate / "session.json").is_file()
            self.review_button.setVisible(not is_active and not self.record.get("demo") and
                                          (reviewed or existing or self.record.get("mode") != "quick"))
            self.review_button.setText("看初稿" if reviewed else "看精校稿" if existing else "离线精校")
            self.review_button.setToolTip("两版共用原声，已有提醒仍指向同一时间。总结和新增标记分开保存。")
            self.review_button.setEnabled(bool(not self.session and (audio or existing)
                                                and not self.version_busy()))
        else:
            self.review_button.hide()
        self.replay_button.setEnabled(bool(audio) and not is_active)
        self.play_button.setEnabled((bool(audio) and not is_active) or not self.video.isHidden())
        self.summary_button.setEnabled(bool(self.folder and (self.folder / SUMMARY).is_file()))
        self.generate_button.setEnabled(bool(not is_active and self.folder not in self.summaries
                                             and self.folder and (self.folder / TRANSCRIPT).is_file()))
        self.generate_button.setText("正在生成…" if self.folder in self.summaries else "生成整场总结")

    def start_media(self, path):
        self.video.show()
        self.timer_label.setText("00:00")
        self.clip_end = None
        self.seek_at_load = None
        self.player.setSource(QUrl.fromLocalFile(path))
        self.player.play()
        self.update_controls()

    def playback_position(self, milliseconds):
        if self.demo:
            self.demo.position(milliseconds)
        if not self.position.isSliderDown():
            self.timer_label.setText(timestamp(milliseconds / 1000))
            self.position.setValue(milliseconds)
        if self.session and self.session.mode == "simulate":
            self.session.set_position(milliseconds / 1000)
        if self.clip_end is not None and milliseconds >= self.clip_end:
            self.player.pause()
            self.clip_end = None

    def media_status(self, status):
        if status in (QMediaPlayer.MediaStatus.LoadedMedia, QMediaPlayer.MediaStatus.BufferedMedia):
            if self.seek_at_load is not None:
                position, self.seek_at_load = self.seek_at_load, None
                self.player.setPosition(position)
                self.player.play()
        if status == QMediaPlayer.MediaStatus.EndOfMedia and self.session and self.session.mode == "simulate":
            self.session.finish_playback()

    def playback_error(self, error, text):
        if self.session and self.session.mode == "simulate":
            if not self.sim_fallback:
                self.sim_fallback = True
                self.status.setText("视频画面无法播放，继续模拟播放音轨")
                self.seek_at_load = round(self.session.play_position * 1000)
                self.player.setSource(QUrl.fromLocalFile(str(self.session.folder / RECORDING)))
                self.player.play()
                return
            self.session.end()
        self.warn(f"无法播放音频：{text}")

    def replay(self, seconds, end=None, fallback=None):
        if self.is_active_view() or self.session is not None:
            return
        path = recording_path(self.folder)
        if not path.is_file() and fallback is not None:
            end = end - seconds if end is not None else None
            seconds, path = 0, fallback
        if not path.is_file():
            self.warn("会话录音已不可用")
            return
        self.clip_end = round(end * 1000) if end is not None else None
        location = QUrl.fromLocalFile(str(path))
        if self.player.source() == location and self.player.isSeekable():
            self.player.setPosition(round(seconds * 1000))
            self.player.play()
        else:
            self.seek_at_load = round(seconds * 1000)
            self.player.setSource(location)

    def toggle_playback(self):
        if self.demo:
            self.demo.set_paused(self.player.isPlaying())
        if self.player.isPlaying():
            self.player.pause()
        elif self.player.source().isEmpty() and not self.is_active_view():
            self.replay(0)
        else:
            self.player.play()

    def refresh_history(self, run_cleanup=False):
        if run_cleanup:
            try:
                cleanup(self.config["cleanup_days"], excluded={original_folder(f) for f in self.summaries}
                        | ({self.session.folder} if self.session else set()), index=self.history_index)
            except OSError as error:
                self.status.setText(f"部分到期会话无法清理：{error}")
        self.history.clear()
        excluded = {self.session.folder} if self.session else set()
        for folder, record in self.history_index.scan(excluded):
            stamp = datetime.fromisoformat(record["started"]).strftime("%m-%d %H:%M")
            item = QListWidgetItem(f"{record['title']}\n{stamp}   {timestamp(record['duration'])}")
            item.setData(Qt.ItemDataRole.UserRole, str(folder))
            item.setData(Qt.ItemDataRole.UserRole + 1, record["search"])
            item.setData(Qt.ItemDataRole.UserRole + 2, record.get("review_search", ""))
            self.history.addItem(item)
            if self.folder and folder == original_folder(self.folder) and self.pages.currentIndex() == 1:
                self.history.setCurrentItem(item)
        self.filter_history()
        if self.folder and not self.is_active_view() and self.pages.currentIndex() == 1:
            refreshed = load_session(self.folder)
            if refreshed is None:
                self.new_page()
            elif self.record and (refreshed["rows"] != self.record["rows"] or refreshed["events"] != self.record["events"]):
                self.show_record(self.folder, refreshed)
            else:
                for event in list(self.events.values()):
                    self.add_event(event)
                self.update_controls()

    def open_history(self, item):
        if self.session:
            self.warn("请结束当前会话后查看历史")
            return
        folder = Path(item.data(Qt.ItemDataRole.UserRole))
        query = self.filter_text.text().strip()
        key = query.casefold()
        if key and key in (item.data(Qt.ItemDataRole.UserRole + 2) or ""):
            if (folder / REVIEW / TRANSCRIPT).is_file():
                folder /= REVIEW
        record = load_session(folder)
        if record is None:
            self.refresh_history()
        else:
            self.show_record(folder, record)
            if key and any(key in r["text"].casefold() for r in record["rows"]):
                self.search.setText(query)

    def open_folder(self):
        if self.folder and self.folder.is_dir():
            QDesktopServices.openUrl(QUrl.fromLocalFile(str(self.folder)))

    def delete_current(self):
        if not self.folder or self.is_active_view() or self.version_busy():
            self.warn("请等当前任务完成后再删除")
            return
        root = original_folder(self.folder)
        versions = "（包括原声、初稿和精校稿）" if (root / REVIEW).is_dir() else ""
        answer = QMessageBox.question(self, "删除会话", f"永久删除「{self.record['title']}」的本机文件{versions}？")
        if answer == QMessageBox.StandardButton.Yes:
            self.player.stop()
            self.player.setSource(QUrl())
            try:
                delete_session(root)
            except (ValueError, OSError) as error:
                self.warn(str(error))
                return
            self.folder = None
            self.new_page()
            self.refresh_history()

    def version_busy(self):
        return any(original_folder(v) == original_folder(self.folder) for v in self.summaries)

    def review_transcript(self):
        if self.session or not self.folder or self.version_busy():
            return
        current = self.folder
        target = current.parent if current.name == REVIEW else current / REVIEW
        if not target.exists() and current.name != REVIEW:
            answer = QMessageBox.question(self, "离线精校",
                "用本地语音模型按较长片段重新识别？初稿和已有提醒保留。两版共用原声，"
                "新标记与生成的总结分开保存。耗时随录音长度而变化。")
            if answer != QMessageBox.StandardButton.Yes:
                return
            self.player.pause()
            dialog = ReviewDialog(self, current)
            dialog.run()
            target, problem = dialog.output, dialog.problem
            dialog.deleteLater()
            if problem:
                self.warn(f"未完成精校，初稿已保留。{problem}")
            if not target:
                return
        record = load_session(target)
        if record is None or not (target / TRANSCRIPT).is_file():
            self.warn("另一版转写已缺失，仍保留当前版本")
            return
        current_row = self.row_data.get(self.selected_row)
        at = current_row["start"] if current_row else self.player.position() / 1000
        self.show_record(target, record)
        self.refresh_history()
        if at > 0 and record["rows"]:
            row = min(record["rows"], key=lambda r: abs(r["start"]-at))
            self.jump_to(row["id"])

    def export(self):
        if self.folder is None or self.is_active_view():
            return
        # The modal dialog keeps other actions out while the worker copies.
        self.timer.stop()
        try:
            ExportDialog(self, self.folder).exec()
        finally:
            self.timer.start()

    def summarize(self, event_id):
        if self.folder in self.summaries:
            return
        folder = self.folder
        record = load_session(folder) if not self.is_active_view() else {"events": list(self.events.values())}
        if not record:
            self.warn("会话已不可用")
            return
        self.summaries[folder] = True
        self.update_controls()
        for event in list(self.events.values()):
            self.add_event(event)
        settings = dict(self.config)

        def work():
            try:
                errors = generate(folder, record, settings, event_id,
                                  lambda event, text: self.summary_signals.segment.emit(folder, event, text))
            except Exception as error:
                errors = [str(error)]
            self.summary_signals.completed.emit(folder, event_id, "\n".join(errors))

        threading.Thread(target=work, daemon=True).start()

    def segment_finished(self, folder, event, text):
        if folder == self.folder and event["id"] in self.events:
            self.add_event(self.events[event["id"]])
        self.notify((folder, f"summary-{event['id']}"), f"{event['label']}  生成完毕",
                    text[:145], event["evidence"])

    def summary_finished(self, folder, event_id, error):
        self.summaries.pop(folder, None)
        if self.folder == folder:
            self.update_controls()
            for event in list(self.events.values()):
                self.add_event(event)
            self.status.setText(f"可重试：{error}" if error else "总结已生成")
            if event_id is None and (folder / SUMMARY).is_file():
                self.show_summary()

    def show_summary(self):
        self.show_text("整场总结", self.folder / SUMMARY)

    def show_text(self, title, path):
        try:
            text = path.read_text(encoding="utf-8")
        except OSError:
            self.warn("文件已不可用")
            return
        dialog = QDialog(self)
        dialog.setWindowTitle(title)
        dialog.resize(645, 495)
        box = layout(dialog, 18)
        box.addWidget(label(title, "Heading"))
        content = QTextBrowser()
        content.setOpenLinks(False)
        lines = []
        for line in text.splitlines():
            formatted = html.escape(line)
            match = re.match(r"^\[(\d\d:\d\d(?::\d\d)?)\]", line)
            if match:
                seconds = 0
                for number in match[1].split(":"):
                    seconds = seconds * 60 + int(number)
                formatted = f'<a href="jump:{seconds}">{html.escape(match[0])}</a>' + formatted[len(match[0]):]
            if line in ("行动事项", "关注重点", "整场摘要"):
                formatted = f"<h3>{formatted}</h3>"
            else:
                formatted = f"<div>{formatted or '&nbsp;'}</div>"
            lines.append(formatted)
        content.setHtml("".join(lines))

        def jump(url):
            if url.scheme() == "jump":
                seconds = int(url.path())
                dialog.accept()
                closest = min(self.record["rows"], key=lambda row: abs(row["start"] - seconds), default=None)
                if closest:
                    self.jump_to(closest["id"])
                self.replay(seconds)

        content.anchorClicked.connect(jump)
        box.addWidget(content, 1)
        box.addWidget(button("关闭", dialog.accept), 0, Qt.AlignmentFlag.AlignRight)
        dialog.exec()

    def settings(self):
        dialog = QDialog(self)
        dialog.setWindowTitle("精拾设置")
        dialog.resize(660, 490)
        box = layout(dialog, 15)
        form = QFormLayout()
        widgets = {
            "asr_mode": options([("本地语音模型", "local"), ("云端语音转写", "cloud")]),
            "text_mode": options([("离线规则与原文摘录", "rules"), ("本地大模型", "local"), ("云端大模型", "cloud")]),
            "classroom_asr": QCheckBox("实时优先用 SenseVoice（缺少 Whisper 时各模式均可使用）"),
            "local_enhance": QCheckBox("用本地大模型补充实时重点判别"),
            "cleanup_days": QSpinBox(),
        }
        widgets["cleanup_days"].setRange(0, 3650)
        widgets["cleanup_days"].setSuffix(" 天")
        widgets["cleanup_days"].setSpecialValueText("手动清理")
        fields = [
            ("asr_mode", "语音转写"), ("classroom_asr", ""), ("asr_path", "本地 Whisper 目录"),
            ("asr_url", "语音 API 地址"), ("asr_model", "语音 API 模型"),
            ("asr_key", "语音 API 密钥环境变量"), ("text_mode", "文本判别与总结"),
            ("text_url", "文本 API 地址"), ("text_model", "文本 API 模型"),
            ("text_key", "文本 API 密钥环境变量"), ("llm_path", "GGUF 模型文件"),
            ("llm_server", "llama-server.exe"), ("local_enhance", ""), ("cleanup_days", "保留历史"),
        ]
        for name, caption in fields:
            value = self.config[name]
            widget = widgets.get(name)
            if widget is None:
                widget = QLineEdit(value)
                widgets[name] = widget
            elif isinstance(widget, QComboBox):
                widget.setCurrentIndex(widget.findData(value))
            elif isinstance(widget, QCheckBox):
                widget.setChecked(value)
            else:
                widget.setValue(value)
            if name in ("asr_path", "llm_path", "llm_server"):
                controls = QWidget()
                controls_box = layout(controls, gap=5, horizontal=True)
                controls_box.addWidget(widget, 1)
                controls_box.addWidget(button("浏览", lambda key=name: self.choose_model(key, widgets[key])))
                form.addRow(caption, controls)
            else:
                form.addRow(caption, widget)
        box.addLayout(form)
        box.addWidget(label("启用云端语音时发送音频。启用云端文本模型时发送转写和相关背景。模型与清理设置在保存后生效，新模型设置用于下次开始的会话。", "Muted", True))
        box.addWidget(button("保存设置", dialog.accept, "Primary"), 0, Qt.AlignmentFlag.AlignRight)
        if dialog.exec() == QDialog.DialogCode.Accepted:
            for name, widget in widgets.items():
                if isinstance(widget, QComboBox):
                    value = widget.currentData()
                elif isinstance(widget, QSpinBox):
                    value = widget.value()
                elif isinstance(widget, QCheckBox):
                    value = widget.isChecked()
                else:
                    value = widget.text().strip()
                self.config[name] = value
            try:
                save_settings(self.config)
            except OSError as error:
                self.warn(str(error))
            self.refresh_history(run_cleanup=True)
            self.update_source()

    def choose_model(self, kind, field):
        if kind == "asr_path":
            path = QFileDialog.getExistingDirectory(self, "选择 Whisper 模型目录", field.text())
        else:
            file_filter = "模型 (*.gguf)" if kind == "llm_path" else "应用程序 (*.exe)"
            path, _ = QFileDialog.getOpenFileName(self, "选择文件", field.text(), file_filter)
        if path:
            field.setText(path)

    def warn(self, message):
        QMessageBox.warning(self, "精拾", message)

    def closeEvent(self, event):
        if self.session or self.summaries:
            self.warn("会话或总结仍在处理。结束会话并等待保存完成后即可退出。")
            event.ignore()
            return
        for popup in self.alerts.values():
            popup.close()
        if self.tray:
            self.tray.hide()
        self.player.stop()
        event.accept()


def style_application(app):
    app.setStyle("Fusion")
    font_path = Path.home() / ".local/share/fonts/report-cjk/NotoSansSC-Regular.ttf"
    font_id = QFontDatabase.addApplicationFont(str(font_path))
    families = QFontDatabase.applicationFontFamilies(font_id) if font_id >= 0 else []
    app.setFont(QFont(families[0] if families else "Microsoft YaHei UI", 10))
    app.setStyleSheet(Path(__file__).with_name("style.qss").read_text(encoding="utf-8"))


def main():
    app = QApplication(sys.argv)
    app.setApplicationName("精拾")
    ROOT.mkdir(parents=True, exist_ok=True)
    lock = QLockFile(str(ROOT / "jingshi.lock"))
    if not lock.tryLock(0):
        QMessageBox.information(None, "精拾", "精拾已在运行")
        return 0
    recovered, issues = recover_interruptions()
    style_application(app)
    window = Window()
    if recovered or issues:
        window.setup_note.setText(f"已找回 {len(recovered)} 场中断会话，请在历史中检查。" + " ".join(issues)[:120])
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
