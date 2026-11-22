"""Non-activating always-on-top transparent floating preview HUD (PySide6 / Qt6)."""

from __future__ import annotations

from PySide6.QtCore import QSize, Qt, Signal
from PySide6.QtGui import QColor, QGuiApplication, QPainter
from PySide6.QtWidgets import (
    QFrame,
    QHBoxLayout,
    QLabel,
    QPushButton,
    QScrollArea,
    QStackedWidget,
    QVBoxLayout,
    QWidget,
)

from ..app_controller import HUDViewState

_HUD_SIZES: dict[str, QSize] = {
    "compact": QSize(420, 62),
    "done": QSize(360, 62),
    "preview": QSize(520, 184),
    "bilingual": QSize(540, 224),
    "ai_processing": QSize(560, 310),
    "ai_error": QSize(520, 224),
}


class WaveformBarsWidget(QWidget):
    """Lightweight 5-bar live audio amplitude visualizer."""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._level = 0.2
        self.setFixedSize(26, 18)

    def set_level(self, level: float) -> None:
        self._level = max(0.05, min(1.0, level))
        self.update()

    def paintEvent(self, event) -> None:  # type: ignore[override]
        painter = QPainter(self)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing)
        weights = [0.45, 0.85, 1.0, 0.70, 0.90]
        bar_w = 3
        gap = 2.5
        max_h = self.height() - 2
        painter.setPen(Qt.PenStyle.NoPen)
        painter.setBrush(QColor("#0A66FF"))
        for i, w in enumerate(weights):
            h = max(4.0, max_h * min(1.0, 0.25 + self._level * w))
            x = int(i * (bar_w + gap))
            y = int((self.height() - h) / 2)
            painter.drawRoundedRect(x, y, bar_w, int(h), 1.5, 1.5)


class FloatingHUDWindow(QWidget):
    """Frameless, always-on-top, non-activating HUD overlay.

    Non-interactive states (`compact`, `preview`, `bilingual`, `done`) enable
    `Qt.WindowTransparentForInput` / `WA_TransparentForMouseEvents` so mouse clicks
    pass cleanly to the editor underneath.
    """

    use_raw_requested = Signal()
    cancel_ai_requested = Signal()
    retry_ai_requested = Signal()
    close_error_requested = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setWindowFlags(
            Qt.WindowType.WindowStaysOnTopHint
            | Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.Tool
            | Qt.WindowType.WindowDoesNotAcceptFocus
        )
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, True)

        self._last_kind: str = "hidden"
        self._last_interactive: bool | None = None
        self._raw_expanded = False

        outer = QVBoxLayout(self)
        outer.setContentsMargins(8, 8, 8, 8)

        self._panel = QFrame(self)
        self._panel.setObjectName("HudPanel")
        self._panel.setStyleSheet(
            """
            QFrame#HudPanel {
                background-color: rgba(252, 253, 255, 232);
                border: 1px solid rgba(17, 19, 24, 0.18);
                border-radius: 16px;
            }
            QLabel { color: #111318; background: transparent; }
            QPushButton {
                background-color: #FFFFFF;
                border: 1px solid rgba(17, 19, 24, 0.16);
                border-radius: 7px;
                padding: 4px 10px;
                font-size: 12px;
                color: #111318;
            }
            QPushButton:hover { background-color: #F1F3F6; }
            """
        )
        panel_layout = QVBoxLayout(self._panel)
        panel_layout.setContentsMargins(14, 10, 14, 10)

        self._stack = QStackedWidget(self._panel)
        panel_layout.addWidget(self._stack)
        outer.addWidget(self._panel)

        self._build_compact_page()
        self._build_preview_page()
        self._build_bilingual_page()
        self._build_ai_page()
        self._build_done_page()
        self._build_error_page()

        self.hide()

    def _build_compact_page(self) -> None:
        page = QWidget()
        lay = QHBoxLayout(page)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(10)

        dot = QLabel("●")
        dot.setStyleSheet("color: #22C55E; font-size: 10px;")
        self._wave = WaveformBarsWidget()
        self._compact_lang = QLabel("中文")
        self._compact_lang.setStyleSheet(
            "background: #ECEEF2; border-radius: 6px; padding: 2px 8px; font-size: 11.5px; font-weight: 600;"
        )
        self._compact_rtt = QLabel("Wi-Fi · 2ms")
        self._compact_rtt.setStyleSheet("color: #15803D; font-size: 11.5px; font-weight: 600;")
        self._compact_status = QLabel("边说边直输中")
        self._compact_status.setStyleSheet("color: #4B5362; font-size: 12px;")

        lay.addWidget(dot)
        lay.addWidget(self._wave)
        lay.addWidget(self._compact_lang)
        lay.addWidget(self._compact_rtt)
        lay.addStretch()
        lay.addWidget(self._compact_status)
        self._stack.addWidget(page)  # idx 0

    def _build_preview_page(self) -> None:
        page = QWidget()
        lay = QVBoxLayout(page)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(6)

        hdr = QHBoxLayout()
        self._prev_header = QLabel("松手后上屏预览 · 中文")
        self._prev_header.setStyleSheet("color: #4B5362; font-size: 12px; font-weight: 600;")
        self._prev_rtt = QLabel("Wi-Fi · 2ms")
        self._prev_rtt.setStyleSheet("color: #15803D; font-size: 11.5px;")
        hdr.addWidget(self._prev_header)
        hdr.addStretch()
        hdr.addWidget(self._prev_rtt)
        lay.addLayout(hdr)

        self._prev_text = QLabel("")
        self._prev_text.setWordWrap(True)
        self._prev_text.setAlignment(Qt.AlignmentFlag.AlignTop | Qt.AlignmentFlag.AlignLeft)
        self._prev_text.setStyleSheet("font-size: 14px; font-weight: 500; padding: 4px 0;")
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setWidget(self._prev_text)
        lay.addWidget(scroll)
        self._stack.addWidget(page)  # idx 1

    def _build_bilingual_page(self) -> None:
        page = QWidget()
        lay = QVBoxLayout(page)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(6)

        self._bi_header = QLabel("实时双语互译")
        self._bi_header.setStyleSheet("color: #4B5362; font-size: 12px; font-weight: 600;")
        lay.addWidget(self._bi_header)

        self._bi_src = QLabel("")
        self._bi_src.setWordWrap(True)
        self._bi_src.setStyleSheet("color: #4B5362; font-size: 13px;")
        self._bi_tgt = QLabel("")
        self._bi_tgt.setWordWrap(True)
        self._bi_tgt.setStyleSheet("color: #111318; font-size: 14px; font-weight: 600;")
        lay.addWidget(self._bi_src)
        lay.addWidget(self._bi_tgt)
        lay.addStretch()
        self._stack.addWidget(page)  # idx 2

    def _build_ai_page(self) -> None:
        page = QWidget()
        lay = QVBoxLayout(page)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(8)

        hdr = QHBoxLayout()
        self._ai_title = QLabel("AI 后处理流式输出中…")
        self._ai_title.setStyleSheet("color: #0A58DB; font-size: 12.5px; font-weight: 600;")
        self._ai_toggle_raw = QPushButton("展开原文")
        self._ai_toggle_raw.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        self._ai_toggle_raw.clicked.connect(self._toggle_raw)
        hdr.addWidget(self._ai_title)
        hdr.addStretch()
        hdr.addWidget(self._ai_toggle_raw)
        lay.addLayout(hdr)

        self._ai_raw_box = QLabel("")
        self._ai_raw_box.setWordWrap(True)
        self._ai_raw_box.setStyleSheet(
            "background: #F6F7F9; border: 1px solid rgba(17,19,24,0.1); border-radius: 6px; padding: 6px; font-size: 12px; color: #4B5362;"
        )
        self._ai_raw_box.hide()
        lay.addWidget(self._ai_raw_box)

        self._ai_stream = QLabel("")
        self._ai_stream.setWordWrap(True)
        self._ai_stream.setAlignment(Qt.AlignmentFlag.AlignTop | Qt.AlignmentFlag.AlignLeft)
        self._ai_stream.setStyleSheet("font-size: 13.5px; line-height: 1.5;")
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setWidget(self._ai_stream)
        lay.addWidget(scroll)

        actions = QHBoxLayout()
        btn_raw = QPushButton("上屏原文")
        btn_raw.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        btn_raw.clicked.connect(self.use_raw_requested.emit)
        btn_cancel = QPushButton("取消")
        btn_cancel.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        btn_cancel.clicked.connect(self.cancel_ai_requested.emit)
        actions.addStretch()
        actions.addWidget(btn_raw)
        actions.addWidget(btn_cancel)
        lay.addLayout(actions)
        self._stack.addWidget(page)  # idx 3

    def _build_done_page(self) -> None:
        page = QWidget()
        lay = QHBoxLayout(page)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(8)
        icon = QLabel("✓")
        icon.setStyleSheet("color: #16A34A; font-size: 15px; font-weight: 700;")
        self._done_title = QLabel("已输入")
        self._done_title.setStyleSheet("font-size: 13px; font-weight: 600;")
        self._done_sub = QLabel("")
        self._done_sub.setStyleSheet("color: #656E7D; font-size: 12px;")
        lay.addWidget(icon)
        lay.addWidget(self._done_title)
        lay.addStretch()
        lay.addWidget(self._done_sub)
        self._stack.addWidget(page)  # idx 4

    def _build_error_page(self) -> None:
        page = QWidget()
        lay = QVBoxLayout(page)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.setSpacing(8)

        self._err_head = QLabel("AI 后处理异常（原文已保留）")
        self._err_head.setStyleSheet("color: #B91C1C; font-size: 13px; font-weight: 600;")
        lay.addWidget(self._err_head)

        self._err_msg = QLabel("")
        self._err_msg.setWordWrap(True)
        self._err_msg.setStyleSheet("color: #4B5362; font-size: 12px;")
        lay.addWidget(self._err_msg)

        self._err_raw = QLabel("")
        self._err_raw.setWordWrap(True)
        self._err_raw.setStyleSheet(
            "background: #F6F7F9; border-radius: 6px; padding: 6px; font-size: 12.5px;"
        )
        lay.addWidget(self._err_raw)
        lay.addStretch()

        actions = QHBoxLayout()
        btn_inject = QPushButton("一键上屏原文")
        btn_inject.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        btn_inject.setStyleSheet("background: #0A66FF; color: #FFFFFF; border-color: #0A66FF;")
        btn_inject.clicked.connect(self.use_raw_requested.emit)
        btn_retry = QPushButton("重试 AI")
        btn_retry.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        btn_retry.clicked.connect(self.retry_ai_requested.emit)
        btn_close = QPushButton("关闭")
        btn_close.setFocusPolicy(Qt.FocusPolicy.NoFocus)
        btn_close.clicked.connect(self.close_error_requested.emit)
        actions.addWidget(btn_inject)
        actions.addStretch()
        actions.addWidget(btn_retry)
        actions.addWidget(btn_close)
        lay.addLayout(actions)
        self._stack.addWidget(page)  # idx 5

    def _toggle_raw(self) -> None:
        self._raw_expanded = not self._raw_expanded
        self._ai_raw_box.setVisible(self._raw_expanded)
        self._ai_toggle_raw.setText("收起原文" if self._raw_expanded else "展开原文")

    def apply_state(self, state: HUDViewState) -> None:
        if state.kind == "hidden":
            self._last_kind = "hidden"
            if self.isVisible():
                self.hide()
            return

        interactive = state.kind in ("ai_processing", "ai_error")
        if self._last_interactive != interactive:
            self._last_interactive = interactive
            self.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents, not interactive)
            self.setWindowFlag(Qt.WindowType.WindowTransparentForInput, not interactive)

        rtt_str = f"{state.transport_label} · {state.rtt_ms}ms" if state.rtt_ms is not None else state.transport_label

        if state.kind == "compact":
            self._stack.setCurrentIndex(0)
            self._wave.set_level(state.audio_level)
            self._compact_lang.setText(state.speech_mode_label)
            self._compact_rtt.setText(rtt_str)
            self._compact_status.setText("边说边直输中" if state.live_inject else "录音中")
        elif state.kind == "preview":
            self._stack.setCurrentIndex(1)
            self._prev_header.setText(f"松手后上屏预览 · {state.speech_mode_label}")
            self._prev_rtt.setText(rtt_str)
            self._prev_text.setText(state.source_text or "正在倾听…")
        elif state.kind == "bilingual":
            self._stack.setCurrentIndex(2)
            self._bi_header.setText(f"实时双语 · {state.speech_mode_label}")
            self._bi_src.setText(state.source_text)
            self._bi_tgt.setText(state.translated_text)
        elif state.kind == "ai_processing":
            self._stack.setCurrentIndex(3)
            self._ai_title.setText(f"AI 后处理 · {state.preset_name}")
            self._ai_raw_box.setText(state.raw_text)
            self._ai_stream.setText(state.streamed_text or "正在请求模型生成…")
        elif state.kind == "done":
            self._stack.setCurrentIndex(4)
            self._done_title.setText(state.done_title)
            self._done_sub.setText(state.done_subtitle)
        elif state.kind == "ai_error":
            self._stack.setCurrentIndex(5)
            self._err_msg.setText(state.error_message)
            self._err_raw.setText(state.raw_text)

        target_size = _HUD_SIZES.get(state.kind, QSize(420, 62))
        if self._last_kind != state.kind or not self.isVisible():
            self._last_kind = state.kind
            self.resize(target_size)
            self._reposition_bottom_center(target_size)

        if not self.isVisible():
            self.show()

    def _reposition_bottom_center(self, size: QSize) -> None:
        screen = QGuiApplication.primaryScreen()
        if screen is None:
            return
        avail = screen.availableGeometry()
        x = avail.x() + (avail.width() - size.width()) // 2
        y = avail.y() + avail.height() - size.height() - 48
        self.move(x, y)
