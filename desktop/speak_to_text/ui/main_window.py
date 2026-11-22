"""System tray + 4-Tab main settings & console window aligned with docs/ui-preview.html."""

from __future__ import annotations

import asyncio
from collections.abc import Coroutine
from typing import Any

from PySide6.QtCore import Qt
from PySide6.QtGui import QAction, QCloseEvent, QColor, QIcon, QImage, QPainter, QPixmap
from PySide6.QtWidgets import (
    QApplication,
    QButtonGroup,
    QCheckBox,
    QComboBox,
    QDoubleSpinBox,
    QFrame,
    QGridLayout,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QMainWindow,
    QMenu,
    QMessageBox,
    QPlainTextEdit,
    QPushButton,
    QScrollArea,
    QSpinBox,
    QSystemTrayIcon,
    QTabWidget,
    QVBoxLayout,
    QWidget,
)

from ..ai.openai_client import parse_extra_json
from ..app_controller import AppController, AppSnapshot
from ..config import ASREngineKind, CloudASRMode, NoiseMode, SpeechMode
from ..transport.pairing_qr import generate_qr_matrix
from .floating_hud import FloatingHUDWindow
from .theme import DARK_QSS, LIGHT_QSS


def _build_app_icon() -> QIcon:
    pix = QPixmap(64, 64)
    pix.fill(Qt.GlobalColor.transparent)
    p = QPainter(pix)
    p.setRenderHint(QPainter.RenderHint.Antialiasing)
    p.setBrush(QColor("#0A66FF"))
    p.setPen(Qt.PenStyle.NoPen)
    p.drawRoundedRect(4, 4, 56, 56, 14, 14)
    p.setBrush(QColor("#FFFFFF"))
    p.drawRoundedRect(26, 16, 12, 22, 6, 6)
    p.drawRect(30, 38, 4, 8)
    p.drawRoundedRect(22, 46, 20, 4, 2, 2)
    p.end()
    return QIcon(pix)


def _qr_pixmap(text: str, size: int = 128) -> QPixmap:
    try:
        matrix = generate_qr_matrix(text)
    except Exception:
        pix = QPixmap(size, size)
        pix.fill(QColor("#FFFFFF"))
        return pix
    dim = len(matrix)
    img = QImage(dim, dim, QImage.Format.Format_RGB32)
    white = QColor("#FFFFFF").rgb()
    dark = QColor("#111318").rgb()
    for y, row in enumerate(matrix):
        for x, cell in enumerate(row):
            img.setPixel(x, y, dark if cell else white)
    return QPixmap.fromImage(img).scaled(
        size, size, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.FastTransformation
    )


class MainWindow(QMainWindow):
    """4-Tab main console & settings window with system tray residency."""

    def __init__(
        self,
        controller: AppController,
        schedule_coro: Any,
        parent: QWidget | None = None,
    ) -> None:
        super().__init__(parent)
        self.controller = controller
        self._schedule_coro = schedule_coro
        self._syncing_ui = False

        self.setWindowTitle("SpeakToText — 跨平台语音输入控制台")
        self.setMinimumSize(820, 640)
        self.resize(880, 700)
        self.setWindowIcon(_build_app_icon())

        self.hud = FloatingHUDWindow()
        self.hud.use_raw_requested.connect(self.controller.hud_use_raw_text)
        self.hud.cancel_ai_requested.connect(self.controller.hud_cancel_ai)
        self.hud.retry_ai_requested.connect(self.controller.hud_retry_ai)
        self.hud.close_error_requested.connect(lambda: self.controller.trigger_demo_hud("hidden"))

        root = QWidget()
        root.setObjectName("RootContainer")
        self.setCentralWidget(root)
        main_lay = QVBoxLayout(root)
        main_lay.setContentsMargins(14, 10, 14, 12)
        main_lay.setSpacing(8)

        # Top header strip with theme toggle
        top_bar = QHBoxLayout()
        brand = QLabel("SpeakToText Desktop")
        brand.setStyleSheet("font-size: 16px; font-weight: 700;")
        self._top_badge = QLabel("待机监听")
        self._top_badge.setStyleSheet(
            "background: rgba(217,119,6,0.14); color: #B45309; padding: 3px 10px; border-radius: 10px; font-size: 12px; font-weight: 600;"
        )
        self._theme_btn = QPushButton("深色模式" if self.controller.config.theme == "light" else "浅色模式")
        self._theme_btn.clicked.connect(self._toggle_theme)
        top_bar.addWidget(brand)
        top_bar.addWidget(self._top_badge)
        top_bar.addStretch()
        top_bar.addWidget(self._theme_btn)
        main_lay.addLayout(top_bar)

        self.tabs = QTabWidget()
        self.tabs.addTab(self._build_console_tab(), "控制台")
        self.tabs.addTab(self._build_connection_engine_tab(), "连接与引擎")
        self.tabs.addTab(self._build_ai_tab(), "AI 接口")
        self.tabs.addTab(self._build_presets_tab(), "Prompt 预设")
        main_lay.addWidget(self.tabs)

        self._setup_tray()
        self._apply_theme(self.controller.config.theme)
        self._load_fields_from_config()
        self.apply_snapshot(self.controller.snapshot)

    def _run_async(self, coro: Coroutine[Any, Any, Any]) -> None:
        self._schedule_coro(coro)

    def _setup_tray(self) -> None:
        self.tray = QSystemTrayIcon(self.windowIcon(), self)
        menu = QMenu()
        act_show = QAction("打开主控制台", self)
        act_show.triggered.connect(self._show_and_raise)
        act_quit = QAction("退出 SpeakToText", self)
        act_quit.triggered.connect(self._quit_app)
        menu.addAction(act_show)
        menu.addSeparator()
        menu.addAction(act_quit)
        self.tray.setContextMenu(menu)
        self.tray.activated.connect(self._on_tray_activated)
        self.tray.show()

    def _on_tray_activated(self, reason: QSystemTrayIcon.ActivationReason) -> None:
        if reason in (QSystemTrayIcon.ActivationReason.Trigger, QSystemTrayIcon.ActivationReason.DoubleClick):
            self._show_and_raise()

    def _show_and_raise(self) -> None:
        self.show()
        self.raise_()
        self.activateWindow()

    def _quit_app(self) -> None:
        self.tray.hide()
        self.hud.close()
        QApplication.quit()

    def closeEvent(self, event: QCloseEvent) -> None:
        if self.tray.isVisible():
            self.hide()
            event.ignore()
        else:
            event.accept()

    def _toggle_theme(self) -> None:
        next_theme = "dark" if self.controller.config.theme == "light" else "light"
        self.controller.config.theme = next_theme
        self.controller.save_config()
        self._apply_theme(next_theme)

    def _apply_theme(self, theme: str) -> None:
        app = QApplication.instance()
        if isinstance(app, QApplication):
            app.setStyleSheet(DARK_QSS if theme == "dark" else LIGHT_QSS)
        self._theme_btn.setText("浅色模式" if theme == "dark" else "深色模式")

    # --- Tab 1: Console ---

    def _build_console_tab(self) -> QWidget:
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        container = QWidget()
        lay = QVBoxLayout(container)
        lay.setSpacing(12)

        # Row 1: Connection + QR
        conn_row = QHBoxLayout()
        conn_box = QGroupBox("连接与扫码配对")
        conn_lay = QVBoxLayout(conn_box)
        self._conn_title = QLabel("等待手机连接")
        self._conn_title.setStyleSheet("font-size: 15px; font-weight: 700;")
        self._conn_sub = QLabel("TCP_NODELAY 服务监听中")
        self._conn_sub.setObjectName("MutedLabel")
        self._addr_label = QLabel("")
        self._addr_label.setObjectName("MonoLabel")
        self._adb_label = QLabel("")
        self._adb_label.setObjectName("MonoLabel")

        btn_row = QHBoxLayout()
        btn_copy_addr = QPushButton("复制局域网地址")
        btn_copy_addr.clicked.connect(
            lambda: QApplication.clipboard().setText(f"{self.controller.snapshot.local_ip}:{self.controller.snapshot.tcp_port}")
        )
        btn_copy_adb = QPushButton("复制 adb 命令")
        btn_copy_adb.clicked.connect(
            lambda: QApplication.clipboard().setText(
                f"adb reverse tcp:{self.controller.snapshot.tcp_port} tcp:{self.controller.snapshot.tcp_port}"
            )
        )
        btn_test_hud = QPushButton("测试悬浮框")
        btn_test_hud.setObjectName("PrimaryBtn")
        btn_test_hud.clicked.connect(self._cycle_demo_hud)
        btn_row.addWidget(btn_copy_addr)
        btn_row.addWidget(btn_copy_adb)
        btn_row.addStretch()
        btn_row.addWidget(btn_test_hud)

        conn_lay.addWidget(self._conn_title)
        conn_lay.addWidget(self._conn_sub)
        conn_lay.addWidget(self._addr_label)
        conn_lay.addWidget(self._adb_label)
        conn_lay.addLayout(btn_row)

        qr_box = QGroupBox("手机扫码")
        qr_lay = QVBoxLayout(qr_box)
        qr_lay.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self._qr_img = QLabel()
        self._qr_img.setFixedSize(120, 120)
        self._qr_img.setStyleSheet("background: #FFFFFF; padding: 4px; border-radius: 6px;")
        qr_lay.addWidget(self._qr_img)

        conn_row.addWidget(conn_box, 1)
        conn_row.addWidget(qr_box)
        lay.addLayout(conn_row)

        # Row 2: Quick controls
        ctrl_box = QGroupBox("快捷控制（双向实时同步手机端）")
        ctrl_lay = QVBoxLayout(ctrl_box)
        ctrl_lay.setSpacing(10)

        # Timing + Language
        top_ctrl = QHBoxLayout()
        self._live_chk = QCheckBox("边说边进输入框（取消勾选为松手后上屏）")
        self._live_chk.toggled.connect(
            lambda checked: None if self._syncing_ui else self._run_async(
                self.controller.update_config_from_desktop(live_inject=checked)
            )
        )
        top_ctrl.addWidget(self._live_chk)
        top_ctrl.addStretch()

        self._speech_combo = QComboBox()
        for mode in SpeechMode:
            self._speech_combo.addItem(mode.display_name, mode.value)
        self._speech_combo.currentIndexChanged.connect(self._on_speech_combo_changed)
        top_ctrl.addWidget(QLabel("语言与互译："))
        top_ctrl.addWidget(self._speech_combo)
        ctrl_lay.addLayout(top_ctrl)

        # Engine & Noise Mode
        eng_row = QHBoxLayout()
        eng_row.addWidget(QLabel("识别引擎："))
        self._engine_combo = QComboBox()
        for kind in ASREngineKind:
            self._engine_combo.addItem(kind.display_name, kind.value)
        self._engine_combo.currentIndexChanged.connect(self._on_engine_combo_changed)
        eng_row.addWidget(self._engine_combo)

        eng_row.addSpacing(14)
        eng_row.addWidget(QLabel("降噪模式："))
        self._noise_combo = QComboBox()
        for nm in NoiseMode:
            self._noise_combo.addItem(nm.display_name, nm.value)
        self._noise_combo.currentIndexChanged.connect(self._on_noise_combo_changed)
        eng_row.addWidget(self._noise_combo)
        eng_row.addStretch()
        ctrl_lay.addLayout(eng_row)

        # AI toggle + Preset pills
        ai_row = QHBoxLayout()
        self._console_ai_chk = QCheckBox("启用 AI 后处理")
        self._console_ai_chk.toggled.connect(
            lambda checked: None if self._syncing_ui else self._run_async(
                self.controller.update_config_from_desktop(ai_enabled=checked)
            )
        )
        ai_row.addWidget(self._console_ai_chk)
        ai_row.addStretch()
        ctrl_lay.addLayout(ai_row)

        self._preset_pills_lay = QHBoxLayout()
        self._preset_pill_group = QButtonGroup(self)
        self._preset_pill_group.setExclusive(True)
        ctrl_lay.addLayout(self._preset_pills_lay)
        lay.addWidget(ctrl_box)

        # Row 3: Latency diagnostics
        lat_box = QGroupBox("实时延迟监测（全链路毫秒级埋点）")
        lat_lay = QVBoxLayout(lat_box)
        grid = QGridLayout()
        self._lat_cells: dict[str, QLabel] = {}
        metrics_keys = [
            ("rtt", "网络 RTT"),
            ("asr_start", "ASR 启动"),
            ("first_pcm", "首帧 PCM"),
            ("first_char", "人声→首字"),
            ("finalize", "收尾定稿"),
            ("inject", "上屏写入"),
            ("total", "端到端耗时"),
            ("bottleneck", "最慢瓶颈"),
        ]
        for idx, (k, title) in enumerate(metrics_keys):
            cell = QFrame()
            cell.setStyleSheet("background: rgba(128,128,128,0.06); border-radius: 6px; padding: 4px;")
            cl = QVBoxLayout(cell)
            cl.setContentsMargins(8, 4, 8, 4)
            t_lbl = QLabel(title)
            t_lbl.setObjectName("MutedLabel")
            v_lbl = QLabel("--")
            v_lbl.setObjectName("MonoLabel")
            cl.addWidget(t_lbl)
            cl.addWidget(v_lbl)
            self._lat_cells[k] = v_lbl
            grid.addWidget(cell, idx // 4, idx % 4)
        lat_lay.addLayout(grid)
        self._lat_avg_label = QLabel("完成任意一次语音输入后，将在此展示最近 5 轮均值与瓶颈。")
        self._lat_avg_label.setObjectName("MutedLabel")
        lat_lay.addWidget(self._lat_avg_label)
        lay.addWidget(lat_box)

        # Row 4: History
        hist_box = QGroupBox("最近语音历史（双击复制）")
        hist_lay = QVBoxLayout(hist_box)
        self._history_list = QListWidget()
        self._history_list.setMaximumHeight(130)
        self._history_list.itemDoubleClicked.connect(
            lambda item: QApplication.clipboard().setText(item.data(Qt.ItemDataRole.UserRole) or item.text())
        )
        hist_lay.addWidget(self._history_list)
        lay.addWidget(hist_box)
        lay.addStretch()

        scroll.setWidget(container)
        return scroll

    # --- Tab 2: Connection & Engine ---

    def _build_connection_engine_tab(self) -> QWidget:
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        container = QWidget()
        lay = QVBoxLayout(container)
        lay.setSpacing(12)

        # Network & Token
        net_box = QGroupBox("TCP 网络与配对鉴权")
        net_grid = QGridLayout(net_box)
        self._port_spin = QSpinBox()
        self._port_spin.setRange(1024, 65535)
        self._token_edit = QLineEdit()
        self._token_edit.setPlaceholderText("留空则局域网免密直连")
        btn_save_net = QPushButton("保存端口与口令")
        btn_save_net.clicked.connect(self._save_network_settings)

        net_grid.addWidget(QLabel("TCP 监听端口："), 0, 0)
        net_grid.addWidget(self._port_spin, 0, 1)
        net_grid.addWidget(QLabel("可选配对 Token："), 1, 0)
        net_grid.addWidget(self._token_edit, 1, 1)
        net_grid.addWidget(btn_save_net, 1, 2)
        self._mdns_label = QLabel("")
        self._mdns_label.setObjectName("MutedLabel")
        net_grid.addWidget(self._mdns_label, 2, 0, 1, 3)
        lay.addWidget(net_box)

        # Sherpa Local Models + GTCRN/VoxLock
        model_box = QGroupBox("本地 Sherpa-ONNX 模型与降噪管理")
        model_lay = QVBoxLayout(model_box)
        self._model_status_label = QLabel("")
        self._denoise_status_label = QLabel("")
        self._denoise_status_label.setObjectName("MutedLabel")

        m_btns = QHBoxLayout()
        self._btn_dl_asr = QPushButton("一键下载核心 ASR 模型 (~298 MB)")
        self._btn_dl_asr.setObjectName("PrimaryBtn")
        self._btn_dl_asr.clicked.connect(self._download_asr_models)
        self._btn_dl_denoise = QPushButton("下载 GTCRN + VoxLock 降噪模型 (~76 MB)")
        self._btn_dl_denoise.clicked.connect(self._download_denoise_models)
        self._btn_enroll = QPushButton("录 4 秒本人声纹 (VoxLock)")
        self._btn_enroll.clicked.connect(self._toggle_enroll_voiceprint)
        m_btns.addWidget(self._btn_dl_asr)
        m_btns.addWidget(self._btn_dl_denoise)
        m_btns.addWidget(self._btn_enroll)

        model_lay.addWidget(self._model_status_label)
        model_lay.addWidget(self._denoise_status_label)
        model_lay.addLayout(m_btns)
        lay.addWidget(model_box)

        # Cloud OpenAI-Compatible ASR
        cloud_box = QGroupBox("云端 OpenAI 兼容 ASR (/v1/audio/transcriptions · 纯手动)")
        c_grid = QGridLayout(cloud_box)
        self._casr_url = QLineEdit()
        self._casr_url.setPlaceholderText("https://your-endpoint.example/v1")
        self._casr_key = QLineEdit()
        self._casr_key.setEchoMode(QLineEdit.EchoMode.Password)
        self._casr_model = QLineEdit()
        self._casr_model.setPlaceholderText("如 paraformer / whisper-1")
        self._casr_lang = QLineEdit()
        self._casr_lang.setPlaceholderText("zh / en / 留空自动")
        self._casr_prompt = QLineEdit()
        self._casr_prompt.setPlaceholderText("可选热词提示，如 GitHub, Claude, DeepSeek")
        self._casr_mode = QComboBox()
        for m in CloudASRMode:
            self._casr_mode.addItem(m.display_name, m.value)

        btn_reuse_ai = QPushButton("复用 AI 接口地址与 Key")
        btn_reuse_ai.clicked.connect(self._reuse_ai_for_cloud_asr)
        btn_save_casr = QPushButton("保存云端 ASR")
        btn_save_casr.clicked.connect(self._save_cloud_asr_settings)
        btn_test_casr = QPushButton("测试 Cloud ASR")
        btn_test_casr.setObjectName("PrimaryBtn")
        btn_test_casr.clicked.connect(self._test_cloud_asr)
        self._casr_test_out = QLabel("")
        self._casr_test_out.setWordWrap(True)

        c_grid.addWidget(QLabel("Base URL:"), 0, 0)
        c_grid.addWidget(self._casr_url, 0, 1, 1, 2)
        c_grid.addWidget(QLabel("API Key:"), 1, 0)
        c_grid.addWidget(self._casr_key, 1, 1, 1, 2)
        c_grid.addWidget(QLabel("Model:"), 2, 0)
        c_grid.addWidget(self._casr_model, 2, 1)
        c_grid.addWidget(QLabel("Language:"), 2, 2)
        c_grid.addWidget(self._casr_lang, 2, 3)
        c_grid.addWidget(QLabel("Prompt 热词:"), 3, 0)
        c_grid.addWidget(self._casr_prompt, 3, 1, 1, 3)
        c_grid.addWidget(QLabel("触发模式:"), 4, 0)
        c_grid.addWidget(self._casr_mode, 4, 1)
        c_grid.addWidget(btn_reuse_ai, 4, 2)
        c_grid.addWidget(btn_save_casr, 5, 1)
        c_grid.addWidget(btn_test_casr, 5, 2)
        c_grid.addWidget(self._casr_test_out, 6, 0, 1, 4)
        lay.addWidget(cloud_box)

        # Injection diagnostics
        inj_box = QGroupBox("Windows / Linux 输入法直输环境诊断")
        inj_lay = QVBoxLayout(inj_box)
        self._inj_diag_label = QLabel("")
        self._inj_diag_label.setWordWrap(True)
        self._inj_hint_label = QLabel("")
        self._inj_hint_label.setWordWrap(True)
        self._inj_hint_label.setObjectName("MutedLabel")
        btn_refresh_diag = QPushButton("刷新环境诊断")
        btn_refresh_diag.clicked.connect(self.controller.refresh_diagnostics)
        inj_lay.addWidget(self._inj_diag_label)
        inj_lay.addWidget(self._inj_hint_label)
        inj_lay.addWidget(btn_refresh_diag, alignment=Qt.AlignmentFlag.AlignLeft)
        lay.addWidget(inj_box)
        lay.addStretch()

        scroll.setWidget(container)
        return scroll

    # --- Tab 3: Pure Manual AI Interface ---

    def _build_ai_tab(self) -> QWidget:
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        container = QWidget()
        lay = QVBoxLayout(container)
        lay.setSpacing(12)

        ai_box = QGroupBox("纯手动 OpenAI 兼容接口（无预设服务商）")
        grid = QGridLayout(ai_box)

        self._ai_enable_chk = QCheckBox("启用 AI 后处理")
        self._ai_url = QLineEdit()
        self._ai_url.setPlaceholderText("https://your-endpoint.example/v1")
        self._ai_key = QLineEdit()
        self._ai_key.setEchoMode(QLineEdit.EchoMode.Password)
        self._ai_key_toggle = QPushButton("显示")
        self._ai_key_toggle.setCheckable(True)
        self._ai_key_toggle.toggled.connect(
            lambda show: (
                self._ai_key.setEchoMode(QLineEdit.EchoMode.Normal if show else QLineEdit.EchoMode.Password),
                self._ai_key_toggle.setText("隐藏" if show else "显示"),
            )
        )
        self._ai_model = QLineEdit()
        self._ai_model.setPlaceholderText("手动输入 Model ID")
        self._ai_temp = QDoubleSpinBox()
        self._ai_temp.setRange(0.0, 2.0)
        self._ai_temp.setSingleStep(0.1)
        self._ai_timeout = QDoubleSpinBox()
        self._ai_timeout.setRange(3.0, 120.0)
        self._ai_disable_thinking = QCheckBox("关闭思考模式（浅合并下方 JSON 并自动剥离 <think> 与 reasoning_content）")
        self._ai_extra_json = QPlainTextEdit()
        self._ai_extra_json.setMaximumHeight(82)
        self._ai_extra_json.textChanged.connect(self._validate_ai_extra_json)
        self._ai_json_status = QLabel("")
        self._keyring_status_label = QLabel("")
        self._keyring_status_label.setObjectName("MutedLabel")

        btn_save_ai = QPushButton("保存 AI 配置")
        btn_save_ai.clicked.connect(self._save_ai_settings)
        btn_test_ai = QPushButton("测试连接 (SSE)")
        btn_test_ai.setObjectName("PrimaryBtn")
        btn_test_ai.clicked.connect(self._test_ai_connection)
        self._ai_test_out = QLabel("")
        self._ai_test_out.setWordWrap(True)

        grid.addWidget(self._ai_enable_chk, 0, 0, 1, 3)
        grid.addWidget(QLabel("Base URL:"), 1, 0)
        grid.addWidget(self._ai_url, 1, 1, 1, 2)
        grid.addWidget(QLabel("API Key:"), 2, 0)
        grid.addWidget(self._ai_key, 2, 1)
        grid.addWidget(self._ai_key_toggle, 2, 2)
        grid.addWidget(QLabel("Model:"), 3, 0)
        grid.addWidget(self._ai_model, 3, 1, 1, 2)
        grid.addWidget(QLabel("Temperature:"), 4, 0)
        grid.addWidget(self._ai_temp, 4, 1)
        grid.addWidget(QLabel("Timeout (s):"), 5, 0)
        grid.addWidget(self._ai_timeout, 5, 1)
        grid.addWidget(self._ai_disable_thinking, 6, 0, 1, 3)
        grid.addWidget(QLabel("附加 JSON 参数:"), 7, 0)
        grid.addWidget(self._ai_extra_json, 7, 1, 1, 2)
        grid.addWidget(self._ai_json_status, 8, 1, 1, 2)
        grid.addWidget(self._keyring_status_label, 9, 0, 1, 3)
        grid.addWidget(btn_save_ai, 10, 1)
        grid.addWidget(btn_test_ai, 10, 2)
        grid.addWidget(self._ai_test_out, 11, 0, 1, 3)
        lay.addWidget(ai_box)
        lay.addStretch()

        scroll.setWidget(container)
        return scroll

    # --- Tab 4: Prompt Presets Master-Detail ---

    def _build_presets_tab(self) -> QWidget:
        page = QWidget()
        lay = QHBoxLayout(page)
        lay.setSpacing(14)

        left = QVBoxLayout()
        self._preset_list = QListWidget()
        self._preset_list.setFixedWidth(220)
        self._preset_list.currentRowChanged.connect(self._on_preset_selected)
        btn_new = QPushButton("+ 新建预设")
        btn_new.clicked.connect(self._add_custom_preset)
        left.addWidget(self._preset_list)
        left.addWidget(btn_new)

        right_card = QFrame()
        right_card.setObjectName("Card")
        right = QVBoxLayout(right_card)
        right.setContentsMargins(14, 14, 14, 14)

        hdr = QHBoxLayout()
        self._preset_kind_badge = QLabel("内置预设")
        self._btn_reset_or_delete = QPushButton("恢复默认")
        self._btn_reset_or_delete.clicked.connect(self._reset_or_delete_preset)
        hdr.addWidget(self._preset_kind_badge)
        hdr.addStretch()
        hdr.addWidget(self._btn_reset_or_delete)

        self._preset_name_edit = QLineEdit()
        self._preset_prompt_edit = QPlainTextEdit()
        btn_save_preset = QPushButton("保存预设并同步手机端")
        btn_save_preset.setObjectName("PrimaryBtn")
        btn_save_preset.clicked.connect(self._save_selected_preset)

        right.addLayout(hdr)
        right.addWidget(QLabel("预设名称："))
        right.addWidget(self._preset_name_edit)
        right.addWidget(QLabel("System Prompt 正文："))
        right.addWidget(self._preset_prompt_edit)
        right.addWidget(btn_save_preset, alignment=Qt.AlignmentFlag.AlignRight)

        lay.addLayout(left)
        lay.addWidget(right_card, 1)
        return page

    # --- State & Action Handlers ---

    def _load_fields_from_config(self) -> None:
        self.controller.ensure_keys_loaded()
        cfg = self.controller.config
        self._port_spin.setValue(cfg.tcp_port)
        self._token_edit.setText(cfg.pairing_token)
        self._casr_url.setText(cfg.cloud_asr.base_url)
        self._casr_key.setText(self.controller.cloud_asr_api_key)
        self._casr_model.setText(cfg.cloud_asr.model)
        self._casr_lang.setText(cfg.cloud_asr.language)
        self._casr_prompt.setText(cfg.cloud_asr.prompt)
        idx = self._casr_mode.findData(cfg.cloud_asr.mode)
        if idx >= 0:
            self._casr_mode.setCurrentIndex(idx)

        self._ai_enable_chk.setChecked(cfg.ai_enabled)
        self._ai_url.setText(cfg.ai.base_url)
        self._ai_key.setText(self.controller.ai_api_key)
        self._ai_model.setText(cfg.ai.model)
        self._ai_temp.setValue(cfg.ai.temperature)
        self._ai_timeout.setValue(cfg.ai.timeout_seconds)
        self._ai_disable_thinking.setChecked(cfg.ai.disable_thinking)
        self._ai_extra_json.setPlainText(cfg.ai.extra_json_string)
        self._validate_ai_extra_json()
        self._refresh_preset_master_list()

    def apply_snapshot(self, snap: AppSnapshot) -> None:
        self._syncing_ui = True
        try:
            cfg = self.controller.config
            if snap.connected:
                rtt = f"{snap.rtt_ms}ms" if snap.rtt_ms is not None else "已连接"
                ch = "蓝牙" if snap.transport == "bt" else "Wi-Fi"
                self._conn_title.setText(f"{ch} · {rtt}")
                self._conn_sub.setText(f"已连接设备：{snap.device_name}")
                self._top_badge.setText(f"{ch} · {rtt}")
            else:
                self._conn_title.setText("等待手机连接")
                self._conn_sub.setText("TCP_NODELAY 服务监听中，请用手机扫码或自动发现连接")
                self._top_badge.setText("待机监听")

            self._addr_label.setText(f"局域网 TCP: {snap.local_ip}:{snap.tcp_port}  ({snap.mdns_status.message})")
            self._adb_label.setText(f"USB 有线: adb reverse tcp:{snap.tcp_port} tcp:{snap.tcp_port}")
            self._qr_img.setPixmap(_qr_pixmap(self.controller.pairing_qr_text(), 112))
            self._mdns_label.setText(f"mDNS 状态：{snap.mdns_status.message}")

            self._live_chk.setChecked(cfg.live_inject)
            self._console_ai_chk.setChecked(cfg.ai_enabled)
            self._ai_enable_chk.setChecked(cfg.ai_enabled)

            for combo, val in (
                (self._speech_combo, cfg.speech_mode),
                (self._engine_combo, cfg.asr_engine),
                (self._noise_combo, cfg.noise_mode),
            ):
                i = combo.findData(val)
                if i >= 0 and combo.currentIndex() != i:
                    combo.setCurrentIndex(i)

            self._rebuild_preset_pills()

            if snap.model_status is not None:
                ms = snap.model_status
                self._model_status_label.setText(
                    f"ASR 核心模型 ({self.controller.model_manager.paths.root_dir})：{ms.label} ({ms.installed_size_mb} MB)"
                )
                self._denoise_status_label.setText(
                    f"GTCRN: {'已安装' if ms.gtcrn_installed else '未下载'} | "
                    f"VoxLock: {'已安装' if ms.voxlock_installed else '未下载'} | "
                    f"本人声纹: {'已录入 (4s)' if ms.voiceprint_enrolled else '未录入'}"
                )
                self._btn_enroll.setText(
                    f"录制声纹中 ({snap.voiceprint_progress_sec:.1f}/4.0s)…"
                    if snap.enrolling_voiceprint
                    else "录 4 秒本人声纹 (VoxLock)"
                )

            self._inj_diag_label.setText(f"[{self.controller.text_injector.backend_name}] {snap.injector_summary}")
            self._inj_hint_label.setText(snap.injector_hint)
            self._keyring_status_label.setText(
                snap.keyring_warning or "API Key 将加密保存于系统密钥环 (Keyring)"
            )

            latest = self.controller.latency_tracker.latest
            if latest is not None:
                self._lat_cells["rtt"].setText(f"{latest.network_rtt_ms}ms" if latest.network_rtt_ms is not None else "--")
                self._lat_cells["asr_start"].setText(f"{latest.asr_start_ms}ms")
                self._lat_cells["first_pcm"].setText(f"{latest.first_pcm_ms}ms" if latest.first_pcm_ms is not None else "--")
                self._lat_cells["first_char"].setText(
                    f"{latest.first_speech_pcm_to_first_char_ms}ms"
                    if latest.first_speech_pcm_to_first_char_ms is not None
                    else "--"
                )
                self._lat_cells["finalize"].setText(f"{latest.finalize_ms}ms")
                self._lat_cells["inject"].setText(f"{latest.inject_ms}ms")
                self._lat_cells["total"].setText(f"{latest.total_end_to_end_ms}ms")
                self._lat_cells["bottleneck"].setText(latest.bottleneck_summary)
                tr = self.controller.latency_tracker
                self._lat_avg_label.setText(
                    f"近 {len(tr.samples)} 轮均值：ASR启动 {tr.avg_asr_start_ms or 0}ms · "
                    f"定稿 {tr.avg_finalize_ms or 0}ms · 上屏 {tr.avg_inject_ms or 0}ms"
                )

            self._history_list.clear()
            for item in snap.history:
                lw_item = QListWidgetItem(f"[{item.timestamp} · {item.mode_display}] {item.text}")
                lw_item.setData(Qt.ItemDataRole.UserRole, item.text)
                self._history_list.addItem(lw_item)

            self.hud.apply_state(snap.hud)
        finally:
            self._syncing_ui = False

    def _rebuild_preset_pills(self) -> None:
        while self._preset_pills_lay.count():
            item = self._preset_pills_lay.takeAt(0)
            w = item.widget()
            if w is not None:
                self._preset_pill_group.removeButton(w)  # type: ignore[arg-type]
                w.deleteLater()

        active_id = self.controller.preset_store.active_preset_id
        for preset in self.controller.preset_store.presets:
            btn = QPushButton(preset.pill_label)
            btn.setCheckable(True)
            btn.setChecked(preset.id == active_id)
            btn.clicked.connect(
                lambda _checked=False, pid=preset.id: self._run_async(
                    self.controller.update_config_from_desktop(ai_enabled=True, active_preset_id=pid)
                )
            )
            self._preset_pill_group.addButton(btn)
            self._preset_pills_lay.addWidget(btn)
        self._preset_pills_lay.addStretch()

    def _cycle_demo_hud(self) -> None:
        order = ["compact", "preview", "bilingual", "ai_processing", "done", "ai_error", "hidden"]
        cur = self.controller.snapshot.hud.kind
        nxt = order[(order.index(cur) + 1) % len(order)] if cur in order else "compact"
        self.controller.trigger_demo_hud(nxt)

    def _on_speech_combo_changed(self, _idx: int) -> None:
        if not self._syncing_ui:
            val = self._speech_combo.currentData()
            self._run_async(self.controller.update_config_from_desktop(speech_mode=val))

    def _on_engine_combo_changed(self, _idx: int) -> None:
        if not self._syncing_ui:
            self.controller.config.asr_engine = str(self._engine_combo.currentData())
            self.controller.save_config()

    def _on_noise_combo_changed(self, _idx: int) -> None:
        if not self._syncing_ui:
            val = str(self._noise_combo.currentData())
            self._run_async(self.controller.update_config_from_desktop(noise_mode=val))

    def _save_network_settings(self) -> None:
        self.controller.config.tcp_port = self._port_spin.value()
        self.controller.config.pairing_token = self._token_edit.text().strip()
        self.controller.save_config()
        QMessageBox.information(self, "已保存", "端口与配对口令已保存（新端口将在重启应用后生效）。")

    def _download_asr_models(self) -> None:
        self._btn_dl_asr.setEnabled(False)
        self._btn_dl_asr.setText("正在下载 ASR 模型…")

        async def _work() -> None:
            try:
                await asyncio.to_thread(self.controller.model_manager.download_missing_asr_models)
                self.controller.refresh_diagnostics()
            except Exception as exc:
                self._model_status_label.setText(f"下载失败：{exc}")
            finally:
                self._btn_dl_asr.setEnabled(True)
                self._btn_dl_asr.setText("一键下载核心 ASR 模型 (~298 MB)")

        self._run_async(_work())

    def _download_denoise_models(self) -> None:
        self._btn_dl_denoise.setEnabled(False)
        self._btn_dl_denoise.setText("正在下载降噪模型…")

        async def _work() -> None:
            try:
                await asyncio.to_thread(self.controller.model_manager.download_denoise_models, True)
                self.controller.refresh_diagnostics()
            except Exception as exc:
                self._denoise_status_label.setText(f"降噪模型下载失败：{exc}")
            finally:
                self._btn_dl_denoise.setEnabled(True)
                self._btn_dl_denoise.setText("下载 GTCRN + VoxLock 降噪模型 (~76 MB)")

        self._run_async(_work())

    def _toggle_enroll_voiceprint(self) -> None:
        armed = not self.controller.snapshot.enrolling_voiceprint
        self.controller.arm_voiceprint_enrollment(armed)
        if armed:
            QMessageBox.information(
                self,
                "声纹录入就绪",
                "请在已连接的手机端按住说话 4 秒，系统将自动截取并保存为 VoxLock 本人声纹。",
            )

    def _reuse_ai_for_cloud_asr(self) -> None:
        self._casr_url.setText(self._ai_url.text())
        self._casr_key.setText(self._ai_key.text())

    def _save_cloud_asr_settings(self) -> None:
        cfg = self.controller.config.cloud_asr
        cfg.base_url = self._casr_url.text().strip()
        cfg.model = self._casr_model.text().strip()
        cfg.language = self._casr_lang.text().strip()
        cfg.prompt = self._casr_prompt.text().strip()
        cfg.mode = str(self._casr_mode.currentData())
        self.controller.save_cloud_asr_api_key(self._casr_key.text().strip())
        self.controller.save_config()

    def _test_cloud_asr(self) -> None:
        self._save_cloud_asr_settings()
        self._casr_test_out.setText("正在测试 Cloud ASR 接口…")

        async def _work() -> None:
            try:
                res = await self.controller.test_cloud_asr_connection()
                self._casr_test_out.setText(
                    f"✓ HTTP {res.status_code} · {res.latency_ms}ms · {res.endpoint_url} · {res.preview_text}"
                )
            except Exception as exc:
                self._casr_test_out.setText(f"✕ 连接失败：{exc}")

        self._run_async(_work())

    def _validate_ai_extra_json(self) -> bool:
        raw = self._ai_extra_json.toPlainText().strip()
        if not raw:
            self._ai_json_status.setText("✓ 为空（不附加额外 JSON 字段）")
            return True
        try:
            parse_extra_json(raw)
            self._ai_json_status.setText("✓ JSON 格式有效（将浅合并至请求体）")
            return True
        except Exception as exc:
            self._ai_json_status.setText(f"✕ {exc}")
            return False

    def _save_ai_settings(self) -> None:
        cfg = self.controller.config
        cfg.ai_enabled = self._ai_enable_chk.isChecked()
        cfg.ai.base_url = self._ai_url.text().strip()
        cfg.ai.model = self._ai_model.text().strip()
        cfg.ai.temperature = float(self._ai_temp.value())
        cfg.ai.timeout_seconds = float(self._ai_timeout.value())
        cfg.ai.disable_thinking = self._ai_disable_thinking.isChecked()
        cfg.ai.extra_json_string = self._ai_extra_json.toPlainText().strip()
        self.controller.save_ai_api_key(self._ai_key.text().strip())
        self.controller.save_config()
        self._run_async(self.controller.update_config_from_desktop(ai_enabled=cfg.ai_enabled))

    def _test_ai_connection(self) -> None:
        self._save_ai_settings()
        self._ai_test_out.setText("正在发起 SSE 测试请求…")

        async def _work() -> None:
            try:
                res = await self.controller.test_ai_connection()
                self._ai_test_out.setText(
                    f"✓ 连接成功 · {res.latency_ms}ms · POST {res.endpoint_url}\n返回：{res.preview_text}"
                )
            except Exception as exc:
                self._ai_test_out.setText(f"✕ 连接失败：{exc}")

        self._run_async(_work())

    # --- Preset Master-Detail ---

    def _refresh_preset_master_list(self) -> None:
        self._preset_list.clear()
        for p in self.controller.preset_store.presets:
            tag = "[内置]" if p.is_builtin else "[自定义]"
            item = QListWidgetItem(f"{tag} {p.name or '未命名'}")
            item.setData(Qt.ItemDataRole.UserRole, p.id)
            self._preset_list.addItem(item)
        if self._preset_list.count() > 0:
            self._preset_list.setCurrentRow(0)

    def _on_preset_selected(self, row: int) -> None:
        if row < 0 or row >= len(self.controller.preset_store.presets):
            return
        preset = self.controller.preset_store.presets[row]
        self._preset_kind_badge.setText("内置预设" if preset.is_builtin else "自定义预设")
        self._btn_reset_or_delete.setText("恢复默认" if preset.is_builtin else "删除预设")
        self._preset_name_edit.setText(preset.name)
        self._preset_prompt_edit.setPlainText(preset.system_prompt)

    def _add_custom_preset(self) -> None:
        self.controller.preset_store.add_custom()
        self._refresh_preset_master_list()
        self._preset_list.setCurrentRow(self._preset_list.count() - 1)
        self._run_async(self.controller.update_config_from_desktop(sync_presets=True))

    def _save_selected_preset(self) -> None:
        row = self._preset_list.currentRow()
        if row < 0:
            return
        preset = self.controller.preset_store.presets[row]
        self.controller.preset_store.update(
            preset.id,
            self._preset_name_edit.text().strip() or preset.name,
            self._preset_prompt_edit.toPlainText(),
        )
        self._refresh_preset_master_list()
        self._preset_list.setCurrentRow(row)
        self._run_async(self.controller.update_config_from_desktop(sync_presets=True))

    def _reset_or_delete_preset(self) -> None:
        row = self._preset_list.currentRow()
        if row < 0:
            return
        preset = self.controller.preset_store.presets[row]
        if preset.is_builtin:
            self.controller.preset_store.reset_builtin(preset.id)
        else:
            self.controller.preset_store.delete_custom(preset.id)
        self._refresh_preset_master_list()
        self._run_async(self.controller.update_config_from_desktop(sync_presets=True))
