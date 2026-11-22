import Foundation

public enum TransportKind: String, Sendable, Equatable {
    case wifi
    case bluetooth = "bt"
}

public enum TransportEvent: Sendable {
    case connected(deviceName: String, transport: TransportKind, remoteAddress: String)
    case disconnected(reason: String?)
    case frameReceived(ProtocolFrame, transport: TransportKind)
    case error(String)
}

@MainActor
public protocol TransportServer: AnyObject {
    var kind: TransportKind { get }
    var isListening: Bool { get }
    var onEvent: ((TransportEvent) -> Void)? { get set }
    var onAudioStartHot: (@Sendable () -> Void)? { get set }
    var onAudioPCM: (@Sendable (Data) -> Void)? { get set }

    func start() throws
    func stop()
    func send(type: MsgType, payload: Data)
    func sendJSON<T: Encodable>(type: MsgType, value: T)
}

extension TransportServer {
    public func sendJSON<T: Encodable>(type: MsgType, value: T) {
        do {
            let json = try JSONEncoder().encode(value)
            send(type: type, payload: json)
        } catch {
            onEvent?(.error("JSON encode failed for \(type): \(error.localizedDescription)"))
        }
    }
}
