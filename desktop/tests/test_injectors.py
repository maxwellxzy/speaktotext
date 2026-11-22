"""Win32 SendInput & Linux X11/Wayland text injector routing, multiline clipboard, and diagnostics tests."""

from __future__ import annotations

from speak_to_text.input.linux_injector import LinuxTextInjector, diagnose_linux_environment
from speak_to_text.input.win32_injector import (
    KEYEVENTF_KEYUP,
    KEYEVENTF_UNICODE,
    VK_BACK,
    VK_CONTROL,
    Win32TextInjector,
    encode_utf16_code_units,
)


def test_win32_singleline_unicode_and_backspace_specs() -> None:
    sent_batches = []
    injector = Win32TextInjector(
        send_specs_fn=lambda batch: sent_batches.append(batch),
        get_clipboard_fn=lambda: "old",
        set_clipboard_fn=lambda _t: None,
        restore_delay_sec=0.0,
    )

    # Non-BMP emoji splits into 2 UTF-16 surrogate units (4 events: down/up each)
    units = encode_utf16_code_units("A😀")
    assert len(units) == 3

    injector.apply_diff(backspace_count=2, append_text="你好")
    assert len(sent_batches) == 2
    bs_batch, uni_batch = sent_batches
    assert len(bs_batch) == 4  # 2 * (down + up)
    assert all(s.vk == VK_BACK for s in bs_batch)
    assert bs_batch[1].flags == KEYEVENTF_KEYUP
    assert len(uni_batch) == 4  # 2 chars * (down + up)
    assert all(s.flags & KEYEVENTF_UNICODE for s in uni_batch)


def test_win32_multiline_uses_clipboard_backup_and_ctrl_v() -> None:
    clipboard_state = {"value": "user-previous-clip"}
    clipboard_log: list[str] = []
    sent_batches = []

    def get_clip():
        return clipboard_state["value"]

    def set_clip(val: str):
        clipboard_state["value"] = val
        clipboard_log.append(val)

    injector = Win32TextInjector(
        send_specs_fn=lambda batch: sent_batches.append(batch),
        get_clipboard_fn=get_clip,
        set_clipboard_fn=set_clip,
        restore_delay_sec=0.0,
    )

    injector.apply_diff(backspace_count=0, append_text="第一行\r\n第二行")
    # Clipboard set to normalized text then restored to original
    assert clipboard_log == ["第一行\n第二行", "user-previous-clip"]
    assert clipboard_state["value"] == "user-previous-clip"
    # Sent Ctrl+V sequence
    assert len(sent_batches) == 1
    ctrl_v = sent_batches[0]
    assert [s.vk for s in ctrl_v] == [VK_CONTROL, ord("V"), ord("V"), VK_CONTROL]


def test_linux_wayland_and_x11_detection_and_commands() -> None:
    wayland_diag = diagnose_linux_environment(
        env={"WAYLAND_DISPLAY": "wayland-0", "XDG_SESSION_TYPE": "wayland"},
        which_fn=lambda name: f"/usr/bin/{name}" if name in {"wtype", "wl-copy", "wl-paste"} else None,
    )
    assert wayland_diag.session_type == "wayland"
    assert wayland_diag.ready is True
    assert wayland_diag.typing_tool == "wtype"
    assert wayland_diag.clipboard_tool == "wl-copy"

    cmds: list[tuple[list[str], str | None]] = []

    def fake_run(cmd: list[str], stdin_text: str | None):
        cmds.append((cmd, stdin_text))
        if cmd[:1] == ["wl-paste"]:
            return 0, "prev-wayland-clip"
        return 0, ""

    wl_injector = LinuxTextInjector(diagnostics=wayland_diag, run_cmd=fake_run, restore_delay_sec=0.0)
    wl_injector.apply_diff(backspace_count=2, append_text="hello")
    assert cmds[0] == (["wtype", "-k", "BackSpace", "-k", "BackSpace"], None)
    assert cmds[1] == (["wtype", "--", "hello"], None)

    cmds.clear()
    wl_injector.apply_diff(backspace_count=0, append_text="line1\nline2")
    assert cmds == [
        (["wl-paste", "--no-newline"], None),
        (["wl-copy"], "line1\nline2"),
        (["wtype", "-M", "ctrl", "v", "-m", "ctrl"], None),
        (["wl-copy"], "prev-wayland-clip"),
    ]

    x11_diag = diagnose_linux_environment(
        env={"DISPLAY": ":0", "XDG_SESSION_TYPE": "x11"},
        which_fn=lambda name: f"/usr/bin/{name}" if name in {"xdotool", "xclip"} else None,
    )
    assert x11_diag.session_type == "x11"
    assert x11_diag.ready is True
    x11_injector = LinuxTextInjector(diagnostics=x11_diag, run_cmd=fake_run, restore_delay_sec=0.0)
    assert x11_injector.build_backspace_command(3) == ["xdotool", "key", "--clearmodifiers", "--repeat", "3", "BackSpace"]
    assert x11_injector.build_type_command("测试") == ["xdotool", "type", "--clearmodifiers", "--delay", "0", "--", "测试"]

    missing_diag = diagnose_linux_environment(env={"DISPLAY": ":0"}, which_fn=lambda _n: None)
    assert missing_diag.ready is False
    assert "xdotool" in missing_diag.summary
