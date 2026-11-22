import Foundation
import Network
import SpeakToTextiOSCore
import UIKit

public enum PeerConnectionTarget: Equatable, Sendable {
    case bonjour(name: String, endpoint: NWEndpoint)
    case hostPort(name: String, host: String, port: UInt16)

    public var displayName: String {
        switch self {
        case .bonjour(let name, _): return name
        case .hostPort(let name, _, _): return name
        }
    }

    public static func == (lhs: PeerConnectionTarget, rhs: PeerConnectionTarget) -> Bool {
        switch (lhs, rhs) {
        case (.bonjour(let ln, let le), .bonjour(let rn, let re)):
            return ln == rn && le == re
        case (.hostPort(let ln, let lh, let lp), .hostPort(let rn, let rh, let rp)):
            return ln == rn && lh == rh && lp == rp
        default:
            return false
        }
    }
}

public enum PeerConnectionState: Equatable, Sendable {
    case disconnected(reason: String?)
    case connecting(targetName: String)
    case authenticating(targetName: String)
    case connected(targetName: String, channelLabel: String, rttMs: Int?)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

public enum PeerClientEvent: Sendable {
    case stateChanged(PeerConnectionState)
    case authOK(AuthOKPayload)
    case textPartial(TextPartialPayload)
    case textAIDelta(TextAIDeltaPayload)
    case textFinal(TextFinalPayload)
    case syncConfig(SyncConfigPayload)
    case serverError(ErrorPayload)
    case lifecycleEvent(String)
}

/// Low-latency TCP client built on `Network.framework` (`NWConnection`).
/// Configures `TCP_NODELAY = true` and `includePeerToPeer = true` (AWDL + LAN Wi-Fi),
/// performs `0x01 AUTH` handshake, measures RTT every 5s via `0x7F HEARTBEAT`,
/// and echoes server-initiated `0x7F` frames verbatim.
@MainActor
public final class PeerTCPClient {
    public var onEvent: ((PeerClientEvent) -> Void)?

    public private(set) var connectionState: PeerConnectionState = .disconnected(reason: nil) {
        didSet {
            if oldValue != connectionState {
                onEvent?(.stateChanged(connectionState))
            }
        }
    }

    public private(set) var currentTarget: PeerConnectionTarget?

    private let networkQueue = DispatchQueue(label: "com.speaktotext.ios.tcp", qos: .userInteractive)
    private let codecLock = NSLock()
    private nonisolated(unsafe) var receiveCodec = FrameCodec()
    private nonisolated(unsafe) var pendingPingPayloads: [Data: UInt64] = [:]
    private nonisolated(unsafe) var sendableConnection: NWConnection?
    private nonisolated(unsafe) var sendableConnectionGen: UInt64 = 0

    private var connection: NWConnection?
    private var connectionGeneration: UInt64 = 0
    private var heartbeatTask: Task<Void, Never>?
    private var livenessWatchdogTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var currentToken: String = ""
    private var shouldAutoReconnect: Bool = false
    private var reconnectAttempt: Int = 0
    private var activeChannelLabel: String = "Wi-Fi"
    private var activeRTTMs: Int?

    public init() {}

    public func connect(to target: PeerConnectionTarget, token: String, autoReconnect: Bool = true) {
        reconnectTask?.cancel()
        reconnectTask = nil
        shouldAutoReconnect = autoReconnect
        currentTarget = target
        currentToken = token
        reconnectAttempt = 0
        openConnection(to: target)
    }

    public func disconnect(reason: String? = nil) {
        shouldAutoReconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        teardownActiveConnection()
        connectionState = .disconnected(reason: reason)
        onEvent?(.lifecycleEvent("tcp=disconnected(manual)"))
    }

    /// Probes an existing connection on foreground resume (2.0s liveness watchdog) or immediately reconnects
    /// without waiting for a long TCP keepalive / backoff timer.
    public func handleAppDidBecomeActive() {
        if connectionState.isConnected {
            onEvent?(.lifecycleEvent("tcp=fg_probe"))
            sendPing()
            startLivenessWatchdog(forGeneration: connectionGeneration)
            return
        }

        if shouldAutoReconnect, let target = currentTarget {
            reconnectTask?.cancel()
            reconnectTask = nil
            reconnectAttempt = 0
            onEvent?(.lifecycleEvent("tcp=fg_reconnect"))
            openConnection(to: target)
        }
    }

    nonisolated public func sendFrame(type: MsgType, payload: Data = Data()) {
        let packet: Data
        do {
            packet = try FrameCodec.encode(type: type, payload: payload)
        } catch {
            return
        }
        networkQueue.async { [weak self] in
            guard let self else { return }
            let (conn, gen) = self.codecLock.withLock { (self.sendableConnection, self.sendableConnectionGen) }
            guard let conn else { return }
            conn.send(content: packet, completion: .contentProcessed { [weak self] error in
                if let error {
                    Task { @MainActor [weak self] in
                        guard let self, self.connectionGeneration == gen else { return }
                        self.handleTransportDrop(reason: error.localizedDescription)
                    }
                }
            })
        }
    }

    nonisolated public func sendJSON<T: Encodable>(type: MsgType, value: T) {
        do {
            let jsonData = try JSONEncoder().encode(value)
            sendFrame(type: type, payload: jsonData)
        } catch {
            // Encoding failure
        }
    }

    /// Hot-path sender for 640-byte 20ms PCM frames. Enqueues directly onto `networkQueue` in strict FIFO order.
    nonisolated public func sendAudioPCM(_ pcmFrame: Data) {
        sendFrame(type: .audioPCM, payload: pcmFrame)
    }

    // MARK: - Connection Lifecycle

    private func openConnection(to target: PeerConnectionTarget) {
        teardownActiveConnection()
        connectionGeneration &+= 1
        let gen = connectionGeneration

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableFastOpen = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true
        params.serviceClass = .interactiveVoice

        let endpoint: NWEndpoint
        switch target {
        case .bonjour(_, let bonjourEndpoint):
            endpoint = bonjourEndpoint
        case .hostPort(_, let host, let port):
            let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: ProtocolConstants.defaultTCPPort)!
            endpoint = .hostPort(host: NWEndpoint.Host(host), port: nwPort)
        }

        let conn = NWConnection(to: endpoint, using: params)
        self.connection = conn
        codecLock.withLock {
            self.sendableConnection = conn
            self.sendableConnectionGen = gen
        }
        self.activeRTTMs = nil
        self.activeChannelLabel = "Wi-Fi"
        self.connectionState = .connecting(targetName: target.displayName)
        onEvent?(.lifecycleEvent("tcp=connecting"))

        conn.pathUpdateHandler = { [weak self] path in
            let usesWifi = path.usesInterfaceType(.wifi)
            let usesWired = path.usesInterfaceType(.wiredEthernet)
            let label = (!usesWifi && !usesWired) ? "AWDL" : "Wi-Fi"
            Task { @MainActor [weak self] in
                guard let self, self.connectionGeneration == gen else { return }
                self.activeChannelLabel = label
                if case .connected(let name, _, let rtt) = self.connectionState {
                    self.connectionState = .connected(targetName: name, channelLabel: label, rttMs: rtt)
                }
            }
        }

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.connectionGeneration == gen else { return }
                switch state {
                case .ready:
                    self.reconnectAttempt = 0
                    self.connectionState = .authenticating(targetName: target.displayName)
                    self.sendAuthHandshake()
                    if let activeConn = self.connection {
                        self.startReceiveLoop(on: activeConn, generation: gen)
                    }
                case .waiting(let error):
                    self.connectionState = .connecting(targetName: "\(target.displayName) (\(error.localizedDescription))")
                case .failed(let error):
                    self.handleTransportDrop(reason: error.localizedDescription)
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }

        conn.start(queue: networkQueue)
    }

    private func teardownActiveConnection() {
        connectionGeneration &+= 1
        heartbeatTask?.cancel()
        heartbeatTask = nil
        livenessWatchdogTask?.cancel()
        livenessWatchdogTask = nil
        connection?.stateUpdateHandler = nil
        connection?.pathUpdateHandler = nil
        connection?.cancel()
        connection = nil
        codecLock.withLock {
            sendableConnection = nil
            sendableConnectionGen = connectionGeneration
            receiveCodec.reset()
            pendingPingPayloads.removeAll()
        }
    }

    private func sendAuthHandshake() {
        let deviceName = UIDevice.current.name
        let auth = AuthPayload(
            token: currentToken,
            device: deviceName.isEmpty ? "iPhone" : deviceName,
            transport: "wifi"
        )
        sendJSON(type: .auth, value: auth)
    }

    // MARK: - Receive Loop

    nonisolated private func startReceiveLoop(on conn: NWConnection, generation gen: UInt64) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else { return }

            var framesToDeliver: [ProtocolFrame] = []
            var parseError: Error?

            if let content, !content.isEmpty {
                let (decoded, err) = self.codecLock.withLock { () -> ([ProtocolFrame], Error?) in
                    do {
                        return (try self.receiveCodec.append(content), nil)
                    } catch {
                        return ([], error)
                    }
                }
                framesToDeliver = decoded
                parseError = err
            }

            if !framesToDeliver.isEmpty || parseError != nil || error != nil || isComplete {
                let capturedFrames = framesToDeliver
                let capturedParseError = parseError
                let capturedError = error
                let capturedComplete = isComplete

                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == gen else { return }
                    if let capturedParseError {
                        self.handleTransportDrop(reason: "协议帧解析失败：\(capturedParseError)")
                        return
                    }
                    for frame in capturedFrames {
                        self.handleDecodedFrame(frame)
                    }
                    if let capturedError {
                        self.handleTransportDrop(reason: capturedError.localizedDescription)
                    } else if capturedComplete {
                        self.handleTransportDrop(reason: "Mac 端已关闭连接")
                    }
                }
            }

            if error == nil && !isComplete && parseError == nil {
                self.startReceiveLoop(on: conn, generation: gen)
            }
        }
    }

    private func handleDecodedFrame(_ frame: ProtocolFrame) {
        livenessWatchdogTask?.cancel()
        livenessWatchdogTask = nil
        let decoder = JSONDecoder()

        switch frame.type {
        case .authOK:
            guard let payload = try? decoder.decode(AuthOKPayload.self, from: frame.payload) else { return }
            let targetName = currentTarget?.displayName ?? "Mac"
            connectionState = .connected(targetName: targetName, channelLabel: activeChannelLabel, rttMs: activeRTTMs)
            onEvent?(.lifecycleEvent("tcp=connected(\(activeChannelLabel))"))
            startHeartbeatMonitor()
            onEvent?(.authOK(payload))

        case .textPartial:
            if let payload = try? decoder.decode(TextPartialPayload.self, from: frame.payload) {
                onEvent?(.textPartial(payload))
            }

        case .textAIDelta:
            if let payload = try? decoder.decode(TextAIDeltaPayload.self, from: frame.payload) {
                onEvent?(.textAIDelta(payload))
            }

        case .textFinal:
            if let payload = try? decoder.decode(TextFinalPayload.self, from: frame.payload) {
                onEvent?(.textFinal(payload))
            }

        case .syncConfig:
            if let payload = try? decoder.decode(SyncConfigPayload.self, from: frame.payload) {
                onEvent?(.syncConfig(payload))
            }

        case .error:
            if let payload = try? decoder.decode(ErrorPayload.self, from: frame.payload) {
                if payload.code == "AUTH_FAILED" {
                    shouldAutoReconnect = false
                    teardownActiveConnection()
                    connectionState = .disconnected(reason: payload.message)
                }
                onEvent?(.serverError(payload))
            }

        case .heartbeat:
            handleHeartbeat(frame.payload)

        default:
            break
        }
    }

    // MARK: - Heartbeat & RTT

    private func startHeartbeatMonitor() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            while !Task.isCancelled {
                guard let self, self.connectionState.isConnected else { break }
                self.sendPing()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func sendPing() {
        let now = DispatchTime.now().uptimeNanoseconds
        let payload = FrameCodec.encodeHeartbeatTimestamp(now)
        codecLock.withLock {
            pendingPingPayloads[payload] = now
            if pendingPingPayloads.count > 8 {
                let cutoff = now > 30_000_000_000 ? now - 30_000_000_000 : 0
                pendingPingPayloads = pendingPingPayloads.filter { $0.value >= cutoff }
            }
        }
        sendFrame(type: .heartbeat, payload: payload)
    }

    private func handleHeartbeat(_ payload: Data) {
        let matchedSentNs: UInt64? = codecLock.withLock {
            guard !payload.isEmpty else { return nil }
            return pendingPingPayloads.removeValue(forKey: payload)
        }

        if let sentNs = matchedSentNs {
            livenessWatchdogTask?.cancel()
            livenessWatchdogTask = nil
            let now = DispatchTime.now().uptimeNanoseconds
            let rtt = FrameCodec.computeHeartbeatRTTMs(sentNanoseconds: sentNs, nowNanoseconds: now)
            activeRTTMs = rtt
            if case .connected(let name, let channel, _) = connectionState {
                connectionState = .connected(targetName: name, channelLabel: channel, rttMs: rtt)
            }
            return
        }

        // Server-initiated heartbeat (empty or foreign payload): echo verbatim immediately.
        sendFrame(type: .heartbeat, payload: payload)
    }

    private func startLivenessWatchdog(forGeneration gen: UInt64) {
        livenessWatchdogTask?.cancel()
        livenessWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.connectionGeneration == gen,
                  self.connectionState.isConnected else {
                return
            }
            self.onEvent?(.lifecycleEvent("tcp=zombie_timeout"))
            self.handleTransportDrop(reason: "后台切回连接超时，正在重连…", immediateFirstReconnect: true)
        }
    }

    // MARK: - Auto Reconnect

    private func handleTransportDrop(reason: String, immediateFirstReconnect: Bool = false) {
        teardownActiveConnection()
        connectionState = .disconnected(reason: reason)
        onEvent?(.lifecycleEvent("tcp=dropped"))

        guard shouldAutoReconnect, let target = currentTarget else {
            return
        }

        reconnectAttempt += 1
        let delayNs: UInt64
        if immediateFirstReconnect && reconnectAttempt == 1 {
            delayNs = 300_000_000
        } else {
            let delaySeconds = min(8, 1 << min(reconnectAttempt - 1, 3))
            delayNs = UInt64(delaySeconds) * 1_000_000_000
        }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self, self.shouldAutoReconnect else { return }
            self.openConnection(to: target)
        }
    }
}
