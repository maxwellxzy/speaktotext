"""Pure-manual OpenAICompatClient tests: URL normalization, extra JSON merge, <think> stripping."""

from __future__ import annotations

import json

import httpx
import pytest

from speak_to_text.ai.openai_client import (
    OpenAICompatClient,
    OpenAICompatError,
    ThinkTagStreamFilter,
    build_request_body,
    extract_sse_content,
    normalize_chat_completions_url,
    parse_extra_json,
)
from speak_to_text.ai.presets import BUILTIN_PRESETS, PromptPresetStore
from speak_to_text.config import OpenAICompatConfig


def test_normalize_chat_completions_url() -> None:
    assert normalize_chat_completions_url("https://api.example.com/v1") == "https://api.example.com/v1/chat/completions"
    assert normalize_chat_completions_url("https://api.example.com/v1/") == "https://api.example.com/v1/chat/completions"
    assert (
        normalize_chat_completions_url("https://api.example.com/v1/chat/completions")
        == "https://api.example.com/v1/chat/completions"
    )
    with pytest.raises(OpenAICompatError):
        normalize_chat_completions_url("")
    with pytest.raises(OpenAICompatError):
        normalize_chat_completions_url("ftp://example.com/v1")


def test_extra_json_validation_and_shallow_merge() -> None:
    assert parse_extra_json("") == {}
    assert parse_extra_json('{"enable_thinking": false, "max_tokens": 256}') == {
        "enable_thinking": False,
        "max_tokens": 256,
    }
    with pytest.raises(OpenAICompatError):
        parse_extra_json("[1, 2, 3]")
    with pytest.raises(OpenAICompatError):
        parse_extra_json("{bad json")

    cfg = OpenAICompatConfig(
        base_url="https://api.example.com/v1",
        model="qwen-plus",
        temperature=0.3,
        disable_thinking=True,
        extra_json_string='{"enable_thinking": false, "top_p": 0.9}',
    )
    body = build_request_body(cfg, system_prompt="sys", user_text="usr", stream=True)
    assert body["model"] == "qwen-plus"
    assert body["enable_thinking"] is False
    assert body["top_p"] == 0.9


def test_extract_sse_ignores_reasoning_content() -> None:
    line1 = json.dumps({"choices": [{"delta": {"reasoning_content": "secret thought"}}]})
    assert extract_sse_content(line1) == (None, False)

    line2 = json.dumps({"choices": [{"delta": {"reasoning_content": "hidden", "content": "Hello"}}]})
    assert extract_sse_content(line2) == ("Hello", False)

    assert extract_sse_content("[DONE]") == (None, True)


def test_think_tag_stream_filter_across_arbitrary_chunks() -> None:
    f = ThinkTagStreamFilter()
    chunks = ["前", "缀<thi", "nk>内部推理", "过程</th", "ink>\n\n最终", "结果"]
    out = "".join(f.process(c) for c in chunks) + f.flush()
    assert out == "前缀最终结果"


@pytest.mark.asyncio
async def test_stream_chat_end_to_end_with_mock_sse() -> None:
    sse_body = (
        'data: {"choices":[{"delta":{"reasoning_content":"ignore me"}}]}\n\n'
        'data: {"choices":[{"delta":{"content":"<thi"}}]}\n\n'
        'data: {"choices":[{"delta":{"content":"nk>chain</think>\\n正式结果"}}]}\n\n'
        "data: [DONE]\n\n"
    ).encode("utf-8")

    def handler(request: httpx.Request) -> httpx.Response:
        assert str(request.url) == "https://llm.local/v1/chat/completions"
        payload = json.loads(request.content.decode("utf-8"))
        assert payload["enable_thinking"] is False
        return httpx.Response(200, content=sse_body, headers={"Content-Type": "text/event-stream"})

    client = OpenAICompatClient(transport_factory=lambda: httpx.MockTransport(handler))
    cfg = OpenAICompatConfig(base_url="https://llm.local/v1", model="test-model")
    tokens = [tok async for tok in client.stream_chat(cfg, "sk-test", "sys", "usr")]
    assert "".join(tokens) == "正式结果"


def test_presets_align_with_macos(tmp_path) -> None:
    assert [p.id for p in BUILTIN_PRESETS] == ["typo", "clean", "bullets", "formal"]
    store = PromptPresetStore(path=tmp_path / "presets.json")
    custom = store.add_custom("会议纪要", "总结要点")
    assert custom.id.startswith("custom_")
    assert store.delete_custom("typo") is False
    assert store.delete_custom(custom.id) is True
