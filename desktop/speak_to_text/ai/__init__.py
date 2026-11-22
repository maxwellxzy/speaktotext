"""Pure-manual OpenAI-compatible AI post-processing, presets, and secure keyring storage."""

from .keyring_store import KeyringResult, KeyringStore
from .openai_client import (
    OpenAICompatClient,
    OpenAICompatError,
    OpenAITestResult,
    ThinkTagStreamFilter,
    build_request_body,
    extract_sse_content,
    normalize_chat_completions_url,
    parse_extra_json,
)
from .presets import BUILTIN_PRESETS, PromptPreset, PromptPresetStore

__all__ = [
    "BUILTIN_PRESETS",
    "KeyringResult",
    "KeyringStore",
    "OpenAICompatClient",
    "OpenAICompatError",
    "OpenAITestResult",
    "PromptPreset",
    "PromptPresetStore",
    "ThinkTagStreamFilter",
    "build_request_body",
    "extract_sse_content",
    "normalize_chat_completions_url",
    "parse_extra_json",
]
