# SpeakToText iOS 客户端（iOS 16.0+）

面向 iPhone（覆盖 `iOS 16.0+` 及用户主力机 **iPhone 13 Pro / iOS 27**）的原生 SwiftUI 低延迟语音输入客户端，支持与 Mac / Windows / Linux 桌面端通过局域网 Wi-Fi（1~4ms）或 AirDrop 同款 **AWDL 点对点直连**（3~6ms，无需同一路由器）实时通信。

## 目录结构

```text
ios/
├── project.yml                  # XcodeGen 声明式工程配置
├── SpeakToTextiOSCore/          # SwiftPM 核心协议与音频切片包（可在本机直接 swift test）
│   ├── Package.swift
│   ├── Sources/SpeakToTextiOSCore/
│   │   ├── FrameCodec.swift     # 7B Big-Endian "ST" 帧编解码、4MB 防 OOM、8B 心跳 RTT
│   │   ├── ProtocolModels.swift # 0x01~0x7F 消息载荷（含可选 noiseMode / voiceprintEnrolled）
│   │   ├── SpeechMode.swift     # 4 语种/互译枚举
│   │   ├── NoiseMode.swift      # 降噪 3 模式（安静直通 / 所有人可用 / 仅限本人）
│   │   ├── AudioPCMChunker.swift# 16kHz Int16 LE Mono 严格 640B/20ms 切片 + RMS 振幅
│   │   └── EndpointParser.swift # 扫码 JSON & 手动 IPv4/IPv6/主机名解析
│   └── Tests/SpeakToTextiOSCoreTests/
└── SpeakToTextiOSApp/           # 原生 SwiftUI App 源码
    ├── Info.plist               # 麦克风、本地网络、Bonjour (_speaktotext._tcp)、相机权限声明
    ├── SpeakToTextiOSApp.swift
    ├── Transport/
    │   ├── MacDiscoveryBrowser.swift # NWBrowser (includePeerToPeer = true)
    │   └── PeerTCPClient.swift       # NWConnection (noDelay = true + includePeerToPeer = true)
    ├── Audio/
    │   └── LowLatencyAudioEngine.swift # 20ms IO Buffer + AVAudioConverter 16kHz PCM + 打断处理
    ├── ViewModels/
    │   └── SpeakViewModel.swift
    └── Views/
        ├── VoiceInputView.swift
        ├── ConnectMacView.swift
        └── QRScannerSheet.swift
```

## 本机运行核心单元测试（无需 Xcode.app）

```bash
cd /Users/maxwell/code/speaktotext/ios/SpeakToTextiOSCore
swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks
```

## 免费 Apple ID + iPhone 13 Pro（iOS 27）两种装机方式

### 方式一：本机安装 Xcode 数据线直连真机 Run（推荐开发调试）
1. 从 Mac App Store 安装 `Xcode`（或使用 `xcode-select` 切换到 Xcode）。
2. 安装 `XcodeGen` 并生成工程：
   ```bash
   brew install xcodegen
   cd /Users/maxwell/code/speaktotext/ios
   xcodegen generate
   open SpeakToTextiOS.xcodeproj
   ```
3. 在 Xcode 顶部选择 `SpeakToTextiOS` Target → `Signing & Capabilities`：
   - 勾选 `Automatically manage signing`；
   - `Team` 选择你的免费 Apple ID（Personal Team）；
   - 如 Bundle ID 冲突，将 `com.speaktotext.ios` 改为唯一的后缀（例如 `com.yourname.speaktotext.ios`）。
4. 数据线连接 iPhone 13 Pro（开启开发者模式并在手机端「设置 → 通用 → VPN 与设备管理」信任证书），点击 `Run` 即可装机调试。
   - 免费 Apple ID 签名有效期为 7 天，到期重新点一次 `Run` 即可。

### 方式二：GitHub Actions 云端自动构建 `.ipa` + SideStore / AltStore 侧载（无需本机 12GB Xcode）
1. 将仓库推送到 GitHub 后，`.github/workflows/build-ios.yml` 会在 `macos-latest` 云端自动完成：
   - 运行 `SpeakToTextiOSCore` 全部单元测试；
   - `xcodegen generate` 生成工程；
   - `xcodebuild -sdk iphoneos CODE_SIGNING_ALLOWED=NO` 编译并打包无签名 **`SpeakToTextiOS.ipa`** 上传为 Workflow Artifact（也可在 GitHub Actions 页面点击 `Run workflow` 手动触发）。
2. 在 iPhone 13 Pro 上下载 Artifact 解压拿到 `SpeakToTextiOS.ipa`：
   - **推荐 SideStore**：手机端首次通过电脑完成一次 SideStore 配对后，后续直接在 iPhone 上导入 `SpeakToTextiOS.ipa` 使用免费 Apple ID 重签安装，并可在仅连 Wi-Fi（配合 WireGuard 本地回环）时在手机端**全自动 7 天续签**，无需再插电脑；
   - **或 AltStore**：电脑运行 AltServer，同一 Wi-Fi 下将 `.ipa` 拖入 AltStore 侧载安装并定期自动刷新。
3. 首次装机后，在 iPhone「设置 → 通用 → VPN 与设备管理」信任开发者证书，并在首次打开 App 时允许 **麦克风**、**本地网络**（Bonjour / AWDL 发现必需）权限。
