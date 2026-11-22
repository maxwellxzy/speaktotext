# SpeakToText 技术实现规划（v4 · 边说边进输入框 + 极致低延迟 + 原生 Android + Wi-Fi/蓝牙双通道）

## 目标描述

构建一套**边说边实时进输入框、极致低延迟**的「Android 手机语音输入 → Apple Silicon Mac 实时上屏 / 中英实时互译 → 可选 AI 后处理」应用：
1. **核心输入体验（默认「边说边进输入框」）**：
   - **说话即打字**：手机一开口，文字就通过低延迟原生事件（`<2ms`，不污染剪贴板）**实时直接出现在 Mac 当前光标所在的输入框里**；识别引擎修正末尾同音字时，通过**最长公共前缀（LCP）增量差量**精准替换末尾 1~2 个字符，松手瞬间输入框里就已经是完整定稿文字。
   - **悬浮预览框（无焦点 NSPanel HUD）**：同步提供轻量悬浮条显示连接通道、音量波形、当前语言/AI 模式；开启中英实时互译时对照显示「原文 + 实时译文」；也支持在设置中切换为「仅预览框实时显示，松手一次性上屏」（适合命令行终端等特殊场景）。
2. **中英实时互译选项**：支持 `中文` / `英文` / `中 → 英` / `英 → 中`，基于本机 macOS 26.4+ 原生端侧 `TranslationSession` + 增量分句缓存实现离线极速实时翻译。
3. **可选 AI 后处理（纯手动 OpenAI 兼容模式）**：无任何服务商预设，全手动填写 Base URL / API Key / Model / 额外参数；**默认关闭思考**；内置「仅查错字」「去口语废话」「总结为 1、2、3 点」「润色为书面语」并支持自定义 Prompt。
4. **手机端（原生 Android · Kotlin + Jetpack Compose · SDK 35）**：
   - 使用本机已就绪的 JDK 17 + Gradle + Android SDK 35 + ADB 直接编译装机调试。
   - **双通道连接**：主通道 **局域网 Wi-Fi TCP (`TCP_NODELAY` + mDNS 自动发现，1~4ms)**；副通道 **经典蓝牙 RFCOMM (SPP，15~40ms，脱离 Wi-Fi 可用)**。

---

## 核心交互设计：「边说边进输入框」的 3 种场景细化

> [!IMPORTANT]
> **怎么做到真正的“边说边进输入框”，又不误删用户输入框里原有的文字、也不在微信里误发消息？**

### 场景 1：日常语音转文字（AI 后处理关闭 · 默认模式）
- **输入方式**：直接采用 macOS **`CGEvent.keyboardSetUnicodeString`** 写入当前光标（单次 `<2ms`，**完全不碰剪贴板**，完美支持中文/英文/标点/Emoji，绕过系统输入法防乱码）。
- **差量同步算法（`LiveTextDiffer`）**：
  - 记录本次语音会话已经打入输入框的字符串 `injectedText`（严格隔离在本次会话内，**退格次数上限绝不超过 `injectedText.count`，100% 不会删掉用户原本在输入框里的任何文字**）。
  - 每次 `SpeechAnalyzer` 推送最新流式文本 `targetText` 时，按 **Swift 扩展字素簇（`Character`）** 计算 `injectedText` 与 `targetText` 的最长公共前缀长度 `lcpLen`：
    - 仅当末尾有同音字修正时，发送 `injectedText.count - lcpLen` 次 `Backspace`（`kVK_Delete = 0x33`）；
    - 随即发送新增/修正的尾段文本 `targetText.dropFirst(lcpLen)`。
  - **效果**：嘴一动字就顺着光标往外冒，松手瞬间只补齐最后 1~2 个尾音字（`<60ms`），输入框里已经是最终定稿！
- **悬浮预览框角色**：在屏幕角落以紧凑胶囊态显示「🎤 聆听中 + 实时波形 + 当前模式 + 实时延迟(ms)」（不会遮挡输入框，也不抢焦点）。
- **上滑取消保护**：若用户在手机端上滑取消，Mac 端自动按 `injectedText.count` 发送退格撤回本次刚说的内容，输入框恢复原状！

### 场景 2：开启「中 ↔ 英 实时互译」（AI 后处理关闭）
- **双轨实时展示**：
  - **悬浮预览框**：实时显示你正在说的**源语言原文**（如中文）+ 底部译文状态，方便核对听写有没有听错。
  - **目标输入框**：使用 `IncrementalTranslator`（已定稿分句锁定缓存 + 当前尾句 `60ms` 防抖 `.lowLatency` 实时翻译）产出实时译文，同样通过 **`LiveTextDiffer` 边说边打进输入框**！
  - 松手时对最后一句做 `.highFidelity` 精修，若尾句有更地道的表达则自动差量微调，输入框内立即可用。

### 场景 3：开启「AI 后处理」（仅查错字 / 去废话 / 总结为 1、2、3 点 / 自定义 Prompt）
- **为什么此时不在说话中途先往输入框乱写？**  
  比如你选了「总结为 1、2、3 点」，口述 150 字最终只保留 40 字列表；如果先打进输入框再大面积退格全删，在某些富文本/网页编辑器里既闪屏又有副作用。
- **最优衔接**：
  - **说话阶段**：在无焦点悬浮预览框里**实时边说边出字**（清楚看到你说了什么）。
  - **松手瞬间**：立刻发起 OpenAI 兼容 SSE 流式请求（默认关闭思考）：
    - 单行文本（如「仅查错字」「去废话」）：**AI 每流式吐出一段字，就边生成边实时打进输入框**（同时悬浮窗可同步查看），体感极快！
    - 多行列表（含换行符 `\n`，如「总结为 1、2、3 点」）：悬浮预览框实时流式渲染全过程，AI 完成瞬间用**剪贴板保护 `⌘V`** 一次性安全落入输入框——**避免向微信/飞书/聊天网页发送原始 `Return` 键导致把半截消息误发出去！**
  - **容错兜底**：若 API 超时或出错，预览框不消失并保留原文，提供一键「直接上屏原文」或「重试」。

> [!NOTE]
> 设置页同时提供「输入时机」开关：
> - **实时边说边进输入框（默认推荐）**
> - **仅预览框实时显示，松手后一次性上屏**（适合在终端敲复杂命令或特殊编辑器里临时切换）

---

## 关键架构审视：延迟分析与蓝牙 vs Wi-Fi 双通道

### 1. 蓝牙 vs Wi-Fi 对比结论

| 通道 | 单向传输延迟 | 有效带宽 | 使用体验与定位 |
| :--- | :---: | :---: | :--- |
| **局域网 Wi-Fi TCP (`TCP_NODELAY`)** | **1 ~ 4 ms** | 几十~几百 Mbps | **主通道（网络通畅时绝对最优）**：mDNS/Bonjour 自动发现 Mac 免扫码一键连；插 USB 走 `adb reverse` 可达 `<1ms`。 |
| **经典蓝牙 RFCOMM (SPP)** | **15 ~ 40 ms** | ~1~2 Mbps（传 32KB/s PCM 绰绰有余） | **副通道（无 Wi-Fi / 公司隔离网络兜底）**：系统配对一次即可脱离网络随时直连。 |
| **低功耗蓝牙 BLE (GATT)** | **30 ~ 80 ms** | 极窄，易抖动 | **不采用**。 |

### 2. 全链路 6 项极致低延迟优化

| 链路环节 | 极致低延迟方案 | 目标耗时 |
| :--- | :--- | :---: |
| **1. 手机采音** | Android 原生 `AudioRecord`（`VOICE_RECOGNITION`），**20ms 一帧（640B）**，原生线程直发输出流 | **~20 ms** |
| **2. 网络传输** | 双端 TCP 强制 **`TCP_NODELAY = true`** 禁用 Nagle 攒包；蓝牙直写 RFCOMM 流 | **1 ~ 4 ms** (Wi-Fi)<br>**~25 ms** (蓝牙) |
| **3. ASR 识别** | App 启动/连接时 **预热 `SpeechAnalyzer`**（`.processLifetime` 常驻 Neural Engine）；优先低首字延迟流式选项；收到 `AUDIO_END` 立即 `finalizeAndFinishThroughEndOfInput()` | **首字 30 ~ 80 ms**<br>**收尾 50 ~ 100 ms** |
| **4. 实时中英翻译** | **增量分句缓存**：已定稿句缓存不重译，仅当前活跃尾句做 `60ms` 去抖的 `TranslationSession(.lowLatency)` 翻译 | **~30 ~ 60 ms** |
| **5. 实时上屏** | **`CGEvent.keyboardSetUnicodeString` + LCP 增量差量直输**，不碰剪贴板；仅含 `\n` 多行文本走 `<15ms` 剪贴板保护 `⌘V` 防聊天框误发 | **< 2 ~ 5 ms / 帧** |
| **6. 可选 AI 后处理** | `URLSession` HTTP/2 Keep-Alive 复用 + SSE 流式 + **默认关闭思考** | 取决于所填模型首字速度 |

> **综合体感目标（Wi-Fi 通畅、日常直输模式）**：  
> 开口到输入框蹦出第一个字 **~60–110ms**；中英实时互译进入输入框 **~100–170ms**；松手瞬间输入框里的文字已基本完整，收尾 **<100ms**。

---

## 系统整体架构

```mermaid
flowchart LR
    subgraph Android["Android 端 (Kotlin + Jetpack Compose · SDK 35)"]
        A1["LowLatencyAudioRecorder<br/>16kHz / 16bit / Mono / 20ms(640B)"]
        A2["TransportClient<br/>① Wi-Fi TCP (TCP_NODELAY + NSD 自动发现)<br/>② 经典蓝牙 RFCOMM (SPP UUID)"]
        A3["UI: 模式切换 / AI 预设 / 实时回显 / 按住说话(上滑取消)"]
        A1 --> A2
        A3 <--> A2
    end

    subgraph Mac["Mac 端 (Apple Silicon · Swift 6 / SwiftUI 菜单栏应用)"]
        M1["双通道接入层<br/>① NWListener TCP (noDelay + Bonjour)<br/>② IOBluetooth RFCOMM Server"]
        M2["FrameCodec 二进制帧状态机"]
        M3["AppleSpeechEngine<br/>(SpeechAnalyzer 预热常驻 + ASREngine 协议)"]
        M4["IncrementalTranslator<br/>(macOS 26.4+ TranslationSession 分句缓存)"]
        M5["OpenAICompatClient (可选)<br/>纯手动配置 · 默认关闭思考 · SSE 流式"]
        M6["LiveTextInjector (LCP 差量 Unicode 直输 / 多行保护粘贴)<br/>+ FloatingPreviewPanel (无焦点 NSPanel HUD)"]
        M1 --> M2 --> M3 --> M4 --> M5 --> M6
    end

    A2 <== "统一二进制帧协议<br/>(Wi-Fi 1~4ms / 蓝牙 15~40ms)" ==> M1
    M6 -. "TEXT_PARTIAL / AI_DELTA / FINAL" .-> M1
```

### 统一二进制通信协议（Wi-Fi TCP 与蓝牙 RFCOMM 共用）

定长 Big-Endian 帧头（7 字节）：

```text
+------------------+------------+------------------+----------------------+
| Magic (2 bytes)  | Type (1 B) | Length (4 bytes) | Payload (N bytes)    |
| 0x53, 0x54 ("ST")| UInt8      | UInt32           | Binary PCM or UTF-8  |
+------------------+------------+------------------+----------------------+
```

| MsgType | 方向 | Payload | 说明 |
| :---: | :---: | :--- | :--- |
| `0x01` `AUTH` | 手机 → Mac | JSON `{"token":"...","device":"...","transport":"wifi|bt"}` | 鉴权握手 |
| `0x02` `AUTH_OK` | Mac → 手机 | JSON `{"speechMode":"zh_to_zh","liveInject":true,"aiEnabled":false,"activePresetId":"...","presets":[...]}` | 同步当前配置与 AI 预设 |
| `0x03` `AUDIO_START` | 手机 → Mac | JSON `{"sampleRate":16000,"channels":1,"bitDepth":16,"speechMode":"...","aiEnabled":...,"presetId":"..."}` | 开启本次语音会话 |
| `0x04` `AUDIO_PCM` | 手机 → Mac | 原始 16kHz 16-bit Signed LE Mono PCM（640B / 20ms） | 低延迟实时音频帧 |
| `0x05` `AUDIO_END` | 手机 → Mac | 空 | 结束输入，冲刷末尾音节/触发 AI |
| `0x06` `AUDIO_CANCEL` | 手机 → Mac | 空 | 上滑取消，丢弃并退格撤回本次已实时写入的文字 |
| `0x10` `TEXT_PARTIAL` | Mac → 手机 | JSON `{"committed":"...","volatile":"...","translated":"...","latencyMs":42}` | 实时转写/译文与延迟观测值 |
| `0x11` `TEXT_AI_DELTA` | Mac → 手机 | JSON `{"text":"...","presetName":"..."}` | AI 流式增量 |
| `0x12` `TEXT_FINAL` | Mac → 手机 | JSON `{"raw":"...","translated":"...","final":"...","injected":true,"totalMs":85}` | 完成回执 |
| `0x13` `ERROR` | Mac → 手机 | JSON `{"code":"...","message":"..."}` | 错误提示 |
| `0x20` `SYNC_CONFIG` | 双向 | JSON `{"speechMode":"...","liveInject":...,"aiEnabled":...,"activePresetId":"..."}` | 任一端改选项即时同步 |
| `0x7F` `HEARTBEAT` | 双向 | 空 | 5s 心跳 + RTT 延迟测量 |

---

## 目录结构与模块清单

```text
/Users/maxwell/code/speaktotext/
├── docs/
│   └── protocol.md                              # 统一二进制帧协议规范
├── macos/                                       # Apple Silicon 原生 macOS 菜单栏应用
│   ├── Package.swift                            # Swift 6 / macOS 26 Package 配置
│   ├── Scripts/
│   │   └── build_app.sh                         # 编译 arm64 并封装 SpeakToText.app + Info.plist + 签名
│   ├── Sources/SpeakToText/
│   │   ├── App/
│   │   │   ├── SpeakToTextApp.swift             # MenuBarExtra 入口、设置窗口与生命周期
│   │   │   └── AppState.swift                   # 全局状态管理（连接、RTT、模式、实时文本、AI、历史）
│   │   ├── Transport/
│   │   │   ├── FrameCodec.swift                 # 二进制帧编解码状态机（防粘包/拆包）
│   │   │   ├── TransportServer.swift            # 统一传输层协议
│   │   │   ├── WiFiTCPServer.swift              # NWListener (noDelay=true) + Bonjour (_speaktotext._tcp)
│   │   │   ├── BluetoothRFCOMMServer.swift      # IOBluetooth RFCOMM SPP 服务端
│   │   │   └── PairingQRCode.swift              # 局域网 IP 探测 + 备用二维码
│   │   ├── ASR/
│   │   │   ├── ASREngine.swift                  # 可插拔识别引擎协议（预留二期 SenseVoice）
│   │   │   ├── AppleSpeechEngine.swift          # macOS 26 SpeechAnalyzer 预热常驻 + 极速流式识别
│   │   │   └── PCMBufferConverter.swift         # 16kHz Int16 PCM → 引擎最优 AVAudioFormat
│   │   ├── Translation/
│   │   │   ├── SpeechMode.swift                 # 4 种模式：zhToZh / enToEn / zhToEn / enToZh
│   │   │   └── IncrementalTranslator.swift      # macOS 26.4+ TranslationSession + 增量分句缓存
│   │   ├── AI/
│   │   │   ├── PromptPreset.swift               # 4 个内置预设 + 自定义 Prompt 管理
│   │   │   ├── KeychainStore.swift              # API Key 安全存 Keychain
│   │   │   └── OpenAICompatClient.swift         # 纯手动 OpenAI 兼容 SSE 流式客户端 + 默认关闭思考
│   │   ├── Input/
│   │   │   ├── LiveTextDiffer.swift             # 纯逻辑 LCP 差量计算（严格限制在本次会话字符范围内）
│   │   │   └── TextInjector.swift               # CGEvent Unicode 毫秒直输 + Backspace 差量修正 + 多行保护粘贴
│   │   └── UI/
│   │       ├── FloatingPreviewPanel.swift       # 无焦点 NSPanel 实时预览/状态条
│   │       ├── MenuBarView.swift                # 菜单栏面板：通道/RTT、输入模式、翻译选项、AI 预设、历史
│   │       └── SettingsView.swift               # 翻译包管理、纯手动 AI 参数、Prompt 编辑器、权限诊断
│   └── Tests/SpeakToTextTests/
│       ├── FrameCodecTests.swift
│       ├── LiveTextDifferTests.swift            # 中英混排/Emoji/同音修正/上滑全撤回/绝不越界删除单测
│       ├── IncrementalTranslatorTests.swift     # 分句切分与缓存命中单测
│       ├── OpenAICompatClientTests.swift        # URL 规范化、手动 JSON 合并、SSE 解析、<think> 剥离单测
│       └── PromptPresetTests.swift
└── android/                                     # 原生 Android 应用 (Kotlin + Jetpack Compose · SDK 35)
    ├── settings.gradle.kts
    ├── build.gradle.kts
    ├── gradle.properties
    └── app/
        ├── build.gradle.kts
        └── src/main/
            ├── AndroidManifest.xml              # RECORD_AUDIO / INTERNET / BLUETOOTH_CONNECT / SCAN
            └── java/com/speaktotext/android/
                ├── MainActivity.kt
                ├── protocol/
                │   └── FrameCodec.kt            # 与 Mac 端字节级一致的协议编解码
                ├── transport/
                │   ├── TransportClient.kt
                │   ├── WiFiTcpClient.kt         # TCP_NODELAY + Android NsdManager 自动发现 Mac
                │   └── BluetoothRfcommClient.kt # 经典蓝牙 RFCOMM 直连已配对 Mac
                ├── audio/
                │   └── LowLatencyAudioRecorder.kt # 16kHz Mono PCM · 20ms(640B) 低延迟采音
                └── ui/
                    ├── MainViewModel.kt
                    └── SpeakScreen.kt           # 模式/翻译切换、AI 预设条、实时回显、大录音键(上滑取消)
```

---

## 验证计划

### 1. 自动化单元测试
- **Mac 端**（在 `macos/` 目录运行 `swift test`）：
  - `FrameCodecTests`：粘包、逐字节半包、异常恢复、大包拦截。
  - `LiveTextDifferTests`：纯中文增量、末尾同音字替换、中英混排、Emoji 扩展字素簇、上滑取消全量撤回、绝不越界删除会话外字符。
  - `IncrementalTranslatorTests`：已定稿分句缓存命中与活跃尾句更新。
  - `OpenAICompatClientTests`：Base URL 规范化、手动关闭思考 JSON 浅合并、非法 JSON 校验、SSE 解析、`reasoning_content` 忽略与跨分片 `<think>...</think>` 剥离。
  - `PromptPresetTests`：内置预设与自定义增删改持久化。
- **Android 端**（在 `android/` 目录运行 `./gradlew testDebugUnitTest assembleDebug`）：
  - 验证 `FrameCodecTest` 与 Mac 端字节级兼容，并产出可安装的 `app-debug.apk`。

### 2. 本地模拟与延迟实测
- 运行本地测试脚本模拟手机以 20ms 节拍向 Mac 发送中文/英文 PCM 流，实测首字延迟、实时差量上屏节奏及 `AUDIO_END` 收尾耗时。

### 3. 真机手动联调（Mac + Android 手机）
1. Mac 运行 `SpeakToText.app`，授予「辅助功能」「语音识别」「蓝牙」「本地网络」权限，确认离线翻译包就绪。
2. `adb install` 安装 `app-debug.apk` 到手机，授予麦克风与附近设备权限。
3. 依次实测：
   - **边说边进输入框（核心）**：光标放在备忘录 / VS Code / 微信，手机按住说话，验证**说话过程中文字实时蹦进输入框、同音字平滑自修正、松手时文字已在输入框内**；测试上滑取消时自动撤回本次刚输入的文字且不误删原有内容。
   - **Wi-Fi 自动发现 + 蓝牙无网切换**：同 Wi-Fi 点选自动发现的 Mac 查看 RTT（`<5ms`）；关 Wi-Fi 切换蓝牙通道直连验证离线可用。
   - **中英实时互译**：切换 `中 → 英` / `英 → 中`，验证悬浮框对照显示原文、输入框实时输出译文。
   - **纯手动 AI 后处理**：填入 OpenAI 兼容参数点「测试连接」通过；测试默认关闭思考、单行查错字流式上屏、以及「总结为 1、2、3 点」多行安全上屏（在微信/聊天框中绝不误触回车发送消息）。
