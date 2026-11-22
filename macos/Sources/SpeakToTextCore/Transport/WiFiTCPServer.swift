import Foundation
import Network

/// Low-latency Wi-Fi TCP server using `Network.framework` (`NWListener`).
/// Forces `TCP_NODELAY = true`, advertises `_speaktotext._tcp` via Bonjour, and parses
/// incoming frames directly on the network queue so `0x04 AUDIO_PCM` bypasses `@MainActor`.
@MainActor
public final class WiFiTCPServer: TransportServer {
    public let kind: TransportKind = .wifi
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
    public private(set) var port: UInt16
    public var includePeerToPeer: Bool
    public private(set) var activeDeviceName: String?

    private let queue = DispatchQueue(label: "com.speaktotext.wifi.tcp", qos: .userInteractive)
    private let stateLock = NSLock()
    private nonisolated(unsafe) var audioStartHotHandler: (@Sendable () -> Void)?
    private nonisolated(unsafe) var pcmHandler: (@Sendable (Data) -> Void)?
    private nonisolated(unsafe) var receiveCodec = FrameCodec()

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private var startGeneration: UInt64 = 0
    private var pendingRestartTask: Task<Void, Never>?

    public init(port: UInt16 = ProtocolConstants.defaultTCPPort, includePeerToPeer: Bool = false) {
        self.port = port
        self.includePeerToPeer = includePeerToPeer
    }

    public func start() throws {
        startGeneration &+= 1
        let gen = startGeneration
        pendingRestartTask?.cancel()
        pendingRestartTask = nil

        let previousListener = detachCurrentResources()
        if let previousListener {
            // `NWListener.cancel()` releases the bound TCP/AWDL port asynchronously.
            // Wait for `.cancelled` (with a bounded timeout) before re-binding the same port to avoid EADDRINUSE.
            var resumed = false
            let triggerStart: @MainActor () -> Void = { [weak self] in
                guard !resumed else { return }
                resumed = true
                guard let self, self.startGeneration == gen else { return }
                do {
                    try self.startFreshListener(generation: gen, remainingRetries: 3)
                } catch {
                    self.onEvent?(.error("Wi-Fi TCP 监听失败: \(error.localizedDescription)"))
                }
            }

            previousListener.stateUpdateHandler = { state in
                if case .cancelled = state {
                    Task { @MainActor in
                        // Give the kernel a tiny moment to complete AWDL/SO_REUSEPORT teardown.
                        try? await Task.sleep(nanoseconds: 60_000_000)
                        triggerStart()
                    }
                }
            }
            previousListener.newConnectionHandler = nil
            previousListener.cancel()

            pendingRestartTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                triggerStart()
            }
        } else {
            try startFreshListener(generation: gen, remainingRetries: 3)
        }
    }

    private func startFreshListener(generation: UInt64, remainingRetries: Int) throws {
        guard startGeneration == generation else { return }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableFastOpen = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = includePeerToPeer
        params.serviceClass = .interactiveVoice

        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: ProtocolConstants.defaultTCPPort)!
        let listener = try NWListener(using: params, on: nwPort)

        let serviceName = Host.current().localizedName ?? "SpeakToText Mac"
        listener.service = NWListener.Service(name: serviceName, type: ProtocolConstants.bonjourServiceType)

        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor [weak self] in
                guard let self, let listener, self.listener === listener, self.startGeneration == generation else { return }
                switch state {
                case .ready:
                    self.isListening = true
                    if let assignedPort = listener.port?.rawValue {
                        self.port = assignedPort
                    }
                case .failed(let error):
                    self.isListening = false
                    let isAddrInUse: Bool
                    if case .posix(let code) = error, code == .EADDRINUSE {
                        isAddrInUse = true
                    } else {
                        isAddrInUse = error.localizedDescription.localizedCaseInsensitiveContains("already in use")
                    }
                    if isAddrInUse && remainingRetries > 0 {
                        listener.stateUpdateHandler = nil
                        listener.newConnectionHandler = nil
                        listener.cancel()
                        self.listener = nil
                        self.pendingRestartTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: 200_000_000)
                            guard let self, self.startGeneration == generation else { return }
                            do {
                                try self.startFreshListener(generation: generation, remainingRetries: remainingRetries - 1)
                            } catch {
                                self.onEvent?(.error("Wi-Fi TCP 监听失败: \(error.localizedDescription)"))
                            }
                        }
                    } else {
                        self.onEvent?(.error("Wi-Fi TCP 监听失败: \(error.localizedDescription)"))
                    }
                case .cancelled:
                    self.isListening = false
                default:
                    break
                }
            }
        }

        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor [weak self] in
                guard let self, let listener, self.listener === listener else { return }
                self.acceptConnection(connection)
            }
        }

        self.listener = listener
        listener.start(queue: queue)
    }

    public func stop() {
        startGeneration &+= 1
        pendingRestartTask?.cancel()
        pendingRestartTask = nil
        if let oldListener = detachCurrentResources() {
            oldListener.stateUpdateHandler = nil
            oldListener.newConnectionHandler = nil
            oldListener.cancel()
        }
    }

    private func detachCurrentResources() -> NWListener? {
        if let conn = activeConnection {
            conn.stateUpdateHandler = nil
            conn.cancel()
            activeConnection = nil
        }
        activeDeviceName = nil
        let oldListener = listener
        listener = nil
        isListening = false
        stateLock.withLock { receiveCodec.reset() }
        return oldListener
    }

    public func send(type: MsgType, payload: Data = Data()) {
        guard let connection = activeConnection else { return }
        do {
            let packet = try FrameCodec.encode(type: type, payload: payload)
            connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                if let error {
                    Task { @MainActor [weak self] in
                        self?.onEvent?(.error("Wi-Fi 发送失败: \(error.localizedDescription)"))
                    }
                }
            })
        } catch {
            onEvent?(.error("帧编码失败: \(error.localizedDescription)"))
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        if let existing = activeConnection {
            existing.stateUpdateHandler = nil
            existing.cancel()
        }
        stateLock.withLock { receiveCodec.reset() }
        activeConnection = connection

        let remoteDesc: String
        switch connection.endpoint {
        case .hostPort(let host, let port):
            remoteDesc = "\(host):\(port)"
        default:
            remoteDesc = connection.endpoint.debugDescription
        }

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.activeConnection === connection else { return }
                switch state {
                case .ready:
                    self.onEvent?(.connected(deviceName: "Android (Wi-Fi)", transport: .wifi, remoteAddress: remoteDesc))
                    self.startReceiveLoop(on: connection)
                case .failed(let error):
                    self.activeConnection = nil
                    self.activeDeviceName = nil
                    self.onEvent?(.disconnected(reason: error.localizedDescription))
                case .cancelled:
                    self.activeConnection = nil
                    self.activeDeviceName = nil
                    self.onEvent?(.disconnected(reason: nil))
                default:
                    break
                }
            }
        }

        connection.start(queue: queue)
    }

    nonisolated private func startReceiveLoop(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else { return }

            var controlFrames: [ProtocolFrame] = []
            var parseErrorMsg: String?

            if let content, !content.isEmpty {
                let (frames, startHotCallback, pcmCallback, err) = self.stateLock.withLock { () -> ([ProtocolFrame], (@Sendable () -> Void)?, (@Sendable (Data) -> Void)?, Error?) in
                    do {
                        let parsed = try self.receiveCodec.append(content)
                        return (parsed, self.audioStartHotHandler, self.pcmHandler, nil)
                    } catch {
                        return ([], self.audioStartHotHandler, self.pcmHandler, error)
                    }
                }

                if let err {
                    parseErrorMsg = "Wi-Fi 协议帧解析错误: \(err)"
                } else {
                    for frame in frames {
                        if frame.type == .audioStart {
                            // Arm pending buffer synchronously on network queue before coalesced PCM frames arrive.
                            startHotCallback?()
                            controlFrames.append(frame)
                        } else if frame.type == .audioPCM {
                            // Hot path: forward PCM directly on network queue without MainActor hop.
                            pcmCallback?(frame.payload)
                        } else {
                            controlFrames.append(frame)
                        }
                    }
                }
            }

            if !controlFrames.isEmpty || parseErrorMsg != nil || error != nil || isComplete {
                let capturedFrames = controlFrames
                let capturedParseError = parseErrorMsg
                let capturedError = error
                let capturedComplete = isComplete
                Task { @MainActor [weak self] in
                    guard let self, self.activeConnection === connection else { return }
                    if let capturedParseError {
                        self.onEvent?(.error(capturedParseError))
                    }
                    for frame in capturedFrames {
                        self.onEvent?(.frameReceived(frame, transport: .wifi))
                    }
                    if let capturedError {
                        self.activeConnection = nil
                        self.onEvent?(.disconnected(reason: capturedError.localizedDescription))
                    } else if capturedComplete {
                        self.activeConnection = nil
                        self.onEvent?(.disconnected(reason: "对端关闭连接"))
                    }
                }
            }

            if error == nil && !isComplete {
                self.startReceiveLoop(on: connection)
            }
        }
    }
}
