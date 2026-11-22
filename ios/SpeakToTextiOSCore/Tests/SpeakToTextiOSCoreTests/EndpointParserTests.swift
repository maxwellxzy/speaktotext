import Foundation
import Testing
@testable import SpeakToTextiOSCore

@Suite("EndpointParser Tests")
struct EndpointParserTests {
    @Test("Parses valid pairing QR JSON")
    func parsesValidQR() throws {
        let qr = """
        {
          "v": 1,
          "name": "Maxwell's MacBook Pro",
          "host": "192.168.31.104",
          "port": 19876,
          "token": "secret-99"
        }
        """
        let parsed = try EndpointParser.parseQRCode(qr)
        #expect(parsed.name == "Maxwell's MacBook Pro")
        #expect(parsed.host == "192.168.31.104")
        #expect(parsed.port == 19876)
        #expect(parsed.token == "secret-99")
    }

    @Test("Rejects invalid QR JSON and unsupported version")
    func rejectsInvalidQR() {
        #expect(throws: EndpointParserError.invalidQRJSON) {
            _ = try EndpointParser.parseQRCode("not json")
        }
        #expect(throws: EndpointParserError.unsupportedQRVersion(2)) {
            _ = try EndpointParser.parseQRCode(#"{"v":2,"name":"Mac","host":"192.168.1.2","port":19876,"token":""}"#)
        }
        #expect(throws: EndpointParserError.emptyHost) {
            _ = try EndpointParser.parseQRCode(#"{"v":1,"name":"Mac","host":"  ","port":19876,"token":""}"#)
        }
    }

    @Test("Parses manual IPv4, hostname, and IPv6 endpoints")
    func parsesManualEndpoints() throws {
        let ipv4Default = try EndpointParser.parseManual("192.168.31.104")
        #expect(ipv4Default.host == "192.168.31.104")
        #expect(ipv4Default.port == ProtocolConstants.defaultTCPPort)

        let ipv4Custom = try EndpointParser.parseManual(" 192.168.31.104:58420 ")
        #expect(ipv4Custom.host == "192.168.31.104")
        #expect(ipv4Custom.port == 58420)

        let hostLocal = try EndpointParser.parseManual("macbook.local:19876")
        #expect(hostLocal.host == "macbook.local")
        #expect(hostLocal.port == 19876)

        let ipv6Bracketed = try EndpointParser.parseManual("[::1]:58420")
        #expect(ipv6Bracketed.host == "::1")
        #expect(ipv6Bracketed.port == 58420)

        let ipv6Scoped = try EndpointParser.parseManual("[fe80::1%en0]")
        #expect(ipv6Scoped.host == "fe80::1%en0")
        #expect(ipv6Scoped.port == ProtocolConstants.defaultTCPPort)

        let ipv6Bare = try EndpointParser.parseManual("2001:db8::1")
        #expect(ipv6Bare.host == "2001:db8::1")
        #expect(ipv6Bare.port == ProtocolConstants.defaultTCPPort)
    }

    @Test("Rejects invalid ports and empty manual endpoints")
    func rejectsInvalidManualEndpoints() {
        #expect(throws: EndpointParserError.emptyHost) {
            _ = try EndpointParser.parseManual("   ")
        }
        #expect(throws: EndpointParserError.invalidPort("0")) {
            _ = try EndpointParser.parseManual("192.168.1.10:0")
        }
        #expect(throws: EndpointParserError.invalidPort("99999")) {
            _ = try EndpointParser.parseManual("192.168.1.10:99999")
        }
        #expect(throws: EndpointParserError.invalidPort("abc")) {
            _ = try EndpointParser.parseManual("[::1]:abc")
        }
    }
}
