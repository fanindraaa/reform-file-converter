import Foundation
import CoreGraphics

public struct DroppedItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let url: URL
    public let fileName: String
    public let fileSize: Int64
    public let detectedFormat: FileFormat
    public let isAnimated: Bool
    public let pixelSize: CGSize?
    public let duration: TimeInterval?
    public let pageCount: Int?
    public let frameRate: Double?
    public let metadataSummary: String?

    public init(
        id: UUID = UUID(),
        url: URL,
        fileName: String? = nil,
        fileSize: Int64,
        detectedFormat: FileFormat,
        isAnimated: Bool = false,
        pixelSize: CGSize? = nil,
        duration: TimeInterval? = nil,
        pageCount: Int? = nil,
        frameRate: Double? = nil,
        metadataSummary: String? = nil
    ) {
        self.id = id
        self.url = url
        self.fileName = fileName ?? url.lastPathComponent
        self.fileSize = fileSize
        self.detectedFormat = detectedFormat
        self.isAnimated = isAnimated
        self.pixelSize = pixelSize
        self.duration = duration
        self.pageCount = pageCount
        self.frameRate = frameRate
        self.metadataSummary = metadataSummary
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    public static func == (lhs: DroppedItem, rhs: DroppedItem) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}
