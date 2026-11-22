"""LCP LiveTextDiffer tests ensuring strict backspace clamp & safe rollback."""

from __future__ import annotations

from speak_to_text.input.live_differ import LiveTextDiffer


def test_incremental_append_and_homophone_correction() -> None:
    differ = LiveTextDiffer()

    d1 = differ.diff("正在确认接口")
    assert d1.backspace_count == 0
    assert d1.append_text == "正在确认接口"

    d2 = differ.diff("正在确认接口言辞")
    assert d2.backspace_count == 0
    assert d2.append_text == "言辞"

    d3 = differ.diff("正在确认接口延迟")
    assert d3.backspace_count == 2
    assert d3.append_text == "延迟"
    assert differ.injected_text == "正在确认接口延迟"


def test_cancel_all_never_exceeds_injected_length() -> None:
    differ = LiveTextDiffer()
    differ.diff("你好世界😊")
    expected_len = len("你好世界😊")
    cancel = differ.cancel_all()
    assert cancel.backspace_count == expected_len
    assert cancel.append_text == ""
    assert differ.injected_text == ""

    # Cancelling again yields 0 backspaces
    cancel2 = differ.cancel_all()
    assert cancel2.backspace_count == 0


def test_diff_shrink_to_empty_clamps_to_injected() -> None:
    differ = LiveTextDiffer()
    differ.diff("abc")
    d = differ.diff("")
    assert d.backspace_count == 3
    assert d.append_text == ""
    assert differ.injected_text == ""
