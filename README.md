<div align="center">

# 🎙️ SpeakToText

**Turn your phone into a sub-second, zero-cloud, cross-platform wireless voice keyboard for your computer.**

*Real-time streaming directly into your active cursor · On-device bilingual ASR · 4-second voiceprint target-speaker isolation · Live ZH↔EN translation · Optional thinking-off AI polish*

[![English](https://img.shields.io/badge/Language-English-0A66FF?style=for-the-badge)](README.md)
[![简体中文](https://img.shields.io/badge/语言-简体中文-16A34A?style=for-the-badge)](README.zh-CN.md)

[![macOS](https://img.shields.io/badge/macOS-Apple_Silicon_15%2B_%2F_26%2B-000000?style=flat-square&logo=apple)](macos/)
[![iOS](https://img.shields.io/badge/iOS-16.0%2B_%7C_iOS_26_On--Device_ASR-007AFF?style=flat-square&logo=apple)](ios/)
[![Android](https://img.shields.io/badge/Android-7.0%2B_(API_24%2B)-3DDC84?style=flat-square&logo=android&logoColor=white)](android/)
[![Windows & Linux](https://img.shields.io/badge/Desktop-Windows_10%2F11_%26_Linux-0078D4?style=flat-square&logo=linux&logoColor=white)](desktop/)
[![Tests](https://img.shields.io/badge/Tests-94%2F94_Passing-22C55E?style=flat-square)](#verification--test-coverage)
[![Privacy](https://img.shields.io/badge/100%25_Local-Zero_Cloud_Required-7C3AED?style=flat-square)](#speech-engines--voice-isolation)

</div>

---

## Why SpeakToText?

Desktop microphones pick up mechanical keyboards, fans, and coworkers. Phone microphones are right next to your mouth—and modern smartphones pack neural hardware built for voice.

**SpeakToText** bridges your phone (**iOS / Android**) and desktop (**macOS / Windows / Linux**) over a custom **7-byte binary framing protocol** (`TCP_NODELAY`, Bonjour/mDNS, AWDL peer-to-peer, Bluetooth RFCOMM, or USB `adb reverse`) so spoken words **stream live into whatever input box your cursor is currently in**—IDE, terminal, chat, browser, or document—without ever stealing window focus.

### Highlights

- **⚡ Real-Time Cursor Streaming ("Speak-as-You-Type")** — Incremental Longest-Common-Prefix (LCP) diffing types words live at your active cursor, self-corrects trailing homophones in place, and rolls back cleanly on swipe-up cancel (`0x06 AUDIO_CANCEL`).
- **📱 Smart iOS 26+ Auto-Routing** — Automatically detects iOS version on launch:
  - **iOS 26+**: Defaults to **On-Device `SpeechAnalyzer`** + hardware Voice Isolation, streaming lightweight UTF-8 text (`0x30~0x32`) straight to your computer with **zero desktop ASR load** and raw UIKit `touchesBegan` + pre-warmed analyzer for instant press-to-talk.
  - **iOS < 26 & Android**: Streams **20 ms / 640-byte** 16 kHz PCM frames (`0x03~0x06`) to the desktop with optional hardware beamforming & noise suppression.
- **🎯 Target-Speaker Voiceprint Isolation (VoxLock + GTCRN)** — 3-mode denoiser synced bidirectionally between phone and desktop:
  - `Off` (Quiet Pass-Through) · `General` (**GTCRN**, 0.51 MB, 0.72 ms/frame) · `Personal` (**VoxLock int8**, enroll a 4-second voiceprint to lock onto *only your voice* and suppress bystanders by **-28.12 dB** even during simultaneous 0 dB overlapping speech).
- **🧠 4 Desktop ASR Engines (Offline-First, Zero Vendor Lock-in)** — Native C-API `sherpa-onnx` (**Silero VAD v4 + Streaming Paraformer bilingual-zh-en int8 + CT-Transformer punctuation**), Apple `SpeechAnalyzer` (`fastStreaming` & `dictation`), and an optional **pure-manual OpenAI-compatible Cloud ASR** (`/v1/audio/transcriptions`).
- **🌐 Live Bidirectional ZH ↔ EN Translation** — 4 modes (`中文`, `English`, `中 → 英`, `英 → 中`) with sentence-level caching, low-latency streaming preview, and high-fidelity finalization.
- **✨ Pure-Manual OpenAI-Compatible AI Post-Processing** — Zero hardcoded vendor dropdowns. Plug in any OpenAI-compatible endpoint (cloud APIs or local `mlx_lm.server` / Ollama / vLLM). **Thinking mode is disabled by default** (customizable extra JSON + `<think>`/`reasoning_content` stream stripping) with 4 built-in presets + custom CRUD.
- **🪟 Non-Activating Floating HUD** — Translucent, focus-safe status capsule follows your active screen without interrupting typing or stealing keyboard focus.

---

## Architecture

```mermaid
flowchart LR
    subgraph Phone["📱 Mobile Client (iOS 16+/26+ · Android 7+)"]
        direction TB
        PTT["Instant PTT / Tap-to-Talk<br/>Swipe-Up Cancel · 3-Mode Noise Sync"]
        IOS26["iOS 26+ On-Device SpeechAnalyzer<br/>(Pre-warmed · Voice Isolation)"]
        PCM["20ms 16kHz Int16 PCM Capture<br/>(640B/frame · AVAudioEngine / AudioRecord)"]
        PTT -->|"iOS 26+ Default"| IOS26
        PTT -->|"iOS < 26 / Android"| PCM
    end

    subgraph Transport["🚀 Ultra-Low-Latency Binary Protocol (7B Big-Endian 'ST')"]
        direction TB
        TText["0x30~0x32 CLIENT_TEXT_*<br/>(UTF-8 Stream · Zero Audio Bandwidth)"]
        TAudio["0x03~0x06 AUDIO_*<br/>(TCP_NODELAY · AWDL P2P · BT RFCOMM · USB)"]
    end

    subgraph Desktop["💻 Desktop Receiver (macOS · Windows · Linux)"]
        direction TB
        Denoise["3-Mode Denoiser<br/>Off / GTCRN / VoxLock (4s Voiceprint)"]
        ASR["Desktop ASR Engine<br/>Sherpa Paraformer int8 · Apple Speech · Cloud OpenAI"]
        Pipeline["Live ZH↔EN Translation<br/>+ Optional Thinking-Off AI Polish"]
        Inject["LiveTextDiffer Cursor Injection<br/>CGEvent · Win32 SendInput · Wayland/X11 + Floating HUD"]
        Denoise --> ASR --> Pipeline --> Inject
    end

    IOS26 --> TText -->|"Skip Local ASR"| Pipeline
    PCM --> TAudio --> Denoise
```

---

## Empirical Benchmarks (Apple M4 · 24 GB)

All numbers below were measured locally with real 20 ms streaming frames and real Chinese/English speech samples:

| Component | Model / Mode | Footprint | Compute Cost | Measured Result |
| :--- | :--- | :---: | :---: | :--- |
| **VAD** | `Silero VAD v4` (C-API) | `0.61 MB` | `0.05 ms / 20 ms` | Instant speech onset + 0.4 s ring pre-roll |
| **Streaming ASR** | `Paraformer bilingual-zh-en int8` | `226 MB` | **RTF `0.028–0.031`** | 600 ms hop, `+0.8 s` zero-tail flush (zero dropped endings) |
| **Punctuation** | `CT-Transformer int8` | `72 MB` | `1.2–3.2 ms / sentence` | Auto Chinese/English punctuation on finalization |
| **General Denoise** | `GTCRN` (`general`) | `0.51 MB` | `0.72 ms / 20 ms` (RTF `0.036`) | Clean ambient/keyboard noise removal, 32 ms buffer |
| **Target Speaker** | `VoxLock int8` (`personal`, 4 threads) | `75.4 MB` | Real-time on M4 | **100% exact extraction** under 0 dB overlapping speech; **-28.12 dB** bystander suppression (+ Silero VAD = 0 false triggers) |
| **Local AI Polish** | `Qwen3-0.6B-4bit` (`mlx_lm.server`) | `~350 MB` | **100–190 ms TTFT** | `237–280 ms` total latency with thinking disabled |
| **LAN / P2P Link** | Wi-Fi `TCP_NODELAY` / AWDL / USB | — | **1–6 ms RTT** | Heartbeat `0x70/0x71` live RTT monitoring |

---

## Platform Matrix

| Platform | Tech Stack | Transport | Speech / Injection Highlights | Directory |
| :--- | :--- | :--- | :--- | :--- |
| **macOS** (Apple Silicon, 15+ / 26+) | Native Swift 6 + SwiftUI + AppKit + `CSherpaOnnx` C-API (zero Python, zero Xcode.app required to build) | Wi-Fi `TCP_NODELAY` · Optional AWDL P2P · Classic Bluetooth RFCOMM | 4 ASR engines · 3-mode denoiser + 4s mic voiceprint enrollment · `CGEvent` Unicode live typing · Non-activating `NSPanel` HUD · Full-chain latency monitor | [`macos/`](macos/) |
| **iOS** (16.0+, optimized for iOS 26+) | Native Swift 6 + SwiftUI + `Network.framework` + `SpeechAnalyzer` | Wi-Fi `TCP_NODELAY` · Bonjour · AWDL Peer-to-Peer | Auto-detects iOS 26+ for on-device `SpeechAnalyzer` text streaming (`0x30~0x32`) · Zero-lag UIKit `touchesBegan` PTT + pre-warmed engine · QR pairing · GitHub Actions `.ipa` CI | [`ios/`](ios/) |
| **Android** (7.0+ / API 24–35) | Kotlin + Jetpack Compose + Material 3 | Wi-Fi NSD · Classic Bluetooth SPP · 1-tap USB `adb reverse` | 20 ms / 640 B `AudioRecord` · Hardware `VOICE_COMMUNICATION` & `NoiseSuppressor` · 3-mode noise & AI preset sync · Swipe-up cancel · QR scanner | [`android/`](android/) |
| **Windows & Linux** | Python 3.10+ + PySide6 (Qt6) + `sherpa-onnx >= 2.0.2` | Wi-Fi `TCP_NODELAY` · mDNS (`zeroconf`) · QR pairing | Sherpa Paraformer + GTCRN + VoxLock + Cloud ASR + `0x30~0x32` client text · Win32 `ctypes` `SendInput` · Linux Wayland (`wtype`/`ydotool`) & X11 (`xdotool`) · PyInstaller CI | [`desktop/`](desktop/) |

---

## Quick Start

### 1. macOS (Apple Silicon — No Xcode.app Required)

Requires only Apple Command Line Tools (`xcode-select --install`). First build automatically fetches `sherpa-onnx` C-API dylibs and bundles them cleanly inside `SpeakToText.app/Contents/Frameworks/`.

```bash
cd macos
./Scripts/build_app.sh
open build/SpeakToText.app
```

> **Pro Tip — Keep Accessibility Permission Across Rebuilds:**
> Create a free self-signed Code Signing certificate named **`SpeakToText Dev`** in your `login` keychain and trust it for Code Signing. `build_app.sh` auto-detects `"SpeakToText Dev"` and locks the app's Designated Requirement so macOS never resets Accessibility/Microphone permissions when you rebuild.

### 2. iOS (iPhone · Free Apple ID Supported)

See [`ios/README.md`](ios/README.md) for complete instructions. Two zero-cost options:

- **Option A — Cloud Build via GitHub Actions (No 12 GB Xcode Needed):**
  Push to GitHub → [`.github/workflows/build-ios.yml`](.github/workflows/build-ios.yml) compiles on **`macos-26` + Xcode 26** (embedding native iOS 26 `SpeechAnalyzer`) and uploads unsigned `SpeakToTextiOS.ipa` in ~45 s. Sign and install with your free Apple ID via **Sideloadly**, **SideStore**, or **AltStore**.
- **Option B — Local Xcode Direct Run:**
  ```bash
  brew install xcodegen
  cd ios && xcodegen generate && open SpeakToTextiOS.xcodeproj
  ```
  Select your Personal Team under *Signing & Capabilities*, change the Bundle ID if needed, and press **Run (⌘R)**.

### 3. Android (Android 7.0+ / API 24+)

```bash
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
# Optional ultra-stable wired USB tunnel (1-2 ms RTT):
adb reverse tcp:19876 tcp:19876
```

### 4. Windows & Linux Desktop

See [`desktop/README.md`](desktop/README.md). Prebuilt artifacts are also produced by [`.github/workflows/build-desktop.yml`](.github/workflows/build-desktop.yml).

```bash
# Windows 10/11
cd desktop && run_windows.bat

# Linux (install xdotool+xclip for X11, or wtype+wl-clipboard for Wayland)
cd desktop && chmod +x run_linux.sh && ./run_linux.sh

# Headless diagnostics
python -m speak_to_text --headless --diagnose
```

---

## Speech Engines & Voice Isolation

### 3-Mode Noise & Target-Speaker Sync

Switch modes from **either your phone or desktop**—state syncs bidirectionally over `0x02 AUTH_OK` / `0x20 SYNC_CONFIG`:

| Mode | Name | Phone Side | Desktop Side | Best For |
| :--- | :--- | :--- | :--- | :--- |
| `off` | Quiet Pass-Through | Raw 16 kHz capture (`measurement`) | Zero denoiser overhead | Quiet rooms, lowest latency & battery |
| `general` | Everyone (`GTCRN`) | Hardware `VOICE_COMMUNICATION` / `.voiceChat` | `GTCRN` (`0.51 MB`, `0.72 ms/20 ms`) | Cafes, keyboards, fans, AC noise |
| `personal` | Owner Only (`VoxLock`) | Hardware beamforming + voice isolation | `VoxLock int8` locked to your 4 s enrolled voiceprint | Open offices, meetings, TV/coworkers talking right next to you |

> **Enrollment Safety:** `personal` mode strictly validates a local `>= 3.0 s` 16 kHz voiceprint sample (`voiceprint.wav`) recorded in the desktop Console—it will never fall back to locking onto a bystander's voice.

### Pure-Manual OpenAI-Compatible AI & Cloud ASR

- **Zero hardcoded vendor presets**—works with any OpenAI-compatible API or local inference server (e.g., `mlx_lm.server`, `llama.cpp`, Ollama, vLLM, OneAPI).
- **Thinking Disabled by Default**: Merges editable extra JSON (e.g. `{"enable_thinking": false}`) into requests, ignores SSE `reasoning_content`, and strips chunk-split `<think>...</think>` blocks via a streaming state machine.
- **4 Built-In Presets + Custom CRUD**: `Fix Typos` · `Remove Filler Words` · `Summarize as 1/2/3 Bullets` · `Polish to Formal Prose`.

---

## Protocol Overview

All 4 platforms share one unified, big-endian binary framing protocol documented in [`docs/protocol.md`](docs/protocol.md):

```text
+---------------+-------------+------------------+---------------------+
| Magic (2B)    | Type (1B)   | Length (4B BE)   | Payload (Length B)  |
| 0x53 0x54 'ST'| 0x01..0x7F  | UInt32 (<= 4 MB) | UTF-8 JSON / PCM16  |
+---------------+-------------+------------------+---------------------+
```

| Opcode | Name | Direction | Purpose |
| :---: | :--- | :---: | :--- |
| `0x01` / `0x02` | `AUTH` / `AUTH_OK` | Bidirectional | Token handshake + initial config/presets/noise/voiceprint sync |
| `0x03`–`0x06` | `AUDIO_START` / `PCM` / `END` / `CANCEL` | Phone → Desktop | 20 ms 16 kHz PCM streaming + safe cancel & cursor rollback |
| `0x10`–`0x12` | `TEXT_PARTIAL` / `AI_CHUNK` / `TEXT_FINAL` | Desktop → Phone | Real-time echo, translation, AI stream, and final result |
| `0x20` | `SYNC_CONFIG` | Bidirectional | Live mode, timing, noise mode, AI toggle, and preset sync |
| `0x30`–`0x32` | `CLIENT_TEXT_START` / `PARTIAL` / `FINAL` | Phone → Desktop | On-device ASR direct UTF-8 text stream (skips desktop ASR) |
| `0x70`–`0x71` | `PING` / `PONG` | Bidirectional | 8-byte timestamp RTT heartbeat |

---

## Verification & Test Coverage

All **94 automated tests** pass across all 4 platforms:

```bash
# macOS (10 Suites / 37 Tests — protocol, LiveTextDiffer, Paraformer, Silero VAD, GTCRN/VoxLock, AI & Cloud ASR)
cd macos && swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks

# iOS Core (5 Suites / 21 Tests — framing, 640B chunker, QR/IP parser, iOS 26+ auto-routing, Simplified Chinese guard)
cd ios/SpeakToTextiOSCore && swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks

# Windows & Linux Desktop (24 pytest cases — codec, audio & CLIENT_TEXT_* loopback TCP integration, AI filter)
cd desktop && pytest -v

# Android (12 unit tests + lintDebug 0 errors)
cd android && ./gradlew testDebugUnitTest lintDebug
```

---

## Repository Structure

```text
speaktotext/
├── macos/                  # Native Swift 6 macOS app (Apple Silicon, SwiftPM + CSherpaOnnx)
├── ios/                    # Native Swift 6 iOS app (iOS 16+ / iOS 26+ SpeechAnalyzer, XcodeGen)
├── android/                # Native Kotlin + Jetpack Compose Android app (API 24+)
├── desktop/                # Cross-platform Windows & Linux PySide6 + sherpa-onnx app
├── docs/
│   ├── protocol.md         # Unified binary wire protocol specification (v1)
│   ├── implementation-plan.md
│   ├── phase3-cloud-asr-and-ios-plan.md
│   └── ui-preview.html     # Interactive offline UI prototype
└── .github/workflows/
    ├── build-ios.yml       # macos-26 + Xcode 26 unsigned .ipa CI
    └── build-desktop.yml   # Windows .exe & Linux .tar.gz PyInstaller CI
```

---

<div align="center">

Built for effortless, private, zero-friction voice input across every screen you use.

**[📖 阅读中文文档 (README.zh-CN.md)](README.zh-CN.md)**

</div>
