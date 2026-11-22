"""Pure-manual OpenAI-compatible SSE client with <think> state machine & extra JSON merge."""

from __future__ import annotations

import json
import time
from collections.abc import AsyncIterator, Callable
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlparse

import httpx

from ..config import OpenAICompatConfig


class OpenAICompatError(Exception):
    """Error raised during OpenAI-compatible request construction or streaming."""


@dataclass(frozen=True)
class OpenAITestResult:
    endpoint_url: str
    latency_ms: int
    preview_text: str


class ThinkTagStreamFilter:
    """Streaming `<think>...</think>` tag stripper handling tags split across arbitrary SSE chunks."""

    _OPEN_TAG = "<think>"
    _CLOSE_TAG = "</think>"

    def __init__(self) -> None:
        self._inside_think = False
        self._pending = ""

    def process(self, chunk: str) -> str:
        if not chunk:
            return ""
        self._pending += chunk
        output: list[str] = []

        while self._pending:
            if self._inside_think:
                idx = self._pending.find(self._CLOSE_TAG)
                if idx != -1:
                    self._pending = self._pending[idx + len(self._CLOSE_TAG) :]
                    self._inside_think = False
                    self._pending = self._pending.lstrip("\r\n")
                else:
                    keep = self._longest_suffix_matching_prefix(self._pending, self._CLOSE_TAG)
                    self._pending = self._pending[-keep:] if keep > 0 else ""
                    break
            else:
                idx = self._pending.find(self._OPEN_TAG)
                if idx != -1:
                    if idx > 0:
                        output.append(self._pending[:idx])
                    self._pending = self._pending[idx + len(self._OPEN_TAG) :]
                    self._inside_think = True
                else:
                    keep = self._longest_suffix_matching_prefix(self._pending, self._OPEN_TAG)
                    if keep > 0:
                        output.append(self._pending[:-keep])
                        self._pending = self._pending[-keep:]
                    else:
                        output.append(self._pending)
                        self._pending = ""
                    break

        return "".join(output)

    def flush(self) -> str:
        if self._inside_think:
            self._pending = ""
            return ""
        rem = self._pending
        self._pending = ""
        return rem

    @staticmethod
    def _longest_suffix_matching_prefix(text: str, target: str) -> int:
        max_check = min(len(text), len(target) - 1)
        for length in range(max_check, 0, -1):
            if text.endswith(target[:length]):
                return length
        return 0


def normalize_chat_completions_url(raw: str) -> str:
    """Normalizes a user-entered Base URL into `.../chat/completions`."""
    trimmed = raw.strip().rstrip("/")
    if not trimmed:
        raise OpenAICompatError("Base URL 不能为空，请填写完整的 http/https 接口地址")
    if not trimmed.endswith("/chat/completions"):
        trimmed += "/chat/completions"
    parsed = urlparse(trimmed)
    if parsed.scheme.lower() not in ("http", "https") or not parsed.netloc:
        raise OpenAICompatError("Base URL 无效，请填写完整的 http/https 接口地址")
    return trimmed


def parse_extra_json(raw: str) -> dict[str, Any]:
    """Validates optional extra JSON string and returns a dict for shallow top-level merging."""
    trimmed = raw.strip()
    if not trimmed:
        return {}
    try:
        parsed = json.loads(trimmed)
    except json.JSONDecodeError as exc:
        raise OpenAICompatError(f"附加 JSON 参数无效: {exc.msg}") from exc
    if not isinstance(parsed, dict):
        raise OpenAICompatError('附加 JSON 参数无效: 根节点必须是 JSON 对象（例如 {"enable_thinking": false}）')
    return parsed


def build_request_body(
    config: OpenAICompatConfig,
    system_prompt: str,
    user_text: str,
    stream: bool = True,
) -> dict[str, Any]:
    """Builds JSON request body, shallow-merging `extra_json_string` when `disable_thinking` is on."""
    model = config.model.strip()
    if not model:
        raise OpenAICompatError("Model 名称不能为空")

    body: dict[str, Any] = {
        "model": model,
        "temperature": config.temperature,
        "stream": stream,
        "messages": [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_text},
        ],
    }

    if config.disable_thinking:
        extra = parse_extra_json(config.extra_json_string)
        for key, value in extra.items():
            body[key] = value

    return body


def extract_sse_content(data_payload: str) -> tuple[str | None, bool]:
    """Parses a single SSE `data: ...` payload, ignoring `reasoning_content`."""
    trimmed = data_payload.strip()
    if trimmed == "[DONE]":
        return None, True
    try:
        parsed = json.loads(trimmed)
    except json.JSONDecodeError:
        return None, False
    if not isinstance(parsed, dict):
        return None, False
    choices = parsed.get("choices")
    if not isinstance(choices, list) or not choices:
        return None, False
    first = choices[0]
    if not isinstance(first, dict):
        return None, False

    delta = first.get("delta")
    if isinstance(delta, dict):
        content = delta.get("content")
        if isinstance(content, str):
            return content, False

    message = first.get("message")
    if isinstance(message, dict):
        content = message.get("content")
        if isinstance(content, str):
            return content, False

    return None, False


TransportFactory = Callable[[], httpx.AsyncBaseTransport | None]


class OpenAICompatClient:
    """Pure-manual OpenAI-compatible SSE client (no built-in provider dropdowns or presets)."""

    def __init__(self, transport_factory: TransportFactory | None = None) -> None:
        self._transport_factory = transport_factory

    async def stream_chat(
        self,
        config: OpenAICompatConfig,
        api_key: str,
        system_prompt: str,
        user_text: str,
    ) -> AsyncIterator[str]:
        url = normalize_chat_completions_url(config.base_url)
        body = build_request_body(config, system_prompt=system_prompt, user_text=user_text, stream=True)

        headers: dict[str, str] = {
            "Content-Type": "application/json",
            "Accept": "text/event-stream",
        }
        trimmed_key = api_key.strip()
        if trimmed_key:
            headers["Authorization"] = f"Bearer {trimmed_key}"

        client_kwargs: dict[str, Any] = {"timeout": max(3.0, config.timeout_seconds)}
        if self._transport_factory is not None:
            transport = self._transport_factory()
            if transport is not None:
                client_kwargs["transport"] = transport

        think_filter = ThinkTagStreamFilter()
        emitted_any = False

        async with httpx.AsyncClient(**client_kwargs) as client:
            async with client.stream("POST", url, headers=headers, json=body) as resp:
                if resp.status_code < 200 or resp.status_code >= 300:
                    err_bytes = await resp.aread()
                    preview = err_bytes.decode("utf-8", errors="replace")[:200]
                    raise OpenAICompatError(f"HTTP {resp.status_code}: {preview}")

                async for raw_line in resp.aiter_lines():
                    line = raw_line.strip()
                    if not line or line.startswith(":"):
                        continue
                    if not line.startswith("data:"):
                        continue
                    payload = line[5:].strip()
                    delta, is_done = extract_sse_content(payload)
                    if is_done:
                        break
                    if delta:
                        clean = think_filter.process(delta)
                        if clean:
                            emitted_any = True
                            yield clean

        trailing = think_filter.flush()
        if trailing:
            emitted_any = True
            yield trailing

        if not emitted_any:
            raise OpenAICompatError("接口未返回有效文本")

    async def test_connection(self, config: OpenAICompatConfig, api_key: str) -> OpenAITestResult:
        url = normalize_chat_completions_url(config.base_url)
        start_ns = time.monotonic_ns()
        chunks: list[str] = []
        async for piece in self.stream_chat(
            config=config,
            api_key=api_key,
            system_prompt="Reply briefly to confirm the endpoint works.",
            user_text="请回复：连接正常",
        ):
            chunks.append(piece)
            if sum(len(c) for c in chunks) >= 48:
                break
        elapsed_ms = max(1, (time.monotonic_ns() - start_ns) // 1_000_000)
        return OpenAITestResult(
            endpoint_url=url,
            latency_ms=elapsed_ms,
            preview_text="".join(chunks).strip(),
        )
