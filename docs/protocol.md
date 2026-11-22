# SpeakToText 统一通信协议规范 (v1)

本规范定义了 **Android 客户端** 与 **macOS 服务端** 之间共用的二进制帧协议与传输层参数。**Wi-Fi TCP** 与 **经典蓝牙 RFCOMM (SPP)** 双通道共用完全一致的帧格式与消息语义。

---

## 1. 传输层参数

### 1.1 Wi-Fi 局域网 TCP（主通道）
- **默认端口**：`19876`（TCP）
- **低延迟套接字选项**：
  - Mac 服务端：`NWProtocolTCP.Options.noDelay = true`（禁用 Nagle 算法）
  - Android 客户端：`socket.tcpNoDelay = true`，`socket.trafficClass = 0x10`（`IPTOS_LOWDELAY`）
- **服务发现**：Bonjour / mDNS
  - Service Type：`_speaktotext._tcp`（Android `NsdManager` 使用 `_speaktotext._tcp.`）
- **USB 有线调试直连**：可通过 `adb reverse tcp:19876 tcp:19876`，Android 连接 `127.0.0.1:19876`。

### 1.2 经典蓝牙 RFCOMM / SPP（副通道）
- **Service UUID (128-bit)**：`9A7F3C20-5B4E-4D1A-8E2B-7C1D9E4F6A01`
- **Service Name**：`SpeakToText`
- **兼容策略**：Android 先尝试安全连接 `createRfcommSocketToServiceRecord(UUID)`，失败后回退 `createInsecureRfcommSocketToServiceRecord(UUID)`；Mac 通过 `IOBluetoothSDPServiceRecord` 发布该 UUID 并监听 RFCOMM 通道打开通知。

---

## 2. 二进制帧格式（Big-Endian）

每条消息均封装为定长 7 字节帧头 + 变长载荷：

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|     Magic[0]    |     Magic[1]    |   Type    |               |
|   0x53 ('S')    |   0x54 ('T')    |  (UInt8)  |  Length[0..1] |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+               +
|         Length[2..3] (UInt32 Big-Endian)      |  Payload ...  |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

| 字段 | 长度 | 字节序 | 说明 |
| --- | --- | --- | --- |
| `Magic` | 2 Bytes | 固定 | `0x53, 0x54`（ASCII `"ST"`） |
| `Type` | 1 Byte | 无符号 | 消息类型 `MsgType` (`0x01` ~ `0x7F`) |
| `Length` | 4 Bytes | Big-Endian `UInt32` | `Payload` 字节长度（可为 `0`） |
| `Payload` | `Length` Bytes | UTF-8 JSON / 原始二进制 | 具体内容由 `Type` 决定 |

### 安全与健壮性约束
- **最大帧长**：单帧 `Length` 上限为 **`4 * 1024 * 1024`（4 MB）**。超过上限立即丢弃/报错，防止恶意包或错位导致的 OOM。
- **粘包与半包**：接收端必须基于流式状态机缓存不完整字节，按 `Magic` 对齐、读满 7 字节头后等待 `Length` 字节完整到达后再派发。若 `Magic` 不匹配，需逐字节滑动寻找下一个 `0x53 0x54` 或关闭异常会话。

---

## 3. 消息类型定义 (`MsgType`)

### 3.1 `0x01` `AUTH` (Android → Mac)
连接建立后发送的握手鉴权帧。Payload 为 UTF-8 JSON：
```json
{
  "token": "",
  "device": "Pixel 9 Pro",
  "transport": "wifi"
}
```
- `token`: 配对码 / 鉴权口令（服务端未启用强制 token 时可为空字符串；蓝牙直连可免 token）。
- `device`: 手机设备名称（如 `Build.MODEL`）。
- `transport`: `"wifi"` 或 `"bt"`。

### 3.2 `0x02` `AUTH_OK` (Mac → Android / iOS / Desktop)
鉴权通过后的初始化配置下发。Payload 为 UTF-8 JSON：
```json
{
  "speechMode": "zh_to_zh",
  "liveInject": true,
  "aiEnabled": false,
  "activePresetId": "typo",
  "noiseMode": "off",
  "voiceprintEnrolled": false,
  "presets": [
    { "id": "typo", "name": "仅查错字", "isBuiltin": true },
    { "id": "clean", "name": "去口语废话", "isBuiltin": true },
    { "id": "bullets", "name": "总结为 1、2、3 点", "isBuiltin": true },
    { "id": "formal", "name": "润色为书面语", "isBuiltin": true }
  ]
}
```
- `speechMode` 取值：`"zh_to_zh"`（中文）、`"en_to_en"`（英文）、`"zh_to_en"`（中 → 英）、`"en_to_zh"`（英 → 中）。
- `noiseMode`（可选，向后兼容）：`"off"`（安静直通）、`"general"`（所有人可用 / GTCRN + 硬件降噪）、`"personal"`（仅限本人 / VoxLock 声纹锁人声）。
- `voiceprintEnrolled`（可选，向后兼容）：桌面端是否已录入本人 `>=3s` 声纹。

### 3.3 `0x03` `AUDIO_START` (Android / iOS → Mac)
开启一次语音输入会话。Payload 为 UTF-8 JSON：
```json
{
  "sampleRate": 16000,
  "channels": 1,
  "bitDepth": 16,
  "speechMode": "zh_to_zh",
  "liveInject": true,
  "aiEnabled": false,
  "presetId": "typo",
  "noiseMode": "off"
}
```

### 3.4 `0x04` `AUDIO_PCM` (Android → Mac)
实时音频流帧，无 JSON 包装。Payload 为原始 **16kHz / 16-bit Signed Little-Endian / Mono PCM** 字节流。
- 推荐切片：每帧 **20ms = 320 采样 = 640 Bytes**。

### 3.5 `0x05` `AUDIO_END` (Android → Mac)
- **Payload**：空（`Length = 0`）。
- **语义**：用户松手 / 结束本次语音输入，Mac 端冲刷识别尾音节并定稿；若开启翻译则做高精度定稿；若开启 AI 后处理则发起 SSE 流式请求。

### 3.6 `0x06` `AUDIO_CANCEL` (Android → Mac)
- **Payload**：空（`Length = 0`）。
- **语义**：用户在手机端上滑取消。Mac 端立即中止本次识别/翻译/AI 会话，若处于「边说边进输入框」模式，按本次会话已注入的扩展字素簇（`Character`）数量精确发送退格键全部撤回，**绝不越界删除输入框原有文字**。

### 3.7 `0x10` `TEXT_PARTIAL` (Mac → Android)
实时转写与翻译增量回显。Payload 为 UTF-8 JSON：
```json
{
  "committed": "我们今天",
  "volatile": "把延迟压到了三毫秒",
  "translated": "Today we reduced the latency to 3 ms",
  "latencyMs": 42
}
```
- `committed`: 已定稿文本。
- `volatile`: 活跃识别中的临时文本。
- `translated`: 若当前为互译模式，附带实时译文；否则为空字符串 `""`。
- `latencyMs`: 从收到首帧音频或最新增量到识别产出的观测耗时（毫秒）。

### 3.8 `0x11` `TEXT_AI_DELTA` (Mac → Android)
AI 后处理流式增量（已剥离 `reasoning_content` 与 `<think>...</think>`）。Payload 为 UTF-8 JSON：
```json
{
  "text": "1. Wi-Fi 传输帧延迟已优化至 3ms 以内\n",
  "presetName": "总结为 1、2、3 点"
}
```

### 3.9 `0x12` `TEXT_FINAL` (Mac → Android)
本次会话最终结果回执。Payload 为 UTF-8 JSON：
```json
{
  "raw": "我们今天把延迟压到了三毫秒以内",
  "translated": "Today we reduced the latency under 3 ms",
  "final": "Today we reduced the latency under 3 ms",
  "injected": true,
  "totalMs": 85
}
```

### 3.10 `0x13` `ERROR` (Mac → Android)
错误通知。Payload 为 UTF-8 JSON：
```json
{
  "code": "AUTH_FAILED",
  "message": "Invalid pairing token"
}
```
常见错误码：`AUTH_FAILED`、`ASR_UNAVAILABLE`、`TRANSLATION_UNAVAILABLE`、`AI_FAILED`、`INVALID_FRAME`。

### 3.11 `0x20` `SYNC_CONFIG` (双向)
任一端修改配置后即时向对端同步。Payload 为 UTF-8 JSON（字段均为可选或全量）：
```json
{
  "speechMode": "zh_to_en",
  "liveInject": true,
  "aiEnabled": true,
  "activePresetId": "bullets",
  "noiseMode": "general",
  "voiceprintEnrolled": true
}
```
当 Mac 端新增/重命名/删除预设并需要刷新手机端预设胶囊时，也可附带 `presets` 数组：
```json
{
  "speechMode": "zh_to_en",
  "liveInject": true,
  "aiEnabled": true,
  "activePresetId": "bullets",
  "presets": [
    { "id": "typo", "name": "仅查错字", "isBuiltin": true }
  ]
}
```

### 3.12 `0x30` `CLIENT_TEXT_START` (iOS / 手机端 → Mac / Desktop)
开启一次**手机端本地语音转文字直传**会话（服务端无需启动任何本地 ASR 引擎或降噪器）。Payload 为 UTF-8 JSON：
```json
{
  "speechMode": "zh_to_zh",
  "liveInject": true,
  "aiEnabled": false,
  "presetId": "typo",
  "source": "ios_speech_analyzer"
}
```
- `source`（可选）：手机端本地识别引擎标识，如 `"ios_speech_analyzer"`（iOS 26+）或 `"ios_sf_speech"`（iOS 16–25）。

### 3.13 `0x31` `CLIENT_TEXT_PARTIAL` (iOS / 手机端 → Mac / Desktop)
手机端本地识别实时增量文本直传。Payload 为 UTF-8 JSON：
```json
{
  "committed": "今天下午",
  "volatile": "去开会"
}
```
- 桌面端直接将其接入实时互译（若开启）与 `LiveTextDiffer` 边说边进输入框 / 悬浮预览框链路。

### 3.14 `0x32` `CLIENT_TEXT_FINAL` (iOS / 手机端 → Mac / Desktop)
手机端本地识别最终定稿文本直传。Payload 为 UTF-8 JSON：
```json
{
  "text": "今天下午去开会。"
}
```
- 桌面端完成最终翻译 / 可选 AI 后处理 / 定稿上屏，并照常回发 `0x12 TEXT_FINAL`。若手机端上滑取消，仍复用 `0x06 AUDIO_CANCEL`。

### 3.15 `0x7F` `HEARTBEAT` (双向)
保活与实时 RTT 测算。
- **Payload**：可为空（0 字节），或携带 8 字节时间戳（如 Android `System.nanoTime()` Big-Endian 8 Bytes）。
- **语义**：接收方收到 `0x7F` 后立即原样回发一条带有相同 Payload 的 `0x7F` 帧，发起端据此计算实时往返延迟（RTT ms）。

---

## 4. 配对二维码载荷格式

Mac 端菜单栏可展开扫码配对二维码，编码内容为 UTF-8 JSON：
```json
{
  "v": 1,
  "name": "Maxwell's MacBook Pro",
  "host": "192.168.31.104",
  "port": 19876,
  "token": ""
}
```
