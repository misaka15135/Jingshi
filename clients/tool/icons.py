"""Render the geometric Jingshi mark at all app catalog sizes (needs PySide6)."""
from pathlib import Path
import json
from PySide6.QtGui import QImage,QPainter,QPainterPath,QColor,QPen,QLinearGradient
from PySide6.QtCore import Qt,QRectF,QPointF
base=Path(__file__).resolve().parents[1]
def draw(path,n,kind):
    im=QImage(n,n,QImage.Format_RGB32 if kind=='ios' else QImage.Format_ARGB32)
    im.fill(Qt.transparent)
    painter=QPainter(im)
    painter.setRenderHint(QPainter.Antialiasing)
    painter.scale(n/100,n/100)
    gradient=QLinearGradient(10,0,90,100)
    gradient.setColorAt(0,QColor('#07806E'))
    gradient.setColorAt(1,QColor('#00504F'))
    painter.setBrush(gradient)
    painter.setPen(Qt.NoPen)
    if kind=='macos':
        painter.translate(8,8)
        painter.scale(.84,.84)
    r=0 if kind=='ios' else 22
    painter.drawRoundedRect(QRectF(0,0,100,100),r,r)
    if kind in ('ios','android'):painter.translate(4,4);painter.scale(.92,.92)
    painter.setPen(QPen(QColor('white'),6.5,Qt.SolidLine,Qt.RoundCap))
    for x,h in [(20,12),(32,30),(44,55),(56,31),(68,14),(80,26)]:
        painter.drawLine(QPointF(x,53-h/2),QPointF(x,53+h/2))
    painter.setPen(Qt.NoPen)
    painter.setBrush(QColor('#A1EED4'))
    path2=QPainterPath()
    path2.moveTo(62,19)
    for coords in ((76,19),(76,37),(69,32),(62,37)):path2.lineTo(*coords)
    path2.closeSubpath()
    painter.drawPath(path2)
    painter.end()
    if not im.save(str(path)):raise IOError(str(path))
for kind in ['ios','macos']:
    directory=base/kind/'Runner/Assets.xcassets/AppIcon.appiconset'
    for entry in json.loads((directory/'Contents.json').read_text())['images']:
        draw(directory/entry['filename'],round(float(entry['size'].split('x')[0])*int(entry['scale'][0])),kind)
for suffix,px in zip(['mdpi','hdpi','xhdpi','xxhdpi','xxxhdpi'],[48,72,96,144,192]):
    draw(base/f'android/app/src/main/res/mipmap-{suffix}/ic_launcher.png',px,'android')
