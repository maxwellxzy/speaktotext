import Foundation
import Network
import SpeakToTextiOSCore

public struct DiscoveredMac: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let endpoint: NWEndpoint
    public let isPeerToPeer: Bool
    public let interfaceLabel: String

    public static func == (lhs: DiscoveredMac, rhs: DiscoveredMac) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.isPeerToPeer == rhs.isPeerToPeer &&
        lhs.interfaceLabel == rhs.interfaceLabel
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Discovers nearby SpeakToText Mac / Desktop servers via Bonjour (`_speaktotext._tcp`)
/// with `includePeerToPeer = true` to support both LAN Wi-Fi and routerless AWDL direct links.
@MainActor
public final class MacDiscoveryBrowser: ObservableObject {
    @Published public private(set) var discoveredMacs: [DiscoveredMac] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var statusMessage: String = "准备扫描附近 Mac…"

    private let queue = DispatchQueue(label: "com.speaktotext.ios.discovery", qos: .userInitiated)
    private var browser: NWBrowser?
    private var generation: UInt64 = 0

    public init() {}

    public func start() {
        stop()
        generation &+= 1
        let gen = generation

        let params = NWParameters.tcp
        params.includePeerToPeer = true

        let browser = NWBrowser(
            for: .bonjour(type: ProtocolConstants.bonjourServiceType, domain: nil),
            using: params
        )

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen else { return }
                switch state {
                case .ready:
                    self.isScanning = true
                    self.statusMessage = "正在通过 Wi-Fi / AWDL 扫描…"
                case .failed(let error):
                    self.isScanning = false
                    self.statusMessage = "发现服务失败：\(error.localizedDescription)"
                case .waiting(let error):
                    self.isScanning = false
                    self.statusMessage = "等待本地网络权限或 Wi-Fi：\(error.localizedDescription)"
                case .cancelled:
                    self.isScanning = false
                    self.statusMessage = "已停止扫描"
                default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let mapped: [DiscoveredMac] = results.compactMap { result in
                guard case let .service(name, type, domain, _) = result.endpoint else {
                    return nil
                }
                let hasWifi = result.interfaces.contains { $0.type == .wifi }
                let hasWired = result.interfaces.contains { $0.type == .wiredEthernet }
                let isP2POnly = !hasWifi && !hasWired && !result.interfaces.isEmpty
                let label: String
                if hasWifi {
                    label = "Wi-Fi / AWDL"
                } else if hasWired {
                    label = "有线网络"
                } else if isP2POnly {
                    label = "AWDL 点对点直连"
                } else {
                    label = "Bonjour · P2P"
                }
                let stableId = "\(name)|\(type)|\(domain)"
                return DiscoveredMac(
                    id: stableId,
                    name: name,
                    endpoint: result.endpoint,
                    isPeerToPeer: isP2POnly,
                    interfaceLabel: label
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

            Task { @MainActor [weak self] in
                guard let self, self.generation == gen else { return }
                self.discoveredMacs = mapped
            }
        }

        self.browser = browser
        self.isScanning = true
        self.statusMessage = "正在启动 Bonjour / AWDL 发现…"
        browser.start(queue: queue)
    }

    public func stop() {
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        isScanning = false
    }

    public func restart() {
        discoveredMacs = []
        start()
    }
}
