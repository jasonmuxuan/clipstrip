import Foundation

/// Named persistent collection whose clips bypass automatic 7-day expiration.
public struct Pinboard: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var colorHex: String
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = "#F59E0B",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    public static let defaultPinboardID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
}
