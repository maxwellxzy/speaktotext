<div align="center">

# 🎙️ SpeakToText

**把你的手机变成电脑的亚秒级、纯本地、跨平台无线语音输入法。**

*边说边进当前光标输入框 · 端侧中英流式识别 · 4 秒声纹锁人声抗旁人干扰 · 实时中英互译 · 可选纯手动防思考 AI 润色*

[![English](https://img.shields.io/badge/Language-English-0A66FF?style=for-the-badge)](README.md)
[![简体中文](https://img.shields.io/badge/语言-简体中文-16A34A?style=for-the-badge)](README.zh-CN.md)

[![macOS](https://img.shields.io/badge/macOS-Apple_Silicon_15%2B_%2F_26%2B-000000?style=flat-square&logo=apple)](macos/)
[![iOS](https://img.shields.io/badge/iOS-16.0%2B_%7C_iOS_26_本机转写-007AFF?style=flat-square&logo=apple)](ios/)
[![Android](https://img.shields.io/badge/Android-7.0%2B_(API_24%2B)-3DDC84?style=flat-square&logo=android&logoColor=white)](android/)
[![Windows & Linux](https://img.shields.io/badge/Desktop-Windows_10%2F11_%26_Linux-0078D4?style=flat-square&logo=linux&logoColor=white)](desktop/)
[![Tests](https://img.shields.io/badge/自动化测试-94%2F94_全绿-22C55E?style=flat-square)](#自动化测试与验收)
[![Privacy](https://img.shields.io/badge/100%25_离线可用-零强制云端依赖-7C3AED?style=flat-square)](#识别引擎与抗旁人降噪)

</div>

---

## 为什么做 SpeakToText？

电脑麦克风离嘴远、容易把机械键盘声、风扇声和周围同事说话全录进去；而手机麦克风就在嘴边，还自带极佳的语音硬件和神经网络引擎。

**SpeakToText** 用一套自研的 **7 字节大端二进制帧协议**（`TCP_NODELAY`、Bonjour/mDNS、AWDL 无网点对点直连、经典蓝牙 RFCOMM、USB `adb reverse`）打通 **iOS / Android 手机** 与 **macOS / Windows / Linux 电脑**：你在手机上开口说话，文字**毫秒级实时流式打进电脑当前光标所在的任意输入框**（IDE、终端、微信、浏览器、文档），且悬浮预览框**绝不抢占窗口焦点**。

### 核心特性

- **⚡ 真正的「边说边进输入框」** — 基于最长公共前缀（LCP）的增量差量上屏引擎（`LiveTextDiffer`），一边说一边往光标处打字，尾部同音错字自动原地退格纠偏；按住说话时**向上滑动即可取消并精准撤回本次已输入文字**（`0x06 AUDIO_CANCEL`）。
- **📱 iOS 26+ 自动版本感知 · 零延迟端侧转写** — 打开即自动识别系统版本：
  - **iOS 26 及以上**：默认开启 **本机 `SpeechAnalyzer` 端侧流式转写** + Apple 硬件语音突显，直接把轻量 UTF-8 文本（`0x30~0x32`）推送给电脑，**电脑端零 ASR 开销**；采用原生 UIKit `touchesBegan` + 底部系统手势退让 + 后台提前预热下一次 `SpeechAnalyzer`，按下瞬间即刻收音、不吞开头字。
  - **iOS 26 以下 & Android**：默认以 **20 ms / 640 字节** 切片实时推 16 kHz PCM 音频流（`0x03~0x06`）给电脑，叠加硬件双麦降噪 / 语音突显。
- **🎯 3 模式降噪与 4 秒声纹「仅限本人」锁人声** — 手机与电脑双向同步，一键切换：
  - `安静直通`（零额外开销）· `所有人可用`（**GTCRN** 通用环境降噪，仅 0.51 MB / 0.72 ms）· `仅限本人`（**VoxLock int8** 声纹目标说话人提取：录制 4 秒本人声纹后，即使旁人以同等音量 0 dB 重叠说话也能精准只提取你自己的声音，纯旁人压制 **-28.12 dB**）。
- **🧠 桌面端 4 大识别引擎（离线优先，零厂商绑定）** — 零 Python 原生 C-API `sherpa-onnx`（**Silero VAD v4 + Streaming Paraformer 中英双语 int8 + CT-Transformer 标点**）、Apple 原生 `SpeechAnalyzer`（极速流式 / 标点听写），以及可选的**纯手动云端 OpenAI 兼容 ASR**（`/v1/audio/transcriptions`）。
- **🌐 实时双向中英互译** — 内置 4 种模式（`中文`、`English`、`中 → 英`、`英 → 中`），整句缓存 + 尾部防抖低延迟预览 + 定稿高质量润色。
- **✨ 纯手动 OpenAI 兼容 AI 后处理** — **无任何预设厂商下拉框**，任意云端接口或本地 `mlx_lm.server` / Ollama / vLLM 填入即可用；**默认关闭思考模式**（支持附加 JSON 自定义 + 忽略 `reasoning_content` + 跨分片状态机剥离 `<think>...</think>`），内置 4 套常用预设并支持自定义增删改。
- **🪟 无焦点悬浮预览 HUD + 全链路耗时监测** — 实时展示传输 RTT、首字延迟、识别/翻译/AI 耗时与瓶颈提示。

---

## 系统架构

```mermaid
flowchart LR
    subgraph Phone["📱 手机端 (iOS 16+/26+ · Android 7+)"]
        direction TB
        PTT["瞬时按住说话 / 点按连续说<br/>上滑取消 · 3 模式降噪双向同步"]
        IOS26["iOS 26+ 本机 SpeechAnalyzer<br/>(后台预热 · 硬件语音突显)"]
        PCM["20ms 16kHz Int16 PCM 采音<br/>(640B/帧 · AVAudioEngine / AudioRecord)"]
        PTT -->|"iOS 26+ 默认"| IOS26
        PTT -->|"iOS < 26 / Android"| PCM
    end

    subgraph Transport["🚀 超低延迟二进制帧协议 (7B Big-Endian 'ST')"]
        direction TB
        TText["0x30~0x32 CLIENT_TEXT_*<br/>(直传 UTF-8 文字 · 零音频带宽)"]
        TAudio["0x03~0x06 AUDIO_*<br/>(TCP_NODELAY · AWDL 无网直连 · 经典蓝牙 · USB)"]
    end

    subgraph Desktop["💻 电脑端 (macOS · Windows · Linux)"]
        direction TB
        Denoise["3 模式降噪与声纹提取<br/>安静直通 / GTCRN / VoxLock (4秒本人声纹)"]
        ASR["桌面端识别引擎<br/>Sherpa Paraformer int8 · Apple 端侧 · 云端 OpenAI"]
        Pipeline["实时中英互译<br/>+ 可选纯手动防思考 AI 后处理"]
        Inject["LiveTextDiffer 边说边进输入框<br/>CGEvent · Win32 SendInput · Wayland/X11 + 无焦点悬浮框"]
        Denoise --> ASR --> Pipeline --> Inject
    end

    IOS26 --> TText -->|"跳过桌面端 ASR"| Pipeline
    PCM --> TAudio --> Denoise
```

---

## Apple M4 实测数据

以下数据均在 Apple M4（24 GB）上以真实 20 ms 流式音频逐帧实测测得：

| 模块 | 模型 / 模式 | 体积 | 耗时 / 算力 | 实测效果 |
| :--- | :--- | :---: | :---: | :--- |
| **语音活动检测** | `Silero VAD v4` (C-API) | `0.61 MB` | `0.05 ms / 20 ms` | 毫秒级起音触发 + 0.4 s 环形前置缓冲不吞字 |
| **本地流式识别** | `Paraformer bilingual-zh-en int8` | `226 MB` | **RTF `0.028–0.031`** | 600 ms 窗口 + `+0.8 s` 尾静音冲刷不丢尾字 |
| **自动标点** | `CT-Transformer int8` | `72 MB` | `1.2–3.2 ms / 句` | 定稿自动补全中英文标点 |
| **通用环境降噪** | `GTCRN`（所有人可用） | `0.51 MB` | `0.72 ms / 20 ms` (RTF `0.036`) | 32 ms 缓冲，高效消除键盘声与环境底噪 |
| **声纹锁人声** | `VoxLock int8`（仅限本人 · 4 线程） | `75.4 MB` | M4 实时无积压 | 0 dB 同音量重叠说话 **100% 精确提取本人语音**；纯旁人压制 **-28.12 dB**（叠加 VAD 零误触发） |
| **本地小模型 AI** | `Qwen3-0.6B-4bit` (`mlx_lm.server`) | `~350 MB` | **100–190 ms TTFT** | 关闭思考后整句润色总耗时 `237–280 ms` |
| **传输链路** | Wi-Fi `TCP_NODELAY` / AWDL / USB | — | **1–6 ms RTT** | `0x70/0x71` 心跳实时测速显示 |

---

## 全四端平台矩阵

| 平台 | 技术栈 | 连接通道 | 核心亮点 | 目录 |
| :--- | :--- | :--- | :--- | :--- |
| **macOS** (Apple Silicon, 15+ / 26+) | 原生 Swift 6 + SwiftUI + AppKit + `CSherpaOnnx` C-API（零 Python，无需安装 Xcode.app 即可编译） | Wi-Fi `TCP_NODELAY` · 可选 AWDL 无网直连 · 经典蓝牙 RFCOMM | 4 大识别引擎 · 3 模式降噪 + 4 秒本人声纹录制 · `CGEvent` Unicode 边说边进 · 无焦点 `NSPanel` 悬浮框 · 全链路延迟监测 | [`macos/`](macos/) |
| **iOS** (16.0+，深度适配 iOS 26+) | 原生 Swift 6 + SwiftUI + `Network.framework` + `SpeechAnalyzer` | Wi-Fi `TCP_NODELAY` · Bonjour · AWDL 点对点无网直连 | 自动识别 iOS 26+ 启用本机 `SpeechAnalyzer` 文字直传（`0x30~0x32`）· 原生 UIKit `touchesBegan` 零延迟按住说话 + 引擎预热 · 扫码配对 · 云端自动编 `.ipa` | [`ios/`](ios/) |
| **Android** (7.0+ / API 24–35) | Kotlin + Jetpack Compose + Material 3 | Wi-Fi NSD · 经典蓝牙 SPP · 一键 USB `adb reverse` | 20 ms / 640 B `AudioRecord` 低延迟采音 · 硬件 `VOICE_COMMUNICATION` & `NoiseSuppressor` · 3 模式降噪与 AI 预设同步 · 上滑撤回 · 扫码 | [`android/`](android/) |
| **Windows & Linux** | Python 3.10+ + PySide6 (Qt6) + `sherpa-onnx >= 2.0.2` | Wi-Fi `TCP_NODELAY` · mDNS (`zeroconf`) · 扫码配对 | Sherpa Paraformer + GTCRN + VoxLock + 云端 ASR + 兼容手机 `0x30~0x32` 直传文字 · Win32 `ctypes` `SendInput` · Linux Wayland (`wtype`/`ydotool`) & X11 (`xdotool`) · PyInstaller 自动打包 CI | [`desktop/`](desktop/) |

---

## 快速上手

### 1. macOS 端（Apple Silicon · 无需 Xcode.app）

只需系统命令行工具（`xcode-select --install`）。首次运行会自动拉取 `sherpa-onnx` 动态库并打进独立 `SpeakToText.app`：

```bash
cd macos
./Scripts/build_app.sh
open build/SpeakToText.app
```

> **开发技巧 — 重编不掉「辅助功能」权限：**
> 在「登录」钥匙串建一个名为 **`SpeakToText Dev`** 的免费自签名代码签名证书并设为「始终信任」，`build_app.sh` 会自动识别并用它签名，锁定固定的 `Designated Requirement`，之后无论怎么改代码重编都不需要重新勾选辅助功能权限。

### 2. iOS 端（iPhone · 支持免费 Apple ID）

完整说明见 [`ios/README.md`](ios/README.md)，提供两种免费装机方式：

- **方式 A — GitHub Actions 云端打包（免装 12 GB Xcode）：**
  推送代码到 GitHub 后，[`.github/workflows/build-ios.yml`](.github/workflows/build-ios.yml) 会在 **`macos-26` + Xcode 26** 云端环境编译（自动编入原生 iOS 26 `SpeechAnalyzer`），约 45 秒产出无签名 `SpeakToTextiOS.ipa`。下载后用 **Sideloadly**、**SideStore** 或 **AltStore** 登录你的免费 Apple ID 签名安装即可。
- **方式 B — 本机 Xcode 数据线直连 Run：**
  ```bash
  brew install xcodegen
  cd ios && xcodegen generate && open SpeakToTextiOS.xcodeproj
  ```
  在 *Signing & Capabilities* 选择免费 Apple ID（Personal Team），按需修改 Bundle ID，连数据线点击 **Run (⌘R)** 即可。

### 3. Android 端（Android 7.0+ / API 24+）

```bash
cd android
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
# 可选：有线 USB 极稳直连（1~2 ms RTT）
adb reverse tcp:19876 tcp:19876
```

### 4. Windows & Linux 桌面端

详见 [`desktop/README.md`](desktop/README.md)，亦可通过 [`.github/workflows/build-desktop.yml`](.github/workflows/build-desktop.yml) 自动构建 Windows `.exe` 与 Linux `.tar.gz` 发行包。

```bash
# Windows 10/11
cd desktop && run_windows.bat

# Linux（建议先装输入注入工具：X11 装 xdotool+xclip，Wayland 装 wtype+wl-clipboard）
cd desktop && chmod +x run_linux.sh && ./run_linux.sh

# 无图形环境 / 服务器诊断模式
python -m speak_to_text --headless --diagnose
```

---

## 识别引擎与抗旁人降噪

### 3 模式降噪双向同步

在**手机端或电脑端**任意一侧切换，配置实时通过 `0x02 AUTH_OK` / `0x20 SYNC_CONFIG` 同步：

| 模式 | 名称 | 手机端行为 | 电脑端行为 | 适用场景 |
| :--- | :--- | :--- | :--- | :--- |
| `off` | 安静直通 | 原始 16 kHz 采音（`measurement`） | 跳过降噪零开销 | 安静书房，最低延迟与最省电 |
| `general` | 所有人可用 (`GTCRN`) | 硬件 `VOICE_COMMUNICATION` / `.voiceChat` | `GTCRN` 神经网络降噪（`0.51 MB`，`0.72 ms/20 ms`） | 咖啡馆、键盘声、空调风扇底噪 |
| `personal` | 仅限本人 (`VoxLock`) | 硬件波束成形 + 语音突显 | `VoxLock int8` 按 4 秒本人声纹锁人声 | 开放办公区、会议室、身旁有人同时说话 |

> **安全校验**：启用「仅限本人」时桌面端会强制校验本地已录制 `>= 3.0 s` 的 16 kHz 声纹样本（`voiceprint.wav`），未录声纹绝不会误锁到旁人声音。

### 纯手动 OpenAI 兼容 AI 后处理与云端 ASR

- **零预设厂商下拉框**：原生适配任何 OpenAI 兼容服务（云端 API 或本地 `mlx_lm.server` / `llama.cpp` / Ollama / vLLM / OneAPI）。
- **默认关闭思考模式**：自动浅合并可编辑的附加 JSON（如 `{"enable_thinking": false}`）、忽略 SSE `reasoning_content` 字段，并以流式状态机剥离跨分片 `<think>...</think>` 标签。
- **4 套内置预设 + 自定义增删改**：`仅查错字` · `去口语废话` · `总结为 1、2、3 点` · `润色为书面语`。

---

## 通信协议概览

四端共用同一套大端二进制帧协议，完整定义见 [`docs/protocol.md`](docs/protocol.md)：

```text
+---------------+-------------+------------------+---------------------+
| Magic (2B)    | Type (1B)   | Length (4B BE)   | Payload (Length B)  |
| 0x53 0x54 'ST'| 0x01..0x7F  | UInt32 (<= 4 MB) | UTF-8 JSON / PCM16  |
+---------------+-------------+------------------+---------------------+
```

| 帧类型 | 名称 | 方向 | 作用 |
| :---: | :--- | :---: | :--- |
| `0x01` / `0x02` | `AUTH` / `AUTH_OK` | 双向 | 配对码鉴权 + 初始配置 / 预设 / 降噪模式 / 声纹状态同步 |
| `0x03`–`0x06` | `AUDIO_START` / `PCM` / `END` / `CANCEL` | 手机 → 电脑 | 20 ms 16 kHz PCM 音频流 + 取消并安全退格撤回 |
| `0x10`–`0x12` | `TEXT_PARTIAL` / `AI_CHUNK` / `TEXT_FINAL` | 电脑 → 手机 | 实时文字回显、双语翻译、AI 流式结果与定稿 |
| `0x20` | `SYNC_CONFIG` | 双向 | 语种、输入时机、降噪模式、AI 开关与预设实时同步 |
| `0x30`–`0x32` | `CLIENT_TEXT_START` / `PARTIAL` / `FINAL` | 手机 → 电脑 | 手机端本地转写直传 UTF-8 文字（电脑端跳过本地 ASR） |
| `0x70`–`0x71` | `PING` / `PONG` | 双向 | 8 字节时间戳心跳 RTT 监测 |

---

## 自动化测试与验收

全四端共 **94 项自动化测试** 全部通过：

```bash
# macOS 端（10 Suites / 37 Tests — 帧编解码、差量上屏、Paraformer、Silero VAD、GTCRN/VoxLock、AI 与云端 ASR）
cd macos && swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks

# iOS 核心包（5 Suites / 21 Tests — 协议、640B 切片、扫码/地址解析、iOS 26+ 自动路由、简体中文防繁体）
cd ios/SpeakToTextiOSCore && swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks

# Windows & Linux 桌面端（24 项 pytest — 协议、音频流与 CLIENT_TEXT_* 真实 TCP 环回集成测试、AI 过滤）
cd desktop && pytest -v

# Android 端（12 项单测 + lintDebug 0 errors）
cd android && ./gradlew testDebugUnitTest lintDebug
```

---

## 仓库目录结构

```text
speaktotext/
├── macos/                  # macOS 原生 Swift 6 应用（Apple Silicon，SwiftPM + CSherpaOnnx）
├── ios/                    # iOS 原生 Swift 6 应用（iOS 16+ / iOS 26+ SpeechAnalyzer，XcodeGen）
├── android/                # Android 原生 Kotlin + Jetpack Compose 应用（API 24+）
├── desktop/                # Windows & Linux 跨平台 PySide6 + sherpa-onnx 桌面端
├── docs/
│   ├── protocol.md         # 统一二进制通信协议规范 (v1)
│   ├── implementation-plan.md
│   ├── phase3-cloud-asr-and-ios-plan.md
│   └── ui-preview.html     # 可离线打开的交互式 UI 原型
└── .github/workflows/
    ├── build-ios.yml       # macos-26 + Xcode 26 无签名 .ipa 自动构建流水线
    └── build-desktop.yml   # Windows .exe 与 Linux .tar.gz PyInstaller 自动打包流水线
```

---

<div align="center">

让每一台屏幕前都能享受私密、离线、毫秒级跟手的无线语音输入体验。

**[📖 Read in English (README.md)](README.md)**

</div>
