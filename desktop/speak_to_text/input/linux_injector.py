"""Linux X11 / Wayland text injector with dependency diagnostics and multiline clipboard paste."""

from __future__ import annotations

import os
import shutil
import subprocess
import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass

from .text_injector import TextInjector


@dataclass(frozen=True)
class LinuxEnvironmentDiagnostics:
    session_type: str  # "wayland" | "x11" | "headless"
    typing_tool: str | None
    clipboard_tool: str | None
    paste_tool: str | None
    ready: bool
    summary: str
    install_hint: str


def diagnose_linux_environment(
    env: Mapping[str, str] | None = None,
    which_fn: Callable[[str], str | None] = shutil.which,
) -> LinuxEnvironmentDiagnostics:
    environ = env if env is not None else os.environ
    session_env = (environ.get("XDG_SESSION_TYPE") or "").strip().lower()
    has_wayland = bool(environ.get("WAYLAND_DISPLAY")) or session_env == "wayland"
    has_x11 = bool(environ.get("DISPLAY")) or session_env == "x11"

    if has_wayland:
        session_type = "wayland"
        typing_tool = "wtype" if which_fn("wtype") else ("ydotool" if which_fn("ydotool") else None)
        clipboard_tool = "wl-copy" if (which_fn("wl-copy") and which_fn("wl-paste")) else ("wl-copy" if which_fn("wl-copy") else None)
        paste_tool = typing_tool
        missing: list[str] = []
        if not typing_tool:
            missing.append("wtype (或 ydotool)")
        if not clipboard_tool:
            missing.append("wl-clipboard (wl-copy/wl-paste)")
        ready = typing_tool is not None
        summary = (
            f"Wayland 会话：typing={typing_tool or '缺失'}, clipboard={clipboard_tool or '缺失'}"
            if ready
            else f"Wayland 缺少文本注入工具：{', '.join(missing)}"
        )
        hint = "Ubuntu/Debian: sudo apt install wtype wl-clipboard | Arch: sudo pacman -S wtype wl-clipboard"
        return LinuxEnvironmentDiagnostics(
            session_type=session_type,
            typing_tool=typing_tool,
            clipboard_tool=clipboard_tool,
            paste_tool=paste_tool,
            ready=ready,
            summary=summary,
            install_hint=hint,
        )

    if has_x11:
        session_type = "x11"
        typing_tool = "xdotool" if which_fn("xdotool") else None
        clipboard_tool = "xclip" if which_fn("xclip") else ("xsel" if which_fn("xsel") else None)
        paste_tool = typing_tool
        ready = typing_tool is not None
        missing_x: list[str] = []
        if not typing_tool:
            missing_x.append("xdotool")
        if not clipboard_tool:
            missing_x.append("xclip (或 xsel)")
        summary = (
            f"X11 会话：typing={typing_tool}, clipboard={clipboard_tool or '缺失(多行将回退逐字输入)'}"
            if ready
            else f"X11 缺少文本注入工具：{', '.join(missing_x)}"
        )
        hint = "Ubuntu/Debian: sudo apt install xdotool xclip | Arch: sudo pacman -S xdotool xclip"
        return LinuxEnvironmentDiagnostics(
            session_type=session_type,
            typing_tool=typing_tool,
            clipboard_tool=clipboard_tool,
            paste_tool=paste_tool,
            ready=ready,
            summary=summary,
            install_hint=hint,
        )

    return LinuxEnvironmentDiagnostics(
        session_type="headless",
        typing_tool=None,
        clipboard_tool=None,
        paste_tool=None,
        ready=False,
        summary="未检测到 DISPLAY 或 WAYLAND_DISPLAY（无桌面环境，已自动降级为 Dry-Run）",
        install_hint="X11 需安装 xdotool + xclip；Wayland 需安装 wtype + wl-clipboard",
    )


CommandRunner = Callable[[list[str], str | None], tuple[int, str]]


def _default_run_command(cmd: list[str], stdin_text: str | None = None) -> tuple[int, str]:
    proc = subprocess.run(
        cmd,
        input=stdin_text,
        text=True,
        capture_output=True,
        timeout=5.0,
        check=False,
    )
    return proc.returncode, proc.stdout


class LinuxTextInjector(TextInjector):
    """Auto-detecting Wayland (`wtype`/`ydotool` + `wl-copy`) & X11 (`xdotool` + `xclip`/`xsel`) injector."""

    def __init__(
        self,
        diagnostics: LinuxEnvironmentDiagnostics | None = None,
        run_cmd: CommandRunner | None = None,
        restore_delay_sec: float = 0.06,
    ) -> None:
        self._diag = diagnostics or diagnose_linux_environment()
        self._run_cmd = run_cmd or _default_run_command
        self._restore_delay_sec = restore_delay_sec

    @property
    def diagnostics(self) -> LinuxEnvironmentDiagnostics:
        return self._diag

    @property
    def backend_name(self) -> str:
        return f"linux-{self._diag.session_type}-{self._diag.typing_tool or 'none'}"

    def diagnose(self) -> tuple[bool, str]:
        if self._diag.ready:
            return True, self._diag.summary
        return False, f"{self._diag.summary}（建议：{self._diag.install_hint}）"

    def build_backspace_command(self, count: int) -> list[str] | None:
        if count <= 0 or not self._diag.typing_tool:
            return None
        tool = self._diag.typing_tool
        if tool == "xdotool":
            return ["xdotool", "key", "--clearmodifiers", "--repeat", str(count), "BackSpace"]
        if tool == "wtype":
            cmd = ["wtype"]
            for _ in range(count):
                cmd.extend(["-k", "BackSpace"])
            return cmd
        if tool == "ydotool":
            # Linux input keycode 14 = KEY_BACKSPACE
            cmd = ["ydotool", "key"]
            for _ in range(count):
                cmd.extend(["14:1", "14:0"])
            return cmd
        return None

    def build_type_command(self, text: str) -> list[str] | None:
        if not text or not self._diag.typing_tool:
            return None
        tool = self._diag.typing_tool
        if tool == "xdotool":
            return ["xdotool", "type", "--clearmodifiers", "--delay", "0", "--", text]
        if tool == "wtype":
            return ["wtype", "--", text]
        if tool == "ydotool":
            return ["ydotool", "type", "--key-delay", "0", "--", text]
        return None

    def build_paste_key_command(self) -> list[str] | None:
        tool = self._diag.typing_tool
        if tool == "xdotool":
            return ["xdotool", "key", "--clearmodifiers", "ctrl+v"]
        if tool == "wtype":
            return ["wtype", "-M", "ctrl", "v", "-m", "ctrl"]
        if tool == "ydotool":
            # 29 = KEY_LEFTCTRL, 47 = KEY_V
            return ["ydotool", "key", "29:1", "47:1", "47:0", "29:0"]
        return None

    def apply_diff(self, backspace_count: int, append_text: str) -> None:
        if not self._diag.ready:
            return

        if backspace_count > 0:
            bs_cmd = self.build_backspace_command(backspace_count)
            if bs_cmd:
                self._run_cmd(bs_cmd, None)

        if not append_text:
            return

        if ("\n" in append_text or "\r" in append_text) and self._diag.clipboard_tool:
            normalized = append_text.replace("\r\n", "\n").replace("\r", "\n")
            self._paste_with_clipboard_backup(normalized)
        else:
            type_cmd = self.build_type_command(append_text)
            if type_cmd:
                self._run_cmd(type_cmd, None)

    def _get_clipboard(self) -> str | None:
        clip = self._diag.clipboard_tool
        if clip == "wl-copy":
            rc, out = self._run_cmd(["wl-paste", "--no-newline"], None)
            return out if rc == 0 else None
        if clip == "xclip":
            rc, out = self._run_cmd(["xclip", "-selection", "clipboard", "-o"], None)
            return out if rc == 0 else None
        if clip == "xsel":
            rc, out = self._run_cmd(["xsel", "--clipboard", "--output"], None)
            return out if rc == 0 else None
        return None

    def _set_clipboard(self, text: str) -> None:
        clip = self._diag.clipboard_tool
        if clip == "wl-copy":
            self._run_cmd(["wl-copy"], text)
        elif clip == "xclip":
            self._run_cmd(["xclip", "-selection", "clipboard", "-i"], text)
        elif clip == "xsel":
            self._run_cmd(["xsel", "--clipboard", "--input"], text)

    def _paste_with_clipboard_backup(self, text: str) -> None:
        previous = self._get_clipboard()
        self._set_clipboard(text)
        paste_cmd = self.build_paste_key_command()
        if paste_cmd:
            self._run_cmd(paste_cmd, None)
        if self._restore_delay_sec > 0:
            time.sleep(self._restore_delay_sec)
        if previous is not None:
            self._set_clipboard(previous)
