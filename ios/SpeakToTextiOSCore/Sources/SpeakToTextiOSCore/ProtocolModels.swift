import Foundation

/// Binary protocol constants shared identically across Mac, Android, Desktop, and iOS.
public enum ProtocolConstants {
    public static let magic0: UInt8 = 0x53 // 'S'
    public static let magic1: UInt8 = 0x54 // 'T'
    public static let headerSize: Int = 7
    public static let maxPayloadSize: Int = 4 * 1024 * 1024 // 4 MB
    public static let defaultTCPPort: UInt16 = 19876
    public static let bonjourServiceType: String = "_speaktotext._tcp"
    public static let bluetoothServiceUUID: String = "9A7F3C20-5B4E-4D1A-8E2B-7C1D9E4F6A01"
    public static let bluetoothServiceName: String = "SpeakToText"
}

/// Wire message types (`UInt8`) in the unified SpeakToText binary frame protocol.
public enum MsgType: UInt8, Sendable, Equatable, Hashable {
    case auth = 0x01
    case authOK = 0x02
    case audioStart = 0x03
    case audioPCM = 0x04
    case audioEnd = 0x05
    case audioCancel = 0x06

    case textPartial = 0x10
    case textAIDelta = 0x11
    case textFinal = 0x12
    case error = 0x13

    case syncConfig = 0x20
    case clientTextStart = 0x30
    case clientTextPartial = 0x31
    case clientTextFinal = 0x32
    case heartbeat = 0x7F
}

/// A decoded protocol frame.
public struct ProtocolFrame: Sendable, Equatable {
    public let type: MsgType
    public let payload: Data

    public init(type: MsgType, payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }
}

// MARK: - JSON Payloads

public struct AuthPayload: Codable, Sendable, Equatable {
    public let token: String
    public let device: String
    public let transport: String

    public init(token: String, device: String, transport: String) {
        self.token = token
        self.device = device
        self.transport = transport
    }
}

public struct PresetSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let isBuiltin: Bool

    public init(id: String, name: String, isBuiltin: Bool) {
        self.id = id
        self.name = name
        self.isBuiltin = isBuiltin
    }

    public static let builtinDefaults: [PresetSummary] = [
        PresetSummary(id: "typo", name: "仅查错字", isBuiltin: true),
        PresetSummary(id: "clean", name: "去口语废话", isBuiltin: true),
        PresetSummary(id: "bullets", name: "总结为 1、2、3 点", isBuiltin: true),
        PresetSummary(id: "formal", name: "润色为书面语", isBuiltin: true)
    ]
}

public struct AuthOKPayload: Codable, Sendable, Equatable {
    public let speechMode: String
    public let liveInject: Bool
    public let aiEnabled: Bool
    public let activePresetId: String
    public let presets: [PresetSummary]
    public let noiseMode: String?
    public let voiceprintEnrolled: Bool?

    public init(
        speechMode: String,
        liveInject: Bool,
        aiEnabled: Bool,
        activePresetId: String,
        presets: [PresetSummary],
        noiseMode: String? = nil,
        voiceprintEnrolled: Bool? = nil
    ) {
        self.speechMode = speechMode
        self.liveInject = liveInject
        self.aiEnabled = aiEnabled
        self.activePresetId = activePresetId
        self.presets = presets
        self.noiseMode = noiseMode
        self.voiceprintEnrolled = voiceprintEnrolled
    }
}

public struct AudioStartPayload: Codable, Sendable, Equatable {
    public let sampleRate: Int
    public let channels: Int
    public let bitDepth: Int
    public let speechMode: String
    public let liveInject: Bool
    public let aiEnabled: Bool
    public let presetId: String?
    public let noiseMode: String?

    public init(
        sampleRate: Int = 16000,
        channels: Int = 1,
        bitDepth: Int = 16,
        speechMode: String,
        liveInject: Bool,
        aiEnabled: Bool,
        presetId: String?,
        noiseMode: String? = nil
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitDepth = bitDepth
        self.speechMode = speechMode
        self.liveInject = liveInject
        self.aiEnabled = aiEnabled
        self.presetId = presetId
        self.noiseMode = noiseMode
    }
}

public struct TextPartialPayload: Codable, Sendable, Equatable {
    public let committed: String
    public let volatile: String
    public let translated: String
    public let latencyMs: Int

    public init(committed: String, volatile: String, translated: String, latencyMs: Int) {
        self.committed = committed
        self.volatile = volatile
        self.translated = translated
        self.latencyMs = latencyMs
    }
}

public struct TextAIDeltaPayload: Codable, Sendable, Equatable {
    public let text: String
    public let presetName: String

    public init(text: String, presetName: String) {
        self.text = text
        self.presetName = presetName
    }
}

public struct TextFinalPayload: Codable, Sendable, Equatable {
    public let raw: String
    public let translated: String
    public let final: String
    public let injected: Bool
    public let totalMs: Int

    public init(raw: String, translated: String, final: String, injected: Bool, totalMs: Int) {
        self.raw = raw
        self.translated = translated
        self.final = final
        self.injected = injected
        self.totalMs = totalMs
    }
}

public struct ErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct SyncConfigPayload: Codable, Sendable, Equatable {
    public let speechMode: String?
    public let liveInject: Bool?
    public let aiEnabled: Bool?
    public let activePresetId: String?
    public let presets: [PresetSummary]?
    public let noiseMode: String?
    public let voiceprintEnrolled: Bool?

    public init(
        speechMode: String? = nil,
        liveInject: Bool? = nil,
        aiEnabled: Bool? = nil,
        activePresetId: String? = nil,
        presets: [PresetSummary]? = nil,
        noiseMode: String? = nil,
        voiceprintEnrolled: Bool? = nil
    ) {
        self.speechMode = speechMode
        self.liveInject = liveInject
        self.aiEnabled = aiEnabled
        self.activePresetId = activePresetId
        self.presets = presets
        self.noiseMode = noiseMode
        self.voiceprintEnrolled = voiceprintEnrolled
    }
}

public struct PairingQRPayload: Codable, Sendable, Equatable {
    public let v: Int
    public let name: String
    public let host: String
    public let port: UInt16
    public let token: String

    public init(v: Int = 1, name: String, host: String, port: UInt16, token: String) {
        self.v = v
        self.name = name
        self.host = host
        self.port = port
        self.token = token
    }
}

public struct ClientTextStartPayload: Codable, Sendable, Equatable {
    public let speechMode: String
    public let liveInject: Bool
    public let aiEnabled: Bool
    public let presetId: String?
    public let source: String

    public init(
        speechMode: String,
        liveInject: Bool,
        aiEnabled: Bool,
        presetId: String?,
        source: String
    ) {
        self.speechMode = speechMode
        self.liveInject = liveInject
        self.aiEnabled = aiEnabled
        self.presetId = presetId
        self.source = source
    }
}

public struct ClientTextPartialPayload: Codable, Sendable, Equatable {
    public let committed: String
    public let volatile: String

    public init(committed: String, volatile: String) {
        self.committed = committed
        self.volatile = volatile
    }
}

public struct ClientTextFinalPayload: Codable, Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}
