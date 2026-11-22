import AppKit
import CoreImage
import Foundation

public enum PairingQRCode {
    /// Discovers the Mac's best non-loopback IPv4 LAN address (prefers `en0` Wi-Fi / active interface).
    public static func primaryLANIPv4() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddr) }

        var fallbackIP: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr?.pointee.sa_family ?? 0
            guard addrFamily == UInt8(AF_INET) else { continue }

            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && !isLoopback, let sa = interface.ifa_addr else { continue }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                sa,
                socklen_t(sa.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ipBytes = hostname.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let ip = String(decoding: ipBytes, as: UTF8.self)
            let name = String(cString: interface.ifa_name)
            if name == "en0" {
                return ip
            }
            if fallbackIP == nil && !ip.hasPrefix("169.254.") {
                fallbackIP = ip
            }
        }
        return fallbackIP ?? "127.0.0.1"
    }

    /// Encodes pairing metadata into a JSON string for QR scanning.
    public static func pairingJSONString(
        host: String? = nil,
        port: UInt16 = ProtocolConstants.defaultTCPPort,
        token: String = ""
    ) -> String {
        let payload = PairingQRPayload(
            v: 1,
            name: Host.current().localizedName ?? "SpeakToText Mac",
            host: host ?? primaryLANIPv4(),
            port: port,
            token: token
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"v\":1,\"host\":\"\(host ?? primaryLANIPv4())\",\"port\":\(port)}"
        }
        return string
    }

    /// Generates a crisp QR `NSImage` for the given pairing text.
    public static func generateQRCodeImage(from text: String, size: CGFloat = 180) -> NSImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")

        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = max(1, floor(size / extent.width))
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: transformed)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}
