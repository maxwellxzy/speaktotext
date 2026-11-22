"""Light & dark Qt6 stylesheets aligned with docs/ui-preview.html design tokens."""

from __future__ import annotations

LIGHT_QSS = """
QMainWindow, QWidget#RootContainer {
    background-color: #F1F3F6;
    color: #111318;
    font-family: "Segoe UI", "PingFang SC", "Noto Sans CJK SC", "Microsoft YaHei", sans-serif;
    font-size: 13px;
}
QTabWidget::pane {
    border: none;
    background-color: #F1F3F6;
}
QTabBar::tab {
    background: transparent;
    color: #4B5362;
    padding: 8px 16px;
    margin: 4px 3px;
    border-radius: 8px;
    font-weight: 500;
}
QTabBar::tab:hover {
    background-color: #ECEEF2;
    color: #111318;
}
QTabBar::tab:selected {
    background-color: #FFFFFF;
    color: #0A58DB;
    font-weight: 600;
    border: 1px solid rgba(17, 19, 24, 0.10);
}
QGroupBox, QFrame#Card {
    background-color: #FFFFFF;
    border: 1px solid rgba(17, 19, 24, 0.10);
    border-radius: 10px;
}
QGroupBox {
    margin-top: 12px;
    padding-top: 14px;
    font-weight: 600;
    color: #4B5362;
}
QGroupBox::title {
    subcontrol-origin: margin;
    left: 12px;
    padding: 0 4px;
}
QPushButton {
    background-color: #FFFFFF;
    border: 1px solid rgba(17, 19, 24, 0.14);
    border-radius: 7px;
    padding: 5px 12px;
    color: #111318;
    font-weight: 500;
}
QPushButton:hover {
    background-color: #F6F7F9;
    border-color: rgba(17, 19, 24, 0.24);
}
QPushButton:checked, QPushButton#PrimaryBtn {
    background-color: #0A66FF;
    border-color: #0A66FF;
    color: #FFFFFF;
}
QPushButton#PrimaryBtn:hover {
    background-color: #0052DC;
}
QPushButton#DangerBtn {
    background-color: rgba(220, 38, 38, 0.10);
    border-color: rgba(220, 38, 38, 0.25);
    color: #B91C1C;
}
QLineEdit, QPlainTextEdit, QTextEdit, QDoubleSpinBox, QSpinBox, QComboBox {
    background-color: #FFFFFF;
    border: 1px solid rgba(17, 19, 24, 0.18);
    border-radius: 7px;
    padding: 5px 8px;
    color: #111318;
}
QLineEdit:focus, QPlainTextEdit:focus, QTextEdit:focus {
    border-color: #0A66FF;
}
QListWidget {
    background-color: #F6F7F9;
    border: 1px solid rgba(17, 19, 24, 0.10);
    border-radius: 8px;
    padding: 4px;
}
QListWidget::item {
    padding: 7px 10px;
    border-radius: 6px;
}
QListWidget::item:selected {
    background-color: #0A66FF;
    color: #FFFFFF;
}
QLabel#MutedLabel {
    color: #656E7D;
    font-size: 12px;
}
QLabel#MonoLabel {
    font-family: "Cascadia Mono", "Consolas", "SF Mono", monospace;
    font-size: 12px;
}
"""

DARK_QSS = """
QMainWindow, QWidget#RootContainer {
    background-color: #0D0F13;
    color: #F2F4F8;
    font-family: "Segoe UI", "PingFang SC", "Noto Sans CJK SC", "Microsoft YaHei", sans-serif;
    font-size: 13px;
}
QTabWidget::pane {
    border: none;
    background-color: #0D0F13;
}
QTabBar::tab {
    background: transparent;
    color: #A4ACB9;
    padding: 8px 16px;
    margin: 4px 3px;
    border-radius: 8px;
    font-weight: 500;
}
QTabBar::tab:hover {
    background-color: #262B36;
    color: #F2F4F8;
}
QTabBar::tab:selected {
    background-color: #171A21;
    color: #7BB2FF;
    font-weight: 600;
    border: 1px solid rgba(255, 255, 255, 0.12);
}
QGroupBox, QFrame#Card {
    background-color: #171A21;
    border: 1px solid rgba(255, 255, 255, 0.10);
    border-radius: 10px;
}
QGroupBox {
    margin-top: 12px;
    padding-top: 14px;
    font-weight: 600;
    color: #A4ACB9;
}
QGroupBox::title {
    subcontrol-origin: margin;
    left: 12px;
    padding: 0 4px;
}
QPushButton {
    background-color: #1E222B;
    border: 1px solid rgba(255, 255, 255, 0.14);
    border-radius: 7px;
    padding: 5px 12px;
    color: #F2F4F8;
    font-weight: 500;
}
QPushButton:hover {
    background-color: #262B36;
}
QPushButton:checked, QPushButton#PrimaryBtn {
    background-color: #3B82F6;
    border-color: #3B82F6;
    color: #FFFFFF;
}
QPushButton#DangerBtn {
    background-color: rgba(239, 68, 68, 0.16);
    border-color: rgba(239, 68, 68, 0.30);
    color: #FCA5A5;
}
QLineEdit, QPlainTextEdit, QTextEdit, QDoubleSpinBox, QSpinBox, QComboBox {
    background-color: #1E222B;
    border: 1px solid rgba(255, 255, 255, 0.18);
    border-radius: 7px;
    padding: 5px 8px;
    color: #F2F4F8;
}
QLineEdit:focus, QPlainTextEdit:focus, QTextEdit:focus {
    border-color: #3B82F6;
}
QListWidget {
    background-color: #1E222B;
    border: 1px solid rgba(255, 255, 255, 0.10);
    border-radius: 8px;
    padding: 4px;
}
QListWidget::item {
    padding: 7px 10px;
    border-radius: 6px;
}
QListWidget::item:selected {
    background-color: #3B82F6;
    color: #FFFFFF;
}
QLabel#MutedLabel {
    color: #8891A0;
    font-size: 12px;
}
QLabel#MonoLabel {
    font-family: "Cascadia Mono", "Consolas", "SF Mono", monospace;
    font-size: 12px;
}
"""
