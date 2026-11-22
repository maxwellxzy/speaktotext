import Foundation

public struct HistoryItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let text: String
    public let timestamp: Date
    public let modeDisplay: String

    public init(id: UUID = UUID(), text: String, timestamp: Date = Date(), modeDisplay: String) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.modeDisplay = modeDisplay
    }
}
