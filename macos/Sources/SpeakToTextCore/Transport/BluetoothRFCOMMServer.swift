import Foundation
@preconcurrency import IOBluetooth

/// Classic Bluetooth RFCOMM (SPP) server using `IOBluetooth`.
/// Publishes SDP record with UUID `9A7F3C20-5B4E-4D1A-8E2B-7C1D9E4F6A01`, writes off-main-thread,
/// and parses `0x04 AUDIO_PCM` on a dedicated parse queue so PCM audio bypasses `@MainActor`.
@MainActor
public final class BluetoothRFCOMMServer: NSObject, TransportServer {
    public let kind: TransportKind = .bluetooth
    public var onEvent: ((TransportEvent) -> Void)?
    public var onAudioStartHot: (@Sendable () -> Void)? {
        get { stateLock.withLock { audioStartHotHandler } }
        set { stateLock.withLock { audioStartHotHandler = newValue } }
    }
    public var onAudioPCM: (@Sendable (Data) -> Void)? {
        get { stateLock.withLock { pcmHandler } }
        set { stateLock.withLock { pcmHandler = newValue } }
    }

    public private(set) var isListening: Bool = false
    public private(set) var channelID: BluetoothRFCOMMChannelID = 1

    private var sdpRecord: IOBluetoothSDPServiceRecord?
    private var incomingNotification: IOBluetoothUserNotification?
    private var activeChannel: IOBluetoothRFCOMMChannel?

    private let stateLock = NSLock()
    private nonisolated(unsafe) var audioStartHotHandler: (@Sendable () -> Void)?
    private nonisolated(unsafe) var pcmHandler: (@Sendable (Data) -> Void)?
    private nonisolated(unsafe) var codec = FrameCodec()

    private let writeQueue = DispatchQueue(label: "com.speaktotext.bt.rfcomm.write", qos: .userInteractive)
    private let parseQueue = DispatchQueue(label: "com.speaktotext.bt.rfcomm.parse", qos: .userInteractive)
    private let sdpQueue = DispatchQueue(label: "com.speaktotext.bt.sdp", qos: .userInitiated)
    private var startGeneration: UInt64 = 0

    public override init() {
        super.init()
    }

    public func start() throws {
        stop()

        guard let serviceUUID = UUID(uuidString: ProtocolConstants.bluetoothServiceUUID) else {
            throw NSError(domain: "SpeakToText.BT", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid BT UUID"])
        }

        let gen = startGeneration
        let uuidBytes = withUnsafeBytes(of: serviceUUID.uuid) { Data($0) }
        let serviceName = ProtocolConstants.bluetoothServiceName

        // Publish SDP record off @MainActor because IOBluetoothCoreBluetoothCoordinator
        // waits on an internal semaphore that can deadlock if called synchronously on main thread before RunLoop starts.
        sdpQueue.async { [weak self] in
            let sdpDict: [String: Any] = [
                "0001 - ServiceClassIDList": [uuidBytes],
                "0004 - ProtocolDescriptorList": [
                    [Data([0x01, 0x00])],
                    [
                        Data([0x00, 0x03]),
                        [
                            "DataElementType": 1,
                            "DataElementSize": 1,
                            "DataElementValue": NSNumber(value: UInt8(1))
                        ]
                    ]
                ],
                "0005 - BrowseGroupList": [Data([0x10, 0x02])],
                "0100 - ServiceName*": serviceName
            ]

            guard let published = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: sdpDict) else {
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == gen else { return }
                    self.onEvent?(.error("无法发布蓝牙 SDP 服务（请检查蓝牙是否开启及权限是否授予）"))
                }
                return
            }

            var assignedChannel: BluetoothRFCOMMChannelID = 1
            let status = published.getRFCOMMChannelID(&assignedChannel)
            guard status == kIOReturnSuccess else {
                published.remove()
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == gen else { return }
                    self.onEvent?(.error("获取分配的 RFCOMM Channel ID 失败 (status=\(status))"))
                }
                return
            }

            nonisolated(unsafe) let publishedRecord = published
            let resolvedChannel = assignedChannel
            Task { @MainActor [weak self] in
                guard let self, self.startGeneration == gen else {
                    publishedRecord.remove()
                    return
                }
                self.sdpRecord = publishedRecord
                self.channelID = resolvedChannel
                self.incomingNotification = IOBluetoothRFCOMMChannel.register(
                    forChannelOpenNotifications: self,
                    selector: #selector(self.handleChannelOpened(_:channel:)),
                    withChannelID: resolvedChannel,
                    direction: kIOBluetoothUserNotificationChannelDirectionIncoming
                )
                self.isListening = (self.incomingNotification != nil)
                if !self.isListening {
                    publishedRecord.remove()
                    self.sdpRecord = nil
                    self.onEvent?(.error("注册 RFCOMM 通道监听失败"))
                }
            }
        }
    }

    public func stop() {
        startGeneration &+= 1

        activeChannel?.setDelegate(nil)
        activeChannel?.close()
        activeChannel = nil

        incomingNotification?.unregister()
        incomingNotification = nil

        sdpRecord?.remove()
        sdpRecord = nil

        isListening = false
        stateLock.withLock { codec.reset() }
    }

    public func send(type: MsgType, payload: Data = Data()) {
        guard let channel = activeChannel, channel.isOpen() else { return }
        do {
            let packet = try FrameCodec.encode(type: type, payload: payload)
            let mtu = max(64, Int(channel.getMTU()))
            nonisolated(unsafe) let targetChannel = channel
            writeQueue.async { [weak self] in
                guard targetChannel.isOpen() else { return }
                var offset = 0
                while offset < packet.count {
                    let len = min(mtu, packet.count - offset)
                    var chunk = Data(packet[offset..<(offset + len)])
                    let writeStatus = chunk.withUnsafeMutableBytes { rawBuf -> IOReturn in
                        guard let base = rawBuf.baseAddress else { return kIOReturnBadArgument }
                        return targetChannel.writeSync(base, length: UInt16(len))
                    }
                    if writeStatus != kIOReturnSuccess {
                        Task { @MainActor [weak self] in
                            self?.onEvent?(.error("蓝牙 RFCOMM 写入失败 (status=\(writeStatus))"))
                        }
                        break
                    }
                    offset += len
                }
            }
        } catch {
            onEvent?(.error("蓝牙帧编码失败: \(error.localizedDescription)"))
        }
    }

    @objc private func handleChannelOpened(_ notification: IOBluetoothUserNotification, channel: IOBluetoothRFCOMMChannel) {
        if let existing = activeChannel, existing !== channel {
            existing.setDelegate(nil)
            existing.close()
        }
        stateLock.withLock { codec.reset() }
        activeChannel = channel
        channel.setDelegate(self)

        let deviceName = channel.getDevice()?.name ?? "Android (蓝牙)"
        let address = channel.getDevice()?.addressString ?? "RFCOMM-\(channelID)"
        onEvent?(.connected(deviceName: deviceName, transport: .bluetooth, remoteAddress: address))
    }
}

extension BluetoothRFCOMMServer: IOBluetoothRFCOMMChannelDelegate {
    nonisolated public func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let dataPointer, dataLength > 0, let rfcommChannel else { return }
        let chunk = Data(bytes: dataPointer, count: dataLength)
        let incomingChannelObjID = ObjectIdentifier(rfcommChannel)

        parseQueue.async { [weak self] in
            guard let self else { return }
            let (frames, startHotCallback, pcmCallback, parseErr) = self.stateLock.withLock { () -> ([ProtocolFrame], (@Sendable () -> Void)?, (@Sendable (Data) -> Void)?, Error?) in
                do {
                    let parsed = try self.codec.append(chunk)
                    return (parsed, self.audioStartHotHandler, self.pcmHandler, nil)
                } catch {
                    return ([], self.audioStartHotHandler, self.pcmHandler, error)
                }
            }

            if let parseErr {
                Task { @MainActor [weak self] in
                    guard let self,
                          let active = self.activeChannel,
                          ObjectIdentifier(active) == incomingChannelObjID else { return }
                    self.onEvent?(.error("蓝牙协议帧解析错误: \(parseErr)"))
                }
                return
            }

            var controlFrames: [ProtocolFrame] = []
            for frame in frames {
                if frame.type == .audioStart {
                    startHotCallback?()
                    controlFrames.append(frame)
                } else if frame.type == .audioPCM {
                    pcmCallback?(frame.payload)
                } else {
                    controlFrames.append(frame)
                }
            }

            if !controlFrames.isEmpty {
                let captured = controlFrames
                Task { @MainActor [weak self] in
                    guard let self,
                          let active = self.activeChannel,
                          ObjectIdentifier(active) == incomingChannelObjID else { return }
                    for frame in captured {
                        self.onEvent?(.frameReceived(frame, transport: .bluetooth))
                    }
                }
            }
        }
    }

    nonisolated public func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        guard let rfcommChannel else { return }
        let closedChannelObjID = ObjectIdentifier(rfcommChannel)
        Task { @MainActor [weak self] in
            guard let self,
                  let active = self.activeChannel,
                  ObjectIdentifier(active) == closedChannelObjID else { return }
            self.activeChannel?.setDelegate(nil)
            self.activeChannel = nil
            self.stateLock.withLock { self.codec.reset() }
            self.onEvent?(.disconnected(reason: "蓝牙连接已断开"))
        }
    }
}
