#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VENDOR_DIR="$MACOS_DIR/Vendor/sherpa-onnx"
VENDOR_INC="$VENDOR_DIR/include/sherpa-onnx/c-api"
VENDOR_LIB="$VENDOR_DIR/lib"

MODELS_DIR="$HOME/Library/Application Support/SpeakToText/models"
SCRATCH_ROOT="/Users/maxwell/.gemini/antigravity-cli/brain/69dd2416-6181-4b6a-9c36-8cadababcabf/scratch/sherpa-bench"
DENOISE_SCRATCH_ROOT="/Users/maxwell/.gemini/antigravity-cli/brain/69dd2416-6181-4b6a-9c36-8cadababcabf/scratch/denoise-bench"
SHERPA_VERSION="v2.0.2"

echo "==> Setting up sherpa-onnx ($SHERPA_VERSION) native C-API & models..."
mkdir -p "$VENDOR_INC" "$VENDOR_LIB" "$MODELS_DIR/paraformer-int8" "$MODELS_DIR/ct-transformer-int8" "$MODELS_DIR/denoiser"

# 1. Install dylibs (prefer local scratch cache, fallback to GitHub Releases)
if [[ ! -f "$VENDOR_LIB/libsherpa-onnx-c-api.dylib" || ! -f "$VENDOR_LIB/libonnxruntime.dylib" ]]; then
  CACHED_LIB="$SCRATCH_ROOT/c-api-check/sherpa-onnx-${SHERPA_VERSION}-osx-arm64-shared-no-tts-lib/lib"
  if [[ -f "$CACHED_LIB/libsherpa-onnx-c-api.dylib" && -f "$CACHED_LIB/libonnxruntime.dylib" ]]; then
    echo " -> Copying sherpa-onnx dylibs from local cache..."
    cp -f "$CACHED_LIB/libsherpa-onnx-c-api.dylib" "$VENDOR_LIB/"
    cp -f "$CACHED_LIB/libonnxruntime.dylib" "$VENDOR_LIB/"
  else
    echo " -> Downloading sherpa-onnx ${SHERPA_VERSION} osx-arm64 shared libs..."
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    ARCHIVE="sherpa-onnx-${SHERPA_VERSION}-osx-arm64-shared-no-tts-lib.tar.bz2"
    curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/${SHERPA_VERSION}/${ARCHIVE}" -o "$TMP_DIR/$ARCHIVE"
    tar -xjf "$TMP_DIR/$ARCHIVE" -C "$TMP_DIR"
    EXTRACTED_LIB="$(find "$TMP_DIR" -type d -name lib | head -n 1)"
    cp -f "$EXTRACTED_LIB/libsherpa-onnx-c-api.dylib" "$VENDOR_LIB/"
    cp -f "$EXTRACTED_LIB/libonnxruntime.dylib" "$VENDOR_LIB/"
  fi
fi

# 2. Install C-API header (prefer local cache, fallback to raw GitHub v2.0.2 tag)
if [[ ! -f "$VENDOR_INC/c-api.h" ]]; then
  CACHED_HEADER="$SCRATCH_ROOT/venv/lib/python3.13/site-packages/sherpa_onnx/include/sherpa-onnx/c-api/c-api.h"
  if [[ -f "$CACHED_HEADER" ]]; then
    echo " -> Copying c-api.h from local cache..."
    cp -f "$CACHED_HEADER" "$VENDOR_INC/c-api.h"
  else
    echo " -> Downloading c-api.h ($SHERPA_VERSION)..."
    curl -fL "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/${SHERPA_VERSION}/sherpa-onnx/c-api/c-api.h" -o "$VENDOR_INC/c-api.h"
  fi
fi

# 3. Install Silero VAD v4
if [[ ! -s "$MODELS_DIR/silero_vad.onnx" ]]; then
  CACHED_VAD="$SCRATCH_ROOT/models/silero_vad.onnx"
  if [[ -s "$CACHED_VAD" ]]; then
    echo " -> Copying silero_vad.onnx from local cache..."
    cp -f "$CACHED_VAD" "$MODELS_DIR/silero_vad.onnx"
  else
    echo " -> Downloading silero_vad.onnx..."
    curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx" -o "$MODELS_DIR/silero_vad.onnx"
  fi
fi

# 4. Install Streaming Paraformer Bilingual zh-en int8
PARA_DIR="$MODELS_DIR/paraformer-int8"
if [[ ! -s "$PARA_DIR/encoder.int8.onnx" || ! -s "$PARA_DIR/decoder.int8.onnx" || ! -s "$PARA_DIR/tokens.txt" ]]; then
  CACHED_PARA="$SCRATCH_ROOT/models/sherpa-onnx-streaming-paraformer-bilingual-zh-en"
  if [[ -s "$CACHED_PARA/encoder.int8.onnx" && -s "$CACHED_PARA/decoder.int8.onnx" && -s "$CACHED_PARA/tokens.txt" ]]; then
    echo " -> Copying streaming-paraformer-bilingual-zh-en int8 from local cache..."
    cp -f "$CACHED_PARA/encoder.int8.onnx" "$PARA_DIR/"
    cp -f "$CACHED_PARA/decoder.int8.onnx" "$PARA_DIR/"
    cp -f "$CACHED_PARA/tokens.txt" "$PARA_DIR/"
  else
    echo " -> Downloading sherpa-onnx-streaming-paraformer-bilingual-zh-en.tar.bz2..."
    TMP_PARA="$(mktemp -d)"
    curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-paraformer-bilingual-zh-en.tar.bz2" -o "$TMP_PARA/para.tar.bz2"
    tar -xjf "$TMP_PARA/para.tar.bz2" -C "$TMP_PARA"
    cp -f "$TMP_PARA/sherpa-onnx-streaming-paraformer-bilingual-zh-en/encoder.int8.onnx" "$PARA_DIR/"
    cp -f "$TMP_PARA/sherpa-onnx-streaming-paraformer-bilingual-zh-en/decoder.int8.onnx" "$PARA_DIR/"
    cp -f "$TMP_PARA/sherpa-onnx-streaming-paraformer-bilingual-zh-en/tokens.txt" "$PARA_DIR/"
    rm -rf "$TMP_PARA"
  fi
fi

# 5. Install CT-Transformer Punctuation zh-en int8
PUNCT_DIR="$MODELS_DIR/ct-transformer-int8"
if [[ ! -s "$PUNCT_DIR/model.int8.onnx" || ! -s "$PUNCT_DIR/tokens.json" ]]; then
  CACHED_PUNCT="$SCRATCH_ROOT/models/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8"
  if [[ -s "$CACHED_PUNCT/model.int8.onnx" && -s "$CACHED_PUNCT/tokens.json" ]]; then
    echo " -> Copying ct-transformer-int8 from local cache..."
    cp -f "$CACHED_PUNCT/model.int8.onnx" "$PUNCT_DIR/"
    cp -f "$CACHED_PUNCT/tokens.json" "$PUNCT_DIR/"
  else
    echo " -> Downloading sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8.tar.bz2..."
    TMP_PUNCT="$(mktemp -d)"
    curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8.tar.bz2" -o "$TMP_PUNCT/punct.tar.bz2"
    tar -xjf "$TMP_PUNCT/punct.tar.bz2" -C "$TMP_PUNCT"
    cp -f "$TMP_PUNCT/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/model.int8.onnx" "$PUNCT_DIR/"
    cp -f "$TMP_PUNCT/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/tokens.json" "$PUNCT_DIR/"
    rm -rf "$TMP_PUNCT"
  fi
fi

# 6. Install Speech Denoiser models (GTCRN + VoxLock int8)
DENOISE_DIR="$MODELS_DIR/denoiser"
CACHED_DENOISE="$DENOISE_SCRATCH_ROOT/models"

if [[ ! -s "$DENOISE_DIR/gtcrn_simple.onnx" ]]; then
  if [[ -s "$CACHED_DENOISE/gtcrn_simple.onnx" ]]; then
    echo " -> Copying gtcrn_simple.onnx from local cache..."
    cp -f "$CACHED_DENOISE/gtcrn_simple.onnx" "$DENOISE_DIR/gtcrn_simple.onnx"
  else
    echo " -> Downloading gtcrn_simple.onnx..."
    curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/speech-enhancement-models/gtcrn_simple.onnx" -o "$DENOISE_DIR/gtcrn_simple.onnx"
  fi
fi

if [[ ! -s "$DENOISE_DIR/voxlock_enroll.onnx" ]]; then
  if [[ -s "$CACHED_DENOISE/voxlock_enroll.onnx" ]]; then
    echo " -> Copying voxlock_enroll.onnx from local cache..."
    cp -f "$CACHED_DENOISE/voxlock_enroll.onnx" "$DENOISE_DIR/voxlock_enroll.onnx"
  else
    echo " -> Downloading voxlock_enroll.onnx..."
    curl -fL "https://github.com/arbazsiddiqui/voxlock/releases/download/sherpa-onnx-models/enroll.onnx" -o "$DENOISE_DIR/voxlock_enroll.onnx"
  fi
fi

if [[ ! -s "$DENOISE_DIR/voxlock_chunk_int8.onnx" ]]; then
  if [[ -s "$CACHED_DENOISE/voxlock_chunk_int8.onnx" ]]; then
    echo " -> Copying voxlock_chunk_int8.onnx from local cache..."
    cp -f "$CACHED_DENOISE/voxlock_chunk_int8.onnx" "$DENOISE_DIR/voxlock_chunk_int8.onnx"
  else
    echo " -> Downloading voxlock_chunk_int8.onnx..."
    curl -fL "https://github.com/arbazsiddiqui/voxlock/releases/download/sherpa-onnx-models/chunk_int8.onnx" -o "$DENOISE_DIR/voxlock_chunk_int8.onnx"
  fi
fi

echo "==> sherpa-onnx setup complete:"
echo "    Vendor: $VENDOR_DIR"
echo "    Models: $MODELS_DIR"
