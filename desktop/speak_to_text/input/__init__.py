"""Cross-platform live text diffing & keyboard/clipboard text injection."""

from .linux_injector import LinuxEnvironmentDiagnostics, LinuxTextInjector, diagnose_linux_environment
from .live_differ import LiveTextDiff, LiveTextDiffer
from .text_injector import DryRunTextInjector, InjectionOp, TextInjector, create_text_injector
from .win32_injector import Win32TextInjector, encode_utf16_code_units

__all__ = [
    "DryRunTextInjector",
    "InjectionOp",
    "LinuxEnvironmentDiagnostics",
    "LinuxTextInjector",
    "LiveTextDiff",
    "LiveTextDiffer",
    "TextInjector",
    "Win32TextInjector",
    "create_text_injector",
    "diagnose_linux_environment",
    "encode_utf16_code_units",
]
