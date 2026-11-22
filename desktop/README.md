# SpeakToText Desktop (Windows 10/11 & Linux X11/Wayland)

跨平台桌面端接收器，与 Android / iOS 手机端共用同一套二进制帧协议（`7B Big-Endian "ST"` 帧头 + `19876` `TCP_NODELAY` + mDNS `_speaktotext._tcp.local.` + 配对二维码）。

## 功能特性

- **双 ASR 引擎**：
  - **本地流式 (`sherpa-onnx`)**：`Silero VAD v4` + `Streaming Paraformer bilingual-zh-en int8` + `CT-Transformer int8` 标点（`0.4s` 前置环形缓冲 + `+0.8s` 尾静音冲刷），可选串联 **GTCRN 通用环境降噪** 与 **VoxLock 4 秒声纹锁人声**；模型自动下载至用户数据目录（Windows `%APPDATA%/SpeakToText/models` / Linux `~/.local/share/SpeakToText/models`）。
  - **云端 OpenAI 兼容 ASR (`/v1/audio/transcriptions`)**：纯手动填写 Base URL / API Key / Model / Language / Prompt，支持「松手整段识别」与「本地 RMS VAD 停顿分句半实时」双模式。
- **跨平台边说边进输入框**：
  - **Windows**：纯 `ctypes` 调用 Win32 `SendInput`（`KEYEVENTF_UNICODE` 实时单行 + `VK_BACK` LCP 差量修正 + 含换行符时剪贴板备份/恢复 `Ctrl+V` 保护）。
  - **Linux**：自动探测 **Wayland**（`wtype` / `ydotool` + `wl-copy`）与 **X11**（`xdotool` + `xclip` / `xsel`），提供依赖缺失诊断与安装提示。
- **纯手动 OpenAI 兼容 AI 后处理**：
  - 内置与 macOS 端完全一致的 4 套预设（仅查错字 / 去口语废话 / 总结为 1、2、3 点 / 润色为书面语）+ 自定义增删改；默认关闭思考并浅合并附加 JSON、忽略 `reasoning_content`、跨分片状态机剥离 `<think>...</think>`。
- **PySide6 (Qt6) 原生界面与无焦点悬浮预览框**：
  - 4 Tab 主窗口（控制台 / 连接与引擎 / AI 接口 / Prompt 预设）+ 系统托盘常驻 + 鼠标穿透无焦点悬浮 HUD；支持 `--headless --diagnose` 无桌面服务器诊断模式。

## 快速启动

### Windows 10/11
双击或运行：
```bat
run_windows.bat
```

### Linux (Ubuntu / Debian / Arch / Fedora)
建议先安装当前桌面会话对应的文本注入工具：
- **X11**: `sudo apt install xdotool xclip`（或 `xsel`）
- **Wayland**: `sudo apt install wtype wl-clipboard`

然后运行：
```bash
chmod +x run_linux.sh
./run_linux.sh
```

### CLI 诊断模式（无图形环境 / 服务器）
```bash
python -m speak_to_text --headless --diagnose
```

## 运行测试

```bash
cd desktop
pytest -v
```
