"""Windows pure-ctypes SendInput text injector with multiline clipboard protection."""

from __future__ import annotations

import ctypes
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass

from .text_injector import TextInjector

INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004
VK_BACK = 0x08
VK_CONTROL = 0x11
VK_V = 0x56
CF_UNICODETEXT = 13
GMEM_MOVEABLE = 0x0002


def encode_utf16_code_units(text: str) -> list[int]:
    """Converts Python str into UTF-16 code units (handling non-BMP surrogate pairs)."""
    raw = text.encode("utf-16-le")
    return [int.from_bytes(raw[i : i + 2], "little") for i in range(0, len(raw), 2)]


@dataclass(frozen=True)
class KeyEventSpec:
    vk: int = 0
    scan: int = 0
    flags: int = 0


def build_backspace_specs(count: int) -> list[KeyEventSpec]:
    specs: list[KeyEventSpec] = []
    for _ in range(max(0, count)):
        specs.append(KeyEventSpec(vk=VK_BACK, scan=0, flags=0))
        specs.append(KeyEventSpec(vk=VK_BACK, scan=0, flags=KEYEVENTF_KEYUP))
    return specs


def build_unicode_specs(text: str) -> list[KeyEventSpec]:
    specs: list[KeyEventSpec] = []
    for unit in encode_utf16_code_units(text):
        specs.append(KeyEventSpec(vk=0, scan=unit, flags=KEYEVENTF_UNICODE))
        specs.append(KeyEventSpec(vk=0, scan=unit, flags=KEYEVENTF_UNICODE | KEYEVENTF_KEYUP))
    return specs


def build_ctrl_v_specs() -> list[KeyEventSpec]:
    return [
        KeyEventSpec(vk=VK_CONTROL, scan=0, flags=0),
        KeyEventSpec(vk=ord("V"), scan=0, flags=0),
        KeyEventSpec(vk=ord("V"), scan=0, flags=KEYEVENTF_KEYUP),
        KeyEventSpec(vk=VK_CONTROL, scan=0, flags=KEYEVENTF_KEYUP),
    ]


class Win32TextInjector(TextInjector):
    """Uses Win32 `SendInput` (`KEYEVENTF_UNICODE`) for single-line live typing,
    and clipboard backup/restore + `Ctrl+V` for multiline text containing newlines
    (preventing chat apps from accidentally submitting on Enter).
    """

    def __init__(
        self,
        send_specs_fn: Callable[[list[KeyEventSpec]], None] | None = None,
        get_clipboard_fn: Callable[[], str | None] | None = None,
        set_clipboard_fn: Callable[[str], None] | None = None,
        restore_delay_sec: float = 0.06,
    ) -> None:
        self._send_specs_fn = send_specs_fn or self._native_send_specs
        self._get_clipboard_fn = get_clipboard_fn or self._native_get_clipboard
        self._set_clipboard_fn = set_clipboard_fn or self._native_set_clipboard
        self._restore_delay_sec = restore_delay_sec

    @property
    def backend_name(self) -> str:
        return "win32-sendinput"

    def diagnose(self) -> tuple[bool, str]:
        if not sys.platform.startswith("win"):
            return False, "当前非 Windows 系统（Win32 SendInput 仅用于 Windows 10/11）"
        return True, "Win32 SendInput (KEYEVENTF_UNICODE + 剪贴板多行保护) 就绪"

    def apply_diff(self, backspace_count: int, append_text: str) -> None:
        if backspace_count > 0:
            self._send_specs_fn(build_backspace_specs(backspace_count))

        if not append_text:
            return

        if "\n" in append_text or "\r" in append_text:
            normalized = append_text.replace("\r\n", "\n").replace("\r", "\n")
            self._paste_with_clipboard_backup(normalized)
        else:
            self._send_specs_fn(build_unicode_specs(append_text))

    def _paste_with_clipboard_backup(self, text: str) -> None:
        previous: str | None = None
        try:
            previous = self._get_clipboard_fn()
        except Exception:
            previous = None

        self._set_clipboard_fn(text)
        self._send_specs_fn(build_ctrl_v_specs())
        if self._restore_delay_sec > 0:
            time.sleep(self._restore_delay_sec)

        if previous is not None:
            try:
                self._set_clipboard_fn(previous)
            except Exception:
                pass

    @staticmethod
    def _native_send_specs(specs: list[KeyEventSpec]) -> None:
        if not specs or not sys.platform.startswith("win"):
            return

        ULONG_PTR = ctypes.c_uint64 if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_uint32

        class KEYBDINPUT(ctypes.Structure):
            _fields_ = [
                ("wVk", ctypes.c_uint16),
                ("wScan", ctypes.c_uint16),
                ("dwFlags", ctypes.c_uint32),
                ("time", ctypes.c_uint32),
                ("dwExtraInfo", ULONG_PTR),
            ]

        class MOUSEINPUT(ctypes.Structure):
            _fields_ = [
                ("dx", ctypes.c_int32),
                ("dy", ctypes.c_int32),
                ("mouseData", ctypes.c_uint32),
                ("dwFlags", ctypes.c_uint32),
                ("time", ctypes.c_uint32),
                ("dwExtraInfo", ULONG_PTR),
            ]

        class HARDWAREINPUT(ctypes.Structure):
            _fields_ = [
                ("uMsg", ctypes.c_uint32),
                ("wParamL", ctypes.c_uint16),
                ("wParamH", ctypes.c_uint16),
            ]

        class _INPUT_UNION(ctypes.Union):
            _fields_ = [
                ("mi", MOUSEINPUT),
                ("ki", KEYBDINPUT),
                ("hi", HARDWAREINPUT),
            ]

        class INPUT(ctypes.Structure):
            _fields_ = [
                ("type", ctypes.c_uint32),
                ("union", _INPUT_UNION),
            ]

        user32 = ctypes.windll.user32  # type: ignore[attr-defined]
        arr = (INPUT * len(specs))()
        for idx, spec in enumerate(specs):
            arr[idx].type = INPUT_KEYBOARD
            arr[idx].union.ki = KEYBDINPUT(
                wVk=spec.vk,
                wScan=spec.scan,
                dwFlags=spec.flags,
                time=0,
                dwExtraInfo=0,
            )
        user32.SendInput(len(specs), arr, ctypes.sizeof(INPUT))

    @staticmethod
    def _native_get_clipboard() -> str | None:
        if not sys.platform.startswith("win"):
            return None
        user32 = ctypes.windll.user32  # type: ignore[attr-defined]
        kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
        if not user32.OpenClipboard(None):
            return None
        try:
            if not user32.IsClipboardFormatAvailable(CF_UNICODETEXT):
                return None
            handle = user32.GetClipboardData(CF_UNICODETEXT)
            if not handle:
                return None
            ptr = kernel32.GlobalLock(handle)
            if not ptr:
                return None
            try:
                return ctypes.wstring_at(ptr)
            finally:
                kernel32.GlobalUnlock(handle)
        finally:
            user32.CloseClipboard()

    @staticmethod
    def _native_set_clipboard(text: str) -> None:
        if not sys.platform.startswith("win"):
            return
        user32 = ctypes.windll.user32  # type: ignore[attr-defined]
        kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
        encoded = text.encode("utf-16-le") + b"\x00\x00"
        h_mem = kernel32.GlobalAlloc(GMEM_MOVEABLE, len(encoded))
        if not h_mem:
            return
        ptr = kernel32.GlobalLock(h_mem)
        if not ptr:
            kernel32.GlobalFree(h_mem)
            return
        ctypes.memmove(ptr, encoded, len(encoded))
        kernel32.GlobalUnlock(h_mem)

        if not user32.OpenClipboard(None):
            kernel32.GlobalFree(h_mem)
            return
        try:
            user32.EmptyClipboard()
            if not user32.SetClipboardData(CF_UNICODETEXT, h_mem):
                kernel32.GlobalFree(h_mem)
        finally:
            user32.CloseClipboard()
