"""Small, local controls shared by the setup page and live timeline."""
from PySide6.QtCore import Qt, QRectF
from PySide6.QtGui import QColor, QIcon, QPainter, QPixmap
from PySide6.QtWidgets import QWidget


def app_icon():
    icon = QIcon()
    for size in (16, 32, 48, 128, 256):
        pixmap = QPixmap(size, size)
        pixmap.fill(Qt.GlobalColor.transparent)
        painter = QPainter(pixmap)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing)
        painter.setPen(Qt.PenStyle.NoPen)
        painter.setBrush(QColor("#006E60"))
        painter.drawRoundedRect(0, 0, size, size, .26*size, .26*size)
        for index, fraction in enumerate((.22, .46, .68, .36, .52)):
            painter.setBrush(QColor("#AEF0D7" if index == 4 else "#FFFFFF"))
            w, h = .082*size, fraction*size
            painter.drawRoundedRect(QRectF((.16+.15*index)*size, (size-h)/2, w, h), w/2, w/2)
        painter.end()
        icon.addPixmap(pixmap)
    return icon


class Activity(QWidget):
    """Small rolling, measured input history. Does not open the microphone."""
    def __init__(self):
        super().__init__()
        self.setFixedSize(110, 26)
        self.samples = [0.0] * 22
        self.setAccessibleName("录音输入电平")

    def push(self, value):
        self.samples = self.samples[1:] + [min(1., max(0., value))]
        self.update()

    def paintEvent(self, event):
        p = QPainter(self)
        p.setPen(Qt.PenStyle.NoPen)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        for i, value in enumerate(self.samples):
            h = 3 + value*22
            p.setBrush(QColor("#007A69" if value > .105 else "#A7BCBF"))
            p.drawRoundedRect(QRectF(i*5+1, (26-h)/2, 3, h), 1.5, 1.5)
        p.end()
