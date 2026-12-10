import Foundation

/// Supported clipboard item categories displayed as Paste-style cards.
public enum ClipKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case text
    case richText
    case link
    case image
    case file
    case color

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .text: return "文本"
        case .richText: return "富文本"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        case .color: return "颜色"
        }
    }

    public var systemImage: String {
        switch self {
        case .text: return "doc.plaintext"
        case .richText: return "doc.richtext"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "folder"
        case .color: return "paintpalette"
        }
    }
}

/// Persisted clipboard entry stored in local SQLite3 + optional SHA256 blob on disk.
public struct ClipItem: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var kind: ClipKind
    public var contentHash: String
    public var plainText: String?
    public var rtfData: Data?
    public var htmlText: String?
    public var filePaths: [String]
    public var colorHex: String?
    public var blobFilename: String?
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var byteSize: Int
    public var sourceAppName: String?
    public var sourceBundleID: String?
    public var createdAt: Date
    public var pinboardID: UUID?
    public var customTitle: String?

    public init(
        id: UUID = UUID(),
        kind: ClipKind,
        contentHash: String,
        plainText: String? = nil,
        rtfData: Data? = nil,
        htmlText: String? = nil,
        filePaths: [String] = [],
        colorHex: String? = nil,
        blobFilename: String? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        byteSize: Int = 0,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        createdAt: Date = Date(),
        pinboardID: UUID? = nil,
        customTitle: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.plainText = plainText
        self.rtfData = rtfData
        self.htmlText = htmlText
        self.filePaths = filePaths
        self.colorHex = colorHex
        self.blobFilename = blobFilename
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.byteSize = byteSize
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.createdAt = createdAt
        self.pinboardID = pinboardID
        self.customTitle = customTitle
    }

    public var isPinned: Bool {
        pinboardID != nil
    }

    /// Short footer label for cards (character count, resolution, or file count).
    public var footerMetric: String {
        switch kind {
        case .image:
            if let w = imageWidth, let h = imageHeight {
                return "\(w)×\(h) · \(ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file))"
            }
            return ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
        case .file:
            if filePaths.count == 1, let first = filePaths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return "\(filePaths.count) 个项目"
        case .color:
            return colorHex ?? (plainText ?? "")
        case .link, .text, .richText:
            let count = plainText?.count ?? 0
            return "\(count) 字符"
        }
    }

    /// Preview headline for cards and search matching.
    public var previewSummary: String {
        if let customTitle, !customTitle.isEmpty {
            return customTitle
        }
        switch kind {
        case .image:
            return "图片 (\(imageWidth ?? 0)×\(imageHeight ?? 0))"
        case .file:
            return filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
        case .color:
            return colorHex ?? (plainText ?? "")
        case .text, .richText, .link:
            return (plainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
