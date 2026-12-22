import Foundation

public enum JobStatus: Equatable, Sendable {
    case queued
    case running(progress: Double, detail: String?)
    case completed(outputs: [URL])
    case failed(message: String)
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: return true
        case .queued, .running: return false
        }
    }

    public var progressFraction: Double {
        switch self {
        case .queued: return 0
        case .running(let p, _): return min(1, max(0, p))
        case .completed: return 1
        case .failed, .cancelled: return 0
        }
    }
}

public struct ConversionJob: Identifiable, Sendable {
    public let id: UUID
    public let sourceItems: [DroppedItem]
    public let targetFormat: FileFormat
    public var status: JobStatus
    public var outputSizeBytes: Int64?

    public init(
        id: UUID = UUID(),
        sourceItems: [DroppedItem],
        targetFormat: FileFormat,
        status: JobStatus = .queued,
        outputSizeBytes: Int64? = nil
    ) {
        self.id = id
        self.sourceItems = sourceItems
        self.targetFormat = targetFormat
        self.status = status
        self.outputSizeBytes = outputSizeBytes
    }

    public var primaryItem: DroppedItem {
        sourceItems[0]
    }

    public var displayTitle: String {
        if sourceItems.count == 1 {
            return primaryItem.fileName
        }
        return "\(sourceItems.count) images → PDF"
    }

    public var totalInputBytes: Int64 {
        sourceItems.reduce(0) { $0 + $1.fileSize }
    }

    public var sizeDeltaPercentage: Int? {
        guard let out = outputSizeBytes, totalInputBytes > 0 else { return nil }
        let diff = Double(out - totalInputBytes) / Double(totalInputBytes) * 100.0
        return Int(diff.rounded())
    }
}

public enum ConversionError: LocalizedError, Sendable {
    case unsupportedConversion(from: FileFormat, to: FileFormat)
    case missingTool(name: String, hint: String)
    case invalidInput(String)
    case processFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedConversion(let from, let to):
            return "Cannot convert \(from.shortName) to \(to.shortName)."
        case .missingTool(let name, let hint):
            return "Missing required tool '\(name)'. \(hint)"
        case .invalidInput(let msg):
            return msg
        case .processFailed(let msg):
            return msg
        case .cancelled:
            return "Conversion cancelled."
        }
    }
}
