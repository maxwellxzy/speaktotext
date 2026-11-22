"""ASR engines (local Sherpa-ONNX + pure-manual OpenAI-compatible Cloud ASR) and model manager."""

from .base import ASREngine, ASRError, ASRPartialResult, compute_pcm16_rms
from .cloud_asr_engine import (
    CloudASREngine,
    CloudASRTestResult,
    build_multipart_fields,
    build_wav_bytes,
    normalize_transcriptions_url,
)
from .model_manager import SherpaModelManager, SherpaModelPaths, SherpaModelStatus
from .sherpa_engine import SherpaParaformerEngine

__all__ = [
    "ASREngine",
    "ASRError",
    "ASRPartialResult",
    "CloudASREngine",
    "CloudASRTestResult",
    "SherpaModelManager",
    "SherpaModelPaths",
    "SherpaModelStatus",
    "SherpaParaformerEngine",
    "build_multipart_fields",
    "build_wav_bytes",
    "compute_pcm16_rms",
    "normalize_transcriptions_url",
]
