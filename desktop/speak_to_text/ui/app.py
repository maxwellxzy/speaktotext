"""PySide6 + asyncio event-loop bridge (runs asyncio in a background thread cleanly)."""

from __future__ import annotations

import asyncio
import sys
import threading
from collections.abc import Coroutine
from typing import Any

from PySide6.QtCore import QObject, Signal
from PySide6.QtWidgets import QApplication

from ..app_controller import AppController, AppSnapshot
from .main_window import MainWindow


class _UiBridge(QObject):
    snapshot_changed = Signal(object)


def run_desktop_app(controller: AppController | None = None, start_minimized: bool = False) -> int:
    app = QApplication.instance()
    owns_app = app is None
    if app is None:
        app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(False)

    ctrl = controller or AppController()
    loop = asyncio.new_event_loop()
    bridge = _UiBridge()

    def _schedule(coro: Coroutine[Any, Any, Any]) -> None:
        asyncio.run_coroutine_threadsafe(coro, loop)

    window = MainWindow(controller=ctrl, schedule_coro=_schedule)
    bridge.snapshot_changed.connect(window.apply_snapshot)
    ctrl.subscribe(lambda snap: bridge.snapshot_changed.emit(snap))

    ready_evt = threading.Event()

    def _loop_thread() -> None:
        asyncio.set_event_loop(loop)
        loop.run_until_complete(ctrl.start_services())
        ready_evt.set()
        try:
            loop.run_forever()
        finally:
            loop.run_until_complete(ctrl.stop_services())
            loop.close()

    thread = threading.Thread(target=_loop_thread, name="speaktotext-asyncio", daemon=True)
    thread.start()
    ready_evt.wait(timeout=5.0)

    if not start_minimized:
        window.show()

    rc = app.exec() if owns_app else 0
    loop.call_soon_threadsafe(loop.stop)
    thread.join(timeout=2.0)
    return int(rc)
