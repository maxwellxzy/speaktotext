"""Manages local Sherpa-ONNX, Silero VAD, CT-Transformer, GTCRN, and VoxLock models."""

from __future__ import annotations

import shutil
import tarfile
import tempfile
import urllib.request
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from ..config import get_models_dir

SILERO_VAD_URL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx"
PARAFORMER_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
    "sherpa-onnx-streaming-paraformer-bilingual-zh-en.tar.bz2"
)
PUNCT_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/"
    "sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8.tar.bz2"
)
GTCRN_URL = (
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/speech-enhancement-models/"
    "gtcrn_simple.onnx"
)
VOXLOCK_ENROLL_URL = (
    "https://github.com/arbazsiddiqui/voxlock/releases/download/sherpa-onnx-models/enroll.onnx"
)
VOXLOCK_CHUNK_INT8_URL = (
    "https://github.com/arbazsiddiqui/voxlock/releases/download/sherpa-onnx-models/chunk_int8.onnx"
)


@dataclass(frozen=True)
class SherpaModelPaths:
    root_dir: Path
    silero_vad: Path
    paraformer_encoder: Path
    paraformer_decoder: Path
    paraformer_tokens: Path
    punct_model: Path
    punct_tokens_json: Path
    gtcrn_model: Path
    voxlock_enroll: Path
    voxlock_chunk_int8: Path
    voiceprint_wav: Path

    @classmethod
    def from_root(cls, root_dir: Path) -> SherpaModelPaths:
        para_dir = root_dir / "paraformer-int8"
        punct_dir = root_dir / "ct-transformer-int8"
        denoise_dir = root_dir / "denoise"
        return cls(
            root_dir=root_dir,
            silero_vad=root_dir / "silero_vad.onnx",
            paraformer_encoder=para_dir / "encoder.int8.onnx",
            paraformer_decoder=para_dir / "decoder.int8.onnx",
            paraformer_tokens=para_dir / "tokens.txt",
            punct_model=punct_dir / "model.int8.onnx",
            punct_tokens_json=punct_dir / "tokens.json",
            gtcrn_model=denoise_dir / "gtcrn_simple.onnx",
            voxlock_enroll=denoise_dir / "voxlock_enroll.onnx",
            voxlock_chunk_int8=denoise_dir / "voxlock_chunk_int8.onnx",
            voiceprint_wav=denoise_dir / "voiceprint_enroll.wav",
        )

    @property
    def core_asr_files(self) -> list[tuple[str, Path]]:
        return [
            ("silero_vad.onnx", self.silero_vad),
            ("paraformer-int8/encoder.int8.onnx", self.paraformer_encoder),
            ("paraformer-int8/decoder.int8.onnx", self.paraformer_decoder),
            ("paraformer-int8/tokens.txt", self.paraformer_tokens),
            ("ct-transformer-int8/model.int8.onnx", self.punct_model),
            ("ct-transformer-int8/tokens.json", self.punct_tokens_json),
        ]

    @property
    def gtcrn_files(self) -> list[tuple[str, Path]]:
        return [("denoise/gtcrn_simple.onnx", self.gtcrn_model)]

    @property
    def voxlock_files(self) -> list[tuple[str, Path]]:
        return [
            ("denoise/voxlock_enroll.onnx", self.voxlock_enroll),
            ("denoise/voxlock_chunk_int8.onnx", self.voxlock_chunk_int8),
        ]


@dataclass(frozen=True)
class SherpaModelStatus:
    asr_installed: bool
    missing_asr_files: list[str]
    gtcrn_installed: bool
    voxlock_installed: bool
    voiceprint_enrolled: bool
    installed_size_mb: int

    @property
    def label(self) -> str:
        return "已就绪" if self.asr_installed else f"缺失 {len(self.missing_asr_files)} 项"


def _file_nonempty(path: Path) -> bool:
    return path.is_file() and path.stat().st_size > 0


class SherpaModelManager:
    """Checks and downloads Sherpa-ONNX ASR & denoising models into the user data directory."""

    def __init__(self, models_dir: Path | None = None) -> None:
        root = models_dir or get_models_dir()
        self.paths = SherpaModelPaths.from_root(root)

    def status(self) -> SherpaModelStatus:
        missing_asr = [name for name, p in self.paths.core_asr_files if not _file_nonempty(p)]
        gtcrn_ok = all(_file_nonempty(p) for _, p in self.paths.gtcrn_files)
        voxlock_ok = all(_file_nonempty(p) for _, p in self.paths.voxlock_files)
        voiceprint_ok = _file_nonempty(self.paths.voiceprint_wav)

        total_bytes = 0
        for _, p in (
            self.paths.core_asr_files
            + self.paths.gtcrn_files
            + self.paths.voxlock_files
            + [("voiceprint", self.paths.voiceprint_wav)]
        ):
            if p.is_file():
                total_bytes += p.stat().st_size

        return SherpaModelStatus(
            asr_installed=len(missing_asr) == 0,
            missing_asr_files=missing_asr,
            gtcrn_installed=gtcrn_ok,
            voxlock_installed=voxlock_ok,
            voiceprint_enrolled=voiceprint_ok,
            installed_size_mb=total_bytes // (1024 * 1024),
        )

    def ensure_dirs(self) -> None:
        self.paths.root_dir.mkdir(parents=True, exist_ok=True)
        self.paths.paraformer_encoder.parent.mkdir(parents=True, exist_ok=True)
        self.paths.punct_model.parent.mkdir(parents=True, exist_ok=True)
        self.paths.gtcrn_model.parent.mkdir(parents=True, exist_ok=True)

    def download_missing_asr_models(
        self,
        on_progress: Callable[[str], None] | None = None,
    ) -> None:
        self.ensure_dirs()
        notify = on_progress or (lambda _msg: None)

        if not _file_nonempty(self.paths.silero_vad):
            notify("下载 Silero VAD v4 (~0.6 MB)…")
            self._download_file(SILERO_VAD_URL, self.paths.silero_vad)

        if not (
            _file_nonempty(self.paths.paraformer_encoder)
            and _file_nonempty(self.paths.paraformer_decoder)
            and _file_nonempty(self.paths.paraformer_tokens)
        ):
            notify("下载 Streaming Paraformer bilingual-zh-en int8 (~226 MB)…")
            self._download_and_extract_tar_bz2(
                PARAFORMER_URL,
                {
                    "sherpa-onnx-streaming-paraformer-bilingual-zh-en/encoder.int8.onnx": self.paths.paraformer_encoder,
                    "sherpa-onnx-streaming-paraformer-bilingual-zh-en/decoder.int8.onnx": self.paths.paraformer_decoder,
                    "sherpa-onnx-streaming-paraformer-bilingual-zh-en/tokens.txt": self.paths.paraformer_tokens,
                },
            )

        if not (
            _file_nonempty(self.paths.punct_model)
            and _file_nonempty(self.paths.punct_tokens_json)
        ):
            notify("下载 CT-Transformer int8 标点模型 (~72 MB)…")
            self._download_and_extract_tar_bz2(
                PUNCT_URL,
                {
                    "sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/model.int8.onnx": self.paths.punct_model,
                    "sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/tokens.json": self.paths.punct_tokens_json,
                },
            )
        notify("本地 ASR 模型已就绪")

    def download_denoise_models(
        self,
        include_voxlock: bool = True,
        on_progress: Callable[[str], None] | None = None,
    ) -> None:
        self.ensure_dirs()
        notify = on_progress or (lambda _msg: None)

        if not _file_nonempty(self.paths.gtcrn_model):
            notify("下载 GTCRN 通用环境降噪模型 (~0.5 MB)…")
            self._download_file(GTCRN_URL, self.paths.gtcrn_model)

        if include_voxlock:
            if not _file_nonempty(self.paths.voxlock_enroll):
                notify("下载 VoxLock 声纹注册模型 (~12 MB)…")
                self._download_file(VOXLOCK_ENROLL_URL, self.paths.voxlock_enroll)
            if not _file_nonempty(self.paths.voxlock_chunk_int8):
                notify("下载 VoxLock 实时锁人声模型 int8 (~64 MB)…")
                self._download_file(VOXLOCK_CHUNK_INT8_URL, self.paths.voxlock_chunk_int8)

        notify("降噪模型已就绪")

    def _download_file(self, url: str, dest: Path) -> None:
        dest.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=str(dest.parent), delete=False) as tmp:
            tmp_path = Path(tmp.name)
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "SpeakToText-Desktop/0.1"})
            with urllib.request.urlopen(req, timeout=120) as resp, tmp_path.open("wb") as out:
                shutil.copyfileobj(resp, out)
            tmp_path.replace(dest)
        except Exception:
            tmp_path.unlink(missing_ok=True)
            raise

    def _download_and_extract_tar_bz2(self, url: str, member_map: dict[str, Path]) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            archive_path = Path(tmp_dir) / "archive.tar.bz2"
            self._download_file(url, archive_path)
            with tarfile.open(archive_path, "r:bz2") as tf:
                for member in tf.getmembers():
                    if member.name in member_map and member.isfile():
                        target = member_map[member.name]
                        target.parent.mkdir(parents=True, exist_ok=True)
                        src = tf.extractfile(member)
                        if src is None:
                            continue
                        with src, target.open("wb") as dst:
                            shutil.copyfileobj(src, dst)
