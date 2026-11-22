import Foundation

public struct ParsedEndpoint: Sendable, Equatable {
    public let name: String?
    public let host: String
    public let port: UInt16
    public let token: String

    public init(name: String? = nil, host: String, port: UInt16, token: String = "") {
        self.name = name
        self.host = host
        self.port = port
        self.token = token
    }
}

public enum EndpointParserError: Error, Sendable, Equatable {
    case invalidQRJSON
    case unsupportedQRVersion(Int)
    case emptyHost
    case invalidPort(String)
    case invalidFormat
}

/// Parses pairing QR JSON payloads and manual `host[:port]` strings (IPv4, hostname, IPv6).
public enum EndpointParser {
    /// Parses a UTF-8 JSON QR code string formatted per `docs/protocol.md` section 4.
    public static func parseQRCode(_ raw: String) throws -> ParsedEndpoint {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw EndpointParserError.invalidQRJSON
        }
        let payload: PairingQRPayload
        do {
            payload = try JSONDecoder().decode(PairingQRPayload.self, from: data)
        } catch {
            throw EndpointParserError.invalidQRJSON
        }
        guard payload.v == 1 else {
            throw EndpointParserError.unsupportedQRVersion(payload.v)
        }
        let host = payload.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw EndpointParserError.emptyHost
        }
        guard payload.port > 0 else {
            throw EndpointParserError.invalidPort("\(payload.port)")
        }
        let name = payload.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedEndpoint(
            name: name.isEmpty ? nil : name,
            host: host,
            port: payload.port,
            token: payload.token
        )
    }

    /// Parses a manual endpoint string (`192.168.1.10`, `192.168.1.10:19876`, `[::1]:19876`, `fe80::1`, etc.).
    public static func parseManual(
        _ input: String,
        defaultPort: UInt16 = ProtocolConstants.defaultTCPPort
    ) throws -> ParsedEndpoint {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw EndpointParserError.emptyHost
        }

        // Bracketed IPv6: "[::1]" or "[::1]:19876" or "[fe80::1%en0]:58420"
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else {
                throw EndpointParserError.invalidFormat
            }
            let hostStart = trimmed.index(after: trimmed.startIndex)
            let host = String(trimmed[hostStart..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else {
                throw EndpointParserError.emptyHost
            }

            let remainder = String(trimmed[trimmed.index(after: closeIdx)...])
            if remainder.isEmpty {
                return ParsedEndpoint(host: host, port: defaultPort)
            }
            guard remainder.hasPrefix(":") else {
                throw EndpointParserError.invalidFormat
            }
            let portStr = String(remainder.dropFirst())
            let port = try parsePort(portStr)
            return ParsedEndpoint(host: host, port: port)
        }

        // Bare IPv6 without brackets (contains 2 or more colons, e.g. "::1", "2001:db8::1")
        let colonCount = trimmed.filter { $0 == ":" }.count
        if colonCount >= 2 {
            return ParsedEndpoint(host: trimmed, port: defaultPort)
        }

        // IPv4 or hostname with optional ":port"
        if let colonIdx = trimmed.firstIndex(of: ":") {
            let host = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else {
                throw EndpointParserError.emptyHost
            }
            let portStr = String(trimmed[trimmed.index(after: colonIdx)...])
            let port = try parsePort(portStr)
            return ParsedEndpoint(host: host, port: port)
        }

        return ParsedEndpoint(host: trimmed, port: defaultPort)
    }

    /// Validates an explicit host string and optional port string (useful for split IP + Port form fields).
    public static func parseHostAndPort(
        host rawHost: String,
        port rawPort: String,
        defaultPort: UInt16 = ProtocolConstants.defaultTCPPort
    ) throws -> ParsedEndpoint {
        let hostTrimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let portTrimmed = rawPort.trimmingCharacters(in: .whitespacesAndNewlines)

        // If user pasted "host:port" into the host field while port field is empty or default
        if hostTrimmed.hasPrefix("[") || (hostTrimmed.filter { $0 == ":" }.count == 1) {
            let parsed = try parseManual(hostTrimmed, defaultPort: defaultPort)
            if portTrimmed.isEmpty {
                return parsed
            }
            let explicitPort = try parsePort(portTrimmed)
            return ParsedEndpoint(host: parsed.host, port: explicitPort)
        }

        guard !hostTrimmed.isEmpty else {
            throw EndpointParserError.emptyHost
        }
        let port = portTrimmed.isEmpty ? defaultPort : try parsePort(portTrimmed)
        return ParsedEndpoint(host: hostTrimmed, port: port)
    }

    private static func parsePort(_ raw: String) throws -> UInt16 {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let port = UInt16(trimmed), port > 0 else {
            throw EndpointParserError.invalidPort(raw)
        }
        return port
    }
}
